import Foundation
import Factrack

// Where the videos are. Every screen of a player works the same whatever the answer: it browses a `MediaLibrary`,
// shows `MediaItem`s and plays a `MediaPlayback`. Plex is the tested one; Jellyfin, Emby and a Factrack server's
// media folders are experimental, and apps should say so wherever the person picks.

/// The kinds of place videos can come from.
public enum MediaKind: String, Codable, CaseIterable, Hashable, Sendable, Identifiable {
    case plex, jellyfin, emby
    /// Video files in a Factrack server's media folders, played from that server.
    case files

    public var id: String { rawValue }

    /// The name to show for it.
    public var name: String {
        switch self {
        case .plex: return "Plex"
        case .jellyfin: return "Jellyfin"
        case .emby: return "Emby"
        case .files: return "Media folders"
        }
    }

    /// One line on what picking it means, for a "Where is your media?" choice.
    public var blurb: String {
        switch self {
        case .plex: return "Sign in with a code at plex.tv/link."
        case .jellyfin: return "Your Jellyfin server's address, then a Quick Connect code or your password."
        case .emby: return "Your Emby server's address, then your user name and password."
        case .files: return "Plain video files, no media server. Your Factrack server finds and plays them."
        }
    }

    /// Everything but Plex is still experimental: show an "Experimental" label beside it wherever it's picked.
    public var isExperimental: Bool { self != .plex }

    /// The label to show beside it when picking, if any.
    public var badge: String? { self == .plex ? "Recommended" : "Experimental" }

    /// The app where the person fixes a title that was matched wrongly, for messages.
    public var fixMatchHelp: String {
        switch self {
        case .plex: return "Fix the match in Plex (Fix Match), then try again."
        case .jellyfin, .emby: return "Fix the match in \(name) (Identify), then try again."
        case .files: return "Open the title on your Factrack server and use Fix match, then try again."
        }
    }
}

/// A library inside a place: Movies, TV Shows.
public struct MediaSection: Codable, Hashable, Sendable, Identifiable {
    public var id: String
    public var title: String
    /// "movie" or "show".
    public var type: String

    public init(id: String, title: String, type: String) {
        self.id = id; self.title = title; self.type = type
    }
}

/// One movie, show, season or episode, wherever it lives.
public struct MediaItem: Codable, Hashable, Sendable, Identifiable {
    /// The library's own id (Plex's ratingKey, Jellyfin's or Emby's item id, or a media folder file's id).
    public var id: String
    public var kind: MediaKind
    /// "movie", "show", "season" or "episode".
    public var type: String
    public var title: String
    public var year: Int?
    public var summary: String?
    public var durationMs: Int?
    /// Where the person stopped watching last time.
    public var resumeMs: Int?
    /// An episode's number (a season's number for a season).
    public var index: Int?
    /// An episode's season.
    public var parentIndex: Int?
    /// An episode's (or season's) show.
    public var showID: String?
    public var showTitle: String?
    /// The title's own Factrack key (SPEC 2): its IMDb id, else `tmdb-{id}`, else for a show `tvdb-{id}`.
    public var titleKey: String?
    /// For an episode, its show's key when the library already knows it (else it's looked up from `showID`).
    public var showKey: String?
    /// The library's own reference for its poster and background images.
    public var poster: String?
    public var art: String?
    /// The Plex item it was made from, for a Plex library.
    public var plex: PlexItem?

    public init(id: String, kind: MediaKind, type: String, title: String, year: Int? = nil, summary: String? = nil,
                durationMs: Int? = nil, resumeMs: Int? = nil, index: Int? = nil, parentIndex: Int? = nil,
                showID: String? = nil, showTitle: String? = nil, titleKey: String? = nil, showKey: String? = nil,
                poster: String? = nil, art: String? = nil, plex: PlexItem? = nil) {
        self.id = id; self.kind = kind; self.type = type; self.title = title; self.year = year
        self.summary = summary; self.durationMs = durationMs; self.resumeMs = resumeMs; self.index = index
        self.parentIndex = parentIndex; self.showID = showID; self.showTitle = showTitle; self.titleKey = titleKey
        self.showKey = showKey; self.poster = poster; self.art = art; self.plex = plex
    }

    public var isPlayable: Bool { type == "movie" || type == "episode" }

    /// "1994", or "Show · S1 E2" for an episode.
    public var subtitle: String {
        if type == "episode", let s = parentIndex, let e = index {
            return "\(showTitle ?? "") · S\(s) E\(e)"
        }
        return year.map(String.init) ?? ""
    }
}

/// How to play an item, and how to get its dialogue subtitles for fitting notes.
public struct MediaPlayback: Sendable {
    /// Hand this to AVPlayer.
    public var url: URL
    /// The stream's subtitle playlist, when it carries the file's text subtitles (read it with `HLSSubtitleFeed`).
    public var subtitlePlaylist: URL?
    /// Call when playback ends: tells the server to stop making the stream.
    public var finish: @Sendable () async -> Void
    /// The stream's video playlist, read from the same master as the subtitles (nil for direct play).
    public var videoPlaylist: URL?

