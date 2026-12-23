import Foundation
import Factrack

// Jellyfin and Emby (experimental). The two share most of their API: Jellyfin began as a fork of Emby. What
// differs here: how a request says who it is (Jellyfin: the Authorization header; Emby: X-Emby-Authorization and
// X-Emby-Token), and Quick Connect, Jellyfin's sign-in with a code, which Emby doesn't have.

public enum JellyfinError: LocalizedError {
    case http(String, Int, String)
    case notThatServer(String)
    case quickConnectOff
    case signInFailed(String)

    public var errorDescription: String? {
        switch self {
        case .http(let name, let code, let what): return "\(name) answered \(code) for \(what)."
        case .notThatServer(let name): return "That address didn't answer like a \(name) server."
        case .quickConnectOff:
            return "Quick Connect is turned off on this Jellyfin server. Turn it on in Dashboard, General, or sign "
                + "in with a user name and password."
        case .signInFailed(let name): return "\(name) didn't sign in. Check the user name and password."
        }
    }
}

/// A Jellyfin or Emby server, signed in as one user once `token` and `userID` are set.
public struct JellyfinServer: Codable, Hashable, Sendable {
    /// .jellyfin or .emby.
    public let kind: MediaKind
    public let url: String
    public var token: String
    public var userID: String
    public var deviceID: String
    /// The server's own name.
    public var name: String

    public init(kind: MediaKind, url: String, token: String = "", userID: String = "", deviceID: String,
                name: String = "") {
        precondition(kind == .jellyfin || kind == .emby)
        self.kind = kind
        self.url = url.hasSuffix("/") ? String(url.dropLast()) : url
        self.token = token; self.userID = userID; self.deviceID = deviceID
        self.name = name.isEmpty ? kind.name : name
    }

    public var isSignedIn: Bool { !token.isEmpty && !userID.isEmpty }

    var authValue: String {
        var parts = ["Client=\"\(PlexHeaders.product)\"", "Device=\"\(PlexHeaders.device)\"",
                     "DeviceId=\"\(deviceID)\"", "Version=\"0.1\""]
        if kind == .jellyfin && !token.isEmpty { parts.append("Token=\"\(token)\"") }
        return "MediaBrowser " + parts.joined(separator: ", ")
    }

    public var headers: [String: String] {
        var h = ["Accept": "application/json"]
        if kind == .emby {
            h["X-Emby-Authorization"] = authValue
            if !token.isEmpty { h["X-Emby-Token"] = token }
        } else {
            h["Authorization"] = authValue
        }
        return h
    }

