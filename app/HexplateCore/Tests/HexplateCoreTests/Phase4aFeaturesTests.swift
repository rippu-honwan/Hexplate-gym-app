import Foundation
import Testing
@testable import HexplateCore

@Suite("Phase 4a — Velocity Reps/Hint, Video Overlay, Myo-Reps, Fresh Generator & Bio-Feedback")
struct Phase4aFeaturesTests {

    // MARK: - F8: Velocity Reps Validation & Display-Only Experimental Hint

    @Test("WatchLink validates vel.reps bounds/length, preserves legacy vel, and never mutates logged RIR")
    func watchLinkVelRepsValidationAndNoRirMutation() throws {
        var state: [String: JSONValue] = [
            "unit": .string("kg"),
            "effort": .string("rir"),
            "velRirHint": .bool(true),
            "active": .object([
                "id": .string("w1"),
                "d": .string("2026-12-11"),
                "start": .number(1000),
                "entries": .array([
                    .object([
                        "id": .string("0025"),
                        "sets": .array([
                            .object(["w": .number(80), "r": .number(8), "done": .bool(false)]),
                            .object(["w": .number(80), "r": .number(8), "done": .bool(false)]),
                            .object(["w": .number(80), "r": .number(8), "done": .bool(false)]),
                            .object(["w": .number(80), "r": .number(8), "done": .bool(false)]),
                        ]),
                    ]),
                ]),
            ]),
        ]

        // Snapshot forwards opt-in velRirHint when effort module is on.
        let snapOn = WatchLink.snapshot(state, today: "2026-12-11", restEndsAt: nil, health: true, catalog: .builtIn)
        #expect(snapOn["settings"]?.object?["velRirHint"] == .bool(true))
        var stateOff = state
        Modules.set(&stateOff, "effort", false)
        let snapOff = WatchLink.snapshot(stateOff, today: "2026-12-11", restEndsAt: nil, health: true, catalog: .builtIn)
        #expect(snapOff["settings"]?.object?["velRirHint"] == nil)

        // 1. Valid 6-rep vel.reps + NO logged rir -> vel.reps saved, rir stays nil (hint never writes rir!).
        let evValid: [String: JSONValue] = [
            "type": .string("setDone"), "wid": .string("w1"), "exId": .string("0025"),
            "entryIdx": .number(0), "setIdx": .number(0), "w": .number(80), "r": .number(6), "at": .number(2000),
            "vel": .object([
                "best": .number(1.0), "last": .number(0.6), "loss": .number(0.4),
                "reps": .array([.number(0.95), .number(1.0), .number(0.92), .number(0.8), .number(0.65), .number(0.55)]),
                "estRir": .number(1), // Must be ignored and never persisted!
            ]),
        ]
        _ = WatchLink.apply(evValid, to: &state, today: "2026-12-11", now: 2000, newId: "id1", catalog: .builtIn)

        // 2. Out-of-range vel.reps (> 1.0) -> reps dropped, valid best/last/loss preserved.
        let evOutOfRange: [String: JSONValue] = [
            "type": .string("setDone"), "wid": .string("w1"), "exId": .string("0025"),
            "entryIdx": .number(0), "setIdx": .number(1), "w": .number(80), "r": .number(6), "at": .number(3000),
            "vel": .object([
                "best": .number(1.0), "last": .number(0.8), "loss": .number(0.2),
                "reps": .array([.number(1.0), .number(1.2), .number(0.9), .number(0.8)]),
            ]),
        ]
        _ = WatchLink.apply(evOutOfRange, to: &state, today: "2026-12-11", now: 3000, newId: "id2", catalog: .builtIn)

        // 3. Oversized vel.reps (31 items > 30) -> reps dropped, valid best/last/loss preserved.
        let evOversized: [String: JSONValue] = [
            "type": .string("setDone"), "wid": .string("w1"), "exId": .string("0025"),
            "entryIdx": .number(0), "setIdx": .number(2), "w": .number(80), "r": .number(31), "at": .number(4000),
            "vel": .object([
                "best": .number(1.0), "last": .number(0.7), "loss": .number(0.3),
                "reps": .array(Array(repeating: .number(0.8), count: 31)),
            ]),
        ]
        _ = WatchLink.apply(evOversized, to: &state, today: "2026-12-11", now: 4000, newId: "id3", catalog: .builtIn)

        // 4. Legacy payload {best, last, loss} without reps still decodes cleanly with reps == [].
        let evLegacy: [String: JSONValue] = [
            "type": .string("setDone"), "wid": .string("w1"), "exId": .string("0025"),
            "entryIdx": .number(0), "setIdx": .number(3), "w": .number(80), "r": .number(5), "at": .number(5000),
            "rir": .number(3),
            "vel": .object(["best": .number(0.9), "last": .number(0.72), "loss": .number(0.2)]),
        ]
        _ = WatchLink.apply(evLegacy, to: &state, today: "2026-12-11", now: 5000, newId: "id4", catalog: .builtIn)

        let rawSets = try #require(state["active"]?.object?["entries"]?.arrayValue?.first?.object?["sets"]?.arrayValue)
        #expect(rawSets[0].object?["rir"] == nil)
        #expect(rawSets[0].object?["vel"]?.object?["estRir"] == nil)
        #expect(rawSets[0].object?["vel"]?.object?["reps"]?.arrayValue?.count == 6)
        #expect(rawSets[1].object?["vel"]?.object?["reps"] == nil)
        #expect(rawSets[1].object?["vel"]?.object?["loss"] == .number(0.2))
        #expect(rawSets[2].object?["vel"]?.object?["reps"] == nil)
        #expect(rawSets[2].object?["vel"]?.object?["loss"] == .number(0.3))
        #expect(rawSets[3].object?["rir"] == .number(3))

        // Decode through WorkoutSet and check experimentalRIRHint (>= 5 reps only).
        let decoded0 = try rawSets[0].decoded(as: WorkoutSet.self)
        #expect(decoded0.velocity?.reps.count == 6)
        #expect(decoded0.velocity?.experimentalRIRHint == 1)
        #expect(decoded0.rir == nil)

        let decoded3 = try rawSets[3].decoded(as: WorkoutSet.self)
        #expect(decoded3.velocity?.reps == [])
        #expect(decoded3.velocity?.experimentalRIRHint == nil)

        // < 5 reps -> nil
        #expect(WorkoutSet.Velocity.experimentalRIRHint(normalizedReps: [1.0, 0.9, 0.8, 0.7]) == nil)
    }

