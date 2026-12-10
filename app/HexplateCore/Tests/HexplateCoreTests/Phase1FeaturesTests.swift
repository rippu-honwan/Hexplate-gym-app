import XCTest
@testable import HexplateCore

final class Phase1FeaturesTests: XCTestCase {
    typealias Object = [String: JSONValue]

    private let catalog = ExerciseCatalog.builtIn
    private let benchId = "0025"       // barbell bench press (compound, barbell)
    private let dbBenchId = "0289"     // dumbbell bench press (compound, dumbbell)
    private let curlId = "0294"        // dumbbell biceps curl (isolation, dumbbell)
    private let squatId = "0043"       // barbell full squat (compound, barbell)
    private let pulldownId = "0007"    // alternate lateral pulldown (cable/machine)

    // MARK: - F1: Per-exercise kg/lb (exUnit)

    func testExerciseUnitReaderShapesAndNonResurrectionMerge() throws {
        var s: Object = [
            "unit": .string("kg"),
            "exUnit": .object([
                "a": .string("lb"),
                "b": .object(["u": .string("lb"), "_ts": .number(100)]),
                "c": .object(["unit": .string("lb"), "_ts": .number(100)]),
                "d": .object(["v": .string("lb"), "_ts": .number(100)]),
                "e": .object(["u": .string(""), "_ts": .number(100)]),
            ]),
        ]
        XCTAssertEqual(Session.pinnedExerciseUnit(s, "a"), "lb")
        XCTAssertEqual(Session.pinnedExerciseUnit(s, "b"), "lb")
        XCTAssertEqual(Session.pinnedExerciseUnit(s, "c"), "lb")
        XCTAssertEqual(Session.pinnedExerciseUnit(s, "d"), "lb")
        XCTAssertNil(Session.pinnedExerciseUnit(s, "e"))
        XCTAssertEqual(Session.exerciseUnit(s, "e"), "kg")
        XCTAssertEqual(Session.exerciseUnit(s, "missing"), "kg")

        // Writer uses canonical {"u": ..., "_ts": ...} and clearing writes {"u": "", "_ts": ...}
        Session.setExerciseUnit(&s, benchId, unit: "lb", now: 1_000)
        XCTAssertEqual(s["exUnit"]?.object?[benchId]?.object?["u"], .string("lb"))
        XCTAssertEqual(s["exUnit"]?.object?[benchId]?.object?["_ts"], .number(1_000))

        // Peer still has the old lb pin at t=1000; local clears pin at t=2000 -> must NOT resurrect.
        let peer: Object = [
            "unit": .string("kg"),
            "_ts": .number(1_000),
            "workouts": .array([]),
            "exUnit": .object([benchId: .object(["u": .string("lb"), "_ts": .number(1_000)])]),
        ]
        var local: Object = peer
        Session.setExerciseUnit(&local, benchId, unit: nil, now: 2_000)
        local["_ts"] = .number(2_000)
        let merged = try HexMerge.merge(local, peer)
        XCTAssertNil(Session.pinnedExerciseUnit(merged, benchId))
        XCTAssertEqual(merged["exUnit"]?.object?[benchId]?.object?["u"], .string(""))
    }

    func testLegacyExUnitPinSurvivesGlobalUnitSwitchInHexSyncParts() {
        let localKg: Object = [
            "unit": .string("kg"),
            "unitSet": .object(["at": .number(100), "convert": .bool(true)]),
            "exUnit": .object([benchId: .object(["u": .string("lb"), "_ts": .number(50)])]),
            "exWeights": .object([benchId: .object(["w": .number(45.3592), "d": .string("2026-12-01")])]),
            "workouts": .array([
                .object([
                    "id": .string("w1"),
                    "d": .string("2026-12-01"),
                    "entries": .array([
                        .object([
                            "id": .string(benchId),
                            "sets": .array([.object(["w": .number(45.3592), "r": .number(8), "done": .bool(true)])]),
                        ]),
                    ]),
                ]),
            ]),
        ]
        let leadLb: Object = [
            "unit": .string("lb"),
            "unitSet": .object(["at": .number(200), "convert": .bool(true)]),
        ]
        let converted = HexSyncEngine.inUnit(of: leadLb, localKg)
        let convertedW = converted["workouts"]?.arrayValue?[0].object?["entries"]?.arrayValue?[0].object?["sets"]?.arrayValue?[0].object?["w"]?.numberValue
        // Exact conversion (pinned to lb): 45.3592 / 0.45359237 = 99.9999 -> 100.0 (not grid-distorted)
        XCTAssertEqual(convertedW ?? -1, 100.0, accuracy: 0.001)
    }

