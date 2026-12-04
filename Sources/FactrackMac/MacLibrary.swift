import SwiftUI
import Factrack
import FactrackMedia

struct MacLibrary: View {
    @Environment(MacModel.self) private var model
    /// Changes whenever the place does, so the libraries reload.
    private var libraryID: String {
        [model.mediaKind?.rawValue ?? "", model.server?.uri ?? "", model.jellyfin?.url ?? "", model.filesServer]
            .joined(separator: "|")
    }
    @State private var sections: [MediaSection] = []
    @State private var selected: MediaSection?
    @State private var path = NavigationPath()
    @State private var error: String?
    @State private var query = ""

    var body: some View {
        NavigationSplitView {
            List(sections, selection: $selected) { s in
                Label(s.title, systemImage: s.type == "show" ? "tv" : "film").tag(s)
            }
            .navigationSplitViewColumnWidth(min: 180, ideal: 210)
            .safeAreaInset(edge: .bottom) {
                VStack(alignment: .leading, spacing: 8) {
                    DemoButton()
                    HStack(spacing: 6) {
                        Text(model.library.map { "\($0.kind.name) · \($0.name)" } ?? "").font(.caption)
                            .foregroundStyle(.secondary)
                        if let kind = model.mediaKind { MediaBadge(kind: kind) }
                    }
                    if model.mediaKind == .plex { Button("Change server") { model.server = nil }.font(.caption) }
                    Button("Change where your media is") { model.signOut() }.font(.caption)
                }
                .padding()
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        } detail: {
            NavigationStack(path: $path) {
                Group {
                    if !query.trimmingCharacters(in: .whitespaces).isEmpty {
                        MacSearchResults(query: query)
                    } else if let selected {
                        MacGrid(section: selected)
                    } else {
                        Text(error ?? "Pick a library").foregroundStyle(.secondary)
                    }
                }
                .navigationDestination(for: MediaItem.self) { item in
                    if item.type == "show" || item.type == "season" {
                        MacChildren(parent: item)
                    } else {
                        MacDetail(item: item)
                    }
                }
            }
        }
        .searchable(text: $query, placement: .toolbar, prompt: "Search movies and shows")
        .onChange(of: query) { _, _ in path = NavigationPath() }
        .toolbar {
            ToolbarItem {
                Picker("Trivia", selection: Bindable(model).level) {
                    ForEach(Factrack.Level.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                .help("How much trivia")
            }
        }
        .onChange(of: selected) { _, _ in path = NavigationPath() }
        .task(id: libraryID) {
            do {
                sections = try await model.library?.sections() ?? []
                if selected == nil { selected = sections.first }
            } catch {
                self.error = "Couldn't load libraries: \(error.localizedDescription)"
            }
        }
    }
}

struct MacPoster: View {
    let url: URL?
    var width: CGFloat = 150
    /// Shown instead when there is no picture (plain files have none).
    var title: String = ""

    var body: some View {
        AsyncImage(url: url) { $0.resizable().aspectRatio(contentMode: .fill) } placeholder: {
            ZStack {
                Rectangle().fill(.quaternary)
                if url == nil && !title.isEmpty {
                    Text(title).font(.headline).multilineTextAlignment(.center).padding(10)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .frame(width: width, height: width * 1.5)
        .clipShape(RoundedRectangle(cornerRadius: 6))
    }
}

struct MacGrid: View {
    @Environment(MacModel.self) private var model
    let section: MediaSection
    @State private var items: [MediaItem]?

    var body: some View {
        ScrollView {
            if let items {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 150, maximum: 170), spacing: 20)], spacing: 24) {
                    ForEach(items) { item in
                        NavigationLink(value: item) {
                            VStack(alignment: .leading, spacing: 6) {
                                MacPoster(url: model.library?.imageURL(item, art: false, width: 300, height: 450),
                                          title: item.title)
                                Text(item.title).font(.callout).lineLimit(1)
                                Text(item.subtitle).font(.caption).foregroundStyle(.secondary)
                            }
                            .frame(width: 150)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(24)
            } else {
                ProgressView().padding(60)
            }
        }
        .navigationTitle(section.title)
        .task(id: section) { items = try? await model.library?.items(in: section) }
    }
}

struct MacSearchResults: View {
    @Environment(MacModel.self) private var model
    let query: String
    @State private var items: [MediaItem]?

    var body: some View {
        ScrollView {
            if let items {
                if items.isEmpty { Text("Nothing matches “\(query)”.").foregroundStyle(.secondary).padding(40) }
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 150, maximum: 170), spacing: 20)], spacing: 24) {
                    ForEach(items) { item in
                        NavigationLink(value: item) {
                            VStack(alignment: .leading, spacing: 6) {
                                MacPoster(url: model.library?.imageURL(item, art: false, width: 300, height: 450),
                                          title: item.title)
                                Text(item.title).font(.callout).lineLimit(1)
                                Text(item.subtitle).font(.caption).foregroundStyle(.secondary)
                            }
                            .frame(width: 150)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(24)
            } else {
                ProgressView().padding(60)
            }
        }
        .navigationTitle("Search")
        .task(id: query) {
            try? await Task.sleep(for: .milliseconds(300))  // wait for typing to pause
            if Task.isCancelled { return }
            items = (try? await model.library?.search(query)) ?? []
        }
    }
}

struct MacChildren: View {
    @Environment(MacModel.self) private var model
    let parent: MediaItem
    @State private var children: [MediaItem]?

    var body: some View {
        HStack(alignment: .top, spacing: 24) {
            MacPoster(url: model.library?.imageURL(parent, art: false, width: 400, height: 600), width: 200,
                      title: parent.title)
            List(children ?? []) { c in
                NavigationLink(value: c) {
                    HStack {
                        if c.type == "episode", let i = c.index { Text("\(i).").foregroundStyle(.secondary) }
                        Text(c.title)
                    }
                }
            }
        }
        .padding(24)
        .navigationTitle(parent.title)
        .task { children = try? await model.library?.children(of: parent) }
    }
}

struct MacDetail: View {
    @Environment(MacModel.self) private var model
    @Environment(\.openWindow) private var openWindow
    let item: MediaItem
    @State private var full: MediaItem?
    @State private var trivia: Trivia?
    @State private var triviaError: String?
    @State private var loading = true
    @State private var proof: Note?
    @State private var playError: String?
    @State private var version = 0

    var body: some View {
        let shown = full ?? item
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                HStack(alignment: .top, spacing: 28) {
                    MacPoster(url: model.library?.imageURL(shown, art: false, width: 400, height: 600), width: 220,
                              title: shown.title)
                    VStack(alignment: .leading, spacing: 12) {
                        Text(shown.title).font(.largeTitle.bold())
                        Text(shown.subtitle).foregroundStyle(.secondary)
                        if let s = shown.summary, !s.isEmpty { Text(s).lineLimit(6) }
                        Button {
                            play()
                        } label: {
                            Label("Play", systemImage: "play.fill").padding(.horizontal, 8)
                        }
                        .controlSize(.large)
                        .keyboardShortcut(.defaultAction)
                        .disabled(full == nil)
                        if let playError { Text(playError).foregroundStyle(.red) }
                        HStack(spacing: 8) {
                            Image(systemName: "info.circle.fill").foregroundStyle(.tint)
                            if loading { Text("Looking for trivia…") }
                            else if let trivia { Text(trivia.summary).id(version) }
                            else { Text(triviaError ?? "No trivia for this title.") }
                        }
                        .font(.callout)
                        .foregroundStyle(.secondary)
                    }
                }
                if let trivia, !trivia.session.unfitted.notes.isEmpty {
                    MacNotesList(track: trivia.session.unfitted, proof: $proof)
                        .id(version)
                }
            }
            .padding(28)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .navigationTitle(shown.title)
        .sheet(item: $proof) { MacProof(note: $0) }
        .task { await load() }
        .onChange(of: model.level) { _, _ in relevel() }
    }

    private func play() {
        guard let library = model.library, let full else { return }
        Task {
            do {
                // Carry the file's subtitles in the stream so notes can be lined up without a server.
                let needsSubs = trivia.map { !$0.session.isFitted } ?? false
                let pb = try await library.playback(for: full, subtitlesFor: needsSubs ? model.language : nil)
                let req = PlayRequest(url: pb.url, title: full.title)
                model.pending[req.id] = PendingPlay(trivia: trivia, subtitlePlaylist: pb.subtitlePlaylist,
                                                    finish: pb.finish)
                playError = nil
                openWindow(value: req)
            } catch {
                playError = "\(library.kind.name) couldn't start this video: \(error.localizedDescription)"
            }
        }
    }

    private func load() async {
        guard let library = model.library else { return }
        full = (try? await library.item(id: item.id)) ?? item
        loading = true
        defer { loading = false }
        do {
            trivia = try await TriviaLoader.load(item: full ?? item, library: library, app: model.triviaSettings)
            triviaError = nil
        } catch {
            trivia = nil
            triviaError = error.localizedDescription
        }
    }

    private func relevel() {
        if let trivia, trivia.session.change(set: model.noteSet, level: model.level, lang: model.language) {
            version += 1
        } else {
            Task { await load() }
        }
    }
}

struct MacNotesList: View {
    let track: Track
    @Binding var proof: Note?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Trivia in this track").font(.title3.bold())
            ForEach(track.notes) { note in
                HStack(alignment: .firstTextBaseline, spacing: 14) {
                    Text(timecode(note.startMs)).monospacedDigit().foregroundStyle(.secondary).frame(width: 70, alignment: .leading)
                    Text(note.text)
                    Spacer()
                    MacBadges(note: note)
                    Button("Proof") { proof = note }
                }
                .padding(.vertical, 4)
                Divider()
            }
        }
    }
}

struct MacBadges: View {
    let note: Note