    // MARK: - F10e: Native Myo-Reps (In-Session-Only)

    @Test("Myo-Reps follows activation reps (15->5,5,5 and 6->3), counts as 1 effective set, and survives Watch setDone")
    func myoRepsContractAndWatchPreservation() throws {
        // 15 activation reps -> 5, 5, 5 (NOT decaying 5 -> 2 -> 1)
        var row15: JSONValue = .object(["w": .number(40), "r": .number(15), "done": .bool(true)])
        row15 = Session.addingMyoRep(row15, restSec: 15)
        row15 = Session.addingMyoRep(row15, restSec: 15)
        row15 = Session.addingMyoRep(row15, restSec: 15)
        #expect(row15.object?["type"] == .string("myorep"))
        let c15 = (row15.object?["clusters"]?.arrayValue ?? []).compactMap { $0.object?["r"]?.numberValue }
        #expect(c15 == [5, 5, 5])

        // 6 activation reps -> 3 (clamped 3...5, capped at activation reps)
        var row6: JSONValue = .object(["w": .number(40), "r": .number(6), "done": .bool(true)])
        row6 = Session.addingMyoRep(row6, restSec: 15)
        let c6 = (row6.object?["clusters"]?.arrayValue ?? []).compactMap { $0.object?["r"]?.numberValue }
        #expect(c6 == [3])

        // 2 activation reps -> capped at 2
        let row2 = Session.addingMyoRep(.object(["w": .number(40), "r": .number(2), "done": .bool(true)]), restSec: 15)
        #expect((row2.object?["clusters"]?.arrayValue ?? []).compactMap { $0.object?["r"]?.numberValue } == [2])

        // Special-row guards
        #expect(SetEdit.canBeWarmup(row15) == false)
        let autoEntry: [String: JSONValue] = [
            "id": .string("0025"),
            "target": .object(["reps": .number(15), "sets": .number(2)]),
            "sets": .array([row15, .object(["w": .number(40), "r": .number(15), "done": .bool(false)])]),
        ]
        #expect(AutoRegulation.evaluate(entry: autoEntry, state: ["unit": .string("kg")], catalog: .builtIn) == nil)

        // Decode + SetLabel formatting
        let decoded = try row15.decoded(as: WorkoutSet.self)
        #expect(decoded.kind == .myorep)
        #expect(decoded.clusters.count == 3)
        let label = SetLabel.text(exerciseId: "0025", set: decoded, target: nil, catalog: .builtIn, settings: ProfileSettings(["unit": .string("kg")]))
        #expect(label == "40×15+5+5+5 (Myo)")

        // Watch setDone patch on a myorep row preserves type and clusters
        var state: [String: JSONValue] = [
            "unit": .string("kg"),
            "active": .object([
                "id": .string("w-myo"),
                "d": .string("2026-12-11"),
                "start": .number(1000),
                "entries": .array([
                    .object(["id": .string("0025"), "sets": .array([row15])]),
                ]),
            ]),
        ]
        let ev: [String: JSONValue] = [
            "type": .string("setDone"), "wid": .string("w-myo"), "exId": .string("0025"),
            "entryIdx": .number(0), "setIdx": .number(0), "w": .number(40), "r": .number(15), "at": .number(2500),
        ]
        _ = WatchLink.apply(ev, to: &state, today: "2026-12-11", now: 2500, newId: "ev-myo", catalog: .builtIn)
        let patched = try #require(state["active"]?.object?["entries"]?.arrayValue?.first?.object?["sets"]?.arrayValue?.first?.object)
        #expect(patched["type"] == .string("myorep"))
        #expect(patched["clusters"]?.arrayValue?.count == 3)

        // Volume counting: 1 effective set per myorep row in Stats.weeklyMuscleSets
        let finished = Session.completedWorkout(state["active"]!.object!, end: 3000, prs: [], catalog: .builtIn)
        let countState: [String: JSONValue] = ["unit": .string("kg"), "workouts": .array([.object(finished)])]
        let chest = Stats.weeklyMuscleSets(countState, today: "2026-12-11", catalog: .builtIn).first { $0.slug == "chest" }
        #expect((chest?.sets ?? 0) <= 1.0 && (chest?.sets ?? 0) > 0)
    }