    func testPinnedLbProgressionRunsOnLbGridWithoutRound1Drift() {
        let stored100Lb = Session.weightToStored(100, displayUnit: "lb", storedUnit: "kg")
        XCTAssertEqual(stored100Lb, 45.3592, accuracy: 0.0001)
        XCTAssertEqual(Session.weightToDisplay(stored100Lb, storedUnit: "kg", displayUnit: "lb"), 100.0, accuracy: 0.001)

        let routine: Object = [
            "id": .string("r1"),
            "name": .string("Push"),
            "ex": .array([
                .object(["id": .string(benchId), "sets": .number(3), "reps": .number(8), "prog": .string("linear")]),
            ]),
        ]
        let state: Object = [
            "unit": .string("kg"),
            "exUnit": .object([benchId: .object(["u": .string("lb"), "_ts": .number(100)])]),
            "routines": .array([.object(routine)]),
            "workouts": .array([
                .object([
                    "id": .string("w1"),
                    "d": .string("2026-12-01"),
                    "routineId": .string("r1"),
                    "entries": .array([
                        .object([
                            "id": .string(benchId),
                            "rid": .string("r1"),
                            "target": .object(["sets": .number(3), "reps": .number(8)]),
                            "planned": .object(["sets": .number(3), "reps": .number(8)]),
                            "sets": .array([
                                .object(["w": .number(stored100Lb), "r": .number(8), "done": .bool(true)]),
                                .object(["w": .number(stored100Lb), "r": .number(8), "done": .bool(true)]),
                                .object(["w": .number(stored100Lb), "r": .number(8), "done": .bool(true)]),
                            ]),
                        ]),
                    ]),
                ]),
            ]),
        ]
        let cfg = routine["ex"]!.arrayValue![0].object!
        let plan = Session.nextPrescription(state, cfg, routine, catalog)
        XCTAssertEqual(plan["kind"], .string("up"))
        let nextStored = plan["weight"]?.numberValue ?? 0
        // +5 lb default upper-body increment in lb -> 105 lb -> 47.6272 kg stored
        XCTAssertEqual(Session.weightToDisplay(nextStored, storedUnit: "kg", displayUnit: "lb"), 105.0, accuracy: 0.01)
        XCTAssertEqual(nextStored, 47.6272, accuracy: 0.0001)
        let whyArgs = plan["why"]?.arrayValue ?? []
        XCTAssertEqual(whyArgs[safe: 1]?.numberValue, 5)
        XCTAssertEqual(whyArgs[safe: 2]?.stringValue, "lb")

        // Drop set on pinned lb stays on 5 lb grid (100 lb * 0.8 = 80 lb)
        let dropRow = Session.addingDrop(.object(["w": .number(stored100Lb), "r": .number(8)]), step: 5, storedUnit: "kg", displayUnit: "lb")
        let dropW = dropRow.object?["drops"]?.arrayValue?[0].object?["w"]?.numberValue ?? 0
        XCTAssertEqual(Session.weightToDisplay(dropW, storedUnit: "kg", displayUnit: "lb"), 80.0, accuracy: 0.01)
    }

    func testPinnedLbBarbellWarmupUses45LbBarAndConvertsBarWeights() {
        let work135LbInKg = Session.weightToStored(135, displayUnit: "lb", storedUnit: "kg")
        let cfg: Object = ["id": .string(benchId), "sets": .number(3), "reps": .number(5), "weight": .number(work135LbInKg)]
        let baseState: Object = [
            "unit": .string("kg"),
            "warmupAuto": .string("compounds"),
            "exUnit": .object([benchId: .object(["u": .string("lb"), "_ts": .number(100)])]),
            "routines": .array([.object(["id": .string("r1"), "name": .string("Push"), "ex": .array([.object(cfg)])])]),
            "workouts": .array([]),
        ]
        let entries = Session.entries(baseState, routine: baseState["routines"]!.arrayValue![0].object!, catalog: catalog)
        let sets = entries[0].object?["sets"]?.arrayValue ?? []
        let warmups = sets.filter { Session.isWarmup($0) }
        XCTAssertFalse(warmups.isEmpty)
        let barRow = warmups[0].object!
        XCTAssertEqual(barRow["wb"], .bool(true))
        let barStored = barRow["w"]?.numberValue ?? 0
        // 45 lb barbell = 20.4117 kg stored (NOT 20 kg)
        XCTAssertEqual(barStored, 20.4117, accuracy: 0.0001)
        XCTAssertEqual(Session.weightToDisplay(barStored, storedUnit: "kg", displayUnit: "lb"), 45.0, accuracy: 0.01)

        // barWeights[id] is stored in globalUnit (kg) and must convert to exUnit (lb)
        var customBarState = baseState
        customBarState["barWeights"] = .object([benchId: .number(15.0)]) // 15 kg = 33.07 lb
        let floorLb = Session.barFloor(customBarState, benchId, catalog, inUnit: "lb")
        XCTAssertEqual(floorLb, 33.07, accuracy: 0.02)
    }

