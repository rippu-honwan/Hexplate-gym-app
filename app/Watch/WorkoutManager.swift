import Foundation
import HealthKit

/*
 * Apple Health on the watch, behind the phone's Apple Health switch (Settings → Data on the iPhone,
 * sent with every snapshot as settings.health): a workout session (of the type the phone planned,
 * strength training unless it says otherwise: a run is a run, #799) as soon as a workout starts
 * here or is picked up from the phone, showing the live heart rate and keeping the watch app
 * running with the wrist down (so the rest still taps the wrist on time), and the workout saved to
 * Apple Health when it ends. Off, nothing of this runs and nothing is asked.
 *
 * The heart rate arrives two ways at once, whichever is first: the workout builder's statistics
 * and an anchored query on heart-rate samples, which carry their own time (the sets' and rests'
 * heart rates are worked out from those times). Until the first reading: "measuring".
 * The permission is asked when the phone's switch turns it on, at the start screen, never in the
 * middle of the first set. A workout started on the iPhone can open the app (HealthKit's
 * startWatchApp, WatchAppDelegate): the session starts then, and gets the workout's id when it comes.
 */
final class WorkoutManager: NSObject, ObservableObject, HKWorkoutSessionDelegate, HKLiveWorkoutBuilderDelegate {
    static let enabledKey = "healthEnabled"
    /// Motion for the rep counter, from Start set to Done (MotionRecorder.swift); stopped here too
    /// when the session pauses or ends, so it never outlives the workout.
    let motion = MotionRecorder()

    @Published var enabled: Bool = UserDefaults.standard.bool(forKey: WorkoutManager.enabledKey) {
        didSet { UserDefaults.standard.set(enabled, forKey: WorkoutManager.enabledKey) }
    }
    @Published private(set) var heartRate: Double?
    @Published private(set) var running = false
    /// A session runs and no reading has come yet.
    var measuring: Bool { running && heartRate == nil }

    private let store = HKHealthStore()
    private var session: HKWorkoutSession?
    private var builder: HKLiveWorkoutBuilder?
    private var query: HKAnchoredObjectQuery?
    /// Every reading of the session, by its own time, for each set's and rest's heart rate.
    private var samples: [(Date, Double)] = []
    private let bpm = HKUnit.count().unitDivided(by: .minute())
    /// A workout to measure (started here or picked up), even before the permission answer.
    private var wanted = false

    /// Diagnostics for the watchlog and the debug screen (SessionStore wires it up).
    var onLog: ((String) -> Void)?
    private var lastLog: String?

    /// One line per outcome; the same line again in a row is dropped (start() runs on every set).
    private func trace(_ line: String) {
        guard line != lastLog else { return }
        lastLog = line
        onLog?("health: \(line)")
    }

    private static func describe(_ error: Error) -> String {
        let e = error as NSError
        return "\(e.domain) \(e.code) \(e.localizedDescription)"
    }

    private var workoutAuthorization: String {
        let s = store.authorizationStatus(for: HKObjectType.workoutType())
        let label: String
        switch s {
        case .notDetermined: label = "notDetermined"
        case .sharingDenied: label = "sharingDenied"
        case .sharingAuthorized: label = "sharingAuthorized"
        @unknown default: label = "unknown"
        }
        return "\(s.rawValue) \(label)"
    }

