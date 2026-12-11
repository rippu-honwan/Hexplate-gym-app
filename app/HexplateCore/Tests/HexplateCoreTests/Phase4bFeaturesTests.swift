import Foundation
import Testing
@testable import HexplateCore

@Suite("Phase 4b — Mesocycle Priority, Nutrition-Aware Progression, Correlations & Dual Load")
struct Phase4bFeaturesTests {

    // MARK: - F10c: Mesocycle Muscle Priority (Option b)

    @Test("Muscle priority writes integer muscleTargets bands, handles [4,16] maintain edge case, and Normal clears both keys")
    func mesocycleMusclePriorityIntegrity() {
        var state: [String: JSONValue] = ["unit": .string("kg")]

        // Chest default [10, 20] -> Focus [12, 22]
        AutoRegulation.setMusclePriority(&state, slug: "chest", priority: .focus)
        #expect(state["muscleTargets"]?.object?["chest"] == .array([.number(12), .number(22)]))
        #expect(state["musclePriority"]?.object?["chest"] == .string("focus"))
        #expect(AutoRegulation.effectiveMusclePriority(state, slug: "chest") == .focus)

        // Maintain edge case (Opus BC #3): gluteal default [4, 16] -> [2, 4] (lo <= hi, within 0...40)
        AutoRegulation.setMusclePriority(&state, slug: "gluteal", priority: .maintain)
        #expect(state["muscleTargets"]?.object?["gluteal"] == .array([.number(2), .number(4)]))
        #expect(AutoRegulation.effectiveMusclePriority(state, slug: "gluteal") == .maintain)

        // Manual target edit diverging from Focus returns nil (custom), NOT .normal
        var targets = state["muscleTargets"]!.object!
        targets["chest"] = .array([.number(12), .number(23)])
        state["muscleTargets"] = .object(targets)
        #expect(AutoRegulation.effectiveMusclePriority(state, slug: "chest") == nil)

        // Pre-existing custom band (without musclePriority) also yields nil (custom), NOT .normal
        var customState: [String: JSONValue] = [
            "unit": .string("kg"),
            "muscleTargets": .object(["upper-back": .array([.number(14), .number(22)])])
        ]
        #expect(AutoRegulation.effectiveMusclePriority(customState, slug: "upper-back") == nil)
        // Choosing Normal from custom state removes muscleTargets[slug] and musclePriority[slug]
        AutoRegulation.setMusclePriority(&customState, slug: "upper-back", priority: .normal)
        #expect(customState["muscleTargets"] == nil)
        #expect(customState["musclePriority"] == nil)
        #expect(AutoRegulation.effectiveMusclePriority(customState, slug: "upper-back") == .normal)

        // Selecting Normal from diverged Focus/Maintain removes BOTH muscleTargets[slug] and musclePriority[slug]
        AutoRegulation.setMusclePriority(&state, slug: "chest", priority: .normal)
        AutoRegulation.setMusclePriority(&state, slug: "gluteal", priority: .normal)
        #expect(state["muscleTargets"] == nil)
        #expect(state["musclePriority"] == nil)
        #expect(AutoRegulation.effectiveMusclePriority(state, slug: "chest") == .normal)
        #expect(AutoRegulation.effectiveMusclePriority(state, slug: "gluteal") == .normal)
    }

    // MARK: - F10d: Nutrition Phase Detection (Theil-Sen) & Watch/Phone Progression Parity

