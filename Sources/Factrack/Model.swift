import Foundation

// The Factrack 0.2 file shapes as plain Codable values. Field names follow the JSON (snake_case) through
// explicit CodingKeys, so a value decoded and encoded again comes out the same.

/// IMDb / TMDb / TVDB ids. At least one is set.
public struct IDs: Codable, Equatable, Hashable, Sendable {
    public var imdb: String?
    public var tmdb: Int?
    public var tvdb: Int?

    public init(imdb: String? = nil, tmdb: Int? = nil, tvdb: Int? = nil) {
        self.imdb = imdb; self.tmdb = tmdb; self.tvdb = tvdb
    }
}

public struct Episode: Codable, Equatable, Hashable, Sendable {
    public var season: Int
    public var episode: Int

    public init(season: Int, episode: Int) { self.season = season; self.episode = episode }
}

/// The copy the reference times were made on.
public struct Reference: Codable, Equatable, Hashable, Sendable {
    public var runtimeMs: Int?
    public var edition: String?
    public var release: String?

    public init(runtimeMs: Int? = nil, edition: String? = nil, release: String? = nil) {
        self.runtimeMs = runtimeMs; self.edition = edition; self.release = release
    }

    enum CodingKeys: String, CodingKey {
        case runtimeMs = "runtime_ms", edition, release
    }
}

/// A dialogue line and when it starts in the reference copy.
public struct Line: Codable, Equatable, Hashable, Sendable {
    public var text: String
    public var cueStartMs: Int?

    public init(text: String, cueStartMs: Int? = nil) { self.text = text; self.cueStartMs = cueStartMs }

    enum CodingKeys: String, CodingKey {
        case text, cueStartMs = "cue_start_ms"
    }

    /// Read tolerantly (SPEC 11.1): without words it isn't a line (lists of lines skip it); a time that isn't a
    /// whole number from 0 up counts as missing.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        text = try c.decode(String.self, forKey: .text)
        cueStartMs = c.wholeNumber(.cueStartMs).flatMap { $0 >= 0 ? $0 : nil }
    }
}

/// The line spoken when a note appears, plus nearby lines for releases that word it differently.
public struct Anchor: Codable, Equatable, Hashable, Sendable {
    public var text: String
    public var cueStartMs: Int?
    public var near: [Line]?

    public init(text: String, cueStartMs: Int? = nil, near: [Line]? = nil) {
        self.text = text; self.cueStartMs = cueStartMs; self.near = near
    }

    enum CodingKeys: String, CodingKey {
        case text, cueStartMs = "cue_start_ms", near
    }

    /// Read tolerantly (SPEC 11.1), as the other libraries do: one bad nearby line, or a time of the wrong type,
    /// used to lose the whole anchor, so the note was placed by speed alone here and by its line everywhere else.
    /// Words that aren't text read as none (the nearby lines still count); a bad time counts as missing; nearby
    /// lines that can't be read are skipped.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        text = (try? c.decode(String.self, forKey: .text)) ?? ""
        cueStartMs = c.wholeNumber(.cueStartMs).flatMap { $0 >= 0 ? $0 : nil }
        near = c.contains(.near) ? c.lossy(Line.self, .near) : nil
    }
}

/// The proof for a note: where it comes from and the exact passage that supports it.
public struct Source: Codable, Equatable, Hashable, Sendable {
    public var name: String
    public var url: String
    public var quote: String
    public var retrieved: String?

    public init(name: String, url: String, quote: String, retrieved: String? = nil) {
        self.name = name; self.url = url; self.quote = quote; self.retrieved = retrieved
    }
}

public struct Translation: Codable, Equatable, Hashable, Sendable {
    public var text: String?
    public var origin: String?
    public var reviewed: Bool?

    public init(text: String? = nil, origin: String? = nil, reviewed: Bool? = nil) {
        self.text = text; self.origin = origin; self.reviewed = reviewed
    }

    enum CodingKeys: String, CodingKey { case text, origin, reviewed }

    /// Read tolerantly (SPEC 11.1): a field of the wrong type counts as missing.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        text = try? c.decodeIfPresent(String.self, forKey: .text)
        origin = try? c.decodeIfPresent(String.self, forKey: .origin)
        reviewed = try? c.decodeIfPresent(Bool.self, forKey: .reviewed)
    }
}

/// How `Factrack.sync` placed a note: on its own line ("anchor"), by its neighbours ("neighbour"),
/// or by speed alone when nothing matched ("scaled").
public struct SyncInfo: Codable, Equatable, Hashable, Sendable {
    public var method: String
    public init(method: String) { self.method = method }
}

