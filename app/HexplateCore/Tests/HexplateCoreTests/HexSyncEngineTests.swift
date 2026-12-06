import XCTest
@testable import HexplateCore

/// Verifies `HexSyncEngine` against the frozen 1,070-case canonical corpus and exercises
/// seeded fuzz pairs for JSON round-trip validity, idempotence, and change-count invariants.
final class HexSyncEngineTests: XCTestCase {
    typealias Object = [String: JSONValue]

    /// The engine's result as it would be stored: through JSON text, which a NaN would fail.
    private func stored(_ o: Object) throws -> JSONValue {
        try JSONDecoder().decode(JSONValue.self, from: JSONEncoder().encode(JSONValue.object(o)))
    }

    /// Where two documents first differ.
    private func difference(_ a: JSONValue?, _ b: JSONValue?, _ path: String = "") -> String? {
        if a == b { return nil }
        if let x = a?.object, let y = b?.object {
            for k in Set(x.keys).union(y.keys).sorted() {
                if let d = difference(x[k], y[k], path + "." + k) { return d }
            }
        }
        if let x = a?.arrayValue, let y = b?.arrayValue, x.count == y.count {
            for (i, pair) in zip(x, y).enumerated() {
                if let d = difference(pair.0, pair.1, path + "[\(i)]") { return d }
            }
        }
        let text = { (v: JSONValue?) -> String in
            guard let v, let data = try? JSONEncoder().encode(v) else { return "absent" }
            return String(String(decoding: data, as: UTF8.self).prefix(300))
        }
        return "\(path): expected \(text(a)) / got \(text(b))"
    }

    func testMatchesTheGoldenCorpus() throws {
        let cases = try MergeGoldenTests().fixture("merge-cases"), golden = try MergeGoldenTests().fixture("merge-golden")
        XCTAssertEqual(cases.count, golden.count)
        XCTAssertGreaterThanOrEqual(cases.count, 500)
        var failed = 0
        for (c, g) in zip(cases, golden) {
            let local = try XCTUnwrap(c["local"]?.object), server = try XCTUnwrap(c["server"]?.object)
            let merged = try stored(HexSyncEngine.merge(local, server))
            let name = g["name"]?.stringValue ?? ""
            let here = Double(HexSyncEngine.changes(merged.object ?? [:], since: local))
            let there = Double(HexSyncEngine.changes(merged.object ?? [:], since: server))
            let wrong = difference(g["merged"], merged)
                ?? (here == g["here"]?.numberValue ? nil : "changes here: \(here) for \(g["here"]?.numberValue ?? -1)")
                ?? (there == g["there"]?.numberValue ? nil : "changes there: \(there) for \(g["there"]?.numberValue ?? -1)")
            if let wrong {
                failed += 1
                if failed <= 15 { XCTFail("\(name) \(wrong)") }
            }
        }
        XCTAssertEqual(failed, 0, "of \(cases.count) golden cases")
    }

    func testSeededFuzzRoundTripAndInvariants() throws {
        let env = ProcessInfo.processInfo.environment
        let first = env["HEXSYNC_FUZZ_SEED"].flatMap(UInt64.init) ?? 1
        let pairs = env["HEXSYNC_FUZZ_PAIRS"].flatMap(Int.init) ?? 500
        for n in 0..<pairs {
            let seed = first + UInt64(n)
            var make = SyncFuzz(seed: seed)
            let (local, server) = make.pair()
            let merged = HexSyncEngine.merge(local, server)
            let encoded = try stored(merged)
            let obj = try XCTUnwrap(encoded.object, "seed \(seed)")
            XCTAssertEqual(HexSyncEngine.changes(obj, since: obj), 0, "self-diff non-zero on seed \(seed)")
            XCTAssertGreaterThanOrEqual(HexSyncEngine.changes(obj, since: local), 0, "negative diff on seed \(seed)")
            XCTAssertGreaterThanOrEqual(HexSyncEngine.changes(obj, since: server), 0, "negative diff on seed \(seed)")
        }
    }
}