    // MARK: - F3: Swap keeping/moving logged sets + Watch was routing

    func testMoveSwapCompatibilityChecksLoadSemantics() {
        let barbellEntry: Object = [
            "id": .string(benchId),
            "target": .object(["id": .string(benchId), "mode": .string("reps")]),
            "sets": .array([.object(["w": .number(60), "r": .number(8), "done": .bool(true)])]),
        ]
        let dbEntry: Object = [
            "id": .string(dbBenchId),
            "target": .object(["id": .string(dbBenchId), "mode": .string("reps")]),
            "sets": .array([.object(["w": .number(25), "r": .number(8), "done": .bool(false)])]),
        ]
        // Barbell vs dumbbell with dbLoad: "each" in state map -> incompatibleLoadKind
        let stateWithEach: Object = [
            "unit": .string("kg"),
            "dbLoad": .object([dbBenchId: .object(["mode": .string("each"), "_ts": .number(100)])]),
        ]
        XCTAssertEqual(
            ActiveEdit.moveSwapCompatibility(current: barbellEntry, replacement: dbEntry, state: stateWithEach, catalog: catalog),
            .incompatibleLoadKind
        )

        // Same load kind + differing exUnit -> compatible
        let stateWithUnitPin: Object = [
            "unit": .string("kg"),
            "exUnit": .object([squatId: .object(["u": .string("lb"), "_ts": .number(100)])]),
        ]
        let squatEntry: Object = [
            "id": .string(squatId),
            "target": .object(["id": .string(squatId), "mode": .string("reps")]),
            "sets": .array([]),
        ]
        XCTAssertEqual(
            ActiveEdit.moveSwapCompatibility(current: barbellEntry, replacement: squatEntry, state: stateWithUnitPin, catalog: catalog),
            .compatible
        )

        // Reps vs time -> incompatibleMode
        let timeEntry: Object = [
            "id": .string("0464"),
            "target": .object(["id": .string("0464"), "mode": .string("time"), "sec": .number(45)]),
            "sets": .array([]),
        ]
        XCTAssertEqual(
            ActiveEdit.moveSwapCompatibility(current: barbellEntry, replacement: timeEntry, state: [:], catalog: catalog),
            .incompatibleMode
        )
    }

    func testMoveSwapPreservesSetsAndRoutesWatchEventsViaWas() {
        var active: Object = [
            "id": .string("w-live"),
            "d": .string("2026-12-10"),
            "start": .number(1_000),
            "cur": .number(0),
            "entries": .array([
                .object([
                    "id": .string(benchId),
                    "sg": .string("sg-0-1"),
                    "target": .object(["id": .string(benchId), "sets": .number(3), "reps": .number(8)]),
                    "sets": .array([
                        .object(["w": .number(60), "r": .number(8), "done": .bool(true), "at": .number(2_000)]),
                        .object(["w": .number(60), "r": .number(8), "done": .bool(false)]),
                    ]),
                ]),
            ]),
        ]
        let replacement: Object = [
            "id": .string(dbBenchId),
            "target": .object(["id": .string(dbBenchId), "sets": .number(3), "reps": .number(10)]),
            "sets": .array([.object(["w": .number(20), "r": .number(10), "done": .bool(false)])]),
        ]
        ActiveEdit.swap(&active, 0, with: replacement, moveLoggedSets: true)

        let moved = active["entries"]!.arrayValue![0].object!
        XCTAssertEqual(moved["id"], .string(dbBenchId))
        XCTAssertEqual(moved["sg"], .string("sg-0-1"))
        XCTAssertEqual(moved["was"]?.arrayValue, [.string(benchId)])
        XCTAssertEqual(moved["sets"]?.arrayValue?.count, 2)
        XCTAssertEqual(moved["sets"]?.arrayValue?[0].object?["w"], .number(60))

        // Active Watch setDone for OLD exId (benchId) lands on moved entry!
        var state: Object = ["unit": .string("kg"), "active": .object(active), "workouts": .array([])]
        let doneEv: Object = [
            "type": .string("setDone"),
            "wid": .string("w-live"),
            "exId": .string(benchId),
            "entryIdx": .number(0),
            "setIdx": .number(1),
            "w": .number(62.5),
            "r": .number(9),
            "at": .number(3_000),
        ]
        let eff = WatchLink.apply(doneEv, to: &state, today: "2026-12-10", now: 3_000, newId: "x", catalog: catalog)
        XCTAssertEqual(eff, .tick(entryIdx: 0, at: 3_000))
        let set1 = state["active"]?.object?["entries"]?.arrayValue?[0].object?["sets"]?.arrayValue?[1].object
        XCTAssertEqual(set1?["done"], .bool(true))
        XCTAssertEqual(set1?["w"], .number(62.5))

        // Finish workout -> completedWorkout preserves `was`; late Watch setHr still lands on saved workout!
        let finished = Session.completedWorkout(state["active"]!.object!, end: 4_000, prs: [], catalog: catalog)
        XCTAssertEqual(finished["entries"]?.arrayValue?[0].object?["was"]?.arrayValue, [.string(benchId)])
        state["active"] = nil
        state["workouts"] = .array([.object(finished)])
        let hrEv: Object = [
            "type": .string("setHr"),
            "wid": .string("w-live"),
            "exId": .string(benchId),
            "entryIdx": .number(0),
            "setIdx": .number(1),
            "hr": .object(["avg": .number(132), "max": .number(148)]),
        ]
        _ = WatchLink.apply(hrEv, to: &state, today: "2026-12-10", now: 5_000, newId: "x", catalog: catalog)
        let savedSet1 = state["workouts"]?.arrayValue?[0].object?["entries"]?.arrayValue?[0].object?["sets"]?.arrayValue?[1].object
        XCTAssertEqual(savedSet1?["hr"]?.object?["avg"], .number(132))
    }

