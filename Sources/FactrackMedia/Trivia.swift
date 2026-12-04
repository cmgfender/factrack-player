import Foundation
import Factrack

/// What the person chose about trivia. Every app keeps these its own way and passes them in.
public struct TriviaSettings: Sendable {
    /// Optional self-hosted Factrack server.
    public var factrackServer: String = ""
    /// With a server: ask only it, or it first and then the community (ignored without a server).
    public var source: FactrackSource.Mode = .both
    /// Where community tracks are downloaded from.
    public var trackBase: String = FactrackClient.dist.absoluteString
    public var level: Factrack.Level = .medium
    public var noteSet: Factrack.NoteSet = .all
    public var language: String = "en"
    /// Only these categories or groups (e.g. ["trivia", "goofs"]); nil or empty means every kind.
    public var categories: [String]?
    /// False leaves out notes that give away something later.
    public var spoilers: Bool = true

    public init() {}
}

/// The trivia for one item: a Factrack session plus where it came from.
public struct Trivia: Sendable {
    public var session: FactrackSession
    /// The notes are the sample built into the app (the community files weren't reachable).
    public var isSample: Bool
    public var isDemo: Bool

    public init(session: FactrackSession, isSample: Bool = false, isDemo: Bool = false) {
        self.session = session; self.isSample = isSample; self.isDemo = isDemo
    }

    public var summary: String {
        let n = session.unfitted.notes.count
        let count = n == 1 ? "1 note" : "\(n) notes"
        if isDemo { return "\(count) (demo)" }
        let from = session.origin == .server ? "from your Factrack server"
            : isSample ? "from the sample built into this app" : "from the community tracks"
        var s = "\(count) \(from)"
        if session.isFitted {
            if session.origin == .server && session.stats == nil {
                s += ", fitted to this file by the server"
            } else if let st = session.stats {
                s += ", lining up with this copy (\(st.anchored) matched so far"
                    + (st.hidden.isEmpty ? ")" : ", \(st.hidden.count) hidden)")
            }
        } else {
            s += ", at the reference copy's times until this copy's subtitles arrive"
        }
        return s
    }
}

public enum TriviaLoader {
    struct NoTrivia: LocalizedError {
        var reason: String
        var errorDescription: String? { reason }
    }

    /// Server first when there is one (it knows the exact file), then the community repository, then the sample.
    public static func load(item: PlexItem, plex: PlexServer, app: TriviaSettings) async throws -> Trivia {
        try await load(item: MediaItem(plex: item), library: PlexLibrary(plex), app: app)
    }

    /// The same for any library: Plex, Jellyfin, Emby or a Factrack server's media folders.
    public static func load(item: MediaItem, library: any MediaLibrary, app: TriviaSettings) async throws -> Trivia {
        // Which title is this? Movies by their own id, episodes by the show's id + season/episode (SPEC 2: the IMDb
        // id, else tmdb-{id}, else for a show tvdb-{id}).
        let what = await library.whatsPlaying(item)
        let imdb = what.imdb
        var serverText = app.factrackServer.trimmingCharacters(in: .whitespaces)
        // Media folders play from a Factrack server, which is always the one to ask.
        if let files = library as? ServerFilesLibrary { serverText = files.server.base.absoluteString }
        let serverURL = URL(string: serverText)
        let hasServer = !serverText.isEmpty && serverURL != nil
        let community = FactrackClient(base: URL(string: app.trackBase) ?? FactrackClient.dist)
        let source = FactrackSource(mode: hasServer ? app.source : .community, server: hasServer ? serverURL : nil,
                                    community: community)

        var trivia: Trivia?
        var problem: String?
        do {
            if let s = try await FactrackSession.load(what, source: source, set: app.noteSet, level: app.level,
                                                      lang: app.language, categories: app.categories,
                                                      spoilers: app.spoilers) {
                trivia = Trivia(session: s)
            }
        } catch {
            problem = error.localizedDescription
        }
        if trivia == nil, source.mode != .server, let imdb,
           let sample = Samples.bundle(imdb: imdb, season: what.season, episode: what.episode) {
            let track = Factrack.compile(sample, set: app.noteSet, level: app.level, lang: app.language,
                                         categories: app.categories, spoilers: app.spoilers)
            trivia = Trivia(session: FactrackSession(reference: track, bundle: sample), isSample: true)
        }
        guard let trivia else {
            if imdb == nil {
                let place = library.kind == .files ? "Your Factrack server" : library.kind.name
                throw NoTrivia(reason: "\(place) doesn't know which title this is (no IMDb, TMDB or TVDB id), so its "
                               + "notes can't be found. " + library.kind.fixMatchHelp)
            }
            throw NoTrivia(reason: problem ?? "Nobody has written notes for this title yet (\(imdb!)).")
        }
        // A subtitle file the library hands out whole fits the notes right away.
        if !trivia.session.isFitted, let srt = await library.dialogueSubtitles(for: item, lang: app.language) {
            trivia.session.addSubtitles(srt)
        }
        return trivia
    }
}

/// Tracks shipped inside the app, so it can be tried before the community files are reachable.
public enum Samples {
    public static func bundle(imdb: String, season: Int?, episode: Int?) -> TitleBundle? {
        var name = imdb
        if let season, let episode { name += String(format: "-s%02de%02d", season, episode) }
        guard let url = Bundle.module.url(forResource: name, withExtension: "bundle.json"),
              let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(TitleBundle.self, from: data)
    }

    public static var demoTrack: Track {
        let url = Bundle.module.url(forResource: "demo", withExtension: "track.json")!
        return try! JSONDecoder().decode(Track.self, from: Data(contentsOf: url))
    }

    public static var demo: Trivia { Trivia(session: FactrackSession(reference: demoTrack), isDemo: true) }

    /// The opening of Night of the Living Dead (1968, public domain), shipped inside the package so the demo
    /// plays without Plex or a network.
    public static var demoVideo: URL { Bundle.module.url(forResource: "demo", withExtension: "mp4")! }
}
