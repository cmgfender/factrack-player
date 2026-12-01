import AVKit
import Observation
import SwiftUI
import Factrack

/// Full-screen playback with the Factrack overlay.
///
/// - The note pops up in the top-right corner, away from dialogue subtitles.
/// - Swipe down during playback for the "Trivia" panel: the current note's proof, with a QR code for the link.
/// - The transport bar's trivia menu switches Off / Light / Medium / Heavy on the fly.
struct PlayerScreen: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    let url: URL
    let trivia: Trivia?
    var startMs = 0
    /// The HLS stream carries the file's subtitles, for lining notes up without a server.
    var subtitlesInStream = false
    var finish: @Sendable () async -> Void = {}

    var body: some View {
        PlayerController(url: url, trivia: trivia, app: app, startMs: startMs, subtitlesInStream: subtitlesInStream,
                         finish: finish)
            .ignoresSafeArea()
            .onExitCommand { dismiss() }
    }
}

@Observable
final class OverlayModel {
    var note: Note?
    /// The last note shown, kept for the proof panel after it leaves the screen.
    var lastNote: Note?
    var enabled = true
    var status: String?
}

struct PlayerController: UIViewControllerRepresentable {
    let url: URL
    let trivia: Trivia?
    let app: AppModel
    let startMs: Int
    let subtitlesInStream: Bool
    let finish: @Sendable () async -> Void

    func makeCoordinator() -> Coordinator { Coordinator(app: app, trivia: trivia) }

    func makeUIViewController(context: Context) -> AVPlayerViewController {
        let vc = AVPlayerViewController()
        let player = AVPlayer(url: url)
        player.appliesMediaSelectionCriteriaAutomatically = false
        vc.player = player
        context.coordinator.finish = finish
        context.coordinator.attach(to: vc)
        if subtitlesInStream, let session = trivia?.session, !session.isFitted {
            // No server did the fitting: read this copy's subtitles from the stream as Plex makes it.
            context.coordinator.feed = HLSSubtitleFeed(master: url, language: app.language)
                .start(fromMs: startMs, position: { @MainActor in
                    let t = player.currentTime()
                    return t.isNumeric ? Int(t.seconds * 1000) : 0
                }) { cues in
                    session.addCues(cues)
                }
        }
        // The subtitles are in the stream for fitting, not for showing: keep them off screen.
        Task { @MainActor in
            if let item = player.currentItem,
               let group = try? await item.asset.loadMediaSelectionGroup(for: .legible) {
                item.select(nil, in: group)
            }
        }
        if startMs > 0 { player.seek(to: CMTime(value: CMTimeValue(startMs), timescale: 1000)) }
        player.play()
        return vc
    }

    func updateUIViewController(_ vc: AVPlayerViewController, context: Context) {}

    static func dismantleUIViewController(_ vc: AVPlayerViewController, coordinator: Coordinator) {
        vc.player?.pause()
        coordinator.observer = nil
        coordinator.feed?.cancel()
        coordinator.trivia?.session.onChange = nil
        let finish = coordinator.finish
        Task { await finish() }
    }

    @MainActor
    final class Coordinator: NSObject {
        let app: AppModel
        var trivia: Trivia?
        let overlay = OverlayModel()
        var observer: FactrackPlaybackObserver?
        var feed: Task<Void, Never>?
        var finish: @Sendable () async -> Void = {}
        weak var vc: AVPlayerViewController?
        private var hosts: [UIViewController] = []

        init(app: AppModel, trivia: Trivia?) {
            self.app = app
            self.trivia = trivia
            overlay.enabled = app.triviaOn
            overlay.status = trivia?.summary
        }

        func attach(to vc: AVPlayerViewController) {
            self.vc = vc
            guard let player = vc.player else { return }

            let host = UIHostingController(rootView: NoteOverlay(model: overlay))
            host.view.backgroundColor = .clear
            host.view.isUserInteractionEnabled = false
            if let content = vc.contentOverlayView {
                host.view.frame = content.bounds
                host.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
                content.addSubview(host.view)
            }
            let info = UIHostingController(rootView: TriviaInfoPanel(model: overlay))
            info.title = "Trivia"
            info.preferredContentSize = CGSize(width: 1920, height: 420)
            vc.customInfoViewControllers = [info]
            hosts = [host, info]

            if let trivia {
                observer = FactrackPlaybackObserver(player: player, track: trivia.session.track) { [weak self] note in
                    guard let self else { return }
                    self.overlay.note = self.overlay.enabled ? note : nil
                    if let note { self.overlay.lastNote = note }
                }
                trivia.session.onChange = { [weak self] track in
                    Task { @MainActor in
                        self?.observer?.track = track
                        self?.overlay.status = trivia.summary
                    }
                }
            }
            rebuildMenu()
        }

