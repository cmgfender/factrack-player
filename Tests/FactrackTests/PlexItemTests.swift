import Foundation
import XCTest
@testable import FactrackMedia

/// SPEC 2: a title is found by its IMDb id, else tmdb-{id}, else (a show) tvdb-{id}. Plex often matches shows
/// without an IMDb id, and their notes live under those keys.
final class PlexItemTests: XCTestCase {
    func item(_ type: String, _ guids: [String]) throws -> PlexItem {
        let json: [String: Any] = ["ratingKey": "1", "type": type, "title": "T", "Guid": guids.map { ["id": $0] }]
        return try JSONDecoder().decode(PlexItem.self, from: JSONSerialization.data(withJSONObject: json))
    }

    func testTitleKeys() throws {
        XCTAssertEqual(try item("movie", ["tmdb://278", "imdb://tt0111161"]).titleKey, "tt0111161")
        XCTAssertEqual(try item("movie", ["tmdb://278", "tvdb://9"]).titleKey, "tmdb-278")
        XCTAssertEqual(try item("show", ["tvdb://81189", "tmdb://1396"]).titleKey, "tmdb-1396")
        XCTAssertEqual(try item("show", ["tvdb://81189"]).titleKey, "tvdb-81189")
        XCTAssertNil(try item("movie", ["tvdb://81189"]).titleKey)  // a movie is never keyed by TVDB
        XCTAssertNil(try item("movie", []).titleKey)
    }

    func testOddIdsAreIgnored() throws {
        XCTAssertNil(try item("movie", ["imdb://../../etc"]).imdb)
        XCTAssertNil(try item("movie", ["imdb://tt12x", "tmdb://12/../x"]).titleKey)
        XCTAssertEqual(try item("movie", ["imdb://nope", "tmdb://550"]).titleKey, "tmdb-550")
    }
}
