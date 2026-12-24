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
    static let besideMs = 5000  // how far from where its note was matched a line beside it is looked for
    static let nearMinWords = 2  // a one-word near line ("No!") is said all through a film: never tried
    static let anywhereMinWords = 3  // a line looked for in the whole copy needs this many words
    static let enoughNotes = 8  // with this many notes to go by, one or two matches among many absences are chance
    /// A note moved back past a copy's start by this much isn't in it (a trimmed logo is shorter).
    static let beforeStartMs = 20_000
    /// Few copies lack this much in one go; an incomplete subtitle file does.
    static let longCutMs = 20 * 60_000
    /// Notes pinned to neighbouring lines may trade places by this much.
    static let orderSlackMs = 5000
    static let longOdds = 20  // a clock with this many times more subtitles behind it outweighs a line that disagrees
    static let cueToleranceMs = 150
    static let maxLeadMs = 1000
    static let maxStartsPerRef = 8
    static let wideLeadMs = 60_000  // a release may open with other logos: look this far when the words say next to nothing
    /// Same speed; film shown at PAL 25 fps; PAL slowed to film.
    static let speeds: [Double] = [1.0, 24000.0 / 25025.0, 25025.0 / 24000.0]

    /// The copy's lines, indexed by word: every line is read once, and a line is compared only with those that could
    /// say the same thing (two lines of 3 words or more need at least 3 in common, shorter ones have to be the same).
    /// Comparing every line with every cue took seconds on a film in another language.
    final class Lines {
        private let source: () -> [(start: Int, text: String)]
        private lazy var lines: [(start: Int, words: [String])] = source().map { ($0.start, Factrack.normalize($0.text)) }

        /// word -> line numbers, once per time it's said; a whole short line (with a space in front) -> line numbers
        private lazy var index: [String: [Int]] = {
            var out: [String: [Int]] = [:]
            for (i, line) in lines.enumerated() {
                for key in line.words.count < 3 ? [" " + line.words.joined(separator: " ")] : line.words {
                    out[key, default: []].append(i)
                }
            }
            return out
        }()

        init(_ source: @escaping () -> [(start: Int, text: String)]) { self.source = source }

        /// The start of every line that says the same thing as `words`, in no set order.
        func saying(_ words: [String]) -> [Int] {
            if words.isEmpty { return [] }
            if words.count < 3 {
                return (index[" " + words.joined(separator: " ")] ?? []).map { lines[$0].start }
            }
            var out: [Int] = []
            var counts: [Int: Int] = [:]
            for w in Set(words) {
                for i in index[w] ?? [] {
                    let n = (counts[i] ?? 0) + 1
                    counts[i] = n
                    if n == 3 && Factrack.similar(words: words, lines[i].words) { out.append(lines[i].start) }
                }
            }
            return out
        }
    }

    enum Found: Equatable { case one(Int), many, none }

    /// Where this copy says `words`, within 15 minutes of `expected` (anywhere when nil): single cues first, then
    /// joined pairs. A line said in several places ("Zihuatanejo.") can't pin a moment: `.many`. Cues that all start
    /// within `agreeMs` are one place, the first of them: a line split over two cues, or a file that has every cue
    /// twice.
    static func match(_ words: [String], expected: Int?, groups: [Lines]) -> Found {
        for group in groups {
            let hits = group.saying(words).filter { start in expected.map { abs(start - $0) <= windowMs } ?? true }
            guard let first = hits.min(), let last = hits.max() else { continue }
            return last - first > agreeMs ? .many : .one(first)
        }
        return .none
    }

    /// A time a cue or an anchor line can carry: from 0 up, small enough to scale exactly in every client.
    static func isCueTime(_ ms: Int) -> Bool { (0...9_007_199_254_740_991).contains(ms) }

    /// The note's anchor line, then the lines around it, each with its time in the reference.
    static func anchors(_ note: Note) -> [(text: String, ref: Int)] {
        guard let a = note.anchor else { return [] }
        var out = [(text: a.text, ref: a.cueStartMs.flatMap { isCueTime($0) ? $0 : nil } ?? note.startMs)]
        for x in a.near ?? [] {
            if let ms = x.cueStartMs, isCueTime(ms), normalize(x.text).count >= nearMinWords { out.append((x.text, ms)) }
        }
        return out.filter { !$0.text.isEmpty }
    }

    /// Python-style floor division.
    static func floorDiv(_ a: Int, _ b: Int) -> Int {
        let q = a / b
        return (a % b != 0 && ((a < 0) != (b < 0))) ? q - 1 : q
    }

    static func scaled(_ ms: Int, _ speed: Double) -> Int { Int(Double(ms) * speed) }

    /// The first index of `0..<count` for which `reached` is true, when it is false up to there and true after.
    private static func firstIndex(_ count: Int, where reached: (Int) -> Bool) -> Int {
        var low = 0, high = count
        while low < high {
            let mid = (low + high) / 2
            if reached(mid) { high = mid } else { low = mid + 1 }
        }
        return low
    }

    // What Python's str.strip() calls blank, so every client drops the same cues.
    private static func isBlank(_ text: String) -> Bool {
        text.unicodeScalars.allSatisfy { c in
            switch c.value {
            case 0x09...0x0D, 0x1C...0x20, 0x85, 0xA0, 0x1680, 0x2000...0x200A, 0x2028, 0x2029, 0x202F, 0x205F, 0x3000:
                return true
            default:
                return false
            }
        }
    }

    static func isPlayable(_ c: Cue) -> Bool {
        isCueTime(c.startMs) && isCueTime(c.endMs) && c.endMs > c.startMs && !isBlank(c.text)
    }

    /// The cues a fit reads: playable dialogue only, in stable time order. Parser output stays in file order.
    public static func fittingCues(_ cues: [Cue]) -> [Cue] {
        cues.filter(isPlayable).enumerated()
            .sorted { ($0.element.startMs, $0.offset) < ($1.element.startMs, $1.offset) }
            .map(\.element)
    }

    /// Resolve competing fragments only if they form one complete, consecutive line in the whole film.
    private static func oneSplitLine(_ text: String, _ cues: [Cue], _ singles: Lines) -> Int? {
        let words = normalize(text)
        guard words.count >= 6, Set(words).count >= 4 else { return nil }
        let hits = singles.saying(words).sorted()
        guard !hits.isEmpty, hits.count <= 3, Set(hits).count == hits.count else { return nil }
        let i = firstIndex(cues.count) { cues[$0].startMs >= hits[0] }
        let runs: [ArraySlice<Cue>]
        if hits.count == 1 {
            // A one- or two-word fragment does not count as a match by itself.
            runs = [cues[max(0, i - 1)..<min(cues.count, i + 1)], cues[i..<min(cues.count, i + 2)]]
        } else {
            let run = cues[i..<min(cues.count, i + hits.count)]
            guard run.map(\.startMs) == hits else { return nil }
            runs = [run]
        }
        var complete: [Int] = []
        for run in runs {
            guard let first = run.first, let last = run.last, last.startMs - first.startMs <= wrongLineMs,
                  zip(run, run.dropFirst()).allSatisfy({ (0...joinGapMs).contains($1.startMs - $0.endMs) }) else { continue }
            let fragments = run.map { normalize($0.text) }
            if Set(fragments).count > 1 && fragments.flatMap({ $0 }) == words { complete.append(first.startMs) }
        }
        return complete.count == 1 ? complete[0] : nil
    }

    // MARK: - The subtitle clock

    private typealias Vote = (delta: Int, ref: Int)

    private struct Clock {
        var shift = 0
        var agreed: [Int: Int] = [:]  // reference time -> offset
    }

    private struct Timing {
        let speed: Double
        let shift: Int
        let agreed: [Int: Int]
        var count: Int { agreed.count }
    }

    /// From sorted votes, the subtitle lead-in most references share.
    private static func clockAlignment(_ speed: Double, _ votes: [Vote]) -> Clock {
        if votes.isEmpty { return Clock() }
        // Slide a 300 ms window over the offsets, counting each reference once. Prefer the tighter group on a tie.
        var counts: [Int: Int] = [:]
        var left = 0, center = 0
        var best = (count: 0, width: 0)
        for v in votes {
            counts[v.ref, default: 0] += 1
            while v.delta - votes[left].delta > 2 * cueToleranceMs {
                let old = votes[left].ref
                counts[old] = counts[old]! == 1 ? nil : counts[old]! - 1
                left += 1
            }
            let low = votes[left].delta
            let group = (count: counts.count, width: low - v.delta)
            if group > best {
                best = group
                center = floorDiv(low + v.delta, 2)
            }
        }
        func nearest(_ target: Int) -> [Int: (distance: Int, delta: Int)] {
            var hits: [Int: (distance: Int, delta: Int)] = [:]
            var k = firstIndex(votes.count) { votes[$0].delta >= target - cueToleranceMs }
            while k < votes.count, votes[k].delta <= target + cueToleranceMs {
                let hit = (distance: abs(votes[k].delta - target), delta: votes[k].delta)
                if hits[votes[k].ref].map({ hit < $0 }) ?? true { hits[votes[k].ref] = hit }
                k += 1
            }
            return hits
        }

        // Match again around the median so closely spaced lines keep their own cues. If two references claim one
        // cue, give it to the closest one.
        let rough = nearest(center).values.map(\.delta).sorted()
        let shift = rough[rough.count / 2]
        var aligned: [Int: (distance: Int, ref: Int, delta: Int)] = [:]
        for (ref, hit) in nearest(shift) {
            let at = scaled(ref, speed) + hit.delta
            let claim = (distance: hit.distance, ref: ref, delta: hit.delta)
            if aligned[at].map({ claim < $0 }) ?? true { aligned[at] = claim }
        }
        return Clock(shift: shift, agreed: Dictionary(uniqueKeysWithValues: aligned.values.map { ($0.ref, $0.delta) }))
    }

    /// Translated dialogue can keep the same cue boundaries. Require a clear, widely supported clock before changing
    /// speed or applying a small offset. Never infer speed from end credits.
    private static func timingFit(_ notes: [Note], _ cues: [Cue], maxLead: Int = maxLeadMs) -> Timing? {
        let primary = Set(notes.compactMap { $0.anchor?.cueStartMs }.filter(isCueTime)).sorted()
        let refs = Set(primary).union(notes.flatMap { $0.anchor?.near ?? [] }.compactMap(\.cueStartMs).filter(isCueTime))
        let starts = Set(cues.map(\.startMs)).sorted()
        guard refs.count >= 8, starts.count >= 8 else { return nil }
        var rows: [(count: Int, speed: Double, clock: Clock, rival: Int)] = []
        for speed in speeds {
            // The nearest cue before correcting the lead-in may belong to a different line. Consider all plausible
            // starts, but bound the work for unusually dense feeds.
            var votes: [Vote] = []
            for ref in refs {
                let base = scaled(ref, speed)
                let low = firstIndex(starts.count) { starts[$0] >= base - maxLead }
                let high = firstIndex(starts.count) { starts[$0] > base + maxLead }
                if high - low <= maxStartsPerRef * (maxLead / maxLeadMs) {
                    for j in low..<high { votes.append((starts[j] - base, ref)) }
                }
            }
            votes.sort { $0 < $1 }
            let clock = clockAlignment(speed, votes)
            let rival = clockAlignment(speed, votes.filter { abs($0.delta - clock.shift) > cueToleranceMs })
            rows.append((clock.agreed.count, speed, clock, rival.agreed.count))
        }
        // The best supported speed; the earlier of `speeds` on a tie
        var top = 0
        for k in rows.indices where rows[k].count > rows[top].count { top = k }
        let best = rows.remove(at: top)
        let agreed = best.clock.agreed
        guard best.count >= 8, best.count * 4 >= refs.count * 3,
              best.count >= 2 * max(best.rival, rows.map(\.count).max()!) else { return nil }
        let spread = primary.filter { agreed[$0] != nil }
        guard spread.count >= 3, spread.count * 4 >= primary.count * 3 else { return nil }
        let span = spread.last! - spread.first!
        // A partial feed or a changed cut cannot establish the missing end
        guard span >= 120_000, span * 5 >= (primary.last! - primary.first!) * 4 else { return nil }
        // One chance match at the far end of an edit can pass the span test. Check at least half the primary lines in
        // each outer quarter when there are enough to tell a changed scene from one missing line.
        let quarter = (primary.count + 3) / 4
        if quarter >= 3 {
            for edge in [primary.prefix(quarter), primary.suffix(quarter)]
            where edge.filter({ agreed[$0] != nil }).count * 2 < quarter { return nil }
        }
        return Timing(speed: best.speed, shift: best.clock.shift, agreed: agreed)
    }

    // MARK: - Checking the matches

    private typealias Hit = (ref: Int, at: Int)

    /// Do the two matches before note `i` and the two after it share one shift? Then no time was lost between them:
    /// the scene is there and only its words are missing (a foreign language the subtitles leave untranslated).
    private static func nothingCut(_ i: Int, _ matched: [Int], _ offsets: [Int: Int]) -> Bool {
        let k = firstIndex(matched.count) { matched[$0] >= i }
        guard k >= 2, k <= matched.count - 2 else { return false }
        let near = matched[(k - 2)..<(k + 2)].map { offsets[$0]! }
        return near.max()! - near.min()! <= agreeMs
    }

    /// Two releases break the same speech into subtitles differently, so a note's line can turn up as the second half
    /// of a cue, or behind another line in one: matched, but seconds from its words. A match on its own like that,
    /// while the lines beside it or the notes around it agree on another offset, takes theirs.
    private static func settled(_ notes: [Note], _ offsets: [Int: Int], _ found: [Int: Hit], _ groups: [Lines],
                                _ speed: Double) -> [Int: Int] {
        let order = offsets.keys.sorted()
        var out = offsets

        func beside(_ i: Int) -> [Int] {
            var seen = Set<Int>(), at: [Int] = []
            for line in anchors(notes[i]) where seen.insert(line.ref).inserted {
                let base = scaled(line.ref, speed), words = normalize(line.text)
                for group in groups {
                    let hits = group.saying(words).filter { abs($0 - base - offsets[i]!) <= besideMs }
                    guard let first = hits.min(), let last = hits.max() else { continue }
                    if last - first <= agreeMs { at.append(first - base) }
                    break
                }
            }
            return at
        }

        func around<S: Sequence>(_ i: Int, _ side: S) -> [Int] where S.Element == Int {
            var near: [Int] = [], seen = [found[i]!]
            for j in side {
                let hit = found[j]!
                if seen.contains(where: { $0 == hit }) { continue }  // two notes on one line are one piece of evidence
                seen.append(hit)
                near.append(offsets[j]!)
                if near.count == 3 { break }
            }
            return near
        }

        for (k, i) in order.enumerated() {
            let own = offsets[i]!, lines = beside(i)
            if lines.filter({ abs($0 - own) <= cueToleranceMs }).count >= 2 { continue }  // a line beside it says the same
            let others = lines.filter { abs($0 - own) > 2 * cueToleranceMs }
            if others.count >= 2, let low = others.min(), let high = others.max(), high - low <= cueToleranceMs {
                out[i] = floorDiv(low + high, 2)
                continue
            }
            let before = around(i, order[..<k].reversed()), after = around(i, order[(k + 1)...])
            let near = (before + after).sorted()
            if near.isEmpty || near.contains(where: { abs($0 - own) <= 2 * cueToleranceMs }) { continue }
            let middle = near[near.count / 2]
            let agree = [before, after].map { side in side.filter { abs($0 - middle) <= cueToleranceMs }.count }
            if agree[0] >= 1, agree[1] >= 1, agree[0] + agree[1] >= 3 { out[i] = middle }
        }
        return out
    }

    /// Matches found only by looking through the whole copy that the matches around them don't bear out: a line said
    /// again elsewhere, or (while a stream arrives) an early copy of a line whose own scene is still to come.
    private static func strays(_ found: [Int: Hit], _ anywhere: Set<Int>) -> Set<Int> {
        let order = found.keys.sorted()
        guard order.count >= 2 else { return [] }
        let usual = order.filter { !anywhere.contains($0) }
        var out = Set<Int>()
        for (k, i) in order.enumerated() where anywhere.contains(i) {
            let me = found[i]!
            // The next match on either side that isn't this same line has to run at about the same offset
            let sides = [order[..<k].last { found[$0]! != me }, order[(k + 1)...].first { found[$0]! != me }].compactMap { $0 }
            let borneOut = sides.contains { j in
                let side = found[j]!
                return speeds.contains { sp in
                    abs((me.at - scaled(me.ref, sp)) - (side.at - scaled(side.ref, sp))) <= wrongLineMs
                }
            }
            if !borneOut {
                out.insert(i)
                continue
            }
            // and most of the three ordinary matches on each side have to come in the same order in both
            let p = firstIndex(usual.count) { usual[$0] >= i }
            let near = usual[max(0, p - 3)..<min(usual.count, p + 3)]
            let crossed = near.filter { j in
                let other = found[j]!
                return abs(other.at - me.at) > wrongLineMs && (other.ref - me.ref).signum() * (other.at - me.at).signum() < 0
            }
            if 2 * crossed.count > near.count { out.insert(i) }
        }
        return out
    }

    /// Which of the placed notes can't be where the fit put them (SPEC 6.3 step 8): `ref` is a note's time in the
    /// reference at this copy's speed, `at` its time in this copy, `own` whether a line of its own placed it; in note
    /// order. An incomplete subtitle file, or one of the film's second half only, misleads the fit in two ways: notes
    /// from before the copy's start pile up at 0, and a line said twice stands in for one the file no longer has.
    private static func misplaced(_ placed: [(ref: Int, at: Int, own: Bool)]) -> Set<Int> {
        var out = Set(placed.indices.filter { placed[$0].at <= 0 && placed[$0].ref - placed[$0].at >= beforeStartMs })
        // On either side of a leap back that no ordinary cut makes, the larger part is the copy; but a copy that really
        // lacks a long stretch goes on after it, in order and with several notes at lines of their own.
        var parts: [[Int]] = []
        var before = 0
        for (k, p) in placed.enumerated() where !out.contains(k) {
            if !parts.isEmpty && p.at - p.ref - before >= -longCutMs {
                parts[parts.count - 1].append(k)
            } else {
                parts.append([k])
            }
            before = p.at - p.ref
        }
        var joined: [[Int]] = []
        for part in parts {
            let ends = (joined.last ?? []).filter { placed[$0].own }.suffix(3).map { placed[$0].at }.sorted()
            let starts = part.filter { placed[$0].own }.prefix(3).map { placed[$0].at }.sorted()
            if ends.count == 3 && starts.count == 3 && starts[1] > ends[1] {
                joined[joined.count - 1] += part
            } else {
                joined.append(part)
            }
        }
        var main: [Int] = []
        for part in joined where part.count > main.count { main = part }
        out.formUnion(joined.filter { $0.first != main.first }.joined())
        // What remains keeps the film's order: the longest run that does stays, and a note clearly on the wrong side of
        // the ones around it goes. Of runs of one length, the one whose shift changes least from note to note.
        var endsAt: [Int] = []  // the lowest time a run of each length can end at
        var byLength: [[Int]] = []  // the notes that end one, in note order
        var length: [Int: Int] = [:]
        for k in main {
            let n = firstIndex(endsAt.count) { endsAt[$0] > placed[k].at }
            length[k] = n
            if n == endsAt.count {
                endsAt.append(placed[k].at)
                byLength.append([k])
            } else {
                endsAt[n] = placed[k].at
                byLength[n].append(k)
            }
        }
        /// How much the shift changes to this note from the one before it in its run, and that one.
        func beforeIt(_ k: Int) -> (change: Int, note: Int?) {
            guard let n = length[k], n > 0 else { return (0, nil) }
            return byLength[n - 1].filter { $0 < k && placed[$0].at <= placed[k].at }
                .map { (change: abs(placed[k].at - placed[k].ref - placed[$0].at + placed[$0].ref), note: $0 as Int?) }
                .min { ($0.change, $0.note!) < ($1.change, $1.note!) } ?? (0, nil)
        }
        var run = Set<Int>()
        var link = byLength.last?.min { (beforeIt($0).change, $0) < (beforeIt($1).change, $1) }
        while let k = link {
            run.insert(k)
            link = beforeIt(k).note
        }
        var latest: Int?
        var waiting: [Int] = []
        for k in main {
            let at = placed[k].at
            if run.contains(k) {
                latest = at
                out.formUnion(waiting.filter { placed[$0].at > at + orderSlackMs })
                waiting = []
            } else if let latest, at < latest - orderSlackMs {
                out.insert(k)
            } else {
                waiting.append(k)
            }
        }
        return out
    }

    // MARK: - Fitting

    /// Fit a compiled track to this copy using its own dialogue subtitles (from `parseSRT`).
    ///
    /// Notes whose scene may be missing from this copy are hidden, never shown on the wrong scene. When the dialogue
    /// says nothing (another language, say), a cut named by `edition` or picked out by `durationMs` still moves the
    /// notes, as `toCut` does. `live` says the cues are only those that have arrived so far, as in a `FactrackSession`.
    public static func sync(_ track: Track, cues dialogue: [Cue], edition: String? = nil, durationMs: Int? = nil,
                            live: Bool = false) -> (track: Track, stats: SyncStats) {
        let cues = fittingCues(dialogue)
        var out = track
        let notes = track.notes.sorted(by: byStartThenID)
        let singles = Lines { cues.map { ($0.startMs, $0.text) } }
        let pairs = Lines {
            zip(cues, cues.dropFirst()).filter { $1.startMs - $0.endMs <= joinGapMs }
                .map { ($0.startMs, $0.text + " " + $1.text) }
        }
        let groups = [singles, pairs]
        var found: [Int: Hit] = [:]
        var absent = Set<Int>()  // notes with near lines, none of which this copy has: their scene was cut
        var byNear = Set<Int>()  // notes matched by one of their near lines rather than their anchor
        var shortHits = Set<Int>()  // notes matched only by a line of one or two words
        var anywhere = Set<Int>()  // notes matched only by looking through the whole copy
        var ambiguous: [Int: [(text: String, ref: Int)]] = [:]  // a note's lines this copy says in several places
        var lastShift = 0  // the latest match's offset (copy time minus reference time), in note order
        for (i, n) in notes.enumerated() {
            let hasAnchor = !(n.anchor?.text.isEmpty ?? true)
            let lines = anchors(n)
            let words = lines.map { normalize($0.text) }
            // Look where the reference has each line; if none is there, where the copy has been running so far;
            // then anywhere in the copy, for lines of 3 words or more. A copy that has lost more than the search
            // window (a theatrical cut of a long director's cut) still finds its lines.
            var none = 0
            for shift in (lastShift != 0 ? [0, lastShift, nil] : [0, nil]) as [Int?] {
                none = 0
                for (j, line) in lines.enumerated() {
                    if shift == nil && words[j].count < anywhereMinWords {
                        none += 1
                        continue
                    }
                    var kind = match(words[j], expected: shift.map { line.ref + $0 }, groups: groups)
                    // With just one fact, a small fragment of a nearby sentence has no independent evidence. Require
                    // most of that line or an exact split.
                    if case .one(let at) = kind, notes.count == 1, j > 0 || !hasAnchor, words[j].count >= 6 {
                        let cue = normalize(cues[firstIndex(cues.count) { cues[$0].startMs >= at }].text)
                        if similar(words: words[j], cue) && 3 * cue.count <= 2 * words[j].count { kind = .many }
                    }
                    switch kind {
                    case .one(let at):
                        found[i] = (line.ref, at)
                        if shift == nil { anywhere.insert(i) }
                        if words[j].count < anywhereMinWords { shortHits.insert(i) }
                        lastShift = at - line.ref
                        if j > 0 || !hasAnchor { byNear.insert(i) }
                    case .many:
                        if found.isEmpty { ambiguous[i, default: []].append(line) }
                    case .none:
                        none += 1
                    }
                    if found[i] != nil { break }
                }
                if found[i] != nil || none != lines.count { break }
            }
            if lines.count > 1 && found[i] == nil && none == lines.count { absent.insert(i) }
        }
        for i in strays(found, anywhere) {
            found[i] = nil
            shortHits.remove(i)
        }

        // Speed: the candidate under which neighbouring matched lines jump least often (a jump is an added or
        // cut scene), then with the smallest overall spread. Without text matches, use only corroborated cue timings.
        func fit(_ k: Int) -> (jumps: Int, spread: Int, speed: Int) {
            let offs = found.keys.sorted().map { found[$0]!.at - scaled(found[$0]!.ref, speeds[k]) }
            let jumps = zip(offs, offs.dropFirst()).filter { abs($0 - $1) > agreeMs }.count
            return (jumps, offs.max()! - offs.min()!, k)
        }
        // A translation may preserve a name or number but none of the surrounding dialogue. A couple of isolated hits
        // cannot prove that nearly every other scene was cut.
        let few = found.count <= 2 && found.count * 4 <= notes.count
        // A third isolated name is no stronger than the first two. When only short phrases survived translation,
        // check the subtitle clock before guessing a cut.
        let onlyShort = !found.isEmpty && shortHits.count == found.count
        let uncertain = shortHits.union(absent)
        var timing = !cues.isEmpty && (few || !uncertain.isEmpty) ? timingFit(notes, cues) : nil
        if !cues.isEmpty && few && timing == nil { timing = timingFit(notes, cues, maxLead: wideLeadMs) }
        if !found.isEmpty, let t = timing {
            // Mixed-language copies can retain entire lines as well as names. Require every long line to agree,
            // unless there are only one or two and the clock has `longOdds` times as many subtitles behind it. With
            // substantial text evidence, also require a distinct aligned subtitle for each uncertain scene.
            let conflicts = found.filter { abs($0.value.at - scaled($0.value.ref, t.speed) - t.shift) > agreeMs }.keys
            let verified = uncertain.allSatisfy { i in notes[i].anchor?.cueStartMs.map { t.agreed[$0] != nil } ?? false }
            let against = conflicts.filter { !shortHits.contains($0) }.count
            if (against > 0 && (!few || against * longOdds > t.count))
                || (!few && ((absent.isEmpty && conflicts.isEmpty) || !verified)) {
                timing = nil
            }
        }
        if !found.isEmpty && timing != nil {
            found.removeAll()
        } else if onlyShort && absent.count * 2 >= notes.count {
            // Preserve a consistent group of short lines on a real alternate cut. Otherwise unrelated names can hide
            // the rest of a partial translation.
            if found.count < 3 || speeds.indices.map({ fit($0).spread }).min()! > agreeMs { found.removeAll() }
        }
        if !found.isEmpty && timing == nil {
            // Only the notes these cues reach say anything: a stream has the rest still to come.
            let end = cues.map(\.endMs).max()!
            let reached = notes.filter { $0.startMs <= end }.count  // the notes are in time order
            if reached >= enoughNotes {
                // Another film's subtitles, or a translation, share a line or two by chance.
                let missing = absent.filter { $0 < reached }.count
                if found.count <= 2 && found.count * 4 <= reached && missing * 2 >= reached { found.removeAll() }
                // Fewer cues than the track has lines there: forced subtitles, or signs. A line they lack says
                // nothing about the scene, and one or two they have are too few to go by.
                let refs = Set(notes.flatMap { anchors($0).map(\.ref) }.filter { (cues[0].startMs...end).contains($0) })
                if cues.count < refs.count {
                    absent.removeAll()
                    if found.count <= 2 { found.removeAll() }
                }
            }
        }
        var speed = found.isEmpty ? timing?.speed ?? 1.0 : speeds[speeds.indices.map(fit).min { $0 < $1 }!.speed]

        var offsets = found.mapValues { $0.at - scaled($0.ref, speed) }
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
        offsets = settled(notes, offsets, found, groups, speed)
        if !offsets.isEmpty && timing == nil && !live {
            // Another film's subtitles share a "Get out of here!" or three. A few matches out of many notes say nothing
            // about the timing when they are all over the place, are one line, or are two that need another speed to
            // agree.
            let end = cues.map(\.endMs).max()!
            let reached = notes.filter { $0.startMs <= end }.count
            let lines = Set(offsets.keys.map { [found[$0]!.ref, found[$0]!.at] }).count
            let apart = offsets.values.max()! - offsets.values.min()! > wrongLineMs
            let chance = reached >= enoughNotes && (lines == 1 || (lines == 2 && speed != 1))
            if offsets.count <= 6 && offsets.count * 4 <= reached && (apart || chance) {
                offsets.removeAll()
                speed = 1
            }
        }
        let matched = offsets.keys.sorted()
        let uniform = !matched.isEmpty && (offsets.values.max()! - offsets.values.min()! <= agreeMs)
        // Last resort for an otherwise unverified clock. Never override a good match, infer a speed or lend this
        // shift to an unrelated scene.
        if found.isEmpty && timing == nil {
            for (i, lines) in ambiguous {
                let shifts = lines.compactMap { line in oneSplitLine(line.text, cues, singles).map { $0 - line.ref } }
                    .filter { abs($0) <= windowMs }
                if let first = shifts.first, shifts.max()! - shifts.min()! <= agreeMs, notes[i].startMs + first >= 0 {
                    offsets[i] = first
                }
            }
        }
        if !cues.isEmpty && offsets.isEmpty && timing == nil,
           pickCut(track, edition: edition, durationMs: durationMs)?.map != nil {
            return toCut(track, edition: edition, durationMs: durationMs)
        }
        var kept: [Note] = []
        var hidden: [String] = []
        var placed: [(ref: Int, at: Int, own: Bool)] = []
        for (i, var n) in notes.enumerated() {
            let shift: Int, method: String
            if let o = offsets[i] {
                shift = o; method = "anchor"
            } else if !matched.isEmpty && absent.contains(i) && !nothingCut(i, matched, offsets) {
                hidden.append(n.id)  // the copy has the scenes around it, but not a word of this one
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
                shift = n.anchor?.cueStartMs.flatMap { timing.agreed[$0] } ?? timing.shift
                method = "timing"
            } else {
                shift = 0; method = "scaled"
            }
            let ref = scaled(n.startMs, speed)
            n.startMs = max(0, ref + shift)
            n.durationMs = max(1, scaled(n.durationMs, speed))
            n.sync = SyncInfo(method: method)
            kept.append(n)
            placed.append((ref, ref + shift, method == "anchor"))
        }
        var gone = Set(matched.isEmpty ? [] : misplaced(placed).map { kept[$0].id })
        if !gone.isEmpty {
            kept.removeAll { gone.contains($0.id) }
            gone.formUnion(hidden)
            hidden = notes.map(\.id).filter(gone.contains)
        }
        out.notes = kept
        if let end = cues.map(\.endMs).max() {
            var ref = out.reference ?? Reference()
            ref.runtimeMs = end
            out.reference = ref
            out.editions = nil  // its maps start from the reference's clock, which these times no longer are on
        }
        var stats = SyncStats(notes: kept.count, anchored: offsets.count, hidden: hidden,
                              speed: (speed * 10000).rounded() / 10000)
        stats.timingMatches = timing?.count
        return (out, stats)
    }
}
