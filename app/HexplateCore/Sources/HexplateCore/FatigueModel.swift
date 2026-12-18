import Foundation

/// Personal mechanical fatigue model (Stage 2: Formula A + Formula B).
///
/// - Formula A converts observable effort outcomes (`Easy`, `Slowed`, `Limit`, `Pain/Form`, plus
///   within-session Watch `vel.loss` and causal prior Epley anchors) into mechanical dose `d_s`
///   and pre-outcome-selected log-capacity observations (`+0.5`-rep continuity correction). Legacy
///   numeric RIR/RPE ratings never enter capacity observations.
/// - Formula B models per-muscle mechanical fatigue as a two-compartment exponential kernel
///   (`fast` minutes + `slow` hours/days) plus a Ridge-shrunk per-session readiness intercept
///   `u_day`, solved via exact Schur-complement Cholesky projection + closed-form 2x2 NNLS
///   (`beta >= 0, k >= 0`) and bounded log-space Brent refinement.
/// - Heuristic linear/log blending toward population priors keeps behavior smooth from session 0
///   while preserving per-muscle 24 h / 30 h / 48 h recovery half-life priors.
/// - Model-backed weight suggestions and per-exercise kg baseline comparisons remain gated behind
///   a fair one-step-ahead block walk-forward Go/No-Go validation test (M1 vs strawman M0b, both
///   given the same causal in-session shrunk intercept).
public enum FatigueModel {
    public typealias Object = [String: JSONValue]

    // MARK: - Constants & Priors (documented assumptions in analysis/README.md)

    public static let solverVersion = 2
    public static let tauFPrior: Double = 150.0        // seconds (2.5 min)
    public static let betaPrior: Double = 0.025        // fast log-capacity cost per full-dose set
    public static let kPrior: Double = 0.015           // slow log-capacity cost per full-dose set
    public static let hRefPrior: Double = 36.0         // reference multi-day half-life (hours)
    public static let deltaSlowPrior: Double = 1.5     // Slowed reserve prior (reps)
    public static let blendSessions: Double = 20.0     // heuristic linear/log blend scale

    public static let tauBounds: (Double, Double) = (45.0, 450.0)
    public static let hBounds: (Double, Double) = (12.0, 120.0)
    public static let gridPoints: Int = 10

    public static let lambdaBase: Double = 1e-4
    public static let lambdaSlope: Double = 100.0
    public static let lambdaDay: Double = 1.0
    public static let lambdaFK: Double = 1e-3

    /// Display fatigue scale: `fatigue = 1 - exp(-F_m / fatigueDisplayScale)`.
    /// Chosen so `kPrior / fatigueDisplayScale == 0.015 / 0.12 == 1 / 8.0 == 1 / Recovery.setsPerUnit`,
    /// preserving prior-regime magnitude continuity with legacy `Recovery.fatigue` at neutral load.
    public static let fatigueDisplayScale: Double = 0.12

    public static let fastWindowSec: Double = 3600.0
    public static let slowWindowHours: Double = 7.0 * 120.0 // 35 days = max(14 d, 7 * h_max)
    public static let maxRestSec: Double = 1800.0
    public static let estSecPerRep: Double = 3.0
    public static let defaultStepSec: Double = 150.0

    public static let minTimedPairsForTau: Int = 15
    public static let minRestIQRSecForTau: Double = 45.0
    public static let minCleanSessionsForH: Int = 20
    public static let minMultiDayPairsForH: Int = 10
    public static let minCleanSessionsForBaseline: Int = 3
    public static let maxStoredBaselines: Int = 40
    public static let minEvalObsForValidation: Int = 30
    public static let minEvalSessionsForValidation: Int = 10
    public static let maxWalkForwardSessions: Int = 40
    public static let walkForwardBlockSize: Int = 8

    // MARK: - Public Types

    public struct CoreDesign: Sendable {
        public let nObs: Int
        public let nEx: Int
        public let nSessions: Int
        public let obsExIdx: [Int]
        public let obsDay: [Double]
        public let obsSessionIdx: [Int]
        public let obsWeight: [Double]
        public let y: [Double]
        public let fastRow: [Int]
        public let fastDtSec: [Double]
        public let fastOvDose: [Double]
        public let slowRow: [Int]
        public let slowDtHr: [Double]
        public let slowOvDose: [Double]

        public init(
            nObs: Int,
            nEx: Int,
            nSessions: Int,
            obsExIdx: [Int],
            obsDay: [Double],
            obsSessionIdx: [Int],
            obsWeight: [Double],
            y: [Double],
            fastRow: [Int],
            fastDtSec: [Double],
            fastOvDose: [Double],
            slowRow: [Int],
            slowDtHr: [Double],
            slowOvDose: [Double]
        ) {
            self.nObs = nObs
            self.nEx = nEx
            self.nSessions = nSessions
            self.obsExIdx = obsExIdx
            self.obsDay = obsDay
            self.obsSessionIdx = obsSessionIdx
            self.obsWeight = obsWeight
            self.y = y
            self.fastRow = fastRow
            self.fastDtSec = fastDtSec
            self.fastOvDose = fastOvDose
            self.slowRow = slowRow
            self.slowDtHr = slowDtHr
            self.slowOvDose = slowOvDose
        }
    }

    public struct CoreFitResult: Equatable, Sendable {
        public let tauF: Double
        public let h: Double
        public let beta: Double
        public let k: Double
        public let slopeG: Double
        public let aEx: [Double]
        public let uDay: [Double]
        public let objective: Double
    }

    /// Synced, compact parameter snapshot stored under `state["fatigueModel"]`.
    /// Note: `hScale` is derived from `hFit` and `cleanSessions` rather than stored redundantly.
    public struct StoredParams: Codable, Equatable, Sendable {
        public let v: Int
        public let fingerprint: String
        public let tauF: Double
        public let beta: Double
        public let k: Double
        public let hFit: Double
        public let deltaSlow: Double
        public let cleanSessions: Int
        public let hCalibrating: Bool
        public let noMeasurableMultiDay: Bool
        public let tauFFixed: Bool
        public let validated: Bool
        public let nEval: Int
        public let nEvalSessions: Int
        public let maeM1: Double
        public let maeM0b: Double
        public let tRefDay: Double
        public let slopeG: Double
        public let baselines: [String: Double]
        public let updatedAt: Double

        public var blendAlpha: Double {
            let n = Double(max(0, cleanSessions))
            return n / (n + FatigueModel.blendSessions)
        }

        /// Derived multiplier scaling per-muscle 24 / 30 / 48 h prior half-lives.
        public var hScale: Double {
            guard hFit.isFinite, hFit > 0 else { return 1.0 }
            return exp(blendAlpha * log(hFit / FatigueModel.hRefPrior))
        }

        public static func prior(fingerprint: String = "", updatedAt: Double = 0) -> StoredParams {
            StoredParams(
                v: FatigueModel.solverVersion,
                fingerprint: fingerprint,
                tauF: FatigueModel.tauFPrior,
                beta: FatigueModel.betaPrior,
                k: FatigueModel.kPrior,
                hFit: FatigueModel.hRefPrior,
                deltaSlow: FatigueModel.deltaSlowPrior,
                cleanSessions: 0,
                hCalibrating: true,
                noMeasurableMultiDay: false,
                tauFFixed: true,
                validated: false,
                nEval: 0,
                nEvalSessions: 0,
                maeM1: 0,
                maeM0b: 0,
                tRefDay: 0,
                slopeG: 0,
                baselines: [:],
                updatedAt: updatedAt
            )
        }
    }

    public struct MuscleMechanicalState: Equatable, Sendable {
        public let fFast: Double
        public let fSlow: Double
        public let fTotal: Double
        public let fatigue: Double
        public let capacityLossPct: Double
        public let lastSessionSets: Double
        public let hoursToRecovered: Double
        public let effectiveHalfLifeHours: Double
        public let calibrating: Bool
        public let noMeasurableMultiDay: Bool
    }

    public struct NextSetPrediction: Equatable, Sendable {
        public let exerciseId: String
        public let predictedReps: Double
        public let estimatedRIR: Double
        public let uDay: Double
        public let fMechanical: Double
        public let capacityLossPct: Double
        public let recommendedDisplayWeight: Double?
        public let normalMaxKg: Double?
        public let todayMaxKg: Double?
        public let isValidated: Bool
    }

    // MARK: - Per-Muscle Prior Half-Lives (R5a)

    public static func priorHalfLifeHours(for slug: String) -> Double {
        if Recovery.hours24.contains(slug) { return 24.0 }
        if Recovery.hours48.contains(slug) { return 48.0 }
        return 30.0
    }

    public static func effectiveHalfLifeHours(for slug: String, params: StoredParams) -> Double {
        let base = priorHalfLifeHours(for: slug)
        let scaled = base * params.hScale
        return min(hBounds.1, max(hBounds.0, scaled))
    }

    // MARK: - Formula A: Causal Dose & RIR-as-Output

    /// Causal mechanical dose `d_s in [0, 1]` for one completed set.
    /// Precedence: observable `stop` tag > Watch within-session `vel.loss` > causal prior Epley
    /// proximity > warmup/untagged fallback.
    public static func setDose(
        set: Object,
        reps: Double?,
        loadKg: Double,
        priorAnchor1RM: Double?,
        isWarmup: Bool
    ) -> Double {
        if let stop = EffortStop.of(set) {
            switch stop {
            case .limit: return 1.0
            case .slowed: return 0.85
            case .easy: return 0.45
            case .pain: return 0.65
            }
        }
        if !isWarmup && set["failure"] == .bool(true) {
            return 1.0
        }
        if let vel = set["vel"]?.object, let loss = Recovery.numeric(vel["loss"]), loss.isFinite, loss >= 0 {
            let clamped = min(1.0, max(0.0, loss / 0.35))
            return 0.30 + 0.70 * clamped
        }
        if let anchor = priorAnchor1RM, anchor > 0, loadKg > 0, let r = reps, r >= 1, r <= Recovery.repCap {
            let estRir = min(10.0, max(0.0, 30.0 * (anchor / loadKg - 1.0) - r))
            return Recovery.rirWeight(estRir)
        }
        if isWarmup { return 0.30 }
        if let rir = Recovery.numeric(set["rir"]) ?? Recovery.numeric(set["rpe"]).map({ 10.0 - $0 }) {
            return Recovery.rirWeight(rir)
        }
        return 0.75
    }

