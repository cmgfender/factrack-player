import Foundation
import XCTest
@testable import Factrack

/// Serves a repository's quality.json and a server's /quality answer; anything else is a 404.
final class QualityProtocol: URLProtocol {
    static let lock = NSLock()
    static var seen: [String] = []
    static let repo = #"{"en": {"tier": "silver", "next": [{"need": "runtime"}]}, "fr": {"tier": "mithril", "next": []}}"#
    static let server = #"{"repositories": [{"name": "Community", "url": "https://github.com/cmgfender/factrack", "#
        + #""quality": {"en": {"tier": "gold", "next": [{"need": "signoff"}]}}}, {"name": "Friend"}]}"#

    override class func canInit(with request: URLRequest) -> Bool { request.url?.host == "quality.test" }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let path = request.url!.path
        Self.lock.withLock { Self.seen.append(path) }
        let body: String? = path == "/movies/tt0111161/quality.json" ? Self.repo
            : path == "/api/v1/tracks/tv/tt0903747/s01e02/quality" ? Self.server : nil
        let resp = HTTPURLResponse(url: request.url!, statusCode: body == nil ? 404 : 200, httpVersion: nil,
                                   headerFields: ["Content-Type": "application/json"])!
        client?.urlProtocol(self, didReceive: resp, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data((body ?? #"{"error":"not found"}"#).utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

final class QualityTests: XCTestCase {
    var session: URLSession!

    override func setUp() {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [QualityProtocol.self]
        session = URLSession(configuration: config)
        QualityProtocol.lock.withLock { QualityProtocol.seen = [] }
    }

    func testTiersAreOrderedAndNamed() {
        XCTAssertEqual(Tier.allCases, [.bronze, .silver, .gold, .platinum])
        XCTAssertLessThan(Tier.bronze, Tier.silver)
        XCTAssertLessThan(Tier.gold, Tier.platinum)
        XCTAssertEqual(Tier.silver.name, "Silver")
        XCTAssertEqual(Tier.silver.next, .gold)
        XCTAssertNil(Tier.platinum.next)
        XCTAssertEqual(Tier.silver.meaning, "People have checked facts across the whole title.")
    }

    /// Every need the Python grader writes decodes, and reads exactly as on the server's title page.
    func testEveryNeedDecodesAndReadsLikeTheServer() throws {
        let json = #"""
        {"tier": "silver", "next": [
          {"need": "notes"},
          {"need": "coverage", "window_ms": 600000, "have": 0.62, "want": 0.8, "gap": [5224000, 6307000]},
          {"need": "coverage", "window_ms": 180000, "have": 0.7, "want": 0.8, "spoilers": false},
          {"need": "runtime"},
          {"need": "master"},
          {"need": "master-coverage", "window_ms": 300000, "have": 0.75, "want": 0.8},
          {"need": "gap", "from_ms": 5224000, "to_ms": 6307000, "longest_ms": 900000},
          {"need": "gap", "from_ms": 0, "to_ms": 600000, "longest_ms": 480000, "spoilers": false},
          {"need": "proof", "notes": {"n2": ["weak-host"], "n1": ["no-oldid"]}},
          {"need": "repeats", "notes": [["n1", "n2"], ["n1", "n3"]]},
          {"need": "check", "notes": ["n4", "n5"]},
          {"need": "facts", "have": 12, "want": 40},
          {"need": "timing", "notes": ["n6"]},
          {"need": "timing-runtime"},
          {"need": "signoff"},
          {"need": "voted-down", "notes": ["n7"]},
          {"need": "people", "have": 4, "want": 10},
          {"need": "liked", "have": 0.65, "want": 0.8},
          {"need": "something-new", "detail": {"x": 1}}
        ]}
        """#
        let q = try JSONDecoder().decode(Quality.self, from: Data(json.utf8))
        XCTAssertEqual(q.tier, .silver)
        XCTAssertEqual(q.next[8].notes, ["n1", "n2"])
        XCTAssertEqual(q.next[9].notes, ["n1", "n2", "n3"])
        XCTAssertEqual(q.next.map(\.explanation), [
            "No notes in this language yet.",
            "Checked facts in 62% of its 10-minute stretches; needs 80%. The longest stretch without one is 1:27:04 to 1:45:07.",
            "Checked facts in 70% of its 3-minute stretches (spoilers aside); needs 80%.",
            "The title's running time isn't recorded yet.",
            "No ranked set of best notes yet.",
            "The ranked notes cover 75% of 5-minute stretches; needs 80%.",
            "No fact from 1:27:04 to 1:45:07; at most 15 minutes.",
            "No fact from 0:00:00 to 0:10:00 with spoilers hidden; at most 8 minutes.",
            "2 ranked notes need stronger proof (a permanent link, the original source, every number in the quote).",
            "The ranked notes say the same fact twice (3).",
            "2 notes still need a person to check them.",
            "12 checked facts; needs 40.",
            "Note times haven't been confirmed against real subtitles yet.",
            "The subtitles checked don't match the running time.",
            "A reviewer hasn't watched it through and signed it off yet.",
            "1 notes were voted down.",
            "4 people have rated it; needs 10.",
            "65% of the people who rated it liked it; needs 80%.",
            "something-new",
        ])
        // What decodes encodes back, so an app can cache it.
        let again = try JSONDecoder().decode(Quality.self, from: JSONEncoder().encode(q))
        XCTAssertEqual(again, q)
    }

    /// A need without its lengths still reads as a sentence, never "0-minute stretches" or "at most 0 minutes".
    func testMissingLengthsReadPlainly() throws {
        let q = try JSONDecoder().decode(Quality.self, from: Data(#"""
        {"tier": "bronze", "next": [{"need": "coverage", "have": 0.5, "want": 0.8},
                                    {"need": "gap", "from_ms": 60000, "to_ms": 1260000}]}
        """#.utf8))
        XCTAssertEqual(q.next.map(\.explanation), [
            "Checked facts in 50% of the title; needs 80%.",
            "No fact from 0:01:00 to 0:21:00.",
        ])
    }

    func testNoTierAndTopTier() throws {
        let none = try JSONDecoder().decode(Quality.self, from: Data(#"{"tier": null, "next": [{"need": "notes"}]}"#.utf8))
        XCTAssertNil(none.tier)
        let top = try JSONDecoder().decode(Quality.self, from: Data(#"{"tier": "platinum", "next": []}"#.utf8))
        XCTAssertEqual(top.tier, .platinum)
        XCTAssertTrue(top.next.isEmpty)
    }

    func testRepositoryQualityFile() async throws {
        let client = FactrackClient(base: URL(string: "https://quality.test")!, session: session)
        let q = try await client.quality(imdb: "tt0111161")
        XCTAssertEqual(q["en"]?.tier, .silver)
        XCTAssertEqual(q["en"]?.next.first?.need, "runtime")
        // A tier from a later spec reads as no tier, without losing the others.
        XCTAssertNotNil(q["fr"])
        XCTAssertNil(q["fr"]?.tier)
        // Not graded: empty, not an error.
        let none = try await client.quality(imdb: "tt0903747", season: 1, episode: 2)
        XCTAssertTrue(none.isEmpty)
    }

    func testServerQuality() async throws {
        let server = FactrackServer(base: URL(string: "https://quality.test")!, session: session)
        let repos = try await server.quality(imdb: "tt0903747", season: 1, episode: 2)
        XCTAssertEqual(repos.map(\.name), ["Community", "Friend"])
        XCTAssertEqual(repos[0].quality["en"]?.tier, .gold)
        XCTAssertEqual(repos[0].quality["en"]?.next.map(\.need), ["signoff"])
        XCTAssertTrue(repos[1].quality.isEmpty)
        // A server older than this API answers 404: no tiers.
        let old = try await server.quality(imdb: "tt0111161")
        XCTAssertTrue(old.isEmpty)
        XCTAssertTrue(QualityProtocol.lock.withLock { QualityProtocol.seen }.contains("/api/v1/tracks/movies/tt0111161/quality"))
    }
}
