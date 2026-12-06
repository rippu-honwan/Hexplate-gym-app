import XCTest
@testable import HexplateCore

final class CoachProfileTests: XCTestCase {
    typealias Object = [String: JSONValue]

    func testEmptyAndAbsentProfileRoundTripAndReset() {
        XCTAssertEqual(CoachProfile.read([:]), .empty)
        XCTAssertTrue(CoachProfile.read([:]).isEmpty)
        XCTAssertFalse(CoachProfile.read([:]).hasGoalQuestionnaire)
        XCTAssertNil(CoachProfile.snapshot(from: .empty))

        var root: Object = [:]
        CoachProfile.write(&root, .empty)
        // Must write concrete empty object `{}` for whole-key LWW reset propagation in HexSyncEngine.
        XCTAssertEqual(root["coachProfile"], .object([:]))
        XCTAssertEqual(CoachProfile.read(root), .empty)
    }

    func testFullProfileRoundTripAndSnapshotNames() throws {
        var root: Object = [:]
        let profile = CoachProfile.Profile(
            personality: .strict,
            primaryGoal: .fatLoss,
            experience: .intermediate,
            weeklyDays: 4,
            preferredWeekdays: [5, 1, 4, 2, 1],
            sessionMinutes: 60,
            focusMuscles: ["upper-back", "deltoids", "chest", "biceps"],
            constraints: "  Left shoulder\t\nsensitive on overhead press  "
        )
        CoachProfile.write(&root, profile)

        let read = CoachProfile.read(root)
        XCTAssertEqual(read.personality, .strict)
        XCTAssertEqual(read.primaryGoal, .fatLoss)
        XCTAssertEqual(read.experience, .intermediate)
        XCTAssertEqual(read.weeklyDays, 4)
        XCTAssertEqual(read.preferredWeekdays, [1, 2, 4, 5])
        XCTAssertEqual(read.sessionMinutes, 60)
        XCTAssertEqual(read.focusMuscles, ["upper-back", "deltoids", "chest"])
        XCTAssertEqual(read.constraints, "Left shoulder sensitive on overhead press")
        XCTAssertFalse(read.isEmpty)
        XCTAssertTrue(read.hasGoalQuestionnaire)

        let snap = try XCTUnwrap(CoachProfile.snapshot(from: read))
        XCTAssertEqual(snap.personality, "strict")
        XCTAssertEqual(snap.primaryGoal, "fat_loss")
        XCTAssertEqual(snap.experience, "intermediate")
        XCTAssertEqual(snap.weeklyDays, 4)
        XCTAssertEqual(snap.preferredWeekdays, [1, 2, 4, 5])
        XCTAssertEqual(snap.preferredWeekdayNames, ["Mon", "Tue", "Thu", "Fri"])
        XCTAssertEqual(snap.sessionMinutes, 60)
        XCTAssertEqual(snap.focusMuscles, ["upper-back", "deltoids", "chest"])
        XCTAssertEqual(snap.constraints, "Left shoulder sensitive on overhead press")
    }

    func testPersonalityOnlyHasGoalQuestionnaireFalse() throws {
        let profile = CoachProfile.Profile(personality: .gentle)
        XCTAssertFalse(profile.isEmpty)
        XCTAssertFalse(profile.hasGoalQuestionnaire)
        let snap = try XCTUnwrap(CoachProfile.snapshot(from: profile))
        XCTAssertEqual(snap.personality, "gentle")
        XCTAssertNil(snap.primaryGoal)
        XCTAssertNil(snap.preferredWeekdays)
        XCTAssertNil(snap.preferredWeekdayNames)
        XCTAssertNil(snap.focusMuscles)
    }

    func testLenientReadDropsInvalidTypesEnumsAndOutOfRangeValues() {
        let root: Object = [
            "coachProfile": .object([
                "personality": .string("unknown_tone"),
                "primaryGoal": .number(42),
                "experience": .string("pro_elite"),
                "weeklyDays": .bool(true),
                "preferredWeekdays": .array([.number(7), .number(-1), .number(2.5), .bool(false), .number(3), .number(0), .number(3)]),
                "sessionMinutes": .number(500),
                "focusMuscles": .array([.string("unknown"), .string("abs"), .number(1), .string("abs"), .string("calves")]),
                "constraints": .string("   \u{0000}\u{0007}   "),
            ]),
        ]

        let read = CoachProfile.read(root)
        XCTAssertNil(read.personality)
        XCTAssertNil(read.primaryGoal)
        XCTAssertNil(read.experience)
        XCTAssertNil(read.weeklyDays)
        XCTAssertEqual(read.preferredWeekdays, [0, 3])
        XCTAssertNil(read.sessionMinutes)
        XCTAssertEqual(read.focusMuscles, ["abs", "calves"])
        XCTAssertNil(read.constraints)
        XCTAssertTrue(read.hasGoalQuestionnaire)
    }

    func testConstraintsUnicodeScalarTruncationMatchesPythonCodePoints() {
        let emoji = String(repeating: "\u{1F4AA}", count: 250) // 250 Unicode scalars (500 UTF-16 code units)
        let cleaned = CoachProfile.cleanConstraints(emoji)
        XCTAssertEqual(cleaned?.unicodeScalars.count, 240)

        let mixed = "  Knee\u{0000}\u{001F}care " + String(repeating: "a", count: 260)
        let cleanedMixed = CoachProfile.cleanConstraints(mixed)
        XCTAssertEqual(cleanedMixed?.unicodeScalars.count, 240)
        XCTAssertEqual(cleanedMixed?.hasPrefix("Knee care "), true)
    }

    func testLenientReadHandlesHugeFloatsWithoutTrapping() {
        let root: Object = [
            "coachProfile": .object([
                "weeklyDays": .number(1e300),
                "sessionMinutes": .number(-1e300),
                "preferredWeekdays": .array([.number(1e300), .number(-1e300), .number(1e20), .number(2)]),
            ]),
        ]

        let read = CoachProfile.read(root)
        XCTAssertNil(read.weeklyDays)
        XCTAssertNil(read.sessionMinutes)
        XCTAssertEqual(read.preferredWeekdays, [2])
    }
}