    /// RIR as a model output given predicted 1RM capacity, load (kg), and reps.
    public static func estimatedRIR(loadKg: Double, reps: Double, capacity1RM: Double) -> Double? {
        guard loadKg > 0, reps >= 0, capacity1RM > 0, capacity1RM.isFinite else { return nil }
        return max(0.0, 30.0 * (capacity1RM / loadKg - 1.0) - reps)
    }

    /// Clean observation tag classification (legacy numeric RIR/RPE is strictly excluded).
    private static func cleanTagDeltaAndWeight(_ set: Object, deltaSlow: Double) -> (delta: Double, weight: Double)? {
        guard !Recovery.isWarmupRow(set) else { return nil }
        if let stop = EffortStop.of(set) {
            switch stop {
            case .limit: return (0.0, 1.0)
            case .slowed: return (deltaSlow, 0.5)
            case .easy, .pain: return nil
            }
        }
        if set["failure"] == .bool(true) {
            return (0.0, 1.0)
        }
        return nil
    }

    // MARK: - Complete Deterministic Fingerprint (C3)

    /// Deterministic 64-bit FNV-1a hex fingerprint hashing every input `StoredParams` depends on:
    /// solver version, unit, live workouts `(id, _ts)`, `deleted.workouts`, `bodyweight`, and `customEx`.
    public static func fingerprint(of root: Object) -> String {
        var hash: UInt64 = 14695981039346656037
        func mix(_ s: String) {
            for b in s.utf8 {
                hash ^= UInt64(b)
                hash = hash &* 1099511628211
            }
            hash ^= 0xFF
            hash = hash &* 1099511628211
        }

        mix("v:\(solverVersion)")
        mix("unit:\(root["unit"]?.stringValue ?? "kg")")

        // Live workouts sorted by (id, _ts, start)
        let workouts = (root["workouts"]?.arrayValue ?? []).compactMap(\.object)
        let wKeys: [String] = workouts.map { w in
            let id = w["id"].map(SyncStamps.key) ?? ""
            let ts = w["_ts"]?.numberValue ?? Recovery.at(w)
            let nEntries = w["entries"]?.arrayValue?.count ?? 0
            return "w:\(id):\(Int64(ts.rounded())):\(nEntries)"
        }.sorted()
        for k in wKeys { mix(k) }

        // Deleted workout tombstones
        let delW = root["deleted"]?.object?["workouts"]?.object ?? [:]
        for id in delW.keys.sorted() {
            let ts = delW[id]?.num ?? 0
            mix("delw:\(id):\(Int64(ts.rounded()))")
        }

        // Bodyweight entries
        let bwList = (root["bodyweight"]?.arrayValue ?? []).compactMap(\.object)
        let bwKeys: [String] = bwList.map { b in
            let d = b["d"]?.stringValue ?? ""
            let w = b["w"]?.numberValue ?? b["kg"]?.numberValue ?? 0
            let t = b["t"]?.num ?? 0
            return "bw:\(d):\(Int64((w * 100).rounded())):\(Int64(t.rounded()))"
        }.sorted()
        for k in bwKeys { mix(k) }

        // Custom exercises (muscle maps and equipment)
        let custom = (root["customEx"]?.arrayValue ?? []).compactMap(\.object)
        let cKeys: [String] = custom.map { c in
            let id = c["id"].map(SyncStamps.key) ?? ""
            let ts = c["_ts"]?.num ?? 0
            let eq = c["eq"]?.stringValue ?? c["equipment"]?.stringValue ?? ""
            return "cx:\(id):\(Int64(ts.rounded())):\(eq)"
        }.sorted()
        for k in cKeys { mix(k) }

        return String(format: "%016llx", hash)
    }

    // MARK: - Resolve & Store

    public static func resolveParams(_ root: Object) -> StoredParams {
        guard let raw = root["fatigueModel"], raw != .null,
              let decoded = try? raw.decoded(as: StoredParams.self),
              decoded.v == solverVersion,
              decoded.tauF.isFinite, decoded.tauF > 0,
              decoded.beta.isFinite, decoded.beta >= 0,
              decoded.k.isFinite, decoded.k >= 0,
              decoded.hFit.isFinite, decoded.hFit > 0 else {
            return .prior()
        }
        return decoded
    }

    public static func encodeParams(_ params: StoredParams) -> JSONValue? {
        guard let data = try? JSONEncoder().encode(params),
              let val = try? JSONDecoder().decode(JSONValue.self, from: data) else {
            return nil
        }
        return val
    }

    // MARK: - Core Exact Solver (Schur Cholesky + Closed-Form 2x2 NNLS + Brent Refinement)

    /// Exact inner fixed-(tau_f, h) solve matching Python `solve_linear_full_lsq`.
    public static func solveFixedKernel(
        design: CoreDesign,
        tauF: Double,
        h: Double,
        useUDay: Bool = true,
        lambdaBase: Double = FatigueModel.lambdaBase,
        lambdaSlope: Double = FatigueModel.lambdaSlope,
        lambdaDay: Double = FatigueModel.lambdaDay,
        lambdaFK: Double = FatigueModel.lambdaFK
    ) -> CoreFitResult? {
        guard let pre = prepareNuisanceSchur(
            design: design,
            useUDay: useUDay,
            lambdaBase: lambdaBase,
            lambdaSlope: lambdaSlope,
            lambdaDay: lambdaDay
        ) else { return nil }

        let (obj, beta, k) = evalPair(pre: pre, design: design, tauF: tauF, h: h, lambdaFK: lambdaFK)
        let alpha = backSubstituteNuisance(pre: pre, design: design, tauF: tauF, h: h, beta: beta, k: k)
        let aEx = Array(alpha.prefix(design.nEx))
        let slopeG = alpha[design.nEx]
        let uDay = useUDay ? Array(alpha[(design.nEx + 1)...]) : Array(repeating: 0.0, count: design.nSessions)
        return CoreFitResult(
            tauF: tauF,
            h: h,
            beta: beta,
            k: k,
            slopeG: slopeG,
            aEx: aEx,
            uDay: uDay,
            objective: obj
        )
    }

    /// Exact two-compartment fit matching Python `fit_two_compartment` (10x10 log grid + 2-pass
    /// bounded log-space Brent refinement). Checks `Task.isCancelled` when `checkCancellation` is true.
    public static func solveCore(
        design: CoreDesign,
        useUDay: Bool = true,
        fixedTauF: Double? = nil,
        lambdaBase: Double = FatigueModel.lambdaBase,
        lambdaSlope: Double = FatigueModel.lambdaSlope,
        lambdaDay: Double = FatigueModel.lambdaDay,
        lambdaFK: Double = FatigueModel.lambdaFK,
        refine: Bool = true,
        refineXatol: Double = 1e-7,
        checkCancellation: Bool = false
    ) -> CoreFitResult? {
        guard design.nObs > 0, design.nEx > 0 else { return nil }
        guard let pre = prepareNuisanceSchur(
            design: design,
            useUDay: useUDay,
            lambdaBase: lambdaBase,
            lambdaSlope: lambdaSlope,
            lambdaDay: lambdaDay
        ) else { return nil }

        let logTauLo = log(tauBounds.0), logTauHi = log(tauBounds.1)
        let logHLo = log(hBounds.0), logHHi = log(hBounds.1)
        let tauGrid: [Double] = fixedTauF.map { [$0] } ?? (0..<gridPoints).map { i in
            exp(logTauLo + Double(i) * (logTauHi - logTauLo) / Double(gridPoints - 1))
        }
        let hGrid: [Double] = (0..<gridPoints).map { i in
            exp(logHLo + Double(i) * (logHHi - logHLo) / Double(gridPoints - 1))
        }

        // Precompute fast features once per tau_f and slow features once per h (10x faster grid!).
        let xfByTau = tauGrid.map { fastFeatures(design: design, tauF: $0) }
        let xsByH = hGrid.map { slowFeatures(design: design, h: $0) }

        var bestObj = Double.infinity
        var bestTauIdx = 0
        var bestHIdx = 0
        var bestBeta = 0.0
        var bestK = 0.0

        for (ti, xf) in xfByTau.enumerated() {
            if checkCancellation && Task.isCancelled { return nil }
            for (hi, xs) in xsByH.enumerated() {
                let (obj, b, k) = evalFeatures(pre: pre, design: design, xf: xf, xs: xs, lambdaFK: lambdaFK)
                if obj < bestObj {
                    bestObj = obj
                    bestTauIdx = ti
                    bestHIdx = hi
                    bestBeta = b
                    bestK = k
                }
            }
        }

        var bestTau = tauGrid[bestTauIdx]
        var bestH = hGrid[bestHIdx]
        var curXf = xfByTau[bestTauIdx]
        var curXs = xsByH[bestHIdx]

        if refine {
            let stepTau = (logTauHi - logTauLo) / Double(gridPoints - 1)
            let stepH = (logHHi - logHLo) / Double(gridPoints - 1)
            var curLT = log(bestTau)
            var curLH = log(bestH)

            for _ in 0..<2 {
                if checkCancellation && Task.isCancelled { return nil }
                if fixedTauF == nil {
                    let lo = max(logTauLo, curLT - stepTau)
                    let hi = min(logTauHi, curLT + stepTau)
                    let fixedXs = curXs
                    let (ltOpt, fOpt) = brentMinimize(lo: lo, hi: hi, xatol: refineXatol) { lt in
                        let xf = fastFeatures(design: design, tauF: exp(lt))
                        return evalFeatures(pre: pre, design: design, xf: xf, xs: fixedXs, lambdaFK: lambdaFK).0
                    }
                    if fOpt < bestObj {
                        curLT = ltOpt
                        bestTau = exp(curLT)
                        curXf = fastFeatures(design: design, tauF: bestTau)
                        let (obj, b, k) = evalFeatures(pre: pre, design: design, xf: curXf, xs: curXs, lambdaFK: lambdaFK)
                        bestObj = obj; bestBeta = b; bestK = k
                    }
                }

                let loH = max(logHLo, curLH - stepH)
                let hiH = min(logHHi, curLH + stepH)
                let fixedXf = curXf
                let (lhOpt, fHOpt) = brentMinimize(lo: loH, hi: hiH, xatol: refineXatol) { lh in
                    let xs = slowFeatures(design: design, h: exp(lh))
                    return evalFeatures(pre: pre, design: design, xf: fixedXf, xs: xs, lambdaFK: lambdaFK).0
                }
                if fHOpt < bestObj {
                    curLH = lhOpt
                    bestH = exp(curLH)
                    curXs = slowFeatures(design: design, h: bestH)
                    let (obj, b, k) = evalFeatures(pre: pre, design: design, xf: curXf, xs: curXs, lambdaFK: lambdaFK)
                    bestObj = obj; bestBeta = b; bestK = k
                }
            }
        }

        let alpha = backSubstituteNuisance(pre: pre, design: design, xf: curXf, xs: curXs, beta: bestBeta, k: bestK)
        guard bestObj.isFinite, bestBeta.isFinite, bestK.isFinite, alpha.allSatisfy(\.isFinite) else {
            return nil
        }
        let aEx = Array(alpha.prefix(design.nEx))
        let slopeG = alpha[design.nEx]
        let uDay = useUDay ? Array(alpha[(design.nEx + 1)...]) : Array(repeating: 0.0, count: design.nSessions)
        return CoreFitResult(
            tauF: bestTau,
            h: bestH,
            beta: bestBeta,
            k: bestK,
            slopeG: slopeG,
            aEx: aEx,
            uDay: uDay,
            objective: bestObj
        )
    }

