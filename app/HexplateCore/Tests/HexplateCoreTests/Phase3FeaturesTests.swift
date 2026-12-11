import Foundation
import Testing
@testable import HexplateCore

@Suite("Phase 3 — Velocity Loss, Form Videos, Quick Adapt & Auto-Regulation")
struct Phase3FeaturesTests {

    // MARK: - F8: Watch Velocity Loss & Copy-Path Stripping

    @Test("WorkoutSet decodes valid vel, History exposes velocityLoss on work sets, ExerciseRecords computes mean")
    func velocityLossDecodingAndTrend() throws {
        let doc: [String: JSONValue] = [
            "unit": .string("kg"),
            "workouts": .array([
                .object([
                    "id": .string("w1"),
                    "d": .string("2026-12-10"),
                    "entries": .array([
                        .object([
                            "id": .string("0025"),
                            "sets": .array([
                                .object([
                                    "w": .number(40), "r": .number(8), "done": .bool(true), "warmup": .bool(true),
                                    "vel": .object(["best": .number(0.8), "last": .number(0.7), "loss": .number(0.125)]),
                                ]),
                                .object([
                                    "w": .number(80), "r": .number(8), "done": .bool(true),
                                    "vel": .object(["best": .number(0.7), "last": .number(0.56), "loss": .number(0.20)]),
                                ]),
                                .object([
                                    "w": .number(80), "r": .number(8), "done": .bool(true),
                                    "vel": .object(["best": .number(0.65), "last": .number(0.455), "loss": .number(0.30)]),
                                ]),
                                // Out-of-bounds vel should be ignored cleanly
                                .object([
                                    "w": .number(80), "r": .number(8), "done": .bool(true),
                                    "vel": .object(["best": .number(-1), "last": .number(0.5), "loss": .number(1.5)]),
                                ]),
                            ]),
                        ]),
                    ]),
                ]),
            ]),
        ]

        let data = try JSONEncoder().encode(JSONValue.object(doc))
        let stateDoc = try StateDocument(data: data)
        let history = History(document: stateDoc, catalog: .builtIn)
        let rows = history.rows(of: history.workouts[0].entries[0])
        #expect(rows.count == 4)
        #expect(rows[0].velocityLoss == nil) // warm-up suppressed
        #expect(abs((rows[1].velocityLoss ?? 0) - 0.20) < 1e-9)
        #expect(abs((rows[2].velocityLoss ?? 0) - 0.30) < 1e-9)
        #expect(rows[3].velocityLoss == nil) // invalid vel rejected

        let rec = ExerciseRecords.history(doc, exerciseId: "0025")
        #expect(rec.count == 1)
        #expect(abs((rec[0].velocityLoss ?? 0) - 0.25) < 1e-9)
    }

