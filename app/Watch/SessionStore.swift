import Foundation
import HealthKit
import UIKit
import UserNotifications
import WatchConnectivity
import WatchKit

/*
 * The watch's side of a workout, around WatchCore's SessionCore (the session as plain data and
 * every change to it as a pure, tested function; its header lists the sync cases). This class
 * only feeds it what arrives (snapshots from the phone, taps), saves the result after every change
 * so a relaunch mid-workout loses nothing, and sends the events it returns with transferUserInfo,
 * which the system queues and delivers even when the phone app is not running.
 *
 * Exercise animations: never part of the watch app. The phone sends the running workout's own,
 * as small GIF files (WatchBridgePlugin.sendClips); they are kept only while that workout runs and
 * deleted when it ends. Without them the page shows the exercise by name.
 */

/// One animation, as frames to cycle through.
struct ClipFrames {
    let images: [UIImage]
    let duration: Double
}

final class SessionStore: NSObject, ObservableObject, WCSessionDelegate, UNUserNotificationCenterDelegate {
    /// Everything the watch knows about the session, saved after every change.
    @Published private(set) var state = SessionState() {
        didSet {
            if !isDemo, state != oldValue { save() }
            // The page changed without a swipe (Done moved on, a snapshot): a moment without taps.
            if state.entryIndex != oldValue.entryIndex { touchLock.lock(at: Date()) }
            if state.workout?.id != oldValue.workout?.id { watchIdle() }
            if state.settings.accent != oldValue.settings.accent { UserDefaults.standard.set(state.settings.accent, forKey: Theme.accentKey) }
        }
    }

    var workout: ActiveWorkout? { state.workout }
    var ready: Ready? { state.ready }
    var entryIndex: Int { state.entryIndex }
    var unit: String { workout?.unit ?? state.unit }
    var weightStep: Double { unit == "lb" ? 5 : 2.5 }
    var restHaptics: Bool { state.settings.restHaptics ?? true }
    /// What a workout screen shows (the phone's Settings → Apple Watch).
    var show: WatchShow { state.settings.show ?? WatchShow() }

    /* ---------- the app's language, not the watch's ---------- */

    /// The .lproj the watch has for the app's language ("pt" is pt-PT here, "zh" Simplified), or
    /// nil for English and for a language the watch has no words for.
    static func lproj(for lang: String?) -> String? {
        guard let l = lang, !l.isEmpty, l != "en" else { return nil }
        let map = ["pt": "pt-PT", "zh": "zh-Hans", "zh-TW": "zh-Hant"]
        let name = map[l] ?? l
        return Bundle.main.path(forResource: name, ofType: "lproj") != nil ? name : nil
    }

    /// The locale the views use (SwiftUI looks its strings up by it): the app's language from the
    /// phone; until the phone has said, the watch's own.
    var locale: Locale {
        guard let lang = state.settings.lang else { return .current }
        return Locale(identifier: SessionStore.lproj(for: lang) ?? "en")
    }

    /// A string in the app's language, for what is not a view (the rest notification).
    func L(_ key: String) -> String {
        guard let name = SessionStore.lproj(for: state.settings.lang),
              let path = Bundle.main.path(forResource: name, ofType: "lproj"),
              let bundle = Bundle(path: path) else {
            return state.settings.lang == nil ? NSLocalizedString(key, comment: "") : key
        }
        return bundle.localizedString(forKey: key, value: key, table: nil)
    }
    var crownStartsOnWeight: Bool { state.settings.crown == "weight" }

    /// Apple Health: the workout session, its heart rate, and the switch (WorkoutManager).
    let health = WorkoutManager()
    /// The running workout's animations, by exercise id, from the phone.
    @Published private(set) var clips: [String: ClipFrames] = [:]
    /// What happened to the animations, newest last (the hidden debug screen).
    @Published private(set) var clipLog: [String] = []
    @Published var weight: Double = 0 {
        didSet {
            guard weight != oldValue else { return }
            ackRestOver()
            recordManualEdit()
        }
    }
    @Published var reps: Double = 0 {
        didSet {
            guard reps != oldValue else { return }
            ackRestOver()
            recordManualEdit()
            // A change by hand while a set is counted: the crown or - and + (the set file's log).
            if recordingSince != nil && !counting {
                note("edit \(formatReps(oldValue))>\(formatReps(reps))")
                repsChecked = true
            }
        }
    }
    /// The counter is changing `reps` (not the lifter).
    private var counting = false
    /// Programmatic target loading is updating `weight`/`reps`/`seconds` (not the lifter).
    private var loadingTargets = false
    /// Last manual edit for the up-next set so phone snapshots do not clobber it during a rest.
    private var edited: EditedTarget?
    /// The lifter looked at this set's count: changed the reps or rated the set.
    private var repsChecked = false

    private var editKey: String? { EditedTarget.makeKey(workoutId: workout?.id, setKey: setKey) }

    private func recordManualEdit() {
        guard !loadingTargets && !counting && recordingSince == nil, let key = editKey else { return }
        edited = EditedTarget(key: key, w: weight, r: reps, sec: seconds)
    }

    /// Raw data for the set file: every rep [start, end, speed or null, source] in seconds
    /// from Start set, whether the reps were checked, and when the set began (ms since 1970).
    private func rawMeta(since: Date) -> [String: Any] {
        let s = since.timeIntervalSince1970
        let r = { (v: Double) in (v * 100).rounded() / 100 }
        let detail: [[Any]] = health.motion.reps().map { [r($0.0 - s), r($0.1 - s), $0.2.map { r($0) } ?? NSNull(), $0.3] }
        return ["repsDetail": detail, "checked": repsChecked, "startedAt": (s * 1000).rounded()]
    }
    private func formatReps(_ v: Double) -> String { v.rounded() == v ? String(Int(v)) : String(v) }
    /// A hold's seconds, for the set up next (the crown turns it).
    @Published var seconds: Double = 0 {
        didSet {
            guard seconds != oldValue else { return }
            ackRestOver()
            recordManualEdit()
        }
    }
    /// The effort rated for the set up next (RPE or RIR, the profile's scale), nil until rated.
    /// It belongs to that one set: another set coming up starts empty again (loadTargets).
    @Published private(set) var effort: Double?
    private var effortFor: String?
    /// True when the phone profile uses Stage 1 observable effort tags (`"stop"` capability flag).
    var usesStopTags: Bool { Effort.usesStopTags(state.settings.effort) }
    /// The scale the phone's profile logs, when it logs one ("rpe" / "rir"): the set page offers it.
    // RIR on every set unless the profile picked RPE or observable stop tags.
    var effortKind: String? {
        if usesStopTags { return nil }
        return Effort.notches(state.settings.effort) != nil ? state.settings.effort : "rir"
    }

    struct StopTagTarget: Equatable {
        var wid: String
        var exId: String
        var entryIdx: Int
        var setIdx: Int
    }

    /// The just-completed working set eligible for 1-tap `Easy · Slowed · Limit` chips on Watch.
    @Published private(set) var lastTagTarget: StopTagTarget?
    /// Optimistic pending stop tag so pre-event phone snapshots do not briefly flicker the chip back.
    private var pendingStop: (exId: String, setIdx: Int, stop: String?, until: Date)?
    /// A hold running: when it ends, and when it started.
    @Published private(set) var holdEndsAt: Date?
    @Published private(set) var holdStartedAt: Date?
    /// The end of the last workout, on one screen, until the lifter is done looking at it.
    @Published private(set) var summary: WorkoutSummary?
    /// Whether the phone is in reach now, and how many of this watch's events still wait for it.
    @Published private(set) var reachable = true
    @Published private(set) var queued = 0
    /// Phone-confirmed structural edit busy id and timeout flag (Watch timeout > phone 8 s TTL).
    static let editTimeoutSeconds: TimeInterval = 10
    @Published private(set) var pendingEditId: String?
    @Published private(set) var editTimedOut = false
    private var editTimeout: DispatchWorkItem?
    /// Whether a snapshot from the phone ever arrived on this watch. The phone sends only while
    /// Hexplate runs there, so until then the start screen says to open it once.
    @Published private(set) var heardFromPhone = UserDefaults.standard.bool(forKey: SessionStore.heardKey)
    private static let heardKey = "heardFromPhone"
    @Published private(set) var restEndsAt: Date?
    @Published private(set) var restStartedAt: Date?
    /// "All done?": the workout has had no set logged for 20 minutes (WatchCore's Idle).
    @Published var askDone = false
    /// A set picked by hand in an exercise (entry index → set index); otherwise the first not done.
    @Published private var picked: [Int: Int] = [:]

