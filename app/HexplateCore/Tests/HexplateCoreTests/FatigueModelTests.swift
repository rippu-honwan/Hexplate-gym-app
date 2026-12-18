import Foundation
import XCTest
@testable import HexplateCore

final class FatigueModelTests: XCTestCase {
    typealias Object = [String: JSONValue]
    private let catalog = ExerciseCatalog.builtIn

    // MARK: - Golden Fixture Decoders (R4)

    private struct GoldenFile: Decodable {
        let version: Int
        let cases: [GoldenCase]
    }

    private struct GridCheck: Decodable {
        let tau_f: Double
        let h: Double
        let beta: Double
        let k: Double
        let a_ex: [Double]
        let slope_g: Double
        let u_day: [Double]
        let objective: Double
    }

    private struct GoldenCase: Decodable {
        let name: String
        let n_obs: Int
        let n_ex: Int
        let n_sessions: Int
        let fixed_tau_f: Double?
        let use_u_day: Bool
        let lambda_base: Double
        let lambda_slope: Double
        let lambda_day: Double
        let lambda_fk: Double
        let obs_ex_idx: [Int]
        let obs_day: [Double]
        let obs_session_idx: [Int]
        let obs_weight: [Double]
        let y: [Double]
        let fast_row: [Int]
        let fast_dt_sec: [Double]
        let fast_ov_dose: [Double]
        let slow_row: [Int]
        let slow_dt_hr: [Double]
        let slow_ov_dose: [Double]
        let fixed_grid_checks: [GridCheck]
        let optimum: GridCheck
    }

    // R4: Python <-> Swift golden parity across interior, NNLS k==0 boundary, and fixed-tau_f cases.
    func testGoldenSolverParityAgainstPythonReference() throws {
        let url = try XCTUnwrap(Bundle.module.url(forResource: "fatigue-solver-golden", withExtension: "json", subdirectory: "Fixtures"))
        let golden = try JSONDecoder().decode(GoldenFile.self, from: Data(contentsOf: url))
        XCTAssertEqual(golden.cases.count, 3)

        for c in golden.cases {
            let design = FatigueModel.CoreDesign(
                nObs: c.n_obs,
                nEx: c.n_ex,
                nSessions: c.n_sessions,
                obsExIdx: c.obs_ex_idx,
                obsDay: c.obs_day,
                obsSessionIdx: c.obs_session_idx,
                obsWeight: c.obs_weight,
                y: c.y,
                fastRow: c.fast_row,
                fastDtSec: c.fast_dt_sec,
                fastOvDose: c.fast_ov_dose,
                slowRow: c.slow_row,
                slowDtHr: c.slow_dt_hr,
                slowOvDose: c.slow_ov_dose
            )

            // (a) Inner fixed-(tau_f, h) solves <= 1e-8 abs/rel
            for g in c.fixed_grid_checks {
                let res = try XCTUnwrap(FatigueModel.solveFixedKernel(
                    design: design,
                    tauF: g.tau_f,
                    h: g.h,
                    useUDay: c.use_u_day,
                    lambdaBase: c.lambda_base,
                    lambdaSlope: c.lambda_slope,
                    lambdaDay: c.lambda_day,
                    lambdaFK: c.lambda_fk
                ), "Fixed grid solve nil for \(c.name)")

                XCTAssertEqual(res.beta, g.beta, accuracy: max(1e-8, 1e-8 * abs(g.beta)), "\(c.name) beta")
                XCTAssertEqual(res.k, g.k, accuracy: max(1e-8, 1e-8 * abs(g.k)), "\(c.name) k")
                XCTAssertEqual(res.slopeG, g.slope_g, accuracy: max(1e-8, 1e-8 * abs(g.slope_g)), "\(c.name) slope_g")
                XCTAssertEqual(res.objective, g.objective, accuracy: max(1e-8, 1e-8 * abs(g.objective)), "\(c.name) obj")
                XCTAssertEqual(res.aEx.count, g.a_ex.count)
                for (actual, expected) in zip(res.aEx, g.a_ex) {
                    XCTAssertEqual(actual, expected, accuracy: max(1e-8, 1e-8 * abs(expected)), "\(c.name) a_ex")
                }
                XCTAssertEqual(res.uDay.count, g.u_day.count)
                for (actual, expected) in zip(res.uDay, g.u_day) {
                    XCTAssertEqual(actual, expected, accuracy: max(1e-8, 1e-8 * abs(expected)), "\(c.name) u_day")
                }
            }

            // (b) Outer optimum tolerances: objective rel <= 1e-6, |d log tau|, |d log h| <= 1e-4, beta/k rel <= 1e-3
            let opt = try XCTUnwrap(FatigueModel.solveCore(
                design: design,
                useUDay: c.use_u_day,
                fixedTauF: c.fixed_tau_f,
                lambdaBase: c.lambda_base,
                lambdaSlope: c.lambda_slope,
                lambdaDay: c.lambda_day,
                lambdaFK: c.lambda_fk,
                refine: true,
                refineXatol: 1e-7
            ), "Outer solve nil for \(c.name)")

            let ref = c.optimum
            let objRel = abs(opt.objective - ref.objective) / max(1e-12, abs(ref.objective))
            XCTAssertLessThanOrEqual(objRel, 1e-6, "\(c.name) objective rel \(objRel)")
            if c.fixed_tau_f != nil {
                XCTAssertEqual(opt.tauF, ref.tau_f, accuracy: 1e-12, "\(c.name) fixed tau_f")
            } else {
                XCTAssertLessThanOrEqual(abs(log(opt.tauF) - log(ref.tau_f)), 1e-4, "\(c.name) log tau_f")
            }
            // When k == 0 on boundary, h is completely flat (any h gives identical objective).
            if ref.k > 1e-6 {
                XCTAssertLessThanOrEqual(abs(log(opt.h) - log(ref.h)), 1e-4, "\(c.name) log h")
                XCTAssertLessThanOrEqual(abs(opt.k - ref.k) / max(1e-9, ref.k), 1e-3, "\(c.name) k")
            } else {
                XCTAssertLessThanOrEqual(opt.k, 1e-6, "\(c.name) boundary k==0")
            }
            if ref.beta > 1e-6 {
                XCTAssertLessThanOrEqual(abs(opt.beta - ref.beta) / max(1e-9, ref.beta), 1e-3, "\(c.name) beta")
            } else {
                XCTAssertLessThanOrEqual(opt.beta, 1e-6, "\(c.name) boundary beta==0")
            }
        }
    }

