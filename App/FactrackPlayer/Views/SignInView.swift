import SwiftUI

/// Plex's TV sign-in: show a code, the person enters it at plex.tv/link on their phone.
struct SignInView: View {
    @Environment(AppModel.self) private var app
    @State private var code: String?
    @State private var error: String?
    @State private var showDemo = false

    var body: some View {
        VStack(spacing: 40) {
            Text("Factrack Player")
                .font(.system(size: 76, weight: .bold))
            HStack(spacing: 16) {
                Text("Sign in with Plex").font(.title3).foregroundStyle(.secondary)
                MediaBadge(kind: .plex)
            }

            HStack(alignment: .center, spacing: 80) {
                VStack(alignment: .leading, spacing: 24) {
                    Text("1. On your phone, go to **plex.tv/link**")
                    Text("2. Enter this code:")
                    Text(code ?? "····")
                        .font(.system(size: 110, weight: .heavy, design: .monospaced))
                        .kerning(18)
                        .padding(.horizontal, 40)
                        .padding(.vertical, 10)
                        .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 24))
                }
                .font(.title2)
                QRCodeView(text: "https://plex.tv/link", size: 280)
            }

            if let error {
                Text(error).foregroundStyle(.red)
            }
            Button("Try the demo without a media server") { showDemo = true }
        }
        .padding(80)
        .task { await signIn() }
        .fullScreenCover(isPresented: $showDemo) { DemoPlayerScreen() }
    }

    private func signIn() async {
        while !Task.isCancelled && app.accountToken == nil {
            do {
                let pin = try await PlexTV.createPin(clientID: app.clientID)
                code = pin.code
                error = nil
                // A code lasts about 15 minutes; check every 2 seconds, then get a fresh one.
                for _ in 0..<420 {
                    try await Task.sleep(for: .seconds(2))
                    if let token = try? await PlexTV.checkPin(pin.id, clientID: app.clientID) {
                        app.accountToken = token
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
