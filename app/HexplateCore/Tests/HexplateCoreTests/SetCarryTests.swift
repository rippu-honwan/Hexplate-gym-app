import XCTest
@testable import HexplateCore

/// Weight carrying down to later sets, and the right side following the left.
final class SetCarryTests: XCTestCase {
    func rows(_ json: String) throws -> [JSONValue] { try JSONDecoder().decode([JSONValue].self, from: Data(json.utf8)) }
    func w(_ s: [JSONValue]) -> [Double?] { s.map { $0.object?["w"]?.numberValue } }

    func testWeightCarriesDown() throws {
        let sets = try rows(#"[{"w":20,"r":10,"warmup":true},{"w":60,"r":8,"done":true},{"w":60,"r":8},{"w":60,"r":8},{"w":70,"r":5,"weightOrigin":"manual"},{"w":60,"r":8}]"#)
        // Edits the done set 1: skips nothing done after it, stops at the typed-in set 4, leaves the warm-up alone.
        XCTAssertEqual(w(Session.settingWeight(sets, 1, 65, side: nil)), [20, 65, 65, 65, 70, 60])
        // A warm-up edit never reaches working sets.
        XCTAssertEqual(w(Session.settingWeight(sets, 0, 30, side: nil)), [30, 60, 60, 60, 70, 60])
        // Clearing touches one row only.
        XCTAssertEqual(w(Session.settingWeight(sets, 2, nil, side: nil)), [20, 60, nil, 60, 70, 60])
        // A row typed in later is not overwritten by an earlier edit.
        let typed = Session.settingWeight(sets, 3, 62.5, side: nil)
        XCTAssertEqual(w(Session.settingWeight(typed, 2, 65, side: nil)), [20, 60, 65, 62.5, 70, 60])
    }

    func testSidesFollowEachOther() throws {
        let side = #"{"w":10,"r":16,"sides":{"L":{"w":10,"r":8,"done":false},"R":{"w":10,"r":8,"done":false}}}"#
        let sets = try rows("[\(side),\(side)]")
        let out = Session.settingWeight(sets, 0, 12, side: "R")
        for s in out {
            XCTAssertEqual(s.object?["sides"]?.object?["L"]?.object?["w"], .number(12))
            XCTAssertEqual(s.object?["sides"]?.object?["R"]?.object?["w"], .number(12))
        }
        // A side already done keeps its logged weight.
        let leftDone = Session.settingDone(sets[0], true, side: "L", at: 1)
        let kept = Session.settingWeight([leftDone], 0, 14, side: "R")[0]
        XCTAssertEqual(kept.object?["sides"]?.object?["L"]?.object?["w"], .number(10))
        XCTAssertEqual(kept.object?["sides"]?.object?["R"]?.object?["w"], .number(14))
    }

    func testRightTakesLeftReps() throws {
        let raw = #"{"w":10,"r":16,"sides":{"L":{"w":10,"r":6,"done":false},"R":{"w":10,"r":8,"done":false}}}"#
        let row = try rows("[\(raw)]")[0]
        XCTAssertEqual(Session.settingDone(row, true, side: "L", at: 1).object?["sides"]?.object?["R"]?.object?["r"], .number(6))
        // Typed-in right reps stay.
        var typed = row.object!; typed["rOrigin"] = .string("manual")
        XCTAssertEqual(Session.settingDone(.object(typed), true, side: "L", at: 1).object?["sides"]?.object?["R"]?.object?["r"], .number(8))
    }

    func testWatchTickCarries() throws {
        func doc(_ sets: String) throws -> [String: JSONValue] {
            try JSONDecoder().decode(JSONValue.self, from: Data(#"{"active":{"id":"w1","entries":[{"id":"0025","sets":\#(sets)}]}}"#.utf8)).object!
        }
        func sets(_ s: [String: JSONValue]) -> [JSONValue] { s["active"]!.object!["entries"]!.arrayValue![0].object!["sets"]!.arrayValue! }
        func done(_ s: inout [String: JSONValue], _ set: Int, side: String? = nil, w: Double, r: Double) {
            var ev: [String: JSONValue] = ["type": .string("setDone"), "wid": .string("w1"), "exId": .string("0025"),
                                        "entryIdx": .number(0), "setIdx": .number(Double(set)), "w": .number(w), "r": .number(r), "at": .number(1)]
            if let side { ev["side"] = .string(side) }
            _ = WatchLink.apply(ev, to: &s, today: "2026-12-15", now: 1, newId: "x", catalog: .builtIn)
        }
        // A heavier set on the watch carries to the sets after it.
        var plain = try doc(#"[{"w":20,"r":8},{"w":20,"r":8},{"w":20,"r":8}]"#)
        done(&plain, 0, w: 22.5, r: 8)
        XCTAssertEqual(w(sets(plain)), [22.5, 22.5, 22.5])
        // Same weight: nothing else moves.
        var same = try doc(#"[{"w":20,"r":8},{"w":25,"r":8}]"#)
        done(&same, 0, w: 20, r: 8)
        XCTAssertEqual(w(sets(same)), [20, 25])
        // Left done on the watch: the right side takes its reps.
        let side = #"{"w":6,"r":16,"sides":{"L":{"w":6,"r":8,"done":false},"R":{"w":6,"r":8,"done":false}}}"#
        var sided = try doc("[\(side),\(side)]")
        done(&sided, 0, side: "L", w: 6, r: 6)
        XCTAssertEqual(sets(sided)[0].object?["sides"]?.object?["R"]?.object?["r"], .number(6))
        XCTAssertEqual(sets(sided)[1].object?["sides"]?.object?["L"]?.object?["r"], .number(8))
    }
}