    // MARK: - F2: Post-workout routine diff & selective apply

    func testDiffActiveRoutineHandlesCloneSkipProgrammeAndSelectiveApply() throws {
        let routine: Object = [
            "id": .string("r1"),
            "name": .string("Upper"),
            "ex": .array([
                .object(["id": .string(benchId), "sets": .number(3), "reps": .number(8), "note": .string("arch"), "prog": .string("double"), "restSec": .number(120)]),
                .object(["id": .string(pulldownId), "sets": .number(3), "reps": .number(10)]),
                .object(["id": .string(curlId), "sets": .number(3), "reps": .number(12)]),
            ]),
        ]
        let clone: Object = [
            "id": .string("ai-c1"),
            "name": .string("Upper"),
            "aiClone": .bool(true),
            "cloneOf": .string("r1"),
            "ephemeralDate": .string("2026-12-10"),
            "ex": .array([.object(["id": .string(benchId), "sets": .number(2), "reps": .number(8)])]),
        ]
        var state: Object = [
            "unit": .string("kg"),
            "routines": .array([.object(routine), .object(clone)]),
            "workouts": .array([]),
        ]

        // 1. Clone-driven session stamps clonedFrom and suppresses diff.
        var cloneActive = Session.begin(state, routineIds: ["ai-c1"], bodyweight: nil, id: "wc", now: 1_000, day: "2026-12-10", catalog: catalog)
        XCTAssertEqual(cloneActive["clonedFrom"], .string("ai-c1"))
        var ce = cloneActive["entries"]!.arrayValue![0].object!
        ce["sets"] = .array([.object(["w": .number(60), "r": .number(8), "done": .bool(true)])])
        cloneActive["entries"] = .array([.object(ce)])
        XCTAssertNil(RoutineOps.diffActiveRoutine(state, active: cloneActive, catalog: catalog))

        // 2. Normal session: unchanged / skipped sets (tired day: 2 of 3 done) / skipped exercise -> NO diff!
        var active = Session.begin(state, routineIds: ["r1"], bodyweight: nil, id: "w1", now: 1_000, day: "2026-12-10", catalog: catalog)
        var entries = active["entries"]!.arrayValue!.compactMap(\.object)
        // Mark 2 of 3 bench sets done, 0 pulldown sets done (skipped), 3 curl sets done
        var bSets = entries[0]["sets"]!.arrayValue!
        bSets[0] = Session.settingDone(bSets[0], true, at: 1_100)
        bSets[1] = Session.settingDone(bSets[1], true, at: 1_200)
        entries[0]["sets"] = .array(bSets)
        active["entries"] = .array(entries.map(JSONValue.object))
        XCTAssertNil(RoutineOps.diffActiveRoutine(state, active: active, catalog: catalog))

        // 3. Mixed rid entry suppresses diff.
        var mixed = active
        var mixedEntries = entries
        mixedEntries[1]["rid"] = .string("r2")
        mixed["entries"] = .array(mixedEntries.map(JSONValue.object))
        XCTAssertNil(RoutineOps.diffActiveRoutine(state, active: mixed, catalog: catalog))

        // 4. Add a 4th set to bench, delete pulldown, add squat with 1 done set -> produces 3 clean diffs.
        var editedEntries = entries
        editedEntries[0]["sets"] = .array(bSets + [.object(["w": .number(60), "r": .number(8), "done": .bool(true)])])
        editedEntries.remove(at: 1) // deleted pulldown
        editedEntries.append([
            "id": .string(squatId),
            "rid": .string("r1"),
            "target": .object(["id": .string(squatId), "sets": .number(2), "reps": .number(5)]),
            "sets": .array([
                .object(["w": .number(100), "r": .number(5), "done": .bool(true)]),
                .object(["w": .number(100), "r": .number(5), "done": .bool(true)]),
            ]),
        ])
        active["entries"] = .array(editedEntries.map(JSONValue.object))

        let diff = try XCTUnwrap(RoutineOps.diffActiveRoutine(state, active: active, catalog: catalog))
        XCTAssertEqual(diff.routineId, "r1")
        XCTAssertTrue(diff.items.contains { $0.kind == .setsChanged && $0.exerciseId == benchId && $0.oldSets == 3 && $0.newSets == 4 })
        XCTAssertTrue(diff.items.contains { $0.kind == .removedExercise && $0.exerciseId == pulldownId })
        XCTAssertTrue(diff.items.contains { $0.kind == .addedExercise && $0.exerciseId == squatId && $0.newSets == 2 })

        // Selective apply: apply setsChanged + addedExercise, skip removedExercise -> pulldown stays & bench preserves note/prog/restSec!
        let selected = Set(diff.items.filter { $0.kind != .removedExercise }.map(\.id))
        RoutineOps.applyActiveDiff(&state, diff: diff, active: active, selectedIds: selected, catalog: catalog)
        let updatedEx = state["routines"]!.arrayValue![0].object!["ex"]!.arrayValue!.compactMap(\.object)
        XCTAssertEqual(updatedEx.count, 4)
        XCTAssertEqual(updatedEx[0]["sets"], .number(4))
        XCTAssertEqual(updatedEx[0]["note"], .string("arch"))
        XCTAssertEqual(updatedEx[0]["prog"], .string("double"))
        XCTAssertEqual(updatedEx[0]["restSec"], .number(120))
        XCTAssertEqual(updatedEx[1]["id"], .string(pulldownId))
        XCTAssertEqual(updatedEx[3]["id"], .string(squatId))
        XCTAssertEqual(updatedEx[3]["sets"], .number(2))
    }