    // MARK: - Synthetic Profile Builder

    private func makeSyntheticRoot(
        nSessions: Int,
        betaTrue: Double,
        kTrue: Double,
        tauTrue: Double = 150.0,
        hTrue: Double = 36.0,
        dayNoiseSd: Double = 0.02,
        obsNoiseSd: Double = 0.004,
        varyRest: Bool = true,
        includeLegacyRirOnly: Bool = false,
        seed: UInt64 = 0x51A9_2026
    ) -> Object {
        var rng = seed
        func randUniform() -> Double {
            rng = rng &* 6364136223846793005 &+ 1442695040888963407
            return Double(rng >> 11) * (1.0 / Double(1 << 53))
        }
        func randNormal() -> Double {
            let u1 = max(1e-12, randUniform())
            let u2 = randUniform()
            return sqrt(-2.0 * log(u1)) * cos(2.0 * .pi * u2)
        }

        let chestId = catalog.all.first { (catalog.muscleWeights(of: $0)["chest"] ?? 0) >= 0.9 }!.id
        let quadId = catalog.all.first { (catalog.muscleWeights(of: $0)["quadriceps"] ?? 0) >= 0.9 }!.id
        let backId = catalog.all.first { (catalog.muscleWeights(of: $0)["upper-back"] ?? 0) >= 0.9 }!.id
        let exList: [(id: String, base1RM: Double, load: Double)] = [
            (chestId, 110.0, 82.5),
            (quadId, 140.0, 105.0),
            (backId, 95.0, 72.5),
        ]

        let baseMs = Day.noon("2026-06-01")
        let restChoices: [Double] = varyRest ? [60, 90, 150, 240, 300] : [120, 125, 120, 125, 120]

        struct HistImpulse { let tSec: Double; let dose: Double; let muscles: [String: Double] }
        var impulses: [HistImpulse] = []
        var workouts: [JSONValue] = []

        for sIdx in 0..<nSessions {
            let dayOffset = Double(sIdx) * 1.5
            let startMs = baseMs + dayOffset * 86_400_000.0
            let uDay = randNormal() * dayNoiseSd
            var tCursorSec = startMs / 1000.0 + 60.0
            var entries: [JSONValue] = []

            // Train 2 exercises per session with overlapping rotation
            let chosen = [exList[sIdx % exList.count], exList[(sIdx + 1) % exList.count]]
            for ex in chosen {
                let rawMW = catalog[ex.id].map { catalog.muscleWeights(of: $0) } ?? [:]
                let sumMW = rawMW.values.reduce(0, +)
                let normMW = sumMW > 0 ? rawMW.mapValues { $0 / sumMW } : rawMW
                var setRows: [JSONValue] = []
                for setNo in 0..<4 {
                    if setNo > 0 {
                        let rest = restChoices[(sIdx * 7 + setNo * 3) % restChoices.count]
                        tCursorSec += rest + 24.0
                    } else {
                        tCursorSec += 180.0
                    }

                    // Causal fatigue F_e at tCursorSec
                    var fFast = 0.0, fSlow = 0.0
                    for imp in impulses {
                        let dtSec = tCursorSec - imp.tSec
                        if dtSec <= 0 || dtSec > 28.0 * 86400.0 { continue }
                        var ov = 0.0
                        for (m, wv) in normMW { if let o = imp.muscles[m] { ov += wv * o } }
                        if ov > 1e-9 {
                            let od = ov * imp.dose
                            if dtSec <= 3600.0 { fFast += od * exp(-dtSec / tauTrue) }
                            fSlow += od * pow(2.0, -(dtSec / 3600.0) / hTrue)
                        }
                    }

                    let logC = log(ex.base1RM) - betaTrue * fFast - kTrue * fSlow + uDay + randNormal() * obsNoiseSd
                    let cNow = exp(logC)
                    let isLimit = (setNo == 3)
                    let delta = isLimit ? 0.0 : FatigueModel.deltaSlowPrior
                    let rReal = max(1.0, (30.0 * (cNow / ex.load - 1.0) - delta).rounded())

                    var row: Object = [
                        "w": .number(ex.load),
                        "r": .number(rReal),
                        "done": .bool(true),
                        "at": .number(tCursorSec * 1000.0),
                        "startedAt": .number((tCursorSec - 24.0) * 1000.0),
                    ]
                    if includeLegacyRirOnly {
                        row["rir"] = .number(1.0)
                    } else {
                        row["stop"] = .string(isLimit ? "limit" : "slowed")
                        if isLimit { row["failure"] = .bool(true) }
                    }
                    setRows.append(.object(row))
                    impulses.append(HistImpulse(tSec: tCursorSec, dose: isLimit ? 1.0 : 0.85, muscles: rawMW))
                }
                entries.append(.object(["id": .string(ex.id), "sets": .array(setRows)]))
            }

            let iso = Day.iso(Date(timeIntervalSince1970: startMs / 1000.0))
            workouts.append(.object([
                "id": .string("w-\(sIdx)"),
                "d": .string(iso),
                "start": .number(startMs),
                "_ts": .number(startMs + 3_600_000.0),
                "entries": .array(entries),
            ]))
        }

        return [
            "unit": .string("kg"),
            "workouts": .array(workouts),
            "bodyweight": .array([.object(["d": .string("2026-06-01"), "w": .number(75.0), "t": .number(baseMs)])]),
            "customEx": .array([]),
        ]
    }