    @Test("Every row copy path strips vel and video")
    func copyPathsStripVelAndVideo() {
        let vidRef = FormVideoRef(id: "clip_12345678", durationSec: 12.4, thumb: "clip_12345678.jpg")
        let row: JSONValue = .object([
            "w": .number(80), "r": .number(8), "done": .bool(true),
            "vel": .object(["best": .number(0.7), "last": .number(0.5), "loss": .number(0.28)]),
            "video": FormVideos.jsonValue(vidRef),
        ])

        // 1. SetEdit.copy
        let copied = SetEdit.copy([row], 0)
        #expect(copied.count == 2)
        #expect(copied[1].object?["vel"] == nil)
        #expect(copied[1].object?["video"] == nil)

        // 2. Session.addingWarmup
        let withWarmup = Session.addingWarmup([row], step: 2.5, floor: 20)
        #expect(withWarmup.first?.object?["vel"] == nil)
        #expect(withWarmup.first?.object?["video"] == nil)

        // 3. SessionCopy.repeatEntries
        let savedWorkout: [String: JSONValue] = [
            "id": .string("w1"),
            "d": .string("2026-12-10"),
            "entries": .array([.object(["id": .string("0025"), "sets": .array([row])])]),
        ]
        let repeated = SessionCopy.repeatEntries(["unit": .string("kg")], savedWorkout, catalog: .builtIn) { _ in true }
        let repeatedSets = repeated.entries.first?.object?["sets"]?.arrayValue ?? []
        #expect(!repeatedSets.isEmpty)
        for s in repeatedSets {
            #expect(s.object?["vel"] == nil)
            #expect(s.object?["video"] == nil)
        }

        // 4. ActiveEdit.swap (replacement without moving logged sets)
        var active: [String: JSONValue] = [
            "entries": .array([
                .object(["id": .string("0025"), "target": .object(["sets": .number(1), "reps": .number(8)]), "sets": .array([row])]),
            ]),
        ]
        let replacement = Session.freestyleEntry(["unit": .string("kg")], cfg: ["id": .string("0027"), "sets": .number(1), "reps": .number(8)], catalog: .builtIn).object!
        ActiveEdit.swap(&active, 0, with: replacement, moveLoggedSets: false)
        // With logged sets and moveLoggedSets=false, original stays at [0] and clean replacement is inserted at [1].
        let swappedSets = active["entries"]?.arrayValue?.last?.object?["sets"]?.arrayValue ?? []
        #expect(!swappedSets.isEmpty)
        for s in swappedSets {
            #expect(s.object?["vel"] == nil)
            #expect(s.object?["video"] == nil)
        }
    }

    // MARK: - F9: Form Videos & Modules Default-Off

    @Test("Modules videos defaults off, existing 6 default on, and HexMerge turns it on from another device")
    func modulesDefaultOffAndSyncMerge() throws {
        let empty: [String: JSONValue] = [:]
        #expect(Modules.isOn(empty, "videos") == false)
        for id in ["effort", "plates", "strength", "body", "health", "motivation"] {
            #expect(Modules.isOn(empty, id) == true)
        }

        let base: [String: JSONValue] = ["_ts": .number(1000)]
        var devA = base
        Modules.set(&devA, "videos", true)
        let tsA = SyncStamps.stampChange(prev: base, next: &devA, wall: 2000)
        devA["_ts"] = .number(tsA)

        var devB = base
        Modules.set(&devB, "effort", false)
        let tsB = SyncStamps.stampChange(prev: base, next: &devB, wall: 2100)
        devB["_ts"] = .number(tsB)

        let merged = try HexMerge.merge(devA, devB)
        #expect(Modules.isOn(merged, "videos") == true)
        #expect(Modules.isOn(merged, "effort") == false)
    }

    @Test("FormVideos normalize validates safely and referencedIds covers both active and workouts")
    func formVideosNormalizeAndReferencedIds() {
        // Valid
        let good = FormVideos.normalize(.object([
            "id": .string("vid_abc12345"),
            "durationSec": .number(14.56),
            "thumb": .string("vid_abc12345.jpg"),
        ]))
        #expect(good == FormVideoRef(id: "vid_abc12345", durationSec: 14.6, thumb: "vid_abc12345.jpg"))

        // Invalid: path traversal, short id, mismatched thumb, bad duration
        #expect(FormVideos.normalize(.object(["id": .string("../secret12"), "durationSec": .number(5), "thumb": .string("../secret12.jpg")])) == nil)
        #expect(FormVideos.normalize(.object(["id": .string("short"), "durationSec": .number(5), "thumb": .string("short.jpg")])) == nil)
        #expect(FormVideos.normalize(.object(["id": .string("vid_abc12345"), "durationSec": .number(5), "thumb": .string("other.jpg")])) == nil)
        #expect(FormVideos.normalize(.object(["id": .string("vid_abc12345"), "durationSec": .number(0), "thumb": .string("vid_abc12345.jpg")])) == nil)

        // referencedIds collects across active + workouts
        let activeRef = FormVideoRef(id: "active_clip_01", durationSec: 9.0, thumb: "active_clip_01.jpg")
        let savedRef = FormVideoRef(id: "saved_clip_02", durationSec: 15.2, thumb: "saved_clip_02.jpg")
        let root: [String: JSONValue] = [
            "unit": .string("kg"),
            "active": .object([
                "entries": .array([
                    .object(["id": .string("0025"), "sets": .array([.object(["w": .number(80), "r": .number(8), "done": .bool(true), "video": FormVideos.jsonValue(activeRef)])])]),
                ]),
            ]),
            "workouts": .array([
                .object([
                    "id": .string("w1"),
                    "d": .string("2026-12-10"),
                    "entries": .array([
                        .object(["id": .string("0025"), "sets": .array([.object(["w": .number(80), "r": .number(8), "done": .bool(true), "rir": .number(2), "video": FormVideos.jsonValue(savedRef)])])]),
                    ]),
                ]),
            ]),
        ]
        #expect(FormVideos.referencedIds(in: root) == Set(["active_clip_01", "saved_clip_02"]))

        let clips = FormVideos.clips(in: root, exerciseId: "0025", catalog: .builtIn, settings: ProfileSettings(root))
        #expect(clips.count == 1)
        #expect(clips[0].ref == savedRef)
        #expect(clips[0].rir == 2)
    }

