import Foundation

/// One cut of a title (SPEC 3.1, 6.7): the reference (`map` nil) or an entry of `editions`.
public struct Cut: Equatable, Sendable {
    /// The cut's name, e.g. "Theatrical Cut". Nil for a reference that doesn't name its cut.
    public var edition: String?
    /// How long the cut runs.
    public var runtimeMs: Int?
    /// Ranges `[from, to, shift]` on the reference's clock: a note starting in a range moves by its shift; one in
    /// no range is in a scene this cut doesn't have. Nil for the reference.
    public var map: [[Int]]?
}

extension Factrack {
    // MARK: - Other cuts without dialogue (SPEC 6.7)

    /// A copy runs up to 15 minutes past its last line (end credits)...
    static let cutSlackBeforeMs = 900_000
    /// ...and never ends much before it.
    static let cutSlackAfterMs = 60_000
    static let cutFiller: Set<String> = ["cut", "edition", "version", "the", "s"]

    /// The words that name a cut: "Director's Cut", "Directors cut" and "director" all give ["director"].
    public static func cutKey(_ name: String?) -> Set<String> {
        guard let name else { return [] }
        var out = Set<String>()
        for var w in normalize(name) {
            if w.unicodeScalars.count > 3 && w.hasSuffix("s") { w.removeLast() }
            if !cutFiller.contains(w) { out.insert(w) }
        }
        return out
    }

    static func wholeNumber(_ v: JSONValue?, least: Int) -> Int? {
        if case .int(let n)? = v, n >= least { return n }
        return nil
    }

    static func cutMap(_ v: JSONValue?) -> [[Int]]? {
        guard case .array(let rows)? = v, !rows.isEmpty else { return nil }
        var out: [[Int]] = []
        var end = 0
        for row in rows {
            guard case .array(let r) = row, r.count == 3,
                  let a = wholeNumber(r[0], least: 0), let b = wholeNumber(r[1], least: 0),
                  let s = wholeNumber(r[2], least: -(1 << 53)) else { return nil }
            if a < end || b <= a || a + s < 0 { return nil }
            end = b
            out.append([a, b, s])
        }
        return out
    }

    /// The cuts a track's notes can be moved to without dialogue: the reference first, then each well-formed entry
    /// of `editions` (SPEC 3.1). Entries that aren't are skipped (SPEC 11.1).
    public static func cuts(_ track: Track) -> [Cut] {
        let ref = track.reference
        var out = [Cut(edition: ref?.edition, runtimeMs: ref?.runtimeMs.flatMap { $0 >= 1 ? $0 : nil }, map: nil)]
        if case .array(let entries)? = track.editions {
            for e in entries {
                guard case .object(let o) = e, case .string(let name)? = o["edition"], !name.isEmpty,
                      let runtime = wholeNumber(o["runtime_ms"], least: 1), let map = cutMap(o["map"]) else { continue }
                out.append(Cut(edition: name, runtimeMs: runtime, map: map))
            }
        }
        return out
    }

    /// Which cut a copy is (SPEC 6.7), from its edition name (e.g. Plex's "Director's Cut") or else its running
    /// time. Nil when neither tells it apart.
    public static func pickCut(_ track: Track, edition: String? = nil, durationMs: Int? = nil) -> Cut? {
        let found = cuts(track)
        let key = cutKey(edition)
        if !key.isEmpty {
            let hits = found.filter {
                let k = cutKey($0.edition)
                return !k.isEmpty && (k.isSubset(of: key) || key.isSubset(of: k))
            }
            if hits.count == 1 { return hits[0] }
        }
        if let d = durationMs, d >= 1 {
            let hits = found.filter {
                guard let r = $0.runtimeMs else { return false }
                return d - cutSlackBeforeMs <= r && r <= d + cutSlackAfterMs
            }
            if hits.count == 1 { return hits[0] }
        }
        return nil
    }

    /// Move a track to the cut being played when there's no dialogue to fit with (SPEC 6.7): pass the copy's
    /// edition name, its running time, or both. Notes in scenes that cut doesn't have are hidden, and a note ends
    /// where its scene does (hidden if under 2 s are left). When no other cut is picked the track comes back as it is.
    public static func toCut(_ track: Track, edition: String? = nil, durationMs: Int? = nil)
        -> (track: Track, stats: SyncStats) {
        var out = track
        let cut = pickCut(track, edition: edition, durationMs: durationMs)
        guard let cut, let map = cut.map else {
            return (out, SyncStats(notes: track.notes.count, anchored: 0, hidden: [], speed: 1.0,
                                   edition: cut?.edition))
        }
        var kept: [Note] = []
        var hidden: [String] = []
        for var n in track.notes.sorted(by: byStartThenID) {
            guard var k = map.firstIndex(where: { $0[0] <= n.startMs && n.startMs < $0[1] }) else {
                hidden.append(n.id)
                continue
            }
            // The note's scene ends where its range does, unless the next range carries straight on (same shift)
            var end = map[k][1]
            let shift = map[k][2]
            while k + 1 < map.count && map[k + 1][0] == end && map[k + 1][2] == shift {
                k += 1
                end = map[k][1]
            }
            let room = end - n.startMs
            if room < min(n.durationMs, cutShortMs) {  // the scene changes before it could be read
                hidden.append(n.id)
                continue
            }
            n.startMs += shift
            n.durationMs = min(n.durationMs, room)
            n.sync = SyncInfo(method: "edition")
            kept.append(n)
        }
        out.notes = kept.sorted(by: byStartThenID)
        out.reference = Reference(runtimeMs: cut.runtimeMs, edition: cut.edition)
        out.editions = nil
        return (out, SyncStats(notes: kept.count, anchored: 0, hidden: hidden, speed: 1.0, edition: cut.edition))
    }
}
