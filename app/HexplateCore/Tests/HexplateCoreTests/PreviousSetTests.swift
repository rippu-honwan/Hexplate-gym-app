import XCTest
@testable import HexplateCore

final class PreviousSetTests: XCTestCase {
    private func row(_ w: Double, warm: Bool = false) -> JSONValue {
        .object(["w": .number(w), "r": .number(5), "done": .bool(true), "warmup": .bool(warm)])
    }

    func testWorkSetsMatchByPositionAndWarmupsHaveNone() {
        let entry: [String: JSONValue] = ["id": .string("x"), "sets": .array([row(20, warm: true), row(60), row(60)])]
        let last: [String: JSONValue] = ["sets": .array([row(55)])]
        XCTAssertEqual(SetTrend.previous(entry, last: last, catalog: .builtIn), [nil, row(55), nil])
        XCTAssertEqual(SetTrend.previous(entry, last: nil, catalog: .builtIn), [nil, nil, nil])
    }
}
