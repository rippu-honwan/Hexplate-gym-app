import Foundation

/// Pure, offline statistical correlations engine (F12a) evaluating two clean, well-aligned pairs:
/// 1. Overnight sleep (`>= 7.5 h` vs `< 7.5 h`, ending on morning `D` via `Readiness.overnightWindow`)
///    -> same-day workout performance index (`%` vs rolling 28-day prior median e1RM).
/// 2. Previous-day protein target hit (`>= 90%` of effective daily goal on `D-1`, logged days only)
///    -> next-day HRV (`ms` on morning `D`) and next-day workout performance (`%` on day `D`).
///
/// Uses Welch's two-sample t-test with Satterthwaite degrees of freedom, exact two-tailed Student-t
/// p-values via the regularized incomplete beta function, and Holm–Bonferroni step-down control at
/// family-wise `alpha = 0.05`, gating on `n >= 10` per group and practical effect size.
public enum Correlations {
    public typealias Object = [String: JSONValue]

    public static let minSamplesPerGroup = 10
    public static let familyAlpha = 0.05
    public static let sleepThresholdHours = 7.5
    public static let proteinHitRatio = 0.90
    public static let minPerfEffectPct = 3.0
    public static let minHRVEffectMs = 3.0

    public struct DailyHealthPoint: Equatable, Sendable {
        public let day: String
        public let sleepHours: Double?
        public let hrvMs: Double?
        public let rhrBpm: Double?

        public init(day: String, sleepHours: Double? = nil, hrvMs: Double? = nil, rhrBpm: Double? = nil) {
            self.day = day
            self.sleepHours = sleepHours
            self.hrvMs = hrvMs
            self.rhrBpm = rhrBpm
        }
    }

    public enum PairKind: String, CaseIterable, Identifiable, Equatable, Sendable {
        case sleepToPerformance
        case proteinToHRV
        case proteinToPerformance

        public var id: String { rawValue }
    }

    public struct WelchResult: Equatable, Sendable {
        public let meanA: Double
        public let meanB: Double
        public let delta: Double
        public let tStatistic: Double
        public let df: Double
        public let pValue: Double
        public let nA: Int
        public let nB: Int
    }

    public struct Insight: Identifiable, Equatable, Sendable {
        public var id: String { pair.rawValue }
        public let pair: PairKind
        public let delta: Double
        public let meanA: Double
        public let meanB: Double
        public let nA: Int
        public let nB: Int
        public let pValue: Double
        public let adjustedPValue: Double

        public init(
            pair: PairKind,
            delta: Double,
            meanA: Double,
            meanB: Double,
            nA: Int,
            nB: Int,
            pValue: Double,
            adjustedPValue: Double
        ) {
            self.pair = pair
            self.delta = delta
            self.meanA = meanA
            self.meanB = meanB
            self.nA = nA
            self.nB = nB
            self.pValue = pValue
            self.adjustedPValue = adjustedPValue
        }
    }

    public struct CollectingProgress: Identifiable, Equatable, Sendable {
        public var id: String { pair.rawValue }
        public let pair: PairKind
        public let haveA: Int
        public let haveB: Int
        public let needed: Int
        public let missingProteinGoal: Bool

        public init(pair: PairKind, haveA: Int, haveB: Int, needed: Int = Correlations.minSamplesPerGroup, missingProteinGoal: Bool = false) {
            self.pair = pair
            self.haveA = haveA
            self.haveB = haveB
            self.needed = needed
            self.missingProteinGoal = missingProteinGoal
        }
    }

    public struct Report: Equatable, Sendable {
        public let insights: [Insight]
        public let collecting: [CollectingProgress]

        public init(insights: [Insight], collecting: [CollectingProgress]) {
            self.insights = insights
            self.collecting = collecting
        }
    }

    // MARK: - Exact Student-t CDF, Welch's Test & Holm–Bonferroni

    /// Exact two-tailed Student-t p-value via the regularized incomplete beta function `I_x(df/2, 0.5)`.
    /// Returns `nil` when `df < 1` or inputs are non-finite.
    public static func studentTTwoTailedPValue(t: Double, df: Double) -> Double? {
        guard t.isFinite, df.isFinite, df >= 1.0 else { return nil }
        if t == 0 { return 1.0 }
        let t2 = t * t
        guard t2.isFinite else { return 0.0 }
        let x = df / (df + t2)
        if x <= 0 { return 0.0 }
        if x >= 1 { return 1.0 }
        guard let p = regularizedIncompleteBeta(x: x, a: df / 2.0, b: 0.5), p.isFinite else { return nil }
        return min(1.0, max(0.0, p))
    }

