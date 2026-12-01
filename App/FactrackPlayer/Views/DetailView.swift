import SwiftUI
import Factrack

struct DetailView: View {
    @Environment(AppModel.self) private var app
    let item: PlexItem
    @State private var full: PlexItem?
    @State private var trivia: Trivia?
    @State private var triviaError: String?
    @State private var loadingTrivia = true
    @State private var playing = false
    @State private var playURL: URL?
    @State private var playError: String?

    var body: some View {
        let shown = full ?? item
        ScrollView {
            HStack(alignment: .top, spacing: 60) {
                Poster(url: app.server?.imageURL(shown.thumb, width: 400, height: 600), width: 400)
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
            if let trivia, !trivia.track.notes.isEmpty {
                NotesList(track: trivia.track)
                    .padding(.top, 40)
            }
        }
        .padding(60)
        .task { await load() }
        .onChange(of: app.level) { _, _ in relevel() }
        .onChange(of: app.noteSet) { _, _ in relevel() }
        .fullScreenCover(isPresented: $playing) {
            if let playURL {
                PlayerScreen(url: playURL, trivia: trivia, startMs: 0)
            }
        }
    }

    @ViewBuilder private var triviaStatus: some View {
        HStack(spacing: 14) {
            Image(systemName: "info.circle.fill").foregroundStyle(.tint)
            if loadingTrivia {
                Text("Looking for trivia…")
            } else if let trivia {
                Text(trivia.summary)
            } else {
                Text(triviaError ?? "No trivia for this title.")
            }
        }
        .font(.callout)
        .foregroundStyle(.secondary)
    }

    private func load() async {
        guard let server = app.server else { return }
        full = (try? await server.metadata(item.ratingKey)) ?? item
        loadingTrivia = true
        defer { loadingTrivia = false }
        do {
            trivia = try await TriviaLoader.load(item: full ?? item, plex: server, app: app.triviaSettings)
            triviaError = nil
        } catch {
            trivia = nil
            triviaError = error.localizedDescription
        }
    }

    private func startPlaying() async {
        guard let server = app.server, let full else { return }
        do {
            playURL = try await server.playURL(for: full)
            playError = nil
            playing = true
        } catch {
            playError = "Plex couldn't start this video: \(error.localizedDescription)"
        }
    }

    private func relevel() {
        if let t = trivia?.recompiled(set: app.noteSet, level: app.level, lang: app.language) {
            trivia = t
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
