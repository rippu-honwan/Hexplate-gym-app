import Foundation
import XCTest
@testable import HexplateCore

final class DailyHealthTests: XCTestCase {
    typealias Object = [String: JSONValue]

    private func baseDoc(ts: Double = 1_000, dailyHealth: Object? = nil) -> Object {
        var doc: Object = [
            "unit": .string("kg"),
            "workouts": .array([]),
            "routines": .array([]),
            "week": .object([:]),
            "dayPlan": .object([:]),
            "bodyweight": .array([]),
            "measurements": .array([]),
            "customEx": .array([]),
            "_ts": .number(ts),
        ]
        if let dailyHealth { doc["dailyHealth"] = .object(dailyHealth) }
        return doc
    }

    private func dayEntry(
        sleepH: Double? = nil,
        hrvMs: Double? = nil,
        rhr: Double? = nil,
        f: [String: Double] = [:],
        by: [String: String] = [:]
    ) -> JSONValue {
        var o: Object = [:]
        if let sleepH { o["sleepH"] = .number(sleepH) }
        if let hrvMs { o["hrvMs"] = .number(hrvMs) }
        if let rhr { o["rhr"] = .number(rhr) }
        if !f.isEmpty { o["_f"] = .object(f.mapValues(JSONValue.number)) }
        if !by.isEmpty { o["_by"] = .object(by.mapValues(JSONValue.string)) }
        return .object(o)
    }

    // C3(a): Commutativity, associativity, and idempotence of DailyHealth.merge, including _f ties
    // resolved deterministically by _by and then numeric value.
    func testMergeCommutativeAssociativeIdempotentAndTieBreakers() {
        let a: Object = [
            "2026-12-16": dayEntry(sleepH: 7.5, hrvMs: 52.0, rhr: 54.0,
                                   f: ["sleepH": 100, "hrvMs": 200, "rhr": 300],
                                   by: ["sleepH": "devA", "hrvMs": "devA", "rhr": "devA"]),
            "2026-12-17": dayEntry(hrvMs: 48.5, f: ["hrvMs": 250], by: ["hrvMs": "devA"]),
        ]
        let b: Object = [
            "2026-12-16": dayEntry(sleepH: 7.2, hrvMs: 55.0, rhr: 51.0,
                                   f: ["sleepH": 100, "hrvMs": 200, "rhr": 150],
                                   by: ["sleepH": "devB", "hrvMs": "devA", "rhr": "devB"]),
            "2026-12-17": dayEntry(sleepH: 8.0, f: ["sleepH": 260], by: ["sleepH": "devB"]),
        ]
        let c: Object = [
            "2026-12-16": dayEntry(sleepH: 6.9, hrvMs: 58.0, rhr: 53.0,
                                   f: ["sleepH": 100, "hrvMs": 200, "rhr": 300],
                                   by: ["sleepH": "devC", "hrvMs": "devA", "rhr": "devC"]),
            "2026-12-15": dayEntry(rhr: 50.0, f: ["rhr": 90], by: ["rhr": "devC"]),
        ]

        func m(_ x: Object, _ y: Object) -> Object {
            DailyHealth.merge(local: x, server: y, localReset: 0, serverReset: 0, localResetIds: nil, serverResetIds: nil)
        }

        // Commutativity on ties
        let ab = m(a, b)
        let ba = m(b, a)
        XCTAssertEqual(ab, ba)
        // sleepH tied at ts=100 -> _by "devB" > "devA" -> 7.2
        XCTAssertEqual(ab["2026-12-16"]?.object?["sleepH"], .number(7.2))
        XCTAssertEqual(ab["2026-12-16"]?.object?["_by"]?.object?["sleepH"], .string("devB"))
        // hrvMs tied at ts=200 & same _by "devA" -> numeric value 55.0 > 52.0
        XCTAssertEqual(ab["2026-12-16"]?.object?["hrvMs"], .number(55.0))
        // rhr higher ts=300 wins -> 54.0
        XCTAssertEqual(ab["2026-12-16"]?.object?["rhr"], .number(54.0))

        // Associativity
        XCTAssertEqual(m(m(a, b), c), m(a, m(b, c)))

        // Idempotence
        XCTAssertEqual(m(a, a), a)
        XCTAssertEqual(m(ab, ab), ab)

        // Deterministic pseudo-random fuzzing over 30 triples
        var seed: UInt64 = 0x5EED_1B20_2612
        func nextRand() -> UInt64 {
            seed = seed &* 6364136223846793005 &+ 1442695040888963407
            return seed
        }
        func randomMap() -> Object {
            var out: Object = [:]
            let days = ["2026-12-14", "2026-12-15", "2026-12-16"]
            let writers = ["devA", "devB", "devC", ""]
            for day in days where (nextRand() % 3) != 0 {
                var o: Object = [:]
                var f: Object = [:]
                var by: Object = [:]
                for key in DailyHealth.metricKeys where (nextRand() % 2) == 0 {
                    let val = Double(40 + Int(nextRand() % 40)) + Double(nextRand() % 10) * 0.1
                    let ts = Double(100 + Int(nextRand() % 4) * 10)
                    let w = writers[Int(nextRand() % UInt64(writers.count))]
                    o[key] = .number(val)
                    f[key] = .number(ts)
                    if !w.isEmpty { by[key] = .string(w) }
                }
                if !o.isEmpty {
                    o["_f"] = .object(f)
                    if !by.isEmpty { o["_by"] = .object(by) }
                    out[day] = .object(o)
                }
            }
            return out
        }

        for _ in 0..<30 {
            let x = randomMap()
            let y = randomMap()
            let z = randomMap()
            XCTAssertEqual(m(x, y), m(y, x), "Commutativity failed")
            XCTAssertEqual(m(m(x, y), z), m(x, m(y, z)), "Associativity failed")
            XCTAssertEqual(m(x, x), x, "Idempotence failed")
        }
    }

