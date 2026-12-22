import Foundation

/// Following playback on another screen (SPEC 10.2): a phone or tablet beside any player that streams from the
/// viewer's media server. Gives exactly what the reference libraries give on tests/vectors/follow.json.
public enum PlaybackState: String, Codable, Sendable, CaseIterable {
    case playing, paused, buffering, stopped
}

public enum FollowTiming {
    /// A report further than this from the clock is a seek: jump to it.
    public static let jumpMs = 1_500
    /// A smaller difference is eased out over this long, so the clock never jumps or runs backwards.
    public static let easeMs = 2_000
    /// Playing with no report for this long: the screen is lost, and the clock stops.
    public static let staleMs = 30_000
}

/// What following looks like at one moment.
public struct FollowView: Equatable, Sendable {
    public var item: String?
    /// playing, paused, buffering, stopped, or lost (a playing screen stopped reporting).
    public var state: String
    public var positionMs: Int
    /// The id of the note on screen, if any.
    public var current: String?
    /// Notes passed while following, in time order.
    public var seen: [String]
    /// Notes passed without being shown (a seek forward, or before following started), in time order.
    public var skipped: [String]
}

/// Follows playback on another screen from its now-playing reports (SPEC 10.2).
///
/// Call `report` with each answer, at your own monotonic clock's time in ms, and `at` as often as you draw.
public final class Follower {
    public private(set) var notes: [Note]
    public private(set) var item: String?
    public private(set) var state: PlaybackState = .stopped
    public private(set) var rate: Double = 1
    public private(set) var seen: [String] = []
    public private(set) var skipped: [String] = []
    private var pos = 0, atMs = 0
    private var err: Double = 0
    private var last: Int?

    public init(notes: [Note] = []) {
        self.notes = Follower.sorted(notes)
    }

    private static func sorted(_ notes: [Note]) -> [Note] {
        notes.filter { $0.durationMs > 0 }.sorted { a, b in
            a.startMs != b.startMs ? a.startMs < b.startMs : a.id < b.id
        }
    }

    /// Fresher notes for the same copy: the feed is worked out again up to where it had reached.
    public func setNotes(_ notes: [Note]) {
        let reached = last
        self.notes = Follower.sorted(notes)
        seen = []; skipped = []
        if let reached { startFeed(reached) }
    }

    private static func halfUp(_ x: Double) -> Int {
        x >= 0 ? Int((x + 0.5).rounded(.down)) : -Int((-x + 0.5).rounded(.down))
    }

    private func clock(_ t: Int) -> Int {
        guard state == .playing else { return pos }
        var dt = t - atMs
        if dt > FollowTiming.staleMs { dt = FollowTiming.staleMs }
        let duration = max(Double(FollowTiming.easeMs), rate > 0 ? -err / rate : 0)
        let ease = dt >= 0 ? err * max(0.0, 1 - Double(dt) / duration) : err
        return max(0, Follower.halfUp(Double(pos) + Double(dt) * rate - ease))
    }

    private func status(_ t: Int) -> String {
        if item == nil { return "stopped" }
        if state == .playing && t - atMs > FollowTiming.staleMs { return "lost" }
        return state.rawValue
    }

    private func startFeed(_ p: Int) {
        for n in notes {
            if n.startMs > p { break }
            if p < n.startMs + n.durationMs { seen.append(n.id) } else { skipped.append(n.id) }
        }
        last = p
    }

    private func note(_ id: String) -> Note? { notes.first { $0.id == id } }

    private func order(_ a: String, _ b: String) -> Bool {
        let x = note(a), y = note(b)
        let (sa, sb) = (x?.startMs ?? 0, y?.startMs ?? 0)
        return sa != sb ? sa < sb : (x?.id ?? "") < (y?.id ?? "")
    }

    private func move(_ to: Int, jumped: Bool) {
        guard let from = last else { startFeed(to); return }
        if to < from {
            let keep = { (id: String) in (self.note(id)?.startMs ?? 0) <= to }
            seen = seen.filter(keep)
            skipped = skipped.filter(keep)
        } else {
            let done = Set(seen + skipped)
            for n in notes where from < n.startMs && n.startMs <= to && !done.contains(n.id) {
                if !jumped || to < n.startMs + n.durationMs { seen.append(n.id) } else { skipped.append(n.id) }
            }
        }
        seen.sort(by: order)
        skipped.sort(by: order)
        last = to
    }

