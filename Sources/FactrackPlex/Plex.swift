import Foundation
import Factrack

// A small Plex client: just enough to sign in, find a server, browse movies and shows, and play.
// Plex answers in JSON when asked with Accept: application/json.

public enum PlexError: LocalizedError {
    case http(Int, String)
    case noConnection(String)

    public var errorDescription: String? {
        switch self {
        case .http(let code, let what): return "Plex answered \(code) for \(what)."
        case .noConnection(let name): return "Couldn't reach \(name) on any of its addresses."
        }
    }
}

public struct PlexHeaders {
    public static let product = "Factrack Player"
    #if os(tvOS)
    public static let platform = "tvOS", device = "Apple TV"
    #elseif os(macOS)
    public static let platform = "macOS", device = "Mac"
    #else
    public static let platform = "iOS", device = "iPhone"
    #endif
    /// The client profile Plex streams for. Plex has no "macOS" profile (it answers 400), and its tvOS one gives
    /// HLS that every Apple player plays, so all our apps ask as tvOS.
    public static let transcodePlatform = "tvOS"

    public static func make(clientID: String, token: String?) -> [String: String] {
        var h = [
            "Accept": "application/json",
            "X-Plex-Product": product,
            "X-Plex-Version": "0.1",
            "X-Plex-Client-Identifier": clientID,
            "X-Plex-Platform": platform,
            "X-Plex-Device": device,
            "X-Plex-Device-Name": "Factrack Player",
        ]
        if let token { h["X-Plex-Token"] = token }
        return h
    }
}

private func fetch<T: Decodable>(_ type: T.Type, _ url: URL, method: String = "GET", headers: [String: String],
                                 timeout: TimeInterval = 20) async throws -> T {
    var req = URLRequest(url: url, timeoutInterval: timeout)
    req.httpMethod = method
    headers.forEach { req.setValue($1, forHTTPHeaderField: $0) }
    let (data, resp) = try await URLSession.shared.data(for: req)
    if let http = resp as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
        throw PlexError.http(http.statusCode, url.path)
    }
    return try JSONDecoder().decode(T.self, from: data)
}

// MARK: - plex.tv: sign in and find servers

public struct PlexPin: Decodable {
    public let id: Int
    public let code: String
    public let authToken: String?
}

public struct PlexResource: Decodable, Identifiable {
    public struct Connection: Decodable {
        public let uri: String
        public let local: Bool?
        public let relay: Bool?
    }
    public let name: String
    public let clientIdentifier: String
    public let provides: String?
    public let accessToken: String?
    public let owned: Bool?
    public let connections: [Connection]?

    public var id: String { clientIdentifier }
    public var isServer: Bool { (provides ?? "").split(separator: ",").contains("server") }
}

public enum PlexTV {
    /// A 4-character code the person types at plex.tv/link.
    public static func createPin(clientID: String) async throws -> PlexPin {
        try await fetch(PlexPin.self, URL(string: "https://plex.tv/api/v2/pins")!, method: "POST",
                        headers: PlexHeaders.make(clientID: clientID, token: nil))
    }

    /// The account token once the person has entered the code, else nil.
    public static func checkPin(_ id: Int, clientID: String) async throws -> String? {
        let pin = try await fetch(PlexPin.self, URL(string: "https://plex.tv/api/v2/pins/\(id)")!,
                                  headers: PlexHeaders.make(clientID: clientID, token: nil))
        return (pin.authToken?.isEmpty ?? true) ? nil : pin.authToken
    }

    public static func servers(clientID: String, token: String) async throws -> [PlexResource] {
        let url = URL(string: "https://clients.plex.tv/api/v2/resources?includeHttps=1&includeRelay=1")!
        return try await fetch([PlexResource].self, url, headers: PlexHeaders.make(clientID: clientID, token: token))
            .filter(\.isServer)
    }

