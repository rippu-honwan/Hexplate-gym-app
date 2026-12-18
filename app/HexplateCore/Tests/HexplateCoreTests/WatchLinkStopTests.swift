import Foundation
import XCTest
@testable import HexplateCore

final class WatchLinkStopTests: XCTestCase {
    private let catalog = ExerciseCatalog.builtIn

    func testSetStopOnActiveAndSavedWorkoutAndKeyRemovalAndRestamp() throws {
        let baseRoot: [String: JSONValue] = [
            "effort": .string("stop"),
            "workouts": .array([
                .object([
                    "id": .string("saved-1"),
                    "d": .string("2026-12-18"),
                    "_ts": .number(1000),
                    "entries": .array([
                        .object([
                            "id": .string("0025"),
                            "sets": .array([
                                .object(["w": .number(80), "r": .number(8), "done": .bool(true), "at": .number(5000)]),
                            ]),
                        ]),
                    ]),
                ]),
            ]),
            "active": .object([
                "id": .string("act-1"),
                "d": .string("2026-12-18"),
                "cur": .number(0),
                "entries": .array([
                    .object([
                        "id": .string("0025"),
                        "sets": .array([
                            .object(["w": .number(40), "r": .number(10), "done": .bool(true), "warmup": .bool(true)]),
                            .object(["w": .number(80), "r": .number(8), "done": .bool(true), "at": .number(6000)]),
                            .object(["w": .number(80), "r": .number(8), "done": .bool(false)]),
                        ]),
                    ]),
                ]),
            ]),
        ]

        var doc = try StateDocument(root: baseRoot)

        // 1. Active workout: setStop works on done working set (index 1), rejects warmup (0) and undone (2)
        doc.change(at: 2000) { s in
            _ = WatchLink.apply(["id": .string("e1"), "type": .string("setStop"), "wid": .string("act-1"), "exId": .string("0025"), "entryIdx": .number(0), "setIdx": .number(0), "stop": .string("slowed"), "at": .number(2000)], to: &s, today: "2026-12-18", now: 2000, newId: "n", catalog: catalog)
            _ = WatchLink.apply(["id": .string("e2"), "type": .string("setStop"), "wid": .string("act-1"), "exId": .string("0025"), "entryIdx": .number(0), "setIdx": .number(2), "stop": .string("slowed"), "at": .number(2000)], to: &s, today: "2026-12-18", now: 2000, newId: "n", catalog: catalog)
            _ = WatchLink.apply(["id": .string("e3"), "type": .string("setStop"), "wid": .string("act-1"), "exId": .string("0025"), "entryIdx": .number(0), "setIdx": .number(1), "stop": .string("slowed"), "at": .number(2000)], to: &s, today: "2026-12-18", now: 2000, newId: "n", catalog: catalog)
        }
        let activeSets = doc.root["active"]?.object?["entries"]?.arrayValue?[0].object?["sets"]?.arrayValue
        XCTAssertNil(activeSets?[0].object?["stop"])
        XCTAssertEqual(activeSets?[1].object?["stop"], .string("slowed"))
        XCTAssertEqual(activeSets?[1].object?["at"], .number(6000))
        XCTAssertNil(activeSets?[2].object?["stop"])

        // 2. Saved workout (even when event `at` < set `at`, regardless of ifNewer):
        // limit -> slowed -> clear leaves neither `failure` nor `stop`, and restamps workout `_ts`.
        doc.change(at: 3000) { s in
            _ = WatchLink.apply(["id": .string("s1"), "type": .string("setStop"), "wid": .string("saved-1"), "exId": .string("0025"), "entryIdx": .number(99), "setIdx": .number(0), "stop": .string("limit"), "at": .number(3000)], to: &s, today: "2026-12-18", now: 3000, newId: "n", catalog: catalog)
        }
        let savedAfterLimit = try XCTUnwrap(doc.root["workouts"]?.arrayValue?[0].object)
        let rowAfterLimit = try XCTUnwrap(savedAfterLimit["entries"]?.arrayValue?[0].object?["sets"]?.arrayValue?[0].object)
        XCTAssertEqual(rowAfterLimit["stop"], .string("limit"))
        XCTAssertEqual(rowAfterLimit["failure"], .bool(true))
        XCTAssertGreaterThan(savedAfterLimit["_ts"]?.num ?? 0, 1000)

        doc.change(at: 4000) { s in
            _ = WatchLink.apply(["id": .string("s2"), "type": .string("setStop"), "wid": .string("saved-1"), "exId": .string("0025"), "entryIdx": .number(0), "setIdx": .number(0), "stop": .string("slowed"), "at": .number(4000)], to: &s, today: "2026-12-18", now: 4000, newId: "n", catalog: catalog)
        }
        let rowAfterSlowed = try XCTUnwrap(doc.root["workouts"]?.arrayValue?[0].object?["entries"]?.arrayValue?[0].object?["sets"]?.arrayValue?[0].object)
        XCTAssertEqual(rowAfterSlowed["stop"], .string("slowed"))
        XCTAssertFalse(rowAfterSlowed.keys.contains("failure"))

        doc.change(at: 5000) { s in
            _ = WatchLink.apply(["id": .string("s3"), "type": .string("setStop"), "wid": .string("saved-1"), "exId": .string("0025"), "entryIdx": .number(0), "setIdx": .number(0), "stop": .string(""), "at": .number(5000)], to: &s, today: "2026-12-18", now: 5000, newId: "n", catalog: catalog)
        }
        let savedFinal = try XCTUnwrap(doc.root["workouts"]?.arrayValue?[0].object)
        let rowFinal = try XCTUnwrap(savedFinal["entries"]?.arrayValue?[0].object?["sets"]?.arrayValue?[0].object)
        XCTAssertFalse(rowFinal.keys.contains("stop"))
        XCTAssertFalse(rowFinal.keys.contains("failure"))
        XCTAssertGreaterThanOrEqual(savedFinal["_ts"]?.num ?? 0, 5000)
    }