    // C1: Fair walk-forward gate — when truth has beta=k=0 + strong day effect, validated MUST be false!
    func testFairWalkForwardRejectsPureDayEffectWithoutFatigueStructure() {
        let root = makeSyntheticRoot(
            nSessions: 30,
            betaTrue: 0.0,
            kTrue: 0.0,
            dayNoiseSd: 0.08,
            obsNoiseSd: 0.005,
            seed: 0xC100_0001
        )
        let params = FatigueModel.fitStoredParams(root: root, catalog: catalog, now: Day.noon("2026-09-01"))
        XCTAssertGreaterThanOrEqual(params.nEval, 30)
        XCTAssertGreaterThanOrEqual(params.nEvalSessions, 10)
        XCTAssertFalse(params.validated, "M1 must NOT pass validation when true beta=k=0 and only day noise exists")
        // Data sufficiency met (30 sessions >= 20, multiDayPairs >= 10) -> hCalibrating exits
        XCTAssertFalse(params.hCalibrating)

        // When true slow fatigue is strictly zero with slight positive noise drift, noMeasurableMultiDay fires
        let flatRoot = makeSyntheticRoot(
            nSessions: 25,
            betaTrue: 0.03,
            kTrue: 0.0,
            dayNoiseSd: 0.0,
            obsNoiseSd: 0.0,
            seed: 0xC100_0002
        )
        let flatParams = FatigueModel.fitStoredParams(root: flatRoot, catalog: catalog, now: Day.noon("2026-09-01"))
        XCTAssertFalse(flatParams.hCalibrating)
        XCTAssertTrue(flatParams.noMeasurableMultiDay)
    }

