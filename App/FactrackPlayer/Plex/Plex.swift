import Foundation
import Factrack

// A small Plex client: just enough to sign in, find a server, browse movies and shows, and play.
// Plex answers in JSON when asked with Accept: application/json.

enum PlexError: LocalizedError {
    case http(Int, String)
    case noConnection(String)

    var errorDescription: String? {
        switch self {
        case .http(let code, let what): return "Plex answered \(code) for \(what)."
        case .noConnection(let name): return "Couldn't reach \(name) on any of its addresses."
        }
    }
}

struct PlexHeaders {
    static let product = "Factrack Player"

    static func make(clientID: String, token: String?) -> [String: String] {
        var h = [
            "Accept": "application/json",
            "X-Plex-Product": product,
            "X-Plex-Version": "0.1",
            "X-Plex-Client-Identifier": clientID,
            "X-Plex-Platform": "tvOS",
            "X-Plex-Device": "Apple TV",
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

struct PlexPin: Decodable {
    let id: Int
    let code: String
    let authToken: String?
}

struct PlexResource: Decodable, Identifiable {
    struct Connection: Decodable {
        let uri: String
        let local: Bool?
        let relay: Bool?
    }
    let name: String
    let clientIdentifier: String
    let provides: String?
    let accessToken: String?
    let owned: Bool?
    let connections: [Connection]?

    var id: String { clientIdentifier }
    var isServer: Bool { (provides ?? "").split(separator: ",").contains("server") }
}

enum PlexTV {
    /// A 4-character code the person types at plex.tv/link.
    static func createPin(clientID: String) async throws -> PlexPin {
        try await fetch(PlexPin.self, URL(string: "https://plex.tv/api/v2/pins")!, method: "POST",
                        headers: PlexHeaders.make(clientID: clientID, token: nil))
    }

    /// The account token once the person has entered the code, else nil.
    static func checkPin(_ id: Int, clientID: String) async throws -> String? {
        let pin = try await fetch(PlexPin.self, URL(string: "https://plex.tv/api/v2/pins/\(id)")!,
                                  headers: PlexHeaders.make(clientID: clientID, token: nil))
        return (pin.authToken?.isEmpty ?? true) ? nil : pin.authToken
    }

    static func servers(clientID: String, token: String) async throws -> [PlexResource] {
        let url = URL(string: "https://clients.plex.tv/api/v2/resources?includeHttps=1&includeRelay=1")!
        return try await fetch([PlexResource].self, url, headers: PlexHeaders.make(clientID: clientID, token: token))
            .filter(\.isServer)
    }

    /// The first address of the server that answers, trying local ones first, relays last.
    static func connect(_ resource: PlexResource, clientID: String, accountToken: String) async throws -> PlexServer {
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

struct PlexContainer: Decodable {
    struct Body: Decodable {
        let Metadata: [PlexItem]?
        let Directory: [PlexDirectory]?
    }
    let MediaContainer: Body?
}

struct PlexDirectory: Decodable, Identifiable, Hashable {
    let key: String
    let title: String
    let type: String?
    var id: String { key }
}

struct PlexItem: Decodable, Identifiable, Hashable {
    struct Guid: Decodable, Hashable { let id: String }
    struct Stream: Decodable, Hashable {
        let id: Int?
        let streamType: Int?
        let codec: String?
        let languageCode: String?
        let key: String?
        let displayTitle: String?
    }
    struct Part: Decodable, Hashable {
        let key: String?
        let container: String?
        let streams: [Stream]?
        enum CodingKeys: String, CodingKey { case key, container, streams = "Stream" }
    }
    struct Media: Decodable, Hashable {
        let container: String?
        let videoCodec: String?
        let parts: [Part]?
        enum CodingKeys: String, CodingKey { case container, videoCodec, parts = "Part" }
    }

    let ratingKey: String
    let type: String?
    let title: String
    let year: Int?
    let summary: String?
    let thumb: String?
    let art: String?
    let duration: Int?
    let index: Int?
    let parentIndex: Int?
    let grandparentRatingKey: String?
    let grandparentTitle: String?
    let viewOffset: Int?
    let guids: [Guid]?
    let media: [Media]?

    enum CodingKeys: String, CodingKey {
        case ratingKey, type, title, year, summary, thumb, art, duration, index, parentIndex, grandparentRatingKey
        case grandparentTitle, viewOffset, guids = "Guid", media = "Media"
    }

    var id: String { ratingKey }

    var imdb: String? {
        guids?.lazy.compactMap { g in g.id.hasPrefix("imdb://") ? String(g.id.dropFirst(7)) : nil }.first
    }

    var subtitle: String {
        if type == "episode", let s = parentIndex, let e = index {
            return "\(grandparentTitle ?? "") · S\(s) E\(e)"
        }
        return year.map(String.init) ?? ""
    }
}

struct PlexServer: Codable, Hashable {
    let name: String
    let uri: String
    let token: String
    let clientID: String

    var base: URL { URL(string: uri)! }
    var headers: [String: String] { PlexHeaders.make(clientID: clientID, token: token) }

    private func get(_ path: String) async throws -> PlexContainer.Body {
        let url = URL(string: uri + path)!
        return try await fetch(PlexContainer.self, url, headers: headers).MediaContainer
            ?? PlexContainer.Body(Metadata: nil, Directory: nil)
    }

    func sections() async throws -> [PlexDirectory] {
        try await get("/library/sections").Directory?.filter { $0.type == "movie" || $0.type == "show" } ?? []
    }

    func items(section: String) async throws -> [PlexItem] {
        try await get("/library/sections/\(section)/all?sort=titleSort").Metadata ?? []
    }

    func children(of ratingKey: String) async throws -> [PlexItem] {
        try await get("/library/metadata/\(ratingKey)/children").Metadata ?? []
    }

    func metadata(_ ratingKey: String) async throws -> PlexItem? {
        try await get("/library/metadata/\(ratingKey)").Metadata?.first
    }

    func imageURL(_ path: String?, width: Int, height: Int) -> URL? {
        guard let path else { return nil }
        var c = URLComponents(string: uri + "/photo/:/transcode")!
        c.queryItems = [.init(name: "width", value: "\(width)"), .init(name: "height", value: "\(height)"),
                        .init(name: "minSize", value: "1"), .init(name: "upscale", value: "1"),
                        .init(name: "url", value: path), .init(name: "X-Plex-Token", value: token)]
        return c.url
    }

    /// Direct play when Apple TV can open the file as is, else Plex remuxes (or transcodes) it to HLS.
    func playURL(for item: PlexItem) -> URL {
        let media = item.media?.first
        let part = media?.parts?.first
        let container = (part?.container ?? media?.container ?? "").lowercased()
        let codec = (media?.videoCodec ?? "").lowercased()
        if let key = part?.key, ["mp4", "m4v", "mov"].contains(container), ["h264", "hevc"].contains(codec) {
            var c = URLComponents(string: uri + key)!
            c.queryItems = [.init(name: "X-Plex-Token", value: token)]
            return c.url!
        }
        var c = URLComponents(string: uri + "/video/:/transcode/universal/start.m3u8")!
        let session = UUID().uuidString
        c.queryItems = [
            .init(name: "path", value: "/library/metadata/\(item.ratingKey)"),
            .init(name: "mediaIndex", value: "0"), .init(name: "partIndex", value: "0"),
            .init(name: "protocol", value: "hls"), .init(name: "fastSeek", value: "1"),
            .init(name: "directPlay", value: "0"), .init(name: "directStream", value: "1"),
            .init(name: "directStreamAudio", value: "1"), .init(name: "subtitles", value: "none"),
            .init(name: "videoQuality", value: "100"), .init(name: "maxVideoBitrate", value: "40000"),
            .init(name: "session", value: session), .init(name: "X-Plex-Session-Identifier", value: session),
            .init(name: "X-Plex-Token", value: token), .init(name: "X-Plex-Client-Identifier", value: clientID),
            .init(name: "X-Plex-Product", value: PlexHeaders.product), .init(name: "X-Plex-Platform", value: "tvOS"),
            .init(name: "X-Plex-Device", value: "Apple TV"),
        ]
        return c.url!
    }

    /// The file's own dialogue subtitles as text, for fitting a community track to this copy. Prefers `lang`.
    func dialogueSubtitles(for item: PlexItem, lang: String) async -> String? {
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
