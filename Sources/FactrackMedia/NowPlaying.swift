import Foundation
import Factrack

// What's playing on a media server, read straight from it: for a second screen without a Factrack server.
// Every player that streams from Plex, Jellyfin or Emby (the Plex app, Infuse, Plezy, a smart TV, Factrack for
// Apple TV) reports its position to that server every few seconds, so the server knows what plays, whatever the app.
// These give the same sessions as a Factrack server's now playing (SPEC 10.1), so the same Follower code handles both.

public enum MediaSessions {
    static let states: Set<String> = ["playing", "paused", "buffering"]

    private static func int(_ v: Any?) -> Int? {
        if let i = v as? Int { return i }
        if let d = v as? Double { return Int(d) }
        if let s = v as? String { return Int(s) }
        return nil
    }

    private static func string(_ v: Any?) -> String {
        if let s = v as? String { return s }
        if let i = v as? Int { return String(i) }
        return ""
    }

    private static func selectedMediaID(_ value: Any?) -> Int? {
        guard let entries = value as? [[String: Any]], !entries.isEmpty else { return nil }
        let selected = entries.filter { string($0["selected"]) == "1" }
        let matches = entries.count == 1 && entries[0]["selected"] == nil ? entries : selected
        guard matches.count == 1, let id = Int(string(matches[0]["id"])), id > 0 else { return nil }
        return id
    }

    /// Plex's /status/sessions (JSON). The server owner's own playback is user 1; Plex Home members and friends
    /// have other ids, so they come back with `mine` false.
    public static func plex(_ data: Data) -> [NowPlayingSession] {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let mc = root["MediaContainer"] as? [String: Any],
              let rows = mc["Metadata"] as? [[String: Any]] else { return [] }
        return rows.compactMap { m -> NowPlayingSession? in
            let type = m["type"] as? String
            guard type == "movie" || type == "episode" else { return nil }
            let player = m["Player"] as? [String: Any] ?? [:]
            let user = m["User"] as? [String: Any] ?? [:]
            let sess = m["Session"] as? [String: Any] ?? [:]
            guard let state = player["state"] as? String, states.contains(state),
                  let playState = PlaybackState(rawValue: state) else { return nil }
            let id = [string(sess["id"]), string(m["sessionKey"]), string(player["machineIdentifier"])]
                .first { !$0.isEmpty } ?? ""
            let item = string(m["ratingKey"])
            guard !id.isEmpty, !item.isEmpty else { return nil }
            let name = [string(player["title"]), string(player["device"])].first { !$0.isEmpty }
            return NowPlayingSession(
                id: id, mine: string(user["id"]) == "1",
                player: .init(id: string(player["machineIdentifier"]), name: name, product: player["product"] as? String),
                item: item, title: m["title"] as? String,
                episode: type == "episode"
                    ? .init(show: m["grandparentTitle"] as? String, season: int(m["parentIndex"]), number: int(m["index"]))
                    : nil,
                state: playState, positionMs: max(0, int(m["viewOffset"]) ?? 0), rate: 1,
                plexMediaID: selectedMediaID(m["Media"]))
        }
    }

    /// Jellyfin's or Emby's /Sessions. Mine: signed in as `userID`.
    public static func jellyfin(_ data: Data, userID: String) -> [NowPlayingSession] {
        guard let rows = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else { return [] }
        let me = userID.replacingOccurrences(of: "-", with: "").lowercased()
        return rows.compactMap { r -> NowPlayingSession? in
            guard let it = r["NowPlayingItem"] as? [String: Any] else { return nil }
            let type = it["Type"] as? String
            guard type == "Movie" || type == "Episode" else { return nil }
            let ps = r["PlayState"] as? [String: Any] ?? [:]
            let id = string(r["Id"]), item = string(it["Id"])
            guard !id.isEmpty, !item.isEmpty else { return nil }
            let user = string(r["UserId"]).replacingOccurrences(of: "-", with: "").lowercased()
            let rate = (ps["PlaybackRate"] as? Double).flatMap { $0 > 0 ? $0 : nil } ?? 1
            let ticks = (ps["PositionTicks"] as? Int) ?? int(ps["PositionTicks"]) ?? 0
            return NowPlayingSession(
                id: id, mine: !me.isEmpty && user == me,
                player: .init(id: string(r["DeviceId"]), name: r["DeviceName"] as? String, product: r["Client"] as? String),
                item: item, title: it["Name"] as? String,
                episode: type == "Episode"
                    ? .init(show: it["SeriesName"] as? String, season: int(it["ParentIndexNumber"]), number: int(it["IndexNumber"]))
                    : nil,
                state: (ps["IsPaused"] as? Bool) == true ? .paused : .playing,
                positionMs: max(0, ticks / 10_000), rate: rate)
        }
    }
}

/// Keeps how old each session's position is. A player reports only every few seconds, and a media server repeats
/// the last report in between, so a position is taken to be as of the moment it changed (SPEC 10.1 `age_ms`).
/// Without this, a follower would pull its clock back to the same position on every read.
public final class SessionAges {
    private var seen: [String: (item: String?, version: Int?, mediaID: Int?, state: PlaybackState, positionMs: Int, at: Date)] = [:]

    public init() {}

    /// The sessions with `ageMs` set: the time since each one's position last changed.
    public func update(_ sessions: [NowPlayingSession], now: Date = Date()) -> [NowPlayingSession] {
        var fresh: [String: (item: String?, version: Int?, mediaID: Int?, state: PlaybackState, positionMs: Int, at: Date)] = [:]
        let out = sessions.map { s -> NowPlayingSession in
            var s = s
            let old = seen[s.id]
            let at = (old != nil && old!.item == s.item && old!.version == s.mediaVersion
                      && old!.mediaID == s.plexMediaID && old!.state == s.state && old!.positionMs == s.positionMs)
                ? old!.at : now
            fresh[s.id] = (s.item, s.mediaVersion, s.plexMediaID, s.state, s.positionMs, at)
            s.ageMs = max(0, Int(now.timeIntervalSince(at) * 1000))
            return s
        }
        seen = fresh
        return out
    }
}

extension PlexServer {
    /// What's playing from this server, from any player. Read with the owner's token to see every player.
    public func nowPlaying() async throws -> [NowPlayingSession] {
        var req = URLRequest(url: URL(string: uri + "/status/sessions")!, timeoutInterval: 10)
        headers.forEach { req.setValue($1, forHTTPHeaderField: $0) }
        let (data, resp) = try await URLSession.shared.data(for: req)
        if let http = resp as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            throw PlexError.http(http.statusCode, "/status/sessions")
        }
        return MediaSessions.plex(data)
    }
}

extension JellyfinServer {
    /// What's playing from this server, from any player; `mine` for this signed-in user.
    public func nowPlaying() async throws -> [NowPlayingSession] {
        let data = try await request("/Sessions", query: [.init(name: "ActiveWithinSeconds", value: "60")], timeout: 10)
        return MediaSessions.jellyfin(data, userID: userID)
    }
}
