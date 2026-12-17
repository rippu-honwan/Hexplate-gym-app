import XCTest
@testable import WatchCore

/// The watch's session against the sync cases (SessionCore's header lists them).
final class SessionCoreTests: XCTestCase {
    func row(_ w: Double, _ r: Double, done: Bool = false, at: Double? = nil) -> SetRow {
        SetRow(w: w, r: r, sec: nil, done: done, warmup: false, at: at)
    }

    func workout(_ id: String, sets: [SetRow], cur: Int = 0) -> ActiveWorkout {
        ActiveWorkout(id: id, name: "Push", unit: "kg", cur: cur, restSec: 90, rest: nil,
                      entries: [Entry(id: "0025", name: "Bench Press", mode: "reps", restSec: nil, last: nil, sets: sets),
                                Entry(id: "0426", name: "Overhead Press", mode: "reps", restSec: nil, last: nil, sets: [row(40, 8)])])
    }

    func snap(_ w: ActiveWorkout?) -> Snapshot { Snapshot(v: 1, unit: "kg", restSec: 90, active: w, ready: nil, settings: nil) }

    func testPicksUpAWorkoutRunningOnThePhoneWhenFirstOpened() {
        let s = SessionCore.applySnapshot(SessionState(), snap(workout("p1", sets: [row(60, 8, done: true, at: 1), row(60, 8)], cur: 1)))
        XCTAssertEqual(s.workout?.id, "p1")
        XCTAssertEqual(s.entryIndex, 1)
        XCTAssertEqual(SessionCore.setIndex(s, entry: 0), 1)
    }

    func testATickStaysUntilTheSnapshotShowsItAndTheLaterTickWins() {
        var s = SessionCore.applySnapshot(SessionState(), snap(workout("p1", sets: [row(60, 8), row(60, 8)])))
        let (t, event) = SessionCore.tick(s, entry: 0, set: 0, w: 62.5, r: 7, at: 1000, id: "e1")
        s = t
        XCTAssertEqual(event?["type"] as? String, "setDone")
        XCTAssertEqual(event?["wid"] as? String, "p1")
        // an older snapshot, sent before the phone applied the tick: the tick stays
        s = SessionCore.applySnapshot(s, snap(workout("p1", sets: [row(60, 8), row(60, 8)])))
        XCTAssertEqual(s.workout?.entries[0].sets[0], row(62.5, 7, done: true, at: 1000))
        XCTAssertNotNil(s.pending["0025#0"])
        // the phone changed that set itself earlier: the watch's later tick still wins
        s = SessionCore.applySnapshot(s, snap(workout("p1", sets: [row(55, 5, done: true, at: 500), row(60, 8)])))
        XCTAssertEqual(s.workout?.entries[0].sets[0].w, 62.5)
        // the phone has applied it: confirmed, no longer pending
        s = SessionCore.applySnapshot(s, snap(workout("p1", sets: [row(62.5, 7, done: true, at: 1000), row(60, 8)])))
        XCTAssertNil(s.pending["0025#0"])
        // a later change on the phone wins over the watch's tick
        s = SessionCore.tick(s, entry: 0, set: 1, w: 60, r: 8, at: 2000, id: "e2").0
        s = SessionCore.applySnapshot(s, snap(workout("p1", sets: [row(62.5, 7, done: true, at: 1000), row(65, 6, done: true, at: 3000)])))
        XCTAssertEqual(s.workout?.entries[0].sets[1].w, 65)
        XCTAssertNil(s.pending["0025#1"])
    }

    func testRelaunchRestoresTheSessionWithItsUnconfirmedTicks() throws {
        var s = SessionCore.applySnapshot(SessionState(), snap(workout("p1", sets: [row(60, 8), row(60, 8)])))
        s = SessionCore.tick(s, entry: 0, set: 0, w: 60, r: 8, at: 1000, id: "e1").0
        let saved = try JSONEncoder().encode(s)
        var back = try JSONDecoder().decode(SessionState.self, from: saved)
        XCTAssertEqual(back, s)
        // the latest context is the old snapshot: the tick survives
        back = SessionCore.applySnapshot(back, snap(workout("p1", sets: [row(60, 8), row(60, 8)])))
        XCTAssertTrue(back.workout?.entries[0].sets[0].done ?? false)
    }

