import Foundation
import XCTest
import Factrack
@testable import FactrackMedia

/// Reading what's playing straight from Plex, Jellyfin and Emby, the same way a Factrack server does.
final class MediaSessionsTests: XCTestCase {
    func testPlexSessions() {
        let json = """
        {"MediaContainer":{"size":3,"Metadata":[
          {"type":"episode","ratingKey":"5512","title":"Charlie Work","grandparentTitle":"It's Always Sunny",
           "parentIndex":"10","index":4,"viewOffset":622000,
           "Player":{"state":"playing","machineIdentifier":"abc","title":"iPhone","product":"Plex for iOS"},
           "User":{"id":"1"},"Session":{"id":"s1"}},
          {"type":"movie","ratingKey":"77","title":"Home Alone","viewOffset":1000,
           "Player":{"state":"paused","machineIdentifier":"tv","title":"Living Room","product":"Infuse"},
           "User":{"id":"9"},"Session":{"id":"s2"}},
          {"type":"track","ratingKey":"1","Player":{"state":"playing"},"Session":{"id":"s3"}}
        ]}}
        """
        let s = MediaSessions.plex(Data(json.utf8))
        XCTAssertEqual(s.count, 2)
        XCTAssertEqual(s[0].id, "s1")
        XCTAssertTrue(s[0].mine)
        XCTAssertEqual(s[0].item, "5512")
        XCTAssertEqual(s[0].episode?.season, 10)
        XCTAssertEqual(s[0].episode?.number, 4)
        XCTAssertEqual(s[0].positionMs, 622_000)
        XCTAssertEqual(s[0].player?.product, "Plex for iOS")
        XCTAssertFalse(s[1].mine)
        XCTAssertEqual(s[1].state, .paused)
        XCTAssertNil(s[1].episode)
    }

    func testJellyfinSessions() {
        let json = """
        [{"Id":"j1","UserId":"AB-CD","DeviceId":"d1","DeviceName":"Apple TV","Client":"Infuse",
          "NowPlayingItem":{"Id":"i9","Type":"Movie","Name":"Heat"},
          "PlayState":{"PositionTicks":123450000,"IsPaused":true,"PlaybackRate":1.0}},
         {"Id":"j2","UserId":"zz","NowPlayingItem":{"Id":"i8","Type":"Audio"}},
         {"Id":"j3","UserId":"abcd"}]
        """
        let s = MediaSessions.jellyfin(Data(json.utf8), userID: "abcd")
        XCTAssertEqual(s.count, 1)
        XCTAssertTrue(s[0].mine)
        XCTAssertEqual(s[0].positionMs, 12_345)
        XCTAssertEqual(s[0].state, .paused)
        XCTAssertEqual(s[0].player?.name, "Apple TV")
    }

    /// A repeated report keeps the moment it was first seen; a new one starts again from zero.
    func testAges() {
        let ages = SessionAges()
        let t0 = Date(timeIntervalSince1970: 1000)
        let s = NowPlayingSession(id: "a", mine: true, item: "1", state: .playing, positionMs: 5000)
        XCTAssertEqual(ages.update([s], now: t0)[0].ageMs, 0)
        XCTAssertEqual(ages.update([s], now: t0.addingTimeInterval(4))[0].ageMs, 4000)
        var moved = s; moved.positionMs = 15_000
        XCTAssertEqual(ages.update([moved], now: t0.addingTimeInterval(10))[0].ageMs, 0)
        var paused = moved; paused.state = .paused
        XCTAssertEqual(ages.update([paused], now: t0.addingTimeInterval(11))[0].ageMs, 0)
    }
}