    // C3(b): Two-device convergence through HexMerge.merge both ways + no oscillation on losing writer.
    func testTwoDeviceConvergenceAndAntiOscillation() throws {
        var docA = try StateDocument(root: baseDoc(ts: 1_000))
        var docB = try StateDocument(root: baseDoc(ts: 1_000))

        // Device A writes D-1 hrvMs at t=2000
        docA.change(at: 2_000) { root in
            let changed = DailyHealth.applyWindow(
                [DailyHealth.DayInput(day: "2026-12-17", hrvMs: 55.2)],
                into: &root,
                today: "2026-12-18",
                writerId: "iphone-a"
            )
            XCTAssertTrue(changed)
        }

        // Device B (offline) writes D-1 sleepH and a different hrvMs at t=3000
        docB.change(at: 3_000) { root in
            let changed = DailyHealth.applyWindow(
                [DailyHealth.DayInput(day: "2026-12-17", sleepH: 7.45, hrvMs: 58.1)],
                into: &root,
                today: "2026-12-18",
                writerId: "iphone-b"
            )
            XCTAssertTrue(changed)
        }

        let mergedAB = try HexMerge.merge(docA.root, docB.root, now: 4_000)
        let mergedBA = try HexMerge.merge(docB.root, docA.root, now: 4_000)
        XCTAssertEqual(mergedAB["dailyHealth"], mergedBA["dailyHealth"])

        // Both sleepH (from B) and hrvMs (B won at ts=3000 > 2000) are present
        let day = try XCTUnwrap(mergedAB["dailyHealth"]?.object?["2026-12-17"]?.object)
        XCTAssertEqual(day["sleepH"], .number(7.45))
        XCTAssertEqual(day["hrvMs"], .number(58.1))
        XCTAssertEqual(day["_by"]?.object?["hrvMs"], .string("iphone-b"))
        XCTAssertEqual(day["_by"]?.object?["sleepH"], .string("iphone-b"))

        // Subsequent applyWindow on losing writer (iphone-a) is a strict no-op (no oscillation!)
        var afterSync = mergedAB
        let changedAgain = DailyHealth.applyWindow(
            [DailyHealth.DayInput(day: "2026-12-17", sleepH: 7.1, hrvMs: 55.2)],
            into: &afterSync,
            today: "2026-12-18",
            writerId: "iphone-a"
        )
        XCTAssertFalse(changedAgain)
        XCTAssertEqual(afterSync["dailyHealth"], mergedAB["dailyHealth"])

        // Missing field (rhr) CAN still be filled by iphone-a without touching sleepH/hrvMs
        let filledMissing = DailyHealth.applyWindow(
            [DailyHealth.DayInput(day: "2026-12-17", sleepH: 7.1, hrvMs: 55.2, rhr: 51.4)],
            into: &afterSync,
            today: "2026-12-18",
            writerId: "iphone-a"
        )
        XCTAssertTrue(filledMissing)
        XCTAssertEqual(afterSync["dailyHealth"]?.object?["2026-12-17"]?.object?["rhr"], .number(51.4))
        XCTAssertEqual(afterSync["dailyHealth"]?.object?["2026-12-17"]?.object?["hrvMs"], .number(58.1))
        XCTAssertEqual(afterSync["dailyHealth"]?.object?["2026-12-17"]?.object?["_by"]?.object?["rhr"], .string("iphone-a"))
    }