    func testSideSetStopAggregationAndAddSetStrip() {
        let rawSide: [String: JSONValue] = [
            "w": .number(20), "r": .number(16), "done": .bool(true), "stop": .string("slowed"),
            "sides": .object([
                "L": .object(["w": .number(20), "r": .number(8), "done": .bool(true), "stop": .string("easy")]),
                "R": .object(["w": .number(20), "r": .number(8), "done": .bool(true), "stop": .string("pain")]),
            ]),
        ]
        let synced = Session.syncSides(rawSide)
        XCTAssertEqual(synced.object?["stop"], .string("pain"))

        // Whole-set stop preserved when sides carry no stop
        let wholeSide: [String: JSONValue] = [
            "w": .number(20), "r": .number(16), "done": .bool(true), "stop": .string("slowed"),
            "sides": .object([
                "L": .object(["w": .number(20), "r": .number(8), "done": .bool(true)]),
                "R": .object(["w": .number(20), "r": .number(8), "done": .bool(true)]),
            ]),
        ]
        XCTAssertEqual(Session.syncSides(wholeSide).object?["stop"], .string("slowed"))

        // makeSideSet clears stop
        let made = Session.makeSideSet(["w": .number(20), "r": .number(16), "stop": .string("limit")])
        XCTAssertNil(made.object?["stop"])

        // addSet strips stop
        let added = SetEdit.addSet([.object(["w": .number(60), "r": .number(8), "done": .bool(true), "stop": .string("slowed")])])
        XCTAssertEqual(added.count, 2)
        XCTAssertNil(added[1].object?["stop"])
    }

    func testSnapshotForwardsStopModeAndStaysWithin48KBBudget() throws {
        let ids = Array(catalog.all.filter { !$0.isHold && !$0.isCardio }.prefix(30).map(\.id))
        let entries: [JSONValue] = ids.prefix(10).map { id in
            .object([
                "id": .string(id),
                "note": .string(String(repeating: "n", count: 160)),
                "sets": .array((0..<5).map { _ in
                    .object(["w": .number(60), "r": .number(10), "done": .bool(true), "stop": .string("slowed"), "at": .number(1_700_000_000_000)])
                }),
            ])
        }
        let state: [String: JSONValue] = [
            "unit": .string("kg"),
            "favEx": .array(ids.map(JSONValue.string)),
            "workouts": .array([]),
            "active": .object([
                "id": .string("w-budget"),
                "name": .string("Full Body"),
                "cur": .number(0),
                "start": .number(Day.noon("2026-12-18")),
                "entries": .array(entries),
            ]),
        ]
        let snap = WatchLink.snapshot(state, today: "2026-12-18", restEndsAt: nil, health: true, catalog: catalog)
        XCTAssertEqual(snap["settings"]?.object?["effort"], .string("stop"))
        let firstSet = snap["active"]?.object?["entries"]?.arrayValue?[0].object?["sets"]?.arrayValue?[0].object
        XCTAssertEqual(firstSet?["stop"], .string("slowed"))

        let bytes = try JSONEncoder().encode(JSONValue.object(snap)).count
        XCTAssertLessThanOrEqual(bytes, 49_152, "Worst-case Watch snapshot with stop tags must stay <= 48 KB")
    }
}