    // R1 & R2: Unvalidated params NEVER shift AutoRegulation weight or emit kg claims; validated params unlock them.
    func testValidationGateBlocksAndUnlocksAutoRegulationAndKgClaims() {
        let benchId = "0025" // Barbell Bench Press (non-bodyweight, non-assisted)
        let now = Day.noon("2026-12-18")
        let entry: Object = [
            "id": .string(benchId),
            "target": .object(["reps": .number(8), "repsMin": .number(8), "restSec": .number(120)]),
            "sets": .array([
                .object(["w": .number(80), "r": .number(8), "done": .bool(true), "stop": .string("slowed"), "at": .number(now - 120_000)]),
                .object(["w": .number(80), "r": .number(8), "done": .bool(false)]),
                .object(["w": .number(80), "r": .number(8), "done": .bool(false)]),
            ]),
        ]
        let active: Object = ["id": .string("act"), "start": .number(now - 600_000), "entries": .array([.object(entry)])]

        // Baseline predicts lower capacity (~88 kg 1RM -> at 8 reps + 1.5 reserve recommends ~67.5 kg, capped to 75 kg = -2 steps)
        let unvalidated = FatigueModel.StoredParams(
            v: FatigueModel.solverVersion, fingerprint: "fp1",
            tauF: 150, beta: 0.04, k: 0.02, hFit: 36, deltaSlow: 1.5,
            cleanSessions: 12, hCalibrating: true, noMeasurableMultiDay: false, tauFFixed: true,
            validated: false, nEval: 15, nEvalSessions: 6, maeM1: 0.8, maeM0b: 0.9,
            tRefDay: (now / 86_400_000.0) - 10, slopeG: 0, baselines: [benchId: log(88.0)], updatedAt: now
        )
        var stateUnval: Object = ["unit": .string("kg"), "workouts": .array([])]
        stateUnval["fatigueModel"] = FatigueModel.encodeParams(unvalidated)

        // Legacy evaluate returns nil on 80x8 slowed (hit target 8 reps, RIR 1.5 > 0.5)
        XCTAssertNil(AutoRegulation.evaluate(entry: entry, state: stateUnval, catalog: catalog))
        XCTAssertNil(AutoRegulation.evaluateWithFatigue(entry: entry, active: active, state: stateUnval, now: now, catalog: catalog))

        // Unvalidated prediction has nil normalMaxKg / todayMaxKg (no kg claims!)
        let predUnval = FatigueModel.predictNextSet(entry: entry, active: active, state: stateUnval, params: unvalidated, now: now, catalog: catalog)
        XCTAssertNotNil(predUnval)
        XCTAssertNil(predUnval?.normalMaxKg)
        XCTAssertNil(predUnval?.todayMaxKg)

        // Missing baseline -> predictNextSet is nil (R2)
        let noBaseline = FatigueModel.StoredParams.prior()
        XCTAssertNil(FatigueModel.predictNextSet(entry: entry, active: active, state: ["unit": .string("kg"), "workouts": .array([])], params: noBaseline, now: now, catalog: catalog))

        // Validated unlocks model-backed weight shift (capped at ±2 steps = -5 kg -> 75 kg) AND per-exercise kg comparison
        let validated = FatigueModel.StoredParams(
            v: FatigueModel.solverVersion, fingerprint: "fp1",
            tauF: 150, beta: 0.04, k: 0.02, hFit: 36, deltaSlow: 1.5,
            cleanSessions: 30, hCalibrating: false, noMeasurableMultiDay: false, tauFFixed: false,
            validated: true, nEval: 60, nEvalSessions: 20, maeM1: 0.5, maeM0b: 0.9,
            tRefDay: (now / 86_400_000.0) - 10, slopeG: 0, baselines: [benchId: log(88.0)], updatedAt: now
        )
        var stateVal = stateUnval
        stateVal["fatigueModel"] = FatigueModel.encodeParams(validated)
        let sug = AutoRegulation.evaluateWithFatigue(entry: entry, active: active, state: stateVal, now: now, catalog: catalog)
        XCTAssertNotNil(sug)
        XCTAssertEqual(sug?.direction, .lighter)
        XCTAssertEqual(sug?.suggestedDisplayWeight ?? 0, 75.0, accuracy: 0.01) // capped at -2 steps (2.5 kg * 2)
        XCTAssertNotNil(sug?.prediction?.normalMaxKg)
        XCTAssertNotNil(sug?.prediction?.todayMaxKg)
    }

