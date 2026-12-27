import AVFoundation
import Foundation
import Factrack
import FactrackMedia

/// Does the player's clock agree with the film when Plex repackages it (Direct Stream) and playback starts partway?
///
///   swift run FactrackProbe <ratingKey> --clock [places in seconds, e.g. 5590 2700]
///
/// Plex restarts the stream at the keyframe before the place asked for. If Apple's player puts that first piece at its
/// slot in the playlist, its clock runs ahead of the picture, and everything timed from it comes early. This plays
/// each place muted for half a minute and compares, for every subtitle line the stream carries, the player's clock
/// with the line's time in the file's own subtitles. It also reads where the playing run begins in the playlist and
/// the time written in that piece. It reports nothing to Plex about what was watched, and stops the stream at the end.
@MainActor
final class ClockCheck: NSObject, AVPlayerItemLegibleOutputPushDelegate {
    private let server: PlexServer
    private let item: PlexItem
    private let places: [Double]
    private var film: [(ms: Int, text: String)] = []
    private var leads: [Double] = []
    private var last = ""

    init(server: PlexServer, item: PlexItem, places: [Double]) {
        self.server = server; self.item = item; self.places = places.isEmpty ? [600] : places
    }

    private struct Piece { let start: Double, length: Double, url: URL }

    func run() async throws {
        let part = item.media?.first?.parts?.first
        let streams = part?.streams ?? []
        guard let sub = streams.first(where: { $0.isDialogue && ["srt", "subrip"].contains($0.codec ?? "")
            && ["en", "eng"].contains($0.languageCode ?? "") }), let subID = sub.id, let partID = part?.id else {
            log("No English text subtitles in this file, so there is nothing to compare the clock with."); return
        }
        if let body = await server.dialogueSubtitles(for: item, lang: "en") {
            film = Factrack.parseSubtitles(body).map { ($0.startMs, Self.words($0.text)) }
        }
        log("The file's own subtitles: \(film.count) lines")

        let session = UUID().uuidString
        let start = stream("start.m3u8", session: session, subtitle: subID, offset: places[0])
        let before = streams.first { $0.streamType == 3 && ($0.selected ?? false) }?.id ?? 0
        if before != subID { try await server.selectSubtitle(part: partID, stream: subID) }
        var pieces: [Piece] = []
        do {
            _ = try await URLSession.shared.data(from: stream("decision", session: session, subtitle: subID, offset: places[0]))
            pieces = try await playlist(master: start)
        } catch {
            if before != subID { try? await server.selectSubtitle(part: partID, stream: before) }
            throw error
        }
        if before != subID { try? await server.selectSubtitle(part: partID, stream: before) }
        let lengths = pieces.map(\.length)
        log("Video playlist: \(pieces.count) pieces, \(lengths.min() ?? 0) to \(lengths.max() ?? 0) s long, "
            + "\(Int((pieces.last.map { $0.start + $0.length }) ?? 0)) s in all; first ones \(lengths.prefix(6))")

        let playing = AVPlayerItem(url: start)
        let output = AVPlayerItemLegibleOutput(mediaSubtypesForNativeRepresentation: [])
        output.setDelegate(self, queue: .main)
        output.suppressesPlayerRendering = true
        playing.add(output)
        let player = AVPlayer(playerItem: playing)
        player.isMuted = true
        player.appliesMediaSelectionCriteriaAutomatically = false
        for _ in 0..<60 where playing.status == .unknown { try? await Task.sleep(for: .milliseconds(500)) }
        guard playing.status == .readyToPlay else {
            log("The stream didn't open: \(playing.error?.localizedDescription ?? "no answer in 30 s")"); await stop(session); return
        }
        if let g = try? await playing.asset.loadMediaSelectionGroup(for: .legible), let o = g.options.first {
            playing.select(o, in: g)
        }
        for place in places {
            leads = []; last = ""
            await player.seek(to: CMTime(seconds: place, preferredTimescale: 600), toleranceBefore: .zero,
                              toleranceAfter: CMTime(value: 2, timescale: 1))
            player.play()
            log("At \(Int(place)) s:")
            for second in 0..<35 {
                try? await Task.sleep(for: .seconds(1))
                if second == 8 { await runStart(playing, pieces) }
            }
            player.pause()
            let sorted = leads.sorted()
            log(sorted.isEmpty ? "  no line could be matched"
                : String(format: "  the player's clock is ahead of the film by %.2f s (%d lines, %.2f to %.2f)",
                         sorted[sorted.count / 2], sorted.count, sorted[0], sorted[sorted.count - 1]))
        }
        await stop(session)
        log("Stopped the stream. Done.")
    }

