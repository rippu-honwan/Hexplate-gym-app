import Foundation

/*
 * What the speed of a set's reps says (docs/dev/rep-counter.md), from RepCounter's repSizes and
 * repTimes. Speeds are relative: the watch integrates its own acceleration on one wrist.
 */
enum SetSpeed {
    /// Maximum number of per-rep normalized speed points persisted on `vel.reps`.
    static let maxRepSeries = 30

    /// { best, last, loss }: the best of the first three reps, the mean of the last two, and how
    /// much slower the last are (0.3: 30 % slower). Nil under 4 reps.
    /// Computed from the full `sizes` array before any `normalizedReps` truncation.
    static func summary(_ sizes: [Double]) -> [String: Double]? {
        guard sizes.count >= 4, let best = sizes.prefix(3).max(), best > 0 else { return nil }
        let last = (sizes[sizes.count - 1] + sizes[sizes.count - 2]) / 2
        let r = { (v: Double) in (v * 1000).rounded() / 1000 }
        return ["best": r(best), "last": r(last), "loss": r(max(0, 1 - last / best))]
    }

    /// Per-rep relative speeds normalized against the true `best` of the first three reps (`0...1`,
    /// 3 decimal places). When `sizes.count > maxRepSeries`, keeps the LAST `maxRepSeries` reps
    /// against that true `best` so end-of-set fatigue remains visible without distorting the scale.
    /// Returns empty when fewer than 4 reps were recorded or `best <= 0`.
    static func normalizedReps(_ sizes: [Double]) -> [Double] {
        guard sizes.count >= 4, let best = sizes.prefix(3).max(), best.isFinite, best > 0 else { return [] }
        let tail = sizes.count > maxRepSeries ? Array(sizes.suffix(maxRepSeries)) : sizes
        return tail.map { s in
            let ratio = s.isFinite ? min(1.0, max(0.0, s / best)) : 0.0
            return (ratio * 1000).rounded() / 1000
        }
    }

    /// Display-only experimental RIR hint derived from full-set relative wrist velocity loss.
    /// Requires at least 5 reps so short sets never produce guesses. Never persisted or written
    /// into logged `rir`/`rpe`/`effort`.
    static func experimentalRIRHint(_ sizes: [Double]) -> Int? {
        guard sizes.count >= 5, let best = sizes.prefix(3).max(), best.isFinite, best > 0 else { return nil }
        let last = (sizes[sizes.count - 1] + sizes[sizes.count - 2]) / 2
        guard last.isFinite else { return nil }
        let loss = max(0, 1 - last / best)
        return rirBucket(forLoss: loss)
    }

    /// Display-only experimental RIR hint from already-normalized `vel.reps` (`0...1`).
    static func experimentalRIRHint(normalizedReps reps: [Double]) -> Int? {
        guard reps.count >= 5 else { return nil }
        let last = (reps[reps.count - 1] + reps[reps.count - 2]) / 2
        guard last.isFinite else { return nil }
        let loss = max(0, 1 - last)
        return rirBucket(forLoss: loss)
    }

    private static func rirBucket(forLoss loss: Double) -> Int {
        if loss < 0.15 { return 4 }
        if loss < 0.25 { return 3 }
        if loss < 0.35 { return 2 }
        if loss < 0.45 { return 1 }
        return 0
    }

    /// The set is near failure: the last TWO reps each `limit`
    /// (0.3: 30 %) slower than the best of the first three, and no sooner than 60 % of the goal (at
    /// least rep 4). The old rule (one slow rep, or one long gap) fired in 12 of 17 sets, often
    /// mid-set; this one fired in 5 of 16, 0-2 reps before the end in most.
    static func fatigued(sizes: [Double], times: [Double], limit: Double, goal: Double? = nil) -> Bool {
        let need = max(4, Int(((goal ?? 0) * 0.6).rounded(.up)))
        guard limit > 0, sizes.count >= need, let best = sizes.prefix(3).max() else { return false }
        let slow = (1 - limit) * best
        return sizes[sizes.count - 1] < slow && sizes[sizes.count - 2] < slow
    }
}

/// How long the wrist has been still: the acceleration's RMS over about half a second under `floor`.
/// Measured on the user's sets: still 0.02-0.04 g, lifting 0.1-0.6 g.
struct Stillness {
    static let floor = 0.06
    private(set) var stillSince: Double?
    private var ms = 0.0
    private var started = false

    /// One sample: t in seconds, userAcceleration in g.
    mutating func push(t: Double, ax: Double, ay: Double, az: Double, hz: Double = MotionLog.hz) {
        let m = ax * ax + ay * ay + az * az
        ms = started ? ms + (m - ms) * 2 / hz : m
        started = true
        if ms.squareRoot() < Stillness.floor {
            if stillSince == nil { stillSince = t }
        } else {
            stillSince = nil
        }
    }

    func stillFor(at t: Double) -> Double { stillSince.map { t - $0 } ?? 0 }
}

/// The rest is long enough by heart rate. From the readings since the rest began
/// ([seconds since then, bpm]): at least `minRest` s in, the heart rate `drop` bpm or more under
/// its high of the first 40 s, and levelled off (it moved no more than 3 bpm over the last 20 s:
/// the quick part of the recovery is over). Replayed on 36 rests of 13-14 Nov (peaks 102-155 bpm):
/// a 10 bpm drop said ready in 23, a median 62 s in; a plain drop of 15 in 23, 54 s.
enum HRRest {
    static let minRest = 45.0, highWindow = 40.0, levelWindow = 20.0, levelTolerance = 3.0

    static func ready(_ readings: [(t: Double, bpm: Double)], drop: Double) -> Bool {
        guard drop > 0, let now = readings.last, now.t >= minRest else { return false }
        guard let high = readings.filter({ $0.t <= highWindow }).map({ $0.bpm }).max(), now.bpm <= high - drop else { return false }
        let recent = readings.filter { $0.t >= now.t - levelWindow }.map { $0.bpm }
        guard let first = readings.first, now.t - first.t >= levelWindow, recent.count >= 2,
              let hi = recent.max(), let lo = recent.min() else { return false }
        return hi - lo <= levelTolerance
    }
}