    /// The day's mean resting heart rate (bpm) and HRV (SDNN, ms) for each of the last 35 days that
    /// has one: ["rhr": [["2026-11-13", 58], …], "hrv": […]]. Empty without permission.
    func daily(_ done: @escaping ([String: [[Any]]]) -> Void) {
        let kinds: [(String, HKQuantityTypeIdentifier, HKUnit)] = [
            ("rhr", .restingHeartRate, bpm), ("hrv", .heartRateVariabilitySDNN, .secondUnit(with: .milli)),
        ]
        let cal = Calendar.current
        let start = cal.date(byAdding: .day, value: -35, to: cal.startOfDay(for: Date()))!
        var out: [String: [[Any]]] = [:]
        let group = DispatchGroup()
        let lock = NSLock()
        let day = DateFormatter()
        day.locale = Locale(identifier: "en_US_POSIX")
        day.dateFormat = "yyyy-MM-dd"
        for (key, id, unit) in kinds {
            guard let type = HKQuantityType.quantityType(forIdentifier: id) else { continue }
            group.enter()
            let q = HKStatisticsCollectionQuery(quantityType: type,
                                                quantitySamplePredicate: HKQuery.predicateForSamples(withStart: start, end: Date()),
                                                options: .discreteAverage, anchorDate: start, intervalComponents: DateComponents(day: 1))
            q.initialResultsHandler = { _, results, _ in
                var rows: [[Any]] = []
                results?.enumerateStatistics(from: start, to: Date()) { s, _ in
                    if let v = s.averageQuantity()?.doubleValue(for: unit) { rows.append([day.string(from: s.startDate), (v * 10).rounded() / 10]) }
                }
                lock.lock(); if !rows.isEmpty { out[key] = rows }; lock.unlock()
                group.leave()
            }
            store.execute(q)
        }
        // Sleep: the hours asleep of each night, by the day it ended (a night ending before 15:00
        // belongs to that day). Apple Watch sleep stages count, "in bed" does not.
        if let sleepType = HKObjectType.categoryType(forIdentifier: .sleepAnalysis) {
            group.enter()
            let q = HKSampleQuery(sampleType: sleepType, predicate: HKQuery.predicateForSamples(withStart: start, end: Date()),
                                  limit: HKObjectQueryNoLimit, sortDescriptors: nil) { _, samples, _ in
                var byDay: [String: Double] = [:]
                let inBed = HKCategoryValueSleepAnalysis.inBed.rawValue
                for case let s as HKCategorySample in samples ?? [] where s.value != inBed {
                    let end = s.endDate
                    let wake = cal.component(.hour, from: end) < 15 ? end : cal.date(byAdding: .day, value: 1, to: end)!
                    byDay[day.string(from: wake), default: 0] += s.endDate.timeIntervalSince(s.startDate) / 3600
                }
                let rows: [[Any]] = byDay.keys.sorted().map { [$0, (byDay[$0]! * 10).rounded() / 10] }
                lock.lock(); if !rows.isEmpty { out["sleep"] = rows }; lock.unlock()
                group.leave()
            }
            store.execute(q)
        }
        group.notify(queue: .main) { done(out) }
    }

    /// Every reading between two moments, oldest first (the set files keep the rest's curve).
    func readings(from start: Date, to end: Date) -> [(Date, Double)] {
        samples.filter { $0.0 >= start && $0.0 <= end }
    }

    /// { avg, max } over a stretch of the session, or nil without readings in it.
    func stats(from start: Date, to end: Date) -> [String: Double]? {
        let inside = samples.filter { $0.0 >= start && $0.0 <= end }.map { $0.1 }
        guard !inside.isEmpty else { return nil }
        let avg = inside.reduce(0, +) / Double(inside.count)
        return ["avg": avg.rounded(), "max": (inside.max() ?? avg).rounded()]
    }

    /// Asks for what the session needs: saving workouts, reading the heart rate.
    func requestAuthorization(_ done: @escaping (Bool) -> Void) {
        guard HKHealthStore.isHealthDataAvailable() else { done(false); return }
        var share: Set<HKSampleType> = [HKObjectType.workoutType()]
        var read: Set<HKObjectType> = [HKObjectType.workoutType()]
        if let hr = HKObjectType.quantityType(forIdentifier: .heartRate) { read.insert(hr) }
        // Resting heart rate and HRV, for today's readiness in the workout report.
        for id in [HKQuantityTypeIdentifier.restingHeartRate, .heartRateVariabilitySDNN] {
            if let t = HKObjectType.quantityType(forIdentifier: id) { read.insert(t) }
        }
        // Last night's sleep, for the long-term model.
        if let sleep = HKObjectType.categoryType(forIdentifier: .sleepAnalysis) { read.insert(sleep) }
        // The calories the workout burned, for the summary at its end (and in Apple Health).
        if let kcal = HKObjectType.quantityType(forIdentifier: .activeEnergyBurned) { share.insert(kcal); read.insert(kcal) }
        store.requestAuthorization(toShare: share, read: read) { ok, _ in
            DispatchQueue.main.async { done(ok) }
        }
    }

