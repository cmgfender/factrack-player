import Foundation

extension Factrack {
    public static let defaultPrefix = "\u{24D8} "
    static let lineWidth = 42
    static let linesPerPage = 2

    // MARK: - Reading subtitles

    private static let timeRE = try! NSRegularExpression(pattern: #"(?:(\d+):)?(\d{2}):(\d{2})[,.](\d{1,3})"#)
    private static let tagsRE = try! NSRegularExpression(pattern: #"<[^>]+>|\{\\[^}]*\}"#)
    /// The whitespace the spec trims (SPEC 6.1): Python's str.strip() set.
    static let ws = CharacterSet(charactersIn: "\t\n\u{0B}\u{0C}\r \u{A0}\u{1680}\u{2028}\u{2029}\u{202F}\u{205F}\u{3000}\u{FEFF}")
        .union(CharacterSet(charactersIn: Unicode.Scalar(UInt32(0x2000))!...Unicode.Scalar(UInt32(0x200A))!))
    private static let wsClass = #"[\t\n\x{0B}\x{0C}\r \x{A0}\x{1680}\x{2000}-\x{200A}\x{2028}\x{2029}\x{202F}\x{205F}\x{3000}\x{FEFF}]"#
    private static let blockRE = try! NSRegularExpression(pattern: #"\r?\n"# + wsClass + #"*\r?\n"#)

    private static func pyStrip(_ s: String) -> String { s.trimmingCharacters(in: ws) }

    private static func ms(from line: String) -> Int? {
        let ns = line as NSString
        guard let m = timeRE.firstMatch(in: line, range: NSRange(location: 0, length: ns.length)) else { return nil }
        func g(_ i: Int) -> String {
            let r = m.range(at: i)
            return r.location == NSNotFound ? "" : ns.substring(with: r)
        }
        let frac = g(4).padding(toLength: 3, withPad: "0", startingAt: 0)
        let h = Int(g(1)) ?? 0
        guard let mi = Int(g(2)), let s = Int(g(3)), let f = Int(frac) else { return nil }
        return ((h * 60 + mi) * 60 + s) * 1000 + f
    }

    private static let entities: [String: String] = [
        "&amp;": "&", "&lt;": "<", "&gt;": ">", "&quot;": "\"", "&apos;": "'", "&nbsp;": "\u{00A0}",
        "&lrm;": "\u{200E}", "&rlm;": "\u{200F}",
    ]
    private static let entityRE = try! NSRegularExpression(pattern: #"&(?:#[xX][0-9A-Fa-f]+|#[0-9]+|[A-Za-z]+);"#)

    static func decodeEntities(_ s: String) -> String {
        guard s.contains("&") else { return s }
        let ns = s as NSString
        var out = ""
        var loc = 0
        for m in entityRE.matches(in: s, range: NSRange(location: 0, length: ns.length)) {
            out += ns.substring(with: NSRange(location: loc, length: m.range.location - loc))
            let ent = ns.substring(with: m.range)
            if let named = entities[ent] {
                out += named
            } else if ent.hasPrefix("&#") {
                let body = ent.dropFirst(2).dropLast()
                let v = body.hasPrefix("x") || body.hasPrefix("X") ? UInt32(body.dropFirst(), radix: 16) : UInt32(body)
                if let v, let u = Unicode.Scalar(v) { out.unicodeScalars.append(u) } else { out += ent }
            } else {
                out += ent
            }
            loc = m.range.location + m.range.length
        }
        return out + ns.substring(from: loc)
    }

    /// A copy's dialogue subtitles, from SubRip (.srt) or WebVTT (.vtt) text, tags removed.
    /// Works on a whole file or on one piece of a stream (an HLS WebVTT segment).
    /// In an HLS WebVTT segment, `X-TIMESTAMP-MAP=LOCAL:L,MPEGTS:M` moves every cue by `-L + floor((M - tsZero) / 90)`.
    public static func parseSubtitles(_ text: String, tsZero: Int = 900_000) -> [Cue] { parseSRT(text, tsZero: tsZero) }

    private static let fullTimeRE = try! NSRegularExpression(pattern: #"^(?:(\d+):)?(\d{2}):(\d{2})[,.](\d{1,3})$"#)

    /// The shift an HLS WebVTT segment's `X-TIMESTAMP-MAP` header gives its cue times (SPEC 6.1), in milliseconds.
    /// `header` is the first block of the WebVTT text.
    static func timestampShift(_ header: String, tsZero: Int) -> Int {
        for raw in header.components(separatedBy: "\n") {
            let line = pyStrip(raw.hasSuffix("\r") ? String(raw.dropLast()) : raw)
            guard line.hasPrefix("X-TIMESTAMP-MAP=") else { continue }
            var local: Int?, mpegts: Int?
            for part in line.dropFirst("X-TIMESTAMP-MAP=".count).components(separatedBy: ",") {
                let kv = part.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
                let k = pyStrip(kv[0]), v = kv.count > 1 ? pyStrip(kv[1]) : ""
                if k == "LOCAL",
                   fullTimeRE.firstMatch(in: v, range: NSRange(location: 0, length: (v as NSString).length)) != nil {
                    local = ms(from: v)
                } else if k == "MPEGTS", !v.isEmpty, v.allSatisfy({ $0.isASCII && $0.isNumber }) {
                    mpegts = Int(v)
                }
            }
            if let local, let mpegts { return floorDiv(mpegts - tsZero, 90) - local }
        }
        return 0
    }

    /// A copy's dialogue subtitles, from SubRip (.srt) or WebVTT (.vtt) text, tags removed.
    public static func parseSRT(_ text: String, tsZero: Int = 900_000) -> [Cue] {
        var t = text
        if t.unicodeScalars.first == "\u{FEFF}" { t.unicodeScalars.removeFirst() }
        let isVTT = t.hasPrefix("WEBVTT")
        t = pyStrip(t)
        let ns = t as NSString
        var blocks: [String] = []
        var loc = 0
        for m in blockRE.matches(in: t, range: NSRange(location: 0, length: ns.length)) {
            blocks.append(ns.substring(with: NSRange(location: loc, length: m.range.location - loc)))
            loc = m.range.location + m.range.length
        }
        blocks.append(ns.substring(from: loc))
        let shift = isVTT ? timestampShift(blocks[0], tsZero: tsZero) : 0

        var cues: [Cue] = []
        for block in blocks {
            let lines = block.components(separatedBy: "\n")
                .map { $0.hasSuffix("\r") ? String($0.dropLast()) : $0 }
                .filter { !pyStrip($0).isEmpty }
            guard let ti = lines.firstIndex(where: { $0.contains("-->") }) else { continue }
            let parts = lines[ti].components(separatedBy: "-->")
            let rest = parts.dropFirst().joined(separator: "-->")
            guard let start = ms(from: parts[0]), let end = ms(from: rest) else { continue }
            let body = lines[(ti + 1)...].map { ln -> String in
                let nsl = ln as NSString
                let stripped = tagsRE.stringByReplacingMatches(in: ln, range: NSRange(location: 0, length: nsl.length),
                                                               withTemplate: "")
                return pyStrip(isVTT ? decodeEntities(stripped) : stripped)
            }.filter { !$0.isEmpty }
            if !body.isEmpty {
                cues.append(Cue(startMs: max(0, start + shift), endMs: max(0, end + shift), text: body.joined(separator: " "), lines: body))
            }
        }
        return cues
    }

    // MARK: - Writing subtitles

    static func fmt(_ ms: Int) -> String {
        let v = max(0, ms)
        let h = v / 3_600_000, m = (v % 3_600_000) / 60_000, s = (v % 60_000) / 1000, r = v % 1000
        return String(format: "%02d:%02d:%02d,%03d", h, m, s, r)
    }

    /// Collapse every run of whitespace to one space and trim.
    static func clean(_ text: String) -> String {
        var out = String.UnicodeScalarView()
        var pendingSpace = false
        for s in text.unicodeScalars {
            if s.properties.isWhitespace || (0x1C...0x1F).contains(s.value) {
                pendingSpace = !out.isEmpty
            } else {
                if pendingSpace { out.append(" ") }
                pendingSpace = false
                out.append(s)
            }
        }
        return String(out)
    }

    private static func len(_ s: String) -> Int { s.unicodeScalars.count }

    static func wrap(_ text: String, width: Int = lineWidth) -> [String] {
        var lines: [String] = []
        var line = ""
        for word in text.components(separatedBy: " ") {
            if line.isEmpty {
                line = word
            } else if len(line) + 1 + len(word) <= width {
                line += " " + word
            } else {
                lines.append(line)
                line = word
            }
        }
        if !line.isEmpty { lines.append(line) }
        return lines
    }

    static func pages(_ text: String) -> [[String]] {
        let lines = wrap(text)
        if lines.count <= 1 { return lines.isEmpty ? [[""]] : [lines] }
        let target = 2 * ((lines.count + linesPerPage - 1) / linesPerPage)
        var best = lines
        for width in stride(from: lineWidth, through: 1, by: -1) {
            let cand = wrap(text, width: width)
            if cand.count == target { best = cand; break }
            if cand.count > target { break }
        }
        return stride(from: 0, to: best.count, by: linesPerPage).map { Array(best[$0..<min($0 + linesPerPage, best.count)]) }
    }

    static func splitDuration(start: Int, duration: Int, pages: [[String]]) -> [(Int, Int)] {
        let sizes = pages.map { $0.reduce(0) { $0 + len($1) } }
        let sum = sizes.reduce(0, +)
        let total = sum == 0 ? 1 : sum
        var spans: [(Int, Int)] = []
        var acc = 0
        for (i, size) in sizes.enumerated() {
            let s = start + floorDiv(duration * acc, total)
            acc += size
            let e = i == sizes.count - 1 ? start + duration : start + floorDiv(duration * acc, total)
            spans.append((s, e))
        }
        return spans
    }

    static func notePages(_ track: Track, prefix: String) -> [(Int, Int, [String])] {
        var out: [(Int, Int, [String])] = []
        for note in track.notes.sorted(by: byStartThenID) {
            let text = pyStrip(prefix).isEmpty ? clean(note.text) : clean(prefix + clean(note.text))
            let pl = pages(text)
            for ((s, e), page) in zip(splitDuration(start: note.startMs, duration: note.durationMs, pages: pl), pl) {
                out.append((s, e, page))
            }
        }
        return out
    }

    /// The track as an .srt file, exactly per the spec.
    public static func toSRT(_ track: Track, prefix: String = defaultPrefix, positionTop: Bool = false) -> String {
        notePages(track, prefix: prefix).enumerated().map { i, p in
            var body = p.2.joined(separator: "\n")
            if positionTop { body = "{\\an8}" + body }
            return "\(i + 1)\n\(fmt(p.0)) --> \(fmt(p.1))\n\(body)\n"
        }.joined(separator: "\n")
    }

    /// One track with the copy's dialogue and the trivia together, never overlapping.
    public static func toCombinedSRT(_ track: Track, dialogue: [Cue], prefix: String = defaultPrefix,
                                     italic: Bool = true) -> String {
        typealias Event = (s: Int, e: Int, trivia: Bool, lines: [String])
        var events: [Event] = notePages(track, prefix: prefix).map { ($0.0, $0.1, true, $0.2) }
        events += dialogue.filter { $0.endMs > $0.startMs }.map { ($0.startMs, $0.endMs, false, $0.lines) }
        let cuts = Array(Set(events.flatMap { [$0.s, $0.e] })).sorted()
        var slices: [(Int, Int, String)] = []
        for (a, b) in zip(cuts, cuts.dropFirst()) {
            let active = events.filter { $0.s <= a && $0.e >= b }
            if active.isEmpty { continue }
            var t = active.filter(\.trivia).flatMap(\.lines)
            let d = active.filter { !$0.trivia }.flatMap(\.lines)
            if italic { t = t.map { "<i>\($0)</i>" } }
            let body = (t + d).joined(separator: "\n")
            if let last = slices.last, last.1 == a, last.2 == body {
                slices[slices.count - 1].1 = b
            } else {
                slices.append((a, b, body))
            }
        }
        return slices.enumerated().map { i, s in "\(i + 1)\n\(fmt(s.0)) --> \(fmt(s.1))\n\(s.2)\n" }
            .joined(separator: "\n")
    }
}
