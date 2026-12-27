import Foundation

/// Where notes come from: your own Factrack server, the community repository, or both.
public struct FactrackSource: Sendable {
    public enum Mode: String, CaseIterable, Codable, Sendable {
        /// Only the community repository. Needs no server; notes are fitted on the device.
        case community
        /// Only your Factrack server's own notes (written, edited or imported there), fitted to the exact file.
        case server
        /// The server when it has the title, else the community repository.
        case both
    }

    public var mode: Mode
    public var server: URL?
    public var community: FactrackClient

    /// Community only: works out of the box, no server.
    public static let community = FactrackSource(mode: .community)

    public init(mode: Mode = .both, server: URL? = nil, community: FactrackClient = FactrackClient()) {
        self.mode = mode
        self.server = server
        self.community = community
    }
}

/// What's playing, in whatever ids the player has.
public struct WhatsPlaying: Sendable {
    /// The movie's IMDb id, or the show's for an episode.
    public var imdb: String?
    public var season: Int?
    public var episode: Int?
    /// The Plex item's ratingKey, when the player plays from Plex (lets a Factrack server fit to that exact file).
    public var plexRatingKey: String?
    /// The selected zero-based media version for servers that support it.
    public var mediaVersion: Int?
    /// Where the file comes from, for a Factrack server that has the same library (SPEC 10): "plex", "jellyfin",
    /// "emby" or "files". With `libraryItem`, the server fits notes to that exact file.
    public var library: String?
    /// The library's own id for the item: Plex's ratingKey, Jellyfin's or Emby's item id, or a media folder file's id.
    public var libraryItem: String?
    /// The copy's cut, as the library names it (Plex's `editionTitle`, e.g. "Director's Cut"), and its running
    /// time. Until the copy's dialogue arrives, notes move to that cut when the title maps it (SPEC 6.7).
    public var edition: String?
    public var durationMs: Int?

    public init(imdb: String? = nil, season: Int? = nil, episode: Int? = nil, plexRatingKey: String? = nil) {
        self.imdb = imdb; self.season = season; self.episode = episode; self.plexRatingKey = plexRatingKey
    }

    public init(imdb: String? = nil, season: Int? = nil, episode: Int? = nil, library: String, item: String) {
        self.imdb = imdb; self.season = season; self.episode = episode
        self.library = library; self.libraryItem = item
        if library == "plex" { plexRatingKey = item }
    }
}

/// The trivia for one playback, with or without a server. The two-line integration:
///
///     let trivia = try await FactrackSession.load(WhatsPlaying(imdb: "tt0111161"))
///     trivia?.notes(at: positionMs)               // what to show now
///
/// Without a server, notes start at the reference copy's times. Give the session the copy's own dialogue
/// subtitles, all at once or piece by piece as a stream delivers them, and it lines the notes up with this copy:
///
///     trivia?.addSubtitles(srtOrWebVTTText)      // any time, as often as you like
///
/// With a Factrack server (source `.server` or `.both`), notes arrive already fitted to the file.
public final class FactrackSession: @unchecked Sendable {
    public enum Origin: String, Sendable {
        case server, community
    }

    /// Notes to show right now (fitted as far as the subtitles seen so far allow).
    public var track: Track { lock.withLock { current } }
    /// The notes at the reference copy's times, before any fitting.
    public var unfitted: Track { lock.withLock { reference } }
    /// Where the notes came from.
    public let origin: Origin
    /// True once the notes are lined up with this copy (by the server, or from its subtitles).
    public var isFitted: Bool { lock.withLock { fittedByServer || !cues.isEmpty } }
    /// How the last fit went (nil before any subtitles).
    public var stats: SyncStats? { lock.withLock { lastStats } }
    /// Everything written for the title, when it came from the community (lets an app change level instantly).
    public let bundle: TitleBundle?
    /// Called (on any thread) whenever `track` changes.
    public var onChange: (@Sendable (Track) -> Void)?

    private let lock = NSLock()
    private var reference: Track
    private var current: Track
    private var cues: [Cue] = []
    private var cueKeys = Set<String>()
    private var lastStats: SyncStats?
    private let fittedByServer: Bool
    /// The copy's cut and running time, used until its dialogue arrives (SPEC 6.7).
    public let edition: String?
    public let durationMs: Int?
    /// The MPEG-TS time (90 kHz) of the copy's start, for HLS WebVTT segments (SPEC 6.1). Plex: the default.
    public let tsZero: Int

    /// `edition` and `durationMs` say which cut this copy is (e.g. Plex's edition title and the item's duration):
    /// without dialogue, notes move to that cut when the title maps it, and hide in scenes it doesn't have.
    public init(reference: Track, origin: Origin = .community, fittedByServer: Bool = false, bundle: TitleBundle? = nil,
                tsZero: Int = 900_000, edition: String? = nil, durationMs: Int? = nil) {
        self.tsZero = tsZero
        self.reference = reference
        self.origin = origin
        self.fittedByServer = fittedByServer
        self.bundle = bundle
        self.edition = edition
        self.durationMs = durationMs
        self.current = reference
        self.current = withoutDialogue()
    }

