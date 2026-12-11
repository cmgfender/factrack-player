import Foundation

/// Reads the WebVTT subtitle track of an HLS stream, piece by piece, for fitting notes while the stream plays.
///
/// Many servers (Plex among them) only hand out a film's embedded text subtitles inside the HLS stream they make
/// while it plays. This follows that subtitle playlist and hands every segment's cues to you as it arrives:
///
///     let feed = HLSSubtitleFeed(master: hlsURL, language: "en")
///     let task = feed.start(fromMs: 0) { cues in session.addCues(cues) }
///     // task.cancel() when playback stops
public struct HLSSubtitleFeed: Sendable {
    public var master: URL
    /// Preferred subtitle language (e.g. "en"); the first subtitle track is used when none matches.
    public var language: String?
    /// Added to every cue time. HLS WebVTT segments carry times relative to the stream's start in most players
    /// (Plex included), so the default is 0.
    public var offsetMs: Int
    /// With a `position`, read at most this far ahead of playback. Kept short: a server making the stream as it
    /// plays (Plex) may start it over at a piece asked for far beyond what it has made.
    public var maxAheadMs = 60_000
    /// With a `position`, an empty piece counts as "no dialogue here" only once playback is this far past it
    /// (before that it may just not be made yet).
    public var settleMs = 10_000
    public var session: URLSession
    /// Optional: told what the feed is doing (playlist found, pieces read, failures), for troubleshooting.
    public var onLog: (@Sendable (String) -> Void)?

    /// The subtitle playlist itself, when already known (skips reading the master playlist).
    public var playlist: URL?

    public init(master: URL, language: String? = nil, offsetMs: Int = 0, session: URLSession = .shared) {
        self.master = master; self.language = language; self.offsetMs = offsetMs; self.session = session
    }

    public init(playlist: URL, offsetMs: Int = 0, session: URLSession = .shared) {
        self.master = playlist; self.playlist = playlist; self.offsetMs = offsetMs; self.session = session
    }

    struct Segment { let startMs: Int; let endMs: Int; let url: URL }

    /// The subtitle playlist's URL, or nil when the stream has no subtitle track.
    public func subtitlePlaylist() async throws -> URL? {
        try await renditions().subtitles
    }

