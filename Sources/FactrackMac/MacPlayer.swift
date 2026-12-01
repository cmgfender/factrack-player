import AVKit
import SwiftUI
import Factrack
import FactrackPlex

/// A player window: the video with the trivia note popping up top-right. Click the note for its proof.
struct MacPlayerWindow: View {
    @Environment(MacModel.self) private var model
    let request: PlayRequest
    @State private var player: AVPlayer?
    @State private var observer: FactrackPlaybackObserver?
    @State private var note: Note?
    @State private var proof: Note?
    @State private var trivia: Trivia?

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
        .navigationTitle(request.title + (trivia.map { " · " + $0.summary } ?? ""))
        .sheet(item: $proof) { MacProof(note: $0) }
        .onAppear(perform: start)
        .onDisappear {
            player?.pause()
            observer = nil
        }
    }

    private func start() {
        let p = AVPlayer(url: request.url)
        player = p
        trivia = model.pending.removeValue(forKey: request.id)
        if let track = trivia?.track {
            observer = FactrackPlaybackObserver(player: p, track: track) { note = $0 }
        }
        p.play()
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
                    if !note.reviewed { Text("Unreviewed").foregroundStyle(.orange) }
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