    // MARK: - Block-Arrow Schur Complement Cholesky Internals

    /// Exploits the exact block-arrow structure of `M = A_Z^T A_Z = [[A, B], [B^T, D]]` where
    /// `A` is `(nEx + 1) x (nEx + 1)` and `D` is `nSess x nSess` strictly diagonal.
    /// Eliminating `D` reduces Cholesky factorization from `O((nEx + nSess)^3)` to `O((nEx + 1)^3)`
    /// while remaining algebraically identical to full QR/Cholesky to machine precision.
    private struct NuisanceSchur {
        let p: Int              // nEx + 1
        let nSess: Int          // useUDay ? design.nSessions : 0
        let useUDay: Bool
        let sqrtW: [Double]
        let yW: [Double]
        let dInv: [Double]      // 1 / D[s], length nSess
        let B: [Double]         // p x nSess row-major (B[r * nSess + s])
        let cholS: [Double]     // p x p lower triangular Cholesky of S = A - B D^{-1} B^T
        let vBA: [Double]       // top p entries of Z_w^T y_w
        let vBD: [Double]       // bottom nSess entries of Z_w^T y_w
        let bPerpTop: [Double]  // y_w - Z_w * alpha_0
        let bPerpNorm2: Double  // ||b_perp||^2
    }

    private static func prepareNuisanceSchur(
        design: CoreDesign,
        useUDay: Bool,
        lambdaBase: Double,
        lambdaSlope: Double,
        lambdaDay: Double
    ) -> NuisanceSchur? {
        let nObs = design.nObs
        let nEx = design.nEx
        let p = nEx + 1
        let nSess = useUDay ? design.nSessions : 0
        guard nObs > 0, p > 0 else { return nil }

        var sqrtW = Array(repeating: 1.0, count: nObs)
        var yW = Array(repeating: 0.0, count: nObs)
        var yNorm2 = 0.0
        for i in 0..<nObs {
            let w = max(0.0, design.obsWeight[i])
            let sw = sqrt(w)
            sqrtW[i] = sw
            let yv = design.y[i] * sw
            yW[i] = yv
            yNorm2 += yv * yv
        }

        var A = Array(repeating: 0.0, count: p * p)
        var B = Array(repeating: 0.0, count: p * nSess)
        var D = Array(repeating: max(lambdaDay, 1e-12), count: nSess)
        var vBA = Array(repeating: 0.0, count: p)
        var vBD = Array(repeating: 0.0, count: nSess)

        for i in 0..<nObs {
            let w = sqrtW[i] * sqrtW[i]
            let yw = yW[i] * sqrtW[i]
            let ex = design.obsExIdx[i]
            let day = design.obsDay[i]

            A[ex * p + ex] += w
            A[ex * p + nEx] += w * day
            A[nEx * p + ex] += w * day
            A[nEx * p + nEx] += w * day * day

            vBA[ex] += yw
            vBA[nEx] += yw * day

            if useUDay {
                let s = design.obsSessionIdx[i]
                D[s] += w
                B[ex * nSess + s] += w
                B[nEx * nSess + s] += w * day
                vBD[s] += yw
            }
        }

        for j in 0..<nEx { A[j * p + j] += max(lambdaBase, 1e-12) }
        A[nEx * p + nEx] += max(lambdaSlope, 1e-12)

        var dInv = Array(repeating: 0.0, count: nSess)
        for s in 0..<nSess { dInv[s] = 1.0 / D[s] }

        // S = A - B D^{-1} B^T (size p x p)
        var S = A
        if useUDay && nSess > 0 {
            for r in 0..<p {
                let rOff = r * nSess
                for c in 0...r {
                    let cOff = c * nSess
                    var dot = 0.0
                    for s in 0..<nSess {
                        dot += B[rOff + s] * dInv[s] * B[cOff + s]
                    }
                    S[r * p + c] -= dot
                    if r != c { S[c * p + r] -= dot }
                }
            }
        }

        guard let cholS = choleskyDecompose(S, n: p) else { return nil }
        let (alphaA, alphaD) = solveBlockArrow(p: p, nSess: nSess, dInv: dInv, B: B, cholS: cholS, uA: vBA, uD: vBD)

        var bPerpTop = Array(repeating: 0.0, count: nObs)
        for i in 0..<nObs {
            let ex = design.obsExIdx[i]
            var pred = alphaA[ex] + alphaA[nEx] * design.obsDay[i]
            if useUDay { pred += alphaD[design.obsSessionIdx[i]] }
            bPerpTop[i] = yW[i] - sqrtW[i] * pred
        }

        var alphaDotV = 0.0
        for j in 0..<p { alphaDotV += alphaA[j] * vBA[j] }
        for s in 0..<nSess { alphaDotV += alphaD[s] * vBD[s] }
        let bPerpNorm2 = max(0.0, yNorm2 - alphaDotV)

        return NuisanceSchur(
            p: p,
            nSess: nSess,
            useUDay: useUDay,
            sqrtW: sqrtW,
            yW: yW,
            dInv: dInv,
            B: B,
            cholS: cholS,
            vBA: vBA,
            vBD: vBD,
            bPerpTop: bPerpTop,
            bPerpNorm2: bPerpNorm2
        )
    }

    private static func solveBlockArrow(
        p: Int,
        nSess: Int,
        dInv: [Double],
        B: [Double],
        cholS: [Double],
        uA: [Double],
        uD: [Double]
    ) -> ([Double], [Double]) {
        var r = uA
        if nSess > 0 {
            for row in 0..<p {
                let off = row * nSess
                var dot = 0.0
                for s in 0..<nSess { dot += B[off + s] * dInv[s] * uD[s] }
                r[row] -= dot
            }
        }
        let xA = choleskySolve(cholS, b: r, n: p)
        var xD = Array(repeating: 0.0, count: nSess)
        if nSess > 0 {
            for s in 0..<nSess {
                var btX = 0.0
                for row in 0..<p { btX += B[row * nSess + s] * xA[row] }
                xD[s] = dInv[s] * (uD[s] - btX)
            }
        }
        return (xA, xD)
    }

    private static func fastFeatures(design: CoreDesign, tauF: Double) -> [Double] {
        var xf = Array(repeating: 0.0, count: design.nObs)
        let invTau = -1.0 / tauF
        let rows = design.fastRow
        let dts = design.fastDtSec
        let ods = design.fastOvDose
        for idx in 0..<rows.count {
            xf[rows[idx]] += ods[idx] * exp(dts[idx] * invTau)
        }
        return xf
    }

    private static func slowFeatures(design: CoreDesign, h: Double) -> [Double] {
        var xs = Array(repeating: 0.0, count: design.nObs)
        let invH = -log(2.0) / h
        let rows = design.slowRow
        let dts = design.slowDtHr
        let ods = design.slowOvDose
        for idx in 0..<rows.count {
            xs[rows[idx]] += ods[idx] * exp(dts[idx] * invH)
        }
        return xs
    }

    private static func evalPair(
        pre: NuisanceSchur,
        design: CoreDesign,
        tauF: Double,
        h: Double,
        lambdaFK: Double
    ) -> (Double, Double, Double) {
        evalFeatures(
            pre: pre,
            design: design,
            xf: fastFeatures(design: design, tauF: tauF),
            xs: slowFeatures(design: design, h: h),
            lambdaFK: lambdaFK
        )
    }

    private static func evalFeatures(
        pre: NuisanceSchur,
        design: CoreDesign,
        xf: [Double],
        xs: [Double],
        lambdaFK: Double
    ) -> (Double, Double, Double) {
        let nObs = design.nObs
        let nEx = design.nEx
        let p = pre.p
        let nSess = pre.nSess

        var xtx00 = 0.0, xtx01 = 0.0, xtx11 = 0.0
        var c0 = 0.0, c1 = 0.0
        var uA0 = Array(repeating: 0.0, count: p)
        var uA1 = Array(repeating: 0.0, count: p)
        var uD0 = Array(repeating: 0.0, count: nSess)
        var uD1 = Array(repeating: 0.0, count: nSess)

        for i in 0..<nObs {
            let sw = pre.sqrtW[i]
            let x0 = -sw * xf[i]
            let x1 = -sw * xs[i]
            xtx00 += x0 * x0
            xtx01 += x0 * x1
            xtx11 += x1 * x1

            let bp = pre.bPerpTop[i]
            c0 += x0 * bp
            c1 += x1 * bp

            let ex = design.obsExIdx[i]
            let day = design.obsDay[i]
            let swX0 = sw * x0
            let swX1 = sw * x1
            uA0[ex] += swX0
            uA1[ex] += swX1
            uA0[nEx] += swX0 * day
            uA1[nEx] += swX1 * day
            if pre.useUDay {
                let s = design.obsSessionIdx[i]
                uD0[s] += swX0
                uD1[s] += swX1
            }
        }

        // Exact block-arrow quadratic form: u^T M^{-1} u = uD^T D^{-1} uD + z^T z
        var p00 = 0.0, p01 = 0.0, p11 = 0.0
        var r0 = uA0
        var r1 = uA1
        if pre.useUDay && nSess > 0 {
            for s in 0..<nSess {
                let di = pre.dInv[s]
                let d0 = uD0[s]
                let d1 = uD1[s]
                p00 += d0 * di * d0
                p01 += d0 * di * d1
                p11 += d1 * di * d1
            }
            for row in 0..<p {
                let off = row * nSess
                var b0 = 0.0, b1 = 0.0
                for s in 0..<nSess {
                    let bdi = pre.B[off + s] * pre.dInv[s]
                    b0 += bdi * uD0[s]
                    b1 += bdi * uD1[s]
                }
                r0[row] -= b0
                r1[row] -= b1
            }
        }
        let z0 = forwardSubstitute(pre.cholS, b: r0, n: p)
        let z1 = forwardSubstitute(pre.cholS, b: r1, n: p)
        for j in 0..<p {
            p00 += z0[j] * z0[j]
            p01 += z0[j] * z1[j]
            p11 += z1[j] * z1[j]
        }

        let g00 = max(0.0, xtx00 - p00) + lambdaFK
        let g01 = xtx01 - p01
        let g11 = max(0.0, xtx11 - p11) + lambdaFK

        // Exact closed-form 2x2 NNLS over the 4 active-set faces: (+,+), (+,0), (0,+), (0,0)
        var bestBeta = 0.0
        var bestK = 0.0
        var bestQuad = 0.0

        func tryCandidate(_ b: Double, _ k: Double) {
            guard b >= 0.0, k >= 0.0, b.isFinite, k.isFinite else { return }
            let q = g00 * b * b + 2.0 * g01 * b * k + g11 * k * k - 2.0 * (c0 * b + c1 * k)
            if q < bestQuad {
                bestQuad = q
                bestBeta = b
                bestK = k
            }
        }

        let det = g00 * g11 - g01 * g01
        if det > 1e-18 {
            let b = (g11 * c0 - g01 * c1) / det
            let k = (-g01 * c0 + g00 * c1) / det
            if b >= 0.0 && k >= 0.0 { tryCandidate(b, k) }
        }
        if g00 > 1e-18 && c0 > 0.0 { tryCandidate(c0 / g00, 0.0) }
        if g11 > 1e-18 && c1 > 0.0 { tryCandidate(0.0, c1 / g11) }

        let obj = max(0.0, pre.bPerpNorm2 + bestQuad)
        return (obj, bestBeta, bestK)
    }