/// One trivia note.
///
/// Read tolerantly (SPEC 11.1): a note without a usable id, start, duration or text can't be decoded (lists of notes
/// skip it), any other field of the wrong type counts as missing, and fields this version doesn't know are kept in
/// `extra` and written back out unchanged.
public struct Note: Codable, Equatable, Hashable, Identifiable, Sendable {
    public var format: String?
    public var id: String
    public var startMs: Int
    public var durationMs: Int
    public var anchor: Anchor?
    public var lang: String?
    public var text: String
    public var category: String?
    public var sources: [Source]
    public var origin: String
    public var reviewed: Bool
    public var translatedFrom: String?
    public var translations: [String: Translation]?
    public var author: String?
    public var sync: SyncInfo?
    /// Fields this version of the library doesn't know, kept as they were.
    public var extra: [String: JSONValue]

    public init(id: String, startMs: Int, durationMs: Int, anchor: Anchor? = nil, lang: String? = nil, text: String,
                category: String? = nil, sources: [Source] = [], origin: String = "human", reviewed: Bool = false,
                translatedFrom: String? = nil, translations: [String: Translation]? = nil, author: String? = nil,
                sync: SyncInfo? = nil, format: String? = nil, extra: [String: JSONValue] = [:]) {
        self.format = format; self.id = id; self.startMs = startMs; self.durationMs = durationMs; self.anchor = anchor
        self.lang = lang; self.text = text; self.category = category; self.sources = sources; self.origin = origin
        self.reviewed = reviewed; self.translatedFrom = translatedFrom; self.translations = translations
        self.author = author; self.sync = sync; self.extra = extra
    }

    /// When the note leaves the screen.
    public var endMs: Int { startMs + durationMs }

    /// The note gives away something that happens later (`"spoiler": true`; anything else counts as no).
    public var isSpoiler: Bool { extra["spoiler"] == .bool(true) }

    /// Is the note on screen at `ms`?
    public func isShowing(at ms: Int) -> Bool { startMs <= ms && ms < endMs }

    enum CodingKeys: String, CodingKey, CaseIterable {
        case format, id, startMs = "start_ms", durationMs = "duration_ms", anchor, lang, text, category, sources, origin
        case reviewed, translatedFrom = "translated_from", translations, author, sync
    }

    struct NotUsable: Error {}

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        guard let id = try? c.decode(String.self, forKey: .id), !id.isEmpty,
              let start = c.wholeNumber(.startMs), start >= 0,
              let duration = c.wholeNumber(.durationMs), duration >= 1,
              let text = try? c.decode(String.self, forKey: .text), !text.isEmpty
        else { throw NotUsable() }
        self.id = id; startMs = start; durationMs = duration; self.text = text
        format = try? c.decodeIfPresent(String.self, forKey: .format)
        anchor = try? c.decodeIfPresent(Anchor.self, forKey: .anchor)
        lang = try? c.decodeIfPresent(String.self, forKey: .lang)
        category = try? c.decodeIfPresent(String.self, forKey: .category)
        sources = (try? c.decodeIfPresent([Source].self, forKey: .sources)) ?? []
        let o = try? c.decodeIfPresent(String.self, forKey: .origin)
        origin = (o?.isEmpty ?? true) ? "ai" : o!  // a missing origin counts as AI-written
        reviewed = (try? c.decodeIfPresent(Bool.self, forKey: .reviewed)) == true  // anything but true: not reviewed
        translatedFrom = try? c.decodeIfPresent(String.self, forKey: .translatedFrom)
        translations = (try? c.decodeIfPresent([String: Lossy<Translation>].self, forKey: .translations))
            .map { $0.compactMapValues(\.value) }
        author = try? c.decodeIfPresent(String.self, forKey: .author)
        sync = try? c.decodeIfPresent(SyncInfo.self, forKey: .sync)
        let known = Set(CodingKeys.allCases.map(\.rawValue))
        let all = try decoder.container(keyedBy: AnyKey.self)
        var extra: [String: JSONValue] = [:]
        for k in all.allKeys where !known.contains(k.stringValue) {
            if let v = try? all.decode(JSONValue.self, forKey: k) { extra[k.stringValue] = v }
        }
        self.extra = extra
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: AnyKey.self)
        func put<T: Encodable>(_ key: CodingKeys, _ v: T?) throws {
            if let v { try c.encode(v, forKey: AnyKey(key.rawValue)) }
        }
        for (k, v) in extra { try c.encode(v, forKey: AnyKey(k)) }
        try put(.format, format); try put(.id, id); try put(.startMs, startMs); try put(.durationMs, durationMs)
        try put(.anchor, anchor); try put(.lang, lang); try put(.text, text); try put(.category, category)
        try put(.sources, sources); try put(.origin, origin); try put(.reviewed, reviewed)
        try put(.translatedFrom, translatedFrom); try put(.translations, translations); try put(.author, author)
        try put(.sync, sync)
    }
}