    func testFinishedOnTheWatchStaysFinishedThoughThePhoneHasNotHeard() {
        var s = SessionCore.applySnapshot(SessionState(), snap(workout("p1", sets: [row(60, 8)])))
        let (f, event) = SessionCore.finish(s, at: 5000, id: "f1")
        s = f
        XCTAssertEqual(event?["type"] as? String, "finish")
        XCTAssertNil(s.workout)
        s = SessionCore.applySnapshot(s, snap(workout("p1", sets: [row(60, 8)])))
        XCTAssertNil(s.workout, "a snapshot from before the phone applied the finish does not bring it back")
        s = SessionCore.applySnapshot(s, snap(workout("p2", sets: [row(60, 8)])))
        XCTAssertEqual(s.workout?.id, "p2", "the next workout does show")
    }

    func testDiscardedOnTheWatchTellsThePhoneAndStaysGone() {
        var s = SessionCore.applySnapshot(SessionState(), snap(workout("p1", sets: [row(60, 8)])))
        let (d, event) = SessionCore.finish(s, at: 5000, id: "d1", discard: true)
        s = d
        XCTAssertEqual(event?["type"] as? String, "discard")
        XCTAssertEqual(event?["wid"] as? String, "p1")
        s = SessionCore.applySnapshot(s, snap(workout("p1", sets: [row(60, 8)])))
        XCTAssertNil(s.workout, "a snapshot from before the phone dropped it does not bring it back")
    }

    func testFinishedOnThePhoneEndsItHere() {
        var s = SessionCore.applySnapshot(SessionState(), snap(workout("p1", sets: [row(60, 8)])))
        s = SessionCore.applySnapshot(s, snap(nil))
        XCTAssertNil(s.workout)
        XCTAssertTrue(s.pending.isEmpty)
    }

    func testStartedOnTheWatchStaysUntilThePhoneHasIt() {
        let ready = ReadySession(routineIds: ["r1"], name: "Push", entries: workout("x", sets: [row(60, 8)]).entries)
        var (s, event) = SessionCore.start(SessionState(), ready, wid: "watch-1", at: 100, id: "s1")
        XCTAssertEqual(event["type"] as? String, "start")
        XCTAssertEqual(event["wid"] as? String, "watch-1")
        s = SessionCore.tick(s, entry: 0, set: 0, w: 60, r: 8, at: 200, id: "e1").0
        s = SessionCore.applySnapshot(s, snap(nil))
        XCTAssertEqual(s.workout?.id, "watch-1", "the phone has not heard of it yet")
        s = SessionCore.applySnapshot(s, snap(workout("phone-other", sets: [row(1, 1)])))
        XCTAssertEqual(s.workout?.id, "watch-1", "another workout on the phone does not replace it")
        s = SessionCore.applySnapshot(s, snap(workout("watch-1", sets: [row(60, 8), row(40, 8)])))
        XCTAssertNil(s.startedHere, "the phone runs it now")
        XCTAssertTrue(s.workout?.entries[0].sets[0].done ?? false, "with the tick made before it heard")
    }