    private static func backSubstituteNuisance(
        pre: NuisanceSchur,
        design: CoreDesign,
        tauF: Double,
        h: Double,
        beta: Double,
        k: Double
    ) -> [Double] {
        backSubstituteNuisance(
            pre: pre,
            design: design,
            xf: fastFeatures(design: design, tauF: tauF),
            xs: slowFeatures(design: design, h: h),
            beta: beta,
            k: k
        )
    }

    private static func backSubstituteNuisance(
        pre: NuisanceSchur,
        design: CoreDesign,
        xf: [Double],
        xs: [Double],
        beta: Double,
        k: Double
    ) -> [Double] {
        var rhsA = pre.vBA
        var rhsD = pre.vBD
        let nEx = design.nEx
        for i in 0..<design.nObs {
            let sw = pre.sqrtW[i]
            let adj = sw * sw * (-beta * xf[i] - k * xs[i])
            let ex = design.obsExIdx[i]
            let day = design.obsDay[i]
            rhsA[ex] -= adj
            rhsA[nEx] -= adj * day
            if pre.useUDay {
                rhsD[design.obsSessionIdx[i]] -= adj
            }
        }
        let (xA, xD) = solveBlockArrow(p: pre.p, nSess: pre.nSess, dInv: pre.dInv, B: pre.B, cholS: pre.cholS, uA: rhsA, uD: rhsD)
        return xA + xD
    }

    private static func choleskyDecompose(_ A: [Double], n: Int) -> [Double]? {
        var L = Array(repeating: 0.0, count: n * n)
        for i in 0..<n {
            for j in 0...i {
                var sum = A[i * n + j]
                var k = 0
                let iOff = i * n
                let jOff = j * n
                while k < j {
                    sum -= L[iOff + k] * L[jOff + k]
                    k += 1
                }
                if i == j {
                    if sum <= 0.0 || !sum.isFinite { return nil }
                    L[iOff + j] = sqrt(sum)
                } else {
                    L[iOff + j] = sum / L[jOff + j]
                }
            }
        }
        return L
    }

    private static func forwardSubstitute(_ L: [Double], b: [Double], n: Int) -> [Double] {
        var x = b
        for i in 0..<n {
            var sum = x[i]
            let iOff = i * n
            for j in 0..<i {
                sum -= L[iOff + j] * x[j]
            }
            x[i] = sum / L[iOff + i]
        }
        return x
    }

    private static func choleskySolve(_ L: [Double], b: [Double], n: Int) -> [Double] {
        var x = forwardSubstitute(L, b: b, n: n)
        for i in stride(from: n - 1, through: 0, by: -1) {
            var sum = x[i]
            for j in (i + 1)..<n {
                sum -= L[j * n + i] * x[j]
            }
            x[i] = sum / L[i * n + i]
        }
        return x
    }

    /// Bounded 1D Brent minimization matching `scipy.optimize.minimize_scalar(..., method="bounded")`.
    private static func brentMinimize(
        lo: Double,
        hi: Double,
        xatol: Double,
        maxIter: Int = 80,
        f: (Double) -> Double
    ) -> (Double, Double) {
        let cg = 0.5 * (3.0 - sqrt(5.0))
        var a = lo, b = hi
        var x = a + cg * (b - a)
        var w = x, v = x
        var fx = f(x)
        var fw = fx, fv = fx
        var d = 0.0, e = 0.0

        for _ in 0..<maxIter {
            let xm = 0.5 * (a + b)
            let tol1 = sqrt(Double.ulpOfOne) * abs(x) + xatol / 3.0
            let tol2 = 2.0 * tol1
            if abs(x - xm) <= tol2 - 0.5 * (b - a) { break }

            var useGolden = true
            if abs(e) > tol1 {
                let r = (x - w) * (fx - fv)
                var q = (x - v) * (fx - fw)
                var p = (x - v) * q - (x - w) * r
                q = 2.0 * (q - r)
                if q > 0 { p = -p }
                q = abs(q)
                let eTemp = e
                e = d
                if abs(p) < abs(0.5 * q * eTemp) && p > q * (a - x) && p < q * (b - x) {
                    d = p / q
                    let u = x + d
                    if (u - a) < tol2 || (b - u) < tol2 {
                        d = x < xm ? tol1 : -tol1
                    }
                    useGolden = false
                }
            }
            if useGolden {
                e = (x >= xm ? a : b) - x
                d = cg * e
            }
            let u = abs(d) >= tol1 ? (x + d) : (x + (d > 0 ? tol1 : -tol1))
            let fu = f(u)
            if fu <= fx {
                if u >= x { a = x } else { b = x }
                v = w; fv = fw
                w = x; fw = fx
                x = u; fx = fu
            } else {
                if u < x { a = u } else { b = u }
                if fu <= fw || w == x {
                    v = w; fv = fw
                    w = u; fw = fu
                } else if fu <= fv || v == x || v == w {
                    v = u; fv = fu
                }
            }
        }
        return (x, fx)
    }

    // MARK: - Workout Extraction (Clean Boundary + Pre-Outcome Eligibility)

    private struct ExtractedSet {
        let sessionIdx: Int
        let dayOffset: Double
        let exId: String
        let loadKg: Double
        let reps: Double
        let tSec: Double
        let derivedRestSec: Double?
        let dose: Double
        let musclesRaw: [String: Double]
        let musclesNorm: [String: Double]
        let cleanDelta: Double?
        let cleanWeight: Double
        let isWarmup: Bool
    }

    private static func normalizeWeights(_ raw: [String: Double]) -> [String: Double] {
        let total = raw.values.reduce(0, +)
        guard total > 0 else { return raw }
        return raw.mapValues { $0 / total }
    }

    private static func overlap(_ wObs: [String: Double], _ oPrior: [String: Double]) -> Double {
        var s = 0.0
        for (m, wv) in wObs {
            if let ov = oPrior[m] { s += wv * ov }
        }
        return s
    }

    private static func median(_ xs: [Double]) -> Double? {
        guard !xs.isEmpty else { return nil }
        let s = xs.sorted()
        let m = s.count / 2
        return s.count % 2 == 1 ? s[m] : 0.5 * (s[m - 1] + s[m])
    }

    private static func iqr(_ xs: [Double]) -> Double {
        guard xs.count >= 4 else { return 0 }
        let s = xs.sorted()
        let q1 = s[s.count / 4]
        let q3 = s[(3 * s.count) / 4]
        return max(0.0, q3 - q1)
    }

