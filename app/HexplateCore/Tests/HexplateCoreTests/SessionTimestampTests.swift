import Foundation
import XCTest
@testable import HexplateCore

final class SessionTimestampTests: XCTestCase {
    func testSettingDoneStraightSetTimestampHygiene() {
        let row: JSONValue = .object(["w": .number(60), "r": .number(8), "done": .bool(false)])
        // !done -> done stamps `at`
        let done1 = Session.settingDone(row, true, at: 10_000)
        XCTAssertEqual(done1.object?["at"], .number(10_000))
        XCTAssertNil(done1.object?["startedAt"]) // iPhone never fabricates startedAt

        // Idempotent done -> done preserves existing `at` and `startedAt`
        var withStart = done1.object!
        withStart["startedAt"] = .number(9_500)
        let doneAgain = Session.settingDone(.object(withStart), true, at: 20_000)
        XCTAssertEqual(doneAgain.object?["at"], .number(10_000))
        XCTAssertEqual(doneAgain.object?["startedAt"], .number(9_500))

        // Untick then re-tick re-stamps `at`
        let unticked = Session.settingDone(doneAgain, false, at: 25_000)
        XCTAssertEqual(unticked.object?["done"], .bool(false))
        let reticked = Session.settingDone(unticked, true, at: 30_000)
        XCTAssertEqual(reticked.object?["at"], .number(30_000))
    }

    func testSettingDoneSideSetProvisionalLThenFinalR() {
        let sideRow: JSONValue = .object([
            "w": .number(20), "r": .number(16), "done": .bool(false),
            "sides": .object([
                "L": .object(["w": .number(20), "r": .number(8), "done": .bool(false)]),
                "R": .object(["w": .number(20), "r": .number(8), "done": .bool(false)]),
            ]),
        ])
        let afterL = Session.settingDone(sideRow, true, side: "L", at: 10_000)
        XCTAssertEqual(afterL.object?["at"], .number(10_000))
        let afterR = Session.settingDone(afterL, true, side: "R", at: 15_000)
        XCTAssertEqual(afterR.object?["at"], .number(15_000))
        // Idempotent R -> R preserves final R `at`
        let afterRIdem = Session.settingDone(afterR, true, side: "R", at: 99_000)
        XCTAssertEqual(afterRIdem.object?["at"], .number(15_000))
    }

    func testPostHocEditsAndWatchResendPreserveTimestamps() {
        var rows: [JSONValue] = [
            .object(["w": .number(60), "r": .number(8), "done": .bool(true), "at": .number(50_000), "startedAt": .number(49_000)]),
        ]
        rows = SetEdit.setStop(rows, 0, .slowed)
        XCTAssertEqual(rows[0].object?["at"], .number(50_000))
        XCTAssertEqual(rows[0].object?["startedAt"], .number(49_000))
        rows = SetEdit.setFailure(rows, 0, on: true)
        XCTAssertEqual(rows[0].object?["at"], .number(50_000))
        XCTAssertEqual(rows[0].object?["startedAt"], .number(49_000))

        // WatchLink.patchSet resend does NOT overwrite existing `at` or `startedAt`
        var state: [String: JSONValue] = [
            "active": .object([
                "id": .string("w1"),
                "entries": .array([
                    .object(["id": .string("0025"), "sets": .array(rows)]),
                ]),
            ]),
        ]
        WatchLink.patchSet(&state, wid: "w1", exId: "0025", entryIdx: 0, setIdx: 0, side: nil, [
            "done": .bool(true), "w": .number(62.5), "r": .number(8), "at": .number(99_000), "startedAt": .number(98_000),
        ])
        let patched = state["active"]?.object?["entries"]?.arrayValue?[0].object?["sets"]?.arrayValue?[0].object
        XCTAssertEqual(patched?["w"], .number(62.5))
        XCTAssertEqual(patched?["at"], .number(50_000))
        XCTAssertEqual(patched?["startedAt"], .number(49_000))
    }

    func testBackfillMarkAllDoneDoesNotFabricateAt() {
        let entries: [JSONValue] = [
            .object(["id": .string("0025"), "sets": .array([.object(["w": .number(60), "r": .number(8), "done": .bool(false)])])]),
        ]
        let marked = Backfill.markAllDone(entries)
        let row = marked[0].object?["sets"]?.arrayValue?[0].object
        XCTAssertEqual(row?["done"], .bool(true))
        XCTAssertNil(row?["at"])
        XCTAssertNil(row?["startedAt"])
    }
}