    /// SPEC 10.1 already projects a playing position to the time of the answer.
    /// Restore the original sample so its age counts toward loss of signal only once.
    @discardableResult
    public func reportProjected(_ session: NowPlayingSession, receivedAt now: Int) -> String {
        let age = min(max(session.ageMs ?? 0, 0), Int(Int32.max))
        let speed = session.rate.flatMap { $0.isFinite && $0 > 0 && $0 <= 100 ? $0 : nil } ?? 1
        let advance = session.state == .playing ? Int(Double(age) * speed) : 0
        return report(at: now - age, item: session.item, state: session.state,
                      positionMs: max(0, session.positionMs) - advance, rate: speed)
    }

    /// One report: what is playing (`item`, any id; nil when nothing is), its state and its position as of `at`.
    /// Returns what the clock did: start, stop, jump, state, ease or same.
    @discardableResult
    public func report(at t: Int, item newItem: String?, state newState: PlaybackState, positionMs: Int,
                       rate newRate: Double = 1) -> String {
        let p = max(0, positionMs)
        guard let newItem, newState != .stopped else {
            let was = item
            item = nil; state = .stopped; pos = p; atMs = t; err = 0
            last = nil; seen = []; skipped = []
            return was != nil ? "stop" : "same"
        }
        if newItem != item {
            item = newItem; state = newState; rate = newRate
            pos = p; atMs = t; err = 0
            last = nil; seen = []; skipped = []
            startFeed(p)
            return "start"
        }
        let lost = status(t) == "lost"
        let before = clock(t)
        move(before, jumped: false)
        let diff = p - before
        let changed = newState != state
        state = newState; rate = newRate; pos = p; atMs = t
        if lost || abs(diff) > FollowTiming.jumpMs {
            err = 0
            move(p, jumped: true)
            return "jump"
        }
        if changed || newState != .playing {
            err = 0
            move(p, jumped: false)
            return changed ? "state" : (diff == 0 ? "same" : "ease")
        }
        err = Double(diff)
        return diff != 0 ? "ease" : "same"
    }

    /// Where things stand at `t`.
    public func at(_ t: Int) -> FollowView {
        let s = status(t)
        let p = clock(t)
        if item != nil { move(p, jumped: false) }
        let on = item != nil ? notes.last(where: { $0.startMs <= p && p < $0.startMs + $0.durationMs }) : nil
        return FollowView(item: item, state: s, positionMs: item != nil ? p : 0, current: on?.id,
                          seen: seen, skipped: skipped)
    }
}

/// A session from a Factrack server's now playing (SPEC 10.1).
public struct NowPlayingSession: Codable, Equatable, Sendable, Identifiable {
    public struct Player: Codable, Equatable, Sendable {
        public var id: String
        public var name: String?
        public var product: String?
        public init(id: String, name: String? = nil, product: String? = nil) {
            self.id = id; self.name = name; self.product = product
        }
    }
    public struct Episode: Codable, Equatable, Sendable {
        public var show: String?
        public var season: Int?
        public var number: Int?
        public init(show: String? = nil, season: Int? = nil, number: Int? = nil) {
            self.show = show; self.season = season; self.number = number
        }
    }
    public var id: String
    public var mine: Bool
    public var player: Player?
    public var library: String?
    public var item: String?
    public var key: String?
    public var title: String?
    public var episode: Episode?
    public var state: PlaybackState
    public var positionMs: Int
    public var ageMs: Int?
    public var rate: Double?
    public var fitted: Bool?
    public var notesUrl: String?
    /// A paired server can resolve the selected Plex copy against its library scan.
    public var mediaVersion: Int?
    /// Direct Plex sessions may carry just the selected Media object. Its id is not an array index.
    public var plexMediaID: Int?

    enum CodingKeys: String, CodingKey {
        case id, mine, player, library, item, key, title, episode, state, rate, fitted
        case positionMs = "position_ms", ageMs = "age_ms", notesUrl = "notes_url"
        case mediaVersion = "media_version", plexMediaID = "plex_media_id"
    }