    private static func extractSets(
        workouts: [Object],
        unit: String?,
        bodyweightKg: Double?,
        catalog: ExerciseCatalog,
        deltaSlow: Double = deltaSlowPrior
    ) -> (sets: [ExtractedSet], firstTsSec: Double, eligibleEx: Set<String>, restStepsSec: [Double]) {
        let o = Recovery.Opts(record: unit.map { ["unit": .string($0)] } ?? [:], bodyweightKg: bodyweightKg)
        let ordered = Recovery.ordered(workouts)
        guard let first = ordered.first else { return ([], 0, [], []) }
        let firstTsSec = first.ts / 1000.0

        // Pass 1: collect timed inter-set steps and working reps per exercise for pre-outcome eligibility.
        var exSteps: [String: [Double]] = [:]
        var allSteps: [Double] = []
        var exWorkReps: [String: [Double]] = [:]
        var exTargetReps: [String: Double] = [:]

        for item in ordered {
            for e in Recovery.entries(item.w) {
                let exId = e["id"]?.stringValue ?? ""
                guard !exId.isEmpty else { continue }
                if let tr = Recovery.numeric(e["target"]?.object?["reps"]), tr > 0 {
                    exTargetReps[exId] = tr
                }
                var prevAtSec: Double? = nil
                for row in Recovery.rows(e) where Recovery.done(row) {
                    let isW = Recovery.isWarmupRow(row)
                    if !isW, let r = Recovery.numeric(row["r"]), r >= 1 {
                        exWorkReps[exId, default: []].append(r)
                    }
                    if !isW, let atMs = Recovery.numeric(row["at"]), atMs > 0 {
                        let atSec = atMs / 1000.0
                        if let prev = prevAtSec {
                            let dt = atSec - prev
                            if dt >= 10.0 && dt <= maxRestSec {
                                exSteps[exId, default: []].append(dt)
                                allSteps.append(dt)
                            }
                        }
                        prevAtSec = atSec
                    }
                }
            }
        }

        // Pre-outcome eligibility: exercise median working reps <= 12 (NEVER filter on realized r <= 12!).
        var eligibleEx: Set<String> = []
        for (exId, repsList) in exWorkReps {
            if repsList.count >= 3 {
                if let med = median(repsList), med <= Recovery.repCap { eligibleEx.insert(exId) }
            } else if let tr = exTargetReps[exId] {
                if tr <= Recovery.repCap { eligibleEx.insert(exId) }
            } else if let med = median(repsList), med <= Recovery.repCap {
                eligibleEx.insert(exId)
            }
        }

        let globalMedStep = median(allSteps) ?? defaultStepSec
        var priorAnchors: [String: Double] = [:]
        var out: [ExtractedSet] = []
        var restValues: [Double] = []

        for (sessIdx, item) in ordered.enumerated() {
            let wTsSec = item.ts / 1000.0
            let dayOffset = (wTsSec - firstTsSec) / 86400.0
            var cursorTSec = wTsSec + 60.0
            var sessionBest: [String: Double] = [:]

            for e in Recovery.entries(item.w) {
                let exId = e["id"]?.stringValue ?? ""
                guard !exId.isEmpty else { continue }
                let isAssisted = Session.isAssisted(["id": e["id"] ?? .null], catalog)
                let rawMW = Recovery.muscles(e, catalog)
                guard !rawMW.isEmpty else { continue }
                let normMW = normalizeWeights(rawMW)
                let stepMed = exSteps[exId].flatMap(median) ?? globalMedStep
                var prevActualAt: Double? = nil

                for row in Recovery.rows(e) where Recovery.done(row) {
                    let isW = Recovery.isWarmupRow(row)
                    let reps = Recovery.numeric(row["r"])
                    let load = Recovery.loadKg(e, row, item.w, o, row: row, catalog)

                    let atSec: Double? = Recovery.numeric(row["at"]).flatMap { $0 > 0 ? $0 / 1000.0 : nil }
                    let stSec: Double? = Recovery.numeric(row["startedAt"]).flatMap { $0 > 0 ? $0 / 1000.0 : nil }
                    var derivedRest: Double? = nil
                    if let prev = prevActualAt {
                        if let st = stSec, st >= prev, (st - prev) <= maxRestSec {
                            derivedRest = st - prev
                        } else if let at = atSec, at > prev, (at - prev) <= maxRestSec {
                            derivedRest = max(0.0, (at - prev) - estSecPerRep * (reps ?? 8.0))
                        }
                    }

                    let tSec: Double
                    if let at = atSec {
                        tSec = at
                        cursorTSec = max(cursorTSec, at)
                        prevActualAt = at
                    } else {
                        cursorTSec += stepMed
                        tSec = cursorTSec
                        prevActualAt = nil
                    }

                    let dose = setDose(
                        set: row,
                        reps: reps,
                        loadKg: load,
                        priorAnchor1RM: priorAnchors[exId],
                        isWarmup: isW
                    )

                    let cleanTag = (!isAssisted && load > 0 && (reps ?? 0) >= 1)
                        ? cleanTagDeltaAndWeight(row, deltaSlow: deltaSlow)
                        : nil
                    if let rest = derivedRest, cleanTag != nil {
                        restValues.append(rest)
                    }

                    if !isW && !isAssisted && !EffortStop.isPain(row), let r = reps, r >= 1, load > 0 {
                        let est = load * (1.0 + (r + (cleanTag?.delta ?? 0.0)) / 30.0)
                        if est > (sessionBest[exId] ?? 0) { sessionBest[exId] = est }
                    }

                    out.append(ExtractedSet(
                        sessionIdx: sessIdx,
                        dayOffset: dayOffset,
                        exId: exId,
                        loadKg: load,
                        reps: reps ?? 0,
                        tSec: tSec,
                        derivedRestSec: derivedRest,
                        dose: dose,
                        musclesRaw: rawMW,
                        musclesNorm: normMW,
                        cleanDelta: cleanTag?.delta,
                        cleanWeight: cleanTag?.weight ?? 0.0,
                        isWarmup: isW
                    ))
                }
            }

            // Update causal prior anchors strictly AFTER the session completes.
            for (exId, best) in sessionBest {
                priorAnchors[exId] = max(priorAnchors[exId] ?? 0.0, best)
            }
        }

        return (out, firstTsSec, eligibleEx, restValues)
    }

    private struct BuiltDesign {
        let design: CoreDesign
        let exIds: [String]
        let sessionIndices: [Int]
        let obsSetIndices: [Int]
        let multiDayPairs: Int
    }

    private static func buildDesign(
        sets: [ExtractedSet],
        eligibleEx: Set<String>,
        maxSessionIdxExclusive: Int? = nil
    ) -> BuiltDesign? {
        var obsIndices: [Int] = []
        var exToCol: [String: Int] = [:]
        var exIds: [String] = []
        var sessToCol: [Int: Int] = [:]
        var sessionIndices: [Int] = []

        for (i, s) in sets.enumerated() {
            if let limit = maxSessionIdxExclusive, s.sessionIdx >= limit { break }
            guard let _ = s.cleanDelta, s.loadKg > 0, s.reps >= 1, eligibleEx.contains(s.exId) else { continue }
            obsIndices.append(i)
            if exToCol[s.exId] == nil {
                exToCol[s.exId] = exIds.count
                exIds.append(s.exId)
            }
            if sessToCol[s.sessionIdx] == nil {
                sessToCol[s.sessionIdx] = sessionIndices.count
                sessionIndices.append(s.sessionIdx)
            }
        }
        guard !obsIndices.isEmpty else { return nil }

        var obsExIdx: [Int] = []
        var obsDay: [Double] = []
        var obsSessIdx: [Int] = []
        var obsWeight: [Double] = []
        var y: [Double] = []
        obsExIdx.reserveCapacity(obsIndices.count)
        obsDay.reserveCapacity(obsIndices.count)
        obsSessIdx.reserveCapacity(obsIndices.count)
        obsWeight.reserveCapacity(obsIndices.count)
        y.reserveCapacity(obsIndices.count)

        var fastRow: [Int] = []
        var fastDt: [Double] = []
        var fastOvDose: [Double] = []
        var slowRow: [Int] = []
        var slowDt: [Double] = []
        var slowOvDose: [Double] = []
        var multiDaySessions: Set<Int> = []

        let slowWindowSec = slowWindowHours * 3600.0
        for (rowIdx, obsSetIdx) in obsIndices.enumerated() {
            let cur = sets[obsSetIdx]
            let delta = cur.cleanDelta ?? 0.0
            // +0.5-rep continuity correction (Stage 0 B2)
            let rEff = cur.reps + 0.5 + delta
            let cObs = cur.loadKg * (1.0 + rEff / 30.0)
            obsExIdx.append(exToCol[cur.exId]!)
            obsDay.append(cur.dayOffset)
            obsSessIdx.append(sessToCol[cur.sessionIdx]!)
            obsWeight.append(cur.cleanWeight)
            y.append(log(cObs))

            // Walk backward over prior sets within slowWindowSec
            var j = obsSetIdx - 1
            while j >= 0 {
                let prev = sets[j]
                let dtSec = cur.tSec - prev.tSec
                if dtSec > slowWindowSec { break }
                if dtSec > 0.0 {
                    let ov = overlap(cur.musclesNorm, prev.musclesRaw)
                    if ov > 1e-9 {
                        let od = ov * prev.dose
                        if dtSec <= fastWindowSec {
                            fastRow.append(rowIdx)
                            fastDt.append(dtSec)
                            fastOvDose.append(od)
                        }
                        let dtHr = dtSec / 3600.0
                        slowRow.append(rowIdx)
                        slowDt.append(dtHr)
                        slowOvDose.append(od)
                        if prev.sessionIdx != cur.sessionIdx && dtHr >= 12.0 {
                            multiDaySessions.insert(cur.sessionIdx)
                        }
                    }
                }
                j -= 1
            }
        }

        let design = CoreDesign(
            nObs: obsIndices.count,
            nEx: exIds.count,
            nSessions: sessionIndices.count,
            obsExIdx: obsExIdx,
            obsDay: obsDay,
            obsSessionIdx: obsSessIdx,
            obsWeight: obsWeight,
            y: y,
            fastRow: fastRow,
            fastDtSec: fastDt,
            fastOvDose: fastOvDose,
            slowRow: slowRow,
            slowDtHr: slowDt,
            slowOvDose: slowOvDose
        )
        return BuiltDesign(
            design: design,
            exIds: exIds,
            sessionIndices: sessionIndices,
            obsSetIndices: obsIndices,
            multiDayPairs: multiDaySessions.count
        )
    }

    // MARK: - Fair Block Walk-Forward Go/No-Go Gate (R1, C1, C2)

    private struct ValidationSummary {
        let validated: Bool
        let nEval: Int
        let nEvalSessions: Int
        let maeM1: Double
        let maeM0b: Double
    }