    /// Welch's two-sample t-test (group A minus group B).
    /// Returns `nil` when either group has `< 2` observations or pooled standard error is `0` or non-finite.
    public static func welchTest(a: [Double], b: [Double]) -> WelchResult? {
        guard a.count >= 2, b.count >= 2 else { return nil }
        let nA = Double(a.count), nB = Double(b.count)
        let meanA = a.reduce(0, +) / nA
        let meanB = b.reduce(0, +) / nB
        let varA = a.reduce(0.0) { $0 + ($1 - meanA) * ($1 - meanA) } / (nA - 1.0)
        let varB = b.reduce(0.0) { $0 + ($1 - meanB) * ($1 - meanB) } / (nB - 1.0)
        guard varA.isFinite, varB.isFinite else { return nil }

        let se2 = varA / nA + varB / nB
        guard se2.isFinite, se2 > 0 else { return nil }
        let se = se2.squareRoot()
        guard se.isFinite, se > 0 else { return nil }

        let denom = (varA / nA) * (varA / nA) / (nA - 1.0) + (varB / nB) * (varB / nB) / (nB - 1.0)
        guard denom.isFinite, denom > 0 else { return nil }
        let df = (se2 * se2) / denom
        let tStat = (meanA - meanB) / se
        guard let p = studentTTwoTailedPValue(t: tStat, df: df) else { return nil }

        return WelchResult(
            meanA: meanA,
            meanB: meanB,
            delta: meanA - meanB,
            tStatistic: tStat,
            df: df,
            pValue: p,
            nA: a.count,
            nB: b.count
        )
    }

    /// Holm–Bonferroni step-down procedure at family-wise `alpha` (stops at first non-rejection).
    public static func holmBonferroni(pValues: [Double], alpha: Double = familyAlpha) -> [(rejected: Bool, adjustedP: Double)] {
        let m = pValues.count
        guard m > 0 else { return [] }
        let order = (0..<m).sorted { a, b in
            pValues[a] != pValues[b] ? pValues[a] < pValues[b] : a < b
        }
        var results = Array(repeating: (rejected: false, adjustedP: 1.0), count: m)
        var runningMaxAdj = 0.0
        var stopped = false

        for (rank, idx) in order.enumerated() {
            let factor = Double(m - rank)
            let p = pValues[idx]
            let rawAdj = min(1.0, max(0.0, p * factor))
            runningMaxAdj = max(runningMaxAdj, rawAdj)
            if !stopped && p < alpha / factor {
                results[idx] = (rejected: true, adjustedP: runningMaxAdj)
            } else {
                stopped = true
                results[idx] = (rejected: false, adjustedP: runningMaxAdj)
            }
        }
        return results
    }

    // MARK: - Main Analysis Pipeline