    func request(_ path: String, query: [URLQueryItem] = [], method: String = "GET", body: [String: Any]? = nil,
                 timeout: TimeInterval = 20) async throws -> Data {
        var c = URLComponents(string: url + path)!
        if !query.isEmpty { c.queryItems = query }
        var req = URLRequest(url: c.url!, timeoutInterval: timeout)
        req.httpMethod = method
        headers.forEach { req.setValue($1, forHTTPHeaderField: $0) }
        if let body {
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.httpBody = try JSONSerialization.data(withJSONObject: body)
        }
        let (data, resp) = try await URLSession.shared.data(for: req)
        if let http = resp as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            throw JellyfinError.http(kind.name, http.statusCode, path)
        }
        return data
    }

    func json<T: Decodable>(_ type: T.Type, _ path: String, query: [URLQueryItem] = [], method: String = "GET",
                            body: [String: Any]? = nil, timeout: TimeInterval = 20) async throws -> T {
        try JSONDecoder().decode(T.self, from: await request(path, query: query, method: method, body: body,
                                                             timeout: timeout))
    }

    // MARK: Who it is

    public struct PublicInfo: Decodable, Sendable {
        public let Id: String?
        public let ServerName: String?
        public let Version: String?
        public let ProductName: String?
    }

    /// No sign-in needed. Fills in `name`; throws when the address isn't this kind of server.
    public mutating func check() async throws -> PublicInfo {
        let info: PublicInfo
        do {
            info = try await json(PublicInfo.self, "/System/Info/Public", timeout: 8)
        } catch is DecodingError {
            throw JellyfinError.notThatServer(kind.name)   // something else answers there: a router's page, say
        }
        guard info.Id != nil else { throw JellyfinError.notThatServer(kind.name) }
        let product = (info.ProductName ?? "").lowercased()
        if kind == .jellyfin && !product.contains("jellyfin") && !product.isEmpty { throw JellyfinError.notThatServer("Jellyfin") }
        if kind == .emby && product.contains("jellyfin") { throw JellyfinError.notThatServer("Emby") }
        name = info.ServerName ?? kind.name
        return info
    }

    // MARK: Signing in

    public struct QuickConnect: Decodable, Sendable {
        public let Secret: String
        public let Code: String
        public let Authenticated: Bool?
    }

    /// Jellyfin only: a code the person types in any signed-in Jellyfin app (Settings, Quick Connect).
    public func quickConnectStart() async throws -> QuickConnect {
        guard kind == .jellyfin else { throw JellyfinError.quickConnectOff }
        do {
            return try await json(QuickConnect.self, "/QuickConnect/Initiate", method: "POST")
        } catch JellyfinError.http(_, let code, _) where code == 401 || code == 403 || code == 404 {
            throw JellyfinError.quickConnectOff
        }
    }

    /// True once the person has entered the code.
    public func quickConnectDone(_ secret: String) async throws -> Bool {
        try await json(QuickConnect.self, "/QuickConnect/Connect", query: [.init(name: "Secret", value: secret)])
            .Authenticated ?? false
    }

    struct SignedIn: Decodable {
        struct Account: Decodable { let Id: String; let Name: String? }
        let AccessToken: String?
        let User: Account?
    }

    public mutating func quickConnectFinish(_ secret: String) async throws {
        try adopt(await json(SignedIn.self, "/Users/AuthenticateWithQuickConnect", method: "POST",
                             body: ["Secret": secret]))
    }

    public mutating func signIn(user: String, password: String) async throws {
        do {
            try adopt(await json(SignedIn.self, "/Users/AuthenticateByName", method: "POST",
                                 body: ["Username": user, "Pw": password]))
        } catch JellyfinError.http(_, let code, _) where code == 401 || code == 403 {
            throw JellyfinError.signInFailed(kind.name)
        }
    }

    mutating func adopt(_ s: SignedIn) throws {
        guard let token = s.AccessToken, !token.isEmpty, let user = s.User else {
            throw JellyfinError.signInFailed(kind.name)
        }
        self.token = token
        self.userID = user.Id
    }

    // MARK: Titles

    struct Page: Decodable {
        let Items: [Item]?
        let TotalRecordCount: Int?
    }

    struct Item: Decodable {
        struct Stream: Decodable {
            let `Type`: String?
            let Index: Int?
            let Codec: String?
            let Language: String?
            let IsForced: Bool?
            let IsExternal: Bool?
            let IsTextSubtitleStream: Bool?
        }
        struct Source: Decodable {
            let Id: String?
            let Container: String?
            let Path: String?
            let MediaStreams: [Stream]?
        }
        struct Progress: Decodable { let PlaybackPositionTicks: Int64? }

        let Id: String
        let Name: String?
        let `Type`: String?
        let CollectionType: String?
        let ProductionYear: Int?
        let Overview: String?
        let RunTimeTicks: Int64?
        let IndexNumber: Int?
        let ParentIndexNumber: Int?
        let SeriesId: String?
        let SeriesName: String?
        let ProviderIds: [String: String]?
        let ImageTags: [String: String]?
        let BackdropImageTags: [String]?
        let MediaSources: [Source]?
        let MediaStreams: [Stream]?
        let UserData: Progress?
    }

    static let fields = "ProviderIds,Overview,MediaSources,MediaStreams,ProductionYear"

    /// SPEC 2 keys from provider ids: the IMDb id, else tmdb-{id}, else for a show tvdb-{id}.
    static func titleKey(_ ids: [String: String]?, show: Bool) -> String? {
        var low: [String: String] = [:]
        for (k, v) in ids ?? [:] { low[k.lowercased()] = v.trimmingCharacters(in: .whitespaces) }
        if let imdb = low["imdb"]?.lowercased(), imdb.range(of: #"^tt[0-9]{1,12}$"#, options: .regularExpression) != nil {
            return imdb
        }
        func num(_ k: String) -> String? {
            guard let v = low[k], v.range(of: #"^[1-9][0-9]{0,11}$"#, options: .regularExpression) != nil else { return nil }
            return v
        }
        if let tmdb = num("tmdb") { return "tmdb-\(tmdb)" }
        if show, let tvdb = num("tvdb") { return "tvdb-\(tvdb)" }
        return nil
    }

    func mediaItem(_ it: Item) -> MediaItem {
        let type: String
        switch (it.`Type` ?? "").lowercased() {
        case "series": type = "show"
        case "season": type = "season"
        case "episode": type = "episode"
        default: type = "movie"
        }
        return MediaItem(id: it.Id, kind: kind, type: type, title: it.Name ?? "", year: it.ProductionYear,
                         summary: it.Overview, durationMs: it.RunTimeTicks.map { Int($0 / 10_000) },
                         resumeMs: it.UserData?.PlaybackPositionTicks.flatMap { $0 > 0 ? Int($0 / 10_000) : nil },
                         index: it.IndexNumber, parentIndex: type == "episode" ? it.ParentIndexNumber : nil,
                         showID: it.SeriesId, showTitle: it.SeriesName,
                         titleKey: type == "season" ? nil : Self.titleKey(it.ProviderIds, show: type == "show"),
                         poster: (it.ImageTags?["Primary"] != nil) ? "Primary" : nil,
                         art: (it.BackdropImageTags?.isEmpty == false) ? "Backdrop/0" : nil)
    }

    func userItems(_ query: [URLQueryItem]) async throws -> [Item] {
        var out: [Item] = []
        var start = 0
        while true {
            let page = try await json(Page.self, "/Users/\(userID)/Items", query: query + [
                .init(name: "StartIndex", value: String(start)), .init(name: "Limit", value: "500"),
            ])
            let rows = page.Items ?? []
            out += rows
            start += rows.count
            if rows.isEmpty || start >= (page.TotalRecordCount ?? 0) { return out }
        }
    }

    func rawItem(_ id: String) async throws -> Item? {
        do {
            return try await json(Item.self, "/Users/\(userID)/Items/\(id)",
                                  query: [.init(name: "Fields", value: Self.fields)])
        } catch JellyfinError.http(_, 404, _) {
            return nil
        }
    }

    /// The URL to play a file directly, or through the server's own HLS when Apple's player can't open it.
    func playURL(_ it: Item, subtitleIndex: Int?) -> (URL, session: String, direct: Bool) {
        let source = it.MediaSources?.first
        let container = (source?.Container ?? "").lowercased()
        let video = (source?.MediaStreams ?? it.MediaStreams ?? []).first { $0.`Type` == "Video" }
        let codec = (video?.Codec ?? "").lowercased()
        let session = UUID().uuidString
        let direct = subtitleIndex == nil && ["mp4", "m4v", "mov"].contains(container) && ["h264", "hevc"].contains(codec)
        if direct {
            var c = URLComponents(string: url + "/Videos/\(it.Id)/stream")!
            c.queryItems = [.init(name: "static", value: "true"), .init(name: "MediaSourceId", value: source?.Id ?? it.Id),
                            .init(name: "api_key", value: token)]
            return (c.url!, session, true)
        }
        var c = URLComponents(string: url + "/Videos/\(it.Id)/master.m3u8")!
        var q: [URLQueryItem] = [
            .init(name: "MediaSourceId", value: source?.Id ?? it.Id), .init(name: "DeviceId", value: deviceID),
            .init(name: "PlaySessionId", value: session), .init(name: "api_key", value: token),
            .init(name: "VideoCodec", value: "h264,hevc"), .init(name: "AudioCodec", value: "aac,ac3,eac3"),
            .init(name: "SegmentContainer", value: "mp4"), .init(name: "MaxStreamingBitrate", value: "40000000"),
            .init(name: "TranscodingMaxAudioChannels", value: "6"), .init(name: "RequireAvc", value: "false"),
        ]
        if let subtitleIndex {
            q += [.init(name: "SubtitleStreamIndex", value: String(subtitleIndex)),
                  .init(name: "SubtitleMethod", value: "Hls")]
        }
        c.queryItems = q
        return (c.url!, session, false)
    }

    static let textCodecs: Set<String> = ["srt", "subrip", "ass", "ssa", "vtt", "webvtt", "mov_text"]

    func dialogueStreams(_ it: Item, lang: String) -> [Item.Stream] {
        let streams = (it.MediaSources?.first?.MediaStreams ?? it.MediaStreams ?? []).filter {
            $0.`Type` == "Subtitle" && !($0.IsForced ?? false)
                && (($0.IsTextSubtitleStream ?? false) || Self.textCodecs.contains(($0.Codec ?? "").lowercased()))
                && !["zxx", "mis"].contains(($0.Language ?? "").lowercased())
        }
        let langs = HLSSubtitleFeed.languageCodes(lang)
        return streams.filter { langs.contains(($0.Language ?? "").lowercased()) }
            + streams.filter { !langs.contains(($0.Language ?? "").lowercased()) }
    }
}

