#if canImport(AVFoundation)
import AVFoundation

/// Drop-in for AVPlayer apps: tells you whenever the note on screen changes.
///
///     let watcher = FactrackPlaybackObserver(player: player, track: fitted) { note in
///         overlay.show(note)   // nil when no note is showing
///     }
@MainActor
public final class FactrackPlaybackObserver {
    public private(set) weak var player: AVPlayer?
    public var track: Track { didSet { lastID = "\u{0}"; tick() } }
    /// Shift every note by this many milliseconds (positive shows notes later).
    public var offsetMs: Int = 0
    private var token: Any?
    private var lastID: String? = "\u{0}"
    private let onChange: (Note?) -> Void

    public init(player: AVPlayer, track: Track, interval: TimeInterval = 0.25, onChange: @escaping (Note?) -> Void) {
        self.player = player
        self.track = track
        self.onChange = onChange
        token = player.addPeriodicTimeObserver(forInterval: CMTime(seconds: interval, preferredTimescale: 600),
                                               queue: .main) { [weak self] _ in
            Task { @MainActor in self?.tick() }
        }
    }

    deinit {
        if let token, let player { player.removeTimeObserver(token) }
    }

    /// The note showing at the player's current position, if any.
    public var current: Note? {
        guard let player else { return nil }
        let t = player.currentTime()
        guard t.isNumeric else { return nil }
        return track.notes(at: Int(t.seconds * 1000) - offsetMs).first
    }

    private func tick() {
        let note = current
        if note?.id != lastID {
            lastID = note?.id
            onChange(note)
        }
    }
}
#endif
