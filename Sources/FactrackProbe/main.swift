import AVFoundation
import Foundation
import Factrack
import FactrackPlex

// A headless check of playback + fitting against a real Plex server, for developers:
//
//   swift run FactrackProbe <ratingKey> [seconds to seek to, e.g. 480 2700 1200]
//
// It uses the Mac app's saved sign-in, plays the item muted with AVPlayer, follows the stream's subtitles,
// seeks around, and reports whether playback keeps going and how the notes line up. When it ends it stops
// the stream (Plex's subtitle choice is put back as soon as the stream starts).

setvbuf(stdout, nil, _IOLBF, 0)
let args = CommandLine.arguments.dropFirst()
guard let ratingKey = args.first else {
    print("usage: FactrackProbe <plex ratingKey> [seek seconds...]")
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
        var settings = TriviaSettings()
        settings.trackBase = defaults.string(forKey: "trackBase") ?? settings.trackBase
        let trivia = try await TriviaLoader.load(item: item, plex: server, app: settings)
        log("Trivia: \(trivia.summary)")
        let pb = try await server.playback(for: item, subtitlesFor: trivia.session.isFitted ? nil : "en")
        log("Stream: subtitles in stream = \(pb.subtitlesInStream); Plex's subtitle choice already put back")
        let player = AVPlayer(url: pb.url)
        player.isMuted = true
        player.appliesMediaSelectionCriteriaAutomatically = false
        let session = trivia.session
        let feed = pb.subtitlePlaylist != nil
            ? HLSSubtitleFeed(playlist: pb.subtitlePlaylist!).start(fromMs: 0, position: { @MainActor in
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

        await watch(25, "From the start")
        for s in seeks {
            await player.seek(to: CMTime(seconds: s, preferredTimescale: 600))
            log("Seeked to \(Int(s))s")
            await watch(25, "After seek to \(Int(s))s")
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