/// A signed-in Jellyfin or Emby server as a MediaLibrary.
public struct JellyfinLibrary: MediaLibrary {
    public let server: JellyfinServer
    public init(_ server: JellyfinServer) { self.server = server }

    public var kind: MediaKind { server.kind }
    public var name: String { server.name }

    struct Views: Decodable { let Items: [JellyfinServer.Item]? }

    public func sections() async throws -> [MediaSection] {
        let views = try await server.json(Views.self, "/Users/\(server.userID)/Views").Items ?? []
        return views.compactMap { v in
            switch (v.CollectionType ?? "").lowercased() {
            case "movies": return MediaSection(id: v.Id, title: v.Name ?? "Movies", type: "movie")
            case "tvshows": return MediaSection(id: v.Id, title: v.Name ?? "TV Shows", type: "show")
            default: return nil
            }
        }
    }

    public func items(in section: MediaSection) async throws -> [MediaItem] {
        try await server.userItems([
            .init(name: "ParentId", value: section.id), .init(name: "Recursive", value: "true"),
            .init(name: "IncludeItemTypes", value: section.type == "show" ? "Series" : "Movie"),
            .init(name: "SortBy", value: "SortName"), .init(name: "SortOrder", value: "Ascending"),
            .init(name: "Fields", value: "ProviderIds,Overview,ProductionYear"),
        ]).map(server.mediaItem)
    }