    /// "on", "off" or "denied", for the phone's Settings → Apple Watch.
    var status: String {
        guard HKHealthStore.isHealthDataAvailable() else { return "off" }
        if store.authorizationStatus(for: HKObjectType.workoutType()) == .sharingDenied { return "denied" }
        return enabled ? "on" : "off"
    }

    /// The phone's setting, when it sends one: on asks for the permission (once) right away.
    func syncSetting(_ on: Bool?) {
        guard let on = on, on != enabled else { return }
        if on {
            requestAuthorization { ok in
                self.enabled = ok
                if !ok { self.trace("authorization request failed (workout auth \(self.workoutAuthorization))") }
                if ok && self.wanted { self.start() }
                self.onStatus?()
            }
        } else {
            enabled = false
            end(save: true)
            onStatus?()
        }
    }

    /// Told when the status changes (SessionStore reports it to the phone).
    var onStatus: (() -> Void)?

    /// The workout's id, for Apple Health's sync identifier (the phone writes none of its own then).
    private var workoutId: String?
    /// The id the running session carries already.
    private var tagged: String?

    /// One workout in Apple Health, not two: the phone skips writing one with this sync id.
    private func tag() {
        guard let b = builder, let wid = workoutId, tagged != wid else { return }
        tagged = wid
        b.addMetadata([HKMetadataKeySyncIdentifier: "\(SessionCore.healthSyncPrefix)\(wid)", HKMetadataKeySyncVersion: 1]) { _, _ in }
    }

    /// The phone's names for a workout's type (lib/health-connect.js SESSION_TYPES, #799).
    static let activityTypes: [String: HKWorkoutActivityType] = [
        "strength_training": .traditionalStrengthTraining, "walking": .walking, "running": .running,
        "biking_stationary": .cycling, "biking": .cycling, "elliptical": .elliptical, "stair_climbing_machine": .stairClimbing,
        "rowing": .rowing, "jump_rope": .jumpRope, "hiit": .highIntensityIntervalTraining, "mixed_cardio": .mixedCardio,
        "yoga": .yoga, "flexibility": .flexibility, "other_workout": .other,
    ]

    /// A session made and prepared, not started yet (the countdown before a workout started here).
    private var prepared = false

    /// The countdown before a workout started here: the session is made and prepared, which turns
    /// the heart-rate sensor on. It needs a few seconds to lock on, so set 1 has its heart rate.
    func prepare(type: String? = nil) {
        guard session == nil, make(type: type, opened: nil) else { return }
        prepared = true
        session?.prepare()
    }

    /// A workout started here or picked up from the phone: the session starts now (the prepared
    /// one, after a countdown), as the type the phone planned (a run is a run in Apple Health),
    /// else as the type HealthKit opened the app with, else strength training. A session already
    /// running keeps its type.
    func start(workoutId wid: String? = nil, type: String? = nil, opened: HKWorkoutActivityType? = nil) {
        wanted = true
        // Ask once for the two readiness types added after Apple Health was switched on.
        if enabled && !UserDefaults.standard.bool(forKey: "askedSleep") {
            UserDefaults.standard.set(true, forKey: "askedSleep")
            requestAuthorization { _ in }
        }
        if let wid = wid { workoutId = wid }
        // Already running (opened by the phone before its workout arrived): only the id to add.
        if session != nil && !prepared { tag(); return }
        guard session != nil || make(type: type, opened: opened), let s = session, let b = builder else {
            trace("no session started (workout \(wid ?? workoutId ?? "-"))")
            return
        }
        prepared = false
        let now = Date()
        s.startActivity(with: now)
        b.beginCollection(withStart: now) { _, _ in }
        tagged = nil
        tag()
        startQuery(from: now)
        running = true
        trace("session started: activityType \(s.workoutConfiguration.activityType.rawValue) workout \(workoutId ?? "-")")
    }

