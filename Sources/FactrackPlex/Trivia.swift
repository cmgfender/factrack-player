import Foundation
import Factrack

/// What the person chose about trivia. Every app keeps these its own way and passes them in.
public struct TriviaSettings: Sendable {
    /// Optional self-hosted Factrack server, asked first.
    public var factrackServer: String = ""
    /// Where community tracks are downloaded from.
    public var trackBase: String = FactrackClient.dist.absoluteString
    public var level: Factrack.Level = .medium
    public var noteSet: Factrack.NoteSet = .all
    public var language: String = "en"

    public init() {}
}

/// The trivia for one thing being played, and where it came from.
public struct Trivia: Sendable {
    public enum Origin: Equatable, Sendable {
        case factrackServer
        case community
        case builtInSample
        case demo
    }

    public var track: Track
    public var origin: Origin
    /// True when the notes were fitted to this exact file (by the server or with its own subtitles here).
    public var fitted: Bool
    public var stats: SyncStats?
    /// Everything written for the title, so the level can change without another download.
    public var bundle: TitleBundle?
    public var cues: [Cue]?

    public init(track: Track, origin: Origin, fitted: Bool, stats: SyncStats? = nil, bundle: TitleBundle? = nil,
                cues: [Cue]? = nil) {
        self.track = track; self.origin = origin; self.fitted = fitted; self.stats = stats
        self.bundle = bundle; self.cues = cues
    }

    public var summary: String {
        let n = track.notes.count
        let count = n == 1 ? "1 note" : "\(n) notes"
        let from: String
        switch origin {
        case .factrackServer: from = "from your Factrack server"
        case .community: from = "from the community tracks"
        case .builtInSample: from = "from the sample built into this app"
        case .demo: from = "demo"
        }
        var s = "\(count) \(from)"
        if fitted {
            s += ", fitted to this file"
            if let stats { s += " (\(stats.anchored) on their own line" + (stats.hidden.isEmpty ? ")" : ", \(stats.hidden.count) hidden)") }
        } else if origin != .demo {
            s += ", not fitted (no text subtitles found, so times are the reference copy's)"
        }
        return s
    }

    /// The same title at another level or set, re-fitted, without going back to the network.
    public func recompiled(set: Factrack.NoteSet, level: Factrack.Level, lang: String) -> Trivia? {
        guard let bundle else { return nil }
        var t = self
        let compiled = Factrack.compile(bundle, set: set, level: level, lang: lang)
        if let cues, !cues.isEmpty {
            let r = Factrack.sync(compiled, cues: cues)
            t.track = r.track; t.stats = r.stats
        } else {
            t.track = compiled
        }
        return t
    }
}

public enum TriviaLoader {
    struct NoTrivia: LocalizedError {
        var reason: String
        var errorDescription: String? { reason }
    }

    /// Server first (it knows the exact file), then the community repository, then the built-in sample.
    public static func load(item: PlexItem, plex: PlexServer, app: TriviaSettings) async throws -> Trivia {
        let server = app.factrackServer.trimmingCharacters(in: .whitespaces)
        var serverProblem: String?
        if !server.isEmpty, let url = URL(string: server) {
            do {
                if let r = try await FactrackServer(base: url).notes(plexRatingKey: item.ratingKey, set: app.noteSet,
                                                                      level: app.level, lang: app.language) {
                    return Trivia(track: r.track, origin: .factrackServer, fitted: r.fittedToFile ?? false, stats: r.sync)
                }
            } catch {
                serverProblem = "Factrack server: \(error.localizedDescription)"
            }
        }

        // Which title is this? Movies by their own IMDb id, episodes by the show's id + season/episode.
        var imdb = item.imdb
        var season: Int?, episode: Int?
        if item.type == "episode" {
            season = item.parentIndex; episode = item.index
            if let show = item.grandparentRatingKey { imdb = try? await plex.metadata(show)?.imdb }
        }
        guard let imdb else {
            throw NoTrivia(reason: serverProblem ?? "Plex has no IMDb id for this item, so its track can't be found.")
        }

        var bundle: TitleBundle?
        var origin = Trivia.Origin.community
        if let base = URL(string: app.trackBase) {
            bundle = try? await FactrackClient(base: base).bundle(imdb: imdb, season: season, episode: episode)
        }
        if bundle == nil, let sample = Samples.bundle(imdb: imdb, season: season, episode: episode) {
            bundle = sample
            origin = .builtInSample
        }
        guard let bundle else {
            throw NoTrivia(reason: serverProblem ?? "Nobody has written notes for this title yet (\(imdb)).")
        }

        // Fit to this copy using its own dialogue subtitles, when Plex has text ones.
        var cues: [Cue]?
        if let srt = await plex.dialogueSubtitles(for: item, lang: app.language) {
            cues = Factrack.parseSRT(srt)
        }
        let base = Trivia(track: Track(notes: []), origin: origin, fitted: !(cues ?? []).isEmpty, stats: nil,
                          bundle: bundle, cues: cues)
        return base.recompiled(set: app.noteSet, level: app.level, lang: app.language)!
    }
}

/// Tracks shipped inside the app, so it can be tried before the community files are published.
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

    /// Apple's public HLS test stream, used by the demo so the overlay can be tried without Plex.
    public static let demoVideo = URL(string: "https://devstreaming-cdn.apple.com/videos/streaming/examples/img_bipbop_adv_example_ts/master.m3u8")!
}