    /// The first address of the server that answers, trying local ones first, relays last.
    public static func connect(_ resource: PlexResource, clientID: String, accountToken: String) async throws -> PlexServer {
        let token = resource.accessToken ?? accountToken
        let conns = (resource.connections ?? []).sorted { a, b in
            func rank(_ c: PlexResource.Connection) -> Int { (c.relay ?? false) ? 2 : ((c.local ?? false) ? 0 : 1) }
            return rank(a) < rank(b)
        }
        for c in conns {
            guard let url = URL(string: c.uri) else { continue }
            let server = PlexServer(name: resource.name, uri: c.uri, token: token, clientID: clientID)
            do {
                _ = try await fetch(PlexContainer.self, url.appendingPathComponent("identity"),
                                    headers: server.headers, timeout: 4)
                return server
            } catch {
                continue
            }
        }
        throw PlexError.noConnection(resource.name)
    }
}

// MARK: - A Plex Media Server

public struct PlexContainer: Decodable {
    public struct Body: Decodable {
        public let Metadata: [PlexItem]?
        public let Directory: [PlexDirectory]?
    }
    public let MediaContainer: Body?
}

public struct PlexDirectory: Decodable, Identifiable, Hashable {
    public let key: String
    public let title: String
    public let type: String?
    public var id: String { key }
}

public struct PlexItem: Decodable, Identifiable, Hashable {
    public struct Guid: Decodable, Hashable { let id: String }
    public struct Stream: Decodable, Hashable {
        public let id: Int?
        public let streamType: Int?
        public let codec: String?
        public let languageCode: String?
        public let key: String?
        public let displayTitle: String?
    }
    public struct Part: Decodable, Hashable {
        public let key: String?
        public let container: String?
        public let streams: [Stream]?
        enum CodingKeys: String, CodingKey { case key, container, streams = "Stream" }
    }
    public struct Media: Decodable, Hashable {
        public let container: String?
        public let videoCodec: String?
        public let parts: [Part]?
        enum CodingKeys: String, CodingKey { case container, videoCodec, parts = "Part" }
    }

    public let ratingKey: String
    public let type: String?
    public let title: String
    public let year: Int?
    public let summary: String?
    public let thumb: String?
    public let art: String?
    public let duration: Int?
    public let index: Int?
    public let parentIndex: Int?
    public let grandparentRatingKey: String?
    public let grandparentTitle: String?
    public let viewOffset: Int?
    public let guids: [Guid]?
    public let media: [Media]?

    public enum CodingKeys: String, CodingKey {
        case ratingKey, type, title, year, summary, thumb, art, duration, index, parentIndex, grandparentRatingKey
        case grandparentTitle, viewOffset, guids = "Guid", media = "Media"
    }

    public var id: String { ratingKey }

    public var imdb: String? {
        guids?.lazy.compactMap { g in g.id.hasPrefix("imdb://") ? String(g.id.dropFirst(7)) : nil }.first
    }

    public var subtitle: String {
        if type == "episode", let s = parentIndex, let e = index {
            return "\(grandparentTitle ?? "") · S\(s) E\(e)"
        }
        return year.map(String.init) ?? ""
    }
}

public struct PlexServer: Codable, Hashable {
    public let name: String
    public let uri: String
    public let token: String
    public let clientID: String

    public var base: URL { URL(string: uri)! }
    public var headers: [String: String] { PlexHeaders.make(clientID: clientID, token: token) }

    private func get(_ path: String) async throws -> PlexContainer.Body {
        let url = URL(string: uri + path)!
        return try await fetch(PlexContainer.self, url, headers: headers).MediaContainer
            ?? PlexContainer.Body(Metadata: nil, Directory: nil)
    }

    public func sections() async throws -> [PlexDirectory] {
        try await get("/library/sections").Directory?.filter { $0.type == "movie" || $0.type == "show" } ?? []
    }

    public func items(section: String) async throws -> [PlexItem] {
        try await get("/library/sections/\(section)/all?sort=titleSort").Metadata ?? []
    }

    /// Movies, shows and episodes whose title matches.
    public func search(_ query: String) async throws -> [PlexItem] {
        let q = query.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? ""
        return (try await get("/search?query=\(q)").Metadata ?? [])
            .filter { ["movie", "show", "episode"].contains($0.type ?? "") }
    }

    public func children(of ratingKey: String) async throws -> [PlexItem] {
        try await get("/library/metadata/\(ratingKey)/children").Metadata ?? []
    }

    public func metadata(_ ratingKey: String) async throws -> PlexItem? {
        try await get("/library/metadata/\(ratingKey)").Metadata?.first
    }

