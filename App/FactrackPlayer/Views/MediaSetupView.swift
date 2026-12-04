import SwiftUI

/// The first question: where is your media? Then the sign-in for that place. One place at a time.
struct MediaSetupView: View {
    @Environment(AppModel.self) private var app
    @State private var choosing: MediaKind?
    private let args = ProcessInfo.processInfo.arguments

    var body: some View {
        let kind = choosing ?? app.mediaKind
            ?? (args.contains("-choose-plex") ? .plex : args.contains("-choose-jellyfin") ? .jellyfin : nil)
        VStack(alignment: .leading, spacing: 0) {
            if kind != nil {
                Button("‹ Where is your media?") { choosing = nil; app.signOut() }
                    .padding([.top, .leading], 60)
            }
            switch kind {
            case .plex?:
                if app.accountToken == nil { SignInView() } else { ServerPickerView() }
            case .jellyfin?, .emby?:
                NavigationStack { MediaServerSignInView(kind: kind!) }
            case .files?:
                NavigationStack { FilesConnectView() }
            case nil:
                WhereIsMediaView { choosing = $0 }
            }
        }
    }
}

/// "Recommended" beside Plex, "Experimental" beside everything else, everywhere a place is picked or shown.
struct MediaBadge: View {
    let kind: MediaKind

    var body: some View {
        if let badge = kind.badge {
            Text(badge).font(.caption2.weight(.semibold))
                .padding(.horizontal, 14).padding(.vertical, 4)
                .background((kind.isExperimental ? Color.orange : Color.green).opacity(0.3), in: Capsule())
        }
    }
}

struct WhereIsMediaView: View {
    var pick: (MediaKind) -> Void
    @State private var showDemo = false

    var body: some View {
        VStack(alignment: .leading, spacing: 30) {
            Text("Factrack Player").font(.system(size: 76, weight: .bold))
            Text("Where is your media?").font(.title2)
            Text("Pick one. You can switch later, but Factrack uses one place at a time.")
                .font(.callout).foregroundStyle(.secondary)
            ForEach(MediaKind.allCases) { kind in
                Button { pick(kind) } label: {
                    HStack(spacing: 24) {
                        VStack(alignment: .leading, spacing: 6) {
                            HStack(spacing: 16) {
                                Text(kind.name).font(.headline)
                                MediaBadge(kind: kind)
                            }
                            Text(kind.blurb).font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                    }
                    .frame(width: 1100, alignment: .leading)
                }
            }
            Button("Try the demo without a media server") { showDemo = true }
        }
        .padding(80)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .fullScreenCover(isPresented: $showDemo) { DemoPlayerScreen() }
    }
}

/// Jellyfin (Quick Connect or password) or Emby (password).
struct MediaServerSignInView: View {
    @Environment(AppModel.self) private var app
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
        Form {
            Section {
                TextField("http://192.168.1.10:8096", text: $address)
                    .keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                Button(busy ? "Connecting…" : "Connect") { Task { await check() } }.disabled(busy || address.isEmpty)
            } header: {
                HStack(spacing: 16) { Text("\(kind.name) address"); MediaBadge(kind: kind) }
            } footer: {
                Text("Jellyfin and Emby usually use port 8096.")
            }
            if let server {
                if kind == .jellyfin {
                    Section("Quick Connect") {
                        if let quickCode {
                            Text("In any Jellyfin app you're signed in to, open Settings, Quick Connect, and enter:")
                            Text(quickCode).font(.system(size: 80, weight: .heavy, design: .monospaced)).kerning(10)
                        } else {
                            Button("Sign in with Quick Connect") { Task { await startQuickConnect() } }
                        }
                    }
                }
                Section("Or sign in to \(server.name)") {
                    TextField("User name", text: $user).textInputAutocapitalization(.never).autocorrectionDisabled()
                    SecureField("Password", text: $password)
                    Button("Sign in") { Task { await signIn() } }.disabled(busy || user.isEmpty)
                }
            }
            if let error { Section { Text(error).foregroundStyle(.red) } }
        }
        .navigationTitle("Connect to \(kind.name)")
        .onDisappear { poll?.cancel() }
    }

    private func check() async {
        busy = true; defer { busy = false }
        var s = JellyfinServer(kind: kind, url: address.trimmingCharacters(in: .whitespaces), deviceID: app.clientID)
        do {
            _ = try await s.check()
            server = s; error = nil
        } catch {
            self.error = "Couldn't reach \(kind.name) there: \(error.localizedDescription)"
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
        app.use(kind)
        app.jellyfin = s
    }
}

/// Plain files in a Factrack server's media folders, played from that server on your network.
struct FilesConnectView: View {
    @Environment(AppModel.self) private var app
    @State private var address = ""
    @State private var busy = false
    @State private var error: String?

    var body: some View {
        Form {
            Section {
                TextField("http://your-server:8642", text: $address)
                    .keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                Button(busy ? "Connecting…" : "Connect") { Task { await connect() } }.disabled(busy || address.isEmpty)
            } header: {
                HStack(spacing: 16) { Text("Your Factrack server"); MediaBadge(kind: .files) }
            } footer: {
                Text("Set up the folders in your Factrack server's Settings, under Where your media is. The videos "
                     + "play from the server, on your own network only.")
            }
            if let error { Section { Text(error).foregroundStyle(.red) } }
        }
        .navigationTitle("Media folders")
        .onAppear { if address.isEmpty { address = app.factrackServer } }
    }

    private func connect() async {
        let text = address.trimmingCharacters(in: .whitespaces)
        guard let url = URL(string: text), url.scheme != nil else { error = "Type the address, like http://your-server:8642"; return }
        busy = true; defer { busy = false }
        if await ServerFilesLibrary(server: url).isAvailable() {
            app.use(.files)
            app.filesServer = text
            if app.factrackServer.isEmpty { app.factrackServer = text }
        } else {
            error = "That Factrack server has no media folders set up (or didn't answer)."
        }
    }
}
