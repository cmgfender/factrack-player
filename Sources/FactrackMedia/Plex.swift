import Foundation
import Factrack

// A small Plex client: just enough to sign in, find a server, browse movies and shows, and play.
// Plex answers in JSON when asked with Accept: application/json.

public enum PlexError: LocalizedError {
    case http(Int, String)
    case noConnection(String)
    /// The server's addresses at home couldn't be looked up at all: usually a router that blocks names which lead to
    /// an address on its own network (DNS rebinding protection), as Plex's secure addresses do.
    case namesBlocked(String)

    public var errorDescription: String? {
        switch self {
        case .http(let code, let what): return "Plex answered \(code) for \(what)."
        case .noConnection(let name): return "Couldn't reach \(name) on any of its addresses."
        case .namesBlocked(let name):
            return "Couldn't look up \(name)'s address. Your router may be blocking it: allow plex.direct in its "
                + "DNS rebinding protection."
        }
    }

    /// The sign-in was turned down (the password changed, or the device was removed from the account), as opposed to
    /// no answer: a new sign-in is the only way on.
    public var isSignedOut: Bool { if case .http(401, _) = self { return true } else { return false } }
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
    /// How many seconds the code works for, counted from when it was made.
    public let expiresIn: Int?
}

public struct PlexResource: Decodable, Identifiable {
    public struct Connection: Decodable {
        public let uri: String
        public let local: Bool?
        public let relay: Bool?

        var route: PlexRoute { (relay ?? false) ? .relay : (local ?? false) ? .home : .internet }
    }
    public let name: String
    public let clientIdentifier: String
    public let provides: String?
    public let accessToken: String?
    public let owned: Bool?
    public let connections: [Connection]?
    /// Whether plex.tv hears from it right now. Nil when it doesn't say.
    public let presence: Bool?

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

    /// The best address of the server that answers: at home first, then over the internet, then Plex's relay. All are
    /// asked at once, so addresses that lead nowhere (a server in Docker lists several) cost no time.
    public static func connect(_ resource: PlexResource, clientID: String, accountToken: String) async throws -> PlexServer {
        let all = resource.connections ?? []
        let lookups = Lookups()
        let found = await best(all) { c in
            do {
                let there = try await identity(c.uri, clientID: clientID)
                // An address at home can belong to somebody else's server on this network.
                return there == nil || there == resource.clientIdentifier
            } catch {
                if c.route == .home { await lookups.note(error) }
                return false
            }
        }
        guard let found else {
            throw await lookups.allBlocked ? PlexError.namesBlocked(resource.name) : PlexError.noConnection(resource.name)
        }
        return PlexServer(name: resource.name, uri: found.uri, token: resource.accessToken ?? accountToken,
                          clientID: clientID, machineID: resource.clientIdentifier, route: found.route)
    }

    /// Which server is at an address. Asked without the sign-in: it isn't known yet whose server it is.
    private static func identity(_ uri: String, clientID: String) async throws -> String? {
        struct Answer: Decodable {
            struct Body: Decodable { let machineIdentifier: String? }
            let MediaContainer: Body?
        }
        guard let url = URL(string: uri) else { throw URLError(.badURL) }
        return try await fetch(Answer.self, url.appendingPathComponent("identity"),
                               headers: PlexHeaders.make(clientID: clientID, token: nil), timeout: 4)
            .MediaContainer?.machineIdentifier
    }

    /// Why the addresses at home failed.
    private actor Lookups {
        private var failed = 0, blocked = 0
        func note(_ error: Error) {
            failed += 1
            if let e = error as? URLError, e.code == .cannotFindHost || e.code == .dnsLookupFailed { blocked += 1 }
        }
        var allBlocked: Bool { failed > 0 && failed == blocked }
    }

    /// The best address `answers` says yes to. Once one over the internet has answered, those at home get `patience`
    /// more seconds; the relay is only taken when nothing else answers at all.
    static func best(_ all: [PlexResource.Connection], patience: TimeInterval = 2,
                     answers: @escaping @Sendable (PlexResource.Connection) async -> Bool) async -> PlexResource.Connection? {
        await withTaskGroup(of: (at: Int, yes: Bool)?.self) { group in
            for (i, c) in all.enumerated() { group.addTask { (i, await answers(c)) } }
            var asking = Set(all.indices)
            var found: PlexResource.Connection?
            for await answer in group {
                guard let answer else { break }   // waited long enough for a better one
                asking.remove(answer.at)
                let c = all[answer.at]
                if answer.yes, found.map({ c.route < $0.route }) ?? true {
                    found = c
                    if c.route == .internet {
                        group.addTask { try? await Task.sleep(nanoseconds: UInt64(patience * 1_000_000_000)); return nil }
                    }
                }
                if let found, !asking.contains(where: { all[$0].route < found.route }) { break }
            }
            group.cancelAll()
            return found
        }
    }
}