    /// When the set now up began: the end of the rest before it, or the start of the session.
    private var setStartedAt = Date()
    /// When Start set was pressed: the sensor records from then until Done (MotionRecorder).
    @Published private(set) var recordingSince: Date?
    /// The last Done, against a double tap.
    private var lastTick: Date?
    /// Taps ignored for a second after the watch turns the page by itself (WatchCore's TouchLock).
    private var touchLock = TouchLock()
    private var touchAllowed: Bool { touchLock.allows(at: Date()) }
    /// When this watch first had the running workout (its start, for a phone that sends none).
    private var workoutSeenAt: Date?
    /// The rest running after a set, for that rest's heart rate once it is over.
    private var restAfter: (exId: String, entryIdx: Int, setIdx: Int, wid: String, from: Date)?
    /// A phone rest timer intentionally ignored because an exercise just finished or Done ended it.
    private var ignoredRestEndsAt: Date?
    /// The rest end time cancelled when Done was tapped during a rest (carried across RIR into commit).
    private var endedRestAt: Date?
    /// Set when an exercise (or superset) finishes without resting, so a delayed phone rest snapshot does not open RestStrip.
    private var suppressPhoneRest = false
    private var restTimer: Timer?
    private var holdTimer: Timer?
    /// The rest-over taps again once if nobody reacts to the first ones within a few seconds.
    private var restOverRepeat: DispatchWorkItem?
    private static let stateKey = "sessionState"
    private static let restNotificationId = "hexplate.rest"
    /// Frozen compatibility literal: a rest notification an earlier build scheduled must still be cancelled.
    private static let legacyRestNotificationId = "opengym.rest"
    private static let restNotificationIds = [restNotificationId, legacyRestNotificationId]
    private static var clipDir: URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("clips")
    }

    static let demoArgument = "-HexplateWatchDemo"
    /// CI screenshots: "-HexplateWatchScreen rest" opens the demo on that screen.
    static var demoScreen: String? { argument("-HexplateWatchScreen") }
    /// CI: a synthetic clip (not exercise media) shown on the demo's first exercise.
    static var demoClip: String? { argument("-HexplateWatchDemoClip") }
    static func argument(_ name: String) -> String? {
        let a = ProcessInfo.processInfo.arguments
        guard let i = a.firstIndex(of: name), i + 1 < a.count else { return nil }
        return a[i + 1]
    }
    var isDemo: Bool { ProcessInfo.processInfo.arguments.contains(SessionStore.demoArgument) }

    override init() {
        super.init()
        if isDemo {
            startDemo()
        } else if let data = UserDefaults.standard.data(forKey: SessionStore.stateKey),
                  let saved = try? JSONDecoder().decode(SessionState.self, from: data) {
            // Relaunched (mid-workout or not): the session as it was, then the latest from the phone.
            state = saved
            loadTargets()
            // The Apple Health session of a workout that was running when the app was killed is
            // recovered (WatchAppDelegate.handleActiveWorkoutRecovery); a new one starts only if
            // none came back by then, so one workout never becomes two.
            // A workout left open for hours (SensorPlan) starts no session until something happens in it.
            if let w = saved.workout {
                workoutSeenAt = w.start.map { Date(timeIntervalSince1970: $0 / 1000) }
                DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in
                    guard let self = self, self.state.workout?.id == w.id else { return }
                    if !SensorPlan.idle(w, seen: nil, now: Date().timeIntervalSince1970 * 1000, busy: false) {
                        self.health.start(workoutId: w.id, type: w.healthType)
                    }
                    self.armIdleCheck()
                    // `state = saved` above ran in init, where its didSet does not: the forgotten-
                    // workout check is armed here (a workout left running overnight ends now).
                    self.watchIdle()
                }
            }
        }
        health.onStatus = { [weak self] in self?.sendStatus() }
        health.onLog = { [weak self] line in
            self?.syncLog(line)
            self?.log(line)
        }
        health.onCalories = { [weak self] in self?.sendCalories($0) }
        health.motion.onCount = { [weak self] delta, t, source in
            guard let self = self else { return }
            if delta > 0 { for _ in 0..<delta { self.countRep(at: t, source: source) } } else { self.uncount(-delta, at: t) }
        }
        let center = UNUserNotificationCenter.current()
        center.delegate = self
        if !isDemo { center.requestAuthorization(options: [.alert, .sound]) { _, _ in } }
        if WCSession.isSupported() {
            WCSession.default.delegate = self
            WCSession.default.activate()
        }
    }

    /* ---------- the heart-rate sensor in a workout nobody finishes (SensorPlan) ---------- */

    /// The last thing that happened here or came from the phone in the running workout.
    private var activityAt: Date?
    private var idleCheck: DispatchWorkItem?

    /// Something happened in the workout: a paused session resumes (or one starts, for a restored
    /// workout that was idle at launch), and the idle check moves out.
    private func noteActivity(opened: HKWorkoutActivityType? = nil) {
        guard !isDemo, let w = workout else { return }
        activityAt = Date()
        if health.paused { health.resume() } else { health.start(workoutId: w.id, type: w.healthType, opened: opened) }
        armIdleCheck()
    }

    /// One check, at the moment the workout would turn idle; nothing runs in between.
    private func armIdleCheck() {
        idleCheck?.cancel()
        idleCheck = nil
        guard !isDemo, let at = SensorPlan.checkAt(workout, seen: activityAt.map { $0.timeIntervalSince1970 * 1000 }) else { return }
        let item = DispatchWorkItem { [weak self] in
            guard let self = self, self.workout != nil else { return }
            let busy = self.restEndsAt != nil || self.holdEndsAt != nil
            if SensorPlan.idle(self.workout, seen: self.activityAt.map { $0.timeIntervalSince1970 * 1000 },
                               now: Date().timeIntervalSince1970 * 1000, busy: busy) {
                self.log("idle \(Int(SensorPlan.idleLimitMs / 60000)) min: workout session paused")
                self.health.pause()
            } else if busy {
                // A rest or hold runs on: look again once it is surely over.
                self.idleCheck = nil
                let again = DispatchWorkItem { [weak self] in self?.armIdleCheck() }
                self.idleCheck = again
                DispatchQueue.main.asyncAfter(deadline: .now() + 300, execute: again)
            } else {
                self.armIdleCheck()
            }
        }
        idleCheck = item
        let delay = max(0, at - Date().timeIntervalSince1970 * 1000) / 1000 + 1
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: item)
    }

    private func save() {
        if let data = try? JSONEncoder().encode(state) { UserDefaults.standard.set(data, forKey: SessionStore.stateKey) }
    }

    /* ---------- what the views read ---------- */

    var entry: Entry? {
        guard let w = workout, w.entries.indices.contains(entryIndex) else { return nil }
        return w.entries[entryIndex]
    }

    var setIndex: Int? { setIndex(in: entryIndex) }
    func setIndex(in ei: Int) -> Int? { SessionCore.setIndex(state, entry: ei, picked: picked[ei]) }

    var progress: (done: Int, total: Int) { SessionCore.progress(state) }

    /// When the running workout started: the phone's start, else when this watch first had it.
    var workoutStart: Date? {
        if let ms = workout?.start, ms > 0 { return Date(timeIntervalSince1970: ms / 1000) }
        return workout == nil ? nil : workoutSeenAt
    }

    /// Events wait on the watch for a phone out of reach: "Saved on the watch, syncs later".
    var offline: Bool { queued > 0 && !reachable }
    /// Capability flag advertised by the phone so older phone builds hide Watch edit controls.
    var supportsEdits: Bool { state.settings.edits == true }
    /// Structural edits require a live, reachable phone connection.
    var canEditNow: Bool { reachable && !offline }

    func clearEditError() {
        editTimedOut = false
    }

    private func clearPendingEdit() {
        editTimeout?.cancel()
        editTimeout = nil
        pendingEditId = nil
        editTimedOut = false
    }

    /// Sends a phone-confirmed structural `edit` event and waits for the phone's `lastEditId` echo.
    func sendEdit(op: String, entryIdx: Int, exId: String? = nil, setIdx: Int? = nil, on: Bool? = nil, newExId: String? = nil) {
        guard !isDemo, supportsEdits, canEditNow, pendingEditId == nil,
              let w = workout, let wid = w.id else { return }
        let resolvedExId = exId ?? (w.entries.indices.contains(entryIdx) ? w.entries[entryIdx].id : "")
        guard op == "addExercise" || !resolvedExId.isEmpty else { return }
        let id = UUID().uuidString
        let ev = SessionCore.editEvent(
            id: id, wid: wid, op: op, exId: resolvedExId,
            entryIdx: entryIdx, setIdx: setIdx, on: on, newExId: newExId,
            at: Date().timeIntervalSince1970 * 1000
        )
        pendingEditId = id
        editTimedOut = false
        send(event: ev)
        editTimeout?.cancel()
        let item = DispatchWorkItem { [weak self] in
            guard let self, self.pendingEditId == id else { return }
            self.pendingEditId = nil
            self.editTimeout = nil
            self.editTimedOut = true
        }
        editTimeout = item
        DispatchQueue.main.asyncAfter(deadline: .now() + SessionStore.editTimeoutSeconds, execute: item)
    }

    func isSkipped(_ exId: String, _ si: Int) -> Bool { SessionCore.isSkipped(state, exId, si) }

    /// The side of a per-side set that is up ("L" or "R"), or nil.
    var sideUp: String? {
        guard let e = entry, let si = setIndex else { return nil }
        return e.sets[si].sideUp
    }

    /// Exercises that get a Start set button and their motion recorded: reps sets that move the wrist.
    func recordsMotion(_ e: Entry) -> Bool {
        !isDemo && !e.isTimed && !e.isCardio && MotionLog.records(bodyPart: e.bodyPart)
    }

    /// Start set: the rest (if any) ends here and the sensor records until Done.
    /// Which arm the watch is on. A per-side set of the other arm is not counted (the
    /// watch does not move): Done right away, the reps by hand.
    static var wristSide: String { WKInterfaceDevice.current().wristLocation == .left ? "L" : "R" }
    func countsSet(_ e: Entry, _ si: Int?) -> Bool {
        guard recordsMotion(e) else { return false }
        guard let si = si, e.sets.indices.contains(si), let side = e.sets[si].sideUp else { return true }
        return side == SessionStore.wristSide
    }
    /// The set being recorded (entry, set), for a Done that comes from the phone.
    private var recordingSet: (Int, Int)?
    /// The last phone Start set acted on (ms), so one press starts one set.
    private var lastPhoneStart = 0.0
    private var lastPhoneDone = 0.0

    /// Done was pressed (here or on the phone) at this time; the set is logged once its RIR
    /// is answered (RirView), and the rest starts then. The numbers are held as they were at Done.
    @Published private(set) var askRir: Date?
    /// The numbers a set is logged with while its RIR is asked (RirView shows the reps, - and + change them).
    @Published private(set) var heldNumbers: (w: Double, r: Double)?
    /// Display-only experimental velocity RIR hint while `askRir != nil` (never persisted or written to RIR).
    @Published private(set) var velocityRirHint: Int?

    /// The reps on the RIR page, changed by hand.
    func adjustHeldReps(by d: Double) {
        guard var h = heldNumbers else { return }
        h.r = max(0, h.r + d)
        heldNumbers = h
        repsChecked = true
        note("edit held \(formatReps(h.r))")
    }

    /// Whether Done on this set asks for RIR first: work sets of reps exercises, once per set (the
    /// second side of a per-side set). Never blocks in observable `"stop"` tag mode.
    private func asksRir(_ e: Entry, _ si: Int) -> Bool {
        !usesStopTags && effortKind != nil && !e.isCardio && !e.isTimed && !e.sets[si].warmup && e.sets[si].sideUp != "L"
    }

    /// Current effective `stop` tag on a completed set (honoring optimistic pending state).
    func currentStop(exId: String, entryIdx: Int, setIdx: Int) -> String? {
        if let p = pendingStop, p.exId == exId, p.setIdx == setIdx, Date() < p.until {
            return p.stop
        }
        guard let w = workout, w.entries.indices.contains(entryIdx),
              w.entries[entryIdx].id == exId,
              w.entries[entryIdx].sets.indices.contains(setIdx) else { return nil }
        let row = w.entries[entryIdx].sets[setIdx]
        return row.stop ?? (row.failure == true ? "limit" : nil)
    }

    /// Tags a completed non-warmup reps set via outbox-queued FIFO `setStop` (works offline; no reachability gate).
    func tagSet(entryIdx: Int, exId: String, setIdx: Int, stop: String?) {
        guard let w = workout, let wid = w.id, !wid.isEmpty,
              w.entries.indices.contains(entryIdx),
              w.entries[entryIdx].id == exId,
              w.entries[entryIdx].mode == "reps",
              w.entries[entryIdx].sets.indices.contains(setIdx) else { return }
        let row = w.entries[entryIdx].sets[setIdx]
        guard row.done && !row.warmup else { return }
        var next = state
        next.workout?.entries[entryIdx].sets[setIdx].stop = stop
        if stop == "limit" {
            next.workout?.entries[entryIdx].sets[setIdx].failure = true
        } else if stop != nil || row.stop == "limit" {
            next.workout?.entries[entryIdx].sets[setIdx].failure = nil
        }
        state = next
        pendingStop = (exId: exId, setIdx: setIdx, stop: stop, until: Date().addingTimeInterval(6))
        if lastTagTarget?.exId == exId && lastTagTarget?.setIdx == setIdx {
            lastTagTarget = nil
        }
        Haptics.side()
        let ev = SessionCore.stopEvent(
            id: UUID().uuidString,
            wid: wid,
            exId: exId,
            entryIdx: entryIdx,
            setIdx: setIdx,
            stop: stop,
            at: (Date().timeIntervalSince1970 * 1000).rounded()
        )
        send(event: ev)
    }

    func dismissStopTagStrip() {
        lastTagTarget = nil
    }

    /// The RIR answered: the set is logged as at Done, with it.
    func answerRir(_ v: Double) {
        guard let at = askRir else { return }
        rate(v)
        askRir = nil
        velocityRirHint = nil
        completeSet(at: at, rated: true)
    }

    private func velocityPayload(from sizes: [Double]) -> [String: Any]? {
        guard let base = SetSpeed.summary(sizes) else { return nil }
        var out: [String: Any] = base
        let reps = SetSpeed.normalizedReps(sizes)
        if !reps.isEmpty { out["reps"] = reps }
        return out
    }

    func startSet() {
        guard recordingSince == nil, let e = entry, let si = setIndex, countsSet(e, si) else { return }
        suppressPhoneRest = false
        recordingSet = (entryIndex, si)
        if let wid = workout?.id {
            send(event: ["id": UUID().uuidString, "type": "recording", "wid": wid, "entryIdx": entryIndex,
                         "setIdx": si, "on": true, "at": Date().timeIntervalSince1970 * 1000])
        }
        restOverSince = nil
        if restEndsAt != nil { skipRest() }
        ackRestOver()
        noteActivity()
        health.motion.start()
        recordingSince = Date()
        // The reps count up from 0 now; what was planned stays in sight as the goal.
        repGoal = reps
        autoReps = 0
        setCount = nil
        repsChecked = false
        counting = true
        reps = 0
        counting = false
        fatigueWarned = false
        velocityRirHint = nil
        autoEndAt = nil
        autoEndHeld = false
        setLog = []
        lastRepAt = nil
        autoEndTimer?.invalidate()
        if state.settings.autoEnd == true {
            autoEndTimer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
                DispatchQueue.main.async { self?.checkAutoEnd() }
            }
        }
        WKInterfaceDevice.current().play(.start)
    }

    /// Auto-end (setting): after a rep and 3 s into the set, a still wrist for `autoEndStill` s with
    /// no rep starts a `autoEndCountdown` s ring on Done. Only a new rep or a tap stops it, not a
    /// move: raising the wrist to look at the ring must not cancel it. At 0 the set is done.
    // ponytail: 2 s + 2 s, the user found 4 s + 3 s slow (2026-11-13); a pause at lockout longer
    // than 2 s starts the ring, which the next rep stops.
    private func checkAutoEnd() {
        // Half the goal counted first: a set whose watch arm rests (one arm, a machine that holds the
        // wrist) counts little and must not end by itself.
        let need = max(1, Int(((repGoal ?? 2) / 2).rounded(.up)))
        guard let since = recordingSince, autoReps >= need, Date().timeIntervalSince(since) >= 3 else { return }
        if let at = autoEndAt {
            if Date() >= at {
                autoEndAt = nil
                note("autoEnd")
                completeSet(auto: true)
            }
            return
        }
        let quiet = lastRepAt.map { Date().timeIntervalSince($0) } ?? 99
        let still = health.motion.status().still
        if still < 0.5 { autoEndHeld = false }
        if still >= SessionStore.autoEndStill && quiet >= SessionStore.autoEndStill && !autoEndHeld {
            autoEndAt = Date().addingTimeInterval(SessionStore.autoEndCountdown)
            note("autoEndRing")
            WKInterfaceDevice.current().play(.click)
        }
    }

    /// A tap during the countdown: the set goes on.
    func cancelAutoEnd() {
        guard autoEndAt != nil else { return }
        autoEndAt = nil
        autoEndHeld = true
        note("autoEndTap")
    }

    /// When a still wrist ends the set by itself (a countdown on Done); nil: not counting down.
    @Published private(set) var autoEndAt: Date?
    /// The lifter cancelled the countdown: no new one until the wrist moves again.
    private var autoEndHeld = false
    private var autoEndTimer: Timer?
    /// The fatigue alert came in this set already (the page shows "Slowing down").
    @Published private(set) var fatigueWarned = false
    /// What the rep counter's helpers did in this set, [seconds from Start set, what]: kept in the
    /// set file to see on the Mac why they did or did not act.
    private var setLog: [[Any]] = []
    private func note(_ what: String) {
        guard let since = recordingSince else { return }
        setLog.append([(Date().timeIntervalSince(since) * 10).rounded() / 10, what])
    }
    /// Auto-end: seconds of a still wrist (and no rep) before the countdown, and the countdown.
    static let autoEndStill = 2.0, autoEndCountdown = 2.0
    private var lastRepAt: Date?

    /// While a set is recorded: the reps planned for it (the tile shows the count instead).
    @Published private(set) var repGoal: Double?
    /// What the counter itself counted in this set (the crown may have corrected `reps`).
    private var autoReps = 0
    /// Stage E: the whole set counted again at Done (WatchCore SetRepCount), nil before Done.
    private var setCount: Int?

    /// The counter saw a rep (MotionRecorder.onRep): one more, and a tap on the wrist; a longer
    /// one when the goal is reached.
    private func countRep(at t: Double, source: String) {
        guard let since = recordingSince else { return }
        autoReps += 1
        counting = true
        reps += 1
        counting = false
        // the sample's own time, not the moment the main queue got to it
        setLog.append([((t - since.timeIntervalSince1970) * 10).rounded() / 10, "rep \(autoReps) \(source)"])
        lastRepAt = Date()
        if autoEndAt != nil { autoEndAt = nil; note("autoEndRep") }
        // ponytail: which taps are felt mid-set is the user's to say; these are a first pick.
        WKInterfaceDevice.current().play(reps == repGoal ? .success : .directionUp)
        // Fatigue (setting): once per set, two taps apart from the rep's own.
        if let limit = state.settings.fatigue, limit > 0, !fatigueWarned {
            let st = health.motion.status()
            if SetSpeed.fatigued(sizes: st.sizes, times: st.times, limit: limit, goal: repGoal) {
                fatigueWarned = true
                note("fatigue")
                // stronger than a rep's tap, and twice
                for d in [0.4, 0.9] { DispatchQueue.main.asyncAfter(deadline: .now() + d) { WKInterfaceDevice.current().play(.notification) } }
            }
        }
    }

    /// The v3 counter took reps back (a first move that was setup, or the switch to the tilt counter):
    /// the count goes down without a tap; a count edited by hand meanwhile is the lifter's.
    private func uncount(_ n: Int, at t: Double) {
        guard let since = recordingSince, n > 0 else { return }
        autoReps = max(0, autoReps - n)
        if !repsChecked {
            counting = true
            reps = max(0, reps - Double(n))
            counting = false
        }
        setLog.append([((t - since.timeIntervalSince1970) * 10).rounded() / 10, "unrep \(n)"])
    }

    /// A recording that ends without Done (skipped, another set picked, the workout over): no file.
    private func stopRecording() {
        guard recordingSince != nil else { return }
        if let wid = workout?.id, let rs = recordingSet {
            send(event: ["id": UUID().uuidString, "type": "recording", "wid": wid, "entryIdx": rs.0,
                         "setIdx": rs.1, "on": false, "at": Date().timeIntervalSince1970 * 1000])
        }
        recordingSet = nil
        autoEndTimer?.invalidate()
        autoEndTimer = nil
        autoEndAt = nil
        health.motion.stop()
        recordingSince = nil
        // Not counting any more: the plan's reps again (the next set loads its own after this).
        if let goal = repGoal {
            loadingTargets = true
            reps = goal
            loadingTargets = false
        }
        repGoal = nil
    }

    func pick(set si: Int, in ei: Int) {
        stopRecording()
        ackRestOver()
        picked[ei] = si
        if ei == entryIndex { loadTargets() }
    }

    /// The list of exercises is up, not one exercise's page (ExercisePager). The demo
    /// screens CI photographs are single pages, except "list".
    @Published var browsing = SessionStore.demoScreen == "list"
        || !ProcessInfo.processInfo.arguments.contains(SessionStore.demoArgument)

    /// A tap on an exercise in the list (or on its Finish): that page.
    func open(entry ei: Int) {
        show(entry: ei)
        browsing = false
    }

    /// Paging to another exercise (a vertical swipe).
    func show(entry ei: Int) {
        guard ei != state.entryIndex else { return }
        stopRecording()
        restOverSince = nil
        ackRestOver()
        state.entryIndex = ei
        touchLock.unlock()          // swiped by hand: the page is the lifter's own choice
        loadTargets()
    }

    /// What the complications and the Smart Stack widget show (WidgetState), in the app's language.
    var widgetState: WidgetState {
        var w = widgetStateWithoutLang
        w.lang = state.settings.lang
        return w
    }

    private var widgetStateWithoutLang: WidgetState {
        if let w = workout {
            let p = progress
            if let end = restEndsAt, end > Date() {
                return WidgetState(mode: "rest", title: entry?.name ?? w.name, detail: "", restEndsAt: end, done: p.done, total: p.total)
            }
            if let e = entry, let si = setIndex {
                let s = e.sets[si]
                let added = s.w ?? 0
                let numbers: String = e.isTimed ? "\(formatNumber(s.sec ?? 0)) s"
                    : e.isCardio ? ""
                    : e.isBodyweight ? (added > 0 ? "+\(formatNumber(added)) \(e.weightUnit(w.unit)) × \(formatNumber(s.r ?? 0))" : "× \(formatNumber(s.r ?? 0))")
                    : "\(formatNumber(s.w ?? 0)) \(e.weightUnit(w.unit)) × \(formatNumber(s.r ?? 0))"
                let work = e.sets.filter { !$0.warmup }.count
                return WidgetState(mode: "set", title: e.name, detail: numbers, restEndsAt: nil, done: p.done, total: p.total,
                                   setLabel: "\(min(si + 1, max(1, work)))/\(max(1, work))")
            }
            return WidgetState(mode: "set", title: w.name, detail: "", restEndsAt: nil, done: p.done, total: p.total)
        }
        if let today = ready?.today {
            let total = today.entries.flatMap { $0.sets }.filter { !$0.warmup }.count
            return WidgetState(mode: "today", title: today.name, detail: "", restEndsAt: nil, done: 0, total: total)
        }
        return .idle
    }

    /// HealthKit opened the app for a workout started on the iPhone: the workout session starts
    /// now (Apple expects one right away), for the workout the phone sent or is about to send.
    func openedForWorkout(_ opened: HKWorkoutActivityType? = nil) {
        DispatchQueue.main.async {
            self.log("opened by the phone for a workout")
            self.syncLog("opened by the phone for a workout")
            // The phone's latest snapshot is applied now, before the session starts, so it starts
            // with the workout's id and planned type (apply(json:) would only queue it for later).
            if WCSession.isSupported(), let json = WCSession.default.receivedApplicationContext["snapshot"] as? String,
               let snap = self.decodeSnapshot(json) {
                self.applyOnMain(snap, opened: opened)
            }
            self.health.start(workoutId: self.state.workout?.id, type: self.state.workout?.healthType, opened: opened)
            // Nothing came after all (the phone's workout was discarded at once): no session left running.
            DispatchQueue.main.asyncAfter(deadline: .now() + 60) {
                if self.state.workout == nil { self.health.end(save: false) }
            }
            self.sendStatus()
        }
    }

    /* ---------- snapshots from the phone ---------- */

    func apply(json: String) {
        guard let snap = decodeSnapshot(json) else { return }
        DispatchQueue.main.async { self.applyOnMain(snap) }
    }

    private func decodeSnapshot(_ json: String) -> Snapshot? {
        guard let data = json.data(using: .utf8),
              let snap = try? JSONDecoder().decode(Snapshot.self, from: data) else {
            // Shown on the hidden debug screen: a snapshot this build cannot read is otherwise silent.
            log("a snapshot from the phone could not be read")
            return nil
        }
        return snap
    }

    /// Takes in a snapshot from the phone; on the main thread. `opened`: the type HealthKit opened
    /// the app with, for a session this snapshot starts (openedForWorkout).
    private func applyOnMain(_ snap: Snapshot, opened: HKWorkoutActivityType? = nil) {
        if let a = snap.active {
            let done = a.entries.enumerated().map { "\($0.offset):\($0.element.sets.filter { $0.done }.count)/\($0.element.sets.count)" }.joined(separator: " ")
            let start = a.startSet.map { " start=e\($0.entryIdx)s\($0.setIdx)" } ?? ""
            self.syncLog("snap <- w=\(a.id ?? "-") cur=\(a.cur) [\(done)] rest=\(a.rest == nil ? "off" : "on")\(start) | here: e\(self.entryIndex) rec=\(self.recordingSince == nil ? "no" : "yes") rest=\(self.restEndsAt == nil ? "off" : "on")")
        } else {
            self.syncLog("snap <- no workout")
        }
        if !self.heardFromPhone {
            self.heardFromPhone = true
            if !self.isDemo { UserDefaults.standard.set(true, forKey: SessionStore.heardKey) }
        }
        let before = self.state
        var next = SessionCore.applySnapshot(before, snap)
        // Preserve optimistic stop tag until the phone snapshot echoes it or the short timeout elapses.
        if let p = self.pendingStop {
            if Date() >= p.until {
                self.pendingStop = nil
            } else if let ei = next.workout?.entries.firstIndex(where: { $0.id == p.exId }),
                      let sets = next.workout?.entries[ei].sets,
                      sets.indices.contains(p.setIdx) {
                if sets[p.setIdx].stop == p.stop {
                    self.pendingStop = nil
                } else {
                    next.workout?.entries[ei].sets[p.setIdx].stop = p.stop
                    if p.stop == "limit" {
                        next.workout?.entries[ei].sets[p.setIdx].failure = true
                    } else if p.stop != nil {
                        next.workout?.entries[ei].sets[p.setIdx].failure = nil
                    }
                }
            }
        }
        self.state = next
        // Discarded there (#776): nothing of it is saved, and there is nothing to sum up. Also
        // when the phone already runs the next workout (no snapshot without one in between):
        // the session ends unsaved instead of carrying on as the next one. Remembered as run
        // here, so its sync id stays on the list of copies to take out of Apple Health should
        // one turn up after all (the phone names discarded workouts in healthGone).
        let droppedThere = before.workout.map { $0.id != next.workout?.id && SessionCore.discarded($0.id, in: snap) } ?? false
        if droppedThere {
            self.health.end(save: false)
            self.ran(before.workout?.id)
        }
        if let ended = before.workout, next.workout == nil {
            // Ended on the phone: the session here ends too. Finished there, it is saved to Apple
            // Health and the watch says so instead of quietly going back to the start screen.
            if !droppedThere {
                if !self.isDemo {
                    self.summary = SessionCore.summary(ended, end: Date().timeIntervalSince1970 * 1000,
                                                       startedAt: self.workoutSeenAt.map { $0.timeIntervalSince1970 * 1000 }, endedOnPhone: true)
                }
                self.ran(ended.id)
                if !self.isDemo { self.rateWorkout = ended.id }
                self.health.end(save: true) { totals in self.addTotals(totals) }
            }
            self.dropClips()
            self.stopHold()
            self.skipRest(tell: false)
            self.ignoredRestEndsAt = nil
            self.endedRestAt = nil
            self.suppressPhoneRest = false
            self.clearPendingEdit()
        } else if next.workout != nil && next.workout?.id != before.workout?.id {
            // A workout this watch picks up (the app opened mid-workout, or the phone started one).
            self.setStartedAt = Date()
            self.workoutSeenAt = Date()
            self.picked = [:]
            self.summary = nil
            self.ignoredRestEndsAt = nil
            self.endedRestAt = nil
            self.suppressPhoneRest = false
            self.clearPendingEdit()
            self.health.start(workoutId: next.workout?.id, type: next.workout?.healthType, opened: opened)
        } else if next.workout != nil,
                  before.workout?.id == next.workout?.id,
                  before.workout?.entries.map(\.id) != next.workout?.entries.map(\.id) {
            // Entry list changed (add, replace, delete, reorder): drop entry-indexed set picks.
            self.picked = [:]
        }
        if let pending = self.pendingEditId, snap.active?.lastEditId == pending {
            self.clearPendingEdit()
            WKInterfaceDevice.current().play(.click)
        }
        if next.workout != nil && next.workout != before.workout { self.noteActivity(opened: opened) }
        // Sets ticked on the phone: their heart rate from this watch's readings (Discord fuckdv).
        let ticks = SessionCore.phoneTicks(before.workout, next.workout)
        for tick in ticks {
            self.phoneTicked(tick, wid: next.workout?.id ?? "", resting: snap.active?.rest != nil)
        }
        // The set being recorded was ticked on the phone: its file, with the phone's reps.
        if let rs = self.recordingSet, let since = self.recordingSince, let w = next.workout,
           let tick = ticks.first(where: { $0.entryIdx == rs.0 && $0.setIdx == rs.1 }),
           w.entries.indices.contains(rs.0), w.entries[rs.0].sets.indices.contains(rs.1) {
            let row = w.entries[rs.0].sets[rs.1]
            self.note("done phone")
            var meta: [String: Any] = ["auto": self.autoReps]
            if let r = row.r { meta["reps"] = r }
            if let wt = row.w { meta["w"] = wt }
            if let wid = w.id { meta["wid"] = wid }
            if let goal = self.repGoal { meta["goal"] = goal }
            if let v = self.velocityPayload(from: self.health.motion.status().sizes) { meta["vel"] = v }
            meta["helpers"] = ["fatigue": self.state.settings.fatigue ?? 0, "autoEnd": self.state.settings.autoEnd ?? false, "log": self.setLog]
            for (k, v) in self.rawMeta(since: since) { meta[k] = v }
            self.health.motion.send(entry: w.entries[rs.0], set: rs.1, from: since,
                                    to: Date(timeIntervalSince1970: tick.at / 1000), meta: meta)
        }
        // A recording whose set was ticked on the phone, or whose workout ended or changed there.
        if !ticks.isEmpty || next.workout?.id != before.workout?.id { self.stopRecording() }
        // Start set pressed on the phone (once, while fresh): the same as here.
        if let req = snap.active?.startSet, next.workout?.id == snap.active?.id, req.at > self.lastPhoneStart {
            self.lastPhoneStart = req.at
            if Date().timeIntervalSince1970 * 1000 - req.at < 60_000, self.recordingSince == nil,
               let w = next.workout, w.entries.indices.contains(req.entryIdx) {
                self.open(entry: req.entryIdx)
                if self.setIndex != req.setIdx, w.entries[req.entryIdx].sets.indices.contains(req.setIdx) {
                    self.pick(set: req.setIdx, in: req.entryIdx)
                }
                self.startSet()
            }
        }
        // Done pressed on the phone: Done here on that exercise's set, so the reps this
        // watch counted (and the RIR asked next) are what the phone logs. The exercise only:
        // when the two disagree on the set number, the watch's set (in its event) wins.
        if let req = snap.active?.doneSet, next.workout?.id == snap.active?.id, req.at > self.lastPhoneDone {
            self.lastPhoneDone = req.at
            if Date().timeIntervalSince1970 * 1000 - req.at < 60_000, self.askRir == nil,
               let w = next.workout, w.entries.indices.contains(req.entryIdx) {
                self.open(entry: req.entryIdx)
                self.completeSet(auto: true)
            }
        }
        var suppressRestThisSnapshot = false
        if let lastTick = ticks.last {
            let (to, wantsRest) = SessionCore.next(after: self.state, entry: lastTick.entryIdx, set: lastTick.setIdx)
            if wantsRest {
                self.suppressPhoneRest = false
                self.ignoredRestEndsAt = nil
            } else if to != lastTick.entryIdx {
                suppressRestThisSnapshot = true
                self.suppressPhoneRest = true
                if lastTick.entryIdx == self.state.entryIndex {
                    self.state.entryIndex = to
                }
            }
        }
        if let rest = snap.active?.rest, next.workout?.id == snap.active?.id {
            let end = Date(timeIntervalSince1970: rest.endsAt / 1000)
            if suppressRestThisSnapshot || self.suppressPhoneRest {
                self.ignoredRestEndsAt = end
                if self.restEndsAt != nil { self.skipRest(tell: false) }
            } else if RestSync.shouldAdopt(phoneRestEnd: end, currentRestEnd: self.restEndsAt, ignoredRestEnd: self.ignoredRestEndsAt) {
                self.restAfterTick = nil
                self.startRest(until: end, notify: true)
            }
        } else if let a = snap.active, next.workout?.id == a.id {
            self.ignoredRestEndsAt = nil
            if self.restEndsAt != nil {
                // The phone's rest is gone (skipped there): the watch's ends too. Not a rest
                // after a set this watch ticked that the phone has not taken in yet (its snapshot
                // shows that set not done): then the phone simply has not started its rest.
                let heard = self.restAfterTick.map { t in
                    a.entries.indices.contains(t.0) && a.entries[t.0].sets.indices.contains(t.1) && a.entries[t.0].sets[t.1].done
                } ?? true
                if heard { self.skipRest(tell: false) }
            }
        }
        self.health.syncSetting(next.settings.health)
        self.removeDeletedFromHealth(snap.healthGone)
        self.loadTargets()
    }

    /// The set up next, as the effort remembers it (exercise, set, side).
    private var setKey: String? {
        guard let e = entry, let si = setIndex else { return nil }
        return SessionCore.key(e.id, si, e.sets[si].sideUp)
    }

    /// The effort for the set up next, from its editor; nil clears it.
    func rate(_ v: Double?) {
        if recordingSince != nil, v != nil { repsChecked = true; note("rated \(v!)") }
        ackRestOver()
        effort = v
        effortFor = v == nil ? nil : setKey
    }

    /// The weight and reps the crown starts from: the set's own target (or the lifter's manual edit).
    func loadTargets() {
        // A rating stays with its set through snapshots; another set starts unrated.
        if effortFor != setKey { effort = nil; effortFor = nil }
        guard let e = entry else { return }
        // A set being counted keeps its count and weight (a snapshot from the phone calls this too).
        guard recordingSince == nil else { return }
        let s = setIndex.map { e.sets[$0] } ?? e.sets.last
        let snapW: Double
        let snapR: Double
        if let row = s, let side = row.sideUp, let one = row.sides?[side] {
            snapW = one.w ?? row.w ?? 0
            snapR = one.r ?? 0
        } else {
            snapW = s?.w ?? 0
            snapR = s?.r ?? 0
        }
        let snapSec = s?.sec ?? 30
        let resolved = EditedTarget.resolve(edited: edited, key: editKey, snapshot: (snapW, snapR, snapSec))
        edited = resolved.kept
        loadingTargets = true
        defer { loadingTargets = false }
        weight = resolved.values.w
        reps = resolved.values.r
        seconds = resolved.values.sec
    }

    /* ---------- what the lifter does here ---------- */

    /// The set up next, done: the numbers on the screen (a hold's seconds as it lasted, one side of
    /// a per-side set, nothing for cardio), then where SessionCore.next says, with a rest when due.
    func completeSet(sec heldFor: Double? = nil, auto: Bool = false, at doneAt: Date? = nil, rated: Bool = false) {
        guard let w = workout, let e = entry, let si = setIndex else { return }
        // A double tap on Done (a sweaty finger) is one set, not this one and the next.
        if !rated, heldFor == nil, let last = lastTick, Date().timeIntervalSince(last) < 0.7 { return }
        let doneBefore = lastTick
        // In a superset the page flips to the partner: a slower second tap would log its set.
        if !rated, heldFor == nil, !auto, !touchAllowed { return }
        // Done tapped during a running rest: end the rest locally before RIR/logging without sending
        // a separate rest-cancel event (the single setDone event owns the phone's rest transition).
        if let curRest = restEndsAt {
            endedRestAt = curRest
            ignoredRestEndsAt = curRest
            skipRest(tell: false)
        }
        // Stage E: at Done the whole set is counted again (WatchCore SetRepCount: MAE 1.48 against the
        // live count's 1.93, analysis/rep-count-results.md) and fills in the reps, unless the lifter
        // set them by hand. The RIR page shows them to correct; the file keeps both counts.
        if !rated, heldFor == nil, let since = recordingSince, !repsChecked, !e.isTimed, !e.isCardio {
            let b = (doneAt ?? Date()).timeIntervalSince1970
            let m = health.motion.window(from: max(since.timeIntervalSince1970, b - MotionLog.keepSec), to: b)
            let n = SetRepCount.count(t: m.map(\.t), axes: [m.map(\.ax), m.map(\.ay), m.map(\.az)])
            setCount = n
            // ponytail: 0 means it saw nothing (an arm that stays still): the live count or the plan stays.
            if n > 0, Double(n) != reps {
                note("setCount \(n)")
                counting = true
                reps = Double(n)
                counting = false
            }
        }
        // RIR first; the numbers stay as they are now.
        if !rated, heldFor == nil, asksRir(e, si) {
            lastTick = Date()
            heldNumbers = (weight, recordingSince != nil && reps == 0 ? (repGoal ?? reps) : reps)
            if recordingSince != nil, state.settings.velRirHint == true {
                // Main-thread snapshot of motion sizes -> pure display-only experimental hint (never persisted).
                let sizes = health.motion.status().sizes
                velocityRirHint = SetSpeed.experimentalRIRHint(sizes)
            } else {
                velocityRirHint = nil
            }
            askRir = Date()
            Haptics.done()
            return
        }
        if rated, let h = heldNumbers {
            loadingTargets = true
            weight = h.w
            reps = h.r
            loadingTargets = false
        }
        heldNumbers = nil
        velocityRirHint = nil
        lastTick = doneAt ?? Date()
        if !auto { note("done") }
        restOverSince = nil
        ackRestOver()
        let ei = entryIndex
        let now = doneAt ?? Date()
        let setFrom = setStartedAt
        closeRest(at: now)
        let hr = health.stats(from: setFrom, to: now)
        let side = e.sets[si].sideUp
        var tw: Double? = nil, tr: Double? = nil, tsec: Double? = nil
        if e.isTimed {
            tsec = heldFor ?? seconds
            if (e.sets[si].w ?? 0) > 0 { tw = weight }       // a weighted hold keeps its weight
        } else if !e.isCardio {
            tw = weight
            // Recorded and nothing counted (a movement the counter cannot see): the planned reps,
            // not a set of 0.
            tr = recordingSince != nil && reps == 0 ? (repGoal ?? reps) : reps
        }
        let rated = effortKind.flatMap { k in effort.map { Effort.Rating(kind: k, value: $0) } }
        // The set's speed: best, last, loss, and normalized per-rep tail (<=30), for the phone's set and motion file.
        let vel = recordingSince != nil ? velocityPayload(from: health.motion.status().sizes) : nil
        var (next, event) = SessionCore.tick(state, entry: ei, set: si, side: side, w: tw, r: tr, sec: tsec,
                                             at: now.timeIntervalSince1970 * 1000, id: UUID().uuidString, hr: hr, effort: rated)
        // Sent first, saved second: killed in between, the phone still has the tick (and the next
        // snapshot brings it back here); the other way round the tick would be lost on the phone.
        if let v = vel { event?["vel"] = v }
        // When the set began (Start set, else the end of the rest before it), and whether
        // the counted reps were checked, for the real rest and for which counts to trust.
        event?["startedAt"] = ((recordingSince ?? setFrom).timeIntervalSince1970 * 1000).rounded()
        if recordingSince != nil { event?["checked"] = repsChecked }
        if let event = event { send(event: event) }
        if let since = recordingSince {
            // The set's motion, from Start set to this Done, for the rep counter (MotionRecorder).
            var meta: [String: Any] = [:]
            if let tr = tr { meta["reps"] = tr }
            if let tw = tw { meta["w"] = tw }
            if let wid = w.id { meta["wid"] = wid }
            if let id = event?["id"] { meta["id"] = id }
            // What the counter said, next to the reps logged: how good it is, set by set.
            meta["auto"] = autoReps
            if let n = setCount { meta["setCount"] = n }
            if let v = vel { meta["vel"] = v }
            // what the helpers did, and with which settings
            meta["helpers"] = ["fatigue": state.settings.fatigue ?? 0, "autoEnd": state.settings.autoEnd ?? false, "log": setLog]
            for (k, v) in rawMeta(since: since) { meta[k] = v }
            // The heart rate from the last Done (the rest before this set, at most 10 min) to this
            // one, as [seconds from Start set, bpm]: to tune a rest that ends by heart rate.
            let hrFrom = max(doneBefore ?? since.addingTimeInterval(-300), since.addingTimeInterval(-600))
            let curve = health.readings(from: hrFrom, to: now)
                .map { [($0.0.timeIntervalSince(since) * 10).rounded() / 10, $0.1.rounded()] }
            if !curve.isEmpty { meta["hrCurve"] = curve }
            if let goal = repGoal { meta["goal"] = goal }
            health.motion.send(entry: e, set: si, from: since, to: now, meta: meta)
        }
        stopRecording()
        state = next
        if usesStopTags, e.mode == "reps", !e.sets[si].warmup, side == nil || side == "R", let wid = w.id, !wid.isEmpty {
            lastTagTarget = StopTagTarget(wid: wid, exId: e.id, entryIdx: ei, setIdx: si)
        } else if side == nil || side == "R" {
            lastTagTarget = nil
        }
        setStartedAt = now
        picked[ei] = nil
        noteActivity()
        let (to, rest) = SessionCore.next(after: state, entry: ei, set: si)
        if rest {
            suppressPhoneRest = false
            ignoredRestEndsAt = endedRestAt
        } else if to != ei {
            suppressPhoneRest = true
        }
        endedRestAt = nil
        if side != nil && !rest {
            Haptics.side()          // the other side now
        } else {
            Haptics.done()
        }
        let restFor = e.restSec ?? w.restSec
        var rested = false
        if rest && restFor > 0 && to < (workout?.entries.count ?? 0) {
            startRest(until: now.addingTimeInterval(restFor), notify: true)
            restAfterTick = (ei, si)
            restAfter = (e.id, ei, si, w.id ?? "", now)
            rested = true
        }
        if to != ei { state.entryIndex = to }
        loadTargets()
        // A hold with no rest after it (the other side, or the rest timer off): the next one counts in.
        if heldFor != nil && !rested { autoHoldIfDue() }
    }

    /// A set ticked on the phone while this watch runs the session: the watch has the sensor, so
    /// the set's heart rate is worked out here as for a tick on the wrist (completeSet), from when
    /// the set started up to the phone's tick, and sent as a setHr. The rest before it closes at
    /// the tick, and the rest after it (when the phone started one) is measured for that set.
    private func phoneTicked(_ t: SessionCore.PhoneTick, wid: String, resting: Bool) {
        let at = Date(timeIntervalSince1970: t.at / 1000)
        // A tick from before this set started (one the phone made while the watch was away, already
        // past) or from the future (a clock off between the two): no window to measure.
        guard at > setStartedAt, at <= Date().addingTimeInterval(60) else { return }
        let setFrom = setStartedAt
        closeRest(at: at)
        if let hr = health.stats(from: setFrom, to: at) {
            send(event: [
                "id": UUID().uuidString, "type": "setHr", "wid": wid, "exId": t.exId,
                "entryIdx": t.entryIdx, "setIdx": t.setIdx, "hr": hr,
            ])
        }
        setStartedAt = at
        if resting { restAfter = (t.exId, t.entryIdx, t.setIdx, wid, at) }
    }

    /// A set passed over (a long press on Done): not done, the next one comes up.
    func skipSet() {
        guard touchAllowed, let si = setIndex else { return }
        stopRecording()
        ackRestOver()
        let ei = entryIndex
        state = SessionCore.skip(state, entry: ei, set: si)
        picked[ei] = nil
        noteActivity()
        if setIndex == nil {
            let (to, _) = SessionCore.next(after: state, entry: ei, set: si)
            state.entryIndex = to
        }
        loadTargets()
        Haptics.skip()
    }

    /* ---------- holds (timed sets) ---------- */

    /* ---------- holds that start by themselves (the phone's setting) ---------- */

    /// The 3-2-1 before a hold that starts by itself: when it began (HoldCountView).
    @Published private(set) var holdCountFrom: Date?
    private var holdCountTimer: Timer?

    /// The rest is over (or a hold ended with none after it): with the phone's "Timed holds start
    /// by themselves" on and a timed set up next, a 3-2-1 with a tap each second, then the hold.
    func autoHoldIfDue() {
        guard state.settings.autoHolds == true, workout != nil, entry?.isTimed == true, setIndex != nil,
              holdEndsAt == nil, restEndsAt == nil, holdCountFrom == nil, seconds > 0 else { return }
        let from = Date()
        holdCountFrom = from
        Haptics.count()
        holdCountTimer?.invalidate()
        holdCountTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            DispatchQueue.main.async {
                guard let self = self, self.holdCountFrom == from else { return }
                if Countdown.number(at: Date().timeIntervalSince(from) + 0.05) == 0 {
                    self.stopHoldCount()
                    self.startHold(auto: true)
                } else {
                    Haptics.count()
                }
            }
        }
    }

    /// Cancel on the count-in: no hold starts, the set waits for its Start as it always did.
    func stopHoldCount() {
        holdCountTimer?.invalidate()
        holdCountTimer = nil
        holdCountFrom = nil
    }

    /// Skip on the rest: the rest ends, and a hold that starts by itself counts in.
    func skipRestAndGo() {
        skipRest()
        autoHoldIfDue()
    }

    /// The hold starts: a countdown from the seconds on the screen; at zero it is done by itself.
    /// `auto`: the count-in started it, so the touch lock after a rest does not hold it back.
    func startHold(auto: Bool = false) {
        guard auto || touchAllowed, entry?.isTimed == true, setIndex != nil, seconds > 0 else { return }
        stopHoldCount()
        ackRestOver()
        skipRest()
        noteActivity()
        let now = Date()
        let end = now.addingTimeInterval(seconds)
        holdStartedAt = now
        holdEndsAt = end
        Haptics.start()
        holdTimer?.invalidate()
        holdTimer = Timer.scheduledTimer(withTimeInterval: seconds, repeats: false) { [weak self] _ in
            DispatchQueue.main.async { self?.endHold(early: false) }
        }
    }

    /// Stopped by hand: done with the seconds it lasted (a hold under a second is not one).
    func endHold(early: Bool) {
        guard let from = holdStartedAt, let end = holdEndsAt else { return }
        let lasted = early ? Date().timeIntervalSince(from).rounded() : end.timeIntervalSince(from).rounded()
        stopHold()
        if lasted >= 1 { completeSet(sec: lasted) }
    }

    /// The hold ends without a set (the workout ended meanwhile).
    func stopHold() {
        holdTimer?.invalidate()
        holdTimer = nil
        holdEndsAt = nil
        holdStartedAt = nil
    }

    /* ---------- the summary ---------- */

    /// The heart rate and calories of the session that just ended, when Apple Health has them.
    private func addTotals(_ t: WorkoutManager.Totals) {
        guard var s = summary else { return }
        s.hrAvg = t.hrAvg
        s.hrMax = t.hrMax
        s.calories = t.calories
        summary = s
    }

    func closeSummary() {
        summary = nil
    }

    /* ---------- workouts deleted on the phone, out of Apple Health ---------- */

    private static let healthDeletedKey = "healthDeleted"
    private var healthDeleting = false
    /// The last few workouts that ran here (their Apple Health copy may still be being saved).
    private var recentWorkouts: [String] = []
    private func ran(_ wid: String?) {
        guard let wid = wid else { return }
        recentWorkouts = Array((recentWorkouts.filter { $0 != wid } + [wid]).suffix(3))
    }

    /// The copies this watch saved of workouts deleted on the phone: taken out once (the ids settled
    /// are remembered), and the phone told, so it stops retrying what it could not delete itself.
    private func removeDeletedFromHealth(_ gone: [String]?) {
        guard !isDemo, !healthDeleting else { return }
        let done = UserDefaults.standard.stringArray(forKey: SessionStore.healthDeletedKey) ?? []
        let todo = SessionCore.healthToDelete(gone: gone, done: done)
        guard !todo.isEmpty else { return }
        healthDeleting = true
        let recent = Set(recentWorkouts.flatMap { SessionCore.healthSyncIds(workoutId: $0) })
        health.deleteWorkouts(syncIds: todo, keepTrying: recent) { [weak self] settled in
            guard let self = self else { return }
            self.healthDeleting = false
            guard !settled.isEmpty else { return }
            let now = UserDefaults.standard.stringArray(forKey: SessionStore.healthDeletedKey) ?? []
            UserDefaults.standard.set(SessionCore.healthDeleted(now, adding: settled), forKey: SessionStore.healthDeletedKey)
            if let ev = SessionCore.healthDeletedEvent(settled, id: UUID().uuidString) { self.send(event: ev) }
            self.log("removed from Apple Health: \(settled.count)")
        }
    }

    /// The weigh-in before a workout started here (the phone's check-in), when the phone asks for one.
    @Published private(set) var weighInFor: ReadySession?
    /// The body weight on the weigh-in's crown.
    @Published var bodyWeight: Double = 70

    /// Starts a ready session here, the phone asleep or not: first the weigh-in, as on the phone,
    /// unless it is switched off there (Settings → During a workout).
    func start(_ session: ReadySession) {
        if state.settings.weighIn != false && !isDemo {
            bodyWeight = state.settings.lastBw ?? (unit == "lb" ? 160 : 70)
            weighInFor = session
            return
        }
        countIn(session, bw: nil)
    }

    /// The weigh-in answered: saved (a weigh-in for the phone, and the session's body weight) or
    /// skipped; the workout starts either way. `nil` session: cancelled, nothing starts.
    func finishWeighIn(save: Bool) {
        guard let session = weighInFor else { return }
        weighInFor = nil
        var bw: Double? = nil
        if save, let ev = SessionCore.weighIn(bodyWeight, at: Date().timeIntervalSince1970 * 1000, id: UUID().uuidString) {
            send(event: ev)
            bw = bodyWeight
        }
        countIn(session, bw: bw)
    }

    func cancelWeighIn() { weighInFor = nil }

    /// The 3-2-1 before the workout, while it runs: when it began (CountdownView).
    @Published private(set) var countdownFrom: Date?
    private var countdownFor: (session: ReadySession, bw: Double?)?
    private var countdownTimer: Timer?

    /// With Apple Health on, a 3-2-1 first: the workout session is prepared meanwhile, so the heart
    /// rate sensor is warm by set 1. Without it there is nothing to wait for.
    private func countIn(_ session: ReadySession, bw: Double?) {
        guard health.enabled, !isDemo else { begin(session, bw: bw); return }
        countdownFor = (session, bw)
        let from = Date()
        countdownFrom = from
        health.prepare(type: session.healthType)
        Haptics.count()
        countdownTimer?.invalidate()
        countdownTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            if Countdown.number(at: Date().timeIntervalSince(from) + 0.05) == 0 { self?.startNow() } else { Haptics.count() }
        }
    }

    /// The countdown ran out, or a tap on it: the workout starts.
    func startNow() {
        guard let c = countdownFor else { return }
        stopCountdown()
        // A workout came from the phone meanwhile: that one runs (its session took the prepared one).
        guard workout == nil else { return }
        begin(c.session, bw: c.bw)
    }

    /// Cancel on the countdown: nothing starts, the prepared session is dropped.
    func cancelCountdown() {
        guard countdownFor != nil else { return }
        stopCountdown()
        if workout == nil { health.end(save: false) }
    }

    private func stopCountdown() {
        countdownTimer?.invalidate()
        countdownTimer = nil
        countdownFor = nil
        countdownFrom = nil
    }

    private func begin(_ session: ReadySession, bw: Double?) {
        let now = Date()
        let (next, event) = SessionCore.start(state, session, wid: "watch-" + UUID().uuidString,
                                              at: now.timeIntervalSince1970 * 1000, id: UUID().uuidString, bw: bw)
        send(event: event)
        stopRecording()
        state = next
        picked = [:]
        setStartedAt = now
        workoutSeenAt = now
        restAfter = nil
        loadTargets()
        health.start(workoutId: next.workout?.id, type: next.workout?.healthType)
        activityAt = now
        armIdleCheck()
        summary = nil
        Haptics.start()
    }

    /* ---------- a workout left running ---------- */

    private var idleTimer: Timer?
    /// "Keep going" answered: idle time counts from then.
    private var idleSnooze: Date?

    /// A workout runs: checked every 30 s (the Apple Health session keeps the app running with the
    /// wrist down; without one, a suspended app checks when it wakes). No workout, no timer.
    private func watchIdle() {
        idleTimer?.invalidate()
        idleTimer = nil
        idleSnooze = nil
        askDone = false
        guard workout != nil, !isDemo else { return }
        let t = Timer(timeInterval: 30, repeats: true) { [weak self] _ in self?.checkIdle() }
        t.tolerance = 10
        RunLoop.main.add(t, forMode: .common)
        idleTimer = t
        DispatchQueue.main.async { self.checkIdle() }     // relaunched hours later: ended at once
    }

    private func checkIdle() {
        // A rest or a hold running is a workout going on, however long it takes.
        guard let w = workout, holdEndsAt == nil, restEndsAt == nil else { return }
        let now = Date().timeIntervalSince1970 * 1000
        let ms = { (d: Date?) in d.map { $0.timeIntervalSince1970 * 1000 } }
        let seen = ms(workoutSeenAt)
        let last = Idle.lastSet(w) ?? seen ?? now
        // Picked up from the phone, changed there (a set edited, an exercise added) or answered
        // "keep going" since: counted from then, never ended earlier.
        let since = Idle.since(lastSet: last, seen: seen, activity: ms(activityAt), snooze: ms(idleSnooze))
        switch Idle.state(since: since, now: now) {
        case .active: break
        case .ask:
            if !askDone { askDone = true; Haptics.ask() }
        case .end:
            confirmEnd(wid: w.id, since: since, last: last)
        }
    }

    /// The phone being asked whether the workout goes on there.
    private var askingPhone = false

    /// Before a workout ends as forgotten, the phone has its say (#904): the watch's copy can be
    /// stale (snapshots that never reached it), and it ended a workout being logged set by set on
    /// the phone. The phone's native side answers from its newest snapshot, also while its page
    /// sleeps. No answer: the watch only asks, never ends (Idle.verdict).
    private func confirmEnd(wid: String?, since: Double, last: Double) {
        guard !askingPhone else { return }
        guard WCSession.isSupported(), WCSession.default.activationState == .activated, WCSession.default.isReachable else {
            settleIdle(wid: wid, since: since, last: last, reply: nil)
            return
        }
        askingPhone = true
        WCSession.default.sendMessage(["idleCheck": wid ?? ""], replyHandler: { [weak self] answer in
            let reply = Idle.PhoneReply(wid: answer["wid"] as? String, activeAt: (answer["activeAt"] as? NSNumber)?.doubleValue)
            DispatchQueue.main.async {
                self?.askingPhone = false
                self?.settleIdle(wid: wid, since: since, last: last, reply: reply)
            }
        }, errorHandler: { [weak self] _ in
            DispatchQueue.main.async {
                self?.askingPhone = false
                self?.settleIdle(wid: wid, since: since, last: last, reply: nil)
            }
        })
    }

    private func settleIdle(wid: String?, since: Double, last: Double, reply: Idle.PhoneReply?) {
        // Finished, discarded or replaced while the phone was being asked: nothing to settle.
        guard let w = workout, w.id == wid, holdEndsAt == nil, restEndsAt == nil else { return }
        // Used on the phone since: the idle clock counts from then, like a change from the phone.
        if let r = reply, r.wid == wid, let at = r.activeAt, at > since {
            let phoneAt = Date(timeIntervalSince1970: at / 1000)
            if activityAt.map({ $0 < phoneAt }) ?? true { activityAt = phoneAt }
        }
        switch Idle.verdict(since: since, now: Date().timeIntervalSince1970 * 1000, wid: wid, reply: reply) {
        case .active:
            askDone = false
        case .ask:
            if !askDone { askDone = true; Haptics.ask() }
        case .end:
            askDone = false
            finish(at: Date(timeIntervalSince1970: last / 1000), idle: true)
        }
    }

    /// "Continue workout" on "All done?".
    func keepGoing() {
        idleSnooze = Date()
        askDone = false
    }

    /// Finishes the session: the phone saves it with its own Finish and save. `end`: when it really
    /// ended (a workout left running ends at its last set), else now.
    func finish(at end: Date = Date(), idle: Bool = false) {
        closeRest(at: end)
        let now = end.timeIntervalSince1970 * 1000
        let ended = workout
        let (next, event) = SessionCore.finish(state, at: now, id: UUID().uuidString, idle: idle)
        guard let ev = event else { return }
        if let w = ended { summary = SessionCore.summary(w, end: now, startedAt: workoutSeenAt.map { $0.timeIntervalSince1970 * 1000 }) }
        ran(ended?.id)
        stopRecording()
        health.end(save: true, at: end) { [weak self] totals in self?.addTotals(totals) }
        stopHoldCount()
        stopHold()
        skipRest()
        dropClips()
        send(event: ev)
        state = next
        if !idle, !isDemo { rateWorkout = ended?.id }
        Haptics.finished()
    }

    /// Discards the session: nothing saved here or in Apple Health, and the phone drops it too.
    func discard() {
        closeRest(at: Date())
        let (next, event) = SessionCore.finish(state, at: Date().timeIntervalSince1970 * 1000, id: UUID().uuidString, discard: true)
        guard let ev = event else { return }
        stopRecording()
        health.end(save: false)
        stopHoldCount()
        stopHold()
        skipRest()
        dropClips()
        send(event: ev)
        state = next
        summary = nil
        Haptics.discarded()
    }

    /// The workout that just ended (here or on the phone), waiting for how hard it was
    /// (1-5). The page asking it cannot be skipped.
    @Published private(set) var rateWorkout: String?

    /// The answer goes to the phone, which keeps it on the saved workout (`sessionEffort`).
    func rateSession(_ level: Int) {
        guard let wid = rateWorkout else { return }
        rateWorkout = nil
        guard !isDemo else { return }
        send(event: ["id": UUID().uuidString, "type": "effort", "wid": wid, "effort": level, "at": Date().timeIntervalSince1970 * 1000])
    }

    /// The set whose Done here started the running rest (entry, set); nil for a rest the
    /// phone started.
    private var restAfterTick: (Int, Int)?

    /// `tell`: the phone's rest follows; not when the phone is the one that ended it.
    func skipRest(tell: Bool = true) {
        restAfterTick = nil
        if tell, restEndsAt != nil { sendRest(endsAt: nil) }
        ackRestOver()
        closeRest(at: Date())
        restTimer?.invalidate()
        restEndsAt = nil
        restStartedAt = nil
        UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: SessionStore.restNotificationIds)
    }

    /// The watch skipped its rest (nil) or moved its end: the phone's timer follows.
    private func sendRest(endsAt: Date?) {
        guard !isDemo, let wid = workout?.id else { return }
        var ev: [String: Any] = ["id": UUID().uuidString, "type": "rest", "wid": wid, "at": Date().timeIntervalSince1970 * 1000]
        if let e = endsAt { ev["endsAt"] = e.timeIntervalSince1970 * 1000 }
        send(event: ev)
    }

    func addRest(_ seconds: TimeInterval) {
        guard let end = restEndsAt else { return }
        ackRestOver()
        let start = restStartedAt
        startRest(until: end.addingTimeInterval(seconds), notify: true)
        restStartedAt = start
        sendRest(endsAt: end.addingTimeInterval(seconds))
    }

    /// The rest as a timer here (with the app in front: the haptic pattern) and as a notification
    /// for its end (with the app not in front: banner and haptic from the system). A new rest or a
    /// skip takes the old one back.
    /// When the rest ran out by itself, until the next set starts (the page shows how long
    /// ago in red). A skipped rest sets none.
    @Published private(set) var restOverSince: Date?

    /// Heart-rate rest (setting): when the rest's heart rate said ready, and its check.
    @Published private(set) var hrReadyAt: Date?
    private var hrRestTimer: Timer?
    private func watchHRRest() {
        hrRestTimer?.invalidate()
        hrRestTimer = nil
        hrReadyAt = nil
        guard let drop = state.settings.hrRest, drop > 0, !isDemo else { return }
        hrRestTimer = Timer.scheduledTimer(withTimeInterval: 3, repeats: true) { [weak self] _ in
            DispatchQueue.main.async { self?.checkHRRest(drop: drop) }
        }
    }
    private func checkHRRest(drop: Double) {
        guard let from = restStartedAt, restEndsAt != nil, hrReadyAt == nil else { hrRestTimer?.invalidate(); return }
        let r = health.readings(from: from, to: Date()).map { (t: $0.0.timeIntervalSince(from), bpm: $0.1) }
        guard HRRest.ready(r, drop: drop) else { return }
        hrReadyAt = Date()
        hrRestTimer?.invalidate()
        let hi = r.filter { $0.t <= HRRest.highWindow }.map { $0.bpm }.max() ?? 0
        syncLog("hrReady after \(Int(Date().timeIntervalSince(from)))s high \(Int(hi)) now \(Int(r.last?.bpm ?? 0))")
        for d in [0.0, 0.3] { DispatchQueue.main.asyncAfter(deadline: .now() + d) { WKInterfaceDevice.current().play(.success) } }
    }

    private func startRest(until end: Date, notify: Bool) {
        restOverSince = nil
        restTimer?.invalidate()
        let center = UNUserNotificationCenter.current()
        center.removePendingNotificationRequests(withIdentifiers: SessionStore.restNotificationIds)
        guard end > Date() else { restEndsAt = nil; restStartedAt = nil; return }
        restEndsAt = end
        restStartedAt = Date()
        watchHRRest()
        restTimer = Timer.scheduledTimer(withTimeInterval: end.timeIntervalSinceNow, repeats: false) { [weak self] _ in
            DispatchQueue.main.async { self?.restOver() }
            DispatchQueue.main.async {
                self?.closeRest(at: Date())
                self?.restEndsAt = nil
                self?.restStartedAt = nil
                self?.restOverSince = end
                self?.autoHoldIfDue()
            }
        }
        guard notify, !isDemo else { return }
        let content = UNMutableNotificationContent()
        content.title = L("Rest’s over. Next set!")
        if let e = entry, let si = setIndex {
            content.body = String(format: L("%@, set %lld"), e.name, Int64(si + 1))
        }
        content.sound = restHaptics ? .default : nil
        content.interruptionLevel = .timeSensitive
        let trigger = UNTimeIntervalNotificationTrigger(timeInterval: max(1, end.timeIntervalSinceNow), repeats: false)
        center.add(UNNotificationRequest(identifier: SessionStore.restNotificationId, content: content, trigger: trigger))
    }

    /// The rest after a set is over (it ran out, was skipped, or the next set is done): its heart
    /// rate goes to that set, and the next set starts counting from here.
    private func closeRest(at end: Date) {
        guard let r = restAfter else { return }
        restAfter = nil
        setStartedAt = end
        guard let hr = health.stats(from: r.from, to: end) else { return }
        send(event: [
            "id": UUID().uuidString, "type": "setHr", "wid": r.wid, "exId": r.exId,
            "entryIdx": r.entryIdx, "setIdx": r.setIdx, "restHr": hr,
        ])
    }

    /// The rest ran out with the app in front: the alarm on the wrist (when the phone's "tap the
    /// wrist" is on), once more after a few seconds if nobody reacts (a tap, the crown, a set).
    private func restOver() {
        guard restHaptics, !isDemo else { return }
        Haptics.restOver()
        restOverRepeat?.cancel()
        let again = DispatchWorkItem { Haptics.restOver() }
        restOverRepeat = again
        DispatchQueue.main.asyncAfter(deadline: .now() + 5, execute: again)
    }

    /// Anything the lifter does: the rest-over alarm has been noticed.
    func ackRestOver() {
        restOverRepeat?.cancel()
        restOverRepeat = nil
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        completionHandler([.banner, .sound])
    }

    /// What this watch heard from the phone and sent to it, sent to the Mac as one
    /// file per workout (`<start>_watchlog_s0.csv`) a few seconds after the last line.
    private var syncLines: [String] = []
    private var syncLogItem: DispatchWorkItem?
    private func syncLog(_ line: String) {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss.SSS"
        syncLines = Array((syncLines + ["\(f.string(from: Date())) \(line)"]).suffix(800))
        syncLogItem?.cancel()
        let item = DispatchWorkItem { [weak self] in self?.sendSyncLog() }
        syncLogItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 8, execute: item)
    }
    private func sendSyncLog() {
        guard !isDemo, !syncLines.isEmpty else { return }
        let start = (workout?.start).map { $0 / 1000 } ?? workoutSeenAt?.timeIntervalSince1970 ?? Date().timeIntervalSince1970
        let url = MotionRecorder.outbox.appendingPathComponent(MotionLog.fileName(start: start, exId: "watchlog", set: 0))
        let text = "# {\"kind\":\"watchlog\",\"v\":1}\n" + syncLines.joined(separator: "\n") + "\n"
        DispatchQueue.global(qos: .utility).async {
            do { try text.write(to: url, atomically: true, encoding: .utf8) } catch { return }
            MotionRecorder.transfer(url)
        }
    }

    /// The calories so far, to the phone's workout screen when it is in reach: a message only, as
    /// a queued copy would be stale by the time it arrived (at most every 10 s, WorkoutManager).
    private func sendCalories(_ kcal: Double) {
        guard !isDemo, let wid = workout?.id, WCSession.isSupported(), WCSession.default.activationState == .activated,
              WCSession.default.isReachable else { return }
        WCSession.default.sendMessage(["kcal": kcal, "wid": wid], replyHandler: nil, errorHandler: nil)
    }

    private func send(event: [String: Any]) {
        if let type = event["type"] as? String {
            let e = event["entryIdx"].map { " e\($0)" } ?? "", s = event["setIdx"].map { " s\($0)" } ?? ""
            let more = event["on"].map { " on=\($0)" } ?? (event["r"].map { " r=\($0)" } ?? "")
            syncLog("ev -> \(type)\(e)\(s)\(more)")
        }
        guard !isDemo, WCSession.isSupported(),
              let data = try? JSONSerialization.data(withJSONObject: event),
              let json = String(data: data, encoding: .utf8) else { return }
        transfer(json)
    }

    /// Events made before the session was up (a tap right after launch) wait here, saved, and go out
    /// once it is: transferUserInfo before activation would lose them.
    private static let outboxKey = "outbox"
    private var outbox: [String] {
        get { UserDefaults.standard.stringArray(forKey: SessionStore.outboxKey) ?? [] }
        set { UserDefaults.standard.set(newValue, forKey: SessionStore.outboxKey) }
    }

    private func transfer(_ json: String, tries: Int = 0) {
        let session = WCSession.default
        guard session.activationState == .activated else {
            outbox = Array((outbox + [json]).suffix(500))
            return
        }
        // Queued by the system and delivered, in order, even when the phone app is not running.
        session.transferUserInfo(["event": json, "tries": tries])
        // Also right away when the phone is in reach (the queue can take minutes); the phone
        // applies each event id once, so the copy that comes second does nothing.
        if session.isReachable { session.sendMessage(["event": json], replyHandler: nil, errorHandler: nil) }
        updateLink()
    }

    private func flushOutbox() {
        let waiting = outbox
        guard !waiting.isEmpty, WCSession.default.activationState == .activated else { return }
        outbox = []
        waiting.forEach { transfer($0) }
    }

    /// The phone in reach or not, and the events still on their way: the small "syncs later" sign.
    private func updateLink() {
        guard WCSession.isSupported() else { return }
        let session = WCSession.default
        let r = session.activationState == .activated && session.isReachable
        let q = session.outstandingUserInfoTransfers.count
        DispatchQueue.main.async {
            if self.reachable != r { self.reachable = r }
            if self.queued != q { self.queued = q }
        }
    }

    func sessionReachabilityDidChange(_ session: WCSession) { updateLink() }

    func session(_ session: WCSession, didFinish userInfoTransfer: WCSessionUserInfoTransfer, error: Error?) {
        // A transfer that failed is not tried again by the system: sent again from here, a few
        // times (the phone applies each event once, by its id, so a second copy does no harm).
        if error != nil, let json = userInfoTransfer.userInfo["event"] as? String {
            let tries = (userInfoTransfer.userInfo["tries"] as? Int) ?? 0
            if tries < 3 { DispatchQueue.main.asyncAfter(deadline: .now() + 5) { self.transfer(json, tries: tries + 1) } }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { self.updateLink() }
    }

    func session(_ session: WCSession, didFinish fileTransfer: WCSessionFileTransfer, error: Error?) {
        MotionRecorder.finished(fileTransfer, error: error)
    }

    /* ---------- the animations ---------- */

    private func log(_ line: String) {
        let stamp = DateFormatter.localizedString(from: Date(), dateStyle: .none, timeStyle: .medium)
        DispatchQueue.main.async { self.clipLog = Array((self.clipLog + ["\(stamp) \(line)"]).suffix(30)) }
    }

    /// The workout is over: its animations go, from memory and from the disk.
    func dropClips() {
        clips = [:]
        try? FileManager.default.removeItem(at: SessionStore.clipDir)
        log("clips deleted")
    }

    static func frames(of url: URL) -> ClipFrames? {
        guard let f = ClipCodec.decode(url) else { return nil }
        return ClipFrames(images: f.images.map { UIImage(cgImage: $0) }, duration: f.duration)
    }

    func session(_ session: WCSession, didReceive file: WCSessionFile) {
        // The file is gone once this returns: moved into the cache now.
        guard let exId = file.metadata?["exId"] as? String else { log("file without an exercise"); return }
        let dir = SessionStore.clipDir
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let dest = dir.appendingPathComponent(exId.replacingOccurrences(of: "/", with: "_") + ".gif")
        try? FileManager.default.removeItem(at: dest)
        guard (try? FileManager.default.moveItem(at: file.fileURL, to: dest)) != nil else { log("\(exId): could not keep the file"); return }
        guard let frames = SessionStore.frames(of: dest) else { log("\(exId): could not decode"); return }
        let wid = file.metadata?["wid"] as? String
        log("\(exId): \(frames.images.count) frames, \(String(format: "%.1f", frames.duration)) s")
        DispatchQueue.main.async {
            // Only for the workout running here; a late file of an earlier one is dropped.
            guard self.workout != nil, wid == nil || wid == self.workout?.id else {
                try? FileManager.default.removeItem(at: dest)
                self.log("\(exId): not for this workout, dropped")
                return
            }
            self.clips[exId] = frames
        }
    }

    /* ---------- WCSessionDelegate ---------- */

    func session(_ session: WCSession, activationDidCompleteWith activationState: WCSessionActivationState, error: Error?) {
        // The phone's latest snapshot: also what a watch app opened mid-workout picks the session up from.
        if let json = session.receivedApplicationContext["snapshot"] as? String { apply(json: json) }
        DispatchQueue.main.async { self.flushOutbox() }
        sendStatus()
        updateLink()
    }

    /// What the phone's Settings → Apple Watch shows about this watch.
    func sendStatus() {
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
        send(event: ["id": UUID().uuidString, "type": "watchStatus", "health": health.status, "version": version,
                     "at": Date().timeIntervalSince1970 * 1000])
    }

    func session(_ session: WCSession, didReceiveApplicationContext applicationContext: [String: Any]) {
        if let json = applicationContext["snapshot"] as? String { apply(json: json) }
    }

    func session(_ session: WCSession, didReceiveMessage message: [String: Any]) {
        if let json = message["snapshot"] as? String { apply(json: json) }
    }

    /* ---------- the demo the CI screenshots show (text only; a synthetic clip at most) ---------- */

    /// CI: the screens at an accessibility text size (HexplateWatchApp reads it too).
    static var demoAX: Bool { ProcessInfo.processInfo.arguments.contains("-HexplateWatchAX") }
    /// CI: as in Always On (wrist down), for what it costs to keep the screen up to date.
    static var demoAOD: Bool { ProcessInfo.processInfo.arguments.contains("-HexplateWatchAOD") }

    /// One screen of the demo workout (demoJSON: every kind of set), as CI photographs it.
    private func startDemo() {
        let screen = SessionStore.demoScreen ?? "set"
        if screen != "empty" { apply(json: screen == "idle" ? SessionStore.demoReadyJSON : SessionStore.demoJSON) }
        DispatchQueue.main.async {
            switch screen {
            case "set", "weight", "rest", "stop-tags", "offline", "edit-weight", "edit-reps", "nowplaying", "actions", "actions-stop", "actions-offline", "actions-oldphone", "exercise-info": self.picked[0] = 2
            case "rest-warmup": self.picked[0] = 0
            case "failure-tags", "actions-clean", "picker-add", "picker-replace": self.state.entryIndex = 4
            case "rate": self.rateWorkout = "demo"
            case "rir": self.askRir = Date(); self.heldNumbers = (40, 10)
            case "hold": self.state.entryIndex = 1
            case "bodyweight", "rest-bodyweight": self.state.entryIndex = 2
            case "side": self.state.entryIndex = 3
            case "superset": self.state.entryIndex = 4
            case "finish": self.state.entryIndex = self.workout?.entries.count ?? 0
            case "weighin":
                self.bodyWeight = 81.4
                self.weighInFor = ReadySession(routineIds: ["r1"], name: "Push day", entries: [])
            default: break
            }
            // CI: the watch in another language than its own (the app's, as the phone sends it).
            if let lang = SessionStore.argument("-HexplateWatchLang") { self.state.settings.lang = lang }
            if let show = SessionStore.argument("-HexplateWatchShow") {
                // "all": every optional thing on, for a look at the fullest screen.
                if show == "all" { self.state.settings.show = WatchShow(clip: true, hr: true, last: true, elapsed: true, kcal: true, next: true, rest: "ring") }
                if show == "plain" { self.state.settings.show = WatchShow(rest: "plain") }
                if show == "noclip" { self.state.settings.show = WatchShow(clip: false) }
            }
            self.loadTargets()
            if screen == "rest" || screen == "rest-bodyweight" || screen == "rest-warmup" || screen == "stop-tags" { self.startRest(until: Date().addingTimeInterval(83), notify: false) }
            if screen == "stop-tags" || screen == "actions-stop" {
                self.state.settings.effort = "stop"
                self.state.settings.weeklyLimitExId = "e1"
                if let e0 = self.state.workout?.entries.first {
                    self.lastTagTarget = StopTagTarget(wid: "demo", exId: e0.id, entryIdx: 0, setIdx: 1)
                }
            }
            if screen == "hold" { self.startHold() }
            if screen == "offline" || screen == "actions-offline" { self.reachable = false; self.queued = 3 }
            if screen == "actions-oldphone" { self.state.settings.edits = nil }
            if screen == "failure-tags" {
                self.state.workout?.entries[4].sets[0].failure = true
                self.state.workout?.entries[4].sets[0].sides = Sides(
                    L: SideRow(w: 12, r: 10, done: true),
                    R: SideRow(w: 12, r: 10, done: false)
                )
            }
            if screen == "summary" || screen == "summary-end" || screen == "ended" {
                self.summary = WorkoutSummary(name: "Push day", unit: "kg", duration: 52 * 60 + 13, sets: 17, volume: 4320,
                                              prs: ["Bench Press", "Plank"], hrAvg: 118, hrMax: 156, calories: 312,
                                              endedOnPhone: screen == "ended")
            }
            if let path = SessionStore.demoClip, let frames = SessionStore.frames(of: URL(fileURLWithPath: path)) {
                self.clips["0025"] = frames
                self.log("demo clip: \(frames.images.count) frames")
            }
        }
    }

    static let demoReadyJSON = """
    {"v":1,"unit":"kg","restSec":90,"active":null,"ready":{"today":{"routineIds":["r1"],"name":"Push day","entries":[
    {"id":"0025","name":"Bench Press","mode":"reps","restSec":120,"last":null,"sets":[{"w":62.5,"r":8,"sec":null,"done":false,"warmup":false}]}]},
    "others":[{"routineIds":["r2"],"name":"Pull day","entries":[]},{"routineIds":["r3"],"name":"Legs","entries":[]}]}}
    """

    static let demoJSON = """
    {"v":1,"unit":"kg","restSec":90,"ready":null,"settings":{"edits":true},"active":{"id":"demo","name":"Push day","unit":"kg","cur":0,"restSec":90,"rest":null,"start":0,"picks":[
    {"id":"0047","name":"Incline Dumbbell Press","bodyPart":"chest"},
    {"id":"0294","name":"Hammer Curl","bodyPart":"upper arms"},
    {"id":"0861","name":"Cable Seated Row","bodyPart":"back"},
    {"id":"0043","name":"Barbell Full Squat","bodyPart":"upper legs"},
    {"id":"0426","name":"Dumbbell Shoulder Press","bodyPart":"shoulders"}],"entries":[
    {"id":"0025","name":"Bench Press","mode":"reps","restSec":120,"last":"60 kg × 8, 60 kg × 8, 60 kg × 7","best":{"w":62.5,"r":8},"step":2.5,"bodyPart":"chest","muscles":["Chest","Triceps"],"note":"Pause briefly on the chest and keep shoulder blades tucked.","sets":[
    {"w":40,"r":10,"sec":null,"done":false,"warmup":true},{"w":60,"r":8,"sec":null,"done":true,"warmup":false,"at":1},{"w":62.5,"r":8,"sec":null,"done":false,"warmup":false},{"w":62.5,"r":8,"sec":null,"done":false,"warmup":false}]},
    {"id":"plank","name":"Plank","mode":"time","restSec":60,"last":null,"best":{"sec":60},"sets":[
    {"w":null,"r":null,"sec":45,"done":false,"warmup":false},{"w":null,"r":null,"sec":45,"done":false,"warmup":false}]},
    {"id":"pullup","name":"Pull-up","mode":"reps","restSec":null,"last":null,"bodyweight":true,"sets":[
    {"w":0,"r":8,"sec":null,"done":false,"warmup":false},{"w":5,"r":6,"sec":null,"done":false,"warmup":false}]},
    {"id":"split","name":"Bulgarian Split Squat","mode":"reps","restSec":null,"last":null,"perSide":true,"sets":[
    {"w":20,"r":16,"sec":null,"done":false,"warmup":false,"sides":{"L":{"w":20,"r":8,"done":true},"R":{"w":20,"r":8,"done":false}}},
    {"w":20,"r":16,"sec":null,"done":false,"warmup":false,"sides":{"L":{"w":20,"r":8,"done":false},"R":{"w":20,"r":8,"done":false}}}]},
    {"id":"curl","name":"Biceps Curl","mode":"reps","restSec":null,"last":null,"group":"s1","bodyPart":"upper arms","muscles":["Biceps"],"sets":[
    {"w":12,"r":10,"sec":null,"done":false,"warmup":false},{"w":12,"r":10,"sec":null,"done":false,"warmup":false}]},
    {"id":"pushdown","name":"Triceps Pushdown","mode":"reps","restSec":null,"last":null,"group":"s1","bodyPart":"upper arms","sets":[
    {"w":25,"r":12,"sec":null,"done":false,"warmup":false},{"w":25,"r":12,"sec":null,"done":false,"warmup":false}]}]}}
    """
}

