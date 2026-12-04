import Foundation
import Factrack

/// Plain video files in a Factrack server's media folders (experimental), played from that server over the home
/// network. The server works out each title from the file (SPEC Appendix D) and fits the notes to it, so nothing
/// here reads subtitles.
public struct ServerFilesLibrary: MediaLibrary {
    public let server: FactrackServer
    public let serverName: String

    public init(server: URL, name: String = "") {
        self.server = FactrackServer(base: server)
        self.serverName = name.isEmpty ? (server.host ?? "Factrack server") : name
    }

    public var kind: MediaKind { .files }
    public var name: String { serverName }

    /// True when the server has media folders set up (it reads one place at a time).
    public func isAvailable() async -> Bool {
        ((try? await server.libraries()) ?? []).contains { $0.kind == "files" }
    }

    func all() async throws -> [FactrackServer.MediaFile] { try await server.mediaFiles() }

    static func showID(_ title: String) -> String { "show:" + title }
    static func seasonID(_ title: String, _ season: Int) -> String { "season:\(season):" + title }

    /// "movies/tt0111161" → "tt0111161"; "tv/tt0903747/s01e02" → "tt0903747".
    static func keyPart(_ key: String?) -> String? {
        guard let parts = key?.split(separator: "/"), parts.count >= 2 else { return nil }
        return String(parts[1])
    }

    func mediaItem(_ f: FactrackServer.MediaFile) -> MediaItem {
        let episode = f.kind == "episode"
        return MediaItem(id: f.id, kind: .files, type: episode ? "episode" : "movie",
                         title: f.title, year: f.year,
                         index: f.episode, parentIndex: f.season, showID: f.show.map(Self.showID), showTitle: f.show,
                         titleKey: episode ? nil : Self.keyPart(f.key), showKey: episode ? Self.keyPart(f.key) : nil)
    }

    public func sections() async throws -> [MediaSection] {
        let files = try await all()
        var out: [MediaSection] = []
        if files.contains(where: { $0.kind != "episode" }) { out.append(MediaSection(id: "movies", title: "Movies", type: "movie")) }
        if files.contains(where: { $0.kind == "episode" }) { out.append(MediaSection(id: "shows", title: "TV Shows", type: "show")) }
        return out
    }

    public func items(in section: MediaSection) async throws -> [MediaItem] {
        let files = try await all()
        if section.type == "movie" {
            return files.filter { $0.kind != "episode" }.map { mediaItem($0) }
                .sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
        }
        var shows: [String: MediaItem] = [:]
        for f in files where f.kind == "episode" {
            let title = f.show ?? f.title
            if shows[title] == nil {
                shows[title] = MediaItem(id: Self.showID(title), kind: .files, type: "show", title: title,
                                         titleKey: Self.keyPart(f.key))
            } else if shows[title]?.titleKey == nil {
                shows[title]?.titleKey = Self.keyPart(f.key)
            }
        }
        return shows.values.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
    }

    public func children(of parent: MediaItem) async throws -> [MediaItem] {
        let files = try await all().filter { $0.kind == "episode" }
        if parent.type == "show" {
            let seasons = Set(files.filter { ($0.show ?? $0.title) == parent.title }.compactMap(\.season)).sorted()
            return seasons.map {
                MediaItem(id: Self.seasonID(parent.title, $0), kind: .files, type: "season", title: "Season \($0)",
                          index: $0, showID: parent.id, showTitle: parent.title)
            }
        }
        if parent.type == "season" {
            let show = parent.showTitle ?? ""
            return files.filter { ($0.show ?? $0.title) == show && $0.season == parent.index }.map { mediaItem($0) }
                .sorted { ($0.index ?? 0) < ($1.index ?? 0) }
        }
        return []
    }

    public func item(id: String) async throws -> MediaItem? {
        if id.hasPrefix("show:") {
            let title = String(id.dropFirst(5))
            return try await items(in: MediaSection(id: "shows", title: "TV Shows", type: "show"))
                .first { $0.title == title }
        }
        return try await all().first { $0.id == id }.map { mediaItem($0) }
    }

    public func search(_ query: String) async throws -> [MediaItem] {
        try await server.mediaFiles(query: query, limit: 100).map { mediaItem($0) }
    }

    /// Plain files have no artwork: apps show the title instead.
    public func imageURL(_ item: MediaItem, art: Bool, width: Int, height: Int) -> URL? { nil }

    public func playback(for item: MediaItem, subtitlesFor lang: String?) async throws -> MediaPlayback {
        guard let f = try await all().first(where: { $0.id == item.id }) else {
            throw FactrackError.http(404)
        }
        // The server plays its files only to devices on its own network.
        return MediaPlayback(url: server.streamURL(f))
    }

    /// The server fits the notes to the file itself, so the app needs no subtitles.
    public func dialogueSubtitles(for item: MediaItem, lang: String) async -> String? { nil }
}
