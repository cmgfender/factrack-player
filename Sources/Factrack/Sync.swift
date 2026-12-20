import Foundation

extension Factrack {
    // MARK: - Matching dialogue lines

    static let foldFrom = "ςàáâãäåçèéêëìíîïñòóôõöùúûüýÿāăąćĉċčďēĕėęěĝğġģĥĩīĭįĵķĺļľŀńņňŉōŏőŕŗřśŝşšţťũūŭůűųŵŷźżžſơưǎǐǒǔǖǘǚǜǟǡǧǩǫǭǰǵǹǻ"
        + "ȁȃȅȇȉȋȍȏȑȓȕȗșțȟȧȩȫȭȯȱȳ"
    static let foldTo = "σaaaaaaceeeeiiiinooooouuuuyyaaaccccdeeeeegggghiiiijkllllnnnnooorrrssssttuuuuuuwyzzzsouaiouuuuuaagkoojgnaaaeeiioorruusthaeooooy"

    static let foldMap: [Unicode.Scalar: Unicode.Scalar] = {
        var m: [Unicode.Scalar: Unicode.Scalar] = [:]
        for (a, b) in zip(foldFrom.unicodeScalars, foldTo.unicodeScalars) { m[a] = b }
        return m
    }()

    static func isLetterOrDigit(_ s: Unicode.Scalar) -> Bool {
        switch s.properties.generalCategory {
        case .uppercaseLetter, .lowercaseLetter, .titlecaseLetter, .modifierLetter, .otherLetter,
             .decimalNumber, .letterNumber, .otherNumber:
            return true
        default:
            return false
        }
    }

    /// Chinese and Japanese characters: each counts as a word when matching (SPEC 2, "Wide scripts").
    static let wideRanges: [ClosedRange<UInt32>] = [
        0x2E80...0x2FFF, 0x3001...0x303F, 0x3040...0x31FF, 0x3400...0x4DBF, 0x4E00...0x9FFF,
        0xF900...0xFAFF, 0xFE30...0xFE4F, 0xFF00...0xFFEF, 0x20000...0x3FFFF,
    ]

    static func isWide(_ s: Unicode.Scalar) -> Bool { wideRanges.contains { $0.contains(s.value) } }

    /// Words of a line for matching: lowercase, accents folded, anything but letters and digits is a space, and
    /// each wide (Chinese or Japanese) character a word of its own.
    public static func normalize(_ text: String) -> [String] {
        var out = String.UnicodeScalarView()
        for low in text.lowercased().unicodeScalars {
            let f = foldMap[low] ?? low
            if !isLetterOrDigit(f) {
                out.append(" ")
            } else if isWide(f) {
                out.append(" "); out.append(f); out.append(" ")
            } else {
                out.append(f)
            }
        }
        return String(out).split(separator: " ", omittingEmptySubsequences: true).map(String.init)
    }

    /// Do two subtitle lines say the same thing? Tolerates splits, small rewordings and punctuation.
    public static func similar(_ a: String, _ b: String) -> Bool {
        similar(words: normalize(a), normalize(b))
    }

    /// `similar` on lines already normalized (the copy's cues are normalized once, not once per comparison).
    static func similar(words wa: [String], _ wb: [String]) -> Bool {
        if wa.isEmpty || wb.isEmpty { return false }
        if wa == wb { return true }
        let (short, long) = wa.count <= wb.count ? (wa, wb) : (wb, wa)
        if short.count < 3 { return false }
        if (" " + long.joined(separator: " ") + " ").contains(" " + short.joined(separator: " ") + " ") { return true }
        var pool: [String: Int] = [:]
        for w in long { pool[w, default: 0] += 1 }
        var common = 0
        for w in short where (pool[w] ?? 0) > 0 {
            pool[w]! -= 1
            common += 1
        }
        if short.count >= 4 && common * 10 >= 9 * short.count { return true }
        return common * 2 * 10 >= 8 * (short.count + long.count)
    }

    // MARK: - Fitting to a copy