    /// A new session of the planned type and its builder, when Apple Health is on.
    private func make(type: String?, opened: HKWorkoutActivityType?) -> Bool {
        // Privacy: never a session while Apple Health is off on this watch.
        guard enabled else {
            trace("disabled: Apple Health is off on this watch (workout auth \(workoutAuthorization))")
            return false
        }
        guard HKHealthStore.isHealthDataAvailable() else {
            trace("HealthKit unavailable")
            return false
        }
        let config = HKWorkoutConfiguration()
        config.activityType = type.flatMap { WorkoutManager.activityTypes[$0] } ?? opened ?? .traditionalStrengthTraining
        config.locationType = .indoor
        do {
            let s = try HKWorkoutSession(healthStore: store, configuration: config)
            let b = s.associatedWorkoutBuilder()
            b.dataSource = HKLiveWorkoutDataSource(healthStore: store, workoutConfiguration: config)
            s.delegate = self
            b.delegate = self
            session = s
            builder = b
            samples = []
            heartRate = nil
            calories = nil
            paused = false
            return true
        } catch {
            session = nil
            builder = nil
            trace("session init failed: \(WorkoutManager.describe(error))")
            return false
        }
    }

    /// Rested for a workout nobody finishes (SensorPlan): the session pauses, which lets the
    /// heart-rate sensor go back to its everyday rate. Nothing is lost: the builder keeps what it
    /// measured, and the workout is still saved when it ends. `resume()` picks it up again.
    private(set) var paused = false

    func pause() {
        guard let s = session, !paused, s.state == .running else { return }
        paused = true
        s.pause()
        motion.stop()
    }

    func resume() {
        guard paused else { return }
        paused = false
        session?.resume()
    }

    /// The app was killed (or crashed) with a workout session running: watchOS kept the session and
    /// hands it back here, with everything it measured. Taken up as if never gone; a session this
    /// launch started meanwhile is dropped (one workout in Apple Health, not two).
    func recover(workoutId wid: String?) {
        guard HKHealthStore.isHealthDataAvailable() else { return }
        store.recoverActiveWorkoutSession { recovered, _ in
            DispatchQueue.main.async {
                guard let s = recovered else { return }
                if let other = self.session, other !== s {
                    // Discarded before it ends, or the discard saves it (see end).
                    self.builder?.discardWorkout()
                    other.end()
                }
                let b = s.associatedWorkoutBuilder()
                b.dataSource = HKLiveWorkoutDataSource(healthStore: self.store, workoutConfiguration: s.workoutConfiguration)
                s.delegate = self
                b.delegate = self
                self.session = s
                self.builder = b
                self.paused = s.state == .paused
                self.wanted = true
                if let wid = wid { self.workoutId = wid }
                self.tagged = nil
                self.tag()
                if let q = self.query { self.store.stop(q) }
                self.startQuery(from: s.startDate ?? Date())
                self.running = true
            }
        }
    }

    /// Takes out of Apple Health the workouts this app saved under these sync ids (workouts deleted
    /// on the phone), with the calories saved along with them. Heart-rate readings are the watch's
    /// sensors' own and stay, as with Apple's Workout app. `done` gets the ids that are settled:
    /// removed, or with no copy of this app's to remove. Nothing settled when Health could not be
    /// read or the delete was refused: the next snapshot tries again.
    /// `keepTrying`: ids of workouts that ran here just now, whose copy may still be on its way
    /// into Health (a workout deleted on the phone while the watch was still saving it): not
    /// settled while no copy is found, so the next snapshot looks again.
    func deleteWorkouts(syncIds ids: [String], keepTrying: Set<String> = [], done: @escaping ([String]) -> Void) {
        guard HKHealthStore.isHealthDataAvailable(), !ids.isEmpty else { done([]); return }
        let predicate = HKQuery.predicateForObjects(withMetadataKey: HKMetadataKeySyncIdentifier, allowedValues: ids)
        let q = HKSampleQuery(sampleType: HKObjectType.workoutType(), predicate: predicate, limit: HKObjectQueryNoLimit, sortDescriptors: nil) { [weak self] _, found, error in
            guard let self = self else { return }
            if error != nil { DispatchQueue.main.async { done([]) }; return }
            let me = Bundle.main.bundleIdentifier ?? ""
            let mine = (found as? [HKWorkout] ?? []).filter { $0.sourceRevision.source.bundleIdentifier == me }
            let held = Set(mine.compactMap { $0.metadata?[HKMetadataKeySyncIdentifier] as? String })
            // Settled without a delete: no copy of this app's, and not one that may still come.
            let nothing = ids.filter { !held.contains($0) && !keepTrying.contains($0) }
            if mine.isEmpty { DispatchQueue.main.async { done(nothing) }; return }
            let group = DispatchGroup()
            if let kcal = HKObjectType.quantityType(forIdentifier: .activeEnergyBurned) {
                for w in mine {
                    group.enter()
                    self.store.deleteObjects(of: kcal, predicate: HKQuery.predicateForObjects(from: w)) { _, _, _ in group.leave() }
                }
            }
            group.notify(queue: .global()) {
                self.store.delete(mine) { ok, _ in
                    DispatchQueue.main.async { done(ok ? nothing + Array(held) : nothing) }
                }
            }
        }
        store.execute(q)
    }

