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

    /// Notes for one Plex item, timed to that file. Nil when the server has no track for it.
    /// `source` nil leaves the choice to the server's own setting (its owner's choice).
    public func notes(plexRatingKey: String, source: FactrackSource.Mode? = nil, set: Factrack.NoteSet = .official,
                      level: Factrack.Level = .medium, lang: String = Factrack.defaultLanguage,
                      categories: [String]? = nil, spoilers: Bool = true) async throws -> PlexNotes? {
        var comps = URLComponents(url: base.appendingPathComponent("api/v1/plex/\(plexRatingKey)/notes"),
                                  resolvingAgainstBaseURL: false)!
        comps.queryItems = [URLQueryItem(name: "set", value: set.rawValue),
                            URLQueryItem(name: "level", value: level.rawValue),
                            URLQueryItem(name: "lang", value: lang)]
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