    static let agreeMs = 1500      // neighbouring shifts this close count as the same shift
    static let windowMs = 15 * 60_000  // look for an anchor line this far either side of where it's expected
    static let joinGapMs = 1500    // two back-to-back cues this close may be one line split in two
    static let wrongLineMs = 10_000  // a match this far off from both (agreeing) neighbours found the wrong copy
    static let wrongRatio = 4  // ... or this many times further off than the neighbours are from each other
    static let nearMinWords = 2  // a one-word near line ("No!") is said all through a film: never tried
    static let anywhereMinWords = 3  // a line looked for in the whole copy needs this many words
    /// Same speed; film shown at PAL 25 fps; PAL slowed to film.
    static let speeds: [Double] = [1.0, 24000.0 / 25025.0, 25025.0 / 24000.0]

    /// Each cue (and each back-to-back pair) with its start and its words, normalized once here: matching
    /// compares every note's lines with up to the whole copy, a few times over.
    static func candidates(_ cues: [Cue]) -> [[(Int, [String])]] {
        let singles = cues.map { ($0.startMs, normalize($0.text)) }
        var pairs: [(Int, [String])] = []
        if cues.count > 1 {
            for i in 0..<(cues.count - 1) where cues[i + 1].startMs - cues[i].endMs <= joinGapMs {
                pairs.append((cues[i].startMs, normalize(cues[i].text + " " + cues[i + 1].text)))
            }
        }
        return [singles, pairs]
    }

    enum Found: Equatable { case one(Int), many, none }

    /// Where this copy says `text`, within 15 minutes of `expected` (anywhere when nil): single cues first, then
    /// joined pairs.
    /// A line said in several places ("Zihuatanejo.") can't pin a moment: `.many`.
    /// A nil `expected` looks anywhere in the copy.
    static func match(_ text: String, expected: Int?, groups: [[(Int, [String])]]) -> Found {
        let words = normalize(text)
        if words.isEmpty { return .none }  // similar() matches nothing to an empty line
        for group in groups {
            var hits = Set<Int>()
            for (start, line) in group where (expected.map { abs(start - $0) <= windowMs } ?? true) && similar(words: words, line) {
                hits.insert(start)
            }
            if hits.count == 1 { return .one(hits.first!) }
            if !hits.isEmpty { return .many }
        }
        return .none
    }

    static func anchors(_ note: Note) -> [(String, Int)] {
        var out: [(String, Int)] = []
        if let a = note.anchor {
            out.append((a.text, a.cueStartMs ?? note.startMs))
            for x in a.near ?? [] {
                if let ms = x.cueStartMs, normalize(x.text).count >= nearMinWords { out.append((x.text, ms)) }
            }
        }
        return out.filter { !$0.0.isEmpty }
    }

    /// Python-style floor division.
    static func floorDiv(_ a: Int, _ b: Int) -> Int {
        let q = a / b
        return (a % b != 0 && ((a < 0) != (b < 0))) ? q - 1 : q
    }

    static func scaled(_ ms: Int, _ speed: Double) -> Int { Int(Double(ms) * speed) }

    /// A translated track can share cue boundaries even when no dialogue text matches.
    /// Require a unique, well-supported clock across the title before applying any change.
    private struct ClockFit {
        let speed: Double
        let shift: Int
        let offsets: [Int: Int]
        let support: Int
    }