    // C3: Complete fingerprint sensitivity + two-device determinism + 40-exercise / <= 3 KB byte budget
    func testFingerprintSensitivityDeterminismAndByteBudget() throws {
        let root = makeSyntheticRoot(nSessions: 8, betaTrue: 0.03, kTrue: 0.015, seed: 0xC300)
        let fp0 = FatigueModel.fingerprint(of: root)

        // Mutate unit
        var rUnit = root; rUnit["unit"] = .string("lb")
        XCTAssertNotEqual(FatigueModel.fingerprint(of: rUnit), fp0)

        // Mutate older workout _ts (e.g. saved setStop)
        var rOldEdit = root
        var ws = rOldEdit["workouts"]?.arrayValue ?? []
        var w0 = ws[0].object ?? [:]
        w0["_ts"] = .number((w0["_ts"]?.num ?? 0) + 500)
        ws[0] = .object(w0)
        rOldEdit["workouts"] = .array(ws)
        XCTAssertNotEqual(FatigueModel.fingerprint(of: rOldEdit), fp0)

        // Mutate deleted.workouts
        var rDel = root
        rDel["deleted"] = .object(["workouts": .object(["w-old": .number(12345)])])
        XCTAssertNotEqual(FatigueModel.fingerprint(of: rDel), fp0)

        // Mutate bodyweight
        var rBW = root
        rBW["bodyweight"] = .array([.object(["d": .string("2026-06-01"), "w": .number(80.5), "t": .number(1000)])])
        XCTAssertNotEqual(FatigueModel.fingerprint(of: rBW), fp0)

        // Mutate customEx
        var rCustom = root
        rCustom["customEx"] = .array([.object(["id": .string("cx1"), "_ts": .number(999), "eq": .string("cable")])])
        XCTAssertNotEqual(FatigueModel.fingerprint(of: rCustom), fp0)

        // Two-device determinism: identical outputs apart from updatedAt
        let pA = FatigueModel.fitStoredParams(root: root, catalog: catalog, now: 1000)
        let pB = FatigueModel.fitStoredParams(root: root, catalog: catalog, now: 9999)
        XCTAssertEqual(pA.fingerprint, pB.fingerprint)
        XCTAssertEqual(pA.tauF, pB.tauF)
        XCTAssertEqual(pA.beta, pB.beta)
        XCTAssertEqual(pA.k, pB.k)
        XCTAssertEqual(pA.hFit, pB.hFit)
        XCTAssertEqual(pA.baselines, pB.baselines)
        XCTAssertEqual(pA.maeM1, pB.maeM1)
        XCTAssertEqual(pA.maeM0b, pB.maeM0b)

        // Worst-case byte budget: 40 UUID-length custom IDs <= 3 KB
        var bigBaselines: [String: Double] = [:]
        for i in 0..<FatigueModel.maxStoredBaselines {
            bigBaselines["custom-\(String(format: "%08x", i))-1111-2222-3333-444455556666"] = 4.6052
        }
        let maxStored = FatigueModel.StoredParams(
            v: FatigueModel.solverVersion, fingerprint: fp0,
            tauF: 150.25, beta: 0.031234, k: 0.014567, hFit: 38.5, deltaSlow: 1.5,
            cleanSessions: 120, hCalibrating: false, noMeasurableMultiDay: false, tauFFixed: false,
            validated: true, nEval: 320, nEvalSessions: 40, maeM1: 0.5123, maeM0b: 0.8912,
            tRefDay: 20600.5, slopeG: 0.001234, baselines: bigBaselines, updatedAt: 1_734_500_000_000
        )
        let bytes = try JSONEncoder().encode(maxStored)
        XCTAssertLessThanOrEqual(bytes.count, 3072, "Worst-case StoredParams exceeded 3 KB: \(bytes.count) bytes")
    }