    /// The track to show before any dialogue: moved to this copy's cut when it is known and mapped.
    private func withoutDialogue() -> Track {
        guard !fittedByServer, edition != nil || durationMs != nil else { return reference }
        return Factrack.toCut(reference, edition: edition, durationMs: durationMs).track
    }

    /// Find the trivia for what's playing. Nil when nobody has written notes for it.
    public static func load(_ what: WhatsPlaying, source: FactrackSource = FactrackSource(),
                            set: Factrack.NoteSet = .official, level: Factrack.Level = .medium,
                            lang: String = Factrack.defaultLanguage, categories: [String]? = nil,
                            spoilers: Bool = true) async throws -> FactrackSession? {
        var serverError: Error?
        if source.mode != .community, let url = source.server {
            let server = FactrackServer(base: url)
            // As in every Factrack library (SPEC 10): .server asks for source=server, only the notes saved on that
            // server; .both asks it for both.
            let serverSource: FactrackSource.Mode = source.mode
            do {
                // Plex keeps its own route, which every server version has; the others use the media route.
                let exact: FactrackServer.PlexNotes?
                if let key = what.plexRatingKey {
                    exact = try await server.notes(plexRatingKey: key, source: serverSource, set: set, level: level,
                                                   lang: lang, categories: categories, spoilers: spoilers, version: what.mediaVersion)
                } else if let library = what.library, let item = what.libraryItem {
                    exact = try await server.notes(library: library, item: item, source: serverSource, set: set,
                                                   level: level, lang: lang, categories: categories,
                                                   spoilers: spoilers, version: what.mediaVersion)
                } else {
                    exact = nil
                }
                if let r = exact {
                    // Fitted to the exact Plex file when the server could read its subtitles.
                    return FactrackSession(reference: r.track, origin: .server, fittedByServer: r.fittedToFile ?? false,
                                           edition: what.edition, durationMs: what.durationMs)
                }
                if let imdb = what.imdb,
                   let t = try await server.track(imdb: imdb, season: what.season, episode: what.episode,
                                                  source: serverSource, set: set, level: level, lang: lang,
                                                  categories: categories, spoilers: spoilers) {
                    return FactrackSession(reference: t, origin: .server, edition: what.edition,
                                           durationMs: what.durationMs)
                }
            } catch {
                serverError = error
            }
        }
        if source.mode == .server {
            if let serverError { throw serverError }
            return nil
        }
        guard let imdb = what.imdb else { return nil }
        guard let bundle = try await source.community.bundle(imdb: imdb, season: what.season, episode: what.episode)
        else { return nil }
        return FactrackSession(reference: Factrack.compile(bundle, set: set, level: level, lang: lang,
                                                           categories: categories, spoilers: spoilers), bundle: bundle,
                               edition: what.edition, durationMs: what.durationMs)
    }

    /// Notes on screen at `ms`.
    public func notes(at ms: Int) -> [Note] { track.notes(at: ms) }

    /// Feed the copy's dialogue subtitles (SRT or WebVTT text, a whole file or one segment of a stream).
    public func addSubtitles(_ text: String) { addCues(Factrack.parseSubtitles(text, tsZero: tsZero)) }

    /// Feed dialogue cues. Re-fits every note against all the cues seen so far. Ignored when the server fitted.
    public func addCues(_ new: [Cue]) {
        guard !fittedByServer, !new.isEmpty else { return }
        let changed: Track? = lock.withLock {
            var added = false
            for c in new where Factrack.isPlayable(c) && cueKeys.insert("\(c.startMs)|\(c.endMs)|\(c.text)").inserted {
                cues.append(c)
                added = true
            }
            guard added else { return nil }
            // By start, then end, in arrival order where both tie (a stable sort).
            cues = cues.enumerated().sorted { a, b in
                (a.element.startMs, a.element.endMs, a.offset) < (b.element.startMs, b.element.endMs, b.offset)
            }.map(\.element)
            let fitted = refit()
            defer { current = fitted }  // its running time grows with each piece, even when no note moves
            return fitted.notes != current.notes ? fitted : nil
        }
        if let changed { onChange?(changed) }
    }

    /// Fit to every cue so far, keeping only notes that start before the end of the last cue received: later
    /// notes appear once their dialogue arrives. Call with the lock held.
    private func refit() -> Track {
        let r = Factrack.sync(reference, cues: cues, edition: edition, durationMs: durationMs, live: true)
        lastStats = r.stats
        var t = r.track
        let lastEnd = cues.map(\.endMs).max() ?? 0
        t.notes = t.notes.filter { $0.startMs <= lastEnd }
        return t
    }

    /// Switch to another set, level or language without downloading again (community notes only).
    /// Returns false when the notes came from a server (ask it again instead).
    @discardableResult
    public func change(set: Factrack.NoteSet, level: Factrack.Level, lang: String = Factrack.defaultLanguage,
                       categories: [String]? = nil, spoilers: Bool = true) -> Bool {
        guard let bundle else { return false }
        let t: Track = lock.withLock {
            reference = Factrack.compile(bundle, set: set, level: level, lang: lang, categories: categories,
                                         spoilers: spoilers)
            current = cues.isEmpty ? withoutDialogue() : refit()
            return current
        }
        onChange?(t)
        return true
    }
}