    // C3(c) & C3(d): _ts strictly exceeds every dailyHealth._f[k] after finalize & change,
    // and takeMergedCopy-style StateDocument(root:) + change { _ in } leaves every _f untouched.
    func testTimestampMonotonicityAndTakeMergedCopyNoOp() throws {
        var doc = try StateDocument(root: baseDoc(ts: 1_000))
        doc.change(at: 5_000) { root in
            DailyHealth.applyWindow(
                [DailyHealth.DayInput(day: "2026-12-17", sleepH: 7.5, hrvMs: 54.0)],
                into: &root,
                today: "2026-12-18",
                writerId: "dev1"
            )
        }

        // Document _ts >= field _f, and subsequent unrelated change strictly advances _ts above _f
        let f0 = DailyHealth.highestTs(doc.root)
        XCTAssertEqual(f0, 5_000)
        XCTAssertNil(doc.root["edited"]?.object?["dailyHealth"], "dailyHealth must stay out of SyncStamps edited")

        // Even with a stale wall clock (100), StateDocument.change keeps _ts strictly above highest _f
        doc.change(at: 100) { root in
            root["unit"] = .string("lb")
        }
        XCTAssertGreaterThan(doc.timestamp, f0)
        // Unchanged dailyHealth _f stamps remain untouched
        XCTAssertEqual(doc.root["dailyHealth"]?.object?["2026-12-17"]?.object?["_f"]?.object?["sleepH"], .number(5_000))

        // After HexMerge.finalize, document _ts > every dailyHealth._f[k]
        var merged = try HexMerge.merge(doc.root, baseDoc(ts: 1_000), now: 6_000)
        HexMerge.finalize(&merged, floor: 0)
        XCTAssertGreaterThan(merged["_ts"]?.numberValue ?? 0, DailyHealth.highestTs(merged))

        // takeMergedCopy pattern: StateDocument(root: merged) + change { _ in } leaves _f untouched
        let beforeHealth = merged["dailyHealth"]
        var adopted = try StateDocument(root: merged)
        adopted.change(at: 9_999) { _ in }
        XCTAssertEqual(adopted.root["dailyHealth"], beforeHealth)
    }