    nonisolated func legibleOutput(_ output: AVPlayerItemLegibleOutput, didOutputAttributedStrings strings: [NSAttributedString],
                                   nativeSampleBuffers: [Any], forItemTime itemTime: CMTime) {
        let text = strings.map(\.string).joined(separator: " "), at = itemTime.seconds
        MainActor.assumeIsolated { line(text, at) }
    }

    private func line(_ text: String, _ at: Double) {
        let said = Self.words(text)
        guard said.count > 5, said != last else { return }
        last = said
        guard let match = film.filter({ $0.text == said }).min(by: { abs(Double($0.ms) / 1000 - at) < abs(Double($1.ms) / 1000 - at) }),
              abs(Double(match.ms) / 1000 - at) < 30 else { return }
        let lead = at - Double(match.ms) / 1000
        leads.append(lead)
        log(String(format: "  \"%@\" shown at %.2f on the player's clock, %.2f in the file: %+.2f s",
                   String(said.prefix(30)), at, Double(match.ms) / 1000, lead))
    }

    /// Where the run now playing begins on the player's clock, and the time written in the piece it begins with.
    private func runStart(_ playing: AVPlayerItem, _ pieces: [Piece]) async {
        let now = playing.currentTime().seconds
        guard let range = playing.loadedTimeRanges.map(\.timeRangeValue).first(where: { $0.start.seconds <= now + 1 && $0.end.seconds >= now }) else {
            log("  nothing loaded around \(now)"); return
        }
        let begins = range.start.seconds
        guard let i = pieces.lastIndex(where: { $0.start <= begins + 0.3 }) else { return }
        log(String(format: "  the run playing begins at %.3f; piece %d sits at %.3f (%.3f s long)",
                   begins, i, pieces[i].start, pieces[i].length))
        for j in i..<min(i + 3, pieces.count) {
            var req = URLRequest(url: pieces[j].url, timeoutInterval: 20)
            req.setValue("bytes=0-65535", forHTTPHeaderField: "Range")
            guard let (data, resp) = try? await URLSession.shared.data(for: req) else { log("  piece \(j): no answer"); continue }
            let times = Self.decodeTimes(data).map { "track \($0.track): \($0.time)" }.joined(separator: ", ")
            log("  piece \(j) at \(pieces[j].start): HTTP \((resp as? HTTPURLResponse)?.statusCode ?? 0), \(data.count) bytes, start times \(times)")
        }
    }

    /// Each track's `tfdt` in the first piece of a fragmented MP4 (in the track's own units).
    static func decodeTimes(_ d: Data) -> [(track: UInt32, time: UInt64)] {
        let b = [UInt8](d)
        func u32(_ i: Int) -> UInt64 { i + 4 <= b.count ? b[i..<i + 4].reduce(0) { $0 << 8 | UInt64($1) } : 0 }
        var out: [(UInt32, UInt64)] = []
        var track: UInt32 = 0
        func walk(_ from: Int, _ to: Int) {
            var i = from
            while i + 8 <= min(to, b.count) {
                let size = Int(u32(i)), kind = String(decoding: b[i + 4..<i + 8], as: UTF8.self)
                guard size >= 8 else { return }
                switch kind {
                case "moof", "traf": walk(i + 8, i + size)
                case "tfhd": track = UInt32(u32(i + 12))
                case "tfdt": out.append((track, i + 8 < b.count && b[i + 8] == 1 ? u32(i + 12) << 32 | u32(i + 16) : u32(i + 12)))
                default: break
                }
                i += size
            }
        }
        walk(0, b.count)
        return out
    }