    // C4: Prior magnitude continuity vs legacy Recovery.fatigue on a representative 1-week schedule at 24h and 48h
    // + 3-set Limit sanity test (10-25% rep drop) + no ACWR distortion.
    func testPriorMagnitudeContinuityAndThreeSetSanity() {
        let chestId = catalog.all.first { (catalog.muscleWeights(of: $0)["chest"] ?? 0) >= 0.9 }!.id
        let quadId = catalog.all.first { (catalog.muscleWeights(of: $0)["quadriceps"] ?? 0) >= 0.9 }!.id
        let dayMs = 86_400_000.0
        let lastSessionMs = Day.noon("2026-12-16")

        // Steady 4-week history (12 sets/wk per main muscle = 2 sessions x 6 sets, 3.5d apart) so legacy ACWR gain == 1.0
        var workouts: [Object] = []
        for weekAgo in stride(from: 3, through: 0, by: -1) {
            for half in [3.5, 0.0] {
                for (dOff, exId) in [(1.0, chestId), (0.0, quadId)] {
                    let ts = lastSessionMs - (Double(weekAgo) * 7.0 + half + dOff) * dayMs
                    let rows: [JSONValue] = (0..<6).map { s in
                        .object([
                            "w": .number(80), "r": .number(8), "done": .bool(true),
                            "stop": .string("limit"), "failure": .bool(true),
                            "at": .number(ts + Double(s) * 150_000.0),
                        ])
                    }
                    workouts.append([
                        "id": .string("w-\(weekAgo)-\(Int(half * 10))-\(exId)"),
                        "d": .string(Day.iso(Date(timeIntervalSince1970: ts / 1000.0))),
                        "start": .number(ts),
                        "entries": .array([.object(["id": .string(exId), "sets": .array(rows)])]),
                    ])
                }
            }
        }

        for hoursAfter in [24.0, 48.0] {
            let now = lastSessionMs + hoursAfter * 3_600_000.0
            let legacy = Recovery.fatigue(workouts, now: now, unit: "kg", bodyweightKg: 75, catalog: catalog)
            let modern = Recovery.loadSummary(workouts, now: now, unit: "kg", bodyweightKg: 75, params: .prior(), catalog: catalog)
            for slug in ["chest", "quadriceps"] {
                let l = legacy[slug] ?? 0
                let m = modern.muscles[slug]?.fatigue ?? 0
                XCTAssertEqual(m, l, accuracy: 0.15, "Prior continuity drift at \(hoursAfter)h for \(slug): modern=\(m) vs legacy=\(l)")
            }
        }

        // 3 Limit sets at 120s rest sanity check: predicted rep drop on an 8-rep load lies in [10%, 25%]
        let base1RM = 100.0
        let load8 = base1RM / (1.0 + 8.0 / 30.0)
        let fFastBeforeSet3 = FatigueModel.betaPrior * (exp(-240.0 / FatigueModel.tauFPrior) + exp(-120.0 / FatigueModel.tauFPrior))
        let fSlowBeforeSet3 = FatigueModel.kPrior * 2.0
        let cSet3 = base1RM * exp(-(fFastBeforeSet3 + fSlowBeforeSet3))
        let repsSet3 = 30.0 * (cSet3 / load8 - 1.0)
        let dropFrac = (8.0 - repsSet3) / 8.0
        XCTAssertGreaterThanOrEqual(dropFrac, 0.10, "3-set rep drop too small: \(dropFrac)")
        XCTAssertLessThanOrEqual(dropFrac, 0.25, "3-set rep drop too large: \(dropFrac)")
    }

