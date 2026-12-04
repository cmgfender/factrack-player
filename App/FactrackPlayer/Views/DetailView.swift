import SwiftUI
import Factrack
import FactrackMedia

typealias Playback = MediaPlayback

struct DetailView: View {
    @Environment(AppModel.self) private var app
    let item: MediaItem
    @State private var full: MediaItem?
    @State private var trivia: Trivia?
    @State private var triviaError: String?
    @State private var loadingTrivia = true
    @State private var playing = false
    @State private var playback: Playback?
    @State private var version = 0
    @State private var playError: String?

    var body: some View {
        let shown = full ?? item
        ScrollView {
            HStack(alignment: .top, spacing: 60) {
                Poster(url: app.library?.imageURL(shown, art: false, width: 400, height: 600), width: 400,
                       title: shown.title)
                VStack(alignment: .leading, spacing: 24) {
                    Text(shown.title).font(.largeTitle.bold())
                    Text(shown.subtitle).foregroundStyle(.secondary)
                    if let summary = shown.summary, !summary.isEmpty {
                        Text(summary).font(.callout).lineLimit(5)
                    }
                    HStack(spacing: 30) {
                        Button {
                            Task { await startPlaying() }
                        } label: {
                            Label("Play", systemImage: "play.fill")
                        }
                        .disabled(full == nil)
                        LevelPicker()
                    }
                    if let playError { Text(playError).foregroundStyle(.red) }
                    triviaStatus
                }
                Spacer()
            }
            if let trivia, !trivia.session.unfitted.notes.isEmpty {
                NotesList(track: trivia.session.unfitted)
                    .id(version)
                    .padding(.top, 40)
            }
        }
        .padding(60)
        .task { await load() }
        .onChange(of: app.level) { _, _ in relevel() }
        .onChange(of: app.noteSet) { _, _ in relevel() }
        .fullScreenCover(isPresented: $playing) {
            if let playback {
                PlayerScreen(url: playback.url, trivia: trivia, startMs: 0,
                             subtitlePlaylist: playback.subtitlePlaylist, finish: playback.finish)
            }
        }
    }

    @ViewBuilder private var triviaStatus: some View {
        HStack(spacing: 14) {
            Image(systemName: "info.circle.fill").foregroundStyle(.tint)
            if loadingTrivia {
                Text("Looking for trivia…")
            } else if let trivia {
                Text(trivia.summary).id(version)
            } else {
                Text(triviaError ?? "No trivia for this title.")
            }
        }
        .font(.callout)
        .foregroundStyle(.secondary)
    }

    private func load() async {
        guard let library = app.library else { return }
        full = (try? await library.item(id: item.id)) ?? item
        loadingTrivia = true
        defer { loadingTrivia = false }
        do {
            trivia = try await TriviaLoader.load(item: full ?? item, library: library, app: app.triviaSettings)
            triviaError = nil
        } catch {
            trivia = nil
            triviaError = error.localizedDescription
        }
    }

    private func startPlaying() async {
        guard let library = app.library, let full else { return }
        do {
            let needsSubs = trivia.map { !$0.session.isFitted } ?? false
            playback = try await library.playback(for: full, subtitlesFor: needsSubs ? app.language : nil)
            playError = nil
            playing = true
        } catch {
            playError = "\(library.kind.name) couldn't start this video: \(error.localizedDescription)"
        }
    }

    private func relevel() {
        if let trivia, trivia.session.change(set: app.noteSet, level: app.level, lang: app.language) {
            version += 1
        } else {
            Task { await load() }  // from the server: ask again at the new level
        }
    }
}

struct LevelPicker: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        Menu {
            ForEach(Factrack.Level.allCases, id: \.self) { l in
                Button {
                    app.level = l
                } label: {
                    if l == app.level { Label(l.title, systemImage: "checkmark") } else { Text(l.title) }
                }
            }
        } label: {
            Label("Trivia: \(app.level.title)", systemImage: "text.bubble")
        }
    }
}

extension Factrack.Level {
    var title: String { rawValue.capitalized }
}

/// Every note in the track, with its proof one click away.
struct NotesList: View {
    let track: Track
    @State private var proof: Note?

    var body: some View {
        LazyVStack(alignment: .leading, spacing: 16) {
            Text("Trivia in this track").font(.title3.bold())
            ForEach(track.notes) { note in
                Button {
                    proof = note
                } label: {
                    HStack(alignment: .firstTextBaseline, spacing: 24) {
                        Text(timecode(note.startMs))
                            .font(.callout.monospacedDigit())
                            .foregroundStyle(.secondary)
                            .frame(width: 140, alignment: .leading)
                        Text(note.text).font(.callout)
                        Spacer()
                        if !note.reviewed {
                            Text("Unreviewed").font(.caption2).padding(6)
                                .background(.orange.opacity(0.3), in: Capsule())
                        }
                    }
                }
            }
        }
        .sheet(item: $proof) { ProofView(note: $0) }
    }
}

func timecode(_ ms: Int) -> String {
    let s = ms / 1000
    return s >= 3600 ? String(format: "%d:%02d:%02d", s / 3600, s / 60 % 60, s % 60)
                     : String(format: "%d:%02d", s / 60, s % 60)
}
