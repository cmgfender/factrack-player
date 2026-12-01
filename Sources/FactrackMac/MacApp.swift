import AppKit
import Observation
import SwiftUI
import Factrack
import FactrackPlex

// Factrack Player for the Mac. Same idea as the Apple TV app: sign in with Plex, browse, play, and see trivia
// notes pop up with their proof. Run it with `swift run FactrackMac` (no Xcode needed).

@main
struct FactrackMacApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @State private var model = MacModel()

    var body: some Scene {
        WindowGroup("Factrack Player") {
            MacRoot()
                .environment(model)
                .frame(minWidth: 1000, minHeight: 650)
        }
        WindowGroup("Player", for: PlayRequest.self) { $req in
            if let req { MacPlayerWindow(request: req).environment(model) }
        }
        Settings {
            MacSettings().environment(model).frame(width: 520)
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        // Started from the command line: become a normal app with a Dock icon and a front window.
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}

@Observable
final class MacModel {
    private let defaults = UserDefaults(suiteName: "io.github.cmgfender.factrack-player.mac") ?? .standard

    let clientID: String
    var accountToken: String? { didSet { defaults.set(accountToken, forKey: "plexToken") } }
    var server: PlexServer? {
        didSet { defaults.set(server.flatMap { try? JSONEncoder().encode($0) }, forKey: "plexServer") }
    }
    var factrackServer: String { didSet { defaults.set(factrackServer, forKey: "factrackServer") } }
    var trackBase: String { didSet { defaults.set(trackBase, forKey: "trackBase") } }
    var level: Factrack.Level { didSet { defaults.set(level.rawValue, forKey: "level") } }
    var noteSet: Factrack.NoteSet { didSet { defaults.set(noteSet.rawValue, forKey: "noteSet") } }
    var language: String { didSet { defaults.set(language, forKey: "language") } }
    var source: FactrackSource.Mode { didSet { defaults.set(source.rawValue, forKey: "source") } }

    /// What a title's page hands to the player window it opens.
    var pending: [UUID: PendingPlay] = [:]

    init() {
        if let id = defaults.string(forKey: "clientID") {
            clientID = id
        } else {
            clientID = UUID().uuidString
            defaults.set(clientID, forKey: "clientID")
        }
        accountToken = defaults.string(forKey: "plexToken")
        server = defaults.data(forKey: "plexServer").flatMap { try? JSONDecoder().decode(PlexServer.self, from: $0) }
        factrackServer = defaults.string(forKey: "factrackServer") ?? ""
        trackBase = defaults.string(forKey: "trackBase") ?? FactrackClient.dist.absoluteString
        level = Factrack.Level(rawValue: defaults.string(forKey: "level") ?? "") ?? .medium
        noteSet = Factrack.NoteSet(rawValue: defaults.string(forKey: "noteSet") ?? "") ?? .all
        language = defaults.string(forKey: "language") ?? "en"
        source = FactrackSource.Mode(rawValue: defaults.string(forKey: "source") ?? "") ?? .both
    }

    var triviaSettings: TriviaSettings {
        var s = TriviaSettings()
        s.factrackServer = factrackServer
        s.trackBase = trackBase
        s.level = level
        s.noteSet = noteSet
        s.language = language
        s.source = source
        return s
    }

    func signOut() {
        accountToken = nil
        server = nil
    }
}

struct PendingPlay {
    var trivia: Trivia?
    var subtitlesInStream = false
    var finish: @Sendable () async -> Void = {}
}

/// What a player window plays. Codable so SwiftUI can open a window for it.
struct PlayRequest: Codable, Hashable {
    var id = UUID()
    var url: URL
    var title: String
}

extension Factrack.Level {
    var title: String { rawValue.capitalized }
}

func timecode(_ ms: Int) -> String {
    let s = ms / 1000
    return s >= 3600 ? String(format: "%d:%02d:%02d", s / 3600, s / 60 % 60, s % 60)
                     : String(format: "%d:%02d", s / 60, s % 60)
}

struct MacRoot: View {
    @Environment(MacModel.self) private var model

    var body: some View {
        if model.accountToken == nil {
            MacSignIn()
        } else if model.server == nil {
            MacServerPicker()
        } else {
            MacLibrary()
        }
    }
}

/// Opens the demo: Apple's public test stream with demo notes, no Plex needed.
struct DemoButton: View {
    @Environment(MacModel.self) private var model
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Button("Play the demo") {
            let req = PlayRequest(url: Samples.demoVideo, title: "Factrack demo")
            model.pending[req.id] = PendingPlay(trivia: Samples.demo)
            openWindow(value: req)
        }
    }
}

// MARK: - Sign in and pick a server

struct MacSignIn: View {
    @Environment(MacModel.self) private var model
    @State private var code: String?
    @State private var error: String?

    var body: some View {
        VStack(spacing: 24) {
            Text("Factrack Player").font(.system(size: 44, weight: .bold))
            Text("Trivia notes while you watch your Plex library.").foregroundStyle(.secondary)
            Text("Go to plex.tv/link and enter this code:")
            Text(code ?? "····")
                .font(.system(size: 64, weight: .heavy, design: .monospaced))
                .kerning(10)
                .textSelection(.enabled)
            Link("Open plex.tv/link", destination: URL(string: "https://plex.tv/link")!)
            if let error { Text(error).foregroundStyle(.red) }
            Divider().frame(width: 300)
            DemoButton()
        }
        .padding(60)
        .task { await signIn() }
    }

    private func signIn() async {
        while !Task.isCancelled && model.accountToken == nil {
            do {
                let pin = try await PlexTV.createPin(clientID: model.clientID)
                code = pin.code
                error = nil
                for _ in 0..<420 {
                    try await Task.sleep(for: .seconds(2))
                    if let token = try? await PlexTV.checkPin(pin.id, clientID: model.clientID) {
                        model.accountToken = token
                        return
                    }
                }
            } catch is CancellationError {
                return
            } catch {
                self.error = "Couldn't reach plex.tv: \(error.localizedDescription)"
                try? await Task.sleep(for: .seconds(5))
            }
        }
    }
}

struct MacServerPicker: View {
    @Environment(MacModel.self) private var model
    @State private var servers: [PlexResource]?
    @State private var connecting: String?
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Choose a Plex server").font(.title.bold())
            if let servers {
                if servers.isEmpty { Text("No Plex Media Servers on this account.") }
                ForEach(servers) { s in
                    Button {
                        Task { await pick(s) }
                    } label: {
                        HStack {
                            Text(s.name)
                            if connecting == s.id { ProgressView().controlSize(.small) }
                        }
                    }
                    .disabled(connecting != nil)
                }
            } else {
                ProgressView()
            }
            if let error { Text(error).foregroundStyle(.red) }
            Spacer()
            Button("Sign out") { model.signOut() }
        }
        .padding(40)
        .frame(maxWidth: .infinity, alignment: .leading)
        .task { await load() }
    }

    private func load() async {
        guard let token = model.accountToken else { return }
        do {
            let list = try await PlexTV.servers(clientID: model.clientID, token: token)
            servers = list
            if list.count == 1 { await pick(list[0]) }
        } catch {
            self.error = error.localizedDescription
            servers = []
        }
    }

    private func pick(_ s: PlexResource) async {
        guard let token = model.accountToken else { return }
        connecting = s.id
        defer { connecting = nil }
        do {
            model.server = try await PlexTV.connect(s, clientID: model.clientID, accountToken: token)
        } catch {
            self.error = error.localizedDescription
        }
    }
}
