import Foundation
import XCTest
@testable import FactrackMedia

/// Which of a Plex server's addresses is used: all asked at once, the best kind that answers taken.
final class PlexConnectTests: XCTestCase {
    private typealias Connection = PlexResource.Connection
    private let home = Connection(uri: "home", local: true, relay: false)
    private let docker = Connection(uri: "docker", local: true, relay: false)
    private let internet = Connection(uri: "internet", local: false, relay: false)
    private let relay = Connection(uri: "relay", local: false, relay: true)

    /// Each address answers after so many seconds, or never says yes when it isn't listed.
    private func pick(_ all: [PlexResource.Connection], _ after: [String: Double], silentFor: Double = 0.6,
                      patience: TimeInterval = 0.3) async -> (uri: String?, seconds: Double) {
        let start = Date()
        let found = await PlexTV.best(all, patience: patience) { c in
            do { try await Task.sleep(nanoseconds: UInt64((after[c.uri] ?? silentFor) * 1_000_000_000)) } catch { return false }
            return after[c.uri] != nil
        }
        return (found?.uri, Date().timeIntervalSince(start))
    }

    func testADeadAddressCostsNoTime() async {
        let got = await pick([docker, home, internet, relay], ["home": 0.05, "internet": 0.05, "relay": 0.01])
        XCTAssertEqual(got.uri, "home")
        XCTAssertLessThan(got.seconds, 0.3)
    }

    func testHomeWinsWhenItIsALittleSlower() async {
        let got = await pick([home, internet, relay], ["home": 0.2, "internet": 0.02, "relay": 0.01])
        XCTAssertEqual(got.uri, "home")
    }

    func testTheInternetAddressDoesNotWaitForeverForHome() async {
        let got = await pick([home, internet], ["internet": 0.02], silentFor: 5)
        XCTAssertEqual(got.uri, "internet")
        XCTAssertLessThan(got.seconds, 2)
    }

    func testTheRelayIsTheLastResort() async {
        let late = await pick([home, internet, relay], ["internet": 0.4, "relay": 0.01])
        XCTAssertEqual(late.uri, "internet")
        let only = await pick([home, internet, relay], ["relay": 0.01], silentFor: 0.2)
        XCTAssertEqual(only.uri, "relay")
    }

    func testNothingAnswers() async {
        let got = await pick([home, internet, relay], [:], silentFor: 0.05)
        XCTAssertNil(got.uri)
        let none = await pick([], [:])
        XCTAssertNil(none.uri)
    }

    func testAServerSavedBeforeStillReads() throws {
        let old = Data(#"{"name":"Den","uri":"https://a.plex.direct:32400","token":"t","clientID":"c"}"#.utf8)
        let server = try JSONDecoder().decode(PlexServer.self, from: old)
        XCTAssertNil(server.machineID)
        XCTAssertNil(server.route)
        XCTAssertEqual(try JSONDecoder().decode(PlexServer.self, from: JSONEncoder().encode(server)), server)
    }

    func testSignedOutIsToldFromNoAnswer() {
        XCTAssertTrue(PlexError.http(401, "/api/v2/resources").isSignedOut)
        XCTAssertFalse(PlexError.http(500, "/api/v2/resources").isSignedOut)
        XCTAssertFalse(PlexError.noConnection("Den").isSignedOut)
    }
}