    // MARK: - F11: One-Limb Swap Rep Fix & Fresh Workout Generator

    @Test("Bilateral to one-limb swap doubles reps and repsMin in reps mode only")
    func bilateralToOneLimbSwapDoublesReps() throws {
        // Find a bilateral barbell back exercise and a one-limb dumbbell back exercise in the catalog.
        let oneLimbDb = try #require(ExerciseCatalog.builtIn.all.first {
            $0.equipment == "dumbbell" && $0.isOneLimb && !$0.isCardio && !$0.isHold
                && ExerciseCatalog.builtIn.primaryMuscle(of: $0) == "upper-back"
        })
        let bilateralBarbell = try #require(ExerciseCatalog.builtIn.all.first {
            $0.equipment == "barbell" && !$0.isOneLimb && !$0.isCardio && !$0.isHold
                && ExerciseCatalog.builtIn.primaryMuscle(of: $0) == "upper-back"
        })

        // Restrict custom catalog to only these two so adapt is guaranteed to pick oneLimbDb.
        let miniCatalog = ExerciseCatalog(
            exercises: [bilateralBarbell, oneLimbDb],
            meta: ExerciseCatalog.builtIn.meta
        )
        let state: [String: JSONValue] = [
            "unit": .string("kg"),
            "routines": .array([
                .object([
                    "id": .string("r_back"),
                    "name": .string("Back"),
                    "ex": .array([
                        .object(["id": .string(bilateralBarbell.id), "sets": .number(3), "reps": .number(10), "repsMin": .number(6)]),
                    ]),
                ]),
            ]),
        ]
        let plan = try #require(SessionGenerator.adapt(state, routineIds: ["r_back"], targetMinutes: 30, equipment: .dumbbellsOnly, catalog: miniCatalog))
        #expect(plan.swaps.first?.toId == oneLimbDb.id)
        let swapped = try #require(plan.slots.first)
        #expect(swapped["side"] == .bool(true))
        #expect(swapped["reps"] == .number(20))
        #expect(swapped["repsMin"] == .number(12))
    }

    @Test("SessionGenerator.generate is deterministic on 30m, respects strict equipment, falls back cleanly, and preserves generated")
    func freshGeneratorDeterminismEquipmentFallbackAndRoundTrip() throws {
        let now = Day.noon("2026-12-11")
        let customJSON = """
        [
          {"id":"cust_bad_eq","n":"mystery cable row","bp":"back","tg":"upper back","custom":true,"muscleWeights":{"upper-back":1.0}}
        ]
        """
        let custom = try JSONDecoder().decode([Exercise].self, from: Data(customJSON.utf8))
        let catalog = ExerciseCatalog.builtIn.adding(custom: custom)
        let knownEq = Set(catalog.meta.equipment)

        let state: [String: JSONValue] = [
            "unit": .string("kg"),
            "workouts": .array([
                .object([
                    "id": .string("w_hist"),
                    "d": .string("2026-12-10"),
                    "entries": .array([
                        .object(["id": .string("cust_bad_eq"), "sets": .array([.object(["w": .number(30), "r": .number(10), "done": .bool(true)])])]),
                    ]),
                ]),
            ]),
        ]

        // 1. 30-minute Upper plan is byte-identical across two runs and pairs an antagonistic superset.
        let p1 = try #require(SessionGenerator.generate(state, targetMinutes: 30, equipment: .dumbbellsOnly, focus: .upper, now: now, today: "2026-12-11", catalog: catalog))
        let p2 = try #require(SessionGenerator.generate(state, targetMinutes: 30, equipment: .dumbbellsOnly, focus: .upper, now: now, today: "2026-12-11", catalog: catalog))
        #expect(p1 == p2)
        #expect(p1.estimatedMinutes <= 30)
        #expect(p1.slots.contains { $0["sg"] == .string("A") })

        // Every generated exercise passes strict known equipment and never picks cust_bad_eq.
        let dbEquip = try #require(SessionGenerator.equipmentList(for: .dumbbellsOnly, state: state))
        for slot in p1.slots {
            let id = try #require(slot["id"]?.stringValue)
            #expect(id != "cust_bad_eq")
            let ex = try #require(catalog[id])
            let eq = try #require(ex.equipment)
            #expect(knownEq.contains(eq))
            #expect(eq == "body weight" || dbEquip.contains(eq))
        }

        // 2. .auto fallback still produces a valid plan when all muscles are over weekly high targets.
        let allHighState: [String: JSONValue] = [
            "unit": .string("kg"),
            "muscleTargets": .object(Dictionary(uniqueKeysWithValues: Stats.defaultTargets.map { ($0.slug, .array([.number(0), .number(0)])) })),
        ]
        let autoFallback = try #require(SessionGenerator.generate(allHighState, targetMinutes: 30, equipment: .bodyweightOnly, focus: .auto, now: now, today: "2026-12-11", catalog: catalog))
        #expect(!autoFallback.slots.isEmpty)

        // 3. `generated` and custom localized title survive beginAdapted -> completedWorkout -> WorkoutEdit.draft -> HexMerge.
        let titledPlan = try #require(SessionGenerator.generate(state, targetMinutes: 30, equipment: .dumbbellsOnly, focus: .upper, now: now, today: "2026-12-11", catalog: catalog, title: "Upper Custom Title"))
        #expect(titledPlan.title == "Upper Custom Title")
        var active = SessionGenerator.beginAdapted(state, plan: titledPlan, bodyweight: 75, id: "w-gen-1", now: now, day: "2026-12-11", catalog: catalog)
        #expect(active["name"] == .string("Upper Custom Title"))
        #expect(active["generated"] == .bool(true))
        #expect(active["routineIds"] == .array([]))
        if var entries = active["entries"]?.arrayValue, !entries.isEmpty, var e0 = entries[0].object,
           var sets = e0["sets"]?.arrayValue, !sets.isEmpty, var s0 = sets[0].object {
            s0["w"] = .number(20); s0["r"] = .number(10); s0["done"] = .bool(true)
            sets[0] = .object(s0); e0["sets"] = .array(sets); entries[0] = .object(e0)
            active["entries"] = .array(entries)
        }
        let finished = Session.completedWorkout(active, end: now + 1_800_000, prs: [], catalog: catalog)
        #expect(finished["generated"] == .bool(true))
        #expect(finished["excludeFromProgression"] == .bool(true))

        var editState: [String: JSONValue] = ["unit": .string("kg"), "workouts": .array([.object(finished)])]
        try WorkoutEdit.begin(&editState, key: "w-gen-1")
        let drafted = WorkoutEdit.draft(editState["active"]!.object!, finished, catalog)
        #expect(drafted["generated"] == .bool(true))

        var devA: [String: JSONValue] = ["unit": .string("kg"), "_ts": .number(2000), "workouts": .array([.object(finished.merging(["_ts": .number(2000)]) { $1 })])]
        let devB: [String: JSONValue] = ["unit": .string("kg"), "_ts": .number(1500), "workouts": .array([])]
        let merged = try HexMerge.merge(devA, devB)
        #expect(merged["workouts"]?.arrayValue?.first?.object?["generated"] == .bool(true))
        devA.removeAll()
    }

    // MARK: - F10b: Micro Bio-Feedback Matrix, Precedence, WorkoutEdit & HexMerge

    @Test("Bio-feedback advice matrix covers every row, 21-day cutoff, weekStart, and strict top-down precedence")
    func bioFeedbackMatrixAndPrecedence() {
        let today = "2026-12-11" // Friday

        // Row 1a: joint == 3 twice within 14d -> .swapOrReduce
        let r1a = AutoRegulation.evaluateFeedbackAdvice(
            samples: [
                .init(day: "2026-12-03", feedback: .init(pump: 2, soreness: 2, joint: 3)),
                .init(day: "2026-12-10", feedback: .init(pump: 2, soreness: 2, joint: 3)),
            ],
            today: today,
            weekStart: 1
        )
        #expect(r1a == .swapOrReduce)

        // Row 1b: joint == 3 in 2 distinct weeks within 21d (18 days apart, >14d) -> .swapOrReduce
        let r1b = AutoRegulation.evaluateFeedbackAdvice(
            samples: [
                .init(day: "2026-11-23", feedback: .init(pump: 2, soreness: 2, joint: 3)),
                .init(day: "2026-12-11", feedback: .init(pump: 2, soreness: 2, joint: 3)),
            ],
            today: today,
            weekStart: 1
        )
        #expect(r1b == .swapOrReduce)

        // Outside 21d window ignored -> latest single joint == 3 -> .monitorJoint (Row 2)
        let r2 = AutoRegulation.evaluateFeedbackAdvice(
            samples: [
                .init(day: "2026-11-15", feedback: .init(pump: 2, soreness: 2, joint: 3)), // 26d ago
                .init(day: "2026-12-11", feedback: .init(pump: 2, soreness: 2, joint: 3)),
            ],
            today: today,
            weekStart: 1
        )
        #expect(r2 == .monitorJoint)

        // Row 3: joint <= 2 && soreness == 3 && pump == 1 twice -> .reduceSets
        let r3 = AutoRegulation.evaluateFeedbackAdvice(
            samples: [
                .init(day: "2026-12-04", feedback: .init(pump: 1, soreness: 3, joint: 2)),
                .init(day: "2026-12-10", feedback: .init(pump: 1, soreness: 3, joint: 1)),
            ],
            today: today,
            weekStart: 1
        )
        #expect(r3 == .reduceSets)

        // Row 4: joint == 1 && soreness == 1 && pump <= 2 twice -> .roomForMore
        let r4 = AutoRegulation.evaluateFeedbackAdvice(
            samples: [
                .init(day: "2026-12-04", feedback: .init(pump: 2, soreness: 1, joint: 1)),
                .init(day: "2026-12-10", feedback: .init(pump: 1, soreness: 1, joint: 1)),
            ],
            today: today,
            weekStart: 1
        )
        #expect(r4 == .roomForMore)

        // Row 5: normal -> .onTrack
        let r5 = AutoRegulation.evaluateFeedbackAdvice(
            samples: [.init(day: "2026-12-10", feedback: .init(pump: 3, soreness: 2, joint: 1))],
            today: today,
            weekStart: 1
        )
        #expect(r5 == .onTrack)

        // Precedence test (Opus BC #3): joint == 3 AND soreness == 3 && pump == 1 -> must NOT be .reduceSets!
        let prec = AutoRegulation.evaluateFeedbackAdvice(
            samples: [
                .init(day: "2026-12-01", feedback: .init(pump: 1, soreness: 3, joint: 2)),
                .init(day: "2026-12-06", feedback: .init(pump: 1, soreness: 3, joint: 2)),
                .init(day: "2026-12-11", feedback: .init(pump: 1, soreness: 3, joint: 3)),
            ],
            today: today,
            weekStart: 1
        )
        #expect(prec == .monitorJoint)
    }

    @Test("Bio-feedback clamps values, drops unknown slugs, stamps _f.feedback, survives WorkoutEdit and HexMerge LWW")
    func bioFeedbackStampingWorkoutEditAndHexMerge() throws {
        let validMuscles = Set(ExerciseCatalog.builtIn.meta.muscles)
        let baseWorkout: [String: JSONValue] = [
            "id": .string("w-fb-1"),
            "d": .string("2026-12-11"),
            "start": .number(1000),
            "end": .number(2000),
            "_ts": .number(1000),
            "entries": .array([
                .object(["id": .string("0025"), "sets": .array([.object(["w": .number(80), "r": .number(8), "done": .bool(true)])])]),
            ]),
        ]
        let base: [String: JSONValue] = ["unit": .string("kg"), "_ts": .number(1000), "workouts": .array([.object(baseWorkout)])]

        // Device A edits feedback at t=2000 (out-of-range values clamped, unknown slug dropped).
        var devA = base
        let changedA = AutoRegulation.setWorkoutFeedback(
            &devA,
            workoutId: "w-fb-1",
            feedback: [
                "chest": .init(pump: 99, soreness: 0, joint: 2),
                "not-a-real-muscle": .init(pump: 2, soreness: 2, joint: 2),
            ],
            validMuscles: validMuscles,
            now: 2000
        )
        #expect(changedA == true)
        let tsA = SyncStamps.stampChange(prev: base, next: &devA, wall: 2000)
        devA["_ts"] = .number(tsA)

        let stampedA = try #require(devA["workouts"]?.arrayValue?.first?.object)
        #expect(stampedA["_f"]?.object?["feedback"] == .number(2000))
        let fbA = AutoRegulation.workoutFeedback(of: stampedA)
        #expect(fbA["chest"] == AutoRegulation.MuscleFeedback(pump: 3, soreness: 1, joint: 2))
        #expect(fbA["not-a-real-muscle"] == nil)

        // Survives WorkoutEdit.begin -> draft
        var editCopy = devA
        try WorkoutEdit.begin(&editCopy, key: "w-fb-1")
        let drafted = WorkoutEdit.draft(editCopy["active"]!.object!, stampedA, .builtIn)
        #expect(AutoRegulation.workoutFeedback(of: drafted)["chest"] == AutoRegulation.MuscleFeedback(pump: 3, soreness: 1, joint: 2))

        // Device B concurrently edits feedback at newer t=3000 -> wins after HexMerge (whole-object LWW).
        var devB = base
        _ = AutoRegulation.setWorkoutFeedback(
            &devB,
            workoutId: "w-fb-1",
            feedback: ["chest": .init(pump: 1, soreness: 3, joint: 3)],
            validMuscles: validMuscles,
            now: 3000
        )
        let tsB = SyncStamps.stampChange(prev: base, next: &devB, wall: 3000)
        devB["_ts"] = .number(tsB)

        let merged = try HexMerge.merge(devA, devB)
        let mergedW = try #require(merged["workouts"]?.arrayValue?.first?.object)
        #expect(AutoRegulation.workoutFeedback(of: mergedW)["chest"] == AutoRegulation.MuscleFeedback(pump: 1, soreness: 3, joint: 3))
    }
}