    /// Computes personal sleep/protein correlations against rolling 28-day prior median e1RM and next-day HRV.
    public static func analyze(
        state: Object,
        health: [DailyHealthPoint],
        externalNutrition: [String: Nutrition.Macros] = [:],
        catalog: ExerciseCatalog
    ) -> Report {
        let perfByDay = workoutPerformanceIndex(state: state, catalog: catalog)
        var healthByDay: [String: DailyHealthPoint] = [:]
        for pt in health { healthByDay[pt.day] = pt }

        // 1. Sleep (>= 7.5h vs < 7.5h ending on morning D) -> same-day workout performance index.
        var sleepGoodPerf: [Double] = []
        var sleepShortPerf: [Double] = []
        for (day, perf) in perfByDay {
            guard let hrs = healthByDay[day]?.sleepHours, hrs.isFinite, hrs > 0 else { continue }
            if hrs >= sleepThresholdHours {
                sleepGoodPerf.append(perf)
            } else {
                sleepShortPerf.append(perf)
            }
        }

        // 2. Protein hit (>= 90% goal on D-1, only on days with logged kcal > 0) -> next-day HRV & performance on D.
        let goals = Nutrition.effectiveGoals(state)
        let proteinGoal = goals.protein ?? 0
        let hasProteinGoal = proteinGoal.isFinite && proteinGoal > 0

        var protHitHRV: [Double] = []
        var protMissHRV: [Double] = []
        var protHitPerf: [Double] = []
        var protMissPerf: [Double] = []

        if hasProteinGoal {
            let proteinHitThreshold = proteinGoal * proteinHitRatio
            // Collect candidate day D values that have either HRV or workout performance.
            let candidateDays = Set(healthByDay.keys).union(perfByDay.keys)
            for day in candidateDays {
                guard let prevDay = Day.adding(-1, to: day) else { continue }
                let totals = Nutrition.dailyTotals(state, day: prevDay, external: externalNutrition[prevDay])
                // Only evaluate days where nutrition was actually logged (> 0 kcal).
                guard totals.total.kcal > 0 else { continue }
                let hit = totals.total.protein >= proteinHitThreshold
                if let hrv = healthByDay[day]?.hrvMs, hrv.isFinite, hrv > 0 {
                    if hit { protHitHRV.append(hrv) } else { protMissHRV.append(hrv) }
                }
                if let perf = perfByDay[day] {
                    if hit { protHitPerf.append(perf) } else { protMissPerf.append(perf) }
                }
            }
        }

        struct Candidate {
            let pair: PairKind
            let a: [Double]
            let b: [Double]
            let minEffect: Double
            let missingGoal: Bool
        }
        let candidates: [Candidate] = [
            Candidate(pair: .sleepToPerformance, a: sleepGoodPerf, b: sleepShortPerf, minEffect: minPerfEffectPct, missingGoal: false),
            Candidate(pair: .proteinToHRV, a: protHitHRV, b: protMissHRV, minEffect: minHRVEffectMs, missingGoal: !hasProteinGoal),
            Candidate(pair: .proteinToPerformance, a: protHitPerf, b: protMissPerf, minEffect: minPerfEffectPct, missingGoal: !hasProteinGoal),
        ]

        var tested: [(candidate: Candidate, welch: WelchResult)] = []
        var collecting: [CollectingProgress] = []

        for c in candidates {
            if c.missingGoal {
                collecting.append(CollectingProgress(pair: c.pair, haveA: 0, haveB: 0, needed: minSamplesPerGroup, missingProteinGoal: true))
                continue
            }
            if c.a.count >= minSamplesPerGroup, c.b.count >= minSamplesPerGroup, let w = welchTest(a: c.a, b: c.b) {
                tested.append((c, w))
            } else {
                collecting.append(CollectingProgress(pair: c.pair, haveA: c.a.count, haveB: c.b.count, needed: minSamplesPerGroup, missingProteinGoal: false))
            }
        }

        var insights: [Insight] = []
        if !tested.isEmpty {
            let holm = holmBonferroni(pValues: tested.map { $0.welch.pValue }, alpha: familyAlpha)
            for (i, item) in tested.enumerated() {
                let adj = holm[i]
                if adj.rejected && abs(item.welch.delta) >= item.candidate.minEffect {
                    insights.append(Insight(
                        pair: item.candidate.pair,
                        delta: (item.welch.delta * 10).rounded() / 10,
                        meanA: (item.welch.meanA * 10).rounded() / 10,
                        meanB: (item.welch.meanB * 10).rounded() / 10,
                        nA: item.welch.nA,
                        nB: item.welch.nB,
                        pValue: item.welch.pValue,
                        adjustedPValue: adj.adjustedP
                    ))
                }
            }
        }
        return Report(insights: insights, collecting: collecting)
    }

    // MARK: - Rolling 28-Day Prior Median e1RM Performance Index