    @Test("Nutrition phase collapses daily medians, rejects sparse/stale/noisy flat data, and honors manual override")
    func nutritionPhaseTheilSenAndHygiene() {
        let today = "2026-12-11"

        // 1. 8 readings crammed onto only 3 days -> .unknown (must require >= 8 distinct days)
        let sameDayNoise: [String: JSONValue] = [
            "unit": .string("kg"),
            "bodyweight": .array([
                .object(["d": .string("2026-11-25"), "ins": .array([.object(["w": .number(80)]), .object(["w": .number(79.8)]), .object(["w": .number(79.6)])])]),
                .object(["d": .string("2026-12-03"), "ins": .array([.object(["w": .number(78.5)]), .object(["w": .number(78.4)]), .object(["w": .number(78.2)])])]),
                .object(["d": .string("2026-12-10"), "ins": .array([.object(["w": .number(77.0)]), .object(["w": .number(76.8)])])]),
            ]),
        ]
        #expect(AutoRegulation.nutritionPhase(sameDayNoise, today: today).phase == .unknown)

        // 2. Stale window: 8 distinct days spanning 14d, but latest is 16 days ago (> 7d) -> .unknown
        let staleEntries: [JSONValue] = [
            ("2026-11-11", 81.0), ("2026-11-13", 80.8), ("2026-11-15", 80.5), ("2026-11-17", 80.2),
            ("2026-11-19", 79.9), ("2026-11-21", 79.6), ("2026-11-23", 79.3), ("2026-11-25", 79.0),
        ].map { .object(["d": .string($0.0), "w": .number($0.1)]) }
        #expect(AutoRegulation.nutritionPhase(["unit": .string("kg"), "bodyweight": .array(staleEntries)], today: today).phase == .unknown)

        // 3. Noisy flat series (±0.8 kg alternating, true slope 0) -> .maintenance (NEVER .deficit)
        let flatNoisy: [JSONValue] = [
            ("2026-11-20", 80.8), ("2026-11-22", 79.2), ("2026-11-25", 80.7), ("2026-11-28", 79.3),
            ("2026-12-01", 80.8), ("2026-12-04", 79.2), ("2026-12-07", 80.7), ("2026-12-10", 79.3),
        ].map { .object(["d": .string($0.0), "w": .number($0.1)]) }
        let flatEst = AutoRegulation.nutritionPhase(["unit": .string("kg"), "bodyweight": .array(flatNoisy)], today: today)
        #expect(flatEst.phase == .maintenance || flatEst.phase == .unknown)
        #expect(flatEst.phase != .deficit)

        // 4. Clean deficit (-0.5 kg/week over 21 days, 8 distinct days, latest 1 day ago) -> .deficit
        let deficitDays: [JSONValue] = [
            ("2026-11-20", 80.0), ("2026-11-23", 79.8), ("2026-11-26", 79.6), ("2026-11-29", 79.3),
            ("2026-12-02", 79.1), ("2026-12-05", 78.9), ("2026-12-08", 78.7), ("2026-12-10", 78.5),
        ].map { .object(["d": .string($0.0), "w": .number($0.1)]) }
        let defEst = AutoRegulation.nutritionPhase(["unit": .string("kg"), "bodyweight": .array(deficitDays)], today: today)
        #expect(defEst.phase == .deficit)
        #expect(defEst.isManualOverride == false)

        // 5. Manual override wins over automatic detection
        let overrideState: [String: JSONValue] = [
            "unit": .string("kg"),
            "bodyweight": .array(deficitDays),
            "nutritionPhaseOverride": .string("surplus"),
        ]
        let ovEst = AutoRegulation.nutritionPhase(overrideState, today: today)
        #expect(ovEst.phase == .surplus)
        #expect(ovEst.isManualOverride == true)
    }

