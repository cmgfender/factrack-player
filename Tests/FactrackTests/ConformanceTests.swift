import Foundation
import XCTest
@testable import Factrack

/// The files in vectors/ (copied from cmgfender/factrack tests/vectors) must come out exactly as the Python
/// reference says. Refresh them with scripts/update-vectors.sh.
///
/// This port conforms as a Fitter (sync/, session/, fit.json, cut.json, parse-timestamp-map.json) and as a Reader and Renderer for every
/// compile/ and render/ .srt vector, including tolerant reading, untrusted markup and wide scripts. Not ported yet:
/// WebVTT output (render/*.vtt), the combined track's vectors
/// and contribute links.
final class ConformanceTests: XCTestCase {
    static let vectors = Bundle.module.url(forResource: "vectors", withExtension: nil)!
    static let notPortedYet: Set<String> = []

    func files(_ sub: String, _ ext: String) throws -> [URL] {
        let dir = Self.vectors.appendingPathComponent(sub)
        return try FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == ext && !Self.notPortedYet.contains($0.lastPathComponent) }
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

    /// SPEC 7, every case of merge.json.
    func testMerge() throws {
        let raw = try JSONSerialization.jsonObject(with: Data(contentsOf: Self.vectors.appendingPathComponent("merge.json"))) as! [String: [[String: Any]]]
        func bundle(_ v: Any?) throws -> TitleBundle? {
            guard let v, !(v is NSNull) else { return nil }
            return try JSONDecoder().decode(TitleBundle.self, from: JSONSerialization.data(withJSONObject: v))
        }
        for (kind, cases) in raw {
            XCTAssertFalse(cases.isEmpty)
            for c in cases {
                let cues = (c["srt"] as? String).map { Factrack.parseSRT($0) } ?? []
                let got = kind == "merge_all"
                    ? Factrack.mergeAll(try (c["bundles"] as! [Any]).map { try bundle($0) }, cues: cues)
                    : Factrack.mergeBundles(try bundle(c["own"]), try bundle(c["community"]), cues: cues)
                // Compared as a reader sees them: notes and master entries nobody can use are gone from both.
                assertSameJSON(try plain(XCTUnwrap(got)), try plain(XCTUnwrap(try bundle(c["expected"]))), "\(kind): \(c["name"]!)")
            }
        }
        XCTAssertNil(Factrack.mergeAll([nil, nil]))
    }

    func testSameFact() {
        XCTAssertTrue(Factrack.sameFact("Short one.", "short ONE"))
        XCTAssertTrue(Factrack.sameFact("Hans Zimmer wrote the score, his hundredth.", "The score by Hans Zimmer was number one hundred.", near: true))
        XCTAssertFalse(Factrack.sameFact("Hans Zimmer wrote the score.", "Ken Watanabe earned an Oscar nomination."))
        // A third of the telling words is enough only close by.
        let a = "Mount Taranaki stands in for Mount Fuji throughout Samurai battles", b = "Taranaki region mount locals played extras during Samurai filming weeks"
        XCTAssertTrue(Factrack.sameFact(a, b, near: true))
        XCTAssertFalse(Factrack.sameFact(a, b, near: false))
    }

    func testFromIsKept() throws {
        let j = #"{"id":"a","start_ms":1,"duration_ms":5,"text":"T","from":"community"}"#
        let n = try JSONDecoder().decode(Note.self, from: Data(j.utf8))
        XCTAssertEqual(n.from, "community")
        XCTAssertEqual(try JSONDecoder().decode(Note.self, from: JSONEncoder().encode(n)).from, "community")
    }

    func testCompileOptions() throws {
        let data = try Data(contentsOf: Self.vectors.appendingPathComponent("compile-options.json"))
        let cases = try JSONSerialization.jsonObject(with: data) as! [[String: Any]]
        XCTAssertFalse(cases.isEmpty)
        for (i, c) in cases.enumerated() {
            let bundle = try JSONDecoder().decode(TitleBundle.self,
                                                  from: JSONSerialization.data(withJSONObject: c["bundle"]!))
            let args = c["args"] as! [String: Any]
            let got = Factrack.compile(bundle, set: Factrack.NoteSet(rawValue: args["set"] as! String)!,
                                       level: Factrack.Level(rawValue: args["level"] as! String)!,
                                       lang: args["lang"] as! String, categories: args["categories"] as? [String],
                                       spoilers: args["spoilers"] as? Bool ?? true)
            // Compared as a reader sees it: a known member of the wrong type (a category that is a number) can't be
            // kept by a typed reader, so it is gone from both.
            let want = try JSONDecoder().decode(Track.self, from: JSONSerialization.data(withJSONObject: c["expected"]!))
            assertSameJSON(try plain(got), try plain(want), "compile-options #\(i) \(args)")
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
            var want = try plain(JSONSerialization.data(withJSONObject: expected["track"]!))
            if f.lastPathComponent.contains("-untrusted") {
                // Holds values a Reader normalizes (an anchor that is a string, a nearby line that is a number):
                // compared as a reader sees them.
                want = try plain(JSONDecoder().decode(Track.self, from: JSONSerialization.data(withJSONObject: expected["track"]!)))
            }
            assertSameJSON(try plain(got.track), want, "\(f.lastPathComponent) track")
            assertSameJSON(try plain(got.stats), try plain(JSONSerialization.data(withJSONObject: expected["stats"]!)),
                           "\(f.lastPathComponent) stats")
        }
    }