    // MARK: - F11: Offline Quick Adapt

    @Test("Every SessionGenerator equipment preset token exists in catalog.meta.equipment")
    func equipmentPresetTokensValidatedAgainstCatalog() {
        let known = Set(ExerciseCatalog.builtIn.meta.equipment)
        for preset in SessionGenerator.EquipmentPreset.allCases {
            for token in preset.presetTokens ?? [] {
                #expect(known.contains(token), "Unknown equipment token '\(token)' in preset \(preset.rawValue)")
            }
        }
    }

    @Test("Quick Adapt trims deterministically from 60m to 30m and substitutes unavailable equipment")
    func quickAdaptDeterministicTrimAndEquipmentSwap() throws {
        // 6 barbell exercises × 4 sets each (~60+ min at default 90s rest + 45s work = 2.25 min/set -> ~54m; 5 sets = ~67m)
        let barbellIds = ExerciseCatalog.builtIn.all.filter { $0.equipment == "barbell" && !$0.isCardio && !$0.isHold }.prefix(6).map(\.id)
        #expect(barbellIds.count == 6)

        let routine: [String: JSONValue] = [
            "id": .string("r1"),
            "name": .string("Full Barbell"),
            "ex": .array(barbellIds.map { .object(["id": .string($0), "sets": .number(5), "reps": .number(8), "weight": .number(60)]) }),
        ]
        let state: [String: JSONValue] = [
            "unit": .string("kg"),
            "restSec": .number(120),
            "routines": .array([.object(routine)]),
        ]

        // 1. Deterministic 30 min trim
        let planA = try #require(SessionGenerator.adapt(state, routineIds: ["r1"], targetMinutes: 30, equipment: .currentGym, catalog: .builtIn))
        let planB = try #require(SessionGenerator.adapt(state, routineIds: ["r1"], targetMinutes: 30, equipment: .currentGym, catalog: .builtIn))
        #expect(planA == planB)
        #expect(planA.estimatedMinutes <= 30)
        #expect(planA.trimmedSets > 0)

        // 2. Dumbbells-only swap: every resulting exercise satisfies isAvailable
        let dbPlan = try #require(SessionGenerator.adapt(state, routineIds: ["r1"], targetMinutes: 45, equipment: .dumbbellsOnly, catalog: .builtIn))
        let dbEquip = try #require(SessionGenerator.equipmentList(for: .dumbbellsOnly, state: state))
        #expect(!dbPlan.swaps.isEmpty)
        for slot in dbPlan.slots {
            let exId = try #require(slot["id"]?.stringValue)
            let ex = try #require(ExerciseCatalog.builtIn[exId])
            #expect(ExerciseCatalog.builtIn.isAvailable(ex, with: dbEquip))
        }
    }

