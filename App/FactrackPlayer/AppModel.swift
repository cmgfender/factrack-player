import Foundation
import Observation
@_exported import Factrack
@_exported import FactrackMedia

/// Everything the app remembers: where the media is, and how trivia should look.
@Observable
final class AppModel {
    private let defaults = UserDefaults.standard

    let clientID: String
    /// Where the media is. One place at a time: choosing another forgets this one.
    var mediaKind: MediaKind? { didSet { defaults.set(mediaKind?.rawValue, forKey: "mediaKind") } }
    var accountToken: String? { didSet { defaults.set(accountToken, forKey: "plexToken") } }
    var server: PlexServer? {
        didSet { defaults.set(server.flatMap { try? JSONEncoder().encode($0) }, forKey: "plexServer") }
    }
    /// A signed-in Jellyfin or Emby server.
    var jellyfin: JellyfinServer? {
        didSet { defaults.set(jellyfin.flatMap { try? JSONEncoder().encode($0) }, forKey: "jellyfinServer") }
    }
    /// The Factrack server whose media folders are played.
    var filesServer: String { didSet { defaults.set(filesServer, forKey: "filesServer") } }

    /// Optional self-hosted Factrack server (e.g. http://unraid.local:8642). When set, it's asked first.
    var factrackServer: String { didSet { defaults.set(factrackServer, forKey: "factrackServer") } }
    /// Where community tracks are downloaded from.
    var trackBase: String { didSet { defaults.set(trackBase, forKey: "trackBase") } }
    var level: Factrack.Level { didSet { defaults.set(level.rawValue, forKey: "level") } }
    var noteSet: Factrack.NoteSet { didSet { defaults.set(noteSet.rawValue, forKey: "noteSet") } }
    var language: String { didSet { defaults.set(language, forKey: "language") } }
    var triviaOn: Bool { didSet { defaults.set(triviaOn, forKey: "triviaOn") } }
    var source: FactrackSource.Mode { didSet { defaults.set(source.rawValue, forKey: "source") } }

    init() {
        if let id = defaults.string(forKey: "clientID") {
            clientID = id
        } else {
            clientID = UUID().uuidString
            defaults.set(clientID, forKey: "clientID")
        }
        accountToken = defaults.string(forKey: "plexToken")
        server = defaults.data(forKey: "plexServer").flatMap { try? JSONDecoder().decode(PlexServer.self, from: $0) }
        jellyfin = defaults.data(forKey: "jellyfinServer").flatMap { try? JSONDecoder().decode(JellyfinServer.self, from: $0) }
        filesServer = defaults.string(forKey: "filesServer") ?? ""
        // Before this choice existed, the app only knew Plex.
        mediaKind = MediaKind(rawValue: defaults.string(forKey: "mediaKind") ?? "") ?? (server != nil ? .plex : nil)
        factrackServer = defaults.string(forKey: "factrackServer") ?? ""
        trackBase = defaults.string(forKey: "trackBase") ?? FactrackClient.dist.absoluteString
        level = Factrack.Level(rawValue: defaults.string(forKey: "level") ?? "") ?? .medium
        // Until the community master has reviewed notes, "all" is the set that shows anything.
        noteSet = Factrack.NoteSet(rawValue: defaults.string(forKey: "noteSet") ?? "") ?? .all
        language = defaults.string(forKey: "language") ?? "en"
        triviaOn = defaults.object(forKey: "triviaOn") as? Bool ?? true
        source = FactrackSource.Mode(rawValue: defaults.string(forKey: "source") ?? "") ?? .both
    }

    var triviaSettings: TriviaSettings {
        var s = TriviaSettings()
        s.factrackServer = factrackServer
        s.trackBase = trackBase
        s.level = level
        s.noteSet = noteSet
        s.language = language
        s.source = source
        return s
    }

    /// The place being browsed, once it's set up.
    var library: (any MediaLibrary)? {
        switch mediaKind {
        case .plex: return server.map(PlexLibrary.init)
        case .jellyfin, .emby:
            guard let jf = jellyfin, jf.kind == mediaKind, jf.isSignedIn else { return nil }
            return JellyfinLibrary(jf)
        case .files: return URL(string: filesServer).map { ServerFilesLibrary(server: $0) }
        case nil: return nil
        }
    }

    /// Changes whenever the place does, so screens reload.
    var libraryID: String {
        [mediaKind?.rawValue ?? "", server?.uri ?? "", jellyfin?.url ?? "", filesServer].joined(separator: "|")
    }

    /// Use this place from now on, and forget the others (one place at a time).
    func use(_ kind: MediaKind) {
        if kind != .plex { accountToken = nil; server = nil }
        if jellyfin?.kind != kind { jellyfin = nil }
        if kind != .files { filesServer = "" }
        mediaKind = kind
    }

    /// Back to "Where is your media?", forgetting the current place.
    func signOut() {
        accountToken = nil
        server = nil
        jellyfin = nil
        filesServer = ""
        mediaKind = nil
    }
}
