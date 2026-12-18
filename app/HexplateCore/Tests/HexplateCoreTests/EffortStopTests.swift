import Foundation
import XCTest
@testable import HexplateCore

final class EffortStopTests: XCTestCase {
    private let catalog = ExerciseCatalog.builtIn

    func testEffectiveModeMigrationTable() {
        // Explicit modes preserved
        XCTAssertEqual(EffortStop.effectiveMode(["effort": .string("stop")]), "stop")
        XCTAssertEqual(EffortStop.effectiveMode(["effort": .string("rir")]), "rir")
        XCTAssertEqual(EffortStop.effectiveMode(["effort": .string("rpe")]), "rpe")
        XCTAssertNil(EffortStop.effectiveMode(["effort": .string("none")]))
        // Legacy showRir flag preserved when effort is unset
        XCTAssertEqual(EffortStop.effectiveMode(["showRir": .bool(true)]), "rir")
        XCTAssertEqual(EffortStop.settingsChoice(["showRir": .bool(true)]), "rir")
        // Unset without showRir defaults to new "stop" mode
        XCTAssertEqual(EffortStop.effectiveMode([:]), "stop")
        XCTAssertEqual(EffortStop.settingsChoice([:]), "stop")
        // Effort module off always yields nil
        var off: [String: JSONValue] = ["effort": .string("stop")]
        Modules.set(&off, "effort", false)
        XCTAssertNil(EffortStop.effectiveMode(off))
    }

    func testStopAndFailureSyncRemovesKeysCleanly() {
        var row: [String: JSONValue] = ["w": .number(60), "r": .number(8), "done": .bool(true), "at": .number(1000)]

        EffortStop.apply(.limit, to: &row)
        XCTAssertEqual(row["stop"], .string("limit"))
        XCTAssertEqual(row["failure"], .bool(true))
        XCTAssertNil(row["rir"])

        EffortStop.apply(.slowed, to: &row)
        XCTAssertEqual(row["stop"], .string("slowed"))
        XCTAssertNil(row["failure"])
        XCTAssertFalse(row.keys.contains("failure"))

        EffortStop.apply(.limit, to: &row)
        EffortStop.apply(nil, to: &row)
        XCTAssertFalse(row.keys.contains("stop"))
        XCTAssertFalse(row.keys.contains("failure"))
        XCTAssertEqual(row["at"], .number(1000))

        // SetEdit.setFailure and toggleFailure keep stop consistent
        let rows: [JSONValue] = [.object(["w": .number(60), "r": .number(8), "done": .bool(true)])]
        let failOn = SetEdit.setFailure(rows, 0, on: true)
        XCTAssertEqual(failOn[0].object?["failure"], .bool(true))
        XCTAssertEqual(failOn[0].object?["stop"], .string("limit"))
        let failOff = SetEdit.setFailure(failOn, 0, on: false)
        XCTAssertNil(failOff[0].object?["failure"])
        XCTAssertNil(failOff[0].object?["stop"])

        // toggleFailure updates existing stop when turning on, clears limit stop when turning off
        let slowedRows: [JSONValue] = [.object(["w": .number(60), "r": .number(8), "stop": .string("slowed"), "done": .bool(true)])]
        let toggledOn = SetEdit.toggleFailure(slowedRows, 0)
        XCTAssertEqual(toggledOn[0].object?["failure"], .bool(true))
        XCTAssertEqual(toggledOn[0].object?["stop"], .string("limit"))
        let toggledOff = SetEdit.toggleFailure(toggledOn, 0)
        XCTAssertNil(toggledOff[0].object?["failure"])
        XCTAssertNil(toggledOff[0].object?["stop"])
    }

    func testPainKeepsDoseInRecoveryButExcludedFromBestsAndAutoReg() {
        let now = Day.noon("2026-12-18")
        let workout: [String: JSONValue] = [
            "id": .string("w1"),
            "d": .string("2026-12-18"),
            "start": .number(now - 3_600_000),
            "entries": .array([
                .object([
                    "id": .string("0025"),
                    "sets": .array([
                        .object(["w": .number(100), "r": .number(8), "done": .bool(true), "stop": .string("pain")]),
                        .object(["w": .number(80), "r": .number(8), "done": .bool(true), "stop": .string("slowed")]),
                    ]),
                ]),
            ]),
        ]
        let opts = Recovery.Opts(record: ["unit": .string("kg")], bodyweightKg: 75)
        // Pain set is excluded from sessionBests (so 80x(8+1.5) wins, not 100x8)
        let bests = Recovery.sessionBests(workout, opts, catalog)
        let expected80 = Stats.estimate1RM(80, 9.5)!
        XCTAssertEqual(bests["0025"] ?? 0, expected80, accuracy: 0.01)

        // Pain set still contributes full fatigue dose in sessionEffSets (not deleted!)
        let eff = Recovery.sessionEffSets(workout, [:], opts, catalog)
        XCTAssertGreaterThan(eff["chest"] ?? 0, 1.5)

        // AutoRegulation returns nil on a pain set, .heavier on easy set at ceiling, .lighter on limit with 2 sets left
        let painEntry: [String: JSONValue] = [
            "id": .string("0025"),
            "target": .object(["reps": .number(8), "repsMin": .number(8)]),
            "sets": .array([
                .object(["w": .number(80), "r": .number(4), "done": .bool(true), "stop": .string("pain")]),
                .object(["w": .number(80), "r": .number(8), "done": .bool(false)]),
            ]),
        ]
        XCTAssertNil(AutoRegulation.evaluate(entry: painEntry, state: ["unit": .string("kg")], catalog: catalog))

        let easyEntry: [String: JSONValue] = [
            "id": .string("0025"),
            "target": .object(["reps": .number(8), "repsMin": .number(8)]),
            "sets": .array([
                .object(["w": .number(80), "r": .number(8), "done": .bool(true), "stop": .string("easy")]),
                .object(["w": .number(80), "r": .number(8), "done": .bool(false)]),
            ]),
        ]
        let sugHeavier = AutoRegulation.evaluate(entry: easyEntry, state: ["unit": .string("kg")], catalog: catalog)
        XCTAssertEqual(sugHeavier?.direction, .heavier)
        XCTAssertEqual(sugHeavier?.reason, .lowEffort)

        let limitEntry: [String: JSONValue] = [
            "id": .string("0025"),
            "target": .object(["reps": .number(8), "repsMin": .number(8)]),
            "sets": .array([
                .object(["w": .number(80), "r": .number(8), "done": .bool(true), "stop": .string("limit")]),
                .object(["w": .number(80), "r": .number(8), "done": .bool(false)]),
                .object(["w": .number(80), "r": .number(8), "done": .bool(false)]),
            ]),
        ]
        let sugLighter = AutoRegulation.evaluate(entry: limitEntry, state: ["unit": .string("kg")], catalog: catalog)
        XCTAssertEqual(sugLighter?.direction, .lighter)
        XCTAssertEqual(sugLighter?.reason, .highEffort)
    }