    func testDiffActiveRoutinePairsDuplicateSlotsByOccurrenceAndSkipsProgramme() {
        let routine: Object = [
            "id": .string("r1"),
            "name": .string("Dup"),
            "ex": .array([
                .object(["id": .string(benchId), "sets": .number(3), "reps": .number(5)]),
                .object(["id": .string(benchId), "sets": .number(3), "reps": .number(10)]),
            ]),
        ]
        let state: Object = ["unit": .string("kg"), "routines": .array([.object(routine)]), "workouts": .array([])]
        let active: Object = [
            "id": .string("w1"),
            "routineIds": .array([.string("r1")]),
            "entries": .array([
                .object([
                    "id": .string(benchId),
                    "rid": .string("r1"),
                    "plan": .object(["kind": .string("programme")]),
                    "target": .object(["sets": .number(3), "reps": .number(5)]),
                    "sets": .array([
                        .object(["w": .number(80), "r": .number(5), "done": .bool(true)]),
                        .object(["w": .number(80), "r": .number(5), "done": .bool(true)]),
                        .object(["w": .number(80), "r": .number(5), "done": .bool(true)]),
                        .object(["w": .number(80), "r": .number(5), "done": .bool(true)]),
                    ]),
                ]),
                .object([
                    "id": .string(benchId),
                    "rid": .string("r1"),
                    "plan": .object(["kind": .string("hold")]),
                    "target": .object(["sets": .number(3), "reps": .number(10)]),
                    "sets": .array([
                        .object(["w": .number(60), "r": .number(10), "done": .bool(true)]),
                        .object(["w": .number(60), "r": .number(10), "done": .bool(true)]),
                        .object(["w": .number(60), "r": .number(10), "done": .bool(true)]),
                        .object(["w": .number(60), "r": .number(10), "done": .bool(true)]),
                    ]),
                ]),
            ]),
        ]
        let diff = try? XCTUnwrap(RoutineOps.diffActiveRoutine(state, active: active, catalog: catalog))
        // Slot 0 is programme-driven -> skipped; Slot 1 is second occurrence -> setsChanged at slotIndex 1!
        XCTAssertEqual(diff?.items.count, 1)
        XCTAssertEqual(diff?.items.first?.slotIndex, 1)
        XCTAssertEqual(diff?.items.first?.kind, .setsChanged)
    }