    private func startQuery(from start: Date) {
        guard let type = HKQuantityType.quantityType(forIdentifier: .heartRate) else { return }
        let predicate = HKQuery.predicateForSamples(withStart: start, end: nil, options: .strictStartDate)
        let handler: (HKAnchoredObjectQuery, [HKSample]?, [HKDeletedObject]?, HKQueryAnchor?, Error?) -> Void = { [weak self] _, added, _, _, _ in
            guard let self = self else { return }
            let readings = (added as? [HKQuantitySample] ?? []).map { ($0.endDate, $0.quantity.doubleValue(for: self.bpm)) }
            guard !readings.isEmpty else { return }
            DispatchQueue.main.async { self.add(readings) }
        }
        let q = HKAnchoredObjectQuery(type: type, predicate: predicate, anchor: nil, limit: HKObjectQueryNoLimit, resultsHandler: handler)
        q.updateHandler = handler
        query = q
        store.execute(q)
    }

    /// When the badge last changed: it follows the readings at most every few seconds (a redraw of
    /// the page each time costs battery), sooner when the number really moves.
    private var shownAt = Date.distantPast

    private func add(_ readings: [(Date, Double)]) {
        // Kept in time order by inserting each reading where it belongs: a duplicate (the same reading
        // from the query and from the builder) can then only be the neighbour on either side, instead
        // of a scan of the whole workout's readings and a full sort for every new one.
        for r in readings {
            var lo = 0, hi = samples.count
            while lo < hi { let mid = (lo + hi) / 2; if samples[mid].0 < r.0 { lo = mid + 1 } else { hi = mid } }
            if lo < samples.count && abs(samples[lo].0.timeIntervalSince(r.0)) < 0.5 { continue }
            if lo > 0 && abs(samples[lo - 1].0.timeIntervalSince(r.0)) < 0.5 { continue }
            samples.insert(r, at: lo)
        }
        guard let last = samples.last?.1 else { return }
        let now = Date()
        if heartRate == nil || abs((heartRate ?? 0) - last) >= 5 || now.timeIntervalSince(shownAt) >= 4 {
            if heartRate != last { heartRate = last }
            shownAt = now
        }
    }

    /// The whole session's heart rate and calories, for the summary.
    struct Totals {
        var hrAvg: Double?
        var hrMax: Double?
        var calories: Double?
    }

