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

    func testSetEditAddSetStripsTelemetryHandlesWarmupOnlyAndPreservesSpans() throws {
        // 1. Normal logged set: strips all logged-set metadata including rir, rpe, hr, restHr, startedAt, checked.
        let logged: JSONValue = .object([
            "w": .number(80), "r": .number(8), "done": .bool(true), "at": .number(1000),
            "failure": .bool(true), "note": .string("tough"), "edited": .bool(true), "restSec": .number(120),
            "rir": .number(1), "rpe": .number(9), "hr": .object(["avg": .number(140), "max": .number(160)]),
            "restHr": .object(["avg": .number(110), "max": .number(120)]), "startedAt": .number(900),
            "checked": .bool(true), "type": .string("dropset"), "drops": .array([.object(["w": .number(60), "r": .number(8)])]),
            "vel": .object(["best": .number(1), "last": .number(0.8), "loss": .number(0.2)]), "video": .string("v1")
        ])
        let added = SetEdit.addSet([logged])
        XCTAssertEqual(added.count, 2)
        let copy = try XCTUnwrap(added[1].object)
        XCTAssertEqual(copy["w"], .number(80))
        XCTAssertEqual(copy["r"], .number(8))
        XCTAssertEqual(copy["done"], .bool(false))
        for k in ["at", "failure", "note", "edited", "restSec", "rir", "rpe", "hr", "restHr", "startedAt", "checked", "type", "drops", "vel", "video", "warmup", "phase"] {
            XCTAssertNil(copy[k], "expected \(k) to be stripped")
        }

        // 2. All-warmup exercise: creates a working set copied from the last warm-up.
        let warmOnly: [JSONValue] = [.object(["w": .number(40), "r": .number(10), "done": .bool(true), "warmup": .bool(true), "phase": .string("warmup")])]
        let fromWarm = SetEdit.addSet(warmOnly)
        XCTAssertEqual(fromWarm.count, 2)
        XCTAssertFalse(Recovery.isWarmupRow(fromWarm[1].object))
        XCTAssertEqual(fromWarm[1].object?["w"], .number(40))
        XCTAssertEqual(fromWarm[1].object?["done"], .bool(false))

        // 3. Timed per-side hold span (L + R): copies both rows.
        let timedSpan: [JSONValue] = [
            .object(["sec": .number(30), "side": .string("L"), "done": .bool(true), "at": .number(100)]),
            .object(["sec": .number(30), "side": .string("R"), "done": .bool(true), "at": .number(200)])
        ]
        let addedSpan = SetEdit.addSet(timedSpan)
        XCTAssertEqual(addedSpan.count, 4)
        XCTAssertEqual(addedSpan[2].object?["side"], .string("L"))
        XCTAssertEqual(addedSpan[2].object?["done"], .bool(false))
        XCTAssertEqual(addedSpan[3].object?["side"], .string("R"))
        XCTAssertEqual(addedSpan[3].object?["done"], .bool(false))

        // 4. Per-side reps set: strips telemetry inside sides.L / sides.R and resets done flags.
        let sideReps: JSONValue = .object([
            "w": .number(20), "r": .number(16), "done": .bool(true),
            "sides": .object([
                "L": .object(["w": .number(20), "r": .number(8), "done": .bool(true), "rir": .number(2), "hr": .object(["avg": .number(130)])]),
                "R": .object(["w": .number(20), "r": .number(8), "done": .bool(true), "rpe": .number(8.5), "checked": .bool(true)])
            ])
        ])
        let addedSide = SetEdit.addSet([sideReps])
        XCTAssertEqual(addedSide.count, 2)
        let newSides = try XCTUnwrap(addedSide[1].object?["sides"]?.object)
        XCTAssertEqual(newSides["L"]?.object?["done"], .bool(false))
        XCTAssertNil(newSides["L"]?.object?["rir"])
        XCTAssertNil(newSides["L"]?.object?["hr"])
        XCTAssertEqual(newSides["R"]?.object?["done"], .bool(false))
        XCTAssertNil(newSides["R"]?.object?["rpe"])
        XCTAssertNil(newSides["R"]?.object?["checked"])
    }

    func testSetEditSetFailureIsIdempotentAndSkipsWarmups() {
        let rows: [JSONValue] = [
            .object(["w": .number(40), "r": .number(10), "warmup": .bool(true), "phase": .string("warmup")]),
            .object(["w": .number(80), "r": .number(8), "done": .bool(false)])
        ]
        // Warmup is a no-op.
        XCTAssertEqual(SetEdit.setFailure(rows, 0, on: true)[0].object?["failure"], nil)
        // Setting true twice is idempotent.
        let once = SetEdit.setFailure(rows, 1, on: true)
        let twice = SetEdit.setFailure(once, 1, on: true)
        XCTAssertEqual(once[1].object?["failure"], .bool(true))
        XCTAssertEqual(twice[1].object?["failure"], .bool(true))
        // Setting false clears it.
        let cleared = SetEdit.setFailure(twice, 1, on: false)
        XCTAssertNil(cleared[1].object?["failure"])
    }

    func testWatchEditEventsApplyDedupeFreshnessAndBoundaryWarmup() throws {
        let now = 1_797_400_000_000.0
        var s = try object(#"""
        {
          "unit": "kg",
          "active": {
            "id": "w1",
            "name": "Push",
            "cur": 0,
            "entries": [
              {
                "id": "0025",
                "target": {"sets": 3, "reps": 8},
                "sets": [
                  {"w": 40, "r": 10, "done": false, "warmup": true, "phase": "warmup"},
                  {"w": 60, "r": 8, "done": false},
                  {"w": 60, "r": 8, "done": false}
                ]
              }
            ]
          },
          "workouts": []
        }
        """#)

        // 1. Snapshot advertises edits capability and echoes in-memory lastEditId + failure/type on watchSet.
        let snap0 = WatchLink.snapshot(s, today: "2026-12-17", restEndsAt: nil, health: false, lastEditId: "ed-0", catalog: .builtIn)
        XCTAssertEqual(snap0["settings"]?.object?["edits"], .bool(true))
        XCTAssertEqual(snap0["active"]?.object?["lastEditId"], .string("ed-0"))

        // 2. Stale (> 8 s) and missing-`at` addSet edits are rejected with .none (no echo, no change).
        let staleAdd = try object(#"{"id":"ed-stale","type":"edit","wid":"w1","op":"addSet","exId":"0025","entryIdx":0,"at":\#(now - 9_000)}"#)
        let noAtAdd = try object(#"{"id":"ed-noat","type":"edit","wid":"w1","op":"addSet","exId":"0025","entryIdx":0}"#)
        XCTAssertEqual(WatchLink.apply(staleAdd, to: &s, today: "2026-12-17", now: now, newId: "n", catalog: .builtIn), .none)
        XCTAssertEqual(WatchLink.apply(noAtAdd, to: &s, today: "2026-12-17", now: now, newId: "n", catalog: .builtIn), .none)
        XCTAssertEqual(s["active"]?.object?["entries"]?.arrayValue?[0].object?["sets"]?.arrayValue?.count, 3)

        // 3. Fresh addSet with shifted entryIdx resolves via exId and applies once via unseenEvents dedupe.
        let addEv = try object(#"{"id":"ed-1","type":"edit","wid":"w1","op":"addSet","exId":"0025","entryIdx":5,"at":\#(now - 500)}"#)
        var applied: [String] = []
        let batch = WatchLink.unseenEvents([addEv, addEv], applied: applied)
        XCTAssertEqual(batch.count, 1)
        for ev in batch {
            XCTAssertEqual(WatchLink.apply(ev, to: &s, today: "2026-12-17", now: now, newId: "n", catalog: .builtIn), .edited(id: "ed-1"))
            applied = WatchLink.recordApplied(applied, adding: [ev["id"]!.stringValue!])
        }
        // Replaying the same event id is filtered out.
        XCTAssertTrue(WatchLink.unseenEvents([addEv], applied: applied).isEmpty)
        XCTAssertEqual(s["active"]?.object?["entries"]?.arrayValue?[0].object?["sets"]?.arrayValue?.count, 4)

        // 4. setFailure on/off round-trip reflected in watchSet.
        let failOn = try object(#"{"id":"ed-2","type":"edit","wid":"w1","op":"setFailure","exId":"0025","entryIdx":0,"setIdx":1,"on":true,"at":\#(now)}"#)
        XCTAssertEqual(WatchLink.apply(failOn, to: &s, today: "2026-12-17", now: now, newId: "n", catalog: .builtIn), .edited(id: "ed-2"))
        let snapFail = WatchLink.snapshot(s, today: "2026-12-17", restEndsAt: nil, health: false, lastEditId: "ed-2", catalog: .builtIn)
        let watchSets = snapFail["active"]?.object?["entries"]?.arrayValue?[0].object?["sets"]?.arrayValue
        XCTAssertEqual(watchSets?[1].object?["failure"], .bool(true))

        // 5. Non-boundary setWarmup(on: true) on index 2 (index 1 is first work row) is rejected.
        let badWarm = try object(#"{"id":"ed-3","type":"edit","wid":"w1","op":"setWarmup","exId":"0025","entryIdx":0,"setIdx":2,"on":true,"at":\#(now)}"#)
        XCTAssertEqual(WatchLink.apply(badWarm, to: &s, today: "2026-12-17", now: now, newId: "n", catalog: .builtIn), .none)

        // 6. Boundary setWarmup(on: true) on index 1 converts in place without shifting other rows.
        let okWarm = try object(#"{"id":"ed-4","type":"edit","wid":"w1","op":"setWarmup","exId":"0025","entryIdx":0,"setIdx":1,"on":true,"at":\#(now)}"#)
        XCTAssertEqual(WatchLink.apply(okWarm, to: &s, today: "2026-12-17", now: now, newId: "n", catalog: .builtIn), .edited(id: "ed-4"))
        let afterWarm = try XCTUnwrap(s["active"]?.object?["entries"]?.arrayValue?[0].object?["sets"]?.arrayValue)
        XCTAssertTrue(Recovery.isWarmupRow(afterWarm[0].object))
        XCTAssertTrue(Recovery.isWarmupRow(afterWarm[1].object))
        XCTAssertFalse(Recovery.isWarmupRow(afterWarm[2].object))

        // 7. Non-boundary setWarmup(on: false) on index 0 (index 1 is last warmup) is rejected.
        let badWork = try object(#"{"id":"ed-5","type":"edit","wid":"w1","op":"setWarmup","exId":"0025","entryIdx":0,"setIdx":0,"on":false,"at":\#(now)}"#)
        XCTAssertEqual(WatchLink.apply(badWork, to: &s, today: "2026-12-17", now: now, newId: "n", catalog: .builtIn), .none)

        // 8. Boundary setWarmup(on: false) on index 1 converts back to work in place.
        let okWork = try object(#"{"id":"ed-6","type":"edit","wid":"w1","op":"setWarmup","exId":"0025","entryIdx":0,"setIdx":1,"on":false,"at":\#(now)}"#)
        XCTAssertEqual(WatchLink.apply(okWork, to: &s, today: "2026-12-17", now: now, newId: "n", catalog: .builtIn), .edited(id: "ed-6"))
        let afterWork = try XCTUnwrap(s["active"]?.object?["entries"]?.arrayValue?[0].object?["sets"]?.arrayValue)
        XCTAssertTrue(Recovery.isWarmupRow(afterWork[0].object))
        XCTAssertFalse(Recovery.isWarmupRow(afterWork[1].object))

        // 9. Wrong workout id (ours == false) is rejected.
        let otherW = try object(#"{"id":"ed-7","type":"edit","wid":"other","op":"addSet","exId":"0025","entryIdx":0,"at":\#(now)}"#)
        XCTAssertEqual(WatchLink.apply(otherW, to: &s, today: "2026-12-17", now: now, newId: "n", catalog: .builtIn), .none)
    }

    func testWorstCaseSnapshotStaysWithin48KBBudgetAndNeverLeaksMetaIntoReady() throws {
        let catalog = ExerciseCatalog.builtIn
        let allIds = Array(catalog.all.prefix(40).map(\.id))
        XCTAssertGreaterThanOrEqual(allIds.count, 40)
        let activeIds = Array(allIds.prefix(12))
        let longNote = String(repeating: "Keep elbows tucked and pause cleanly at the bottom. ", count: 5) // > 160 chars

        let activeEntries: [JSONValue] = activeIds.map { id in
            .object([
                "id": .string(id),
                "note": .string(longNote),
                "target": .object(["sets": .number(4), "reps": .number(10), "restSec": .number(90)]),
                "sets": .array((0..<4).map { _ in
                    .object(["w": .number(62.5), "r": .number(10), "done": .bool(false)])
                }),
            ])
        }
        let historyWorkouts: [JSONValue] = [
            .object([
                "id": .string("hist-1"),
                "d": .string("2026-12-15"),
                "entries": .array(activeIds.map { id in
                    .object([
                        "id": .string(id),
                        "sets": .array((0..<4).map { _ in
                            .object(["w": .number(60), "r": .number(10), "done": .bool(true)])
                        }),
                    ])
                }),
            ])
        ]
        // 9 routines: today (r0) + 8 others (r1...r8), each with 6 exercises.
        let routines: [JSONValue] = (0..<9).map { rIdx in
            let slots: [JSONValue] = (0..<6).map { j in
                .object(["id": .string(allIds[(rIdx * 3 + j) % allIds.count]), "sets": .number(3), "reps": .number(10)])
            }
            return .object(["id": .string("r\(rIdx)"), "name": .string("Routine \(rIdx)"), "ex": .array(slots)])
        }
        let s: [String: JSONValue] = [
            "unit": .string("kg"),
            "restSec": .number(90),
            "favEx": .array(allIds.prefix(30).map(JSONValue.string)),
            "routines": .array(routines),
            "schedule": .object(["days": .object(["4": .string("r0")])]), // 2026-12-17 is Thursday
            "workouts": .array(historyWorkouts),
            "active": .object([
                "id": .string("w-big"),
                "name": .string("Full Body Heavy Day"),
                "cur": .number(0),
                "start": .number(1_797_400_000_000),
                "entries": .array(activeEntries),
            ]),
        ]

        let snap = WatchLink.snapshot(s, today: "2026-12-17", restEndsAt: 1_797_400_090_000, health: true, lang: "en", catalog: catalog)
        let data = try JSONEncoder().encode(JSONValue.object(snap))
        XCTAssertLessThanOrEqual(data.count, 49_152, "Worst-case Watch snapshot (\(data.count) bytes) exceeded 48 KB budget")
        XCTAssertNil(snap["picks"], "picks must live inside active, never top-level")

        // Active entries carry muscles and 160-char capped notes + 30 picks.
        let activeObj = try XCTUnwrap(snap["active"]?.object)
        XCTAssertEqual(activeObj["picks"]?.arrayValue?.count, 30)
        let firstActive = try XCTUnwrap(activeObj["entries"]?.arrayValue?.first?.object)
        XCTAssertFalse((firstActive["muscles"]?.arrayValue ?? []).isEmpty)
        XCTAssertEqual(firstActive["note"]?.stringValue?.count, 160)

        // Ready entries (today + others) must NEVER carry muscles or note.
        let readyObj = try XCTUnwrap(snap["ready"]?.object)
        var readySessions: [JSONValue] = readyObj["others"]?.arrayValue ?? []
        if let todaySession = readyObj["today"], todaySession != .null { readySessions.append(todaySession) }
        XCTAssertFalse(readySessions.isEmpty)
        for session in readySessions {
            for entry in session.object?["entries"]?.arrayValue ?? [] {
                XCTAssertNil(entry.object?["muscles"], "ready entry must not include muscles")
                XCTAssertNil(entry.object?["note"], "ready entry must not include note")
            }
        }
    }

    func testWatchPicksOrderDedupeCapUnknownSkipAndRoutinesOnlyFallback() throws {
        let catalog = ExerciseCatalog.builtIn
        let ids = Array(catalog.all.prefix(35).map(\.id))
        XCTAssertGreaterThanOrEqual(ids.count, 35)

        // 1. Fresh profile with routines only (using routine["ex"] slots) still produces picks, skipping archived & aiClone.
        let fresh: [String: JSONValue] = [
            "routines": .array([
                .object(["id": .string("arch"), "archived": .bool(true), "ex": .array([.object(["id": .string(ids[0])])])]),
                .object(["id": .string("clone"), "aiClone": .bool(true), "ex": .array([.object(["id": .string(ids[1])])])]),
                .object(["id": .string("live"), "ex": .array([
                    .object(["id": .string("unknown-ex-id")]),
                    .object(["id": .string(ids[2])]),
                    .object(["id": .string(ids[3])]),
                ])]),
            ]),
        ]
        let freshIds = WatchLink.watchPicks(fresh, catalog).compactMap { $0.object?["id"]?.stringValue }
        XCTAssertEqual(freshIds, [ids[2], ids[3]])

        // 2. Priority order: favEx -> recent workouts (newest first) -> routines, deduplicated, capped at 30.
        let mixed: [String: JSONValue] = [
            "favEx": .array([.string("missing-id"), .string(ids[0]), .string(ids[1]), .string(ids[0])]),
            "workouts": .array([
                .object(["id": .string("old"), "d": .string("2026-12-01"), "entries": .array([.object(["id": .string(ids[2])])])]),
                .object(["id": .string("new"), "d": .string("2026-12-16"), "entries": .array([
                    .object(["id": .string(ids[1])]), // duplicate of fav
                    .object(["id": .string(ids[3])]),
                ])]),
            ]),
            "routines": .array([
                .object(["id": .string("r1"), "ex": .array(ids.map { .object(["id": .string($0)]) })]),
            ]),
        ]
        let picks = WatchLink.watchPicks(mixed, catalog)
        let pickIds = picks.compactMap { $0.object?["id"]?.stringValue }
        XCTAssertEqual(pickIds.count, 30)
        XCTAssertEqual(Set(pickIds).count, 30)
        // favEx first (ids[0], ids[1]), then newest workout (ids[3]), then older workout (ids[2]), then remaining routines.
        XCTAssertEqual(Array(pickIds.prefix(4)), [ids[0], ids[1], ids[3], ids[2]])

        // 3. Localized muscles and note fallback (standingNote when session note is absent).
        let stateWithNote: [String: JSONValue] = [
            "unit": .string("kg"),
            "exNotes": .object(["0025": .string("Control the eccentric")]),
            "active": .object([
                "id": .string("w1"),
                "name": .string("Push"),
                "cur": .number(0),
                "entries": .array([
                    .object(["id": .string("0025"), "sets": .array([.object(["w": .number(60), "r": .number(8), "done": .bool(false)])])]),
                ]),
            ]),
        ]
        let snap = WatchLink.snapshot(stateWithNote, today: "2026-12-17", restEndsAt: nil, health: false, localize: { "L:\($0)" }, catalog: catalog)
        let entry = try XCTUnwrap(snap["active"]?.object?["entries"]?.arrayValue?.first?.object)
        let muscles = (entry["muscles"]?.arrayValue ?? []).compactMap(\.stringValue)
        XCTAssertFalse(muscles.isEmpty)
        XCTAssertTrue(muscles.allSatisfy { $0.hasPrefix("L:") })
        XCTAssertEqual(entry["note"], .string("Control the eccentric"))
    }

    func testWatchExerciseEditOpsAddReplaceDeleteAndGuards() throws {
        let now = 1_797_400_000_000.0
        var s = try object(#"""
        {
          "unit": "kg",
          "active": {
            "id": "w1",
            "name": "Upper",
            "cur": 0,
            "entries": [
              {
                "id": "0025",
                "rid": "r1",
                "sg": "a",
                "noProg": true,
                "sets": [
                  {"w": 60, "r": 8, "done": false}
                ]
              },
              {
                "id": "0861",
                "sg": "a",
                "sets": [
                  {"w": 50, "r": 10, "done": true, "at": 100}
                ]
              }
            ]
          },
          "workouts": []
        }
        """#)

        // 1. addExercise rejects unknown ID and stale timestamp.
        let badAdd = try object(#"{"id":"e-bad","type":"edit","wid":"w1","op":"addExercise","newExId":"does-not-exist","at":\#(now)}"#)
        XCTAssertEqual(WatchLink.apply(badAdd, to: &s, today: "2026-12-17", now: now, newId: "n", catalog: .builtIn), .none)
        let staleAdd = try object(#"{"id":"e-stale","type":"edit","wid":"w1","op":"addExercise","newExId":"0001","at":\#(now - 9_000)}"#)
        XCTAssertEqual(WatchLink.apply(staleAdd, to: &s, today: "2026-12-17", now: now, newId: "n", catalog: .builtIn), .none)

        // 2. addExercise appends at the end via ActiveEdit.addExercise.
        let addEv = try object(#"{"id":"e-add","type":"edit","wid":"w1","op":"addExercise","newExId":"0001","at":\#(now)}"#)
        XCTAssertEqual(WatchLink.apply(addEv, to: &s, today: "2026-12-17", now: now, newId: "n", catalog: .builtIn), .edited(id: "e-add"))
        XCTAssertEqual(s["active"]?.object?["entries"]?.arrayValue?.count, 3)
        XCTAssertEqual(s["active"]?.object?["entries"]?.arrayValue?[2].object?["id"], .string("0001"))

        // 3. replaceExercise rejects entry with logged set, same id, or unknown id.
        let repLogged = try object(#"{"id":"e-rep-log","type":"edit","wid":"w1","op":"replaceExercise","exId":"0861","entryIdx":1,"newExId":"0001","at":\#(now)}"#)
        XCTAssertEqual(WatchLink.apply(repLogged, to: &s, today: "2026-12-17", now: now, newId: "n", catalog: .builtIn), .none)
        let repSame = try object(#"{"id":"e-rep-same","type":"edit","wid":"w1","op":"replaceExercise","exId":"0025","entryIdx":0,"newExId":"0025","at":\#(now)}"#)
        XCTAssertEqual(WatchLink.apply(repSame, to: &s, today: "2026-12-17", now: now, newId: "n", catalog: .builtIn), .none)

        // 4. replaceExercise on unlogged entry swaps in place, preserving rid, noProg, and superset sg.
        let repOk = try object(#"{"id":"e-rep-ok","type":"edit","wid":"w1","op":"replaceExercise","exId":"0025","entryIdx":0,"newExId":"0047","at":\#(now)}"#)
        XCTAssertEqual(WatchLink.apply(repOk, to: &s, today: "2026-12-17", now: now, newId: "n", catalog: .builtIn), .edited(id: "e-rep-ok"))
        let replaced = try XCTUnwrap(s["active"]?.object?["entries"]?.arrayValue?[0].object)
        XCTAssertEqual(replaced["id"], .string("0047"))
        XCTAssertEqual(replaced["rid"], .string("r1"))
        XCTAssertEqual(replaced["noProg"], .bool(true))
        XCTAssertEqual(replaced["sg"], .string("a"))

        // 5. deleteExercise rejects entry with logged set.
        let delLogged = try object(#"{"id":"e-del-log","type":"edit","wid":"w1","op":"deleteExercise","exId":"0861","entryIdx":1,"at":\#(now)}"#)
        XCTAssertEqual(WatchLink.apply(delLogged, to: &s, today: "2026-12-17", now: now, newId: "n", catalog: .builtIn), .none)

        // 6. deleteExercise on unlogged superset member removes it and cleans up orphan sg on remaining partner.
        let delSuperset = try object(#"{"id":"e-del-ss","type":"edit","wid":"w1","op":"deleteExercise","exId":"0047","entryIdx":0,"at":\#(now)}"#)
        XCTAssertEqual(WatchLink.apply(delSuperset, to: &s, today: "2026-12-17", now: now, newId: "n", catalog: .builtIn), .edited(id: "e-del-ss"))
        let afterDel = try XCTUnwrap(s["active"]?.object?["entries"]?.arrayValue)
        XCTAssertEqual(afterDel.count, 2)
        XCTAssertEqual(afterDel[0].object?["id"], .string("0861"))
        XCTAssertNil(afterDel[0].object?["sg"], "orphan superset tag should be cleared by ActiveEdit.remove")

        // 7. Deleting the sole remaining unlogged exercise produces empty entries without crashing.
        var solo = try object(#"{"unit":"kg","active":{"id":"w2","name":"Solo","cur":0,"entries":[{"id":"0001","sets":[{"w":0,"r":10,"done":false}]}]}}"#)
        let delLast = try object(#"{"id":"e-del-last","type":"edit","wid":"w2","op":"deleteExercise","exId":"0001","entryIdx":0,"at":\#(now)}"#)
        XCTAssertEqual(WatchLink.apply(delLast, to: &solo, today: "2026-12-17", now: now, newId: "n", catalog: .builtIn), .edited(id: "e-del-last"))
        XCTAssertEqual(solo["active"]?.object?["entries"]?.arrayValue?.count, 0)
    }
}