    func testDiffActiveRoutineNeverProposesLoweringRepsOnMissedRepDayAndClearsReplacedWeight() throws {
        // Blocking Issue #1: linear slot reps: 5, user completes 4/4/4 -> must NOT emit repsChanged!
        let routine: Object = [
            "id": .string("r1"),
            "name": .string("Strength"),
            "ex": .array([
                .object(["id": .string(benchId), "sets": .number(3), "reps": .number(5), "weight": .number(80), "inc": .number(2.5), "prog": .string("linear")]),
            ]),
        ]
        var state: Object = ["unit": .string("kg"), "routines": .array([.object(routine)]), "workouts": .array([])]
        let missedActive: Object = [
            "id": .string("w1"),
            "routineIds": .array([.string("r1")]),
            "entries": .array([
                .object([
                    "id": .string(benchId),
                    "rid": .string("r1"),
                    "plan": .object(["policy": .string("linear"), "kind": .string("hold")]),
                    "target": .object(["sets": .number(3), "reps": .number(5)]),
                    "sets": .array([
                        .object(["w": .number(80), "r": .number(4), "done": .bool(true)]),
                        .object(["w": .number(80), "r": .number(4), "done": .bool(true)]),
                        .object(["w": .number(80), "r": .number(4), "done": .bool(true)]),
                    ]),
                ]),
            ]),
        ]
        XCTAssertNil(RoutineOps.diffActiveRoutine(state, active: missedActive, catalog: catalog))

        // Replacing same-mode exercise clears stale weight/inc/dbLoad from old barbell slot.
        let replacedActive: Object = [
            "id": .string("w2"),
            "routineIds": .array([.string("r1")]),
            "entries": .array([
                .object([
                    "id": .string(dbBenchId),
                    "rid": .string("r1"),
                    "was": .array([.string(benchId)]),
                    "target": .object(["sets": .number(3), "reps": .number(8)]),
                    "sets": .array([
                        .object(["w": .number(25), "r": .number(8), "done": .bool(true)]),
                    ]),
                ]),
            ]),
        ]
        let repDiff = try XCTUnwrap(RoutineOps.diffActiveRoutine(state, active: replacedActive, catalog: catalog))
        XCTAssertTrue(repDiff.items.contains { $0.kind == .replacedExercise && $0.oldExerciseId == benchId && $0.exerciseId == dbBenchId })
        RoutineOps.applyActiveDiff(&state, diff: repDiff, active: replacedActive, selectedIds: Set(repDiff.items.map(\.id)), catalog: catalog)
        let updatedSlot = state["routines"]!.arrayValue![0].object!["ex"]!.arrayValue![0].object!
        XCTAssertEqual(updatedSlot["id"], .string(dbBenchId))
        XCTAssertNil(updatedSlot["weight"])
        XCTAssertNil(updatedSlot["inc"])
        XCTAssertNil(updatedSlot["dbLoad"])
    }

    // MARK: - F5a: Triple progression (including startFrom == "last" row trimming)

