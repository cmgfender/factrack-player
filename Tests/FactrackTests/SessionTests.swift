import Foundation
import XCTest
@testable import Factrack

final class SessionTests: XCTestCase {
    func vector(_ name: String) throws -> [String: Any] {
        let url = Bundle.module.url(forResource: "vectors", withExtension: nil)!.appendingPathComponent("sync/\(name)")
        return try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as! [String: Any]
    }

    func testWebVTTAndTimestampMap() {
        let vtt = "WEBVTT\nX-TIMESTAMP-MAP=LOCAL:00:00.000,MPEGTS:900000\n\n00:01.500 --> 00:03.000 line:0\n<i>Hello</i> &amp; welcome\n\nNOTE skip me\n\n1:02:03.004 --> 1:02:04.000\nLater\n"
        let cues = Factrack.parseSubtitles(vtt)
        XCTAssertEqual(cues.map(\.startMs), [1500, 3_723_004])
        XCTAssertEqual(cues.first?.text, "Hello & welcome")
        let shifted = Factrack.parseSubtitles(vtt.replacingOccurrences(of: "MPEGTS:900000", with: "MPEGTS:1080000"))
        XCTAssertEqual(shifted.first?.startMs, 3500)  // (1080000 - 900000) / 90 = 2000 ms later
    }

    func testFeedingEverythingAtOnceEqualsSync() throws {
        let raw = try vector("01-logo-shift-split-and-reworded.json")
        let track = try JSONDecoder().decode(Track.self, from: JSONSerialization.data(withJSONObject: raw["track"]!))
        let cues = Factrack.parseSRT(raw["dialogue_srt"] as! String)
        let session = FactrackSession(reference: track)
        XCTAssertFalse(session.isFitted)
        XCTAssertEqual(session.track, track)
        session.addCues(Array(cues.prefix(3)))
        session.addCues(Array(cues.dropFirst(3)))
        session.addCues(cues)  // duplicates are ignored
        XCTAssertTrue(session.isFitted)
        let whole = Factrack.sync(track, cues: cues)
        let lastEnd = cues.map(\.endMs).max()!
        XCTAssertEqual(session.track.notes, whole.track.notes.filter { $0.startMs <= lastEnd })
        XCTAssertEqual(session.stats, whole.stats)
    }

    func testNotesWaitForTheirDialogue() throws {
        let raw = try vector("01-logo-shift-split-and-reworded.json")
        let track = try JSONDecoder().decode(Track.self, from: JSONSerialization.data(withJSONObject: raw["track"]!))
        let cues = Factrack.parseSRT(raw["dialogue_srt"] as! String)
        let session = FactrackSession(reference: track)
        session.addCues(Array(cues.prefix(2)))
        let lastEnd = cues.prefix(2).map(\.endMs).max()!
        XCTAssertTrue(session.track.notes.allSatisfy { $0.startMs <= lastEnd })
        XCTAssertLessThan(session.track.notes.count, track.notes.count)
    }

    func testHLSAttributes() {
        let a = HLSSubtitleFeed.attributes(#"TYPE=SUBTITLES,GROUP-ID="vtt-base",LANGUAGE="eng",NAME="English (SRT)",DEFAULT=YES,URI="session/x/vtt-base/index.m3u8""#)
        XCTAssertEqual(a["TYPE"], "SUBTITLES")
        XCTAssertEqual(a["NAME"], "English (SRT)")
        XCTAssertEqual(a["URI"], "session/x/vtt-base/index.m3u8")
        XCTAssertTrue(HLSSubtitleFeed.languageCodes("en").contains("eng"))
    }
}

final class PlexNotesDecodingTests: XCTestCase {
    /// factrack-server before 0.3.2 sent `sync` without `notes` when it had no subtitles for the file.
    func testSyncWithoutNotesCountStillDecodes() throws {
        let json = #"{"title":"Die Hard","fitted_to_file":false,"sync":{"anchored":0,"hidden":[],"speed":1},"notes":[]}"#
        let r = try JSONDecoder().decode(FactrackServer.PlexNotes.self, from: Data(json.utf8))
        XCTAssertEqual(r.sync?.notes, 0)
        XCTAssertEqual(r.sync?.speed, 1)
    }
}
