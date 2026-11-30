import Foundation

extension Factrack {
    // MARK: - Matching dialogue lines

    static let foldFrom = "àáâãäåçèéêëìíîïñòóôõöùúûüýÿāăąćĉċčďēĕėęěĝğġģĥĩīĭįĵķĺļľŀńņňŉōŏőŕŗřśŝşšţťũūŭůűųŵŷźżžſơưǎǐǒǔǖǘǚǜǟǡǧǩǫǭǰǵǹǻ"
        + "ȁȃȅȇȉȋȍȏȑȓȕȗșțȟȧȩȫȭȯȱȳ"
    static let foldTo = "aaaaaaceeeeiiiinooooouuuuyyaaaccccdeeeeegggghiiiijkllllnnnnooorrrssssttuuuuuuwyzzzsouaiouuuuuaagkoojgnaaaeeiioorruusthaeooooy"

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

    /// Words of a line for matching: lowercase, accents folded, anything but letters and digits is a space.
    public static func normalize(_ text: String) -> [String] {
        var out = String.UnicodeScalarView()
        for ch in text.unicodeScalars {
            for low in String(ch).lowercased().unicodeScalars {
                let f = foldMap[low] ?? low
                out.append(isLetterOrDigit(f) ? f : " ")
            }
        }
        return String(out).split(separator: " ", omittingEmptySubsequences: true).map(String.init)
    }

    /// Do two subtitle lines say the same thing? Tolerates splits, small rewordings and punctuation.
    public static func similar(_ a: String, _ b: String) -> Bool {
        let wa = normalize(a), wb = normalize(b)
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
    /// Same speed; film shown at PAL 25 fps; PAL slowed to film.
    static let speeds: [Double] = [1.0, 24000.0 / 25025.0, 25025.0 / 24000.0]

    static func candidates(_ cues: [Cue]) -> [[(Int, String)]] {
        let singles = cues.map { ($0.startMs, $0.text) }
        var pairs: [(Int, String)] = []
        if cues.count > 1 {
            for i in 0..<(cues.count - 1) where cues[i + 1].startMs - cues[i].endMs <= joinGapMs {
                pairs.append((cues[i].startMs, cues[i].text + " " + cues[i + 1].text))
            }
        }
        return [singles, pairs]
    }

    static func match(_ text: String, expected: Int, groups: [[(Int, String)]]) -> Int? {
        for group in groups {
            var best: Int?
            for (start, line) in group {
                if abs(start - expected) <= windowMs,
                   best == nil || abs(start - expected) < abs(best! - expected),
                   similar(text, line) {
                    best = start
                }
            }
            if let best { return best }
        }
        return nil
    }

    static func anchors(_ note: Note) -> [(String, Int)] {
        var out: [(String, Int)] = []
        if let a = note.anchor {
            out.append((a.text, a.cueStartMs ?? note.startMs))
            for x in a.near ?? [] {
                if let ms = x.cueStartMs { out.append((x.text, ms)) }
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

    /// Fit a compiled track to this copy using its own dialogue subtitles (from `parseSRT`).
    ///
    /// Notes whose scene may be missing from this copy are hidden, never shown on the wrong scene.
    public static func sync(_ track: Track, cues: [Cue]) -> (track: Track, stats: SyncStats) {
        var out = track
        let notes = track.notes.sorted(by: byStartThenID)
        let groups = candidates(cues)
        var found: [Int: (ref: Int, at: Int)] = [:]
        for (i, n) in notes.enumerated() {
            for (text, refMs) in anchors(n) {
                if let at = match(text, expected: refMs, groups: groups) {
                    found[i] = (refMs, at)
                    break
                }
            }
        }

        // Speed: the candidate under which neighbouring matched lines jump least often (a jump is an added or
        // cut scene), then with the smallest overall spread. Without matches, the runtimes decide.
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
            let ref = track.reference?.runtimeMs
            var ratio = 1.0
            if let ref, ref != 0, let last = cues.last { ratio = Double(last.endMs) / Double(ref) }
            speed = speeds.first { abs(ratio - $0) <= 0.01 } ?? 1.0
        }

        var offsets: [Int: Int] = [:]
        for (i, f) in found { offsets[i] = f.at - scaled(f.ref, speed) }
        let matched = offsets.keys.sorted()
        let uniform = !matched.isEmpty && (offsets.values.max()! - offsets.values.min()! <= agreeMs)
        var kept: [Note] = []
        var hidden: [String] = []
        for (i, var n) in notes.enumerated() {
            let shift: Int, method: String
            if let o = offsets[i] {
                shift = o; method = "anchor"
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
            } else {
                shift = 0; method = "scaled"
            }
            n.startMs = max(0, scaled(n.startMs, speed) + shift)
            n.sync = SyncInfo(method: method)
            kept.append(n)
        }
        out.notes = kept
        if let last = cues.last {
            var ref = out.reference ?? Reference()
            ref.runtimeMs = last.endMs
            out.reference = ref
        }
        let stats = SyncStats(notes: kept.count, anchored: offsets.count, hidden: hidden,
                              speed: (speed * 10000).rounded() / 10000)
        return (out, stats)
    }
}
