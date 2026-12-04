import SwiftUI

struct ServerPickerView: View {
    @Environment(AppModel.self) private var app
    @State private var servers: [PlexResource]?
    @State private var connecting: String?
    @State private var error: String?

    var body: some View {
        NavigationStack {
            List {
                if let servers {
                    if servers.isEmpty {
                        Text("No Plex Media Servers on this account.")
                    }
                    ForEach(servers) { s in
                        Button {
                            Task { await pick(s) }
                        } label: {
                            HStack {
                                Text(s.name)
                                Spacer()
                                if connecting == s.id { ProgressView() }
                                else if s.owned == false { Text("Shared").foregroundStyle(.secondary) }
                            }
                        }
                        .disabled(connecting != nil)
                    }
                } else {
                    ProgressView()
                }
                if let error {
                    Text(error).foregroundStyle(.red)
                }
                Section {
                    Button("Sign out of Plex", role: .destructive) { app.accountToken = nil }
                }
            }
            .navigationTitle("Choose a server")
            .task { await load() }
        }
    }

    private func load() async {
        guard let token = app.accountToken else { return }
        do {
            let list = try await PlexTV.servers(clientID: app.clientID, token: token)
            servers = list
            if list.count == 1 { await pick(list[0]) }
        } catch {
            self.error = error.localizedDescription
            servers = []
        }
    }

    private func pick(_ s: PlexResource) async {
        guard let token = app.accountToken else { return }
        connecting = s.id
        defer { connecting = nil }
        do {
            let server = try await PlexTV.connect(s, clientID: app.clientID, accountToken: token)
            app.use(.plex)
            app.accountToken = token
            app.server = server
        } catch {
            self.error = error.localizedDescription
        }
    }
}