    @Test("Quick Adapt never picks custom exercises with missing or unknown equipment as substitutes")
    func quickAdaptRejectsCustomAndUnknownEquipmentSubstitutes() throws {
        // Custom chest exercises with missing, empty, or unknown equipment that otherwise match chest
        // strongly (and appear in workout history so they would get the trainedIds score bonus).
        let customJSON = """
        [
          {"id":"cust_no_eq","n":"seated chest flys (cable)","bp":"chest","tg":"pectorals","custom":true,"muscleWeights":{"chest":1.0}},
          {"id":"cust_empty_eq","n":"cable crossover custom","bp":"chest","eq":"","tg":"pectorals","custom":true,"muscleWeights":{"chest":1.0}},
          {"id":"cust_unknown_eq","n":"smith chest press custom","bp":"chest","eq":"unknown cable rig","tg":"pectorals","custom":true,"muscleWeights":{"chest":1.0}}
        ]
        """
        let customExercises = try JSONDecoder().decode([Exercise].self, from: Data(customJSON.utf8))
        let customCatalog = ExerciseCatalog.builtIn.adding(custom: customExercises)
        let knownEquipment = Set(customCatalog.meta.equipment)

        let routine: [String: JSONValue] = [
            "id": .string("r_chest"),
            "name": .string("Chest"),
            "ex": .array([
                .object(["id": .string("0025"), "sets": .number(4), "reps": .number(8), "weight": .number(80)]),
            ]),
        ]
        let state: [String: JSONValue] = [
            "unit": .string("kg"),
            "routines": .array([.object(routine)]),
            "workouts": .array([
                .object([
                    "id": .string("w_hist"),
                    "d": .string("2026-12-09"),
                    "entries": .array([
                        .object(["id": .string("cust_no_eq"), "sets": .array([.object(["w": .number(20), "r": .number(12), "done": .bool(true)])])]),
                        .object(["id": .string("cust_empty_eq"), "sets": .array([.object(["w": .number(20), "r": .number(12), "done": .bool(true)])])]),
                        .object(["id": .string("cust_unknown_eq"), "sets": .array([.object(["w": .number(20), "r": .number(12), "done": .bool(true)])])]),
                    ]),
                ]),
            ]),
        ]

        let forbiddenIds: Set<String> = ["cust_no_eq", "cust_empty_eq", "cust_unknown_eq"]
        for preset in [SessionGenerator.EquipmentPreset.dumbbellsOnly, .bodyweightOnly] {
            let allowed = try #require(SessionGenerator.equipmentList(for: preset, state: state))
            let plan = try #require(SessionGenerator.adapt(state, routineIds: ["r_chest"], targetMinutes: 30, equipment: preset, catalog: customCatalog))
            #expect(!plan.swaps.isEmpty)
            for swap in plan.swaps {
                #expect(!forbiddenIds.contains(swap.toId))
                let sub = try #require(customCatalog[swap.toId])
                let eq = try #require(sub.equipment)
                #expect(!eq.isEmpty)
                #expect(knownEquipment.contains(eq))
                #expect(eq == "body weight" || allowed.contains(eq))
            }
        }
    }

