import Foundation
import XCTest
@testable import Factrack
@testable import FactrackMedia

/// Plex, Jellyfin, Emby and a Factrack server's media folders behind one interface.
final class MediaTests: XCTestCase {
    func testOnlyPlexIsNotExperimental() {
        XCTAssertEqual(MediaKind.allCases.filter(\.isExperimental), [.jellyfin, .emby, .files])
        XCTAssertEqual(MediaKind.plex.badge, "Recommended")
        XCTAssertEqual(MediaKind.files.badge, "Experimental")
        XCTAssertTrue(MediaKind.jellyfin.fixMatchHelp.contains("Identify"))
    }

    func testJellyfinAndEmbySayWhoTheyAreDifferently() {
        let jf = JellyfinServer(kind: .jellyfin, url: "http://tower:8096/", token: "tok", userID: "u", deviceID: "d")
        XCTAssertEqual(jf.url, "http://tower:8096")
        XCTAssertTrue(jf.headers["Authorization"]!.contains("Token=\"tok\""))
        XCTAssertNil(jf.headers["X-Emby-Token"])
        let emby = JellyfinServer(kind: .emby, url: "http://tower:8096", token: "tok", userID: "u", deviceID: "d")
        XCTAssertEqual(emby.headers["X-Emby-Token"], "tok")
        XCTAssertFalse(emby.headers["X-Emby-Authorization"]!.contains("tok"))
        XCTAssertNil(emby.headers["Authorization"])
    }

    func testProviderIdsBecomeTitleKeys() {
        XCTAssertEqual(JellyfinServer.titleKey(["Imdb": "tt0111161", "Tmdb": "278"], show: false), "tt0111161")
        XCTAssertEqual(JellyfinServer.titleKey(["Tmdb": "278"], show: false), "tmdb-278")
        XCTAssertEqual(JellyfinServer.titleKey(["Tvdb": "81189"], show: true), "tvdb-81189")
        XCTAssertNil(JellyfinServer.titleKey(["Tvdb": "81189"], show: false))  // a movie is never keyed by TVDB
        XCTAssertNil(JellyfinServer.titleKey(["Imdb": "../etc", "Tmdb": "0"], show: false))
    }

    func testJellyfinItemsLookLikeEveryOtherItem() throws {
        let json = """
        {"Id": "e3", "Name": "Zen, or the Skill to Catch a Killer", "Type": "Episode", "IndexNumber": 3,
         "ParentIndexNumber": 1, "SeriesId": "s1", "SeriesName": "Twin Peaks", "RunTimeTicks": 28800000000,
         "UserData": {"PlaybackPositionTicks": 6000000000}, "ProviderIds": {"Imdb": "tt0698321"},
         "ImageTags": {"Primary": "abc"}}
        """
        let raw = try JSONDecoder().decode(JellyfinServer.Item.self, from: Data(json.utf8))
        let server = JellyfinServer(kind: .jellyfin, url: "http://tower:8096", token: "t", userID: "u", deviceID: "d")
        let item = server.mediaItem(raw)
        XCTAssertEqual(item.type, "episode")
        XCTAssertEqual(item.subtitle, "Twin Peaks · S1 E3")
        XCTAssertEqual(item.durationMs, 2_880_000)
        XCTAssertEqual(item.resumeMs, 600_000)
        XCTAssertEqual(item.showID, "s1")
        let poster = JellyfinLibrary(server).imageURL(item, art: false, width: 300, height: 450)!.absoluteString
        XCTAssertTrue(poster.hasPrefix("http://tower:8096/Items/e3/Images/Primary?"))
    }

    func testServerFilesAreFiledUnderTheirTitle() async {
        XCTAssertEqual(ServerFilesLibrary.keyPart("movies/tt0111161"), "tt0111161")
        XCTAssertEqual(ServerFilesLibrary.keyPart("tv/tvdb-70533/s01e03"), "tvdb-70533")
        XCTAssertNil(ServerFilesLibrary.keyPart(nil))
        let lib = ServerFilesLibrary(server: URL(string: "http://tower:8642")!)
        let f = FactrackServer.MediaFile(id: "abc", title: "Twin Peaks S01E03", kind: "episode", year: nil,
                                         key: "tv/tvdb-70533/s01e03", show: "Twin Peaks", season: 1, episode: 3,
                                         name: "S01E03.mkv", stream: "/api/v1/media/files/abc/stream")
        let item = lib.mediaItem(f)
        let what = await lib.whatsPlaying(item)
        XCTAssertEqual(what.imdb, "tvdb-70533")
        XCTAssertEqual(what.season, 1)
        XCTAssertEqual(what.episode, 3)
        XCTAssertEqual(what.library, "files")
        XCTAssertEqual(what.libraryItem, "abc")
        XCTAssertNil(what.plexRatingKey)
        XCTAssertEqual(lib.server.streamURL(f).absoluteString, "http://tower:8642/api/v1/media/files/abc/stream")
    }

    func testPlexItemsKeepThePlexRoute() async {
        let what = WhatsPlaying(imdb: "tt0111161", library: "plex", item: "42")
        XCTAssertEqual(what.plexRatingKey, "42")
    }
}