    func testSafeEquipmentAndWeeklyLimitCheckIn() {
        // Mixed equipment with barbell must be rejected (Opus Condition #4)
        XCTAssertFalse(EffortStop.isSafeEquipment(["barbell", "bench"]))
        XCTAssertFalse(EffortStop.isSafeEquipment(["barbell"]))
        XCTAssertFalse(EffortStop.isSafeEquipment(["body weight"]))
        XCTAssertFalse(EffortStop.isSafeEquipment([]))
        XCTAssertTrue(EffortStop.isSafeEquipment(["dumbbell"]))
        XCTAssertTrue(EffortStop.isSafeEquipment(["cable", "leverage machine"]))

        let now = Day.noon("2026-12-18")
        // Exercise 0025 is barbell bench press (unsafe), 0289 is dumbbell bench press (safe)
        let barbellId = catalog.all.first { $0.equipment == "barbell" && !$0.isHold }?.id ?? "0025"
        let dumbbellId = catalog.all.first { $0.equipment == "dumbbell" && !$0.isHold }?.id ?? "0289"
        let state: [String: JSONValue] = [
            "effort": .string("stop"),
            "workouts": .array([]),
            "active": .object([
                "id": .string("a1"),
                "start": .number(now),
                "entries": .array([
                    .object([
                        "id": .string(barbellId),
                        "sets": .array([
                            .object(["w": .number(80), "r": .number(8), "done": .bool(true)]),
                            .object(["w": .number(80), "r": .number(8), "done": .bool(false)]),
                        ]),
                    ]),
                    .object([
                        "id": .string(dumbbellId),
                        "sets": .array([
                            .object(["w": .number(25), "r": .number(10), "done": .bool(true)]),
                            .object(["w": .number(25), "r": .number(10), "done": .bool(false)]),
                        ]),
                    ]),
                ]),
            ]),
        ]
        XCTAssertEqual(EffortStop.weeklyLimitCheckInExerciseId(state, now: now, catalog: catalog), dumbbellId)

        // Suppressed when a Limit set was logged within the last 7 days
        var withRecentLimit = state
        withRecentLimit["workouts"] = .array([
            .object([
                "id": .string("w-prev"),
                "d": .string("2026-12-15"),
                "start": .number(now - 3 * 86_400_000),
                "entries": .array([
                    .object([
                        "id": .string(dumbbellId),
                        "sets": .array([
                            .object(["w": .number(25), "r": .number(10), "done": .bool(true), "stop": .string("limit")]),
                        ]),
                    ]),
                ]),
            ]),
        ])
        XCTAssertNil(EffortStop.weeklyLimitCheckInExerciseId(withRecentLimit, now: now, catalog: catalog))
    }

    func testSetLabelFormatsStopTags() throws {
        let settings = ProfileSettings([:])
        let slowed = try JSONValue.object(["w": .number(60), "r": .number(8), "done": .bool(true), "stop": .string("slowed")]).decoded(as: WorkoutSet.self)
        XCTAssertEqual(SetLabel.text(exerciseId: "0025", set: slowed, target: nil, catalog: catalog, settings: settings), "60×8 · Slowed")
        let pain = try JSONValue.object(["w": .number(60), "r": .number(5), "done": .bool(true), "stop": .string("pain")]).decoded(as: WorkoutSet.self)
        XCTAssertEqual(SetLabel.text(exerciseId: "0025", set: pain, target: nil, catalog: catalog, settings: settings), "60×5 · Pain/Form")
    }

    func testSetEditSetStopClearsStalePerSideStop() {
        let row: JSONValue = .object([
            "done": .bool(true),
            "stop": .string("limit"),
            "failure": .bool(true),
            "sides": .object([
                "L": .object(["w": .number(20), "r": .number(8), "done": .bool(true), "stop": .string("limit")]),
                "R": .object(["w": .number(20), "r": .number(8), "done": .bool(true), "stop": .string("easy")]),
            ]),
        ])
        let updated = SetEdit.setStop([row], 0, .slowed)
        let synced = Session.syncSides(updated[0].object ?? [:]).object ?? [:]
        XCTAssertEqual(synced["stop"], .string("slowed"))
        XCTAssertNil(synced["failure"])
        XCTAssertNil(synced["sides"]?.object?["L"]?.object?["stop"])
        XCTAssertNil(synced["sides"]?.object?["R"]?.object?["stop"])
    }
}