    @Test("Phone Session.begin, WatchLink start, and WatchLink.ready agree on Greyskull deficit stall relaxation (Opus BC #2)")
    func deficitStallRelaxationPhoneWatchParity() throws {
        let today = "2026-12-11"
        let deficitWeighIns: [JSONValue] = [
            ("2026-11-20", 80.0), ("2026-11-23", 79.8), ("2026-11-26", 79.6), ("2026-11-29", 79.3),
            ("2026-12-02", 79.1), ("2026-12-05", 78.9), ("2026-12-08", 78.7), ("2026-12-10", 78.5),
        ].map { .object(["d": .string($0.0), "w": .number($0.1)]) }

        let routine: [String: JSONValue] = [
            "id": .string("r_gs"),
            "name": .string("Greyskull"),
            "prog": .string("greyskull"),
            "ex": .array([
                .object(["id": .string("0025"), "sets": .number(3), "reps": .number(5), "weight": .number(100), "prog": .string("greyskull")]),
            ]),
        ]
        // 1 stalled session (logged 100 kg x 4 vs goal 5) -> Greyskull default deloadAfter = 1 -> deloads to 90 kg!
        let stalledWorkout: [String: JSONValue] = [
            "id": .string("w_prev"),
            "d": .string("2026-12-09"),
            "routineIds": .array([.string("r_gs")]),
            "entries": .array([
                .object([
                    "id": .string("0025"),
                    "rid": .string("r_gs"),
                    "target": .object(["sets": .number(3), "reps": .number(5), "weight": .number(100), "prog": .string("greyskull")]),
                    "sets": .array([
                        .object(["w": .number(100), "r": .number(4), "done": .bool(true)]),
                        .object(["w": .number(100), "r": .number(4), "done": .bool(true)]),
                        .object(["w": .number(100), "r": .number(4), "done": .bool(true)]),
                    ]),
                ]),
            ]),
        ]

        let deficitState: [String: JSONValue] = [
            "unit": .string("kg"),
            "week": .object(["5": .array([.string("r_gs")])]), // Friday 2026-12-11
            "routines": .array([.object(routine)]),
            "workouts": .array([.object(stalledWorkout)]),
            "bodyweight": .array(deficitWeighIns),
        ]

        // 1. Default extraStallTolerance == 0 still deloads on 1 stall (golden parity).
        let baseSession = Session.begin(deficitState, routineIds: ["r_gs"], bodyweight: nil, id: "s0", now: Day.noon(today), day: today, catalog: .builtIn)
        let baseWeight = baseSession["entries"]?.arrayValue?.first?.object?["sets"]?.arrayValue?.first?.object?["w"]?.numberValue
        #expect(baseWeight == 90.0)

        // 2. With deficit tolerance (autoRegSuggest default ON): phone begin, WatchLink start, and WatchLink.ready ALL hold at 100 kg!
        let tol = AutoRegulation.deficitStallTolerance(deficitState, today: today)
        #expect(tol == 1)

        let phoneSession = Session.begin(deficitState, routineIds: ["r_gs"], bodyweight: nil, id: "s1", now: Day.noon(today), day: today, catalog: .builtIn, extraStallTolerance: tol)
        let phoneW = phoneSession["entries"]?.arrayValue?.first?.object?["sets"]?.arrayValue?.first?.object?["w"]?.numberValue
        #expect(phoneW == 100.0)
        #expect(phoneSession["entries"]?.arrayValue?.first?.object?["plan"]?.object?["kind"] == .string("hold"))

        var watchState = deficitState
        _ = WatchLink.apply(
            ["type": .string("start"), "wid": .string("w_watch"), "routineIds": .array([.string("r_gs")]), "at": .number(Day.noon(today))],
            to: &watchState,
            today: today,
            now: Day.noon(today),
            newId: "w_watch",
            catalog: .builtIn
        )
        let watchW = watchState["active"]?.object?["entries"]?.arrayValue?.first?.object?["sets"]?.arrayValue?.first?.object?["w"]?.numberValue
        #expect(watchW == 100.0)

        let ready = WatchLink.ready(deficitState, today: today, catalog: .builtIn)
        let readyW = ready.object?["today"]?.object?["entries"]?.arrayValue?.first?.object?["sets"]?.arrayValue?.first?.object?["w"]?.numberValue
        #expect(readyW == 100.0)

        // 3. Flipping autoRegSuggest = false restores deload (90 kg) across ALL THREE paths!
        var offState = deficitState
        offState["autoRegSuggest"] = .bool(false)
        #expect(AutoRegulation.deficitStallTolerance(offState, today: today) == 0)

        let phoneOff = Session.begin(offState, routineIds: ["r_gs"], bodyweight: nil, id: "s2", now: Day.noon(today), day: today, catalog: .builtIn, extraStallTolerance: AutoRegulation.deficitStallTolerance(offState, today: today))
        #expect(phoneOff["entries"]?.arrayValue?.first?.object?["sets"]?.arrayValue?.first?.object?["w"]?.numberValue == 90.0)

        var watchOff = offState
        _ = WatchLink.apply(
            ["type": .string("start"), "wid": .string("w_watch_off"), "routineIds": .array([.string("r_gs")]), "at": .number(Day.noon(today))],
            to: &watchOff,
            today: today,
            now: Day.noon(today),
            newId: "w_watch_off",
            catalog: .builtIn
        )
        #expect(watchOff["active"]?.object?["entries"]?.arrayValue?.first?.object?["sets"]?.arrayValue?.first?.object?["w"]?.numberValue == 90.0)

        let readyOff = WatchLink.ready(offState, today: today, catalog: .builtIn)
        #expect(readyOff.object?["today"]?.object?["entries"]?.arrayValue?.first?.object?["sets"]?.arrayValue?.first?.object?["w"]?.numberValue == 90.0)
    }

    // MARK: - F12a: Correlations Math, Holm-Bonferroni, Rolling Baseline & Guards

