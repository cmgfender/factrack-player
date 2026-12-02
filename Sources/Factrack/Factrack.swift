import Foundation

/// Factrack for Swift apps: pick (Light / Medium / Heavy), fit to your copy, render as subtitles.
///
/// A port of the reference Python library (`sdk/python` in cmgfender/factrack). It gives identical results on
/// the shared conformance files in `tests/vectors`.
///
///     let client = FactrackClient()
///     var track = try await client.track(imdb: "tt0111161", level: .light)   // one GET of a prebuilt file
///     let (fitted, stats) = Factrack.sync(track!, cues: Factrack.parseSRT(dialogueSRT))  // fit to this copy
///     fitted.notes(at: positionMs)                                              // what to show right now
///     let srt = Factrack.toSRT(fitted)                                          // or as a subtitle file
public enum Factrack {
    public enum Level: String, CaseIterable, Codable, Sendable {
        case light, medium, heavy

        /// The least time between two notes' starts at this level.
        public var gapMs: Int {
            switch self {
            case .light: return 12 * 60_000
            case .medium: return 5 * 60_000
            case .heavy: return 20_000
            }
        }
    }

    public enum NoteSet: String, CaseIterable, Codable, Sendable {
        /// The community's checked and ranked notes only.
        case official
        /// The official notes first, then every other note.
        case all
    }

    public static let defaultLanguage = "en"

    // MARK: - Picking notes

    /// The note's wording in `lang`, or nil if it has none.
    public static func noteText(_ note: Note, lang: String) -> (text: String, origin: String, reviewed: Bool,
                                                               translatedFrom: String?)? {
        let own = (note.lang ?? "").isEmpty ? defaultLanguage : note.lang!
        if own == lang {
            return (note.text, note.origin, note.reviewed, nil)
        }
        if let tr = note.translations?[lang], let text = tr.text, !text.isEmpty {
            return (text, (tr.origin ?? "").isEmpty ? "ai" : tr.origin!, tr.reviewed == true, own)
        }
        return nil
    }

    /// Candidates, best first. official: the master's order. all: the master, then every other note.
    public static func ranked(_ bundle: TitleBundle, _ set: NoteSet) -> [Note] {
        var byID: [String: Note] = [:]
        for n in bundle.notes where !n.id.isEmpty && byID[n.id] == nil { byID[n.id] = n }  // the first note with an id wins
        var official: [Note] = [], listed = Set<String>()
        for id in bundle.official where listed.insert(id).inserted {
            if let n = byID[id] { official.append(n) }
        }
        if set == .official { return official }
        let seen = Set(official.map(\.id))
        let rest = byID.values.filter { !seen.contains($0.id) }.sorted { a, b in
            let ka = (a.reviewed ? 0 : 1, a.origin == "human" ? 0 : 1), kb = (b.reviewed ? 0 : 1, b.origin == "human" ? 0 : 1)
            if ka != kb { return ka < kb }
            if a.startMs != b.startMs { return a.startMs < b.startMs }
            return idBefore(a.id, b.id)
        }
        return official + rest
    }

    /// Pick the notes for one set, level and language. Returns a ready-to-play track.
    public static func compile(_ bundle: TitleBundle, set: NoteSet = .official, level: Level = .medium,
                               lang: String = defaultLanguage) -> Track {
        // Nobody has checked and ranked this title's notes yet: show them all rather than none.
        let set: NoteSet = set == .official && ranked(bundle, .official).isEmpty ? .all : set
        let gap = level.gapMs
        var chosen: [Note] = []
        for note in ranked(bundle, set) {
            guard let words = noteText(note, lang: lang) else { continue }
            let s = note.startMs, e = note.startMs + note.durationMs
            let clash = chosen.contains { c in
                abs(s - c.startMs) < gap || (s < c.startMs + c.durationMs && c.startMs < e)
            }
            if clash { continue }
            var out = note
            out.lang = nil; out.translations = nil; out.author = nil; out.format = nil
            out.text = words.text; out.origin = words.origin; out.reviewed = words.reviewed
            if let from = words.translatedFrom { out.translatedFrom = from }
            chosen.append(out)
        }
        chosen.sort(by: byStartThenID)
        return Track(format: "factrack/0.2", title: bundle.title, ids: bundle.ids, episode: bundle.episode,
                     reference: bundle.reference, license: bundle.license, language: lang,
                     selection: Selection(set: set.rawValue, level: level.rawValue), notes: chosen)
    }

    /// Every language the bundle has notes in.
    public static func languages(_ bundle: TitleBundle) -> [String] {
        var langs = Set<String>()
        for n in bundle.notes {
            langs.insert((n.lang ?? "").isEmpty ? defaultLanguage : n.lang!)
            for (k, v) in n.translations ?? [:] where !(v.text ?? "").isEmpty { langs.insert(k) }
        }
        return langs.sorted()
    }

    static func byStartThenID(_ a: Note, _ b: Note) -> Bool {
        a.startMs != b.startMs ? a.startMs < b.startMs : idBefore(a.id, b.id)
    }

    /// Ids sort by Unicode code point, as in every other Factrack library (not by Swift's String ordering).
    static func idBefore(_ a: String, _ b: String) -> Bool {
        a.unicodeScalars.map(\.value).lexicographicallyPrecedes(b.unicodeScalars.map(\.value))
    }
}