    @Test("Quick Adapt credits schedule, isolates progression, skips diffActiveRoutine, tags gym, and survives HexMerge")
    func quickAdaptLifecycleIsolationAndMerge() throws {
        let today = "2026-12-11"
        let baseState: [String: JSONValue] = [
            "unit": .string("kg"),
            "scheduleMode": .string("rotation"),
            "activeEquipId": .string("g1"),
            "equipProfiles": .array([
                .object(["id": .string("g1"), "name": .string("Home Gym"), "equipment": .array([.string("barbell"), .string("bench"), .string("dumbbell"), .string("body weight")])]),
            ]),
            "routines": .array([
                .object([
                    "id": .string("r1"),
                    "name": .string("Push"),
                    "ex": .array([
                        .object(["id": .string("0025"), "sets": .number(4), "reps": .number(8), "weight": .number(80)]),
                        .object(["id": .string("0047"), "sets": .number(4), "reps": .number(10), "weight": .number(30)]),
                    ]),
                ]),
                .object([
                    "id": .string("r2"),
                    "name": .string("Pull"),
                    "ex": .array([.object(["id": .string("0027"), "sets": .number(3), "reps": .number(8), "weight": .number(60)])]),
                ]),
            ]),
            "rotation": .object(["id": .string("rot1"), "sequence": .array([.string("r1"), .string("r2")]), "at": .number(0)]),
            "queue": .object(["rotationId": .string("rot1"), "ids": .array([.string("r1"), .string("r2")]), "startsOn": .string(today)]),
            "week": .object(["5": .array([.string("r1")])]),
            "workouts": .array([]),
        ]

        let beforeWeek = baseState["week"]
        let beforeRoutines = baseState["routines"]
        let beforePrescription = Session.entries(baseState, routine: baseState["routines"]!.arrayValue![0].object!, catalog: .builtIn, today: today)

        let plan = try #require(SessionGenerator.adapt(baseState, routineIds: ["r1"], targetMinutes: 20, equipment: .currentGym, catalog: .builtIn))
        var active = SessionGenerator.beginAdapted(baseState, plan: plan, bodyweight: 75, id: "w-adapt-1", now: 1_765_400_000_000, day: today, catalog: .builtIn)

        // Tagged gym & adaptedFrom & routineIds & noProg
        #expect(active["gym"]?.object?["name"] == .string("Home Gym"))
        #expect(active["routineIds"] == .array([.string("r1")]))
        #expect(active["adaptedFrom"] == .array([.string("r1")]))
        let entries = active["entries"]?.arrayValue ?? []
        #expect(entries.allSatisfy { $0.object?["noProg"] == .bool(true) })

        // Mark sets done with low reps (would cause deload if not isolated)
        var doneEntries: [JSONValue] = []
        for var e in entries.compactMap(\.object) {
            let sets: [JSONValue] = (e["sets"]?.arrayValue ?? []).map { s in
                var o = s.object ?? [:]
                o["w"] = .number(60)
                o["r"] = .number(3)
                o["done"] = .bool(true)
                return .object(o)
            }
            e["sets"] = .array(sets)
            doneEntries.append(.object(e))
        }
        active["entries"] = .array(doneEntries)

        // diffActiveRoutine MUST return nil even with single routineIds=["r1"]!
        #expect(RoutineOps.diffActiveRoutine(baseState, active: active, catalog: .builtIn) == nil)

        // Finish workout -> adaptedFrom + excludeFromProgression preserved
        let finished = Session.completedWorkout(active, end: 1_765_401_200_000, prs: [], catalog: .builtIn)
        #expect(finished["adaptedFrom"] == .array([.string("r1")]))
        #expect(finished["excludeFromProgression"] == .bool(true))
        #expect(finished["gym"]?.object?["name"] == .string("Home Gym"))

        // Credits today's schedule/queue
        var afterState = baseState
        afterState["workouts"] = .array([.object(finished)])
        #expect(Schedule.queueRemaining(afterState) == ["r2"])

        // Next prescription for source routine is completely unchanged!
        let afterPrescription = Session.entries(afterState, routine: afterState["routines"]!.arrayValue![0].object!, catalog: .builtIn, today: "2026-12-13")
        #expect(afterPrescription == beforePrescription)

        // week & routines untouched
        #expect(afterState["week"] == beforeWeek)
        #expect(afterState["routines"] == beforeRoutines)

        // adaptedFrom survives HexMerge round-trip
        var devA = baseState
        devA["workouts"] = .array([.object(finished.merging(["_ts": .number(2000)]) { $1 })])
        devA["_ts"] = .number(2000)
        var devB = baseState
        devB["_ts"] = .number(1500)
        let merged = try HexMerge.merge(devA, devB)
        let mergedWorkout = merged["workouts"]?.arrayValue?.first?.object
        #expect(mergedWorkout?["adaptedFrom"] == .array([.string("r1")]))
    }

