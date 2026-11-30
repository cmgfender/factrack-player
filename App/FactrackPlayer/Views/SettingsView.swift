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
                TextField("http://your-server:8765", text: $app.factrackServer)
                    .keyboardType(.URL)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
            } header: {
                Text("Your Factrack server (optional)")
            } footer: {
                Text("When set, it's asked first and returns notes already fitted to the exact file you play.")
            }
            Section("Community tracks") {
                TextField("Track files URL", text: $app.trackBase)
                    .keyboardType(.URL)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                Button("Reset to the community repository") { app.trackBase = FactrackClient.dist.absoluteString }
            }
            Section("Plex") {
                LabeledContent("Server", value: app.server?.name ?? "None")
                Button("Change server") { app.server = nil }
                Button("Sign out", role: .destructive) { app.signOut() }
            }
            Section {
                Button("Play the demo (no Plex needed)") { showDemo = true }
            }
        }
        .navigationTitle("Settings")
        .fullScreenCover(isPresented: $showDemo) { DemoPlayerScreen() }
    }
}