    private static func timingFit(_ notes: [Note], _ cues: [Cue]) -> ClockFit? {
        let primary = Set(notes.compactMap { $0.anchor?.cueStartMs }.filter { (0...9_007_199_254_740_991).contains($0) })
        guard primary.count >= 3 else { return nil }
        var refs = primary
        for n in notes {
            for line in n.anchor?.near ?? [] {
                if let t = line.cueStartMs, (0...9_007_199_254_740_991).contains(t) { refs.insert(t) }
            }
        }
        guard refs.count >= 8 else { return nil }
        let starts = Set(cues.compactMap { c -> Int? in
            guard (0...9_007_199_254_740_991).contains(c.startMs),
                  !c.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
            return c.startMs
        }).sorted()
        guard starts.count >= 8 else { return nil }

        func score(_ speed: Double) -> ClockFit {
            var hits: [Int: Int] = [:]
            for ref in refs {
                let expected = scaled(ref, speed)
                var low = 0, high = starts.count
                while low < high {
                    let mid = (low + high) / 2
                    if starts[mid] < expected { low = mid + 1 } else { high = mid }
                }
                var at = starts[min(low, starts.count - 1)]
                if low > 0 && abs(starts[low - 1] - expected) <= abs(at - expected) { at = starts[low - 1] }
                if abs(at - expected) <= 1000 { hits[ref] = at - expected }
            }
            let shift = hits.isEmpty ? 0 : hits.values.sorted()[hits.count / 2]
            let agreed = hits.filter { abs($0.value - shift) <= 150 }
            let local = Set(agreed.map { scaled($0.key, speed) + $0.value })
            return ClockFit(speed: speed, shift: shift, offsets: agreed, support: local.count)
        }

        let scores = speeds.map(score).sorted { $0.support > $1.support }
        let best = scores[0]
        guard best.support >= 8, best.support * 4 >= refs.count * 3, best.support >= 2 * scores[1].support else { return nil }
        let spread = primary.intersection(best.offsets.keys)
        guard spread.count >= 3, spread.count * 4 >= primary.count * 3 else { return nil }
        let span = spread.max()! - spread.min()!
        guard span >= 120_000, span * 5 >= (primary.max()! - primary.min()!) * 4 else { return nil }
        return best
    }