public struct Selection: Codable, Equatable, Hashable, Sendable {
    public var set: String
    public var level: String
    /// The expanded category filter, when one was used.
    public var categories: [String]?
    /// `false` when spoilers were left out; absent otherwise.
    public var spoilers: Bool?
    public init(set: String, level: String, categories: [String]? = nil, spoilers: Bool? = nil) {
        self.set = set; self.level = level; self.categories = categories; self.spoilers = spoilers
    }
}

/// A ready-to-play track (`factrack/0.2`): the notes to show for one set, level and language.
public struct Track: Codable, Equatable, Sendable {
    public var format: String?
    public var title: String?
    public var ids: IDs?
    public var episode: Episode?
    public var reference: Reference?
    /// The title's other cuts and their maps from the reference's times (SPEC 3.1), as written: read them with
    /// `Factrack.cuts`. Left out of a track fitted to a copy's dialogue.
    public var editions: JSONValue?
    public var license: String?
    public var language: String?
    public var selection: Selection?
    public var notes: [Note]

    public init(format: String? = "factrack/0.2", title: String? = nil, ids: IDs? = nil, episode: Episode? = nil,
                reference: Reference? = nil, editions: JSONValue? = nil, license: String? = nil,
                language: String? = nil, selection: Selection? = nil, notes: [Note]) {
        self.format = format; self.title = title; self.ids = ids; self.episode = episode; self.reference = reference
        self.editions = editions
        self.license = license; self.language = language; self.selection = selection; self.notes = notes
    }

    /// Notes on screen at `ms` (zero or one in a compiled track).
    public func notes(at ms: Int) -> [Note] { notes.filter { $0.isShowing(at: ms) } }

    enum CodingKeys: String, CodingKey {
        case format, title, ids, episode, reference, editions, license, language, selection, notes
    }

    /// Read tolerantly (SPEC 11.1): notes a reader can't use are skipped, never an error.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        format = try? c.decodeIfPresent(String.self, forKey: .format)
        title = try? c.decodeIfPresent(String.self, forKey: .title)
        ids = try? c.decodeIfPresent(IDs.self, forKey: .ids)
        episode = try? c.decodeIfPresent(Episode.self, forKey: .episode)
        reference = try? c.decodeIfPresent(Reference.self, forKey: .reference)
        editions = try? c.decodeIfPresent(JSONValue.self, forKey: .editions)
        license = try? c.decodeIfPresent(String.self, forKey: .license)
        language = try? c.decodeIfPresent(String.self, forKey: .language)
        selection = try? c.decodeIfPresent(Selection.self, forKey: .selection)
        notes = c.lossy(Note.self, .notes)
    }
}

/// Everything written for a title (`factrack-bundle/0.2`): every note plus the official master, best first.
/// Use `Factrack.compile` to pick what to show.
public struct TitleBundle: Codable, Equatable, Sendable {
    public var format: String?
    public var title: String?
    public var ids: IDs?
    public var episode: Episode?
    public var reference: Reference?
    /// The title's other cuts (SPEC 3.1), as written.
    public var editions: JSONValue?
    public var license: String?
    public var official: [String]
    public var notes: [Note]

    public init(format: String? = "factrack-bundle/0.2", title: String? = nil, ids: IDs? = nil,
                episode: Episode? = nil, reference: Reference? = nil, editions: JSONValue? = nil,
                license: String? = nil, official: [String] = [], notes: [Note] = []) {
        self.format = format; self.title = title; self.ids = ids; self.episode = episode; self.reference = reference
        self.editions = editions
        self.license = license; self.official = official; self.notes = notes
    }

    enum CodingKeys: String, CodingKey {
        case format, title, ids, episode, reference, editions, license, official, notes
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        format = try? c.decodeIfPresent(String.self, forKey: .format)
        title = try? c.decodeIfPresent(String.self, forKey: .title)
        ids = try? c.decodeIfPresent(IDs.self, forKey: .ids)
        episode = try? c.decodeIfPresent(Episode.self, forKey: .episode)
        reference = try? c.decodeIfPresent(Reference.self, forKey: .reference)
        editions = try? c.decodeIfPresent(JSONValue.self, forKey: .editions)
        license = try? c.decodeIfPresent(String.self, forKey: .license)
        official = c.lossy(String.self, .official)
        notes = c.lossy(Note.self, .notes)
    }
}