    public init(id: String, mine: Bool, player: Player? = nil, library: String? = nil, item: String? = nil,
                key: String? = nil, title: String? = nil, episode: Episode? = nil, state: PlaybackState = .playing,
                positionMs: Int = 0, ageMs: Int? = nil, rate: Double? = nil, fitted: Bool? = nil,
                notesUrl: String? = nil, mediaVersion: Int? = nil, plexMediaID: Int? = nil) {
        self.id = id; self.mine = mine; self.player = player; self.library = library; self.item = item
        self.key = key; self.title = title; self.episode = episode; self.state = state; self.positionMs = positionMs
        self.ageMs = ageMs; self.rate = rate; self.fitted = fitted; self.notesUrl = notesUrl
        self.mediaVersion = mediaVersion; self.plexMediaID = plexMediaID
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        mine = try c.decodeIfPresent(Bool.self, forKey: .mine) ?? false
        player = try c.decodeIfPresent(Player.self, forKey: .player)
        library = try c.decodeIfPresent(String.self, forKey: .library)
        item = try c.decodeIfPresent(String.self, forKey: .item)
        key = try c.decodeIfPresent(String.self, forKey: .key)
        title = try c.decodeIfPresent(String.self, forKey: .title)
        episode = try c.decodeIfPresent(Episode.self, forKey: .episode)
        state = (try? c.decode(PlaybackState.self, forKey: .state)) ?? .playing
        positionMs = try c.decodeIfPresent(Int.self, forKey: .positionMs) ?? 0
        ageMs = try c.decodeIfPresent(Int.self, forKey: .ageMs)
        rate = try c.decodeIfPresent(Double.self, forKey: .rate)
        fitted = try c.decodeIfPresent(Bool.self, forKey: .fitted)
        notesUrl = try c.decodeIfPresent(String.self, forKey: .notesUrl)
        mediaVersion = (try? c.decode(Int.self, forKey: .mediaVersion)).flatMap { $0 >= 0 ? $0 : nil }
        plexMediaID = (try? c.decode(Int.self, forKey: .plexMediaID)).flatMap { $0 > 0 ? $0 : nil }
    }
}

/// A Factrack server's now-playing answer (SPEC 10.1).
public struct NowPlaying: Decodable, Sendable {
    public var sessions: [NowPlayingSession]
    public var error: String?
}

extension Factrack {
    /// Which session a second screen follows (SPEC 10.2): the viewer's own only; the one on `player` (a player id
    /// they picked before); else the only one; else the only one playing. Otherwise `ask` lists the sessions to
    /// offer the viewer.
    public static func pickSession(_ sessions: [NowPlayingSession], player: String? = nil)
        -> (session: NowPlayingSession?, ask: [NowPlayingSession]) {
        let mine = sessions.filter { $0.mine }
        if let player, let s = mine.first(where: { $0.player?.id == player }) { return (s, []) }
        if mine.count == 1 { return (mine[0], []) }
        let playing = mine.filter { $0.state == .playing }
        if playing.count == 1 { return (playing[0], []) }
        return (nil, playing.isEmpty ? mine : playing)
    }
}

extension FactrackServer {
    /// Pairing (SPEC 10.1): show `code` to the viewer and ask them to approve it on the server's Settings page.
    public struct PairingRequest: Decodable, Sendable {
        public var request: String
        public var code: String
        public var expiresIn: Int
        enum CodingKeys: String, CodingKey { case request, code, expiresIn = "expires_in" }
    }

    public struct PairingStatus: Decodable, Sendable {
        /// waiting, approved, refused or expired.
        public var state: String
        /// Given once, with `approved`. Keep it in the Keychain.
        public var token: String?
    }

    private func send(_ req: URLRequest) async throws -> Data {
        let (data, resp) = try await session.data(for: req)
        if let http = resp as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            throw FactrackError.http(http.statusCode)
        }
        return data
    }

    public func startPairing(name: String) async throws -> PairingRequest {
        var req = URLRequest(url: base.appendingPathComponent("api/v1/pair"))
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try JSONSerialization.data(withJSONObject: ["name": name])
        return try JSONDecoder().decode(PairingRequest.self, from: try await send(req))
    }

    /// Poll every 2 seconds until the state isn't `waiting`.
    public func pairingStatus(_ request: String) async throws -> PairingStatus {
        let req = URLRequest(url: base.appendingPathComponent("api/v1/pair/\(request)"))
        return try JSONDecoder().decode(PairingStatus.self, from: try await send(req))
    }

    /// What the paired account is playing from the server's media, from any player (SPEC 10.1).
    /// Throws `FactrackError.http(401)` when the device was removed: pair again.
    public func nowPlaying(token: String) async throws -> NowPlaying {
        var req = URLRequest(url: base.appendingPathComponent("api/v1/now-playing"))
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        return try JSONDecoder().decode(NowPlaying.self, from: try await send(req))
    }

    /// Have the server post what's playing, and the notes coming up, to an https address (a push service).
    public func addNowPlayingHook(url: URL, token: String) async throws -> String {
        var req = URLRequest(url: base.appendingPathComponent("api/v1/now-playing/hooks"))
        req.httpMethod = "POST"
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try JSONSerialization.data(withJSONObject: ["url": url.absoluteString])
        let got = try JSONSerialization.jsonObject(with: try await send(req)) as? [String: Any]
        return got?["id"] as? String ?? ""
    }

    public func deleteNowPlayingHook(_ id: String, token: String) async throws {
        var req = URLRequest(url: base.appendingPathComponent("api/v1/now-playing/hooks/\(id)"))
        req.httpMethod = "DELETE"
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        _ = try await send(req)
    }
}