    func testTripleProgressionFullCycleAndStartFromLastTrim() {
        let cfg: Object = [
            "id": .string(curlId),
            "sets": .number(3),
            "setsMax": .number(5),
            "repsMin": .number(8),
            "reps": .number(10),
            "prog": .string("triple"),
        ]
        let routine: Object = ["id": .string("r1"), "name": .string("Arms"), "ex": .array([.object(cfg)])]
        let planned = Session.plannedOf(cfg, catalog)

        func workout(id: String, day: String, weight: Double, sets: Int, reps: Double, targetSets: Int, targetReps: Double) -> JSONValue {
            let rows = (0..<sets).map { _ in JSONValue.object(["w": .number(weight), "r": .number(reps), "done": .bool(true)]) }
            return .object([
                "id": .string(id),
                "d": .string(day),
                "routineId": .string("r1"),
                "entries": .array([
                    .object([
                        "id": .string(curlId),
                        "rid": .string("r1"),
                        "target": .object(["sets": .number(Double(targetSets)), "reps": .number(targetReps), "repsMin": .number(8)]),
                        "planned": .object(planned),
                        "sets": .array(rows),
                    ]),
                ]),
            ])
        }

        // Step 1: 3x8 done -> climb reps to 9 at 3 sets
        var state: Object = [
            "unit": .string("kg"),
            "startFrom": .string("last"),
            "routines": .array([.object(routine)]),
            "workouts": .array([workout(id: "w1", day: "2026-12-01", weight: 10, sets: 3, reps: 8, targetSets: 3, targetReps: 10)]),
        ]
        let p1 = Session.nextPrescription(state, cfg, routine, catalog)
        XCTAssertEqual(p1["kind"], .string("hold"))
        XCTAssertEqual(p1["sets"], .number(3))
        XCTAssertEqual(p1["reps"], .number(9))

        // Step 2: 3x10 hit -> add a set (4 sets, back to 8 reps)
        state["workouts"] = .array([workout(id: "w2", day: "2026-12-03", weight: 10, sets: 3, reps: 10, targetSets: 3, targetReps: 10)])
        let p2 = Session.nextPrescription(state, cfg, routine, catalog)
        XCTAssertEqual(p2["kind"], .string("up"))
        XCTAssertEqual(p2["weight"], .number(10))
        XCTAssertEqual(p2["sets"], .number(4))
        XCTAssertEqual(p2["reps"], .number(8))
        let e2 = Session.entries(state, routine: routine, catalog: catalog)[0].object!
        XCTAssertEqual(e2["sets"]?.arrayValue?.count, 4)
        XCTAssertEqual(e2["target"]?.object?["sets"], .number(4))

        // Step 3: 4x10 hit -> 5 sets, back to 8 reps
        state["workouts"] = .array([workout(id: "w3", day: "2026-12-05", weight: 10, sets: 4, reps: 10, targetSets: 4, targetReps: 10)])
        let p3 = Session.nextPrescription(state, cfg, routine, catalog)
        XCTAssertEqual(p3["kind"], .string("up"))
        XCTAssertEqual(p3["sets"], .number(5))
        XCTAssertEqual(p3["reps"], .number(8))

        // Step 4: 5x10 hit -> weight up (+2.5 kg = 12.5 kg), reset to 3 sets of 8!
        // With startFrom == "last", Session.entries MUST trim surplus undone rows down to 3!
        state["workouts"] = .array([workout(id: "w4", day: "2026-12-07", weight: 10, sets: 5, reps: 10, targetSets: 5, targetReps: 10)])
        let p4 = Session.nextPrescription(state, cfg, routine, catalog)
        XCTAssertEqual(p4["kind"], .string("up"))
        XCTAssertEqual(p4["weight"], .number(12.5))
        XCTAssertEqual(p4["sets"], .number(3))
        XCTAssertEqual(p4["reps"], .number(8))
        let e4 = Session.entries(state, routine: routine, catalog: catalog)[0].object!
        XCTAssertEqual(e4["sets"]?.arrayValue?.count, 3)
        XCTAssertEqual(e4["target"]?.object?["sets"], .number(3))
    }

    // MARK: - F5b: Custom warm-up ramp (compound >= 30 kg only)

