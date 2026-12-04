import Foundation
import XCTest
@testable import Factrack

/// Answers every request with an empty track and records the address asked for.
final class RecordingProtocol: URLProtocol {
    static let lock = NSLock()
    static var seen: [URL] = []

    override class func canInit(with request: URLRequest) -> Bool { request.url?.host == "factrack.test" }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        Self.lock.withLock { Self.seen.append(request.url!) }
        let body = Data(#"{"format":"factrack/0.2","language":"en","notes":[]}"#.utf8)
        let resp = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil,
                                   headerFields: ["Content-Type": "application/json"])!
        client?.urlProtocol(self, didReceive: resp, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: body)
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

final class SourceTests: XCTestCase {
    override func setUp() {
        URLProtocol.registerClass(RecordingProtocol.self)
        RecordingProtocol.lock.withLock { RecordingProtocol.seen = [] }
    }
    override func tearDown() { URLProtocol.unregisterClass(RecordingProtocol.self) }

    func sourceAsked(_ mode: FactrackSource.Mode) async throws -> String? {
        RecordingProtocol.lock.withLock { RecordingProtocol.seen = [] }
        let source = FactrackSource(mode: mode, server: URL(string: "http://factrack.test:8642"))
        _ = try await FactrackSession.load(WhatsPlaying(imdb: "tt0111161", plexRatingKey: "7"), source: source)
        let url = try XCTUnwrap(RecordingProtocol.lock.withLock { RecordingProtocol.seen.first })
        return URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "source" }?.value
    }

    /// Like the JavaScript, Python and Dart libraries: .server is only the notes saved on that server.
    func testServerModeAsksForTheServersOwnNotes() async throws {
        let server = try await sourceAsked(.server)
        XCTAssertEqual(server, "server")
        let both = try await sourceAsked(.both)
        XCTAssertEqual(both, "both")
    }
}