    /// The workout ended: saved to Apple Health, or dropped when `save` is false. `totals` gets the
    /// session's heart rate and calories (nothing when no session ran). `at`: when it really ended
    /// (a workout left running ends at its last set, not when the watch noticed), else now.
    func end(save: Bool, at: Date? = nil, totals: ((Totals) -> Void)? = nil) {
        wanted = false
        motion.stop()
        let wid = workoutId
        workoutId = nil
        prepared = false
        if let q = query { store.stop(q); query = nil }
        let endAt = at ?? Date()
        let all = samples.filter { $0.0 <= endAt }.map { $0.1 }
        let hr = Totals(hrAvg: all.isEmpty ? nil : (all.reduce(0, +) / Double(all.count)).rounded(), hrMax: all.max()?.rounded(), calories: nil)
        // A saved workout's whole heart rate goes to the phone and the server (MotionRecorder),
        // with the last 35 days' resting heart rate and HRV for the readiness in the report.
        if save {
            let readings = samples.filter { $0.0 <= endAt }
            daily { days in MotionRecorder.sendHeartRate(readings, wid: wid, daily: days) }
        }
        guard let s = session, let b = builder else {
            if let totals = totals { DispatchQueue.main.async { totals(Totals()) } }
            return
        }
        session = nil
        builder = nil
        paused = false
        if !save {
            // Dropped while the builder still collects: discarded first, the session ended after,
            // and no endCollection. With the session and the collection ended first, HealthKit can
            // take the discard for a finish (its builder has only "finish" left from there), and a
            // discarded workout still turned up in Apple Health (TestFlight 1.4.4, #776).
            b.discardWorkout()
            s.end()
            if let totals = totals { DispatchQueue.main.async { totals(hr) } }
            settle()
            return
        }
        s.end()
        // Never before the session's own start (a workout picked up from the phone after its last set).
        b.endCollection(withEnd: max(endAt, b.startDate ?? endAt)) { _, _ in
            var out = hr
            if let kcalType = HKQuantityType.quantityType(forIdentifier: .activeEnergyBurned),
               let kcal = b.statistics(for: kcalType)?.sumQuantity()?.doubleValue(for: .kilocalorie()), kcal > 0 {
                out.calories = kcal.rounded()
            }
            if let totals = totals { DispatchQueue.main.async { totals(out) } }
            b.finishWorkout { _, _ in }
        }
        settle()
    }

    /// The badge after a session ended, unless a new one started meanwhile (a workout that
    /// follows straight on the one discarded).
    private func settle() {
        DispatchQueue.main.async {
            guard self.session == nil else { return }
            self.running = false
            self.heartRate = nil
        }
    }

    /* ---------- delegates ---------- */

    func workoutSession(_ workoutSession: HKWorkoutSession, didChangeTo toState: HKWorkoutSessionState, from fromState: HKWorkoutSessionState, date: Date) {}

    func workoutSession(_ workoutSession: HKWorkoutSession, didFailWithError error: Error) {
        DispatchQueue.main.async {
            self.running = false
            self.trace("session failed: \(WorkoutManager.describe(error))")
        }
    }

    func workoutBuilderDidCollectEvent(_ workoutBuilder: HKLiveWorkoutBuilder) {}

    /// Active calories so far, for the workout screen when it shows them (at most every 10 s).
    @Published private(set) var calories: Double? { didSet { if let c = calories, c != oldValue { onCalories?(c) } } }
    /// Each new reading, for the phone's workout screen.
    var onCalories: ((Double) -> Void)?
    private var caloriesAt = Date.distantPast

    func workoutBuilder(_ workoutBuilder: HKLiveWorkoutBuilder, didCollectDataOf collectedTypes: Set<HKSampleType>) {
        if let kcalType = HKQuantityType.quantityType(forIdentifier: .activeEnergyBurned), collectedTypes.contains(kcalType),
           let kcal = workoutBuilder.statistics(for: kcalType)?.sumQuantity()?.doubleValue(for: .kilocalorie()) {
            DispatchQueue.main.async {
                let now = Date()
                guard now.timeIntervalSince(self.caloriesAt) >= 10 || self.calories == nil else { return }
                self.caloriesAt = now
                let rounded = kcal.rounded()
                if self.calories != rounded { self.calories = rounded }
            }
        }
        guard let hrType = HKQuantityType.quantityType(forIdentifier: .heartRate),
              collectedTypes.contains(hrType),
              let stats = workoutBuilder.statistics(for: hrType),
              let value = stats.mostRecentQuantity()?.doubleValue(for: bpm) else { return }
        let at = stats.mostRecentQuantityDateInterval()?.end ?? Date()
        DispatchQueue.main.async { self.add([(at, value)]) }
    }
}
