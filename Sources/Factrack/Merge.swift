import Foundation

extension Note {
    /// Where a server got this note: "community" or "server" (the server API's optional `from`). Nil when it doesn't say.
    public var from: String? {
        get { if case .string(let s)? = extra["from"] { return s } else { return nil } }
        set { extra["from"] = newValue.map { .string($0) } }
    }
}

extension Factrack {
    // MARK: - Merging sources (SPEC 7)

    /// `own` plus the notes of `other` it doesn't have. When the two were timed on different copies, `other`'s are
    /// fitted to `cues` first; without cues none are added, because their times would be wrong.
    public static func mergeBundles(_ own: TitleBundle?, _ other: TitleBundle?, cues: [Cue] = []) -> TitleBundle? {
        guard let own, let other else { return own ?? other }
        let have = Set(own.notes.map(\.id))
        var seen = Set<String>()
        var extra = other.notes.filter { !have.contains($0.id) && seen.insert($0.id).inserted }
        if !extra.isEmpty, own.reference?.runtimeMs != other.reference?.runtimeMs {
            if !cues.contains(where: isPlayable) {
                extra = []
            } else {
                let before = Dictionary(extra.map { ($0.id, $0.startMs) }, uniquingKeysWith: { a, _ in a })
                let t = Track(title: other.title, ids: other.ids, episode: other.episode, reference: other.reference, notes: extra)
                let result = sync(t, cues: cues)
                // Another fit reads these anchors. Move every line onto the same clock as the note, including when
                // matching words (rather than timestamps) identified the speed.
                let scale = speeds.min { abs($0 - result.stats.speed) < abs($1 - result.stats.speed) }!
                extra = result.track.notes.map { fitted in
                    var n = fitted
                    n.sync = nil
                    let moved = n.startMs - scaled(before[n.id] ?? n.startMs, scale)
                    func move(_ at: Int) -> Int { max(0, (isCueTime(at) ? scaled(at, scale) : at) + moved) }
                    if let at = n.anchor?.cueStartMs { n.anchor!.cueStartMs = move(at) }
                    if let near = n.anchor?.near {
                        n.anchor!.near = near.map { line in
                            var l = line
                            if let at = l.cueStartMs { l.cueStartMs = move(at) }
                            return l
                        }
                    }
                    return n
                }
            }
        }
        var out = own
        out.notes += extra
        let ids = Set(out.notes.map(\.id))
        var listed = Set<String>()
        out.official = (own.official + other.official).filter { ids.contains($0) && listed.insert($0).inserted }
        return out
    }

    /// Several sources' bundles for one title, in the viewer's order. The first to have a note id wins, and each
    /// source's ranking follows the ones before it.
    public static func mergeAll(_ bundles: [TitleBundle?], cues: [Cue] = []) -> TitleBundle? {
        let all = bundles.compactMap { $0 }
        guard let first = all.first else { return nil }
        let cues = fittingCues(cues)
        if cues.isEmpty || all.allSatisfy({ $0.reference?.runtimeMs == first.reference?.runtimeMs }) {
            return all.dropFirst().reduce(first) { mergeBundles($0, $1, cues: cues) ?? $0 }
        }
        var base = first
        base.notes = []; base.official = []
        base.editions = nil  // its maps start from the first source's clock, which the merged times are not on
        var ref = base.reference ?? Reference()
        ref.runtimeMs = cues.map(\.endMs).max()!
        base.reference = ref
        let merged = all.reduce(base) { mergeBundles($0, $1, cues: cues) ?? $0 }
        return merged.notes.isEmpty ? first : merged
    }

    // MARK: - The same fact?

    /// Notes this close together count as near: fewer shared words are needed to call them the same.
    public static let nearMs = 5 * 60_000

    /// Do two notes say the same thing? The rule factrack-server uses (service.same_note_fact).
    public static func sameFact(_ a: Note, _ b: Note) -> Bool {
        sameFact(a.text, b.text, near: abs(a.startMs - b.startMs) <= nearMs)
    }

    /// Most of the shorter text's telling words appear in the other; for near notes, a third of them is enough.
    public static func sameFact(_ a: String, _ b: String, near: Bool = false) -> Bool {
        if plainWords(a.lowercased()) == plainWords(b.lowercased()) { return true }
        let wa = tellingWords(a), wb = tellingWords(b)
        let short = min(wa.count, wb.count)
        if short < 3 { return false }
        let shared = wa.intersection(wb).count
        return (short >= 4 && shared * 2 >= short) || (near && shared >= 3 && shared * 10 >= short * 3)
    }

    private static func plainWords(_ s: String) -> [String] {
        s.unicodeScalars.split { !(("a"..."z").contains($0) || ("0"..."9").contains($0)) }.map { String(String.UnicodeScalarView($0)) }
    }

    private static let commonWords: Set<String> = [
        "that", "this", "with", "from", "were", "was", "have", "been", "they", "their", "there", "which", "when",
        "what", "into", "about", "after", "before", "only", "also", "than", "then", "them", "film", "movie",
        "scene", "here", "made", "came", "many", "more", "most", "some", "used", "while"]

    private static func tellingWords(_ s: String) -> Set<String> {
        Set(plainWords(s.lowercased().replacingOccurrences(of: "'", with: ""))
            .filter { $0.count > 3 && !commonWords.contains($0) }
            .map { $0.hasSuffix("s") && $0.count > 4 ? String($0.dropLast()) : $0 })
    }
}
