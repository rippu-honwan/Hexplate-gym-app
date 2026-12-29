import XCTest
@testable import HexplateCore

/// Which accent each client shows, from the synced document.
final class AccentTests: XCTestCase {
    func testPicks() {
        // Not set up by a phone yet: the default everywhere, even with an old `accent` in the document.
        XCTAssertEqual(Accent.id(["accent": .string("lime")], for: .web), "orange")
        let adopted = Accent.adopting(["accent": .string("lime")], phonePick: "teal")!
        XCTAssertEqual(Accent.id(adopted, for: .watch), "teal")
        XCTAssertNil(Accent.adopting(adopted, phonePick: "red"))

        // Same everywhere: the split picks are kept but not shown.
        var s: Accent.Object = ["accent": .string("sky"), "accentSplit": .bool(false), "accentWatch": .string("red")]
        XCTAssertEqual([Accent.id(s, for: .phone), Accent.id(s, for: .watch), Accent.id(s, for: .web)], ["sky", "sky", "sky"])
        // Split: each its own, an unknown or missing one falls back to the shared pick.
        s["accentSplit"] = .bool(true)
        s["accentWeb"] = .string("nope")
        XCTAssertEqual([Accent.id(s, for: .phone), Accent.id(s, for: .watch), Accent.id(s, for: .web)], ["sky", "red", "sky"])
        XCTAssertEqual(Accent.key(for: .web, split: true), "accentWeb")
        XCTAssertEqual(Accent.key(for: .web, split: false), "accent")
        XCTAssertEqual(Accent.hex(0x0A0B0C), "#0A0B0C")
    }

    func testWatchSnapshotCarriesItsAccent() {
        let s: Accent.Object = ["accent": .string("sky"), "accentSplit": .bool(true), "accentWatch": .string("lime"), "workouts": .array([])]
        let snap = WatchLink.snapshot(s, today: "2026-12-15", restEndsAt: nil, health: false, catalog: .builtIn)
        XCTAssertEqual(snap["settings"]?.object?["accent"], .string("#6EC492"))
    }
}
