import Foundation

/// Downloads tracks from the community repository's prebuilt files (or any mirror of them).
public struct FactrackClient: Sendable {
    public static let dist = URL(string: "https://raw.githubusercontent.com/cmgfender/factrack/dist")!

    static let maxBytes = 16_000_000

    public var base: URL
    public var session: URLSession

    public init(base: URL = FactrackClient.dist, session: URLSession = .shared) {
        self.base = base
        self.session = session
    }

    /// `movies/tt0111161`, or `tv/tt0903747/s01e02`. The id may also be `tmdb-{id}`, or for a show `tvdb-{id}` (SPEC 2).
    public static func titlePath(imdb: String, season: Int? = nil, episode: Int? = nil) -> String {
        if let season, let episode {
            return "tv/\(imdb)/s" + String(format: "%02d", season) + "e" + String(format: "%02d", episode)
        }
        return "movies/\(imdb)"
    }

    /// A prebuilt, ready-to-play track: one GET, nothing to compute. Nil when nobody has written notes yet.
    public func track(imdb: String, season: Int? = nil, episode: Int? = nil, set: Factrack.NoteSet = .official,
                      level: Factrack.Level = .medium, lang: String = Factrack.defaultLanguage) async throws -> Track? {
        let path = Self.titlePath(imdb: imdb, season: season, episode: episode)
        return try await get(Track.self, "\(path)/\(set.rawValue)-\(level.rawValue).\(lang).json")
    }

    /// The title, its official master and every note, for apps that offer choices (see `Factrack.compile`).
    public func bundle(imdb: String, season: Int? = nil, episode: Int? = nil) async throws -> TitleBundle? {
        try await get(TitleBundle.self, "\(Self.titlePath(imdb: imdb, season: season, episode: episode))/bundle.json")
    }

    func get<T: Decodable>(_ type: T.Type, _ path: String) async throws -> T? {
        var req = URLRequest(url: base.appendingPathComponent(path))
        req.setValue("factrack-swift", forHTTPHeaderField: "User-Agent")
        let (bytes, resp) = try await session.bytes(for: req)
        if let http = resp as? HTTPURLResponse {
            if http.statusCode == 404 { bytes.task.cancel(); return nil }
            guard (200..<300).contains(http.statusCode) else { bytes.task.cancel(); throw FactrackError.http(http.statusCode) }
        }
        // SPEC 12: refuse a file larger than 16 MB, without downloading the rest of it.
        guard resp.expectedContentLength <= Int64(Self.maxBytes) else { bytes.task.cancel(); throw URLError(.dataLengthExceedsMaximum) }
        var data = Data()
        for try await b in bytes {
            data.append(b)
            if data.count > Self.maxBytes { bytes.task.cancel(); throw URLError(.dataLengthExceedsMaximum) }
        }
        return try JSONDecoder().decode(T.self, from: data)
    }
}

/// Talks to a self-hosted Factrack server (cmgfender/factrack-server). The easiest way for a Plex player:
/// give it the ratingKey of what's playing and it returns notes already fitted to that exact file.
public struct FactrackServer: Sendable {
    public var base: URL
    public var session: URLSession

    public init(base: URL, session: URLSession = .shared) {
        self.base = base
        self.session = session
    }

    public struct PlexNotes: Codable, Sendable {
        public var title: String?
        public var ids: IDs?
        public var language: String?
        public var selection: Selection?
        public var fittedToFile: Bool?
        public var sync: SyncStats?
        public var notes: [Note]

        enum CodingKeys: String, CodingKey {
            case title, ids, language, selection, fittedToFile = "fitted_to_file", sync, notes
        }

        /// The notes as a track, ready for `notes(at:)`.
        public var track: Track {
            Track(title: title, ids: ids, language: language, selection: selection, notes: notes)
        }
    }