/// One dialogue subtitle of the copy being played (from `Factrack.parseSRT`).
public struct Cue: Codable, Equatable, Hashable, Sendable {
    public var startMs: Int
    public var endMs: Int
    public var text: String
    public var lines: [String]

    public init(startMs: Int, endMs: Int, text: String, lines: [String]? = nil) {
        self.startMs = startMs; self.endMs = endMs; self.text = text; self.lines = lines ?? [text]
    }

    enum CodingKeys: String, CodingKey {
        case startMs = "start_ms", endMs = "end_ms", text, lines
    }
}

/// What `Factrack.sync` did.
public struct SyncStats: Codable, Equatable, Sendable {
    /// Notes kept.
    public var notes: Int
    /// Notes placed on their own dialogue line.
    public var anchored: Int
    /// Distinct subtitle boundaries supporting a translated track, separate from text matches.
    public var timingMatches: Int?
    /// Ids of notes hidden because their scene may be missing from this copy.
    public var hidden: [String]
    /// Playback speed relative to the reference copy (1, or about 0.959 / 1.043 for PAL releases).
    public var speed: Double
    /// The cut the notes were moved to without dialogue (`Factrack.toCut`), when one was picked.
    public var edition: String?

    public init(notes: Int, anchored: Int, hidden: [String], speed: Double, edition: String? = nil) {
        self.notes = notes; self.anchored = anchored; self.hidden = hidden; self.speed = speed; self.edition = edition
    }

    enum CodingKeys: String, CodingKey { case notes, anchored, hidden, speed, edition, timingMatches = "timing_matches" }

    /// Tolerant: a server that couldn't read the file's subtitles may leave fields out (factrack-server before 0.3.2
    /// sent no `notes` count then). Missing stats must never cost a player the notes themselves.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        notes = try c.decodeIfPresent(Int.self, forKey: .notes) ?? 0
        anchored = try c.decodeIfPresent(Int.self, forKey: .anchored) ?? 0
        timingMatches = try? c.decodeIfPresent(Int.self, forKey: .timingMatches)
        hidden = try c.decodeIfPresent([String].self, forKey: .hidden) ?? []
        speed = try c.decodeIfPresent(Double.self, forKey: .speed) ?? 1
        edition = try? c.decodeIfPresent(String.self, forKey: .edition)
    }
}

// MARK: - Reading tolerantly

/// Any JSON value, for fields this version of the library doesn't know.
public enum JSONValue: Codable, Equatable, Hashable, Sendable {
    case null
    case bool(Bool)
    case int(Int)
    case double(Double)
    case string(String)
    case array([JSONValue])
    case object([String: JSONValue])

    public init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if c.decodeNil() { self = .null }
        else if let v = try? c.decode(Bool.self) { self = .bool(v) }
        else if let v = try? c.decode(Int.self) { self = .int(v) }
        else if let v = try? c.decode(Double.self) { self = .double(v) }
        else if let v = try? c.decode(String.self) { self = .string(v) }
        else if let v = try? c.decode([JSONValue].self) { self = .array(v) }
        else { self = .object(try c.decode([String: JSONValue].self)) }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self {
        case .null: try c.encodeNil()
        case .bool(let v): try c.encode(v)
        case .int(let v): try c.encode(v)
        case .double(let v): try c.encode(v)
        case .string(let v): try c.encode(v)
        case .array(let v): try c.encode(v)
        case .object(let v): try c.encode(v)
        }
    }
}

struct AnyKey: CodingKey {
    var stringValue: String
    var intValue: Int? { nil }
    init(_ s: String) { stringValue = s }
    init?(stringValue: String) { self.stringValue = stringValue }
    init?(intValue: Int) { nil }
}

/// Decodes as nil instead of failing, so one bad entry doesn't sink the whole list.
struct Lossy<T: Decodable>: Decodable {
    let value: T?
    init(from decoder: Decoder) throws { value = try? T(from: decoder) }
}

extension KeyedDecodingContainer {
    /// The entries of a list that can be read; anything else (including a list that isn't one) is skipped.
    func lossy<T: Decodable>(_ type: T.Type, _ key: Key) -> [T] {
        (try? decodeIfPresent([Lossy<T>].self, forKey: key))?.compactMap(\.value) ?? []
    }

    /// A whole number (not true/false, not a string, not a fraction), or nil.
    func wholeNumber(_ key: Key) -> Int? {
        guard let v = try? decodeIfPresent(JSONValue.self, forKey: key) else { return nil }
        if case .int(let n) = v { return n }
        return nil
    }
}