/*
 * The watch's taps, one pattern per meaning, so the wrist alone says what happened:
 *   done       one firm tap (a set logged)
 *   side       a light click (one side of a per-side set: the other one now)
 *   restOver   an alarm: two strong taps and a rising one (again after 5 s if not noticed)
 *   start      the system's start
 *   finished   stop, then two successes: the workout is saved
 *   skip       a soft one going down
 *   count      a click each second of the 3-2-1 before a workout
 *   ask        two taps: "All done?", nothing logged for 20 minutes
 *   discarded  stop alone: the workout is gone, nothing saved
 */
enum Haptics {
    private static var device: WKInterfaceDevice { WKInterfaceDevice.current() }
    private static func play(_ steps: [(Double, WKHapticType)]) {
        for (delay, type) in steps {
            if delay == 0 { device.play(type) } else { DispatchQueue.main.asyncAfter(deadline: .now() + delay) { device.play(type) } }
        }
    }
    static func done() { play([(0, .success)]) }
    static func side() { play([(0, .click)]) }
    // About 1.5 s of buzzing. The watch has no one long vibration for an app, only its
    // fixed taps, so the strongest one is played in a row.
    static func restOver() { play([(0, .notification), (0.4, .notification), (0.8, .notification), (1.2, .notification)]) }
    static func start() { play([(0, .start)]) }
    static func finished() { play([(0, .stop), (0.5, .success), (0.9, .success)]) }
    static func skip() { play([(0, .directionDown)]) }
    static func count() { play([(0, .click)]) }
    static func ask() { play([(0, .notification), (0.6, .notification)]) }
    static func discarded() { play([(0, .stop)]) }
}