    /// #799: a run planned on the phone is a run in Apple Health, also when the watch starts it.
    func testTheWorkoutTypeComesWithTheSessionAndAnOlderPhoneSendsNone() throws {
        var ready = ReadySession(routineIds: ["r1"], name: "Run", entries: [])
        ready.healthType = "running"
        XCTAssertEqual(SessionCore.start(SessionState(), ready, wid: "watch-1", at: 100, id: "s1").0.workout?.healthType, "running")
        let old = try JSONDecoder().decode(Snapshot.self, from: Data(#"{"v":1,"active":{"id":"p1","name":"Push","unit":"kg","cur":0,"restSec":90,"entries":[]}}"#.utf8))
        XCTAssertNil(old.active?.healthType)
        let run = try JSONDecoder().decode(Snapshot.self, from: Data(#"{"v":1,"active":{"id":"p1","name":"Run","unit":"kg","cur":0,"restSec":90,"entries":[],"healthType":"running"}}"#.utf8))
        XCTAssertEqual(SessionCore.applySnapshot(SessionState(), run).workout?.healthType, "running")
    }

    func testAnotherWorkoutOnThePhoneStartsClean() {
        var s = SessionCore.applySnapshot(SessionState(), snap(workout("p1", sets: [row(60, 8)])))
        s = SessionCore.tick(s, entry: 0, set: 0, w: 60, r: 8, at: 1, id: "e1").0
        s = SessionCore.applySnapshot(s, snap(workout("p2", sets: [row(70, 5)], cur: 1)))
        XCTAssertEqual(s.workout?.id, "p2")
        XCTAssertFalse(s.workout?.entries[0].sets[0].done ?? true, "an old tick never lands on another workout")
        XCTAssertEqual(s.entryIndex, 1)
    }

    func testProgressCountsWorkSetsOnly() {
        var w = workout("p1", sets: [row(60, 8, done: true, at: 1), row(60, 8)])
        w.entries[0].sets.insert(SetRow(w: 20, r: 10, sec: nil, done: true, warmup: true, at: 1), at: 0)
        let s = SessionCore.applySnapshot(SessionState(), snap(w))
        XCTAssertEqual(SessionCore.progress(s).done, 1)
        XCTAssertEqual(SessionCore.progress(s).total, 3)
    }

    func testReadsASnapshotWithFieldsItDoesNotKnowAndWithoutOptionalOnes() throws {
        let json = #"{"v":1,"future":true,"active":{"id":"p1","name":"Push","unit":"kg","cur":0,"restSec":90,"entries":[{"id":"0025","name":"Bench","mode":"reps","sets":[{"w":60,"r":8,"done":false,"warmup":false,"hr":{"avg":1}}]}]}}"#
        let snap = try JSONDecoder().decode(Snapshot.self, from: Data(json.utf8))
        XCTAssertEqual(SessionCore.applySnapshot(SessionState(), snap).workout?.entries.first?.sets.count, 1)
    }

    // #776: a workout discarded on the phone is not saved to Apple Health; finished, or from an
    // older phone that does not say, it is.
    func testADiscardedWorkoutIsToldApartFromAFinishedOne() throws {
        var gone = snap(nil)
        XCTAssertFalse(SessionCore.discarded("p1", in: gone))
        gone.discarded = ["p0", "p1"]
        XCTAssertTrue(SessionCore.discarded("p1", in: gone))
        XCTAssertFalse(SessionCore.discarded("p2", in: gone))
        XCTAssertFalse(SessionCore.discarded(nil, in: gone))
        let json = #"{"v":1,"active":null,"discarded":["p1"]}"#
        XCTAssertTrue(SessionCore.discarded("p1", in: try JSONDecoder().decode(Snapshot.self, from: Data(json.utf8))))
    }

    // TestFlight 1.4.4: started here, discarded on the phone before any snapshot said the phone had
    // it. Kept as unconfirmed, the watch ran on and later saved it to Apple Health.
    func testStartedHereAndDiscardedOnThePhoneBeforeItConfirmedEndsItHere() {
        let ready = ReadySession(routineIds: ["r1"], name: "Push", entries: workout("x", sets: [row(60, 8)]).entries)
        var s = SessionCore.start(SessionState(), ready, wid: "watch-1", at: 100, id: "s1").0
        var gone = snap(nil)
        gone.discarded = ["watch-1"]
        let before = s
        s = SessionCore.applySnapshot(s, gone)
        XCTAssertNil(s.workout)
        XCTAssertNil(s.startedHere)
        XCTAssertTrue(SessionCore.discarded(before.workout?.id, in: gone), "so SessionStore ends its Apple Health workout unsaved")
        // Another workout running there, ours discarded: ours goes, theirs is picked up.
        s = SessionCore.start(SessionState(), ready, wid: "watch-2", at: 100, id: "s2").0
        var other = snap(workout("phone-1", sets: [row(1, 1)]))
        other.discarded = ["watch-2"]
        s = SessionCore.applySnapshot(s, other)
        XCTAssertEqual(s.workout?.id, "phone-1")
        // Not named: still kept, as before.
        s = SessionCore.start(SessionState(), ready, wid: "watch-3", at: 100, id: "s3").0
        XCTAssertEqual(SessionCore.applySnapshot(s, gone).workout?.id, "watch-3")
    }

    // Discord fuckdv: a set ticked on the phone while the watch runs the session got no heart rate.
    func testFindsTheSetsThePhoneTickedButNotTheWatchsOwn() {
        var s = SessionCore.applySnapshot(SessionState(), snap(workout("p1", sets: [row(60, 8), row(60, 8), row(60, 8)])))
        s = SessionCore.tick(s, entry: 0, set: 0, w: 60, r: 8, at: 1000, id: "e1").0
        let before = s.workout
        let phone = workout("p1", sets: [row(60, 8, done: true, at: 1000), row(60, 8, done: true, at: 3000), row(60, 8, done: true)])
        s = SessionCore.applySnapshot(s, snap(phone))
        let ticks = SessionCore.phoneTicks(before, s.workout)
        XCTAssertEqual(ticks, [SessionCore.PhoneTick(exId: "0025", entryIdx: 0, setIdx: 1, at: 3000)],
                       "the watch's own tick and a set without a time are left out")
        XCTAssertEqual(SessionCore.phoneTicks(s.workout, s.workout), [])
        XCTAssertEqual(SessionCore.phoneTicks(before, workout("p2", sets: [row(60, 8, done: true, at: 5)])), [], "another workout")
    }

    func testOneSideTickedOnThePhoneCounts() {
        var w = workout("p1", sets: [row(20, 0)])
        w.entries[0].sets[0].sides = Sides(L: SideRow(w: 20, r: 10, done: false), R: SideRow(w: 20, r: 10, done: false))
        let before = SessionCore.applySnapshot(SessionState(), snap(w)).workout
        var after = w
        after.entries[0].sets[0] = SessionCore.markSide(w.entries[0].sets[0], "L", w: 20, r: 10, at: 2000)
        XCTAssertEqual(SessionCore.phoneTicks(before, after).map(\.at), [2000])
    }

    func testEditedTargetPreservesManualEditsAcrossSnapshotsAndClearsOnSetOrWorkoutChange() {
        let key1 = EditedTarget.makeKey(workoutId: "w1", setKey: "0025#1")
        let key2 = EditedTarget.makeKey(workoutId: "w1", setKey: "0025#2")
        let otherWorkoutKey = EditedTarget.makeKey(workoutId: "w2", setKey: "0025#1")
        let manual = EditedTarget(key: key1!, w: 65, r: 10, sec: 45)

        // Same workout & set: manual edit survives a phone snapshot carrying old or carry-down values.
        let kept = EditedTarget.resolve(edited: manual, key: key1, snapshot: (w: 62.5, r: 8, sec: 30))
        XCTAssertEqual(kept.values.w, 65)
        XCTAssertEqual(kept.values.r, 10)
        XCTAssertEqual(kept.values.sec, 45)
        XCTAssertEqual(kept.kept, manual)

        // Advancing to the next set clears the manual edit and loads snapshot defaults.
        let nextSet = EditedTarget.resolve(edited: kept.kept, key: key2, snapshot: (w: 62.5, r: 8, sec: 30))
        XCTAssertEqual(nextSet.values.w, 62.5)
        XCTAssertEqual(nextSet.values.r, 8)
        XCTAssertEqual(nextSet.values.sec, 30)
        XCTAssertNil(nextSet.kept)

        // A new workout with the same exercise and set index does not inherit the prior workout's edit.
        let newWorkout = EditedTarget.resolve(edited: manual, key: otherWorkoutKey, snapshot: (w: 60, r: 8, sec: 30))
        XCTAssertEqual(newWorkout.values.w, 60)
        XCTAssertNil(newWorkout.kept)
    }

    func testRestSyncIgnoresRecentlyEndedRestWithinToleranceAndAdoptsNewRest() {
        let oldEnd = Date(timeIntervalSince1970: 1_090)
        let newEnd = Date(timeIntervalSince1970: 1_130)

        // Stale snapshot carrying the just-ended rest (exact or within ±1.5 s drift) is ignored.
        XCTAssertFalse(RestSync.shouldAdopt(phoneRestEnd: oldEnd, currentRestEnd: newEnd, ignoredRestEnd: oldEnd))
        XCTAssertFalse(RestSync.shouldAdopt(phoneRestEnd: oldEnd.addingTimeInterval(1.5), currentRestEnd: newEnd, ignoredRestEnd: oldEnd))
        XCTAssertFalse(RestSync.shouldAdopt(phoneRestEnd: oldEnd.addingTimeInterval(-1.5), currentRestEnd: newEnd, ignoredRestEnd: oldEnd))

        // Legitimate new rest (or +15 s extension) from the phone is adopted.
        XCTAssertTrue(RestSync.shouldAdopt(phoneRestEnd: newEnd.addingTimeInterval(15), currentRestEnd: newEnd, ignoredRestEnd: oldEnd))

        // Identical end time is already active: no-op.
        XCTAssertFalse(RestSync.shouldAdopt(phoneRestEnd: newEnd, currentRestEnd: newEnd, ignoredRestEnd: nil))
    }

    func testCardSwipeOpensActionsOnlyOnClearUpwardSwipeWhenNoModalIsOpen() {
        // Clear vertical upward swipe opens actions.
        XCTAssertTrue(CardSwipe.opensActions(dx: 0, dy: -50, modalOpen: false))
        XCTAssertTrue(CardSwipe.opensActions(dx: 15, dy: -45, modalOpen: false))
        // Horizontal TabView swipe left or right does not trigger action sheet.
        XCTAssertFalse(CardSwipe.opensActions(dx: -70, dy: -20, modalOpen: false))
        XCTAssertFalse(CardSwipe.opensActions(dx: 60, dy: -40, modalOpen: false))
        // Downward or too-short drags are ignored.
        XCTAssertFalse(CardSwipe.opensActions(dx: 0, dy: 60, modalOpen: false))
        XCTAssertFalse(CardSwipe.opensActions(dx: 0, dy: -30, modalOpen: false))
        // Blocked whenever a modal sheet or confirmation dialog is open.
        XCTAssertFalse(CardSwipe.opensActions(dx: 0, dy: -80, modalOpen: true))
    }

    func testCrownTargetPreservesPreferredTileAndForcesRepsWhenRecording() {
        XCTAssertEqual(CrownTarget.resolved(recording: false, isBodyweight: false, preferred: nil), .weight)
        XCTAssertEqual(CrownTarget.resolved(recording: false, isBodyweight: false, preferred: .reps), .reps)
        XCTAssertEqual(CrownTarget.resolved(recording: false, isBodyweight: true, preferred: .weight), .reps)
        XCTAssertEqual(CrownTarget.resolved(recording: true, isBodyweight: false, preferred: .weight), .reps)
        XCTAssertEqual(CrownTarget.resolved(recording: true, isBodyweight: false, preferred: nil), .reps)
    }

    func testPhase3OptionalFieldsDecodeLegacyAndNewPayloads() throws {
        // Legacy snapshot without failure, type, edits, or lastEditId still decodes cleanly.
        let legacyJSON = #"{"v":1,"active":{"id":"p1","name":"Push","unit":"kg","cur":0,"restSec":90,"entries":[{"id":"0025","name":"Bench","mode":"reps","sets":[{"w":60,"r":8,"done":false,"warmup":false}]}]},"settings":{"health":true}}"#
        let legacy = try JSONDecoder().decode(Snapshot.self, from: Data(legacyJSON.utf8))
        XCTAssertNil(legacy.settings?.edits)
        XCTAssertNil(legacy.active?.lastEditId)
        XCTAssertNil(legacy.active?.entries.first?.sets.first?.failure)
        XCTAssertNil(legacy.active?.entries.first?.sets.first?.type)

        // New snapshot fields decode cleanly.
        let modernJSON = #"{"v":1,"active":{"id":"p1","name":"Push","unit":"kg","cur":0,"restSec":90,"lastEditId":"ed-1","entries":[{"id":"0025","name":"Bench","mode":"reps","sets":[{"w":60,"r":8,"done":false,"warmup":false,"failure":true,"type":"dropset"}]}]},"settings":{"health":true,"edits":true}}"#
        let modern = try JSONDecoder().decode(Snapshot.self, from: Data(modernJSON.utf8))
        XCTAssertEqual(modern.settings?.edits, true)
        XCTAssertEqual(modern.active?.lastEditId, "ed-1")
        XCTAssertEqual(modern.active?.entries.first?.sets.first?.failure, true)
        XCTAssertEqual(modern.active?.entries.first?.sets.first?.type, "dropset")
    }

    func testSetOptionGuardsEnforceBoundaryWarmupAndFailureRules() {
        let warm1 = SetRow(w: 40, r: 10, sec: nil, done: false, warmup: true)
        let warm2 = SetRow(w: 50, r: 6, sec: nil, done: false, warmup: true)
        let work1 = SetRow(w: 60, r: 8, sec: nil, done: false, warmup: false)
        let work2 = SetRow(w: 60, r: 8, sec: nil, done: false, warmup: false)
        let entry = Entry(id: "0025", name: "Bench", mode: "reps", restSec: nil, last: nil, sets: [warm1, warm2, work1, work2])

        // Failure allowed on working reps/timed sets, disallowed on warm-ups and cardio.
        XCTAssertFalse(SessionCore.canSetFailure(entry: entry, row: warm1))
        XCTAssertTrue(SessionCore.canSetFailure(entry: entry, row: work1))
        let cardio = Entry(id: "run", name: "Run", mode: "cardio", restSec: nil, last: nil, sets: [work1])
        XCTAssertFalse(SessionCore.canSetFailure(entry: cardio, row: work1))

        // Boundary-only warm-up conversion:
        // warm1 (index 0) is NOT the last warm-up -> disallowed; warm2 (index 1) IS -> allowed.
        XCTAssertFalse(SessionCore.canSetWarmup(entry: entry, setIdx: 0))
        XCTAssertTrue(SessionCore.canSetWarmup(entry: entry, setIdx: 1))
        // work1 (index 2) IS first work row with another work row -> allowed; work2 (index 3) is NOT -> disallowed.
        XCTAssertTrue(SessionCore.canSetWarmup(entry: entry, setIdx: 2))
        XCTAssertFalse(SessionCore.canSetWarmup(entry: entry, setIdx: 3))

        // Done row, sole working set, and special set types are disallowed.
        var doneEntry = entry
        doneEntry.sets[2].done = true
        XCTAssertFalse(SessionCore.canSetWarmup(entry: doneEntry, setIdx: 2))

        let soleWork = Entry(id: "0025", name: "Bench", mode: "reps", restSec: nil, last: nil, sets: [warm1, work1])
        XCTAssertFalse(SessionCore.canSetWarmup(entry: soleWork, setIdx: 1))

        var dropWork = work1
        dropWork.type = "dropset"
        let specialEntry = Entry(id: "0025", name: "Bench", mode: "reps", restSec: nil, last: nil, sets: [dropWork, work2])
        XCTAssertFalse(SessionCore.canSetWarmup(entry: specialEntry, setIdx: 0))

        // editEvent encodes expected keys.
        let ev = SessionCore.editEvent(id: "e1", wid: "w1", op: "setFailure", exId: "0025", entryIdx: 0, setIdx: 2, on: true, at: 1234)
        XCTAssertEqual(ev["type"] as? String, "edit")
        XCTAssertEqual(ev["op"] as? String, "setFailure")
        XCTAssertEqual(ev["on"] as? Bool, true)
        XCTAssertEqual(ev["setIdx"] as? Int, 2)
        let repEv = SessionCore.editEvent(id: "e2", wid: "w1", op: "replaceExercise", exId: "0025", entryIdx: 0, newExId: "0047", at: 1235)
        XCTAssertEqual(repEv["newExId"] as? String, "0047")
    }

    func testPhase4OptionalFieldsDecodeAndApplySnapshotReAnchorsAndPreservesReady() throws {
        // Legacy snapshot without picks/muscles/note decodes cleanly.
        let legacyJSON = #"{"v":1,"active":{"id":"p1","name":"Push","unit":"kg","cur":0,"restSec":90,"entries":[{"id":"0025","name":"Bench","mode":"reps","sets":[{"w":60,"r":8,"done":false,"warmup":false}]}]}}"#
        let legacy = try JSONDecoder().decode(Snapshot.self, from: Data(legacyJSON.utf8))
        XCTAssertNil(legacy.active?.picks)
        XCTAssertNil(legacy.active?.entries.first?.muscles)
        XCTAssertNil(legacy.active?.entries.first?.note)

        // New Phase 4 fields decode cleanly.
        let modernJSON = #"{"v":1,"active":{"id":"p1","name":"Push","unit":"kg","cur":0,"restSec":90,"picks":[{"id":"0047","name":"Incline Press","bodyPart":"chest"}],"entries":[{"id":"0025","name":"Bench","mode":"reps","muscles":["Chest","Triceps"],"note":"Pause at bottom","sets":[{"w":60,"r":8,"done":false,"warmup":false}]}]}}"#
        let modern = try JSONDecoder().decode(Snapshot.self, from: Data(modernJSON.utf8))
        XCTAssertEqual(modern.active?.picks?.first?.id, "0047")
        XCTAssertEqual(modern.active?.picks?.first?.bodyPart, "chest")
        XCTAssertEqual(modern.active?.entries.first?.muscles, ["Chest", "Triceps"])
        XCTAssertEqual(modern.active?.entries.first?.note, "Pause at bottom")

        // Ready preservation when snap.ready == nil && snap.active != nil.
        let row = SetRow(w: 60, r: 8, sec: nil, done: false, warmup: false)
        let eA = Entry(id: "A", name: "A", mode: "reps", restSec: nil, last: nil, sets: [row])
        let eB = Entry(id: "B", name: "B", mode: "reps", restSec: nil, last: nil, sets: [row])
        let eC = Entry(id: "C", name: "C", mode: "reps", restSec: nil, last: nil, sets: [row])
        let ready = Ready(today: ReadySession(routineIds: ["r1"], name: "Push", entries: [eA]), others: [])
        var s = SessionState()
        s.ready = ready
        let w1 = ActiveWorkout(id: "w1", name: "Push", unit: "kg", cur: 0, restSec: 90, rest: nil, entries: [eA, eB, eC])
        s = SessionCore.applySnapshot(s, Snapshot(v: 1, unit: "kg", restSec: 90, active: w1, ready: nil))
        XCTAssertEqual(s.ready, ready)

        // 1. Deleting an earlier exercise on the phone keeps Watch anchored on B (index 1 -> 0).
        s.entryIndex = 1
        let wDelEarlier = ActiveWorkout(id: "w1", name: "Push", unit: "kg", cur: 0, restSec: 90, rest: nil, entries: [eB, eC])
        let s1 = SessionCore.applySnapshot(s, Snapshot(v: 1, active: wDelEarlier))
        XCTAssertEqual(s1.entryIndex, 0)

        // 2. Duplicate IDs pick the nearest index (tie-break lower index).
        var sDup = s
        sDup.workout = ActiveWorkout(id: "w1", name: "Push", unit: "kg", cur: 0, restSec: 90, rest: nil, entries: [eA, eB, eA, eC])
        sDup.entryIndex = 2 // second A
        let wDupShifted = ActiveWorkout(id: "w1", name: "Push", unit: "kg", cur: 0, restSec: 90, rest: nil, entries: [eA, eC, eB, eA])
        let sDupAfter = SessionCore.applySnapshot(sDup, Snapshot(v: 1, active: wDupShifted))
        XCTAssertEqual(sDupAfter.entryIndex, 3)

        // 3. Replacing current exercise in place keeps the same slot index.
        let eD = Entry(id: "D", name: "D", mode: "reps", restSec: nil, last: nil, sets: [row])
        let wReplaced = ActiveWorkout(id: "w1", name: "Push", unit: "kg", cur: 0, restSec: 90, rest: nil, entries: [eA, eD, eC])
        let sRep = SessionCore.applySnapshot(s, Snapshot(v: 1, active: wReplaced))
        XCTAssertEqual(sRep.entryIndex, 1)

        // 4. Deleting the last exercise lands on FinishPage (index == 0 == entries.count).
        var sSolo = s
        sSolo.workout = ActiveWorkout(id: "w1", name: "Push", unit: "kg", cur: 0, restSec: 90, rest: nil, entries: [eA])
        sSolo.entryIndex = 0
        let wEmpty = ActiveWorkout(id: "w1", name: "Push", unit: "kg", cur: 0, restSec: 90, rest: nil, entries: [])
        let sEmpty = SessionCore.applySnapshot(sSolo, Snapshot(v: 1, active: wEmpty))
        XCTAssertEqual(sEmpty.entryIndex, 0)

        // 5. Already on FinishPage stays on FinishPage when an exercise is added on the phone.
        var sFinish = s
        sFinish.entryIndex = 3 // FinishPage for [eA, eB, eC]
        let wAdded = ActiveWorkout(id: "w1", name: "Push", unit: "kg", cur: 0, restSec: 90, rest: nil, entries: [eA, eB, eC, eD])
        let sStillFinish = SessionCore.applySnapshot(sFinish, Snapshot(v: 1, active: wAdded))
        XCTAssertEqual(sStillFinish.entryIndex, 4)
    }

    func testExerciseOptionGuardsAndReplacePickSorting() {
        let openRow = SetRow(w: 60, r: 8, sec: nil, done: false, warmup: false)
        let doneRow = SetRow(w: 60, r: 8, sec: nil, done: true, warmup: false)
        let cleanEntry = Entry(id: "0025", name: "Bench", mode: "reps", restSec: nil, last: nil, sets: [openRow], bodyPart: "chest")
        let loggedEntry = Entry(id: "0025", name: "Bench", mode: "reps", restSec: nil, last: nil, sets: [doneRow], bodyPart: "chest")

        var s = SessionState()
        s.entryIndex = 0

        // Clean, not recording, no pending ticks -> both allowed.
        XCTAssertTrue(SessionCore.canReplaceExercise(s, entry: cleanEntry, recording: false))
        XCTAssertTrue(SessionCore.canDeleteExercise(s, entry: cleanEntry, entryIdx: 0, recording: false))

        // Recording -> BOTH Replace (P1) and Delete blocked.
        XCTAssertFalse(SessionCore.canReplaceExercise(s, entry: cleanEntry, recording: true))
        XCTAssertFalse(SessionCore.canDeleteExercise(s, entry: cleanEntry, entryIdx: 0, recording: true))

        // Logged set -> both blocked.
        XCTAssertFalse(SessionCore.canReplaceExercise(s, entry: loggedEntry, recording: false))
        XCTAssertFalse(SessionCore.canDeleteExercise(s, entry: loggedEntry, entryIdx: 0, recording: false))

        // Delete blocked for non-current entry index.
        XCTAssertFalse(SessionCore.canDeleteExercise(s, entry: cleanEntry, entryIdx: 1, recording: false))

        // Pending tick for this exercise -> both blocked.
        s.pending[SessionCore.key("0025", 0)] = PendingTick(w: 60, r: 8, at: 100, sec: nil)
        XCTAssertFalse(SessionCore.canReplaceExercise(s, entry: cleanEntry, recording: false))
        XCTAssertFalse(SessionCore.canDeleteExercise(s, entry: cleanEntry, entryIdx: 0, recording: false))

        // Replace picks exclude current exercise and stably place matching bodyPart first.
        let picks = [
            PickExercise(id: "back1", name: "Row", bodyPart: "back"),
            PickExercise(id: "0025", name: "Bench", bodyPart: "chest"),
            PickExercise(id: "chest1", name: "Incline Press", bodyPart: "chest"),
            PickExercise(id: "legs1", name: "Squat", bodyPart: "upper legs"),
            PickExercise(id: "chest2", name: "Cable Fly", bodyPart: "chest"),
        ]
        let sorted = SessionCore.sortedReplacePicks(picks, for: cleanEntry)
        XCTAssertEqual(sorted.map(\.id), ["chest1", "chest2", "back1", "legs1"])
    }
}
