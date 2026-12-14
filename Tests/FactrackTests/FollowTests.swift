import Foundation
import XCTest
@testable import Factrack

/// tests/vectors/follow.json: a second screen following reports (SPEC 10.2), exactly as the reference does.
final class FollowTests: XCTestCase {
    struct Step: Decodable {
        struct Report: Decodable {
            var item: String?
            var state: PlaybackState
            var position_ms: Int
            var rate: Double?
        }
        struct Expected: Decodable {
            var item: String?
            var state: String
            var position_ms: Int
            var current: String?
            var seen: [String]
            var skipped: [String]
        }
        var at: Int
        var report: Report?
        var did: String?
        var expected: Expected?
    }
    struct Case: Decodable { var name: String; var notes: [Note]; var steps: [Step] }
    struct Pick: Decodable {
        struct Want: Decodable { var session: NowPlayingSession?; var ask: [NowPlayingSession] }
        var sessions: [NowPlayingSession]
        var player: String?
        var expected: Want
    }
    struct File: Decodable { var follow: [Case]; var pick: [Pick] }

    func load() throws -> File {
        let url = ConformanceTests.vectors.appendingPathComponent("follow.json")
        return try JSONDecoder().decode(File.self, from: Data(contentsOf: url))
    }

    func testFollowerMatchesTheReference() throws {
        let v = try load()
        XCTAssertFalse(v.follow.isEmpty)
        for c in v.follow {
            let f = Follower(notes: c.notes)
            for st in c.steps {
                if let r = st.report {
                    let did = f.report(at: st.at, item: r.item, state: r.state, positionMs: r.position_ms, rate: r.rate ?? 1)
                    XCTAssertEqual(did, st.did, "\(c.name) @\(st.at)")
                } else if let e = st.expected {
                    let got = f.at(st.at)
                    XCTAssertEqual(got, FollowView(item: e.item, state: e.state, positionMs: e.position_ms, current: e.current,
                                                   seen: e.seen, skipped: e.skipped), "\(c.name) @\(st.at)")
                }
            }
        }
    }

    func testPickSessionMatchesTheReference() throws {
        for c in try load().pick {
            let got = Factrack.pickSession(c.sessions, player: c.player)
            XCTAssertEqual(got.session?.id, c.expected.session?.id)
            XCTAssertEqual(got.ask.map(\.id), c.expected.ask.map(\.id))
        }
    }

    func testProjectedPositionAndFreshness() {
        for rate in [0.5, 1, 2] {
            let f = Follower()
            var s = NowPlayingSession(id: "1", mine: true, item: "movie", title: "Title",
                                      state: .playing, positionMs: 105000, ageMs: 5000, rate: rate)
            f.reportProjected(s, receivedAt: 5000)
            XCTAssertEqual(f.at(5000).positionMs, 105000)
            XCTAssertEqual(f.at(6000).positionMs, 105000 + Int(1000 * rate))
            XCTAssertEqual(f.at(30001).state, "lost")
            s.state = .paused
            f.reportProjected(s, receivedAt: 35000)
            XCTAssertEqual(f.at(36000).positionMs, 105000)
        }
    }

    func testANowPlayingAnswerDecodes() throws {
        let json = #"{"sessions": [{"id": "a1", "mine": true, "player": {"id": "atv", "name": "Living Room", "product": "Infuse"},"library": "plex", "item": "42764", "key": "movies/tt0099785", "title": "Home Alone", "episode": null, "state": "paused", "position_ms": 3252000, "age_ms": 1200, "rate": 1.0, "fitted": null, "notes_url": "/api/v1/media/plex/42764/notes"}]}"#
        let np = try JSONDecoder().decode(NowPlaying.self, from: Data(json.utf8))
        XCTAssertEqual(np.sessions.first?.state, .paused)
        XCTAssertEqual(np.sessions.first?.positionMs, 3_252_000)
        XCTAssertNil(np.sessions.first?.fitted)
    }
}
