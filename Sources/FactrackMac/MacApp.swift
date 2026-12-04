import AppKit
import Observation
import SwiftUI
import Factrack
import FactrackMedia

// Factrack Player for the Mac. Same idea as the Apple TV app: say where your media is (Plex, Jellyfin, Emby or a
// Factrack server's media folders), browse, play, and see trivia notes pop up with their proof. Run it with
// `swift run FactrackMac` (no Xcode needed).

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
    /// Where the media is. One place at a time: choosing another forgets this one.
    var mediaKind: MediaKind? { didSet { defaults.set(mediaKind?.rawValue, forKey: "mediaKind") } }
    var accountToken: String? { didSet { defaults.set(accountToken, forKey: "plexToken") } }
    var server: PlexServer? {
        didSet { defaults.set(server.flatMap { try? JSONEncoder().encode($0) }, forKey: "plexServer") }
    }
    /// A signed-in Jellyfin or Emby server.
    var jellyfin: JellyfinServer? {
        didSet { defaults.set(jellyfin.flatMap { try? JSONEncoder().encode($0) }, forKey: "jellyfinServer") }
    }
    /// The Factrack server whose media folders are played (the same address as `factrackServer`).
    var filesServer: String { didSet { defaults.set(filesServer, forKey: "filesServer") } }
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
        jellyfin = defaults.data(forKey: "jellyfinServer").flatMap { try? JSONDecoder().decode(JellyfinServer.self, from: $0) }
        filesServer = defaults.string(forKey: "filesServer") ?? ""
        factrackServer = defaults.string(forKey: "factrackServer") ?? ""
        trackBase = defaults.string(forKey: "trackBase") ?? FactrackClient.dist.absoluteString
        level = Factrack.Level(rawValue: defaults.string(forKey: "level") ?? "") ?? .medium
        noteSet = Factrack.NoteSet(rawValue: defaults.string(forKey: "noteSet") ?? "") ?? .all
        language = defaults.string(forKey: "language") ?? "en"
        source = FactrackSource.Mode(rawValue: defaults.string(forKey: "source") ?? "") ?? .both
        // Before this choice existed, the app only knew Plex.
        mediaKind = MediaKind(rawValue: defaults.string(forKey: "mediaKind") ?? "") ?? (server != nil ? .plex : nil)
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

    /// The place being browsed, once it's set up.
    var library: (any MediaLibrary)? {
        switch mediaKind {
        case .plex: return server.map(PlexLibrary.init)
        case .jellyfin, .emby:
            guard let jf = jellyfin, jf.kind == mediaKind, jf.isSignedIn else { return nil }
            return JellyfinLibrary(jf)
        case .files: return URL(string: filesServer).map { ServerFilesLibrary(server: $0) }
        case nil: return nil
        }
    }

    /// Use this place from now on, and forget the others (one place at a time).
    func use(_ kind: MediaKind) {
        if kind != .plex { accountToken = nil; server = nil }
        if jellyfin?.kind != kind { jellyfin = nil }
        if kind != .files { filesServer = "" }
        mediaKind = kind
    }

    /// Back to "Where is your media?", forgetting the current place.
    func signOut() {
        accountToken = nil
        server = nil
        jellyfin = nil
        filesServer = ""
        mediaKind = nil
    }
}

struct PendingPlay {
    var trivia: Trivia?
    var subtitlePlaylist: URL?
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
    @State private var choosing: MediaKind?

    var body: some View {
        if model.library != nil {
            MacLibrary()
        } else if let kind = choosing ?? model.mediaKind {
            VStack(alignment: .leading, spacing: 0) {
                Button("‹ Where is your media?") { choosing = nil; model.signOut() }
                    .buttonStyle(.link).padding([.top, .leading], 20)
                switch kind {
                case .plex:
                    if model.accountToken == nil { MacSignIn() } else { MacServerPicker() }
                case .jellyfin, .emby:
                    MacMediaServerSignIn(kind: kind)
                case .files:
                    MacFilesConnect()
                }
            }
        } else {
            MacMediaChoice { choosing = $0 }
        }
    }
}

/// The first question: where is your media? Plex is recommended; everything else is experimental.
struct MacMediaChoice: View {
    var pick: (MediaKind) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            Text("Factrack Player").font(.system(size: 44, weight: .bold))
            Text("Where is your media?").font(.title2)
            Text("Pick one. You can switch later, but Factrack uses one place at a time.").foregroundStyle(.secondary)
            ForEach(MediaKind.allCases) { kind in
                Button { pick(kind) } label: {
                    HStack(alignment: .firstTextBaseline, spacing: 12) {
                        VStack(alignment: .leading, spacing: 4) {
                            HStack(spacing: 8) {
                                Text(kind.name).font(.headline)
                                MediaBadge(kind: kind)
                            }
                            Text(kind.blurb).font(.callout).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Image(systemName: "chevron.right").foregroundStyle(.tertiary)
                    }
                    .padding(14)
                    .frame(maxWidth: 560, alignment: .leading)
                    .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 10))
                }
                .buttonStyle(.plain)
            }
            Divider().frame(width: 300)
            DemoButton()
        }
        .padding(60)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}

/// "Recommended" beside Plex, "Experimental" beside everything else, everywhere a place is picked or shown.
struct MediaBadge: View {
    let kind: MediaKind