    /// Evaluates M1 vs strawman M0b (`-c%` per prior hard set in session) over the most recent
    /// `<= maxWalkForwardSessions` clean sessions in blocks of `walkForwardBlockSize` sessions.
    /// Both models receive the exact same causal in-session shrunk intercept `u_day` (Condition C1),
    /// and errors are measured on reps-to-limit (`r + 0.5 + delta`) for both.
    private static func evaluateWalkForward(
        sets: [ExtractedSet],
        eligibleEx: Set<String>,
        cleanSessionsList: [Int],
        fixTauF: Bool,
        checkCancellation: Bool
    ) -> ValidationSummary {
        let minTrainSessions = 5
        guard cleanSessionsList.count >= minTrainSessions + minEvalSessionsForValidation else {
            return ValidationSummary(validated: false, nEval: 0, nEvalSessions: 0, maeM1: 0, maeM0b: 0)
        }

        let evalStartPos = max(minTrainSessions, cleanSessionsList.count - maxWalkForwardSessions)
        var sessionDeltas: [Double] = []
        var totalErrM1 = 0.0
        var totalErrM0b = 0.0
        var totalEvalObs = 0

        let slowWindowSec = slowWindowHours * 3600.0
        var blockStart = evalStartPos
        while blockStart < cleanSessionsList.count {
            if checkCancellation && Task.isCancelled {
                return ValidationSummary(validated: false, nEval: 0, nEvalSessions: 0, maeM1: 0, maeM0b: 0)
            }
            let blockEnd = min(cleanSessionsList.count, blockStart + walkForwardBlockSize)
            let cutoffSessionIdx = cleanSessionsList[blockStart]

            // Fit M1 strictly on sessions < cutoffSessionIdx
            guard let built = buildDesign(sets: sets, eligibleEx: eligibleEx, maxSessionIdxExclusive: cutoffSessionIdx),
                  let fit = solveCore(
                      design: built.design,
                      useUDay: true,
                      fixedTauF: fixTauF ? tauFPrior : nil,
                      refine: true,
                      refineXatol: 1e-3,
                      checkCancellation: checkCancellation
                  ) else {
                blockStart = blockEnd
                continue
            }

            // Heuristic blend toward priors
            let nTrainClean = built.sessionIndices.count
            let alpha = Double(nTrainClean) / (Double(nTrainClean) + blendSessions)
            let beta = alpha * fit.beta + (1.0 - alpha) * betaPrior
            let k = alpha * fit.k + (1.0 - alpha) * kPrior
            let tauF = fixTauF ? tauFPrior : exp(alpha * log(fit.tauF) + (1.0 - alpha) * log(tauFPrior))
            let h = exp(alpha * log(fit.h) + (1.0 - alpha) * log(hRefPrior))

            var m1Base: [String: Double] = [:]
            for (idx, exId) in built.exIds.enumerated() {
                m1Base[exId] = fit.aEx[idx]
            }

            // Fit M0b strawman strictly on sessions < cutoffSessionIdx:
            // log C_obs = a_e + g_0 * day - c * priorHardSetsInSession
            let (m0Base, m0Slope, m0DropC) = fitStrawmanM0b(sets: sets, built: built)

            // Evaluate causally over each session in [blockStart, blockEnd)
            for pos in blockStart..<blockEnd {
                let sIdx = cleanSessionsList[pos]
                var m1SumW = 0.0, m1SumWR = 0.0
                var m0SumW = 0.0, m0SumWR = 0.0
                var sErrM1 = 0.0, sErrM0b = 0.0
                var sCount = 0
                var priorHardInSession = 0

                for (i, s) in sets.enumerated() where s.sessionIdx == sIdx {
                    if let delta = s.cleanDelta, s.loadKg > 0, s.reps >= 1, eligibleEx.contains(s.exId),
                       let a1 = m1Base[s.exId], let a0 = m0Base[s.exId] {
                        let rObs = s.reps + 0.5 + delta
                        let yObs = log(s.loadKg * (1.0 + rObs / 30.0))

                        // Causal F_mech at set i from all strictly earlier sets
                        var fFast = 0.0, fSlow = 0.0
                        var j = i - 1
                        while j >= 0 {
                            let prev = sets[j]
                            let dtSec = s.tSec - prev.tSec
                            if dtSec > slowWindowSec { break }
                            if dtSec > 0 {
                                let ov = overlap(s.musclesNorm, prev.musclesRaw)
                                if ov > 1e-9 {
                                    let od = ov * prev.dose
                                    if dtSec <= fastWindowSec {
                                        fFast += od * exp(-dtSec / tauF)
                                    }
                                    fSlow += od * pow(2.0, -(dtSec / 3600.0) / h)
                                }
                            }
                            j -= 1
                        }

                        // Both M1 and M0b receive the exact same causal shrunk in-session intercept (C1).
                        let uM1 = m1SumW > 0 ? (m1SumWR / (m1SumW + lambdaDay)) : 0.0
                        let uM0 = m0SumW > 0 ? (m0SumWR / (m0SumW + lambdaDay)) : 0.0

                        let logCM1NoU = a1 + fit.slopeG * s.dayOffset - beta * fFast - k * fSlow
                        let logCM0NoU = a0 + m0Slope * s.dayOffset - m0DropC * Double(priorHardInSession)

                        let cPredM1 = exp(logCM1NoU + uM1)
                        let cPredM0 = exp(logCM0NoU + uM0)

                        let rPredM1 = max(0.0, 30.0 * (cPredM1 / s.loadKg - 1.0))
                        let rPredM0 = max(0.0, 30.0 * (cPredM0 / s.loadKg - 1.0))

                        sErrM1 += abs(rPredM1 - rObs)
                        sErrM0b += abs(rPredM0 - rObs)
                        sCount += 1

                        // Update causal residuals AFTER scoring set i
                        m1SumW += s.cleanWeight
                        m1SumWR += s.cleanWeight * (yObs - logCM1NoU)
                        m0SumW += s.cleanWeight
                        m0SumWR += s.cleanWeight * (yObs - logCM0NoU)
                    }
                    if !s.isWarmup && s.dose >= 0.70 {
                        priorHardInSession += 1
                    }
                }

                if sCount > 0 {
                    totalErrM1 += sErrM1
                    totalErrM0b += sErrM0b
                    totalEvalObs += sCount
                    sessionDeltas.append((sErrM0b - sErrM1) / Double(sCount))
                }
            }
            blockStart = blockEnd
        }

        guard totalEvalObs > 0 else {
            return ValidationSummary(validated: false, nEval: 0, nEvalSessions: 0, maeM1: 0, maeM0b: 0)
        }
        let maeM1 = totalErrM1 / Double(totalEvalObs)
        let maeM0b = totalErrM0b / Double(totalEvalObs)
        let nEvalSessions = sessionDeltas.count

        // Deterministic seeded session-bootstrap 95% CI over session MAE deltas (M0b - M1).
        let ciLow = bootstrapLower95(sessionDeltas, nBoot: 1000, seed: 0x2026_0512_F001)
        let validated = totalEvalObs >= minEvalObsForValidation
            && nEvalSessions >= minEvalSessionsForValidation
            && maeM0b > 0
            && maeM1 <= 0.9 * maeM0b
            && ciLow > 0.0

        return ValidationSummary(
            validated: validated,
            nEval: totalEvalObs,
            nEvalSessions: nEvalSessions,
            maeM1: maeM1,
            maeM0b: maeM0b
        )
    }

    /// Strawman M0b: per-exercise baseline `a_e` + slope `g` + training `u_day` + single fixed drop
    /// `c >= 0` per prior hard set in the same session, fitted via the exact same Schur-complement
    /// nuisance projection as M1 so the walk-forward gate isolates the two-compartment structure
    /// rather than nuisance variance (Condition C1).
    private static func fitStrawmanM0b(
        sets: [ExtractedSet],
        built: BuiltDesign
    ) -> (baselines: [String: Double], slope: Double, dropC: Double) {
        let design = built.design
        guard let pre = prepareNuisanceSchur(
            design: design,
            useUDay: true,
            lambdaBase: lambdaBase,
            lambdaSlope: lambdaSlope,
            lambdaDay: lambdaDay
        ) else {
            return ([:], 0.0, 0.0)
        }

        // Compute prior hard set count within each session for every observation
        var hardPerSet = Array(repeating: 0, count: sets.count)
        var curSess = -1
        var runHard = 0
        for (i, s) in sets.enumerated() {
            if s.sessionIdx != curSess {
                curSess = s.sessionIdx
                runHard = 0
            }
            hardPerSet[i] = runHard
            if !s.isWarmup && s.dose >= 0.70 { runHard += 1 }
        }

        let nObs = design.nObs
        let nEx = design.nEx
        let p = pre.p
        let nSess = pre.nSess
        var xf = Array(repeating: 0.0, count: nObs)
        var xtx = 0.0
        var cRhs = 0.0
        var uA = Array(repeating: 0.0, count: p)
        var uD = Array(repeating: 0.0, count: nSess)

        for i in 0..<nObs {
            let hCount = Double(hardPerSet[built.obsSetIndices[i]])
            xf[i] = hCount
            let sw = pre.sqrtW[i]
            let x0 = -sw * hCount
            xtx += x0 * x0
            cRhs += x0 * pre.bPerpTop[i]

            let ex = design.obsExIdx[i]
            let day = design.obsDay[i]
            let swX0 = sw * x0
            uA[ex] += swX0
            uA[nEx] += swX0 * day
            uD[design.obsSessionIdx[i]] += swX0
        }

        var proj = 0.0
        var r = uA
        for s in 0..<nSess {
            proj += uD[s] * pre.dInv[s] * uD[s]
        }
        for row in 0..<p {
            let off = row * nSess
            var dot = 0.0
            for s in 0..<nSess { dot += pre.B[off + s] * pre.dInv[s] * uD[s] }
            r[row] -= dot
        }
        let z = forwardSubstitute(pre.cholS, b: r, n: p)
        for j in 0..<p { proj += z[j] * z[j] }

        let g00 = max(0.0, xtx - proj) + lambdaFK
        let dropC = (g00 > 1e-18 && cRhs > 0.0) ? (cRhs / g00) : 0.0

        // Back-substitute a_e and g using the same block-arrow solve
        var rhsA = pre.vBA
        var rhsD = pre.vBD
        for i in 0..<nObs {
            let sw = pre.sqrtW[i]
            let adj = sw * sw * (-dropC * xf[i])
            let ex = design.obsExIdx[i]
            let day = design.obsDay[i]
            rhsA[ex] -= adj
            rhsA[nEx] -= adj * day
            rhsD[design.obsSessionIdx[i]] -= adj
        }
        let (xA, _) = solveBlockArrow(p: p, nSess: nSess, dInv: pre.dInv, B: pre.B, cholS: pre.cholS, uA: rhsA, uD: rhsD)

        var baselines: [String: Double] = [:]
        for (idx, exId) in built.exIds.enumerated() { baselines[exId] = xA[idx] }
        return (baselines, xA[nEx], dropC)
    }

    private static func bootstrapLower95(_ values: [Double], nBoot: Int, seed: UInt64) -> Double {
        let n = values.count
        guard n > 0 else { return -.infinity }
        var state = seed
        func nextIndex() -> Int {
            state = state &* 6364136223846793005 &+ 1442695040888963407
            return Int((state >> 33) % UInt64(n))
        }
        var means = Array(repeating: 0.0, count: nBoot)
        let invN = 1.0 / Double(n)
        for b in 0..<nBoot {
            var s = 0.0
            for _ in 0..<n { s += values[nextIndex()] }
            means[b] = s * invN
        }
        means.sort()
        let idx = max(0, min(nBoot - 1, Int(floor(0.025 * Double(nBoot)))))
        return means[idx]
    }

    // MARK: - Full Profile Fit (`fitStoredParams`)