    public init(url: URL, subtitlePlaylist: URL? = nil, finish: @escaping @Sendable () async -> Void = {},
                videoPlaylist: URL? = nil) {
        self.url = url; self.subtitlePlaylist = subtitlePlaylist; self.finish = finish
        self.videoPlaylist = videoPlaylist
    }

    public var subtitlesInStream: Bool { subtitlePlaylist != nil }
}

/// One place to browse and play from. Plex, Jellyfin, Emby and a Factrack server's media folders all answer the
/// same questions, so a player's screens never need to know which one it has.
public protocol MediaLibrary: Sendable {
    var kind: MediaKind { get }
    /// The server's name, for headers ("Living room Plex").
    var name: String { get }
    /// Movie and TV libraries.
    func sections() async throws -> [MediaSection]
    /// The movies or shows in one library, by title.
    func items(in section: MediaSection) async throws -> [MediaItem]
    /// A show's seasons, or a season's episodes.
    func children(of item: MediaItem) async throws -> [MediaItem]
    /// One item by its id (fresh, with its files and subtitle tracks).
    func item(id: String) async throws -> MediaItem?
    /// Movies, shows and episodes whose title matches.
    func search(_ query: String) async throws -> [MediaItem]
    /// The poster (or with `art`, the background) at about this size; nil when there is none.
    func imageURL(_ item: MediaItem, art: Bool, width: Int, height: Int) -> URL?
    /// How to play it. With `subtitlesFor`, the stream also carries the file's text subtitles in that language
    /// when it can, so notes can be fitted without a Factrack server.
    func playback(for item: MediaItem, subtitlesFor lang: String?) async throws -> MediaPlayback
    /// The file's own dialogue subtitles as text, for fitting a community track to this copy. Prefers `lang`.
    func dialogueSubtitles(for item: MediaItem, lang: String) async -> String?
}

extension MediaLibrary {
    /// The key the notes are filed under (SPEC 2): the movie's own, or for an episode its show's, with season and
    /// episode.
    public func whatsPlaying(_ item: MediaItem) async -> WhatsPlaying {
        if item.type == "episode" {
            var show = item.showKey
            if show == nil, let id = item.showID { show = try? await self.item(id: id)?.titleKey }
            return WhatsPlaying(imdb: show, season: item.parentIndex, episode: item.index, library: kind.rawValue,
                                item: item.id)
        }
        return WhatsPlaying(imdb: item.titleKey, library: kind.rawValue, item: item.id)
    }
}

// MARK: - Plex as a MediaLibrary

extension MediaItem {
    /// A Plex item as a media item.
    public init(plex p: PlexItem) {
        self.init(id: p.ratingKey, kind: .plex, type: p.type ?? "movie", title: p.title, year: p.year,
                  summary: p.summary, durationMs: p.duration, resumeMs: p.viewOffset, index: p.index,
                  parentIndex: p.parentIndex, showID: p.grandparentRatingKey,
                  showTitle: p.grandparentTitle, titleKey: p.titleKey, poster: p.thumb, art: p.art, plex: p)
    }
}

/// A signed-in Plex Media Server.
public struct PlexLibrary: MediaLibrary {
    public let server: PlexServer
    public init(_ server: PlexServer) { self.server = server }

    public var kind: MediaKind { .plex }
    public var name: String { server.name }

    public func sections() async throws -> [MediaSection] {
        try await server.sections().map { MediaSection(id: $0.key, title: $0.title, type: $0.type ?? "movie") }
    }

    public func items(in section: MediaSection) async throws -> [MediaItem] {
        try await server.items(section: section.id).map(MediaItem.init(plex:))
    }

    public func children(of item: MediaItem) async throws -> [MediaItem] {
        try await server.children(of: item.id).map(MediaItem.init(plex:))
    }

    public func item(id: String) async throws -> MediaItem? {
        try await server.metadata(id).map(MediaItem.init(plex:))
    }

    public func search(_ query: String) async throws -> [MediaItem] {
        try await server.search(query).map(MediaItem.init(plex:))
    }

    public func imageURL(_ item: MediaItem, art: Bool, width: Int, height: Int) -> URL? {
        server.imageURL(art ? item.art : item.poster, width: width, height: height)
    }

    private func plexItem(_ item: MediaItem) async throws -> PlexItem {
        if let p = item.plex, p.media != nil { return p }
        if let p = try await server.metadata(item.id) { return p }
        throw PlexError.http(404, "/library/metadata/\(item.id)")
    }

    public func playback(for item: MediaItem, subtitlesFor lang: String?) async throws -> MediaPlayback {
        try await server.playback(for: plexItem(item), subtitlesFor: lang)
    }

    public func dialogueSubtitles(for item: MediaItem, lang: String) async -> String? {
        guard let p = try? await plexItem(item) else { return nil }
        return await server.dialogueSubtitles(for: p, lang: lang)
    }
}
