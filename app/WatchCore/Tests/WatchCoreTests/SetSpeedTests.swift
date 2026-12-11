import XCTest
@testable import WatchCore

final class SetSpeedTests: XCTestCase {
    func testSummary() {
        XCTAssertNil(SetSpeed.summary([1, 1, 1]))
        let s = SetSpeed.summary([0.9, 1.0, 0.95, 0.8, 0.7, 0.5])
        XCTAssertEqual(s?["best"], 1.0)
        XCTAssertEqual(s?["last"], 0.6)
        XCTAssertEqual(s?["loss"], 0.4)
    }

    func testNormalizedRepsAnd35RepTailTruncation() {
        XCTAssertEqual(SetSpeed.normalizedReps([1, 1, 1]), [])
        let norm = SetSpeed.normalizedReps([0.9, 1.0, 0.95, 0.8, 0.7, 0.5])
        XCTAssertEqual(norm, [0.9, 1.0, 0.95, 0.8, 0.7, 0.5])

        // 35 reps: true best (2.0) is in first 3 reps; tail 30 are normalized against 2.0,
        // preserving end-of-set fatigue rather than re-normalizing against the truncated window.
        var thirtyFive = [1.8, 2.0, 1.9] + Array(repeating: 1.5, count: 30) + [1.0, 0.8]
        XCTAssertEqual(thirtyFive.count, 35)
        let truncated = SetSpeed.normalizedReps(thirtyFive)
        XCTAssertEqual(truncated.count, 30)
        XCTAssertEqual(truncated.first, 0.75) // 1.5 / 2.0
        XCTAssertEqual(truncated[truncated.count - 2], 0.5) // 1.0 / 2.0
        XCTAssertEqual(truncated.last, 0.4) // 0.8 / 2.0
        // Full summary matches the same true best (2.0) and last mean (0.9) -> loss 0.55.
        let sum = SetSpeed.summary(thirtyFive)
        XCTAssertEqual(sum?["best"], 2.0)
        XCTAssertEqual(sum?["last"], 0.9)
        XCTAssertEqual(sum?["loss"], 0.55)
        // Hint from full sizes and from truncated normalized tail both yield 0 RIR.
        XCTAssertEqual(SetSpeed.experimentalRIRHint(thirtyFive), 0)
        XCTAssertEqual(SetSpeed.experimentalRIRHint(normalizedReps: truncated), 0)
        thirtyFive.removeAll()
    }

    func testExperimentalRIRHintRequiresFiveReps() {
        XCTAssertNil(SetSpeed.experimentalRIRHint([1.0, 0.9, 0.8]))
        XCTAssertNil(SetSpeed.experimentalRIRHint([1.0, 0.9, 0.8, 0.7]), "4 reps must still return nil")
        XCTAssertNil(SetSpeed.experimentalRIRHint(normalizedReps: [1.0, 0.9, 0.8, 0.7]))
        XCTAssertEqual(SetSpeed.experimentalRIRHint([1.0, 1.0, 1.0, 0.95, 0.90]), 4) // loss 0.075
        XCTAssertEqual(SetSpeed.experimentalRIRHint([1.0, 1.0, 1.0, 0.82, 0.78]), 3) // loss 0.20
        XCTAssertEqual(SetSpeed.experimentalRIRHint([1.0, 1.0, 1.0, 0.72, 0.68]), 2) // loss 0.30
        XCTAssertEqual(SetSpeed.experimentalRIRHint([1.0, 1.0, 1.0, 0.62, 0.58]), 1) // loss 0.40
        XCTAssertEqual(SetSpeed.experimentalRIRHint([1.0, 1.0, 1.0, 0.50, 0.46]), 0) // loss 0.52
    }

    func testFatigued() {
        let t = [0.0, 2, 4, 6, 8, 10]
        XCTAssertFalse(SetSpeed.fatigued(sizes: [1, 1, 1, 0.9, 0.85, 0.8], times: t, limit: 0.3))
        XCTAssertFalse(SetSpeed.fatigued(sizes: [1, 1, 1, 0.9, 0.9, 0.6], times: t, limit: 0.3), "one slow rep is not enough")
        XCTAssertTrue(SetSpeed.fatigued(sizes: [1, 1, 1, 0.9, 0.6, 0.6], times: t, limit: 0.3), "two in a row")
        XCTAssertFalse(SetSpeed.fatigued(sizes: [1, 1, 1, 0.9, 0.6, 0.6], times: t, limit: 0), "off")
        XCTAssertFalse(SetSpeed.fatigued(sizes: [1, 1, 1, 0.9, 0.6, 0.6], times: t, limit: 0.3, goal: 12), "under 60 % of a goal of 12")
        XCTAssertFalse(SetSpeed.fatigued(sizes: [1, 1, 1, 1, 1, 1], times: [0, 2, 4, 6, 8, 13], limit: 0.3), "a long gap alone is not fatigue")
    }

    func testStillness() {
        var s = Stillness()
        var t = 0.0
        for i in 0..<100 { s.push(t: t, ax: 0.4 * sin(Double(i) / 3), ay: 0, az: 0); t += 0.02 }
        XCTAssertEqual(s.stillFor(at: t), 0, "lifting")
        for _ in 0..<350 { s.push(t: t, ax: 0.01, ay: 0.01, az: 0); t += 0.02 }
        XCTAssertGreaterThan(s.stillFor(at: t), 4, "still for the last seconds")
    }

    func testHRRest() {
        // high 130 after the set, down to 116 by 40 s, then flat
        var r: [(t: Double, bpm: Double)] = [(0, 125), (5, 130), (15, 126), (25, 121), (35, 117), (45, 116), (55, 116), (65, 115)]
        XCTAssertTrue(HRRest.ready(r, drop: 10))
        XCTAssertFalse(HRRest.ready(r, drop: 20), "never 20 under the high")
        XCTAssertFalse(HRRest.ready(Array(r.prefix(5)), drop: 10), "before 45 s")
        r.append((75, 109))
        XCTAssertFalse(HRRest.ready(r, drop: 10), "still falling fast: not levelled")
        XCTAssertFalse(HRRest.ready(r, drop: 0), "off")
    }
}