    /// Fits compact `StoredParams` from the profile document (safe to run off the main actor).
    /// Determinism: every stored field except `updatedAt` depends strictly on document inputs.
    public static func fitStoredParams(
        root: Object,
        catalog: ExerciseCatalog,
        now: Double,
        checkCancellation: Bool = true
    ) -> StoredParams {
        let fp = fingerprint(of: root)
        let workouts = (root["workouts"]?.arrayValue ?? []).compactMap(\.object)
        guard !workouts.isEmpty else { return .prior(fingerprint: fp, updatedAt: now) }

        let unit = root["unit"]?.stringValue
        let bw = Balance.bodyweightKg(root)
        let (sets, firstTsSec, eligibleEx, restSteps) = extractSets(
            workouts: workouts,
            unit: unit,
            bodyweightKg: bw,
            catalog: catalog
        )

        guard let built = buildDesign(sets: sets, eligibleEx: eligibleEx) else {
            return .prior(fingerprint: fp, updatedAt: now)
        }

        let cleanSessions = built.sessionIndices.count
        let fixTauF = restSteps.count < minTimedPairsForTau || iqr(restSteps) < minRestIQRSecForTau

        guard let fit = solveCore(
            design: built.design,
            useUDay: true,
            fixedTauF: fixTauF ? tauFPrior : nil,
            refine: true,
            refineXatol: 1e-6,
            checkCancellation: checkCancellation
        ) else {
            return .prior(fingerprint: fp, updatedAt: now)
        }

        // Heuristic linear/log blend between fitted parameters and population priors.
        let alpha = Double(cleanSessions) / (Double(cleanSessions) + blendSessions)
        let beta = alpha * fit.beta + (1.0 - alpha) * betaPrior
        let k = alpha * fit.k + (1.0 - alpha) * kPrior
        let tauF = fixTauF ? tauFPrior : exp(alpha * log(fit.tauF) + (1.0 - alpha) * log(tauFPrior))

        // hCalibrating exits on data sufficiency alone; near-zero fitted k reports no measurable multi-day fatigue.
        let hCalibrating = !(cleanSessions >= minCleanSessionsForH && built.multiDayPairs >= minMultiDayPairsForH)
        let noMeasurableMultiDay = !hCalibrating && (fit.k <= 1e-4)

        // Persist per-exercise baselines ONLY for exercises with >= 3 clean sessions, capped at 40 most recent.
        var cleanCountByEx: [String: Set<Int>] = [:]
        var lastDayByEx: [String: Double] = [:]
        for setIdx in built.obsSetIndices {
            let s = sets[setIdx]
            cleanCountByEx[s.exId, default: []].insert(s.sessionIdx)
            lastDayByEx[s.exId] = max(lastDayByEx[s.exId] ?? -1.0, s.dayOffset)
        }

        var baselinePairs: [(exId: String, lastDay: Double, aE: Double)] = []
        for (idx, exId) in built.exIds.enumerated() {
            guard (cleanCountByEx[exId]?.count ?? 0) >= minCleanSessionsForBaseline else { continue }
            let rounded = (fit.aEx[idx] * 10_000.0).rounded() / 10_000.0
            baselinePairs.append((exId, lastDayByEx[exId] ?? 0.0, rounded))
        }
        baselinePairs.sort { a, b in
            a.lastDay != b.lastDay ? a.lastDay > b.lastDay : a.exId < b.exId
        }
        var storedBaselines: [String: Double] = [:]
        for item in baselinePairs.prefix(maxStoredBaselines) {
            storedBaselines[item.exId] = item.aE
        }

        // Walk-forward Go/No-Go gate (C1 + C2)
        let val = evaluateWalkForward(
            sets: sets,
            eligibleEx: eligibleEx,
            cleanSessionsList: built.sessionIndices,
            fixTauF: fixTauF,
            checkCancellation: checkCancellation
        )

        func r4(_ x: Double) -> Double { (x * 10_000.0).rounded() / 10_000.0 }
        func r6(_ x: Double) -> Double { (x * 1_000_000.0).rounded() / 1_000_000.0 }

        return StoredParams(
            v: solverVersion,
            fingerprint: fp,
            tauF: (tauF * 100.0).rounded() / 100.0,
            beta: r6(beta),
            k: r6(k),
            hFit: (fit.h * 100.0).rounded() / 100.0,
            deltaSlow: deltaSlowPrior,
            cleanSessions: cleanSessions,
            hCalibrating: hCalibrating,
            noMeasurableMultiDay: noMeasurableMultiDay,
            tauFFixed: fixTauF,
            validated: val.validated,
            nEval: val.nEval,
            nEvalSessions: val.nEvalSessions,
            maeM1: r4(val.maeM1),
            maeM0b: r4(val.maeM0b),
            tRefDay: (firstTsSec / 86400.0 * 1000.0).rounded() / 1000.0,
            slopeG: r6(fit.slopeG),
            baselines: storedBaselines,
            updatedAt: now
        )
    }

    // MARK: - Per-Muscle Mechanical Fatigue (Replaces ACWR + Fixed Table in Recovery.loadSummary)

    /// Computes two-compartment mechanical fatigue `F_m(t) = F_fast(t) + F_slow(t)` for every catalog
    /// muscle at `now`, using per-muscle prior half-lives scaled by personal evidence and NO ACWR gain.
    public static func muscleFatigue(
        _ workouts: [Object],
        now: Double,
        unit: String?,
        bodyweightKg: Double?,
        params: StoredParams = .prior(),
        catalog c: ExerciseCatalog
    ) -> [String: MuscleMechanicalState] {
        guard now.isFinite else {
            return Dictionary(uniqueKeysWithValues: c.meta.muscles.map { slug in
                (slug, MuscleMechanicalState(
                    fFast: 0, fSlow: 0, fTotal: 0, fatigue: 0, capacityLossPct: 0,
                    lastSessionSets: 0, hoursToRecovered: 0,
                    effectiveHalfLifeHours: effectiveHalfLifeHours(for: slug, params: params),
                    calibrating: params.hCalibrating,
                    noMeasurableMultiDay: params.noMeasurableMultiDay
                ))
            })
        }

        let nowSec = now / 1000.0
        let slowWindowSec = slowWindowHours * 3600.0
        let scanCutoffMs = now - (slowWindowSec + 90.0 * 86400.0) * 1000.0
        let relevant = workouts.filter { w in
            let ts = Recovery.at(w)
            return ts.isFinite && ts > scanCutoffMs && ts <= now
        }
        let (sets, _, _, _) = extractSets(
            workouts: relevant,
            unit: unit,
            bodyweightKg: bodyweightKg,
            catalog: c,
            deltaSlow: params.deltaSlow
        )

        struct Impulse {
            let dtSec: Double
            let weightedDose: Double
        }

        var impulsesByMuscle: [String: [Impulse]] = [:]
        var lastSessionByMuscle: [String: (sessIdx: Int, doseSum: Double)] = [:]

        for s in sets {
            let dtSec = nowSec - s.tSec
            guard dtSec >= 0.0, dtSec <= slowWindowSec else { continue }
            for (slug, w) in s.musclesRaw where w > 0 && c.meta.muscles.contains(slug) {
                let wd = s.dose * w
                impulsesByMuscle[slug, default: []].append(Impulse(dtSec: dtSec, weightedDose: wd))
                if let prev = lastSessionByMuscle[slug] {
                    if prev.sessIdx == s.sessionIdx {
                        lastSessionByMuscle[slug] = (s.sessionIdx, prev.doseSum + wd)
                    } else if s.sessionIdx > prev.sessIdx {
                        lastSessionByMuscle[slug] = (s.sessionIdx, wd)
                    }
                } else {
                    lastSessionByMuscle[slug] = (s.sessionIdx, wd)
                }
            }
        }

        let recoveryThresholdF = fatigueDisplayScale * log(2.0) // fatigue == 0.5
        let tauF = max(1.0, params.tauF)
        let beta = max(0.0, params.beta)
        let k = max(0.0, params.k)

        var out: [String: MuscleMechanicalState] = [:]
        out.reserveCapacity(c.meta.muscles.count)

        for slug in c.meta.muscles {
            let hM = effectiveHalfLifeHours(for: slug, params: params)
            let imps = impulsesByMuscle[slug] ?? []

            func evalF(addHours: Double) -> (fast: Double, slow: Double) {
                let addSec = addHours * 3600.0
                var ff = 0.0
                var fs = 0.0
                for imp in imps {
                    let dtSec = imp.dtSec + addSec
                    if dtSec <= fastWindowSec {
                        ff += imp.weightedDose * exp(-dtSec / tauF)
                    }
                    fs += imp.weightedDose * pow(2.0, -(dtSec / 3600.0) / hM)
                }
                return (beta * ff, k * fs)
            }

            let cur = evalF(addHours: 0.0)
            let fTotal = cur.fast + cur.slow
            let fatigue = 1.0 - exp(-fTotal / fatigueDisplayScale)
            let lossPct = (1.0 - exp(-fTotal)) * 100.0

            // Exact monotonic bisection on F_fast(t) + F_slow(t) for hours until fatigue <= 0.5.
            var hoursToRecovered = 0.0
            if fTotal > recoveryThresholdF {
                var lo = 0.0
                var hi = max(hM, 24.0)
                while hi < 7.0 * hM {
                    let v = evalF(addHours: hi)
                    if v.fast + v.slow <= recoveryThresholdF { break }
                    hi *= 2.0
                }
                hi = min(hi, 7.0 * hM)
                for _ in 0..<45 {
                    let mid = 0.5 * (lo + hi)
                    let v = evalF(addHours: mid)
                    if v.fast + v.slow > recoveryThresholdF {
                        lo = mid
                    } else {
                        hi = mid
                    }
                }
                hoursToRecovered = 0.5 * (lo + hi)
            }

            out[slug] = MuscleMechanicalState(
                fFast: cur.fast,
                fSlow: cur.slow,
                fTotal: fTotal,
                fatigue: fatigue,
                capacityLossPct: lossPct,
                lastSessionSets: min(lastSessionByMuscle[slug]?.doseSum ?? 0.0, Recovery.maxSets),
                hoursToRecovered: hoursToRecovered,
                effectiveHalfLifeHours: hM,
                calibrating: params.hCalibrating,
                noMeasurableMultiDay: params.noMeasurableMultiDay
            )
        }

        return out
    }

    // MARK: - Live Session Readiness (`u_day`) & Next-Set Prediction (R1, R2)