    public func imageURL(_ path: String?, width: Int, height: Int) -> URL? {
        guard let path else { return nil }
        var c = URLComponents(string: uri + "/photo/:/transcode")!
        c.queryItems = [.init(name: "width", value: "\(width)"), .init(name: "height", value: "\(height)"),
                        .init(name: "minSize", value: "1"), .init(name: "upscale", value: "1"),
                        .init(name: "url", value: path), .init(name: "X-Plex-Token", value: token)]
        return c.url
    }

    /// Direct play when Apple's player can open the file as is, else Plex remuxes (or transcodes) it to HLS.
    /// Plex only starts an HLS session after a `decision` call with the same session and parameters.
    public func playURL(for item: PlexItem) async throws -> URL {
        let media = item.media?.first
        let part = media?.parts?.first
        let container = (part?.container ?? media?.container ?? "").lowercased()
        let codec = (media?.videoCodec ?? "").lowercased()
        if let key = part?.key, ["mp4", "m4v", "mov"].contains(container), ["h264", "hevc"].contains(codec) {
            var c = URLComponents(string: uri + key)!
            c.queryItems = [.init(name: "X-Plex-Token", value: token)]
            return c.url!
        }
        let session = UUID().uuidString
        let query: [URLQueryItem] = [
            .init(name: "path", value: "/library/metadata/\(item.ratingKey)"),
            .init(name: "mediaIndex", value: "0"), .init(name: "partIndex", value: "0"),
            .init(name: "protocol", value: "hls"), .init(name: "fastSeek", value: "1"),
            .init(name: "directPlay", value: "0"), .init(name: "directStream", value: "1"),
            .init(name: "directStreamAudio", value: "1"), .init(name: "subtitles", value: "none"),
            .init(name: "videoQuality", value: "100"), .init(name: "maxVideoBitrate", value: "40000"),
            .init(name: "session", value: session), .init(name: "X-Plex-Session-Identifier", value: session),
            .init(name: "X-Plex-Token", value: token), .init(name: "X-Plex-Client-Identifier", value: clientID),
            .init(name: "X-Plex-Product", value: PlexHeaders.product),
            .init(name: "X-Plex-Platform", value: PlexHeaders.transcodePlatform),
            .init(name: "X-Plex-Device", value: PlexHeaders.device),
        ]
        var decision = URLComponents(string: uri + "/video/:/transcode/universal/decision")!
        decision.queryItems = query
        var req = URLRequest(url: decision.url!, timeoutInterval: 30)
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        let (_, resp) = try await URLSession.shared.data(for: req)
        if let http = resp as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            throw PlexError.http(http.statusCode, "the stream decision")
        }
        var start = URLComponents(string: uri + "/video/:/transcode/universal/start.m3u8")!
        start.queryItems = query
        return start.url!
    }

    /// The file's own dialogue subtitles as text, for fitting a community track to this copy. Prefers `lang`.
    public func dialogueSubtitles(for item: PlexItem, lang: String) async -> String? {
        let streams = item.media?.first?.parts?.first?.streams ?? []
        let text = streams.filter { $0.streamType == 3 && ["srt", "subrip"].contains(($0.codec ?? "").lowercased()) }
        let langs = lang == "en" ? ["en", "eng"] : [lang]
        let ordered = text.filter { langs.contains(($0.languageCode ?? "").lowercased()) }
            + text.filter { !langs.contains(($0.languageCode ?? "").lowercased()) }
        for s in ordered {
            // Sidecar files have a key. Embedded ones usually don't, but Plex can often hand them out by id.
            guard let path = s.key ?? s.id.map({ "/library/streams/\($0)" }) else { continue }
            var req = URLRequest(url: URL(string: uri + path)!, timeoutInterval: 20)
            headers.forEach { req.setValue($1, forHTTPHeaderField: $0) }
            req.setValue("*/*", forHTTPHeaderField: "Accept")
            guard let (data, resp) = try? await URLSession.shared.data(for: req),
                  (resp as? HTTPURLResponse)?.statusCode == 200,
                  let body = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1),
                  body.contains("-->") else { continue }
            return body
        }
        return nil
    }
}