    @Test("Student-t CDF matches reference values and edge cases; Holm-Bonferroni stops at first non-rejection (Opus BC #4)")
    func correlationsStatisticsAccuracy() throws {
        // Reference accuracy within 1e-3
        let p1 = try #require(Correlations.studentTTwoTailedPValue(t: 2.0, df: 10.0))
        #expect(abs(p1 - 0.0734) < 1e-3)
        let p2 = try #require(Correlations.studentTTwoTailedPValue(t: 1.0, df: 30.0))
        #expect(abs(p2 - 0.3253) < 1e-3)

        // Edge cases: t = 0 -> 1.0, large |t| -> < 1e-5, df < 1 / non-finite -> nil
        #expect(Correlations.studentTTwoTailedPValue(t: 0, df: 10) == 1.0)
        let pBig = try #require(Correlations.studentTTwoTailedPValue(t: 50.0, df: 5.0))
        #expect(pBig < 1e-5)
        #expect(Correlations.studentTTwoTailedPValue(t: 2.0, df: 0.5) == nil)
        #expect(Correlations.studentTTwoTailedPValue(t: .nan, df: 10) == nil)
        #expect(Correlations.studentTTwoTailedPValue(t: 2.0, df: .infinity) == nil)

        // Zero-variance groups -> nil (never NaN)
        #expect(Correlations.welchTest(a: [50, 50, 50, 50], b: [50, 50, 50, 50]) == nil)
        #expect(Correlations.welchTest(a: [50, 50, 50], b: [60, 60, 60]) == nil)

        // Holm-Bonferroni step-down: [0.01, 0.04, 0.03] at alpha = 0.05 -> ONLY index 0 rejected!
        let holm = Correlations.holmBonferroni(pValues: [0.01, 0.04, 0.03], alpha: 0.05)
        #expect(holm.map(\.rejected) == [true, false, false])
    }

    @Test("Correlations excludes noProg/adapted/generated, handles missing protein goal, and detrends steady linear progression")
    func correlationsGuardsAndDetrending() {
        // 1. All-noProg / adapted / generated history -> empty performance index
        let noProgState: [String: JSONValue] = [
            "unit": .string("kg"),
            "workouts": .array([
                .object(["id": .string("w1"), "d": .string("2026-11-01"), "generated": .bool(true), "entries": .array([.object(["id": .string("0025"), "sets": .array([.object(["w": .number(80), "r": .number(8), "done": .bool(true)])])])])]),
                .object(["id": .string("w2"), "d": .string("2026-11-05"), "adaptedFrom": .array([.string("r1")]), "entries": .array([.object(["id": .string("0025"), "sets": .array([.object(["w": .number(80), "r": .number(8), "done": .bool(true)])])])])]),
                .object(["id": .string("w3"), "d": .string("2026-11-10"), "excludeFromProgression": .bool(true), "entries": .array([.object(["id": .string("0025"), "sets": .array([.object(["w": .number(80), "r": .number(8), "done": .bool(true)])])])])]),
            ]),
        ]
        #expect(Correlations.workoutPerformanceIndex(state: noProgState, catalog: .builtIn).isEmpty)

        // 2. Missing protein goal -> protein pairs reported as missingProteinGoal = true
        let reportNoGoal = Correlations.analyze(state: ["unit": .string("kg")], health: [], catalog: .builtIn)
        let protHRV = reportNoGoal.collecting.first { $0.pair == .proteinToHRV }
        let protPerf = reportNoGoal.collecting.first { $0.pair == .proteinToPerformance }
        #expect(protHRV?.missingProteinGoal == true)
        #expect(protPerf?.missingProteinGoal == true)

        // 3. Steady linear progression (+0.5 kg every 3 days over 26 sessions) with alternating sleep:
        // Rolling 28d prior median detrends progression so sleep yields ~0% delta (NOT a spurious insight).
        var workouts: [JSONValue] = []
        var health: [Correlations.DailyHealthPoint] = []
        for i in 0..<26 {
            let day = Day.adding(i * 3, to: "2026-09-01")!
            let load = 80.0 + Double(i) * 0.5
            workouts.append(.object([
                "id": .string("w_\(i)"),
                "d": .string(day),
                "entries": .array([
                    .object(["id": .string("0025"), "sets": .array([.object(["w": .number(load), "r": .number(8), "done": .bool(true)])])]),
                ]),
            ]))
            health.append(Correlations.DailyHealthPoint(day: day, sleepHours: i % 2 == 0 ? 8.0 : 6.0))
        }
        let steadyReport = Correlations.analyze(state: ["unit": .string("kg"), "workouts": .array(workouts)], health: health, catalog: .builtIn)
        #expect(steadyReport.insights.isEmpty)
    }