    var body: some View {
        if let badge = kind.badge {
            Text(badge).font(.caption2.weight(.semibold))
                .padding(.horizontal, 7).padding(.vertical, 2)
                .background((kind.isExperimental ? Color.orange : Color.green).opacity(0.25), in: Capsule())
        }
    }
}

/// Jellyfin (Quick Connect or password) or Emby (password).
struct MacMediaServerSignIn: View {
    @Environment(MacModel.self) private var model
    let kind: MediaKind
    @State private var address = ""
    @State private var server: JellyfinServer?
    @State private var quickCode: String?
    @State private var user = ""
    @State private var password = ""
    @State private var busy = false
    @State private var error: String?
    @State private var poll: Task<Void, Never>?

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 10) {
                Text("Connect to \(kind.name)").font(.title.bold())
                MediaBadge(kind: kind)
            }
            HStack {
                TextField("Address", text: $address, prompt: Text("http://192.168.1.10:8096")).frame(width: 320)
                Button("Connect") { Task { await check() } }.disabled(busy || address.isEmpty)
                if busy { ProgressView().controlSize(.small) }
            }
            if let server {
                Text("Found \(server.name).").foregroundStyle(.secondary)
                if kind == .jellyfin {
                    if let quickCode {
                        Text("In any Jellyfin app you're signed in to, open Settings, Quick Connect, and enter:")
                        Text(quickCode).font(.system(size: 44, weight: .heavy, design: .monospaced)).kerning(6)
                            .textSelection(.enabled)
                    } else {
                        Button("Sign in with Quick Connect") { Task { await startQuickConnect() } }
                    }
                    Text("Or with your user name and password:").foregroundStyle(.secondary)
                }
                HStack {
                    TextField("User name", text: $user).frame(width: 180)
                    SecureField("Password", text: $password).frame(width: 180)
                    Button("Sign in") { Task { await signIn() } }.disabled(busy || user.isEmpty)
                }
            }
            if let error { Text(error).foregroundStyle(.red) }
            Spacer()
        }
        .padding(40)
        .frame(maxWidth: .infinity, alignment: .leading)
        .onDisappear { poll?.cancel() }
    }

    private func check() async {
        busy = true; defer { busy = false }
        var s = JellyfinServer(kind: kind, url: address.trimmingCharacters(in: .whitespaces), deviceID: model.clientID)
        do {
            _ = try await s.check()
            server = s; error = nil
        } catch {
            self.error = "Couldn't reach \(kind.name) there: \(error.localizedDescription) (it usually uses port 8096)."
        }
    }

    private func startQuickConnect() async {
        guard let s = server else { return }
        do {
            let qc = try await s.quickConnectStart()
            quickCode = qc.Code
            poll = Task {
                while !Task.isCancelled {
                    try? await Task.sleep(for: .seconds(2))
                    if (try? await s.quickConnectDone(qc.Secret)) == true {
                        var signed = s
                        do { try await signed.quickConnectFinish(qc.Secret); finish(signed) }
                        catch { self.error = error.localizedDescription }
                        return
                    }
                }
            }
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func signIn() async {
        guard var s = server else { return }
        busy = true; defer { busy = false }
        do { try await s.signIn(user: user, password: password); finish(s) }
        catch { self.error = error.localizedDescription }
    }

    private func finish(_ s: JellyfinServer) {
        model.use(kind)
        model.jellyfin = s
    }
}

/// Plain files in a Factrack server's media folders, played from that server on your network.
struct MacFilesConnect: View {
    @Environment(MacModel.self) private var model
    @State private var address = ""
    @State private var busy = false
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 10) {
                Text("Media folders on your Factrack server").font(.title.bold())
                MediaBadge(kind: .files)
            }
            Text("Set up the folders in your Factrack server's Settings, under Where your media is. The videos play "
                 + "from the server, on your own network only.").foregroundStyle(.secondary)
            HStack {
                TextField("Factrack server", text: $address, prompt: Text("http://your-server:8642")).frame(width: 320)
                Button("Connect") { Task { await connect() } }.disabled(busy || address.isEmpty)
                if busy { ProgressView().controlSize(.small) }
            }
            if let error { Text(error).foregroundStyle(.red) }
            Spacer()
        }
        .padding(40)
        .frame(maxWidth: .infinity, alignment: .leading)
        .onAppear { if address.isEmpty { address = model.factrackServer } }
    }

    private func connect() async {
        let text = address.trimmingCharacters(in: .whitespaces)
        guard let url = URL(string: text), url.scheme != nil else { error = "Type the address, like http://your-server:8642"; return }
        busy = true; defer { busy = false }
        if await ServerFilesLibrary(server: url).isAvailable() {
            model.use(.files)
            model.filesServer = text
            if model.factrackServer.isEmpty { model.factrackServer = text }
        } else {
            error = "That Factrack server has no media folders set up (or didn't answer)."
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
            HStack(spacing: 8) { Text("Plex").font(.title2); MediaBadge(kind: .plex) }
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
            let server = try await PlexTV.connect(s, clientID: model.clientID, accountToken: token)
            model.use(.plex)
            model.accountToken = token
            model.server = server
        } catch {
            self.error = error.localizedDescription
        }
    }
}
