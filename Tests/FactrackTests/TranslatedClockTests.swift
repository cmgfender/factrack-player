import Foundation
import XCTest
@testable import Factrack

final class TranslatedClockTests: XCTestCase {
    private let marks = [112900, 210213, 456010, 728003, 818980, 1255484, 1600074, 2094014, 3345813, 5537892, 7643901, 8391020]

    private func sample(_ speed: Double = 1) -> (Track, [Cue]) {
        var notes: [Note] = [], cues: [Cue] = []
        for (i, ref) in marks.enumerated() {
            let anchor = Anchor(text: "A reference in English", cueStartMs: ref,
                                near: [Line(text: "Another spoken phrase", cueStartMs: ref + 3000)])
            notes.append(Note(id: String(i), startMs: ref, durationMs: 7100, anchor: anchor, text: "Fact"))
            for t in [ref, ref + 3000] {
                let at = Int(Double(t) * speed) - 354
                cues.append(Cue(startMs: at, endMs: at + 2100, text: "ترجمة الفيلم"))
            }
        }
        cues.append(Cue(startMs: 9115158, endMs: 9116158, text: "Credits"))
        return (Track(reference: Reference(runtimeMs: 8665810), notes: notes), cues)
    }

    func testTranslatedBoundariesWithIndependentCredits() throws {
        for speed in [1.0, 24000.0 / 25025, 25025.0 / 24000] {
            let (track, cues) = sample(speed)
            let (fitted, stats) = Factrack.sync(track, cues: cues)
            XCTAssertEqual(stats.anchored, 0)
            XCTAssertEqual(stats.timingMatches, marks.count * 2)
            XCTAssertEqual(stats.speed, speed, accuracy: 0.0001)
            let own = TitleBundle(reference: Reference(runtimeMs: 9116158))
            let other = TitleBundle(reference: track.reference, notes: track.notes)
            let merged = try XCTUnwrap(Factrack.mergeBundles(own, other, cues: cues))
            let second = Factrack.sync(Track(reference: merged.reference, notes: merged.notes), cues: cues)
            XCTAssertEqual(second.stats.speed, 1)
            let expected = marks.map { Int(Double($0) * speed) - 354 }
            XCTAssertEqual(fitted.notes.map(\.startMs), expected)
            XCTAssertEqual(merged.notes.map(\.startMs), expected)
            XCTAssertEqual(second.track.notes.map(\.startMs), expected)
            XCTAssertEqual(second.track.notes[5].durationMs, Int(7100 * speed))
            XCTAssertEqual(track.notes[5].startMs, 1255484)
        }
    }

    func testSparseAmbiguousDuplicateAndIncompleteCues() {
        let (track, cues) = sample()
        let other = sample(25025.0 / 24000).1
        let duplicates = Array(repeating: cues[0], count: 100) + [cues.last!]
        let sparse = Array(cues.prefix(4)) + [cues.last!]
        for group in [duplicates, sparse, Array(other.prefix(18)), cues + other, []] {
            let (fitted, stats) = Factrack.sync(track, cues: group)
            XCTAssertNil(stats.timingMatches)
            XCTAssertEqual(stats.speed, 1)
            XCTAssertEqual(fitted.notes.map(\.startMs), marks)
        }
    }

    func testNamesSurvivingTranslationDoNotEraseOtherScenes() {
        var (track, cues) = sample()
        for i in 0...1 {
            let name = "Name\(i)"
            track.notes[i].anchor?.text = name
            cues[2 * i + 2].text = name
        }
        let (fitted, stats) = Factrack.sync(track, cues: cues)
        XCTAssertTrue(stats.hidden.isEmpty)
        XCTAssertEqual(fitted.notes.map(\.startMs), marks.map { $0 - 354 })
        let incomplete = Factrack.sync(track, cues: Array(cues.prefix(6)))
        XCTAssertEqual(incomplete.track.notes.map(\.startMs), marks)
    }

    func testTimingCountsDecodeWithoutClaimingDialogueMatches() throws {
        let data = Data(#"{"notes":61,"anchored":0,"timing_matches":238,"hidden":[],"speed":1}"#.utf8)
        let stats = try JSONDecoder().decode(SyncStats.self, from: data)
        XCTAssertEqual(stats.timingMatches, 238)
        XCTAssertEqual(stats.anchored, 0)
        let encoded = try JSONEncoder().encode(stats)
        XCTAssertEqual(try JSONDecoder().decode(SyncStats.self, from: encoded), stats)
    }
}