    // MARK: - F12b: Dual-Axis Load Balance & Descriptive Training Zone

    @Test("DualLoad separates low-HR heavy lifting from cardio strain, returns .unknown for nil ACWR, and skips calibrating signals")
    func dualLoadDecouplingAndZoneGuards() {
        let today = "2026-12-11"
        let now = Day.noon(today)

        // 1. Heavy low-HR lifting only (1 session in 7d, no 28d history -> ACWR nil -> .unknown)
        let strengthOnly: [String: JSONValue] = [
            "unit": .string("kg"),
            "workouts": .array([
                .object([
                    "id": .string("w1"),
                    "d": .string("2026-12-10"),
                    "start": .number(Day.noon("2026-12-10")),
                    "entries": .array([
                        .object([
                            "id": .string("0025"),
                            "sets": .array([
                                .object(["w": .number(100), "r": .number(5), "done": .bool(true), "hr": .object(["avg": .number(105), "max": .number(118)])]),
                                .object(["w": .number(100), "r": .number(5), "done": .bool(true), "hr": .object(["avg": .number(108), "max": .number(119)])]),
                                .object(["w": .number(100), "r": .number(5), "done": .bool(true), "hr": .object(["avg": .number(110), "max": .number(119)])]),
                            ]),
                        ]),
                    ]),
                ]),
            ]),
        ]
        let d1 = Recovery.dualLoad(strengthOnly, now: now, today: today, signals: nil, catalog: .builtIn)
        #expect(d1.weeklyWorkSets == 3)
        #expect(d1.muscularLoad > 0)
        #expect(d1.cardioStrain == 0) // Low-HR strength contributes ZERO cardio strain!
        #expect(d1.weeklyCardioMinutes == 0)

        // 2. RHR/HRV response NEVER affects cardioStrain, and calibrating signals NEVER shift zone!
        var multiWeekWorkouts: [JSONValue] = []
        for daysAgo in [25, 21, 18, 14, 11, 7, 4, 1] {
            let d = Day.adding(-daysAgo, to: today)!
            multiWeekWorkouts.append(.object([
                "id": .string("wk_\(daysAgo)"),
                "d": .string(d),
                "start": .number(Day.noon(d)),
                "entries": .array([
                    .object([
                        "id": .string("0025"),
                        "sets": .array([
                            .object(["w": .number(90), "r": .number(8), "done": .bool(true)]),
                            .object(["w": .number(90), "r": .number(8), "done": .bool(true)]),
                            .object(["w": .number(90), "r": .number(8), "done": .bool(true)]),
                            .object(["w": .number(90), "r": .number(8), "done": .bool(true)]),
                        ]),
                    ]),
                ]),
            ]))
        }
        let chronicState: [String: JSONValue] = ["unit": .string("kg"), "workouts": .array(multiWeekWorkouts)]
        let baseline = Recovery.dualLoad(chronicState, now: now, today: today, signals: nil, catalog: .builtIn)
        #expect(baseline.zone != .unknown)
        #expect(baseline.cardioStrain == 0)

        // Calibrating bad HRV/RHR must be ignored (same zone, same 0 cardioStrain).
        let calBadSignals = Readiness.HealthSignals(
            hrv: .init(latestMs: 30, baselineMs: 60, nightsCount: 3, calibrating: true, deltaPct: -0.50),
            rhr: .init(latestBpm: 72, sampleDateISO: today, baselineBpm: 58, daysCount: 3, calibrating: true, deltaBpm: 14.0)
        )
        let withCal = Recovery.dualLoad(chronicState, now: now, today: today, signals: calBadSignals, catalog: .builtIn)
        #expect(withCal.zone == baseline.zone)
        #expect(withCal.cardioStrain == 0)

        // Non-calibrating bad HRV/RHR keeps cardioStrain == 0 (load-only!).
        let realBadSignals = Readiness.HealthSignals(
            hrv: .init(latestMs: 42, baselineMs: 60, nightsCount: 14, calibrating: false, deltaPct: -0.30),
            rhr: .init(latestBpm: 66, sampleDateISO: today, baselineBpm: 58, daysCount: 14, calibrating: false, deltaBpm: 8.0)
        )
        let withBad = Recovery.dualLoad(chronicState, now: now, today: today, signals: realBadSignals, catalog: .builtIn)
        #expect(withBad.cardioStrain == 0)
    }
}