    // Legacy RIR exclusion, Pain exclusion, pre-outcome r > 12 retention, narrow rest fixes tau_f
    func testCleanBoundaryPreOutcomeRetentionAndFixedTauUnderNarrowRest() {
        // Legacy RIR-only workouts produce 0 clean sessions -> stays at prior
        let legacyRoot = makeSyntheticRoot(nSessions: 12, betaTrue: 0.03, kTrue: 0.015, includeLegacyRirOnly: true, seed: 0x1111)
        let legacyParams = FatigueModel.fitStoredParams(root: legacyRoot, catalog: catalog, now: Day.noon("2026-12-01"))
        XCTAssertEqual(legacyParams.cleanSessions, 0)
        XCTAssertEqual(legacyParams.beta, FatigueModel.betaPrior)
        XCTAssertTrue(legacyParams.hCalibrating)

        // Narrow rest variance fixes tau_f to tauFPrior
        let narrowRoot = makeSyntheticRoot(nSessions: 10, betaTrue: 0.03, kTrue: 0.015, varyRest: false, seed: 0x2222)
        let narrowParams = FatigueModel.fitStoredParams(root: narrowRoot, catalog: catalog, now: Day.noon("2026-12-01"))
        XCTAssertTrue(narrowParams.tauFFixed)
        XCTAssertEqual(narrowParams.tauF, FatigueModel.tauFPrior, accuracy: 1e-9)

        // Pre-outcome eligibility retains realized r > 12 sets when exercise median reps <= 12
        let chestId = catalog.all.first { (catalog.muscleWeights(of: $0)["chest"] ?? 0) >= 0.9 }!.id
        let baseMs = Day.noon("2026-12-01")
        let sets: [JSONValue] = [
            .object(["w": .number(80), "r": .number(8), "done": .bool(true), "stop": .string("limit"), "at": .number(baseMs)]),
            .object(["w": .number(80), "r": .number(8), "done": .bool(true), "stop": .string("limit"), "at": .number(baseMs + 150_000)]),
            .object(["w": .number(60), "r": .number(15), "done": .bool(true), "stop": .string("limit"), "at": .number(baseMs + 300_000)]), // r > 12 retained!
            .object(["w": .number(90), "r": .number(4), "done": .bool(true), "stop": .string("pain"), "at": .number(baseMs + 450_000)]),   // pain excluded!
        ]
        let root: Object = [
            "unit": .string("kg"),
            "workouts": .array([
                .object(["id": .string("w1"), "d": .string("2026-12-01"), "start": .number(baseMs), "entries": .array([.object(["id": .string(chestId), "sets": .array(sets)])])]),
            ]),
        ]
        let params = FatigueModel.fitStoredParams(root: root, catalog: catalog, now: baseMs + 3_600_000)
        XCTAssertEqual(params.cleanSessions, 1)
    }

    // C2: Bounded compute guard — full fitStoredParams (including block walk-forward) on 150 sessions < 5.0 s in debug
    func testPerformanceGuard150SessionsUnderFiveSeconds() {
        let root = makeSyntheticRoot(nSessions: 150, betaTrue: 0.032, kTrue: 0.015, varyRest: true, seed: 0xC200_0150)
        let start = CFAbsoluteTimeGetCurrent()
        let params = FatigueModel.fitStoredParams(root: root, catalog: catalog, now: Day.noon("2027-03-01"), checkCancellation: false)
        let elapsed = CFAbsoluteTimeGetCurrent() - start
        XCTAssertEqual(params.cleanSessions, 150)
        XCTAssertLessThan(elapsed, 5.0, "150-session fitStoredParams + walk-forward took \(elapsed)s (limit 5.0s)")
    }
}
