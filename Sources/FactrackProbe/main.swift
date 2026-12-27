import AVFoundation
import Foundation
import Factrack
import FactrackMedia

// A headless check of playback + fitting against a real Plex server, for developers:
//
//   swift run FactrackProbe <ratingKey> [seconds to seek to, e.g. 480 2700 1200] [--mode early|keep|variant] [--watch seconds]
//
// Modes (how Plex's subtitle choice is handled):
//   early    put it back as soon as the stream starts, and play the stream's master playlist (the default)
//   keep     keep it selected until the stream stops
//   variant  put it back early, but play the video playlist read with the subtitles (no second master request)
//
// --clock instead checks the player's clock against the film after starting and seeking partway (ClockCheck.swift).
//
// It uses the Mac app's saved sign-in, plays the item muted with AVPlayer, follows the stream's subtitles,
// seeks around, and reports whether playback keeps going and how the notes line up. When it ends it stops
// the stream (Plex's subtitle choice is put back as soon as the stream starts).

setvbuf(stdout, nil, _IOLBF, 0)
var args = Array(CommandLine.arguments.dropFirst())
var mode = "early"
if let i = args.firstIndex(of: "--mode"), i + 1 < args.count {
    mode = args[i + 1]
    args.removeSubrange(i...(i + 1))
}
let clockCheck = args.contains("--clock")
args.removeAll { $0 == "--clock" }
var watchSeconds = 25
if let i = args.firstIndex(of: "--watch"), i + 1 < args.count {
    watchSeconds = Int(args[i + 1]) ?? 25
    args.removeSubrange(i...(i + 1))
}
guard let ratingKey = args.first, ["early", "keep", "variant"].contains(mode) else {
    print("usage: FactrackProbe <plex ratingKey> [seek seconds...] [--mode early|keep|variant] [--watch seconds]")
    exit(2)
}
let seeks = args.dropFirst().compactMap(Double.init)
let defaults = UserDefaults(suiteName: "io.github.cmgfender.factrack-player.mac")!
guard let data = defaults.data(forKey: "plexServer"),
      let server = try? JSONDecoder().decode(PlexServer.self, from: data) else {
    print("Sign in with the Mac app first (swift run FactrackMac).")
    exit(2)
}

func log(_ s: String) {
    let f = DateFormatter()
    f.dateFormat = "HH:mm:ss"
    print("[\(f.string(from: Date()))] \(s)")
}

@MainActor
func run() async {
    do {
        guard let item = try await server.metadata(ratingKey) else { log("No such item"); exit(1) }
        log("Item: \(item.title)")
        if clockCheck {
            try await ClockCheck(server: server, item: item, places: seeks).run()
            exit(0)
        }
        var settings = TriviaSettings()
        settings.trackBase = defaults.string(forKey: "trackBase") ?? settings.trackBase
        let trivia = try await TriviaLoader.load(item: item, plex: server, app: settings)
        log("Trivia: \(trivia.summary)")
        let pb = try await server.playback(for: item, subtitlesFor: trivia.session.isFitted ? nil : "en",
                                           keepSubtitleUntilFinish: mode == "keep")
        log("Mode \(mode). Stream: subtitles in stream = \(pb.subtitlesInStream), video playlist found = "
            + "\(pb.videoPlaylist != nil); Plex's subtitle choice "
            + (mode == "keep" ? "stays on until the stream stops" : "already put back"))
        let playURL = mode == "variant" ? (pb.videoPlaylist ?? pb.url) : pb.url
        let player = AVPlayer(url: playURL)
        player.isMuted = true
        player.appliesMediaSelectionCriteriaAutomatically = false
        let session = trivia.session
        var subs = pb.subtitlePlaylist.map { HLSSubtitleFeed(playlist: $0) }
        subs?.onLog = { s in Task { @MainActor in log("  subtitles: \(s)") } }
        let feed = subs != nil
            ? subs!.start(fromMs: 0, position: { @MainActor in
                let t = player.currentTime()
                return t.isNumeric ? Int(t.seconds * 1000) : 0
            }) { cues in session.addCues(cues) }
            : nil
        var shown: [String] = []
        let observer = FactrackPlaybackObserver(player: player, track: session.track) { note in
            if let note { shown.append(note.id); log("NOTE on screen at \(timecode(player)): \(note.text)") }
        }
        session.onChange = { track in Task { @MainActor in observer.track = track } }
        player.play()

        func watch(_ seconds: Int, _ label: String) async {
            let start = player.currentTime().seconds
            for _ in 0..<seconds {
                try? await Task.sleep(nanoseconds: 1_000_000_000)
            }
            let end = player.currentTime().seconds
            let st = session.stats
            log("\(label): \(String(format: "%.0f", start))s → \(String(format: "%.0f", end))s, "
                + "advanced \(String(format: "%.0f", end - start))s, status \(player.timeControlStatus.rawValue) "
                + "(2 = playing), error \(player.currentItem?.error?.localizedDescription ?? "none"); "
                + "fitted \(session.isFitted), matched \(st?.anchored ?? 0), notes ready \(session.track.notes.count)")
        }

        await watch(watchSeconds, "From the start")
        for s in seeks {
            await player.seek(to: CMTime(seconds: s, preferredTimescale: 600))
            log("Seeked to \(Int(s))s")
            await watch(watchSeconds, "After seek to \(Int(s))s")
        }
        log("Notes shown: \(shown)")
        log("Final: \(trivia.summary)")
        feed?.cancel()
        player.pause()
        await pb.finish()
        log("Stopped the stream. Done.")
    } catch {
        log("Failed: \(error.localizedDescription)")
    }
    exit(0)
}

@MainActor
func timecode(_ p: AVPlayer) -> String {
    let s = Int(p.currentTime().seconds)
    return String(format: "%d:%02d:%02d", s / 3600, s / 60 % 60, s % 60)
}

Task { @MainActor in await run() }
RunLoop.main.run()