    func testCustomWarmupRampAppliesOnlyToCompoundTierAndValidatesInput() {
        var state: Object = [
            "unit": .string("kg"),
            "warmupAuto": .string("all"),
            "workouts": .array([]),
        ]
        // Invalid/out-of-bounds synced values are sanitized in reader.
        state["warmupRamp"] = .array([
            .object(["bar": .bool(true), "reps": .number(50)]),
            .object(["bar": .bool(false), "pct": .number(5), "reps": .number(5)]),
            .object(["bar": .bool(false), "pct": .number(120), "reps": .number(2)]),
        ])
        let sanitized = Session.warmupRamp(state)
        XCTAssertEqual(sanitized, [
            Session.WarmupStep(bar: true, pct: 0, reps: 20),
            Session.WarmupStep(bar: false, pct: 20, reps: 5),
            Session.WarmupStep(bar: false, pct: 95, reps: 2),
        ])

        Session.setWarmupRamp(&state, [
            Session.WarmupStep(bar: true, pct: 0, reps: 10),
            Session.WarmupStep(bar: false, pct: 50, reps: 5),
            Session.WarmupStep(bar: false, pct: 75, reps: 3),
            Session.WarmupStep(bar: false, pct: 90, reps: 1),
        ])

        // Heavy barbell compound (100 kg) -> uses custom 4-step ramp (20, 50, 75, 90)
        let benchRoutine: Object = ["id": .string("r1"), "name": .string("Push"), "ex": .array([
            .object(["id": .string(benchId), "sets": .number(3), "reps": .number(5), "weight": .number(100)]),
        ])]
        let benchWarmups = Session.entries(state, routine: benchRoutine, catalog: catalog)[0].object!["sets"]!.arrayValue!.filter { Session.isWarmup($0) }
        XCTAssertEqual(benchWarmups.map { $0.object?["w"]?.numberValue ?? -1 }, [20, 50, 75, 90])

        // Dumbbell compound (40 kg, no bar floor) -> skips bar rung cleanly -> [20, 30, 35]
        let dbRoutine: Object = ["id": .string("r2"), "name": .string("DB"), "ex": .array([
            .object(["id": .string(dbBenchId), "sets": .number(3), "reps": .number(8), "weight": .number(40)]),
        ])]
        let dbWarmups = Session.entries(state, routine: dbRoutine, catalog: catalog)[0].object!["sets"]!.arrayValue!.filter { Session.isWarmup($0) }
        XCTAssertEqual(dbWarmups.count, 3)
        XCTAssertTrue(dbWarmups.allSatisfy { $0.object?["wb"] != .bool(true) })

        // Light isolation curl (12 kg) -> keeps built-in adaptive single 50% rung (NOT 3-4 rungs!)
        let curlRoutine: Object = ["id": .string("r3"), "name": .string("Arms"), "ex": .array([
            .object(["id": .string(curlId), "sets": .number(3), "reps": .number(12), "weight": .number(12)]),
        ])]
        let curlWarmups = Session.entries(state, routine: curlRoutine, catalog: catalog)[0].object!["sets"]!.arrayValue!.filter { Session.isWarmup($0) }
        XCTAssertEqual(curlWarmups.count, 1)
    }

    func testWarmupRampAndRestWeeksSurviveHexMergeWholeKeyLWW() throws {
        var local: Object = ["unit": .string("kg"), "_ts": .number(2_000), "workouts": .array([])]
        Session.setWarmupRamp(&local, [Session.WarmupStep(bar: false, pct: 60, reps: 4)])
        WidgetData.setRestWeek(&local, for: "2026-12-07", reason: "recovery")
        local["edited"] = .object(["warmupRamp": .number(2_000), "restWeeks": .number(2_000)])

        let server: Object = ["unit": .string("kg"), "_ts": .number(1_000), "workouts": .array([])]
        let merged = try HexMerge.merge(local, server)
        XCTAssertEqual(Session.warmupRamp(merged), [Session.WarmupStep(bar: false, pct: 60, reps: 4)])
        XCTAssertEqual(WidgetData.restWeekReason(merged, for: "2026-12-09"), "recovery")
    }

    // MARK: - F12: Rest-aware streak (weekStart normalization & no-freeze consumption)

    func testRestWeekPreservesStreakWithoutConsumingFreezeAndNormalizesWeekStart() {
        // 4 consecutive trained weeks (earns 1 freeze), then 1 missed week marked as restWeeks,
        // then 1 trained week -> streak = 5, freezes STILL = 1 (not consumed!), protected has missed week.
        var state: Object = [
            "weekStart": .number(1), // Monday
            "workouts": .array([
                .object(["id": .string("w1"), "d": .string("2026-11-02")]),
                .object(["id": .string("w2"), "d": .string("2026-11-09")]),
                .object(["id": .string("w3"), "d": .string("2026-11-16")]),
                .object(["id": .string("w4"), "d": .string("2026-11-23")]),
                // Missed week: Mon 2026-11-30 .. Sun 2026-12-06
                .object(["id": .string("w5"), "d": .string("2026-12-07")]),
            ]),
            // Stored using a mid-week date (Wednesday 2026-12-02) to verify normalization across weekStart
            "restWeeks": .object(["2026-12-02": .string("sick")]),
        ]
        let stMon = WidgetData.streak(state, today: "2026-12-10")
        XCTAssertEqual(stMon.current, 5)
        XCTAssertEqual(stMon.best, 5)
        XCTAssertEqual(stMon.freezes, 1)
        XCTAssertTrue(stMon.frozen.isEmpty)
        XCTAssertEqual(stMon.protected, ["2026-11-30"])

        // Switching weekStart to Sunday (0) normalizes "2026-12-02" to Sunday "2026-11-29" cleanly!
        state["weekStart"] = .number(0)
        let stSun = WidgetData.streak(state, today: "2026-12-10")
        XCTAssertEqual(stSun.current, 5)
        XCTAssertEqual(stSun.freezes, 1)
        XCTAssertEqual(stSun.protected, ["2026-11-29"])
    }
}

private extension Array {
    subscript(safe index: Int) -> Element? { indices.contains(index) ? self[index] : nil }
}
