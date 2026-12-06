import XCTest
@testable import HexplateCore

/// Trilingual exercise names. Expected Japanese text is read from the bundled pack (no CJK
/// literals in source); the hiragana and half-width queries are derived from it.
final class ExerciseNamesTests: XCTestCase {
    private let bench = "0025" // barbell bench press
    private var ja: String { ExerciseNames.packs["ja"]![bench]! }
    private var zh: String { ExerciseNames.packs["zh"]![bench]! }

    override func tearDown() { ExerciseNames.style = .english }

    func testPacksCoverTheWholeCatalogue() {
        let ids = Set(ExerciseCatalog.builtIn.all.filter { !$0.isCustom }.map(\.id))
        for (lang, pack) in ExerciseNames.packs { XCTAssertEqual(Set(pack.keys), ids, lang) }
    }

    func testStyleReadsTheProfileUnderEachPackKey() {
        let profile: [String: JSONValue] = [
            "enParens": .object(["zh-TW": .bool(false)]),
            "enOnly": .object(["ja": .bool(true)]),
        ]
        XCTAssertEqual(ExerciseNames.style(language: "en", profile: profile), .english)
        XCTAssertEqual(ExerciseNames.style(language: "zh", profile: profile), .localized(lang: "zh", brackets: false))
        XCTAssertEqual(ExerciseNames.style(language: "ja", profile: profile), .english)
        XCTAssertEqual(ExerciseNames.style(language: "ja", profile: [:]), .localized(lang: "ja", brackets: true))
    }

    func testDisplayNameFollowsTheStyle() {
        let ex = ExerciseCatalog.builtIn[bench]!
        XCTAssertEqual(ex.displayName, "Barbell Bench Press")
        XCTAssertNil(ex.translatedName)
        ExerciseNames.style = .localized(lang: "ja", brackets: true)
        XCTAssertEqual(ex.displayName, "\(ja) (Barbell Bench Press)")
        ExerciseNames.style = .localized(lang: "zh", brackets: false)
        XCTAssertEqual(ex.displayName, zh)
    }

    func testSearchFindsEveryLanguageWhateverTheStyle() {
        // The second word ("bench press") has no long-vowel mark, which the reverse transform
        // would spell out as a vowel no IME types.
        let hiragana = String(ja.split(separator: "\u{30FB}").last!).applyingTransform(.hiraganaToKatakana, reverse: true)!
        let halfWidth = ja.applyingTransform(.fullwidthToHalfwidth, reverse: false)!
        XCTAssertNotEqual(hiragana, ja)
        XCTAssertNotEqual(halfWidth, ja)
        for query in ["BENCH press", ja, hiragana, halfWidth, zh] {
            XCTAssert(ExerciseCatalog.builtIn.search(query, limit: 6000).contains { $0.id == bench }, query)
        }
    }
}