    func testWindowBoundariesNoNilWipeZeroChurnAndResets() throws {
        var doc = try StateDocument(root: baseDoc(ts: 1_000))
        doc.change(at: 2_000) { root in
            let changed = DailyHealth.applyWindow(
                [
                    DailyHealth.DayInput(day: "2026-12-10", sleepH: 7.0), // D-8: outside 7-day window
                    DailyHealth.DayInput(day: "2026-12-11", sleepH: 7.256, hrvMs: 50.14, rhr: 53.0), // D-7: included
                    DailyHealth.DayInput(day: "2026-12-17", sleepH: 8.0, hrvMs: 60.0), // D-1: included
                    DailyHealth.DayInput(day: "2026-12-18", sleepH: 6.0, hrvMs: 45.0), // today: excluded!
                    DailyHealth.DayInput(day: "2026-12-19", sleepH: 6.0), // future: excluded!
                ],
                into: &root,
                today: "2026-12-18",
                writerId: "dev1",
                windowDays: 7
            )
            XCTAssertTrue(changed)
        }

        let dh = try XCTUnwrap(doc.root["dailyHealth"]?.object)
        XCTAssertNil(dh["2026-12-10"])
        XCTAssertNil(dh["2026-12-18"])
        XCTAssertNil(dh["2026-12-19"])
        XCTAssertEqual(dh["2026-12-11"]?.object?["sleepH"], .number(7.26))
        XCTAssertEqual(dh["2026-12-11"]?.object?["hrvMs"], .number(50.1))
        XCTAssertEqual(dh["2026-12-17"]?.object?["sleepH"], .number(8.0))
        XCTAssertNil(dh["2026-12-17"]?.object?["rhr"])

        // Zero-churn repeat write returns false & never nil-wipes stored fields
        var copy = doc.root
        let repeatChanged = DailyHealth.applyWindow(
            [DailyHealth.DayInput(day: "2026-12-17", sleepH: nil, hrvMs: 60.0, rhr: nil)],
            into: &copy,
            today: "2026-12-18",
            writerId: "dev1"
        )
        XCTAssertFalse(repeatChanged)
        XCTAssertEqual(copy["dailyHealth"]?.object?["2026-12-17"]?.object?["sleepH"], .number(8.0))

        // HexMerge.changes counts dailyHealth diffs
        XCTAssertEqual(try HexMerge.changes(doc.root, since: baseDoc(ts: 1_000)), 2)

        // resetAt per-field filtering drops fields with _f <= resetAt and preserves newer fields
        var serverDoc = baseDoc(ts: 5_000)
        serverDoc["resetAt"] = .number(2_500)
        var localDoc = doc.root
        // Update only rhr on 2026-12-17 at ts=3_000 (> resetAt)
        var localState = try StateDocument(root: localDoc)
        localState.change(at: 3_000) { root in
            DailyHealth.applyWindow(
                [DailyHealth.DayInput(day: "2026-12-17", rhr: 49.5)],
                into: &root,
                today: "2026-12-18",
                writerId: "dev1"
            )
        }
        localDoc = localState.root
        let afterFullReset = try HexMerge.merge(localDoc, serverDoc, now: 6_000)
        XCTAssertNil(afterFullReset["dailyHealth"]?.object?["2026-12-11"])
        XCTAssertNil(afterFullReset["dailyHealth"]?.object?["2026-12-17"]?.object?["sleepH"])
        XCTAssertEqual(afterFullReset["dailyHealth"]?.object?["2026-12-17"]?.object?["rhr"], .number(49.5))

        // Selective resetIds["dailyHealth"] drops only listed days
        var selectiveReset = baseDoc(ts: 5_000)
        selectiveReset["resetAt"] = .number(4_000)
        selectiveReset["resetIds"] = .object(["dailyHealth": .array([.string("2026-12-11")])])
        let afterSelective = try HexMerge.merge(localDoc, selectiveReset, now: 6_000)
        XCTAssertNil(afterSelective["dailyHealth"]?.object?["2026-12-11"])
        XCTAssertEqual(afterSelective["dailyHealth"]?.object?["2026-12-17"]?.object?["sleepH"], .number(8.0))
    }

    func testBackupExportStripsDailyHealthByDefaultAndPreservesWhenOptedIn() throws {
        var doc = try StateDocument(root: baseDoc(ts: 1_000))
        doc.change(at: 2_000) { root in
            DailyHealth.applyWindow(
                [DailyHealth.DayInput(day: "2026-12-17", sleepH: 7.5, hrvMs: 55.0, rhr: 52.0)],
                into: &root,
                today: "2026-12-18",
                writerId: "dev1"
            )
        }

        let strippedData = try doc.backupExportData(includeDailyHealth: false)
        let strippedDoc = try StateDocument(data: strippedData)
        XCTAssertNil(strippedDoc.root["dailyHealth"])
        XCTAssertEqual(strippedDoc.root["unit"], .string("kg"))

        let fullData = try doc.backupExportData(includeDailyHealth: true)
        let fullDoc = try StateDocument(data: fullData)
        XCTAssertEqual(fullDoc.root["dailyHealth"], doc.root["dailyHealth"])
    }

    @MainActor
    func testCoachContextJSONNeverContainsDailyHealth() throws {
        let catalog = ExerciseCatalog.builtIn
        var doc = try StateDocument(root: baseDoc(ts: 1_000))
        doc.change(at: 2_000) { root in
            DailyHealth.applyWindow(
                [DailyHealth.DayInput(day: "2026-12-17", sleepH: 7.77, hrvMs: 63.4, rhr: 49.2)],
                into: &root,
                today: "2026-12-18",
                writerId: "dev1"
            )
        }

        let snapshot = CoachContext.build(
            root: doc.root,
            today: "2026-12-18",
            timezone: "Asia/Tokyo",
            readiness: nil,
            readinessSignals: nil,
            liveExternalNutrition: nil,
            catalog: catalog
        )
        let data = try JSONEncoder().encode(snapshot)
        let text = String(decoding: data, as: UTF8.self)
        XCTAssertFalse(text.contains("dailyHealth"))
        XCTAssertFalse(text.contains("7.77"))
        XCTAssertFalse(text.contains("63.4"))
    }
}