    /// Notes for one Plex item. With Factrack Server 0.4.23+, version is the zero-based Plex Media slot.
    /// Omit it to use the first available file. A missing selection returns nil.
    /// `source` nil leaves the choice to the server's own setting (its owner's choice).
    public func notes(plexRatingKey: String, source: FactrackSource.Mode? = nil, set: Factrack.NoteSet = .official,
                      level: Factrack.Level = .medium, lang: String = Factrack.defaultLanguage,
                      categories: [String]? = nil, spoilers: Bool = true, version: Int? = nil) async throws -> PlexNotes? {
        try await itemNotes("api/v1/plex/\(plexRatingKey)/notes", source: source, set: set, level: level, lang: lang,
                            categories: categories, spoilers: spoilers, version: version)
    }

    /// Notes for one item of a library this server also reads (SPEC 10): `library` is "plex", "jellyfin", "emby"
    /// or "files", `item` that library's own id. Timed to that exact file; nil when the server has no track for it.
    public func notes(library: String, item: String, source: FactrackSource.Mode? = nil,
                      set: Factrack.NoteSet = .official, level: Factrack.Level = .medium,
                      lang: String = Factrack.defaultLanguage, categories: [String]? = nil,
                      spoilers: Bool = true, version: Int? = nil) async throws -> PlexNotes? {
        try await itemNotes("api/v1/media/\(library)/\(item)/notes", source: source, set: set, level: level,
                            lang: lang, categories: categories, spoilers: spoilers, version: version)
    }

    private func itemNotes(_ path: String, source: FactrackSource.Mode?, set: Factrack.NoteSet,
                           level: Factrack.Level, lang: String, categories: [String]?,
                           spoilers: Bool, version: Int?) async throws -> PlexNotes? {
        var comps = URLComponents(url: base.appendingPathComponent(path), resolvingAgainstBaseURL: false)!
        comps.queryItems = [URLQueryItem(name: "set", value: set.rawValue),
                            URLQueryItem(name: "level", value: level.rawValue),
                            URLQueryItem(name: "lang", value: lang)]
        if let version {
            guard version >= 0 else { throw URLError(.badURL) }
            comps.queryItems!.append(URLQueryItem(name: "version", value: String(version)))
        }
        if let source { comps.queryItems!.append(URLQueryItem(name: "source", value: source.rawValue)) }
        comps.queryItems! += Self.pickItems(categories: categories, spoilers: spoilers)
        let (data, resp) = try await session.data(from: comps.url!)
        if let http = resp as? HTTPURLResponse {
            if http.statusCode == 404 { return nil }
            guard (200..<300).contains(http.statusCode) else { throw FactrackError.http(http.statusCode) }
        }
        return try JSONDecoder().decode(PlexNotes.self, from: data)
    }
}

extension FactrackServer {
    /// A title's track from the server, for any player (no Plex needed). Timed to the reference copy, or to the
    /// server's own copy for titles it has; fit it on the device with `Factrack.sync` or a `FactrackSession`.
    /// `source` nil leaves the choice to the server's own setting.
    public func track(imdb: String, season: Int? = nil, episode: Int? = nil, source: FactrackSource.Mode? = .both,
                      set: Factrack.NoteSet = .official, level: Factrack.Level = .medium,
                      lang: String = Factrack.defaultLanguage, categories: [String]? = nil,
                      spoilers: Bool = true) async throws -> Track? {
        let path = FactrackClient.titlePath(imdb: imdb, season: season, episode: episode)
        var comps = URLComponents(url: base.appendingPathComponent("api/v1/tracks/\(path)"),
                                  resolvingAgainstBaseURL: false)!
        comps.queryItems = [URLQueryItem(name: "set", value: set.rawValue),
                            URLQueryItem(name: "level", value: level.rawValue),
                            URLQueryItem(name: "lang", value: lang)]
        if let source {
            comps.queryItems!.append(URLQueryItem(name: "source", value: source == .community ? "both" : source.rawValue))
        }
        comps.queryItems! += Self.pickItems(categories: categories, spoilers: spoilers)
        let (data, resp) = try await session.data(from: comps.url!)
        if let http = resp as? HTTPURLResponse {
            if http.statusCode == 404 { return nil }
            guard (200..<300).contains(http.statusCode) else { throw FactrackError.http(http.statusCode) }
        }
        return try JSONDecoder().decode(Track.self, from: data)
    }
}