    public func children(of item: MediaItem) async throws -> [MediaItem] {
        var query: [URLQueryItem] = [.init(name: "ParentId", value: item.id),
                                     .init(name: "Fields", value: "ProviderIds,Overview,MediaSources"),
                                     .init(name: "SortBy", value: "IndexNumber")]
        if item.type == "season" { query.append(.init(name: "IncludeItemTypes", value: "Episode")) }
        var out = try await server.userItems(query).map(server.mediaItem)
        if item.type == "show" { out = out.filter { $0.type == "season" } }
        // Seasons know their show; episodes from a season list carry it too.
        for i in out.indices where out[i].showID == nil {
            out[i].showID = item.type == "show" ? item.id : item.showID
            out[i].showTitle = out[i].showTitle ?? (item.type == "show" ? item.title : item.showTitle)
        }
        return out
    }

    public func item(id: String) async throws -> MediaItem? {
        try await server.rawItem(id).map(server.mediaItem)
    }

    public func search(_ query: String) async throws -> [MediaItem] {
        try await server.userItems([
            .init(name: "SearchTerm", value: query), .init(name: "Recursive", value: "true"),
            .init(name: "IncludeItemTypes", value: "Movie,Series,Episode"), .init(name: "Limit", value: "50"),
            .init(name: "Fields", value: "ProviderIds,ProductionYear"),
        ]).map(server.mediaItem)
    }

    public func imageURL(_ item: MediaItem, art: Bool, width: Int, height: Int) -> URL? {
        guard let path = art ? item.art : item.poster else { return nil }
        var c = URLComponents(string: server.url + "/Items/\(item.id)/Images/\(path)")!
        c.queryItems = [.init(name: "maxWidth", value: String(width)), .init(name: "maxHeight", value: String(height)),
                        .init(name: "quality", value: "90"), .init(name: "api_key", value: server.token)]
        return c.url
    }

    public func playback(for item: MediaItem, subtitlesFor lang: String?) async throws -> MediaPlayback {
        guard let it = try await server.rawItem(item.id) else { throw JellyfinError.http(kind.name, 404, "/Items/\(item.id)") }
        let sub = lang.flatMap { server.dialogueStreams(it, lang: $0).first?.Index }
        let (url, session, direct) = server.playURL(it, subtitleIndex: sub)
        var subtitlePlaylist: URL?, videoPlaylist: URL?
        if !direct, sub != nil {
            if let r = try? await HLSSubtitleFeed(master: url).renditions() {
                subtitlePlaylist = r.subtitles; videoPlaylist = r.video
            }
        }
        let srv = server
        return MediaPlayback(url: url, subtitlePlaylist: subtitlePlaylist, finish: {
            // Tell the server to stop making the stream.
            _ = try? await srv.request("/Videos/ActiveEncodings", query: [
                .init(name: "DeviceId", value: srv.deviceID), .init(name: "PlaySessionId", value: session),
            ], method: "DELETE")
        }, videoPlaylist: videoPlaylist)
    }

    public func dialogueSubtitles(for item: MediaItem, lang: String) async -> String? {
        guard let it = try? await server.rawItem(item.id) else { return nil }
        let source = it.MediaSources?.first?.Id ?? it.Id
        for s in server.dialogueStreams(it, lang: lang) {
            guard let index = s.Index,
                  let data = try? await server.request("/Videos/\(it.Id)/\(source)/Subtitles/\(index)/Stream.srt"),
                  let body = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1),
                  body.contains("-->") else { continue }
            return body
        }
        return nil
    }
}