    func testSession() throws {
        let fs = try files("session", "json")
        XCTAssertFalse(fs.isEmpty)
        for f in fs {
            let raw = try JSONSerialization.jsonObject(with: Data(contentsOf: f)) as! [String: Any]
            let track = try JSONDecoder().decode(Track.self, from: JSONSerialization.data(withJSONObject: raw["track"]!))
            let session = FactrackSession(reference: track, tsZero: raw["ts_zero"] as! Int,
                                          edition: raw["edition"] as? String, durationMs: raw["duration_ms"] as? Int)
            let feeds = raw["feeds"] as! [String]
            let expected = raw["expected"] as! [[String: Any]]
            XCTAssertEqual(expected.count, feeds.count + 1, f.lastPathComponent)
            for (k, want) in expected.enumerated() {
                if k > 0 { session.addSubtitles(feeds[k - 1]) }
                let label = "\(f.lastPathComponent) after \(k) feeds"
                XCTAssertEqual(session.isFitted, want["fitted"] as? Bool, label)
                assertSameJSON(try plain(session.track), try plain(JSONSerialization.data(withJSONObject: want["track"]!)),
                               "\(label) track")
                if let stats = want["stats"] as? [String: Any] {
                    assertSameJSON(try plain(XCTUnwrap(session.stats)), try plain(JSONSerialization.data(withJSONObject: stats)),
                                   "\(label) stats")
                } else {
                    XCTAssertNil(session.stats, label)
                }
            }
        }
    }

    /// fit.json gives the dialogue as cues, so that cues no parser writes are covered too. A cue the `Cue` type can't
    /// hold (not an object, a time that isn't a whole number) is left out here.
    func testFit() throws {
        let fit = try JSONSerialization.jsonObject(with: Data(contentsOf: Self.vectors.appendingPathComponent("fit.json"))) as! [String: [[String: Any]]]
        func json(_ v: Any) throws -> Data { try JSONSerialization.data(withJSONObject: v) }
        func cues(_ v: Any?) -> [Cue] {
            (v as? [Any] ?? []).compactMap { c in
                guard let c = c as? [String: Any], let data = try? json(c.merging(["lines": c["lines"] ?? []]) { a, _ in a })
                else { return nil }
                return try? JSONDecoder().decode(Cue.self, from: data)
            }
        }
        func track(_ v: Any) throws -> Track { try JSONDecoder().decode(Track.self, from: json(v)) }
        func bundle(_ v: Any?) throws -> TitleBundle? {
            guard let v, !(v is NSNull) else { return nil }
            return try JSONDecoder().decode(TitleBundle.self, from: json(v))
        }
        for c in try XCTUnwrap(fit["sync"]) {
            let got = Factrack.sync(try track(c["track"]!), cues: cues(c["cues"]), edition: c["edition"] as? String,
                                    durationMs: c["duration_ms"] as? Int)
            let want = c["expected"] as! [String: Any]
            assertSameJSON(try plain(got.stats), try plain(json(want["stats"]!)), "fit sync \(c["name"]!) stats")
            assertSameJSON(try plain(got.track), try plain(track(want["track"]!)), "fit sync \(c["name"]!) track")
        }
        for c in try XCTUnwrap(fit["merge_bundles"]) {
            let got = Factrack.mergeBundles(try bundle(c["own"]), try bundle(c["community"]), cues: cues(c["cues"]))
            assertSameJSON(try plain(XCTUnwrap(got)), try plain(XCTUnwrap(try bundle(c["expected"]))), "fit merge \(c["name"]!)")
        }
        for c in try XCTUnwrap(fit["merge_all"]) {
            let got = Factrack.mergeAll(try (c["bundles"] as! [Any]).map { try bundle($0) }, cues: cues(c["cues"]))
            assertSameJSON(try plain(XCTUnwrap(got)), try plain(XCTUnwrap(try bundle(c["expected"]))), "fit merge all \(c["name"]!)")
        }
        for c in try XCTUnwrap(fit["fitting_cues"]) {
            XCTAssertEqual(Factrack.fittingCues(cues(c["cues"])), cues(c["expected"]), "fitting cues \(c["name"]!)")
        }
        for c in try XCTUnwrap(fit["session"]) {
            let session = FactrackSession(reference: try track(c["track"]!))
            for (k, want) in (c["expected"] as! [[String: Any]]).enumerated() {
                if k > 0 { session.addCues(cues((c["feeds"] as! [Any])[k - 1])) }
                let label = "fit session \(c["name"]!) after \(k) feeds"
                XCTAssertEqual(session.isFitted, want["fitted"] as? Bool, label)
                assertSameJSON(try plain(session.track), try plain(track(want["track"]!)), label)
                if let stats = want["stats"] as? [String: Any] {
                    assertSameJSON(try plain(XCTUnwrap(session.stats)), try plain(json(stats)), label)
                }
            }
        }
    }