    /// Fit a compiled track to this copy using its own dialogue subtitles (from `parseSRT`).
    ///
    /// Notes whose scene may be missing from this copy are hidden, never shown on the wrong scene.
    public static func sync(_ track: Track, cues: [Cue]) -> (track: Track, stats: SyncStats) {
        let cues = cues.filter { $0.startMs >= 0 && $0.endMs >= 0 }  // cues that aren't cues fit nothing
        var out = track
        let notes = track.notes.sorted(by: byStartThenID)
        let groups = candidates(cues)
        var found: [Int: (ref: Int, at: Int)] = [:]
        var shortHits = Set<Int>()
        var absent = Set<Int>()  // notes with near lines, none of which this copy has: their scene was cut
        var byNear = Set<Int>()  // notes matched by one of their near lines rather than their anchor
        var lastShift = 0  // the latest match's offset (copy time minus reference time), in note order
        for (i, n) in notes.enumerated() {
            let hasAnchor = !(n.anchor?.text.isEmpty ?? true)
            let lines = anchors(n)  // the anchor line, then the lines around it
            // Look where the reference has each line; if none is there, where the copy has been running so far;
            // then anywhere in the copy, for lines of 3 words or more. A copy that has lost more than the search
            // window (a theatrical cut of a long director's cut) still finds its lines.
            var kinds: [Found] = []
            for shift in (lastShift != 0 ? [0, lastShift, nil] : [0, nil]) as [Int?] {
                kinds = []
                for (j, (text, refMs)) in lines.enumerated() {
                    if shift == nil && normalize(text).count < anywhereMinWords {
                        kinds.append(.none)
                        continue
                    }
                    let kind = match(text, expected: shift.map { refMs + $0 }, groups: groups)
                    kinds.append(kind)
                    if case .one(let at) = kind {
                        found[i] = (refMs, at)
                        if normalize(text).count < anywhereMinWords { shortHits.insert(i) }
                        lastShift = at - refMs
                        if j > 0 || !hasAnchor { byNear.insert(i) }
                        break
                    }
                }
                if found[i] != nil || !kinds.allSatisfy({ $0 == .none }) { break }
            }
            if lines.count > 1 && found[i] == nil && kinds.allSatisfy({ $0 == .none }) { absent.insert(i) }
        }

        // Speed: the candidate under which neighbouring matched lines jump least often (a jump is an added or
        // cut scene), then with the smallest overall spread. A couple of names surviving a
        // translation cannot establish that most of the other scenes have been cut.
        let few = found.count <= 2 && found.count * 4 <= notes.count
        var timing = few && !cues.isEmpty ? timingFit(notes, cues) : nil
        if few && !found.isEmpty {
            if let fit = timing, found.allSatisfy({ entry in
                shortHits.contains(entry.key) || abs(entry.value.at - scaled(entry.value.ref, fit.speed) - fit.shift) <= agreeMs
            }) {
                found.removeAll()
            } else if shortHits.count == found.count && absent.count * 2 >= notes.count {
                found.removeAll()
            } else {
                timing = nil
            }
        }
        let speed: Double
        if !found.isEmpty {
            let order = found.keys.sorted()
            func fit(_ sp: Double) -> (Int, Int, Int) {
                let offs = order.map { found[$0]!.at - scaled(found[$0]!.ref, sp) }
                let jumps = zip(offs, offs.dropFirst()).filter { abs($0 - $1) > agreeMs }.count
                return (jumps, offs.max()! - offs.min()!, speeds.firstIndex(of: sp)!)
            }
            speed = speeds.min { fit($0) < fit($1) }!
        } else {
            speed = timing?.speed ?? 1.0
        }

        var offsets: [Int: Int] = [:]
        for (i, f) in found { offsets[i] = f.at - scaled(f.ref, speed) }
        // A match far from both neighbours, while they (nearly) agree with each other, found the wrong copy of a
        // line: drop it, and the note borrows its neighbours' shift instead. Releases drift, so the neighbours may be
        // a couple of seconds apart: the match is wrong when it is further from both than wrongLineMs and than
        // wrongRatio times their gap. The first and last matches are checked against the two next to them when a
        // near line found them; an anchor found there is kept (the copy may add or cut a scene right after it).
        let order = offsets.keys.sorted()
        var triples: [(Int, Int, Int)] = []
        if order.count >= 3 {
            for k in 1..<(order.count - 1) { triples.append((order[k - 1], order[k], order[k + 1])) }
            let n = order.count
            if byNear.contains(order[0]) { triples.append((order[1], order[0], order[2])) }
            if byNear.contains(order[n - 1]) { triples.append((order[n - 3], order[n - 1], order[n - 2])) }
        }
        var wrong = Set<Int>()
        for (pi, mi, qi) in triples {
            let p = offsets[pi]!, m = offsets[mi]!, q = offsets[qi]!
            let limit = max(wrongLineMs, wrongRatio * abs(p - q))
            if abs(m - p) > limit && abs(m - q) > limit { wrong.insert(mi) }
        }
        for i in wrong { offsets[i] = nil }
        let matched = offsets.keys.sorted()
        let uniform = !matched.isEmpty && (offsets.values.max()! - offsets.values.min()! <= agreeMs)
        var kept: [Note] = []
        var hidden: [String] = []
        for (i, var n) in notes.enumerated() {
            let shift: Int, method: String
            if let o = offsets[i] {
                shift = o; method = "anchor"
            } else if !matched.isEmpty && absent.contains(i) {  // the copy has the scenes around it, not this one
                hidden.append(n.id)
                continue
            } else if !matched.isEmpty {
                let before = matched.last { $0 < i }
                let after = matched.first { $0 > i }
                let sides = [before, after].compactMap { $0 }.map { offsets[$0]! }
                if sides.count == 2 && abs(sides[0] - sides[1]) <= agreeMs {
                    shift = floorDiv(sides[0] + sides[1], 2)
                } else if sides.count == 1 && uniform {
                    shift = sides[0]
                } else {  // the shift changes around this note: a scene was added or cut here
                    hidden.append(n.id)
                    continue
                }
                method = "neighbour"
            } else if let timing {
                shift = n.anchor?.cueStartMs.flatMap { timing.offsets[$0] } ?? timing.shift
                method = "timing"
            } else {
                shift = 0; method = "scaled"
            }
            n.startMs = max(0, scaled(n.startMs, speed) + shift)
            n.durationMs = max(1, scaled(n.durationMs, speed))
            n.sync = SyncInfo(method: method)
            kept.append(n)
        }
        out.notes = kept
        if let last = cues.last {
            var ref = out.reference ?? Reference()
            ref.runtimeMs = last.endMs
            out.reference = ref
            out.editions = nil  // its maps start from the reference's clock, which these times no longer are on
        }
        var stats = SyncStats(notes: kept.count, anchored: offsets.count, hidden: hidden,
                              speed: (speed * 10000).rounded() / 10000)
        stats.timingMatches = timing?.support
        return (out, stats)
    }
}