    var body: some View {
        HStack(spacing: 6) {
            if let c = note.category { badge(c.capitalized, .gray) }
            if Factrack.unchecked(note) { badge(Factrack.uncheckedLabel, .orange) }  // SPEC 5
            else if !note.reviewed { badge("Unreviewed", .orange) }
            else if note.origin == "ai" { badge("AI-written", .gray) }
        }
    }

    private func badge(_ text: String, _ color: Color) -> some View {
        Text(text).font(.caption2).padding(.horizontal, 7).padding(.vertical, 2)
            .background(color.opacity(0.25), in: Capsule())
    }
}

struct MacProof: View {
    let note: Note
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(alignment: .top) {
                Text(note.text).font(.title3.bold()).fixedSize(horizontal: false, vertical: true)
                Spacer()
                MacBadges(note: note)
            }
            if Factrack.unchecked(note) {
                Label(Factrack.uncheckedWarning, systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
            }
            ForEach(Array(note.sources.enumerated()), id: \.offset) { _, src in
                VStack(alignment: .leading, spacing: 8) {
                    Text(src.name).font(.headline)
                    Text("“\(src.quote)”").italic().textSelection(.enabled)
                    if let url = URL(string: src.url) { Link(src.url, destination: url).font(.caption) }
                    if let r = src.retrieved { Text("Checked \(r)").font(.caption).foregroundStyle(.secondary) }
                }
            }
            HStack {
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(28)
        .frame(width: 620)
    }
}

struct MacSettings: View {
    @Environment(MacModel.self) private var model

    var body: some View {
        @Bindable var model = model
        Form {
            Picker("How much trivia", selection: $model.level) {
                ForEach(Factrack.Level.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            Picker("With a Factrack server, use", selection: $model.source) {
                Text("The server, then the community").tag(FactrackSource.Mode.both)
                Text("Only the server").tag(FactrackSource.Mode.server)
                Text("Only the community (ignore the server)").tag(FactrackSource.Mode.community)
            }
            Picker("Which notes", selection: $model.noteSet) {
                Text("Official (checked by the community)").tag(Factrack.NoteSet.official)
                Text("All").tag(Factrack.NoteSet.all)
            }
            TextField("Language", text: $model.language)
            TextField("Your Factrack server (optional)", text: $model.factrackServer, prompt: Text("http://your-server:8642"))
            TextField("Community tracks URL", text: $model.trackBase)
            LabeledContent("Where your media is") {
                HStack(spacing: 6) {
                    Text(model.mediaKind?.name ?? "Not set up")
                    if let kind = model.mediaKind { MediaBadge(kind: kind) }
                }
            }
            Button("Change where your media is") { model.signOut() }
        }
        .padding(20)
    }
}