    /// Computes live causal `u_day` across completed clean-tagged sets in `active` for exercises
    /// that have a persisted baseline in `params.baselines`. Returns `0` when none exist.
    public static func liveSessionReadiness(
        active: Object,
        state: Object,
        params: StoredParams,
        now: Double,
        catalog: ExerciseCatalog
    ) -> Double {
        guard !params.baselines.isEmpty else { return 0.0 }
        let workouts = (state["workouts"]?.arrayValue ?? []).compactMap(\.object)
        let unit = state["unit"]?.stringValue
        let bw = Balance.bodyweightKg(state)
        let o = Recovery.Opts(record: unit.map { ["unit": .string($0)] } ?? [:], bodyweightKg: bw)

        let (histSets, _, _, _) = extractSets(
            workouts: workouts,
            unit: unit,
            bodyweightKg: bw,
            catalog: catalog,
            deltaSlow: params.deltaSlow
        )

        var activeSets: [ExtractedSet] = []
        let activeStartSec = (Recovery.numeric(active["start"]) ?? now) / 1000.0
        var cursorSec = activeStartSec + 60.0
        let slowWindowSec = slowWindowHours * 3600.0

        var sumW = 0.0
        var sumWR = 0.0

        for e in Recovery.entries(active) {
            let exId = e["id"]?.stringValue ?? ""
            guard !exId.isEmpty else { continue }
            let rawMW = Recovery.muscles(e, catalog)
            guard !rawMW.isEmpty else { continue }
            let normMW = normalizeWeights(rawMW)
            let isAssisted = Session.isAssisted(["id": e["id"] ?? .null], catalog)

            for row in Recovery.rows(e) where Recovery.done(row) {
                let isW = Recovery.isWarmupRow(row)
                let reps = Recovery.numeric(row["r"])
                let load = Recovery.loadKg(e, row, active, o, row: row, catalog)
                let atSec = Recovery.numeric(row["at"]).flatMap { $0 > 0 ? $0 / 1000.0 : nil }
                let tSec: Double
                if let at = atSec {
                    tSec = at
                    cursorSec = max(cursorSec, at)
                } else {
                    cursorSec += defaultStepSec
                    tSec = cursorSec
                }
                let dose = setDose(set: row, reps: reps, loadKg: load, priorAnchor1RM: nil, isWarmup: isW)

                if !isAssisted, let baselineA = params.baselines[exId],
                   let tag = cleanTagDeltaAndWeight(row, deltaSlow: params.deltaSlow),
                   load > 0, let r = reps, r >= 1 {
                    let fE = exerciseFatigueAt(
                        tSec: tSec,
                        musclesNorm: normMW,
                        priorHist: histSets,
                        priorActive: activeSets,
                        params: params,
                        slowWindowSec: slowWindowSec
                    )
                    let dayRel = max(0.0, (tSec / 86400.0) - params.tRefDay)
                    let logCPredNoU = baselineA + params.slopeG * dayRel - fE
                    let yObs = log(load * (1.0 + (r + 0.5 + tag.delta) / 30.0))
                    sumW += tag.weight
                    sumWR += tag.weight * (yObs - logCPredNoU)
                }

                activeSets.append(ExtractedSet(
                    sessionIdx: -1,
                    dayOffset: 0,
                    exId: exId,
                    loadKg: load,
                    reps: reps ?? 0,
                    tSec: tSec,
                    derivedRestSec: nil,
                    dose: dose,
                    musclesRaw: rawMW,
                    musclesNorm: normMW,
                    cleanDelta: nil,
                    cleanWeight: 0,
                    isWarmup: isW
                ))
            }
        }

        return sumW > 0 ? (sumWR / (sumW + lambdaDay)) : 0.0
    }

    private static func exerciseFatigueAt(
        tSec: Double,
        musclesNorm: [String: Double],
        priorHist: [ExtractedSet],
        priorActive: [ExtractedSet],
        params: StoredParams,
        slowWindowSec: Double
    ) -> Double {
        let tauF = max(1.0, params.tauF)
        let beta = max(0.0, params.beta)
        let k = max(0.0, params.k)
        var total = 0.0

        func accumulate(_ list: [ExtractedSet]) {
            for prev in list {
                let dtSec = tSec - prev.tSec
                guard dtSec > 0.0, dtSec <= slowWindowSec else { continue }
                let dtHr = dtSec / 3600.0
                for (slug, wNorm) in musclesNorm {
                    guard let oPrev = prev.musclesRaw[slug], oPrev > 0 else { continue }
                    let hM = effectiveHalfLifeHours(for: slug, params: params)
                    var kern = k * pow(2.0, -dtHr / hM)
                    if dtSec <= fastWindowSec {
                        kern += beta * exp(-dtSec / tauF)
                    }
                    total += wNorm * oPrev * prev.dose * kern
                }
            }
        }

        accumulate(priorHist)
        accumulate(priorActive)
        return total
    }

    /// Predicts next-set capacity, reps, estimated RIR, and recommended weight for `entry`.
    /// Requires a persisted baseline in `params.baselines[exId]` (Condition R2: no baseline -> `nil`).
    public static func predictNextSet(
        entry: Object,
        active: Object,
        state: Object,
        params: StoredParams,
        now: Double,
        catalog: ExerciseCatalog
    ) -> NextSetPrediction? {
        let exId = entry["id"]?.stringValue ?? ""
        guard !exId.isEmpty, let baselineA = params.baselines[exId] else { return nil }
        let rawMW = Recovery.muscles(entry, catalog)
        guard !rawMW.isEmpty else { return nil }
        let normMW = normalizeWeights(rawMW)

        let sets = entry["sets"]?.arrayValue ?? []
        guard let nextRow = sets.first(where: { !Session.isWarmup($0) && $0.object?["done"] != .bool(true) })?.object else {
            return nil
        }

        let storedUnit = state["unit"] == .string("lb") ? "lb" : "kg"
        let displayUnit = Session.exerciseUnit(state, exId)
        let o = Recovery.Opts(record: state["unit"].map { ["unit": $0] } ?? [:], bodyweightKg: Balance.bodyweightKg(state))
        let plannedLoadKg = Recovery.loadKg(entry, nextRow, active, o, row: nextRow, catalog)
        guard plannedLoadKg > 0 else { return nil }

        let target = entry["target"]?.object ?? [:]
        let targetReps = Recovery.numeric(target["reps"]) ?? Recovery.numeric(nextRow["r"]) ?? 8.0
        // Use programme target reserve when available, otherwise `params.deltaSlow` (1.5 reps).
        let targetReserve: Double = if let rpe = Recovery.numeric(target["rpe"]), rpe > 0, rpe <= 10 {
            max(0.0, 10.0 - rpe)
        } else {
            params.deltaSlow
        }

        let restSec = Recovery.numeric(target["restSec"]) ?? defaultStepSec
        let lastDoneAtSec = sets.reversed()
            .compactMap(\.object)
            .first(where: { $0["done"] == .bool(true) && !Recovery.isWarmupRow($0) })
            .flatMap { Recovery.numeric($0["at"]) }
            .map { $0 / 1000.0 }
        let nextTSec = max(now / 1000.0, (lastDoneAtSec ?? (now / 1000.0)) + restSec)

        let workouts = (state["workouts"]?.arrayValue ?? []).compactMap(\.object)
        let (histSets, _, _, _) = extractSets(
            workouts: workouts,
            unit: state["unit"]?.stringValue,
            bodyweightKg: Balance.bodyweightKg(state),
            catalog: catalog,
            deltaSlow: params.deltaSlow
        )

        var activeSets: [ExtractedSet] = []
        let activeStartSec = (Recovery.numeric(active["start"]) ?? now) / 1000.0
        var cursorSec = activeStartSec + 60.0
        for e in Recovery.entries(active) {
            let eid = e["id"]?.stringValue ?? ""
            let mw = Recovery.muscles(e, catalog)
            guard !eid.isEmpty, !mw.isEmpty else { continue }
            let nmw = normalizeWeights(mw)
            for row in Recovery.rows(e) where Recovery.done(row) {
                let isW = Recovery.isWarmupRow(row)
                let load = Recovery.loadKg(e, row, active, o, row: row, catalog)
                let r = Recovery.numeric(row["r"])
                let atSec = Recovery.numeric(row["at"]).flatMap { $0 > 0 ? $0 / 1000.0 : nil }
                let ts = atSec ?? { cursorSec += defaultStepSec; return cursorSec }()
                if let at = atSec { cursorSec = max(cursorSec, at) }
                let d = setDose(set: row, reps: r, loadKg: load, priorAnchor1RM: nil, isWarmup: isW)
                activeSets.append(ExtractedSet(
                    sessionIdx: -1, dayOffset: 0, exId: eid, loadKg: load, reps: r ?? 0,
                    tSec: ts, derivedRestSec: nil, dose: d, musclesRaw: mw, musclesNorm: nmw,
                    cleanDelta: nil, cleanWeight: 0, isWarmup: isW
                ))
            }
        }

        let uDay = liveSessionReadiness(active: active, state: state, params: params, now: now, catalog: catalog)
        let fMech = exerciseFatigueAt(
            tSec: nextTSec,
            musclesNorm: normMW,
            priorHist: histSets,
            priorActive: activeSets,
            params: params,
            slowWindowSec: slowWindowHours * 3600.0
        )

        let dayRel = max(0.0, (nextTSec / 86400.0) - params.tRefDay)
        let normal1RM = exp(baselineA + params.slopeG * dayRel)
        let today1RM = normal1RM * exp(-fMech + uDay)
        let lossPct = max(0.0, (1.0 - exp(-fMech)) * 100.0)

        let predRepsToLimit = max(0.0, 30.0 * (today1RM / plannedLoadKg - 1.0) - 0.5)
        let predRepsAtTargetReserve = max(0.0, predRepsToLimit - targetReserve)
        let estRir = max(0.0, predRepsToLimit - targetReps)

        // Recommended weight for target reps at target reserve (snapped to step & bar floor)
        let recKg = today1RM / (1.0 + (targetReps + 0.5 + targetReserve) / 30.0)
        var cfg = target
        cfg["id"] = .string(exId)
        let rawInc = cfg["inc"]?.num ?? 0
        let step = rawInc > 0
            ? Session.convertIncrement(rawInc, from: storedUnit, to: displayUnit)
            : Session.defaultIncrement(exId, unit: displayUnit, catalog)
        let floor = Session.barFloor(state, exId, catalog, inUnit: displayUnit)
        let recInDisplay = displayUnit == "lb" ? (recKg / Recovery.lbToKg) : recKg
        let snappedRec = step > 0 ? Session.snapWeight(max(floor, recInDisplay), step) : max(floor, recInDisplay)

        // Condition R1 & R2: kg baseline comparison is exposed ONLY when validated == true.
        return NextSetPrediction(
            exerciseId: exId,
            predictedReps: (predRepsAtTargetReserve * 10.0).rounded() / 10.0,
            estimatedRIR: (estRir * 10.0).rounded() / 10.0,
            uDay: uDay,
            fMechanical: fMech,
            capacityLossPct: lossPct,
            recommendedDisplayWeight: snappedRec,
            normalMaxKg: params.validated ? (normal1RM * 10.0).rounded() / 10.0 : nil,
            todayMaxKg: params.validated ? (today1RM * 10.0).rounded() / 10.0 : nil,
            isValidated: params.validated
        )
    }
}