    /// SPEC 6.7, every case of cut.json.
    func testCut() throws {
        let cases = try JSONSerialization.jsonObject(with: Data(contentsOf: Self.vectors.appendingPathComponent("cut.json"))) as! [[String: Any]]
        XCTAssertFalse(cases.isEmpty)
        for c in cases {
            let name = c["name"] as! String
            let track = try JSONDecoder().decode(Track.self, from: JSONSerialization.data(withJSONObject: c["track"]!))
            let got = Factrack.toCut(track, edition: c["edition"] as? String, durationMs: c["duration_ms"] as? Int)
            let expected = c["expected"] as! [String: Any]
            assertSameJSON(try plain(got.track), try plain(JSONSerialization.data(withJSONObject: expected["track"]!)),
                           "\(name) track")
            assertSameJSON(try plain(got.stats), try plain(JSONSerialization.data(withJSONObject: expected["stats"]!)),
                           "\(name) stats")
        }
        XCTAssertEqual(Factrack.cutKey("Director's Cut"), ["director"])
        XCTAssertEqual(Factrack.cutKey("Directors cut"), ["director"])
    }

    func testParseTimestampMap() throws {
        let url = Self.vectors.appendingPathComponent("parse-timestamp-map.json")
        let cases = try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as! [[String: Any]]
        XCTAssertFalse(cases.isEmpty)
        for (i, c) in cases.enumerated() {
            let cues = Factrack.parseSubtitles(c["text"] as! String, tsZero: c["ts_zero"] as! Int)
            assertSameJSON(try plain(cues), try plain(JSONSerialization.data(withJSONObject: c["expected"]!)),
                           "parse-timestamp-map case \(i)")
        }
    }

    func testDecodedFilesRoundTrip() throws {
        // Every field in the vectors survives decode + encode, so nothing is silently dropped.
        // An "-untrusted" vector holds values a Reader normalizes (a missing origin, a "true" string), so it can't.
        for f in try files("render", "json") where !f.lastPathComponent.contains("-untrusted") {
            let data = try Data(contentsOf: f)
            assertSameJSON(try plain(JSONDecoder().decode(Track.self, from: data)), try plain(data), f.lastPathComponent)
        }
    }

    func testUnusableNotesAreSkippedNotFatal() throws {
        let json = #"{"notes": [{"id": "a", "start_ms": 1000, "duration_ms": 3000, "text": "x", "spoiler": true},"#
            + #" "not a note", {"id": "b", "start_ms": "5", "duration_ms": 3000, "text": "y"}]}"#
        let track = try JSONDecoder().decode(Track.self, from: Data(json.utf8))
        XCTAssertEqual(track.notes.map(\.id), ["a"])
        XCTAssertEqual(track.notes[0].origin, "ai")
        XCTAssertEqual(track.notes[0].extra["spoiler"], .bool(true))
        let again = try JSONSerialization.jsonObject(with: JSONEncoder().encode(track)) as! [String: Any]
        XCTAssertEqual(((again["notes"] as! [[String: Any]])[0]["spoiler"] as? Bool), true)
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

    // SPEC Appendix D: finding the title of a video file, and its hash.
    func testIdentify() throws {
        let cases = try JSONSerialization.jsonObject(with: Data(contentsOf: Self.vectors.appendingPathComponent("identify.json"))) as! [[String: Any]]
        XCTAssertGreaterThan(cases.count, 20)
        for c in cases {
            let path = c["path"] as! String
            let got = Factrack.identify(path: path, nfo: c["nfo"] as? String, showNfo: c["show_nfo"] as? String)
            let want = try plain(JSONSerialization.data(withJSONObject: c["expected"]!))
            assertSameJSON(try plain(got), want, path)
        }
    }

    func testHash() throws {
        let cases = try JSONSerialization.jsonObject(with: Data(contentsOf: Self.vectors.appendingPathComponent("hash.json"))) as! [[String: Any]]
        for c in cases {
            let size = c["size"] as! Int
            let data = Data((0..<size).map { UInt8(($0 * 31 + 7) & 255) })
            let n = min(Factrack.hashChunk, size)
            XCTAssertEqual(Factrack.hashParts(size: Int64(size), head: data.prefix(n), tail: data.suffix(n)),
                           c["expected"] as! String, "size \(size)")
            let url = FileManager.default.temporaryDirectory.appendingPathComponent("factrack-hash-\(size).bin")
            try data.write(to: url)
            defer { try? FileManager.default.removeItem(at: url) }
            let (h, s) = try Factrack.fileHash(url)
            XCTAssertEqual(h, c["expected"] as! String)
            XCTAssertEqual(s, Int64(size))
        }
    }
}