    // MARK: - F10: In-Workout Auto-Regulation Suggestions

    @Test("AutoRegulation unit conversion golden tests: kg+lb pin, lb+kg pin, custom inc, and idempotent Apply")
    func autoRegulationUnitsAndIdempotence() throws {
        // Case 1: kg profile + lb pin on 0025 (Barbell Bench Press) -> misses target by 2 reps -> -5 lb
        let kgWithLbPin: [String: JSONValue] = [
            "unit": .string("kg"),
            "exUnit": .object(["0025": .object(["u": .string("lb"), "_ts": .number(1000)])]),
        ]
        let stored135lbInKg = Session.weightToStored(135, displayUnit: "lb", storedUnit: "kg")
        var entry1: [String: JSONValue] = [
            "id": .string("0025"),
            "target": .object(["reps": .number(8), "sets": .number(3)]),
            "sets": .array([
                .object(["w": .number(stored135lbInKg), "r": .number(6), "done": .bool(true)]),
                .object(["w": .number(stored135lbInKg), "r": .number(8), "done": .bool(false)]),
                .object(["w": .number(stored135lbInKg), "r": .number(8), "done": .bool(false)]),
            ]),
        ]
        let s1 = try #require(AutoRegulation.evaluate(entry: entry1, state: kgWithLbPin, catalog: .builtIn))
        #expect(s1.direction == .lighter)
        #expect(s1.displayUnit == "lb")
        #expect(s1.deltaDisplay == -5.0)
        #expect(s1.suggestedDisplayWeight == 130.0)
        #expect(s1.suggestedStoredWeight == Session.weightToStored(130, displayUnit: "lb", storedUnit: "kg"))

        // Apply updates undone sets ONLY, and re-evaluating returns nil (display-space idempotence!)
        var sets1 = entry1["sets"]!.arrayValue!
        AutoRegulation.apply(s1, to: &sets1)
        #expect(sets1[0].object?["w"] == .number(stored135lbInKg)) // done set untouched
        #expect(sets1[1].object?["w"] == .number(s1.suggestedStoredWeight))
        #expect(sets1[2].object?["w"] == .number(s1.suggestedStoredWeight))
        entry1["sets"] = .array(sets1)
        #expect(AutoRegulation.evaluate(entry: entry1, state: kgWithLbPin, catalog: .builtIn) == nil)

        // Case 2: lb profile + kg pin on 0025 -> RIR 4 at ceiling -> +2.5 kg
        let lbWithKgPin: [String: JSONValue] = [
            "unit": .string("lb"),
            "exUnit": .object(["0025": .object(["u": .string("kg"), "_ts": .number(1000)])]),
        ]
        let stored80kgInLb = Session.weightToStored(80, displayUnit: "kg", storedUnit: "lb")
        var entry2: [String: JSONValue] = [
            "id": .string("0025"),
            "target": .object(["reps": .number(8), "sets": .number(3)]),
            "sets": .array([
                .object(["w": .number(stored80kgInLb), "r": .number(8), "rir": .number(4), "done": .bool(true)]),
                .object(["w": .number(stored80kgInLb), "r": .number(8), "done": .bool(false)]),
            ]),
        ]
        let s2 = try #require(AutoRegulation.evaluate(entry: entry2, state: lbWithKgPin, catalog: .builtIn))
        #expect(s2.direction == .heavier)
        #expect(s2.displayUnit == "kg")
        #expect(s2.deltaDisplay == 2.5)
        #expect(s2.suggestedDisplayWeight == 82.5)
        var sets2 = entry2["sets"]!.arrayValue!
        AutoRegulation.apply(s2, to: &sets2)
        entry2["sets"] = .array(sets2)
        #expect(AutoRegulation.evaluate(entry: entry2, state: lbWithKgPin, catalog: .builtIn) == nil)

        // Case 3: Custom stored inc (2.5 kg) converted into lb pin (5 lb)
        let entry3: [String: JSONValue] = [
            "id": .string("0025"),
            "target": .object(["reps": .number(8), "sets": .number(3), "inc": .number(2.5)]),
            "sets": .array([
                .object(["w": .number(stored135lbInKg), "r": .number(11), "done": .bool(true)]),
                .object(["w": .number(stored135lbInKg), "r": .number(8), "done": .bool(false)]),
            ]),
        ]
        let s3 = try #require(AutoRegulation.evaluate(entry: entry3, state: kgWithLbPin, catalog: .builtIn))
        #expect(s3.deltaDisplay == 5.0)
        #expect(s3.suggestedDisplayWeight == 140.0)
    }

