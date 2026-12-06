import XCTest
@testable import HexplateCore

/// `enParens` / `enOnly` are keyed by language ("zh-TW", "ja"). A sync in either direction must
/// keep the Japanese key the newer side wrote, and keep the other language's key beside it.
final class NameChoiceMergeTests: XCTestCase {
    typealias Object = [String: JSONValue]

    private func doc(ts: Double, choices: Object?) -> Object {
        var d: Object = [
            "unit": .string("kg"), "workouts": .array([]), "routines": .array([]),
            "customEx": .array([]), "_ts": .number(ts),
        ]
        if let choices { d["enParens"] = .object(choices); d["enOnly"] = .object(choices) }
        return d
    }

    func testJapaneseKeySurvivesMergeInBothDirections() throws {
        let older = doc(ts: 1_000, choices: ["zh-TW": .bool(false)])
        let newer = doc(ts: 2_000, choices: ["zh-TW": .bool(false), "ja": .bool(true)])
        for (a, b) in [(newer, older), (older, newer)] {
            let merged = try HexMerge.merge(a, b, now: 3_000)
            for key in ["enParens", "enOnly"] {
                XCTAssertEqual(merged[key]?.object?["ja"], .bool(true), key)
                XCTAssertEqual(merged[key]?.object?["zh-TW"], .bool(false), key)
            }
            XCTAssertEqual(ExerciseNames.style(language: "ja", profile: merged), .english)
        }
    }

    func testJapaneseKeySurvivesWhenTheOtherSideNeverHadOne() throws {
        let older = doc(ts: 1_000, choices: nil)
        let newer = doc(ts: 2_000, choices: ["ja": .bool(false)])
        for (a, b) in [(newer, older), (older, newer)] {
            let merged = try HexMerge.merge(a, b, now: 3_000)
            XCTAssertEqual(merged["enParens"]?.object?["ja"], .bool(false))
        }
    }
}
