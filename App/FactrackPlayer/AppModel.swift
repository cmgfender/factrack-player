import Foundation
import Observation
@_exported import Factrack
@_exported import FactrackPlex

/// Everything the app remembers: who is signed in, which server, and how trivia should look.
@Observable
final class AppModel {
    private let defaults = UserDefaults.standard

    let clientID: String
    var accountToken: String? { didSet { defaults.set(accountToken, forKey: "plexToken") } }
    var server: PlexServer? {
        didSet { defaults.set(server.flatMap { try? JSONEncoder().encode($0) }, forKey: "plexServer") }
    }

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

    func signOut() {
        accountToken = nil
        server = nil
    }
}
