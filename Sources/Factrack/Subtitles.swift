import Foundation

extension Factrack {
    public static let defaultPrefix = "\u{24D8} "
    static let lineWidth = 42
    static let linesPerPage = 2
    /// The narrowest width a note is re-wrapped at to fill its pages evenly (SPEC 8.1 step 4).
    static let minWidth = 21
    /// Keeps two pieces of a line together: the unchecked label's spaces, and the prefix's (SPEC 8.1 steps 2 and 3).
    static let nbsp: Unicode.Scalar = "\u{00A0}"

    // MARK: - Reading subtitles

    private static let timeRE = try! NSRegularExpression(pattern: #"(?:(\d{1,7}):)?(\d{2}):(\d{2})[,.](\d{1,3})"#)
    /// A tag that is never closed is read to the end of its line once, not again from every "<" after it: a long line
    /// of them took the square of its length.
    private static let tagsRE = try! NSRegularExpression(pattern: #"<[^>]+(>|\z)|\{\\[^}]*(\}|\z)"#)
    private static let angleRE = try! NSRegularExpression(pattern: #"<[^>]+(>|\z)"#)
    private static let curlyRE = try! NSRegularExpression(pattern: #"\{\\[^}]*(\}|\z)"#)

    /// The line without its closed `<...>` and `{\...}` tags.
    static func untag(_ line: String) -> String {
        func strip(_ s: String, _ re: NSRegularExpression, unclosed: (String) -> String) -> String {
            let ns = s as NSString
            var out = "", at = 0
            for m in re.matches(in: s, range: NSRange(location: 0, length: ns.length)) {
                out += ns.substring(with: NSRange(location: at, length: m.range.location - at))
                if !(1..<m.numberOfRanges).contains(where: { m.range(at: $0).length > 0 && m.range(at: $0).location != NSNotFound }) {
                    out += unclosed(ns.substring(with: m.range))
                }
                at = m.range.location + m.range.length
            }
            return out + ns.substring(from: at)
        }
        guard line.contains("<") || line.contains("{") else { return line }
        // Nothing after an unclosed tag closes its kind, but the other kind may close
        return strip(line, tagsRE) { rest in strip(rest, rest.hasPrefix("<") ? curlyRE : angleRE) { $0 } }
    }

    /// The whitespace the spec trims (SPEC 6.1): Python's str.strip() set.
    static let ws = CharacterSet(charactersIn: "\t\n\u{0B}\u{0C}\r \u{A0}\u{1680}\u{2028}\u{2029}\u{202F}\u{205F}\u{3000}\u{FEFF}")
        .union(CharacterSet(charactersIn: Unicode.Scalar(UInt32(0x2000))!...Unicode.Scalar(UInt32(0x200A))!))
    private static let wsClass = #"[\t\n\x{0B}\x{0C}\r \x{A0}\x{1680}\x{2000}-\x{200A}\x{2028}\x{2029}\x{202F}\x{205F}\x{3000}\x{FEFF}]"#
    private static let blockRE = try! NSRegularExpression(pattern: #"\r?\n"# + wsClass + #"*\r?\n"#)

    private static func pyStrip(_ s: String) -> String { s.trimmingCharacters(in: ws) }

    /// A time whose hours no video has: its cue is skipped, as in every library.
    private static let absurd = -1

    private static func ms(from line: String) -> Int? {
        let ns = line as NSString
        guard let m = timeRE.firstMatch(in: line, range: NSRange(location: 0, length: ns.length)) else { return nil }
        func g(_ i: Int) -> String {
            let r = m.range(at: i)
            return r.location == NSNotFound ? "" : ns.substring(with: r)
        }
        let frac = g(4).padding(toLength: 3, withPad: "0", startingAt: 0)
        let h = Int(g(1)) ?? 0
        guard h < 1_000_000 else { return absurd }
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
                if let v, v > 0, let u = Unicode.Scalar(v) { out.unicodeScalars.append(u) } else { out += ent }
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

    private static let fullTimeRE = try! NSRegularExpression(pattern: #"^(?:(\d{1,7}):)?(\d{2}):(\d{2})[,.](\d{1,3})$"#)

    /// The shift an HLS WebVTT segment's `X-TIMESTAMP-MAP` header gives its cue times (SPEC 6.1), in milliseconds.
    /// `header` is the first block of the WebVTT text.
    static func timestampShift(_ header: String, tsZero: Int) -> Int {
        for raw in textLines(header) {
            let line = pyStrip(raw)
            guard line.hasPrefix("X-TIMESTAMP-MAP=") else { continue }
            var local: Int?, mpegts: Int?
            for part in line.dropFirst("X-TIMESTAMP-MAP=".count).components(separatedBy: ",") {
                let kv = part.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
                let k = pyStrip(kv[0]), v = kv.count > 1 ? pyStrip(kv[1]) : ""
                if k == "LOCAL",
                   fullTimeRE.firstMatch(in: v, range: NSRange(location: 0, length: (v as NSString).length)) != nil {
                    local = ms(from: v)
                } else if k == "MPEGTS", !v.isEmpty, v.allSatisfy({ $0.isASCII && $0.isNumber }) {
                    mpegts = v.count > 18 ? nil : Int(v)
                }
            }
            if let local, let mpegts { return floorDiv(mpegts - tsZero, 90) - local }
        }
        return 0
    }

    /// The lines of a text, with either kind of line end. Split by code point: to Swift "\r\n" is one character, and
    /// Foundation outside Apple's systems finds no "\n" in it, so a file with Windows line ends gave no cues at all.
    private static func textLines(_ text: String) -> [String] {
        text.unicodeScalars.split(separator: "\n", omittingEmptySubsequences: false).map {
            String(String.UnicodeScalarView($0.last == "\r" ? $0.dropLast() : $0))
        }
    }

    /// Is this a cue's timing line (a time on both sides of "-->")?
    static func isTiming(_ line: String) -> Bool {
        guard let r = line.range(of: "-->") else { return false }
        return ms(from: String(line[..<r.lowerBound])) != nil && ms(from: String(line[r.upperBound...])) != nil
    }

    private static func isCueNumber(_ s: String) -> Bool {
        let t = pyStrip(s)
        return !t.isEmpty && t.unicodeScalars.allSatisfy { $0.properties.numericType == .decimal || $0.properties.numericType == .digit }
    }

    /// Each block's non-empty lines. A block holding a second timing line (a file missing the blank line between two
    /// cues) is cut there, and a cue number on the line before it goes with the new cue (SPEC 6.1).
    static func pieces(_ blocks: [String]) -> [[String]] {
        var out: [[String]] = []
        for block in blocks {
            var cur: [String] = []
            var seen = false
            for ln in textLines(block) {
                if pyStrip(ln).isEmpty { continue }
                let timing = isTiming(ln)
                if seen && timing {
                    var next: [String] = []
                    if cur.count > 1, let last = cur.last, isCueNumber(last) { next = [cur.removeLast()] }
                    out.append(cur)
                    cur = next
                }
                seen = seen || timing
                cur.append(ln)
            }
            out.append(cur)
        }
        return out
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
        for lines in pieces(blocks) {
            guard let ti = lines.firstIndex(where: { $0.contains("-->") }) else { continue }
            let parts = lines[ti].components(separatedBy: "-->")
            let rest = parts.dropFirst().joined(separator: "-->")
            guard let start = ms(from: parts[0]), let end = ms(from: rest), start != absurd, end != absurd else { continue }
            let body = lines[(ti + 1)...].map { ln -> String in
                let stripped = untag(ln)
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

    /// Collapse every run of whitespace (SPEC 2, the same characters in every language) to one space and trim.
    static func clean(_ text: String) -> String {
        var out = String.UnicodeScalarView()
        var pendingSpace = false
        for s in text.unicodeScalars {
            if ws.contains(s) {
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

    /// Characters subtitle players read as markup (<i>, <font>, {\an8}) are shown as lookalikes instead, so a note's
    /// text is always shown as written and can never restyle or move the subtitles.
    /// The text without control characters other than whitespace (SPEC 8.1 step 2): a stray NUL can make a player
    /// read the whole file as another encoding.
    static func noControls(_ text: String) -> String {
        var out = String.UnicodeScalarView()
        for u in text.unicodeScalars where !(u.value <= 0x08 || (0x0E...0x1F).contains(u.value) || (0x7F...0x9F).contains(u.value)) {
            out.append(u)
        }
        return String(out)
    }

    static func plain(_ text: String) -> String {
        var out = String.UnicodeScalarView()
        for u in text.unicodeScalars {
            switch u {
            case "<": out.append("\u{2039}")
            case ">": out.append("\u{203A}")
            case "{": out.append("(")
            case "}": out.append(")")
            default: out.append(u)
            }
        }
        return String(out)
    }

    // Wide characters (Chinese and Japanese, `isWide` in Sync.swift) may start a new subtitle line and take two
    // columns of width (SPEC 2, "Wide characters").

    /// Also two columns on screen, but written with spaces between words, so lines break only at spaces: Hangul,
    /// and emoji (SPEC 2, double-width characters).
    static let doubleRanges: [ClosedRange<UInt32>] = [0x1100...0x115F, 0xA960...0xA97F, 0xAC00...0xD7A3,
                                                      0x1F300...0x1F64F, 0x1F680...0x1F6FF, 0x1F900...0x1F9FF,
                                                      0x1FA70...0x1FAFF]
    static func isDouble(_ s: Unicode.Scalar) -> Bool {
        s.value >= 0x1100 && (isWide(s) || doubleRanges.contains { $0.contains(s.value) })
    }

    /// A line may not start with closing punctuation, or end with opening punctuation (kinsoku shori).
    static let noStart = Set("、。，．・：；？！ー）」』】〕〉》〙〗｝］〟’”ゝゞヽヾぁぃぅぇぉっゃゅょゎァィゥェォッャュョヮヵヶ".unicodeScalars)
    static let noEnd = Set("（「『【〔〈《〘〖｛［〝‘“".unicodeScalars)

    /// How wide a line is: double-width characters (Chinese, Japanese, Korean, emoji) count two, others one.
    static func columns(_ s: String) -> Int { s.unicodeScalars.reduce(0) { $0 + (isDouble($1) ? 2 : 1) } }

    /// (separator, piece) pairs a line may break between. Words are split at spaces; a word with wide characters
    /// may also break before or after each of them, except where kinsoku forbids.
    static func units(_ text: String) -> [(sep: String, piece: String)] {
        var out: [(sep: String, piece: String)] = []
        for word in text.components(separatedBy: " ") {
            var piece = String.UnicodeScalarView()
            var sep = " "
            for ch in word.unicodeScalars {
                if let prev = piece.last, isWide(ch) || isWide(prev), !noStart.contains(ch), !noEnd.contains(prev),
                   ch != nbsp, prev != nbsp {  // never beside a no-break space
                    out.append((sep, String(piece)))
                    piece = String.UnicodeScalarView()
                    sep = ""
                }
                piece.append(ch)
            }
            out.append((sep, String(piece)))
        }
        return out
    }

    static func wrap(_ text: String, width: Int = lineWidth) -> [String] {
        var lines: [String] = []
        var line = ""
        for (sep, piece) in units(text) {
            if line.isEmpty {
                line = piece
            } else if columns(line) + columns(sep) + columns(piece) <= width {
                line += sep + piece
            } else {
                lines.append(line)
                line = piece
            }
        }
        if !line.isEmpty { lines.append(line) }
        return lines
    }

    /// A note the next one cuts shorter than this is left out of subtitles (SPEC 8.1 step 5).
    static let cutShortMs = 2000

    static func pages(_ text: String) -> [[String]] {
        let lines = wrap(text)
        if lines.count <= 1 { return lines.isEmpty ? [[""]] : [lines] }
        let target = 2 * ((lines.count + linesPerPage - 1) / linesPerPage)
        var best = lines
        for width in stride(from: lineWidth, through: minWidth, by: -1) {  // never narrower: one long word can't squeeze the rest
            let cand = wrap(text, width: width)
            if cand.count == target { best = cand; break }
            if cand.count > target { break }
            best = cand  // no even wrap yet: the narrowest with as many lines balances them, so no lone last word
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

    /// SPEC 5: the label an AI-written note that no person has checked carries, in English. Apps translate it.
    public static let uncheckedLabel = "AI, not checked"
    /// SPEC 5: the warning to show next to such a note's proof, in English. Apps translate it.
    public static let uncheckedWarning = "Written by AI and not yet checked by a person, so it may not be accurate. Check its proof."

    /// SPEC 5: written by AI (any origin but "human"; a missing origin counts as AI) and not reviewed.
    public static func unchecked(_ note: Note) -> Bool { note.origin != "human" && !note.reviewed }

    static func notePages(_ track: Track, prefix: String, label: String = uncheckedLabel) -> [(Int, Int, [String])] {
        var out: [(Int, Int, [String])] = []
        let notes = track.notes.sorted(by: byStartThenID)
        for (k, note) in notes.enumerated() {
            // A note ends where the next one starts (a copy that cut a scene can bring two notes closer than they last).
            let duration = k + 1 == notes.count ? note.durationMs : min(note.durationMs, notes[k + 1].startMs - note.startMs)
            if duration < min(note.durationMs, cutShortMs) { continue }  // cut too short to read: the next note takes over
            let body = plain(clean(noControls(note.text)))
            // A prefix ending in a space stays with the first word (a no-break space, written as a space)
            let lead = pyStrip(prefix).isEmpty ? "" : clean(prefix)
            let join = !lead.isEmpty && !body.isEmpty && prefix.unicodeScalars.last.map { ws.contains($0) } == true
            var text = lead + (join ? String(nbsp) : "") + body
            let kept = plain(clean(noControls(label)))
            if unchecked(note) && !kept.isEmpty {  // SPEC 8.1 step 2: say it's unchecked AI in the subtitle,
                // with no-break spaces so the label is never split across two lines
                text = pyStrip(text + " (" + kept.replacingOccurrences(of: " ", with: "\u{00A0}") + ")")
            }
            var pl = pages(text)
            if join {
                var first = Array(pl[0][0].unicodeScalars)
                if let i = first.firstIndex(of: nbsp) {
                    first[i] = " "
                    pl[0][0] = String(String.UnicodeScalarView(first))
                }
            }
            for ((s, e), page) in zip(splitDuration(start: note.startMs, duration: duration, pages: pl), pl) {
                if e > s { out.append((s, e, page)) }  // a page with no time on screen is left out
            }
        }
        return out
    }

    /// The track as an .srt file, exactly per the spec. `uncheckedLabel`: the label in the track's language
    /// ("" leaves it out, for an app that shows the warning some other way).
    public static func toSRT(_ track: Track, prefix: String = defaultPrefix, positionTop: Bool = false,
                             uncheckedLabel: String = Factrack.uncheckedLabel) -> String {
        notePages(track, prefix: prefix, label: uncheckedLabel).enumerated().map { i, p in
            var body = p.2.joined(separator: "\n")
            if positionTop { body = "{\\an8}" + body }
            return "\(i + 1)\n\(fmt(p.0)) --> \(fmt(p.1))\n\(body)\n"
        }.joined(separator: "\n")
    }

    /// One track with the copy's dialogue and the trivia together, never overlapping.
    public static func toCombinedSRT(_ track: Track, dialogue: [Cue], prefix: String = defaultPrefix,
                                     italic: Bool = true, uncheckedLabel: String = Factrack.uncheckedLabel) -> String {
        typealias Event = (s: Int, e: Int, trivia: Bool, lines: [String])
        var events: [Event] = notePages(track, prefix: prefix, label: uncheckedLabel).map { ($0.0, $0.1, true, $0.2) }
        events += dialogue.filter { $0.endMs > $0.startMs }.map { ($0.startMs, $0.endMs, false, $0.lines) }
        let cuts = Array(Set(events.flatMap { [$0.s, $0.e] })).sorted()
        var slices: [(Int, Int, String)] = []
        for (a, b) in zip(cuts, cuts.dropFirst()) {
            let active = events.filter { $0.s <= a && $0.e >= b }
            if active.isEmpty { continue }
            var t = active.filter(\.trivia).flatMap(\.lines)
            let d = active.filter { !$0.trivia }.flatMap(\.lines)
            if italic { t = t.map { "<i>\($0)</i>" } }
            let body = (d + t).joined(separator: "\n")  // the trivia last, at the bottom: it stays put while dialogue comes and goes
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
