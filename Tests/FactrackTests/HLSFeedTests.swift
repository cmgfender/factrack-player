import Foundation
import XCTest
@testable import Factrack

/// Serves a finished 20-piece WebVTT playlist (10 s pieces), counting the pieces asked for.
final class HLSFeedProtocol: URLProtocol {
    nonisolated(unsafe) static var pieces: [Int] = []
    static let lock = NSLock()
    override class func canInit(with request: URLRequest) -> Bool { request.url?.host == "feed.test" }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let path = request.url!.lastPathComponent
        var body = ""
        if path == "index.m3u8" {
            body = "#EXTM3U\n#EXT-X-TARGETDURATION:10\n"
                + (0..<20).map { "#EXTINF:10.0,\np\($0).vtt\n" }.joined() + "#EXT-X-ENDLIST\n"
        } else if let n = Int(path.dropFirst().dropLast(4)) {
            Self.lock.withLock { Self.pieces.append(n) }
            let s = n * 10
            body = "WEBVTT\n\n00:\(String(format: "%02d:%02d", s / 60, s % 60)).500 --> "
                + "00:\(String(format: "%02d:%02d", s / 60, s % 60)).900\nLine \(n)\n"
        }
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil,
                                                              headerFields: nil)!, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

final class HLSFeedTests: XCTestCase {
    /// Far enough ahead of playback, the feed waits. It used to loop with no pause, asking for the position
    /// thousands of times a second (on the main thread in the Apple TV app) for as long as it stayed ahead.
    func testFeedWaitsWhenAheadOfPlayback() async throws {
        HLSFeedProtocol.pieces = []
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [HLSFeedProtocol.self]
        var feed = HLSSubtitleFeed(playlist: URL(string: "https://feed.test/index.m3u8")!, session: URLSession(configuration: config))
        feed.maxAheadMs = 30_000
        final class Count: @unchecked Sendable { var n = 0; let lock = NSLock() }
        let asks = Count()
        let task = feed.start(fromMs: 0, position: {
            asks.lock.withLock { asks.n += 1 }
            return 15_000   // playback holds still at 0:15
        }) { _ in }
        try await Task.sleep(nanoseconds: 1_500_000_000)
        task.cancel()
        let read = HLSFeedProtocol.lock.withLock { HLSFeedProtocol.pieces }
        // Pieces starting within 30 s of 0:15 (0 to 4), and none further.
        XCTAssertEqual(Set(read), Set(0...4))
        XCTAssertLessThan(asks.lock.withLock { asks.n }, 100)
    }
}
