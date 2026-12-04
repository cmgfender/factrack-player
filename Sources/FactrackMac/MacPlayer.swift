import AVKit
import SwiftUI
import Factrack
import FactrackMedia

/// A player window: the video with the trivia note popping up top-right. Click the note for its proof.
struct MacPlayerWindow: View {
    @Environment(MacModel.self) private var model
    let request: PlayRequest
    @State private var player: AVPlayer?
    @State private var observer: FactrackPlaybackObserver?
    @State private var note: Note?
    @State private var proof: Note?
    @State private var pending: PendingPlay?
    @State private var status = ""
    @State private var feed: Task<Void, Never>?

    var body: some View {
        ZStack(alignment: .topTrailing) {
            if let player {
                VideoView(player: player)
            } else {
                Color.black
            }
            if let note {
                MacNoteCard(note: note)
                    .onTapGesture { proof = note }
                    .padding(28)
                    .transition(.move(edge: .trailing).combined(with: .opacity))
            }
        }
        .animation(.easeInOut(duration: 0.4), value: note?.id)
        .frame(minWidth: 960, minHeight: 540)
        .background(.black)
        .navigationTitle(request.title + (status.isEmpty ? "" : " · " + status))
        .sheet(item: $proof) { MacProof(note: $0) }
        .onAppear(perform: start)
        .onDisappear(perform: stop)
    }

    private func start() {
        let p = AVPlayer(url: request.url)
        p.appliesMediaSelectionCriteriaAutomatically = false
        player = p
        let job = model.pending.removeValue(forKey: request.id)
        pending = job
        if let trivia = job?.trivia {
            let session = trivia.session
            status = trivia.summary
            observer = FactrackPlaybackObserver(player: p, track: session.track) { note = $0 }
            session.onChange = { track in
                Task { @MainActor in
                    observer?.track = track
                    status = trivia.summary
                }
            }
            // No server did the fitting: read this copy's subtitles from the stream as Plex makes it.
            if let playlist = job?.subtitlePlaylist {
                feed = HLSSubtitleFeed(playlist: playlist)
                    .start(fromMs: 0, position: { @MainActor in
                        let t = p.currentTime()
                        return t.isNumeric ? Int(t.seconds * 1000) : 0
                    }) { cues in
                        session.addCues(cues)
                    }
            }
        }
        p.play()
        // The subtitles are in the stream for fitting, not for showing: keep them off screen.
        Task { @MainActor in
            if let item = p.currentItem,
               let group = try? await item.asset.loadMediaSelectionGroup(for: .legible) {
                item.select(nil, in: group)
            }
        }
    }

    private func stop() {
        player?.pause()
        feed?.cancel()
        observer = nil
        pending?.trivia?.session.onChange = nil
        if let finish = pending?.finish { Task { await finish() } }
    }
}

struct VideoView: NSViewRepresentable {
    let player: AVPlayer

    func makeNSView(context: Context) -> AVPlayerView {
        let v = AVPlayerView()
        v.player = player
        v.controlsStyle = .floating
        v.showsFullScreenToggleButton = true
        return v
    }

    func updateNSView(_ v: AVPlayerView, context: Context) {}
}

struct MacNoteCard: View {
    let note: Note

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: "info.circle.fill").font(.title2).foregroundStyle(.yellow)
            VStack(alignment: .leading, spacing: 6) {
                Text(note.text)
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(.white)
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 8) {
                    if Factrack.unchecked(note) { Text(Factrack.uncheckedLabel).foregroundStyle(.orange) }
                    else if !note.reviewed { Text("Unreviewed").foregroundStyle(.orange) }
                    if let s = note.sources.first { Text(s.name) }
                    Text("Click for proof")
                }
                .font(.caption)
                .foregroundStyle(.white.opacity(0.7))
            }
        }
        .padding(16)
        .frame(maxWidth: 420, alignment: .leading)
        .background(.black.opacity(0.75), in: RoundedRectangle(cornerRadius: 14))
        .overlay(RoundedRectangle(cornerRadius: 14).stroke(.white.opacity(0.15)))
    }
}