/// How a Plex server is reached, best first.
public enum PlexRoute: Int, Codable, Comparable, Hashable, Sendable {
    /// On the same network.
    case home
    case internet
    /// Through Plex's own relay, which carries only a small picture.
    case relay

    public static func < (a: PlexRoute, b: PlexRoute) -> Bool { a.rawValue < b.rawValue }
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

public struct PlexItem: Codable, Identifiable, Hashable, Sendable {
    public struct Guid: Codable, Hashable, Sendable { let id: String }
    public struct Stream: Codable, Hashable, Sendable {
        public let id: Int?
        public let streamType: Int?
        public let codec: String?
        public let languageCode: String?
        public let key: String?
        public let displayTitle: String?
        public let selected: Bool?
        /// Only the lines in another language (or signs), not the whole dialogue.
        public let forced: Bool?

        /// Text dialogue that can line notes up: not forced, and not a track Factrack itself wrote (zxx, mis).
        public var isDialogue: Bool {
            streamType == 3 && !(forced ?? false) && !["zxx", "mis"].contains((languageCode ?? "").lowercased())
        }
    }
    public struct Part: Codable, Hashable, Sendable {
        public let id: Int?
        public let key: String?
        public let container: String?
        public let streams: [Stream]?
        enum CodingKeys: String, CodingKey { case id, key, container, streams = "Stream" }
    }
    public struct Media: Codable, Hashable, Sendable {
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
        guid("imdb://").flatMap { $0.range(of: #"^tt[0-9]{1,12}$"#, options: .regularExpression) != nil ? $0 : nil }
    }

    /// The title's Factrack key (SPEC 2): its IMDb id, else `tmdb-{id}`, else for a show `tvdb-{id}`. Plex often
    /// matches shows (and some films) without an IMDb id; their notes live under these keys.
    public var titleKey: String? {
        if let imdb { return imdb }
        func digits(_ prefix: String) -> String? {
            guid(prefix).flatMap { $0.range(of: #"^[0-9]{1,12}$"#, options: .regularExpression) != nil ? $0 : nil }
        }
        if let tmdb = digits("tmdb://") ?? digits("themoviedb://") { return "tmdb-\(tmdb)" }
        if type == "show", let tvdb = digits("tvdb://") { return "tvdb-\(tvdb)" }
        return nil
    }

    private func guid(_ prefix: String) -> String? {
        guids?.lazy.compactMap { g in g.id.hasPrefix(prefix) ? String(g.id.dropFirst(prefix.count)) : nil }.first
    }

    public var subtitle: String {
        if type == "episode", let s = parentIndex, let e = index {
            return "\(grandparentTitle ?? "") · S\(s) E\(e)"
        }
        return year.map(String.init) ?? ""
    }
}

public struct PlexServer: Codable, Hashable, Sendable {
    public let name: String
    public let uri: String
    public let token: String
    public let clientID: String
    /// The server's own id on plex.tv, which stays when it is renamed or moves. Nil when it was saved before this was kept.
    public let machineID: String?
    /// How it was reached when it was found. Nil when it was saved before this was kept.
    public let route: PlexRoute?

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

    /// How to play an item (the same for every kind of library).
    public typealias Playback = MediaPlayback

    static let textSubtitleCodecs: Set<String> = ["srt", "subrip", "ass", "ssa", "mov_text", "webvtt", "vtt", "tx3g"]

    /// Direct play when Apple's player can open the file as is, else Plex remuxes (or transcodes) it to HLS.
    ///
    /// With `subtitlesFor` set, the HLS stream also carries the file's text subtitles in that language, so notes
    /// can be fitted without a Factrack server. Plex only includes embedded subtitles that are selected on the
    /// file, so this selects that track just long enough to start the stream, then puts the old choice back
    /// before returning: nothing stays changed on the server while you watch, even if the app quits.
    public func playback(for item: PlexItem, subtitlesFor lang: String? = nil,
                         keepSubtitleUntilFinish: Bool = false) async throws -> Playback {
        let media = item.media?.first
        let part = media?.parts?.first
        let container = (part?.container ?? media?.container ?? "").lowercased()
        let codec = (media?.videoCodec ?? "").lowercased()
        if let key = part?.key, ["mp4", "m4v", "mov"].contains(container), ["h264", "hevc"].contains(codec) {
            var c = URLComponents(string: uri + key)!
            c.queryItems = [.init(name: "X-Plex-Token", value: token)]
            return Playback(url: c.url!, subtitlePlaylist: nil, finish: {})
        }

        // The text subtitle track to carry, if asked for.
        let streams = part?.streams ?? []
        let subs = streams.filter { $0.isDialogue && Self.textSubtitleCodecs.contains(($0.codec ?? "").lowercased()) }
        let langs: Set<String> = lang.map { HLSSubtitleFeed.languageCodes($0) } ?? []
        let chosen = lang == nil ? nil : (subs.first { langs.contains(($0.languageCode ?? "").lowercased()) } ?? subs.first)
        let previous = streams.first { $0.streamType == 3 && ($0.selected ?? false) }?.id ?? 0
        var restore: @Sendable () async -> Void = {}
        if let chosen, let sid = chosen.id, let partID = part?.id, sid != previous {
            try? await selectSubtitle(part: partID, stream: sid)
            let server = self
            restore = { try? await server.selectSubtitle(part: partID, stream: previous) }
        }

        let session = UUID().uuidString
        var query: [URLQueryItem] = [
            .init(name: "path", value: "/library/metadata/\(item.ratingKey)"),
            .init(name: "mediaIndex", value: "0"), .init(name: "partIndex", value: "0"),
            .init(name: "protocol", value: "hls"), .init(name: "fastSeek", value: "1"),
            .init(name: "directPlay", value: "0"), .init(name: "directStream", value: "1"),
            .init(name: "directStreamAudio", value: "1"),
            .init(name: "videoQuality", value: "100"), .init(name: "maxVideoBitrate", value: "40000"),
            .init(name: "session", value: session), .init(name: "X-Plex-Session-Identifier", value: session),
            .init(name: "X-Plex-Token", value: token), .init(name: "X-Plex-Client-Identifier", value: clientID),
            .init(name: "X-Plex-Product", value: PlexHeaders.product),
            .init(name: "X-Plex-Platform", value: PlexHeaders.transcodePlatform),
            .init(name: "X-Plex-Device", value: PlexHeaders.device),
        ]
        if let chosen, let sid = chosen.id {
            query += [
                .init(name: "subtitles", value: "auto"), .init(name: "advancedSubtitles", value: "text"),
                .init(name: "subtitleStreamID", value: "\(sid)"),
                .init(name: "X-Plex-Client-Profile-Extra", value:
                    "add-transcode-target(type=subtitleProfile&context=streaming&protocol=hls&container=webvtt&subtitleCodec=webvtt)"),
            ]
        } else {
            query.append(.init(name: "subtitles", value: "none"))
        }
        var subtitlePlaylist: URL?
        var videoPlaylist: URL?
        var start = URLComponents(string: uri + "/video/:/transcode/universal/start.m3u8")!
        start.queryItems = query
        do {
            var decision = URLComponents(string: uri + "/video/:/transcode/universal/decision")!
            decision.queryItems = query
            var req = URLRequest(url: decision.url!, timeoutInterval: 30)
            req.setValue("application/json", forHTTPHeaderField: "Accept")
            let (_, resp) = try await URLSession.shared.data(for: req)
            if let http = resp as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
                throw PlexError.http(http.statusCode, "the stream decision")
            }
            if chosen != nil {
                // Start the stream now, while the subtitle is selected, and note where its subtitles are.
                (subtitlePlaylist, videoPlaylist) = try await HLSSubtitleFeed(master: start.url!).renditions()
            }
        } catch {
            await restore()
            throw error
        }
        if !keepSubtitleUntilFinish { await restore() }
        let restoreAtFinish: @Sendable () async -> Void = keepSubtitleUntilFinish ? restore : {}
        var stop = URLComponents(string: uri + "/video/:/transcode/universal/stop")!
        stop.queryItems = [.init(name: "session", value: session), .init(name: "X-Plex-Token", value: token),
                           .init(name: "X-Plex-Client-Identifier", value: clientID)]
        let stopURL = stop.url!
        return Playback(url: start.url!, subtitlePlaylist: subtitlePlaylist, finish: {
            _ = try? await URLSession.shared.data(from: stopURL)
            await restoreAtFinish()
        }, videoPlaylist: videoPlaylist)
    }

    /// Choose which subtitle track Plex has selected for a file (0 for none).
    public func selectSubtitle(part: Int, stream: Int) async throws {
        var c = URLComponents(string: uri + "/library/parts/\(part)")!
        c.queryItems = [.init(name: "subtitleStreamID", value: "\(stream)"), .init(name: "allParts", value: "1"),
                        .init(name: "X-Plex-Token", value: token)]
        var req = URLRequest(url: c.url!, timeoutInterval: 15)
        req.httpMethod = "PUT"
        headers.forEach { req.setValue($1, forHTTPHeaderField: $0) }
        let (_, resp) = try await URLSession.shared.data(for: req)
        if let http = resp as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            throw PlexError.http(http.statusCode, "choosing subtitles")
        }
    }

    /// Just the URL to play (no subtitles in the stream).
    public func playURL(for item: PlexItem) async throws -> URL {
        try await playback(for: item).url
    }

    /// The file's own dialogue subtitles as text, for fitting a community track to this copy. Prefers `lang`.
    public func dialogueSubtitles(for item: PlexItem, lang: String, version: Int = 0) async -> String? {
        guard let copies = item.media, copies.indices.contains(version) else { return nil }
        let streams = copies[version].parts?.first?.streams ?? []
        let text = streams.filter { $0.isDialogue && ["srt", "subrip"].contains(($0.codec ?? "").lowercased()) }
        let langs = HLSSubtitleFeed.languageCodes(lang)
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