    /// The master playlist's subtitle playlist and its first video variant (either may be nil).
    ///
    /// Playing the variant directly, instead of the master URL, avoids asking the server for the master a second
    /// time: some servers (Plex) start the stream over when the master is asked for again.
    public func renditions() async throws -> (subtitles: URL?, video: URL?) {
        let text = try await get(master)
        var video: URL?
        var afterStreamInf = false
        for raw in text.components(separatedBy: .newlines) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("#EXT-X-STREAM-INF") { afterStreamInf = true; continue }
            if afterStreamInf, !line.isEmpty, !line.hasPrefix("#") {
                video = URL(string: line, relativeTo: master)?.absoluteURL
                break
            }
        }
        var options: [(lang: String, uri: String)] = []
        for line in text.components(separatedBy: .newlines) where line.hasPrefix("#EXT-X-MEDIA:") {
            let attrs = Self.attributes(String(line.dropFirst("#EXT-X-MEDIA:".count)))
            guard attrs["TYPE"] == "SUBTITLES", let uri = attrs["URI"] else { continue }
            options.append(((attrs["LANGUAGE"] ?? "").lowercased(), uri))
        }
        guard !options.isEmpty else { return (nil, video) }
        let want = language.map { Self.languageCodes($0) } ?? []
        let pick = options.first { want.contains($0.lang) } ?? options[0]
        return (URL(string: pick.uri, relativeTo: master)?.absoluteURL, video)
    }

    /// Fetch segments in order from the one playing at `fromMs`, calling `onCues` for each. Segments the server
    /// hasn't made yet are retried until they appear. Runs until the end of the stream or until cancelled.
    ///
    /// Pass `position` (the player's time in ms) so the feed follows seeks: when playback jumps past the piece it's
    /// on, it jumps too, instead of asking the server for parts of the film nobody is watching.
    @discardableResult
    public func start(fromMs: Int = 0, position: (@Sendable () async -> Int)? = nil,
                      onCues: @escaping @Sendable ([Cue]) -> Void) -> Task<Void, Never> {
        Task {
            let log = onLog ?? { _ in }
            guard let playlistURL = try? await (playlist != nil ? playlist : subtitlePlaylist()) else {
                log("no subtitle playlist")
                return
            }
            var next = 0
            var positioned = false
            var done = Set<Int>()
            while !Task.isCancelled {
                let listed: ([Segment], Bool)
                do { listed = try await segmentList(playlistURL) } catch {
                    log("subtitle playlist failed: \(Self.describe(error))")
                    try? await Task.sleep(nanoseconds: 3_000_000_000)
                    continue
                }
                let (segments, ended) = listed
                if !positioned { log("subtitle playlist: \(segments.count) pieces, complete \(ended)") }
                if !positioned {
                    next = segments.firstIndex(where: { $0.endMs > fromMs }) ?? 0
                    positioned = true
                }
                var tries = 0
                while next < segments.count && !Task.isCancelled {
                    if done.contains(next) { next += 1; continue }
                    if let position {
                        let now = await position()
                        let seg = segments[next]
                        let behind = seg.endMs < now - 30_000, ahead = seg.startMs > now + maxAheadMs
                        if behind || ahead {
                            // Playback jumped (either way), or we fell behind: carry on from the first piece not
                            // read yet at or after the one now playing.
                            let j = segments.firstIndex(where: { $0.endMs > now }) ?? next
                            let k = segments.indices[j...].first { !done.contains($0) } ?? segments.count
                            if behind ? k > next : k < next {
                                next = k
                                tries = 0
                                continue
                            }
                            // Far enough ahead of playback: wait for it to catch up. (This used to jump back to the
                            // piece playing, skip the pieces already read and land here again, a loop with no pause
                            // that kept a core and the main thread busy for as long as the feed stayed ahead.)
                            if ahead {
                                try? await Task.sleep(nanoseconds: 2_000_000_000)
                                continue
                            }
                        }
                    }
                    let seg = segments[next]
                    let fetched: String?
                    do { fetched = try await get(seg.url) } catch {
                        fetched = nil
                        if tries % 10 == 0 { log("piece \(next) (\(seg.startMs / 1000)s) failed: \(Self.describe(error))") }
                    }
                    if let body = fetched {
                        var cues = Factrack.parseSubtitles(body)
                        if cues.isEmpty, let position, seg.endMs > (await position()) - settleMs {
                            // Some servers (Plex) answer an empty piece for one they haven't made yet. Trust an
                            // empty piece only once playback is well past it; until then, ask again.
                            try? await Task.sleep(nanoseconds: 1_000_000_000)
                            continue
                        }
                        if !cues.isEmpty {
                            log("piece \(next) (\(seg.startMs / 1000)s): \(cues.count) cues, first at "
                                + "\(cues[0].startMs / 1000)s: \(cues[0].text.prefix(40))")
                        }
                        if offsetMs != 0 {
                            cues = cues.map { Cue(startMs: $0.startMs + offsetMs, endMs: $0.endMs + offsetMs,
                                                  text: $0.text, lines: $0.lines) }
                        }
                        if !cues.isEmpty { onCues(cues) }
                        done.insert(next)
                        next += 1
                        tries = 0
                    } else {
                        // Not made yet: wait and ask again (rechecking where playback is first).
                        tries += 1
                        if tries > 60 { next += 1; tries = 0 }  // give up on this piece after about two minutes
                        try? await Task.sleep(nanoseconds: 2_000_000_000)
                    }
                }
                if ended && next >= segments.count { return }
                try? await Task.sleep(nanoseconds: 5_000_000_000)  // a live playlist: look for new pieces
            }
        }
    }

    func segmentList(_ url: URL) async throws -> ([Segment], Bool) {
        let text = try await get(url)
        var segments: [Segment] = []
        var t = 0.0
        var duration: Double?
        for raw in text.components(separatedBy: .newlines) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("#EXTINF:") {
                duration = Double(line.dropFirst(8).split(separator: ",").first ?? "") ?? 0
            } else if !line.isEmpty, !line.hasPrefix("#"), let d = duration, let u = URL(string: line, relativeTo: url) {
                segments.append(Segment(startMs: Int(t * 1000), endMs: Int((t + d) * 1000), url: u.absoluteURL))
                t += d
                duration = nil
            }
        }
        return (segments, text.contains("#EXT-X-ENDLIST"))
    }

    func get(_ url: URL) async throws -> String {
        var req = URLRequest(url: url, timeoutInterval: 30)
        req.setValue("factrack-swift", forHTTPHeaderField: "User-Agent")
        let (data, resp) = try await session.data(for: req)
        if let http = resp as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            throw FactrackError.http(http.statusCode)
        }
        return String(decoding: data, as: UTF8.self)
    }

    /// An error without its URL (stream URLs can carry sign-in tokens).
    static func describe(_ error: Error) -> String {
        if let e = error as? URLError { return "network error \(e.code.rawValue)" }
        return error.localizedDescription
    }

    static func attributes(_ s: String) -> [String: String] {
        var out: [String: String] = [:]
        var key = "", value = "", inKey = true, quoted = false
        func flush() {
            if !key.isEmpty { out[key.trimmingCharacters(in: .whitespaces)] = value }
            key = ""; value = ""; inKey = true
        }
        for ch in s {
            if inKey {
                if ch == "=" { inKey = false } else if ch != "," { key.append(ch) }
            } else if ch == "\"" {
                quoted.toggle()
            } else if ch == "," && !quoted {
                flush()
            } else {
                value.append(ch)
            }
        }
        flush()
        return out
    }

    /// The codes a language goes by in streams: "en" also matches "eng", and the other way round.
    public static func languageCodes(_ lang: String) -> Set<String> {
        let l = lang.lowercased()
        let map = ["en": "eng", "es": "spa", "fr": "fre", "de": "ger", "it": "ita", "ja": "jpn", "pt": "por",
                   "nl": "dut", "sv": "swe", "da": "dan", "fi": "fin", "no": "nor", "ru": "rus", "zh": "chi",
                   "ko": "kor", "pl": "pol"]
        var out: Set<String> = [l]
        if let three = map[l] { out.insert(three) }
        if let two = map.first(where: { $0.value == l })?.key { out.insert(two) }
        return out
    }
}
