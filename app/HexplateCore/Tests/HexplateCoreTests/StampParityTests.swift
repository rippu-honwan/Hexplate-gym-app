import XCTest
@testable import HexplateCore

/// shared/stamp_parity_cases.json: one change and how the JavaScript stamps it. The server tests
/// (server/tests/test_stamp_parity.py) read the same file. Written by app/scripts/merge-cases.mjs.
final class StampParityTests: XCTestCase {
    func testMatchesTheSharedCases() throws {
        var root = URL(fileURLWithPath: #filePath)
        for _ in 0..<5 { root.deleteLastPathComponent() }
        let data = try Data(contentsOf: root.appendingPathComponent("shared/stamp_parity_cases.json"))
        let cases = try JSONDecoder().decode([JSONValue].self, from: data).compactMap(\.object)
        XCTAssertGreaterThanOrEqual(cases.count, 300)
        for c in cases {
            let prev = try XCTUnwrap(c["prev"]?.object)
            var next = try XCTUnwrap(c["next"]?.object)
            let wall = try XCTUnwrap(c["wall"]?.numberValue)
            next["_ts"] = .number(SyncStamps.stampChange(prev: prev, next: &next, wall: wall))
            // Compared as written: a stamp JavaScript cannot write (infinity) comes out as null.
            let written = try JSONDecoder().decode(JSONValue.self, from: JSONEncoder().encode(JSONValue.object(next)))
            XCTAssertEqual(written, c["expected"], c["name"]?.stringValue ?? "")
        }
    }
}