        func rebuildMenu() {
            guard let vc, trivia != nil else { return }
            var items: [UIMenuElement] = [
                UIAction(title: "Off", state: overlay.enabled ? .off : .on) { [weak self] _ in
                    self?.overlay.enabled = false
                    self?.overlay.note = nil
                    self?.rebuildMenu()
                },
            ]
            let canRelevel = trivia?.session.bundle != nil
            for level in Factrack.Level.allCases {
                let on = overlay.enabled && level == app.level
                items.append(UIAction(title: level.title, attributes: canRelevel || level == app.level ? [] : .disabled,
                                      state: on ? .on : .off) { [weak self] _ in self?.choose(level) })
            }
            let menu = UIMenu(title: "Trivia", image: UIImage(systemName: "text.bubble"),
                              options: .singleSelection, children: items)
            vc.transportBarCustomMenuItems = [menu]
        }

        private func choose(_ level: Factrack.Level) {
            overlay.enabled = true
            if level != app.level, let trivia, trivia.session.change(set: app.noteSet, level: level, lang: app.language) {
                app.level = level
            }
            rebuildMenu()
        }
    }
}

/// The pop-up note.
struct NoteOverlay: View {
    let model: OverlayModel

    var body: some View {
        VStack {
            HStack {
                Spacer()
                if let note = model.note {
                    NoteCard(note: note)
                        .transition(.move(edge: .trailing).combined(with: .opacity))
                }
            }
            Spacer()
        }
        .padding(.top, 70)
        .padding(.trailing, 90)
        .animation(.easeInOut(duration: 0.45), value: model.note?.id)
    }
}

struct NoteCard: View {
    let note: Note

    var body: some View {
        HStack(alignment: .top, spacing: 22) {
            Image(systemName: "info.circle.fill")
                .font(.system(size: 40))
                .foregroundStyle(.yellow)
            VStack(alignment: .leading, spacing: 12) {
                Text(note.text)
                    .font(.system(size: 34, weight: .semibold))
                    .foregroundStyle(.white)
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 12) {
                    if !note.reviewed { Text("Unreviewed").foregroundStyle(.orange) }
                    if let s = note.sources.first { Text(s.name) }
                    Text("Swipe down for proof")
                }
                .font(.system(size: 20))
                .foregroundStyle(.white.opacity(0.7))
            }
        }
        .padding(28)
        .frame(maxWidth: 780, alignment: .leading)
        .background(.black.opacity(0.72), in: RoundedRectangle(cornerRadius: 22))
        .overlay(RoundedRectangle(cornerRadius: 22).stroke(.white.opacity(0.12)))
    }
}

/// The "Trivia" tab when you swipe down during playback.
struct TriviaInfoPanel: View {
    let model: OverlayModel

    var body: some View {
        Group {
            if let note = model.note ?? model.lastNote {
                ScrollView { ProofView(note: note) }
            } else {
                VStack(spacing: 16) {
                    Text("No trivia yet. Notes appear in the top-right corner as you watch.")
                    if let s = model.status { Text(s).foregroundStyle(.secondary) }
                }
                .font(.callout)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }
}

// MARK: - Demo

struct DemoPlayerScreen: View {
    var body: some View {
        PlayerScreen(url: Samples.demoVideo,
                     trivia: Samples.demo)
    }
}

/// The Shawshank sample's notes and their proof, without Plex (for screenshots and quick checks).
struct DemoNotesView: View {
    @State private var proof: Note?
    private var track: Track? {
        Samples.bundle(imdb: "tt0111161", season: nil, episode: nil)
            .map { Factrack.compile($0, set: .all, level: .heavy) }
    }

    var body: some View {
        ScrollView {
            if let track {
                Text(track.title ?? "").font(.largeTitle.bold())
                NotesList(track: track)
            }
        }
        .padding(60)
        .onAppear {
            if ProcessInfo.processInfo.arguments.contains("-demo-proof") { proof = track?.notes.first }
        }
        .sheet(item: $proof) { ProofView(note: $0) }
    }
}
