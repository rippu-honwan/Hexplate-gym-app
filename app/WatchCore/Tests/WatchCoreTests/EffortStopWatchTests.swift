import Foundation
import XCTest
@testable import WatchCore

final class EffortStopWatchTests: XCTestCase {
    func testEffortUsesStopTagsAndBackwardsCompatibleDecode() throws {
        XCTAssertTrue(Effort.usesStopTags("stop"))
        XCTAssertFalse(Effort.usesStopTags("rir"))
        XCTAssertFalse(Effort.usesStopTags("rpe"))
        XCTAssertFalse(Effort.usesStopTags(nil))

        // Older phone snapshot without `stop` or `weeklyLimitExId` decodes cleanly
        let legacyJSON = #"{"v":1,"unit":"kg","settings":{"effort":"rir"},"active":{"id":"w1","name":"Push","unit":"kg","cur":0,"restSec":90,"entries":[{"id":"e1","name":"Bench","mode":"reps","sets":[{"w":80,"r":8,"done":true,"warmup":false}]}]}}"#
        let legacy = try JSONDecoder().decode(Snapshot.self, from: Data(legacyJSON.utf8))
        XCTAssertNil(legacy.settings?.weeklyLimitExId)
        XCTAssertNil(legacy.active?.entries[0].sets[0].stop)

        // New phone snapshot with `stop` and `weeklyLimitExId` decodes cleanly
        let stopJSON = #"{"v":1,"unit":"kg","settings":{"effort":"stop","weeklyLimitExId":"e1"},"active":{"id":"w1","name":"Push","unit":"kg","cur":0,"restSec":90,"entries":[{"id":"e1","name":"DB Press","mode":"reps","sets":[{"w":25,"r":10,"done":true,"warmup":false,"stop":"slowed"},{"w":25,"r":10,"done":false,"warmup":false}]}]}}"#
        let snap = try JSONDecoder().decode(Snapshot.self, from: Data(stopJSON.utf8))
        XCTAssertEqual(snap.settings?.effort, "stop")
        XCTAssertEqual(snap.settings?.weeklyLimitExId, "e1")
        XCTAssertEqual(snap.active?.entries[0].sets[0].stop, "slowed")
    }

    func testLastCompletedWorkSetIndexAndStopEvent() {
        let repsEntry = Entry(
            id: "e1", name: "DB Press", mode: "reps", restSec: 90, last: nil,
            sets: [
                SetRow(w: 15, r: 10, sec: nil, done: true, warmup: true),
                SetRow(w: 25, r: 10, sec: nil, done: true, warmup: false),
                SetRow(w: 25, r: 10, sec: nil, done: false, warmup: false),
            ]
        )
        XCTAssertEqual(SessionCore.lastCompletedWorkSetIndex(in: repsEntry), 1)

        // Warmup-only done -> nil (never targets warmup!)
        let warmupOnly = Entry(
            id: "e2", name: "DB Press", mode: "reps", restSec: 90, last: nil,
            sets: [
                SetRow(w: 15, r: 10, sec: nil, done: true, warmup: true),
                SetRow(w: 25, r: 10, sec: nil, done: false, warmup: false),
            ]
        )
        XCTAssertNil(SessionCore.lastCompletedWorkSetIndex(in: warmupOnly))

        // Cardio / timed -> nil
        let holdEntry = Entry(
            id: "e3", name: "Plank", mode: "time", restSec: 60, last: nil,
            sets: [SetRow(w: nil, r: nil, sec: 60, done: true, warmup: false)]
        )
        XCTAssertNil(SessionCore.lastCompletedWorkSetIndex(in: holdEntry))

        let ev = SessionCore.stopEvent(id: "ev-1", wid: "w1", exId: "e1", entryIdx: 0, setIdx: 1, stop: "pain", at: 12345)
        XCTAssertEqual(ev["type"] as? String, "setStop")
        XCTAssertEqual(ev["stop"] as? String, "pain")
        let clearEv = SessionCore.stopEvent(id: "ev-2", wid: "w1", exId: "e1", entryIdx: 0, setIdx: 1, stop: nil, at: 12346)
        XCTAssertEqual(clearEv["stop"] as? String, "")
    }
}
