import SwiftUI
import Factrack

struct SettingsView: View {
    @Environment(AppModel.self) private var app
    @State private var showDemo = false

    var body: some View {
        @Bindable var app = app
        Form {
            Section("Trivia") {
                Toggle("Show trivia while playing", isOn: $app.triviaOn)
                Picker("How much", selection: $app.level) {
                    ForEach(Factrack.Level.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                Picker("Which notes", selection: $app.noteSet) {
                    Text("Official (checked by the community)").tag(Factrack.NoteSet.official)
                    Text("All").tag(Factrack.NoteSet.all)
                }
                TextField("Language (e.g. en)", text: $app.language)
            }
            Section {
                TextField("http://your-server:8642", text: $app.factrackServer)
                    .keyboardType(.URL)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                Picker("Use", selection: $app.source) {
                    Text("The server, then the community").tag(FactrackSource.Mode.both)
                    Text("Only the server").tag(FactrackSource.Mode.server)
                    Text("Only the community").tag(FactrackSource.Mode.community)
                }
            } header: {
                Text("Your Factrack server (optional)")
            } footer: {
                Text("Without a server, notes are lined up on this device from the movie's own subtitles while it plays.")
            }
            Section("Community tracks") {
                TextField("Track files URL", text: $app.trackBase)
                    .keyboardType(.URL)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                Button("Reset to the community repository") { app.trackBase = FactrackClient.dist.absoluteString }
            }
            Section {
                LabeledContent("Where your media is") {
                    HStack(spacing: 16) {
                        Text(app.library.map { "\($0.kind.name) · \($0.name)" } ?? "Not set up")
                        if let kind = app.mediaKind { MediaBadge(kind: kind) }
                    }
                }
                if app.mediaKind == .plex { Button("Change Plex server") { app.server = nil } }
                Button("Change where your media is", role: .destructive) { app.signOut() }
            } header: {
                Text("Media")
            } footer: {
                Text("Factrack uses one place at a time. Changing it signs out of this one.")
            }
            Section {
                Button("Play the demo (no media server needed)") { showDemo = true }
            }
        }
        .navigationTitle("Settings")
        .fullScreenCover(isPresented: $showDemo) { DemoPlayerScreen() }
    }
}