    /// Computes each workout day's performance index (`%` vs each exercise's rolling 28-day prior median e1RM).
    /// Excludes warm-ups, assisted/non-reps exercises, and adapted/generated/`noProg` sessions.
    public static func workoutPerformanceIndex(state: Object, catalog: ExerciseCatalog) -> [String: Double] {
        let workouts = (state["workouts"]?.arrayValue ?? []).compactMap(\.object).enumerated()
            .compactMap { idx, w -> (day: String, start: Double, idx: Int, w: Object)? in
                guard let d = w["d"]?.stringValue, Day.date(d) != nil else { return nil }
                // Exclude adapted, generated, and excludeFromProgression workouts (RC #4).
                if w["excludeFromProgression"] == .bool(true) { return nil }
                if w["generated"] == .bool(true) { return nil }
                if let af = w["adaptedFrom"], af != .null { return nil }
                return (d, w["start"]?.num ?? 0, idx, w)
            }
            .sorted { a, b in
                if a.day != b.day { return a.day < b.day }
                if a.start != b.start { return a.start < b.start }
                return a.idx < b.idx
            }

        let cal = Calendar(identifier: .gregorian)
        let unit = state["unit"]?.stringValue
        let lbToKg = 0.45359237
        let isLb = unit == "lb"

        // Track chronological exercise e1RMs: exId -> [(day, date, best1RM)]
        var history: [String: [(day: String, date: Date, e1rm: Double)]] = [:]
        var perfByDay: [String: [Double]] = [:]

        for item in workouts {
            guard let date = Day.date(item.day) else { continue }
            var sessionDeltas: [Double] = []
            var sessionBests: [String: Double] = [:]

            for e in (item.w["entries"]?.arrayValue ?? []).compactMap(\.object) {
                if e["noProg"] == .bool(true) { continue }
                guard let exId = e["id"]?.stringValue, !exId.isEmpty else { continue }
                let target = e["target"]?.object ?? [:]
                var cfg = target; cfg["id"] = .string(exId)
                guard RoutineOps.mode(cfg, catalog: catalog) == "reps" else { continue }
                if Session.isAssisted(cfg, catalog) { continue }

                var best = 0.0
                for rawSet in e["sets"]?.arrayValue ?? [] {
                    guard let s = rawSet.object, s["done"] == .bool(true), !Session.isWarmup(rawSet) else { continue }
                    let loadRaw = s["w"]?.num ?? 0
                    let reps = s["r"]?.num ?? 0
                    let loadKg = isLb ? loadRaw * lbToKg : loadRaw
                    guard loadKg > 0, reps >= 1, reps <= 30,
                          let est = Stats.estimate1RM(loadKg, reps), est > best else { continue }
                    best = est
                }
                if best > 0 {
                    sessionBests[exId] = max(sessionBests[exId] ?? 0, best)
                }
            }

            // Compare each exercise's best against its rolling [D-28, D-1] prior median (requiring >= 2 prior sessions).
            for (exId, best) in sessionBests {
                let prior = (history[exId] ?? []).compactMap { prev -> Double? in
                    guard prev.day < item.day,
                          let diff = cal.dateComponents([.day], from: prev.date, to: date).day,
                          diff >= 1, diff <= 28 else { return nil }
                    return prev.e1rm
                }
                if prior.count >= 2, let med = median(prior), med > 0 {
                    let pct = ((best / med) - 1.0) * 100.0
                    if pct.isFinite {
                        sessionDeltas.append(min(30.0, max(-30.0, pct)))
                    }
                }
                history[exId, default: []].append((item.day, date, best))
            }

            if !sessionDeltas.isEmpty {
                let meanDelta = sessionDeltas.reduce(0, +) / Double(sessionDeltas.count)
                perfByDay[item.day, default: []].append(meanDelta)
            }
        }

        var out: [String: Double] = [:]
        for (day, vals) in perfByDay where !vals.isEmpty {
            out[day] = vals.reduce(0, +) / Double(vals.count)
        }
        return out
    }

    // MARK: - Regularized Incomplete Beta Function (Lentz's Continued Fraction)

    private static func regularizedIncompleteBeta(x: Double, a: Double, b: Double) -> Double? {
        guard x.isFinite, a > 0, b > 0 else { return nil }
        if x <= 0 { return 0 }
        if x >= 1 { return 1 }
        let lnB = lgamma(a) + lgamma(b) - lgamma(a + b)
        let front = exp(a * log(x) + b * log(1.0 - x) - lnB)
        guard front.isFinite else { return x < (a + 1.0) / (a + b + 2.0) ? 0.0 : 1.0 }
        if x < (a + 1.0) / (a + b + 2.0) {
            return front * betacf(x: x, a: a, b: b) / a
        } else {
            return 1.0 - front * betacf(x: 1.0 - x, a: b, b: a) / b
        }
    }

    private static func betacf(x: Double, a: Double, b: Double) -> Double {
        let maxIter = 200
        let eps = 3.0e-12
        let fpmin = 1.0e-30
        let qab = a + b
        let qap = a + 1.0
        let qam = a - 1.0
        var c = 1.0
        var d = 1.0 - qab * x / qap
        if abs(d) < fpmin { d = fpmin }
        d = 1.0 / d
        var h = d

        for m in 1...maxIter {
            let mD = Double(m)
            let m2 = 2.0 * mD
            var aa = mD * (b - mD) * x / ((qam + m2) * (a + m2))
            d = 1.0 + aa * d
            if abs(d) < fpmin { d = fpmin }
            c = 1.0 + aa / c
            if abs(c) < fpmin { c = fpmin }
            d = 1.0 / d
            h *= d * c

            aa = -(a + mD) * (qab + mD) * x / ((a + m2) * (qap + m2))
            d = 1.0 + aa * d
            if abs(d) < fpmin { d = fpmin }
            c = 1.0 + aa / c
            if abs(c) < fpmin { c = fpmin }
            d = 1.0 / d
            let del = d * c
            h *= del
            if abs(del - 1.0) < eps { break }
        }
        return h
    }

    private static func median(_ values: [Double]) -> Double? {
        guard !values.isEmpty else { return nil }
        let s = values.sorted()
        let mid = s.count / 2
        return s.count % 2 == 1 ? s[mid] : (s[mid - 1] + s[mid]) / 2.0
    }
}