extension FactrackServer {
    /// `categories=` and `spoilers=` for the server's pick (SPEC 10), left out when they don't narrow anything.
    static func pickItems(categories: [String]?, spoilers: Bool) -> [URLQueryItem] {
        var q: [URLQueryItem] = []
        if let c = categories, !c.isEmpty { q.append(URLQueryItem(name: "categories", value: c.joined(separator: ","))) }
        if !spoilers { q.append(URLQueryItem(name: "spoilers", value: "false")) }
        return q
    }
}

public enum FactrackError: Error, LocalizedError {
    case http(Int)

    public var errorDescription: String? {
        switch self {
        case .http(let code): return "The server answered \(code)."
        }
    }
}

// MARK: - Media libraries on the server (SPEC 10)

extension FactrackServer {
    /// One place this server reads titles from.
    public struct Library: Codable, Hashable, Sendable {
        /// "plex", "jellyfin", "emby" or "files".
        public var id: String
        public var kind: String
        public var name: String
    }

    /// A video in the server's media folders, which an app on the same network can play from the server.
    public struct MediaFile: Codable, Hashable, Sendable, Identifiable {
        /// The file's id: ask for its notes with `notes(library: "files", item: id)`.
        public var id: String
        public var title: String
        /// "movie" or "episode".
        public var kind: String
        public var year: Int?
        /// The title path (SPEC 9.1), nil until the server knows which title the file is.
        public var key: String?
        public var show: String?
        public var season: Int?
        public var episode: Int?
        /// The file's name.
        public var name: String
        /// Path of the video on the server (plays only on the server's own network).
        public var stream: String
    }

    /// What `match` found: the title's key, and whether the file is the exact copy the notes were timed on.
    public struct Match: Codable, Hashable, Sendable {
        public var key: String?
        public var title: String?
        public var year: Int?
        public var kind: String?
        /// How it was found: "tag", "nfo", "hash", "lookup", "viewer" or "name".
        public var by: String?
        public var sameCopy: Bool?
        /// When the server has this very file in its media folders, its id.
        public var file: String?

        enum CodingKeys: String, CodingKey {
            case key, title, year, kind, by, sameCopy = "same_copy", file
        }
    }

    func get<T: Decodable>(_ type: T.Type, _ path: String, _ query: [URLQueryItem] = []) async throws -> T? {
        var comps = URLComponents(url: base.appendingPathComponent(path), resolvingAgainstBaseURL: false)!
        if !query.isEmpty { comps.queryItems = query }
        let (data, resp) = try await session.data(from: comps.url!)
        if let http = resp as? HTTPURLResponse {
            if http.statusCode == 404 { return nil }
            guard (200..<300).contains(http.statusCode) else { throw FactrackError.http(http.statusCode) }
        }
        return try JSONDecoder().decode(T.self, from: data)
    }

    /// Where this server's titles come from (empty for a server older than this API).
    public func libraries() async throws -> [Library] {
        struct Body: Decodable { var libraries: [Library] }
        return try await get(Body.self, "api/v1/media")?.libraries ?? []
    }

    /// The videos in the server's media folders, optionally only those whose title contains `query`.
    public func mediaFiles(query: String = "", limit: Int = 5000) async throws -> [MediaFile] {
        struct Body: Decodable { var files: [MediaFile] }
        var q = [URLQueryItem(name: "limit", value: String(limit))]
        if !query.isEmpty { q.append(URLQueryItem(name: "q", value: query)) }
        return try await get(Body.self, "api/v1/media/files", q)?.files ?? []
    }

    /// The URL that plays one of the server's media files (only on the server's own network).
    public func streamURL(_ file: MediaFile) -> URL {
        base.appendingPathComponent(file.stream.hasPrefix("/") ? String(file.stream.dropFirst()) : file.stream)
    }

    /// Which title a file is, from its name or path and/or its hash and size (SPEC 10, Appendix D).
    public func match(name: String? = nil, hash: String? = nil, size: Int64? = nil) async throws -> Match? {
        var q: [URLQueryItem] = []
        if let name { q.append(URLQueryItem(name: "name", value: name)) }
        if let hash { q.append(URLQueryItem(name: "hash", value: hash)) }
        if let size { q.append(URLQueryItem(name: "size", value: String(size))) }
        return try await get(Match.self, "api/v1/match", q)
    }
}
