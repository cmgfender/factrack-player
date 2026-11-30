import Foundation
import XCTest
@testable import Factrack

/// Every file in vectors/ (copied from cmgfender/factrack tests/vectors) must come out exactly as the Python
/// reference says. Refresh them with scripts/update-vectors.sh.
final class ConformanceTests: XCTestCase {
    static let vectors = Bundle.module.url(forResource: "vectors", withExtension: nil)!

    func files(_ sub: String, _ ext: String) throws -> [URL] {
        let dir = Self.vectors.appendingPathComponent(sub)
        return try FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == ext }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
    }

    /// JSON as Foundation objects with nulls removed, so a missing optional and an explicit null compare equal.
    func plain(_ data: Data) throws -> NSObject {
        func strip(_ v: Any) -> Any? {
            if v is NSNull { return nil }
            if let d = v as? [String: Any] { return d.compactMapValues(strip) as NSDictionary }
            if let a = v as? [Any] { return a.compactMap(strip) as NSArray }
            return v
        }
        return strip(try JSONSerialization.jsonObject(with: data)) as! NSObject
    }

    func plain<T: Encodable>(_ value: T) throws -> NSObject { try plain(JSONEncoder().encode(value)) }

    func assertSameJSON(_ got: NSObject, _ want: NSObject, _ message: String, file: StaticString = #filePath,
                        line: UInt = #line) {
        if got != want {
            let g = String(data: try! JSONSerialization.data(withJSONObject: got, options: [.sortedKeys, .prettyPrinted]), encoding: .utf8)!
            let w = String(data: try! JSONSerialization.data(withJSONObject: want, options: [.sortedKeys, .prettyPrinted]), encoding: .utf8)!
            XCTFail("\(message)\n--- got\n\(g)\n--- want\n\(w)", file: file, line: line)
        }
    }

    func testRender() throws {
        let fs = try files("render", "json")
        XCTAssertFalse(fs.isEmpty)
        for f in fs {
            let track = try JSONDecoder().decode(Track.self, from: Data(contentsOf: f))
            let want = try String(contentsOf: f.deletingPathExtension().appendingPathExtension("srt"), encoding: .utf8)
            XCTAssertEqual(Factrack.toSRT(track), want, f.lastPathComponent)
        }
    }

    func testCompile() throws {
        let fs = try files("compile", "json")
        XCTAssertFalse(fs.isEmpty)
        for f in fs {
            let data = try Data(contentsOf: f)
            let raw = try JSONSerialization.jsonObject(with: data) as! [String: Any]
            let bundle = try JSONDecoder().decode(TitleBundle.self,
                                                  from: JSONSerialization.data(withJSONObject: raw["bundle"]!))
            let expected = raw["expected"] as! [String: Any]
            for (key, want) in expected {
                let parts = key.split(separator: ".")
                let sl = parts[0].split(separator: "-")
                let got = Factrack.compile(bundle, set: Factrack.NoteSet(rawValue: String(sl[0]))!,
                                           level: Factrack.Level(rawValue: String(sl[1]))!, lang: String(parts[1]))
                assertSameJSON(try plain(got), try plain(JSONSerialization.data(withJSONObject: want)),
                               "\(f.lastPathComponent) \(key)")
            }
        }
    }

    func testSync() throws {
        let fs = try files("sync", "json")
        XCTAssertFalse(fs.isEmpty)
        for f in fs {
            let raw = try JSONSerialization.jsonObject(with: Data(contentsOf: f)) as! [String: Any]
            let track = try JSONDecoder().decode(Track.self, from: JSONSerialization.data(withJSONObject: raw["track"]!))
            let cues = Factrack.parseSRT(raw["dialogue_srt"] as! String)
            let got = Factrack.sync(track, cues: cues)
            let expected = raw["expected"] as! [String: Any]
            assertSameJSON(try plain(got.track), try plain(JSONSerialization.data(withJSONObject: expected["track"]!)),
                           "\(f.lastPathComponent) track")
            assertSameJSON(try plain(got.stats), try plain(JSONSerialization.data(withJSONObject: expected["stats"]!)),
                           "\(f.lastPathComponent) stats")
        }
    }

    func testDecodedFilesRoundTrip() throws {
        // Every field in the vectors survives decode + encode, so nothing is silently dropped.
        for f in try files("render", "json") {
            let data = try Data(contentsOf: f)
            assertSameJSON(try plain(JSONDecoder().decode(Track.self, from: data)), try plain(data), f.lastPathComponent)
        }
    }

    func testNotesAt() {
        let track = Track(notes: [Note(id: "a", startMs: 1000, durationMs: 3000, text: "x")])
        XCTAssertEqual(track.notes(at: 999).count, 0)
        XCTAssertEqual(track.notes(at: 1000).map(\.id), ["a"])
        XCTAssertEqual(track.notes(at: 3999).map(\.id), ["a"])
        XCTAssertEqual(track.notes(at: 4000).count, 0)
    }

    func testMatching() {
        XCTAssertEqual(Factrack.normalize("Café — “Mostly” at NIGHT!"), ["cafe", "mostly", "at", "night"])
        XCTAssertTrue(Factrack.similar("Welcome to Gull Rock, Mr. Hale.", "Welcome to Gull Rock,"))
        XCTAssertFalse(Factrack.similar("Hello there", "Goodbye now"))
        XCTAssertEqual(Factrack.floorDiv(-3, 2), -2)
        XCTAssertEqual(Factrack.floorDiv(3, 2), 1)
    }
}
