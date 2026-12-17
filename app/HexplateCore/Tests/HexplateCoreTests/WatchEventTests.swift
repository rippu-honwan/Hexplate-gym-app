import XCTest
@testable import HexplateCore

/// Verifies Watch events applied to the state document.
final class WatchEventTests: XCTestCase {
    func object(_ json: String) throws -> [String: JSONValue] {
        try XCTUnwrap(try JSONDecoder().decode(JSONValue.self, from: Data(json.utf8)).object)
    }

    func testStartTickFinish() throws {
        var s = try object(#"{"unit":"kg","routines":[{"id":"r1","name":"Upper","ex":[{"id":"0025","sets":2,"reps":8,"weight":60}]}],"workouts":[],"bodyweight":[]}"#)
        let start = try object(#"{"id":"e1","type":"start","wid":"wx","routineIds":["r1"],"at":1794700000000,"bw":71.5}"#)
        XCTAssertEqual(WatchLink.apply(start, to: &s, today: "2026-11-15", now: 0, newId: "n", catalog: .builtIn), .none)
        XCTAssertEqual(s["active"]?.object?["id"], .string("wx"))
        XCTAssertEqual(s["active"]?.object?["bw"], .number(71.5))

        let tick = try object(#"{"id":"e2","type":"setDone","wid":"wx","exId":"0025","entryIdx":0,"setIdx":1,"w":62.5,"r":7,"at":1794700100000,"hr":{"avg":120.4,"max":140},"rir":2.3}"#)
        // A new tick asks the phone for its rest (else the watch drops its own); the same tick again does not.
        XCTAssertEqual(WatchLink.apply(tick, to: &s, today: "2026-11-15", now: 0, newId: "n", catalog: .builtIn), .tick(entryIdx: 0, at: 1794700100000))
        XCTAssertEqual(WatchLink.apply(tick, to: &s, today: "2026-11-15", now: 0, newId: "n", catalog: .builtIn), .none)
        let set = s["active"]?.object?["entries"]?.arrayValue?[0].object?["sets"]?.arrayValue?[1].object
        XCTAssertEqual(set?["done"], .bool(true))
        XCTAssertEqual(set?["w"], .number(62.5))
        XCTAssertEqual(set?["hr"], .object(["avg": .number(120), "max": .number(140)]))
        XCTAssertEqual(set?["rir"], .number(2.5))

        let weigh = try object(#"{"id":"e3","type":"weighIn","w":71.2,"at":1794700200000}"#)
        _ = WatchLink.apply(weigh, to: &s, today: "2026-11-15", now: 0, newId: "n", catalog: .builtIn)
        XCTAssertEqual(BodyData.weights(s).last?.weight, 71.2)

        XCTAssertEqual(WatchLink.apply(try object(#"{"id":"e4","type":"rest","wid":"wx","endsAt":5}"#), to: &s, today: "", now: 0, newId: "n", catalog: .builtIn), .rest(endsAt: 5))
        XCTAssertEqual(WatchLink.apply(try object(#"{"id":"e5","type":"finish","wid":"other"}"#), to: &s, today: "", now: 0, newId: "n", catalog: .builtIn), .none)
        XCTAssertEqual(WatchLink.apply(try object(#"{"id":"e6","type":"finish","wid":"wx"}"#), to: &s, today: "", now: 0, newId: "n", catalog: .builtIn), .finish)
    }

    /// Started on the watch, then on the phone before the watch's start arrived: the phone's workout
    /// takes the watch's id and the watch's sets land in it. Another routine stays apart.
    func testPhoneAdoptsTheWatchStartOfTheSameWorkout() throws {
        let t = 1794700000000.0
        let base = try object(#"{"unit":"kg","routines":[{"id":"r1","name":"Upper","ex":[{"id":"0025","sets":2,"reps":8,"weight":60}]},{"id":"r2","name":"Lower","ex":[{"id":"0025","sets":2,"reps":8,"weight":60}]}],"workouts":[],"bodyweight":[]}"#)
        var s = base
        s["active"] = .object(Session.begin(s, routineIds: ["r1"], bodyweight: nil, id: "mk1", now: t, day: Day.iso(t), catalog: .builtIn))
        let other = s
        let start = try object(#"{"id":"e1","type":"start","wid":"watch-A","routineIds":["r1"],"at":1794699880000}"#)
        XCTAssertEqual(WatchLink.apply(start, to: &s, today: Day.iso(t), now: t, newId: "n", catalog: .builtIn), .none)
        XCTAssertEqual(s["active"]?.object?["id"], .string("watch-A"))
        let tick = try object(#"{"id":"e2","type":"setDone","wid":"watch-A","exId":"0025","entryIdx":0,"setIdx":0,"w":60,"r":8,"at":1794700100000}"#)
        XCTAssertEqual(WatchLink.apply(tick, to: &s, today: Day.iso(t), now: t, newId: "n", catalog: .builtIn), .tick(entryIdx: 0, at: 1794700100000))
        XCTAssertEqual(s["active"]?.object?["entries"]?.arrayValue?[0].object?["sets"]?.arrayValue?[0].object?["done"], .bool(true))

        // Another routine, or a start an hour away: two workouts, as before.
        for ev in [#"{"id":"e3","type":"start","wid":"watch-B","routineIds":["r2"],"at":1794699880000}"#,
                   #"{"id":"e4","type":"start","wid":"watch-C","routineIds":["r1"],"at":1794696000000}"#] {
            var o = other
            _ = WatchLink.apply(try object(ev), to: &o, today: Day.iso(t), now: t, newId: "n", catalog: .builtIn)
            XCTAssertEqual(o["active"]?.object?["id"], .string("mk1"))
        }
    }

    /// The watch's rating of the whole workout lands on the saved record; nonsense is dropped.
    func testSessionEffort() throws {
        var s = try object(#"{"workouts":[{"id":"w1","entries":[]}],"active":{"id":"w2","entries":[]}}"#)
        let rate = { (json: String) throws in _ = WatchLink.apply(try self.object(json), to: &s, today: "2026-11-18", now: 0, newId: "n", catalog: .builtIn) }
        try rate(#"{"id":"e1","type":"effort","wid":"w1","effort":4}"#)
        try rate(#"{"id":"e2","type":"effort","wid":"w2","effort":2}"#)
        try rate(#"{"id":"e3","type":"effort","wid":"w1","effort":9}"#)
        XCTAssertEqual(s["workouts"]?.arrayValue?[0].object?["sessionEffort"], .number(4))
        XCTAssertEqual(s["active"]?.object?["sessionEffort"], .number(2))
        let w = Session.completedWorkout(try XCTUnwrap(s["active"]?.object), end: 1, prs: [], catalog: .builtIn)
        XCTAssertEqual(w["sessionEffort"], .number(2))
    }

    func testLaunchDecisionPreCheckAndUnknownFallback() {
        XCTAssertEqual(
            WatchLink.launchDecision(supported: false, activated: true, paired: true, installed: true, healthAvailable: true, watchHealth: "on"),
            .skipNotReady(reason: "unsupported")
        )
        XCTAssertEqual(
            WatchLink.launchDecision(supported: true, activated: true, paired: true, installed: true, healthAvailable: false, watchHealth: "on"),
            .skipNotReady(reason: "healthUnavailable")
        )
        XCTAssertEqual(
            WatchLink.launchDecision(supported: true, activated: false, paired: false, installed: false, healthAvailable: true, watchHealth: nil),
            .deferUntilActivated
        )
        XCTAssertEqual(
            WatchLink.launchDecision(supported: true, activated: true, paired: true, installed: false, healthAvailable: true, watchHealth: "on"),
            .skipNotReady(reason: "paired=true installed=false")
        )
        XCTAssertEqual(
            WatchLink.launchDecision(supported: true, activated: true, paired: true, installed: true, healthAvailable: true, watchHealth: "off"),
            .skipWatchHealthDisabled(status: "off")
        )
        XCTAssertEqual(
            WatchLink.launchDecision(supported: true, activated: true, paired: true, installed: true, healthAvailable: true, watchHealth: "denied"),
            .skipWatchHealthDisabled(status: "denied")
        )
        // Unknown status on first run must still attempt launch and report "unknown".
        XCTAssertEqual(
            WatchLink.launchDecision(supported: true, activated: true, paired: true, installed: true, healthAvailable: true, watchHealth: nil),
            .attempt(healthLabel: "unknown")
        )
        XCTAssertEqual(
            WatchLink.launchDecision(supported: true, activated: true, paired: true, installed: true, healthAvailable: true, watchHealth: "on"),
            .attempt(healthLabel: "on")
        )
    }

    func testPendingOpenScopeAndExpiry() {
        let pending = WatchLink.PendingOpen(workoutId: "w-123", now: 1000)
        XCTAssertTrue(pending.shouldFire(now: 1000, activeWorkoutId: "w-123"))
        XCTAssertTrue(pending.shouldFire(now: 1015, activeWorkoutId: "w-123"))
        // Expired past 15 s TTL.
        XCTAssertFalse(pending.shouldFire(now: 1015.01, activeWorkoutId: "w-123"))
        // Workout finished/discarded or replaced by a different workout.
        XCTAssertFalse(pending.shouldFire(now: 1005, activeWorkoutId: nil))
        XCTAssertFalse(pending.shouldFire(now: 1005, activeWorkoutId: "w-456"))
    }

    func testHasRemainingSetsForSingleAndSupersetEntries() throws {
        let singleOpen = try object(#"{"id":"e1","sets":[{"done":true},{"done":false}]}"#)
        let singleDone = try object(#"{"id":"e2","sets":[{"done":true},{"done":true}]}"#)
        let ssAOpen = try object(#"{"id":"e3","sg":"g1","sets":[{"done":true},{"done":false}]}"#)
        let ssBDone = try object(#"{"id":"e4","sg":"g1","sets":[{"done":true},{"done":true}]}"#)
        let ssADone = try object(#"{"id":"e3","sg":"g1","sets":[{"done":true},{"done":true}]}"#)

        XCTAssertTrue(WatchLink.hasRemainingSets(in: [singleOpen, singleDone], entryIndex: 0))
        XCTAssertFalse(WatchLink.hasRemainingSets(in: [singleOpen, singleDone], entryIndex: 1))
        XCTAssertTrue(WatchLink.hasRemainingSets(in: [ssAOpen, ssBDone], entryIndex: 1))
        XCTAssertFalse(WatchLink.hasRemainingSets(in: [ssADone, ssBDone], entryIndex: 1))
        XCTAssertFalse(WatchLink.hasRemainingSets(in: [singleOpen], entryIndex: 5))
    }

    func testTickRestActionCoversStartStopAndStaleKeep() throws {
        let openEntry = try object(#"{"id":"e1","sets":[{"done":true},{"done":false}]}"#)
        let doneEntry = try object(#"{"id":"e2","sets":[{"done":true},{"done":true}]}"#)
        let now = 1_000_000.0

        // Sets remain with fresh tick: start rest minus elapsed time.
        XCTAssertEqual(
            WatchLink.tickRestAction(entries: [openEntry], entryIndex: 0, restSeconds: 90, now: now, tickAt: now - 5_000),
            .start(seconds: 85)
        )
        // Sets remain but tick already expired past restSeconds: keep existing timer untouched.
        XCTAssertEqual(
            WatchLink.tickRestAction(entries: [openEntry], entryIndex: 0, restSeconds: 90, now: now, tickAt: now - 120_000),
            .keep
        )
        // Fresh last-set tick: stop any running phone rest so it does not bounce back.
        XCTAssertEqual(
            WatchLink.tickRestAction(entries: [doneEntry], entryIndex: 0, restSeconds: 90, now: now, tickAt: now - 10_000),
            .stop
        )
        // Stale (>= 60 s) last-set tick drained after offline: keep any legitimate running phone rest.
        XCTAssertEqual(
            WatchLink.tickRestAction(entries: [doneEntry], entryIndex: 0, restSeconds: 90, now: now, tickAt: now - 60_000),
            .keep
        )
        // Fresh nil / zero restSeconds (e.g. mid-superset or rest disabled): stop running rest.
        XCTAssertEqual(
            WatchLink.tickRestAction(entries: [openEntry], entryIndex: 0, restSeconds: nil, now: now, tickAt: now - 2_000),
            .stop
        )
        XCTAssertEqual(
            WatchLink.tickRestAction(entries: [openEntry], entryIndex: 0, restSeconds: 0, now: now, tickAt: nil),
            .stop
        )
        // Stale nil / zero restSeconds: keep.
        XCTAssertEqual(
            WatchLink.tickRestAction(entries: [openEntry], entryIndex: 0, restSeconds: nil, now: now, tickAt: now - 90_000),
            .keep
        )
    }
}