    @Test("AutoRegulation respects every scope guard")
    func autoRegulationScopeGuards() {
        let baseEntry: [String: JSONValue] = [
            "id": .string("0025"),
            "target": .object(["reps": .number(8), "sets": .number(3)]),
            "sets": .array([
                .object(["w": .number(80), "r": .number(5), "done": .bool(true)]),
                .object(["w": .number(80), "r": .number(8), "done": .bool(false)]),
            ]),
        ]
        let state: [String: JSONValue] = ["unit": .string("kg")]
        #expect(AutoRegulation.evaluate(entry: baseEntry, state: state, catalog: .builtIn) != nil)

        // Disabled via profile toggle
        #expect(AutoRegulation.evaluate(entry: baseEntry, state: ["unit": .string("kg"), "autoRegSuggest": .bool(false)], catalog: .builtIn) == nil)

        // noProg entry
        var noProg = baseEntry; noProg["noProg"] = .bool(true)
        #expect(AutoRegulation.evaluate(entry: noProg, state: state, catalog: .builtIn) == nil)

        // Programme prescription
        var prog = baseEntry; prog["plan"] = .object(["kind": .string("programme")])
        #expect(AutoRegulation.evaluate(entry: prog, state: state, catalog: .builtIn) == nil)

        // Drop set row
        var drop = baseEntry
        drop["sets"] = .array([
            .object(["w": .number(80), "r": .number(5), "done": .bool(true), "type": .string("dropset"), "drops": .array([.object(["w": .number(60), "r": .number(6)])])]),
            .object(["w": .number(80), "r": .number(8), "done": .bool(false)]),
        ])
        #expect(AutoRegulation.evaluate(entry: drop, state: state, catalog: .builtIn) == nil)

        // Rest-pause cluster row
        var rp = baseEntry
        rp["sets"] = .array([
            .object(["w": .number(80), "r": .number(5), "done": .bool(true), "type": .string("restpause"), "clusters": .array([.object(["r": .number(3)])])]),
            .object(["w": .number(80), "r": .number(8), "done": .bool(false)]),
        ])
        #expect(AutoRegulation.evaluate(entry: rp, state: state, catalog: .builtIn) == nil)

        // Manual weightOrigin on next set
        var manual = baseEntry
        manual["sets"] = .array([
            .object(["w": .number(80), "r": .number(5), "done": .bool(true)]),
            .object(["w": .number(80), "r": .number(8), "done": .bool(false), "weightOrigin": .string("manual")]),
        ])
        #expect(AutoRegulation.evaluate(entry: manual, state: state, catalog: .builtIn) == nil)

        // Already at bar floor (20 kg barbell) -> lighter suggestion clamped to floor == current -> nil
        var atFloor = baseEntry
        atFloor["sets"] = .array([
            .object(["w": .number(20), "r": .number(5), "done": .bool(true)]),
            .object(["w": .number(20), "r": .number(8), "done": .bool(false)]),
        ])
        #expect(AutoRegulation.evaluate(entry: atFloor, state: state, catalog: .builtIn) == nil)
    }
}