    private func playlist(master: URL) async throws -> [Piece] {
        let top = try await text(master)
        guard let line = top.split(whereSeparator: \.isNewline).map(String.init).first(where: { !$0.hasPrefix("#") && !$0.isEmpty }),
              let url = URL(string: line, relativeTo: master)?.absoluteURL else { return [] }
        let body = try await text(url)
        for l in body.split(whereSeparator: \.isNewline) where l.hasPrefix("#EXT") && !l.hasPrefix("#EXTINF") {
            log("  playlist says \(l.prefix(60))")
        }
        if let map = body.split(whereSeparator: \.isNewline).first(where: { $0.hasPrefix("#EXT-X-MAP") }),
           let name = map.split(separator: "\"").dropFirst().first, let u = URL(string: String(name), relativeTo: url),
           let (data, _) = try? await URLSession.shared.data(from: u.absoluteURL) {
            log("  header: \(data.count) bytes, timescales \(Self.timescales(data))")
        }
        var out: [Piece] = [], t = 0.0, length: Double?
        for raw in body.split(whereSeparator: \.isNewline).map(String.init) {
            if raw.hasPrefix("#EXTINF:") { length = Double(raw.dropFirst(8).split(separator: ",").first ?? "") }
            else if !raw.hasPrefix("#"), let d = length, let u = URL(string: raw, relativeTo: url) {
                out.append(Piece(start: t, length: d, url: u.absoluteURL)); t += d; length = nil
            }
        }
        return out
    }

    /// The `mdhd` timescales, in track order.
    static func timescales(_ d: Data) -> [UInt32] {
        let b = [UInt8](d), tag = Array("mdhd".utf8)
        guard b.count > 32 else { return [] }
        return (0..<b.count - 32).compactMap { i in
            guard Array(b[i..<i + 4]) == tag else { return nil }
            let at = i + (b[i + 4] == 1 ? 24 : 16)
            return b[at..<at + 4].reduce(0) { $0 << 8 | UInt32($1) }
        }
    }

    private func text(_ url: URL) async throws -> String {
        let (data, resp) = try await URLSession.shared.data(from: url)
        if let http = resp as? HTTPURLResponse, http.statusCode != 200 { throw PlexError.http(http.statusCode, "the playlist") }
        return String(decoding: data, as: UTF8.self)
    }

    /// The same request the Apple TV app makes for Direct Stream.
    private func stream(_ call: String, session: String, subtitle: Int, offset: Double) -> URL {
        var c = URLComponents(string: server.uri + "/video/:/transcode/universal/\(call)")!
        c.queryItems = [
            .init(name: "path", value: "/library/metadata/\(item.ratingKey)"),
            .init(name: "mediaIndex", value: "0"), .init(name: "partIndex", value: "0"),
            .init(name: "protocol", value: "hls"), .init(name: "fastSeek", value: "1"),
            .init(name: "directPlay", value: "0"), .init(name: "directStream", value: "1"),
            .init(name: "directStreamAudio", value: "1"), .init(name: "videoQuality", value: "100"),
            .init(name: "maxVideoBitrate", value: "200000"), .init(name: "videoResolution", value: "3840x2160"),
            .init(name: "session", value: session), .init(name: "X-Plex-Session-Identifier", value: session),
            .init(name: "X-Plex-Token", value: server.token), .init(name: "X-Plex-Client-Identifier", value: server.clientID),
            .init(name: "X-Plex-Product", value: PlexHeaders.product),
            .init(name: "X-Plex-Platform", value: PlexHeaders.transcodePlatform),
            .init(name: "X-Plex-Device", value: PlexHeaders.device),
            .init(name: "X-Plex-Client-Profile-Extra", value:
                "add-transcode-target(type=videoProfile&context=streaming&protocol=hls&container=mp4"
                + "&videoCodec=hevc,h264&audioCodec=eac3,ac3,aac&replace=true)"
                + "+add-limitation(scope=videoAudioCodec&scopeName=eac3&type=upperBound&name=audio.channels&value=8)"
                + "+add-transcode-target(type=subtitleProfile&context=streaming&protocol=hls&container=webvtt&subtitleCodec=webvtt)"),
            .init(name: "offset", value: String(format: "%.3f", offset)),
            .init(name: "subtitles", value: "auto"), .init(name: "advancedSubtitles", value: "text"),
            .init(name: "subtitleStreamID", value: "\(subtitle)"),
        ]
        return c.url!
    }

    private func stop(_ session: String) async {
        var c = URLComponents(string: server.uri + "/video/:/transcode/universal/stop")!
        c.queryItems = [.init(name: "session", value: session), .init(name: "X-Plex-Token", value: server.token),
                        .init(name: "X-Plex-Client-Identifier", value: server.clientID)]
        _ = try? await URLSession.shared.data(from: c.url!)
    }

    private static func words(_ s: String) -> String {
        s.lowercased().replacingOccurrences(of: "<[^>]*>", with: " ", options: .regularExpression)
            .split { !$0.isLetter && !$0.isNumber && $0 != "'" }.joined(separator: " ")
    }
}
