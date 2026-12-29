import AudioToolbox
import HexplateCore
import SwiftUI
import UserNotifications

// MARK: - The live session in the document (`S.active`)

extension AppModel {
    typealias Object = [String: JSONValue]

    var active: Object? { root["active"]?.object }
    var activeEntries: [Object] { (active?["entries"]?.arrayValue ?? []).compactMap(\.object) }

    func startWorkout(routineIds: [String]) {
        guard active == nil else { return }
        let bw = history?.weighIns.last?.weight
        let sessionId = RoutineOps.newId(now: now)
        let tolerance = AutoRegulation.deficitStallTolerance(root, today: today)
        let session = Session.begin(root, routineIds: routineIds, bodyweight: bw, id: sessionId, now: now, day: today, catalog: catalog, extraStallTolerance: tolerance)
        change { $0["active"] = .object(session) }
        WatchBridge.shared.send()
        WatchBridge.shared.openOnWatch(workoutId: sessionId)
    }

    func startAdaptedWorkout(plan: SessionGenerator.AdaptedPlan) {
        guard active == nil else { return }
        let bw = history?.weighIns.last?.weight
        let sessionId = RoutineOps.newId(now: now)
        let session = SessionGenerator.beginAdapted(root, plan: plan, bodyweight: bw, id: sessionId, now: now, day: today, catalog: catalog)
        change { $0["active"] = .object(session) }
        WatchBridge.shared.send()
        WatchBridge.shared.openOnWatch(workoutId: sessionId)
    }

    /// "Repeat today": a saved workout's exercises as a new freestyle session, each seeded from
    /// what that workout logged. The saved record stays as it is.
    // ponytail: no toast for exercises left out because they were deleted.
    func repeatWorkout(_ w: Object) -> Bool {
        guard active == nil else { errorMessage = String(localized: "Finish the current workout first."); return false }
        let c = catalog
        let entries = SessionCopy.repeatEntries(root, w, catalog: c) { c[$0] != nil }.entries
        guard !entries.isEmpty else { errorMessage = String(localized: "Nothing to repeat. Its exercises no longer exist."); return false }
        let name = w["name"]?.stringValue.flatMap { $0.isEmpty ? nil : $0 } ?? "Freestyle"
        let sessionId = RoutineOps.newId(now: now)
        let session: Object = ["id": .string(sessionId), "d": .string(today), "start": .number(now), "routineIds": .array([]),
                               "name": .string(name), "bw": history?.weighIns.last.map { .number($0.weight) } ?? .null, "cur": .number(0), "entries": .array(entries)]
        change { $0["active"] = .object(session) }
        WatchBridge.shared.send()
        WatchBridge.shared.openOnWatch(workoutId: sessionId)
        return true
    }

    /// "Save as routine": the workout's exercise setup as a new routine. Its id.
    func saveAsRoutine(_ w: Object) -> String? {
        let routines = (root["routines"]?.arrayValue ?? []).compactMap(\.object).filter { !RoutineOps.isAIClone($0) && !RoutineOps.isArchived($0) }
        guard let r = SessionCopy.routine(from: w, name: w["name"]?.stringValue, routines: routines, catalog: catalog) else {
            errorMessage = String(localized: "Nothing logged yet"); return nil
        }
        change { s in s["routines"] = .array((s["routines"]?.arrayValue ?? []) + [.object(r)]) }
        return r["id"]?.stringValue
    }

    var isEditingSaved: Bool { WorkoutEdit.isEditing(active) }
    var isBackfill: Bool { Backfill.isBackfill(active) }
    /// No clock and no rest timers: a saved workout open for editing, or one logged after the fact.
    var isPastSession: Bool { isEditingSaved || isBackfill }

    /// Whether what is ticked of this exercise would count as a record, by the finish summary's rule.
    func isRecord(_ entry: Object) -> Bool {
        !isPastSession && !Session.records(["entries": .array([.object(entry)])], in: root, catalog: catalog).isEmpty
    }

    /// Starts logging a workout after the fact.
    func beginBackfill(start: Date, minutes: Int, routineIds: [String], replaceId: String?) {
        guard active == nil else { return }
        let iso = Day.iso(start), at = start.timeIntervalSince1970 * 1000
        let a = Backfill.begin(root, iso: iso, start: at, durationMin: max(1, minutes), routineIds: routineIds,
                               replaceId: replaceId, id: RoutineOps.newId(now: now), catalog: catalog)
        change { $0["active"] = .object(a) }
    }

    /// Opens a saved workout in the workout screen. False when it could not (another session runs).
    func editWorkout(key: String) -> Bool {
        var failure: Error?
        change { s in do { try WorkoutEdit.begin(&s, key: key) } catch { failure = error } }
        if let failure { errorMessage = failure.localizedDescription }
        return failure == nil
    }

    /// Saves the edits over the record; the message when it could not.
    func saveWorkoutEdit() -> String? {
        var failure: Error?
        let (c, t) = (catalog, now)
        change { s in do { try WorkoutEdit.save(&s, now: t, catalog: c) } catch { failure = error } }
        if failure == nil { scheduleFatigueModelRefresh() }
        return failure?.localizedDescription
    }

    func changeActive(_ mutate: (inout Object) -> Void) {
        change { s in
            guard var a = s["active"]?.object else { return }
            mutate(&a)
            s["active"] = .object(a)
        }
    }

    func changeEntry(_ e: Int, _ mutate: (inout Object) -> Void) {
        changeActive { a in
            guard var list = a["entries"]?.arrayValue, list.indices.contains(e), var entry = list[e].object else { return }
            mutate(&entry)
            list[e] = .object(entry)
            a["entries"] = .array(list)
        }
    }

    func changeSets(_ e: Int, _ mutate: (inout [JSONValue]) -> Void) {
        changeEntry(e) { entry in
            var sets = entry["sets"]?.arrayValue ?? []
            mutate(&sets)
            entry["sets"] = .array(sets)
        }
    }

    func addExercise(_ id: String) {
        let (s, c) = (root, catalog)
        changeActive { ActiveEdit.addExercise(&$0, state: s, id: id, catalog: c) }
    }

    /// Saves the session as a workout. Returns it for the summary.
    func finishWorkout() -> Object? {
        guard let a = active else { return nil }
        WatchBridge.shared.cancelPendingWatchOpen(workoutId: a["id"]?.stringValue)
        if isBackfill {
            var filed: Object?
            let (c, day, at) = (catalog, today, now)
            change { s in
                filed = Backfill.finish(&s, now: at, catalog: c)
                if let filed { _ = Schedule.refillAfter(&s, workout: filed, today: day, now: at) }
            }
            if filed != nil { scheduleFatigueModelRefresh() }
            return filed
        }
        let prs = Session.records(a, in: root, catalog: catalog)
        let w = Session.completedWorkout(a, end: Session.sessionEnd(a, now: now), prs: prs, catalog: catalog)
        let (day, at) = (today, now)
        change { s in
            var best = s["exWeights"]?.object ?? [:]
            for e in (w["entries"]?.arrayValue ?? []).compactMap(\.object) {
                guard let id = e["id"]?.stringValue else { continue }
                let top = Session.bestWeight(e, catalog)
                let prev = best[id]?.object?["w"]?.numberValue ?? 0
                let assisted = catalog[id]?.isAssisted ?? false
                if top > 0 && (prev <= 0 || (assisted ? top < prev : top > prev)) { best[id] = .object(["w": .number(top), "d": w["d"] ?? .string(day)]) }
            }
            s["exWeights"] = .object(best)
            s["workouts"] = .array((s["workouts"]?.arrayValue ?? []) + [.object(w)])
            s["active"] = nil
            _ = Schedule.refillAfter(&s, workout: w, today: day, now: at)
        }
        if HealthService.shared.isEnabled(root: root), let start = w["start"]?.numberValue, let end = w["end"]?.numberValue {
            Task { await HealthService.shared.saveWorkout(start: Date(timeIntervalSince1970: start / 1000), end: Date(timeIntervalSince1970: end / 1000)) }
        }
        scheduleFatigueModelRefresh()
        return w
    }

    /// The rest after a set of entry `i`: nil while its superset goes on to a partner, else the
    /// superset's, the exercise's or the profile's rest (0: no rest).
    func restSeconds(after i: Int) -> Double? {
        let entries = activeEntries
        guard entries.indices.contains(i) else { return nil }
        let entry = entries[i], target = entry["target"]?.object ?? [:]
        let sg = entry["sg"]?.stringValue.flatMap { $0.isEmpty ? nil : $0 }
        if let sg, entries.indices.contains(where: { $0 > i && entries[$0]["sg"]?.stringValue == sg }) { return nil }
        return (sg != nil ? target["sgRest"]?.numberValue : nil) ?? ActiveEdit.exerciseRest(target) ?? defaultRest
    }

    /// The rest a ticked set starts: the set's own (its menu) or the exercise's; nil going on to a
    /// superset partner, or in a past session.
    func restAfter(entry e: Int, set i: Int) -> Double? {
        guard !isPastSession, let exerciseRest = restSeconds(after: e) else { return nil }
        let sets = activeEntries[e]["sets"]?.arrayValue ?? []
        // Between warm-ups, Settings → Rest between warm-ups (absent: like the work sets, 0: no
        // timer); the last warm-up still gets the full rest before the first work set.
        // (supersetFlow.js warmupRestSecFor: the exercise's own choice first).
        if sets.indices.contains(i), Session.isWarmup(sets[i]),
           let next = sets[(i + 1)...].first(where: { $0.object?["done"] != .bool(true) }), Session.isWarmup(next) {
            let target = activeEntries[e]["target"]?.object ?? [:]
            if target["warmupRestOff"] == .bool(true) { return 0 }
            if let own = target["warmupRestSec"]?.numberValue, own > 0 { return own }
            if let all = root["warmupRestSec"]?.numberValue, all.isFinite { return all.rounded() }
        }
        return (sets.indices.contains(i) ? SetEdit.ownRest(sets[SetEdit.span(sets, i).start]) : nil) ?? exerciseRest
    }

    /// The profile's rest between sets (Settings → Rest timer).
    var defaultRest: Double { ActiveEdit.defaultRest(root) }

    /// `"stop"`, `"rir"`, or `"rpe"` when sets record how hard they were, else `nil`.
    var effortKind: String? {
        EffortStop.effectiveMode(root)
    }

    func discardWorkout() {
        // Named to the watch (the snapshot's "discarded"), so it ends without a summary
        // or the how-hard question.
        if let id = active?["id"]?.stringValue {
            WatchBridge.shared.cancelPendingWatchOpen(workoutId: id)
            let d = UserDefaults.standard
            d.set(Array(((d.stringArray(forKey: "watchDiscarded") ?? []) + [id]).suffix(10)), forKey: "watchDiscarded")
        }
        change { $0["active"] = nil }
    }
}

// MARK: - Rest and hold timer

@Observable @MainActor
final class RestTimer {
    enum Kind { case rest, hold }
    private(set) var end: Date?
    private(set) var total: Double = 0
    private(set) var kind = Kind.rest
    /// A hold past its target that keeps timing (Settings → Keep timing after target) until Done.
    private(set) var overtime = false
    var flashing = false
    private var task: Task<Void, Never>?
    private var cues: Task<Void, Never>?
    private var onEnd: ((Double) -> Void)?
    private var keepsTiming = false

    /// The longest a hold keeps timing past its target (Timed sets continue up to 15 extra minutes).
    static let overtimeCap: Double = 900

    /// `onEnd` gets the seconds actually held: the target, or more with `keepTiming`.
    func start(_ seconds: Double, kind: Kind = .rest, alerts: Alerts, keepTiming: Bool = false, onEnd: ((Double) -> Void)? = nil) {
        stop()
        total = seconds
        self.kind = kind
        self.onEnd = onEnd
        keepsTiming = kind == .hold && keepTiming
        let end = Date.now.addingTimeInterval(seconds)
        self.end = end
        schedule(at: end, alerts: alerts)
    }

    func add(_ seconds: Double, alerts: Alerts) {
        guard let end else { return }
        let next = max(Date.now, end.addingTimeInterval(seconds))
        total = max(1, total + seconds)
        self.end = next
        schedule(at: next, alerts: alerts)
    }

    func stop() {
        task?.cancel()
        cues?.cancel()
        task = nil
        cues = nil
        end = nil
        onEnd = nil
        overtime = false
        UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: ["rest"])
    }

    /// Done on a hold that kept timing: logs what was held.
    func finishHold() {
        guard kind == .hold, let end else { return }
        let held = min(total + Self.overtimeCap, total + max(0, Date.now.timeIntervalSince(end)))
        let done = onEnd
        stop()
        done?(held.rounded())
    }

    /// What a rest or hold does when it ends, read from the profile (Settings → Timer alerts).
    struct Alerts {
        var sound = true, kind = "chime", onSilent = false, vibrate = true, flash = false, speak = false, rate = 1.0

        init(_ s: [String: JSONValue]) {
            sound = s["sound"] != .bool(false)
            kind = s["classicChime"] == .bool(true) ? "classic" : RestTone.normalised(s["restSound"]?.stringValue)
            onSilent = s["soundOnSilent"] == .bool(true)
            vibrate = s["vibrate"] != .bool(false)
            flash = s["timerFlash"] == .bool(true)
            speak = s["spokenCues"] == .bool(true)
            rate = AlertAudio.rate(s)
        }
    }

    private func schedule(at end: Date, alerts: Alerts) {
        task?.cancel()
        cues?.cancel()
        let kind = kind
        // The app may be in the background when the rest ends: a local notification covers that.
        Task {
            let center = UNUserNotificationCenter.current()
            guard (try? await center.requestAuthorization(options: [.alert, .sound])) == true else { return }
            let content = UNMutableNotificationContent()
            content.title = kind == .rest ? String(localized: "Rest is over") : String(localized: "Time")
            content.body = kind == .rest ? String(localized: "Next set.") : String(localized: "Hold done.")
            if alerts.sound {
                content.sound = RestTone.soundFile(alerts.kind) != nil ? UNNotificationSound(named: UNNotificationSoundName(RestTone.soundName(alerts.kind))) : .default
            }
            let wait = end.timeIntervalSinceNow
            guard wait > 1 else { return }
            try? await center.add(UNNotificationRequest(identifier: "rest", content: content, trigger: UNTimeIntervalNotificationTrigger(timeInterval: wait, repeats: false)))
        }
        // Spoken cues: "10 seconds" before a rest of 20 s or more ends, and
        // 3, 2, 1 at the end of a hold.
        if alerts.speak {
            let marks: [(Double, String)] = kind == .rest
                ? (total >= 20 ? [(10, String(localized: "10 seconds"))] : [])
                : (total >= 5 ? [(3, "3"), (2, "2"), (1, "1")] : [])
            cues = Task {
                for (before, text) in marks {
                    try? await Task.sleep(for: .seconds(max(0, end.timeIntervalSinceNow - before)))
                    guard !Task.isCancelled else { return }
                    AlertAudio.say(text, rate: alerts.rate, onSilent: alerts.onSilent, flush: kind == .hold)
                }
            }
        }
        task = Task { [weak self] in
            try? await Task.sleep(for: .seconds(max(0, end.timeIntervalSinceNow)))
            guard !Task.isCancelled, let self else { return }
            if alerts.vibrate { AlertAudio.buzz() }
            if alerts.sound { AlertAudio.tone(alerts.kind, onSilent: alerts.onSilent) }
            if alerts.speak && kind == .rest { AlertAudio.say(String(localized: "Rest is over"), rate: alerts.rate, onSilent: alerts.onSilent) }
            if alerts.flash {
                withAnimation(.easeOut(duration: 0.15)) { self.flashing = true }
                try? await Task.sleep(for: .milliseconds(350))
                withAnimation(.easeIn(duration: 0.3)) { self.flashing = false }
            }
            if self.kind == .hold && self.keepsTiming {
                // Past the target: the bar counts on until Done, at most 15 minutes more.
                self.overtime = true
                try? await Task.sleep(for: .seconds(Self.overtimeCap))
                guard !Task.isCancelled else { return }
                self.finishHold()
                return
            }
            let done = self.onEnd
            self.onEnd = nil
            if self.kind == .hold { self.end = nil }
            done?(self.total)
        }
    }
}

// MARK: - The workout screen

struct WorkoutView: View {
    @Environment(AppModel.self) private var model
    @Environment(RestTimer.self) private var timer
    @Environment(\.dismiss) private var dismiss
    @State private var confirmFinish = false
    @State private var confirmDiscard = false
    /// Discard was chosen in the first question; the second opens once that one has closed.
    @State private var wantsDiscard = false
    @State private var picking = false
    @State private var summary: Summary?
    @State private var noteFor: Int?
    @State private var setNoteFor: EntryAction?
    @State private var editingSessionNote = false
    @State private var renaming = false
    @State private var editError: String?
    @State private var confirmDropEdits = false
    @State private var noteText = ""
    @State private var removeFor: Int?
    @State private var swapFor: EntryAction?
    @State private var detailFor: EntryAction?
    @State private var recordVideoFor: EntryAction?
    @State private var playVideoFor: EntryAction?
    @State private var pendingSwap: (index: Int, entry: AppModel.Object)?
    /// The exercise card open over the list (its entry index), if any.
    @State private var path: [Int] = []

    @State private var skippedWeighIn = false

    /// Settings → Weigh in before workouts: asked once at the top until a set is done.
    private var asksWeight: Bool {
        guard !skippedWeighIn, !model.isPastSession, !model.isBackfill, model.root["weighIn"] != .bool(false), Modules.isOn(model.root, "body") else { return false }
        if model.activeEntries.contains(where: { ($0["sets"]?.arrayValue ?? []).contains(where: Session.hasCompletedWork) }) { return false }
        return !BodyData.weights(model.root).contains { $0.day == model.today }
    }

    var body: some View {
        NavigationStack(path: $path) {
            List {
                if model.isBackfill {
                    Section {
                        Text("Logging a past workout, so no rest timers.")
                            .font(.subheadline)
                            .foregroundStyle(Theme.Ink.secondary)
                    }
                    .bentoRowSurface()
                }
                if asksWeight {
                    Section {
                        WeighInRow { w in
                            if let w {
                                model.logWeight(w, on: model.today)
                                model.changeActive { $0["bw"] = .number(w) }
                            }
                            skippedWeighIn = true
                        }
                    } header: {
                        Text("Weigh in").editorialHeader()
                    }
                    .bentoRowSurface()
                }
                Section {
                    WorkoutHeader()
                }
                .bentoFlushSection()
                Section {
                    ForEach(Array(model.activeEntries.enumerated()), id: \.offset) { i, entry in
                        WorkoutEntryRow(index: i, entry: entry, open: { path.append(i) }) { act($0) }
                    }
                }
                .bentoRowSurface()
                Section {
                    Button("Add exercise", systemImage: "plus") { picking = true }
                    Button { noteText = model.active?["note"]?.stringValue ?? ""; editingSessionNote = true } label: {
                        Label(model.active?["note"]?.stringValue ?? String(localized: "Add session note"), systemImage: "note.text")
                            .foregroundStyle(model.active?["note"] == nil ? AnyShapeStyle(.tint) : AnyShapeStyle(Theme.Ink.primary))
                    }
                }
                .bentoRowSurface()
            }
            .bentoListCanvas()
            .safeAreaBar(edge: .top) { WorkoutBanner() }
            // The second question hangs on the list, not next to the first one: two alerts on
            // one view share a presenter, and the second then ignored taps.
            .alert("Really discard this workout?", isPresented: $confirmDiscard) {
                Button("Discard", role: .destructive) {
                    timer.stop()
                    model.discardWorkout()
                    dismiss()
                }
                Button("Keep", role: .cancel) {}
            } message: {
                Text("Nothing from this session is saved. This cannot be undone.")
            }
            .keyboardDismissal()
            .navigationTitle(model.active?["name"]?.stringValue ?? String(localized: "Workout"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Minimise", systemImage: "chevron.down") { dismiss() }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Menu("More", systemImage: "ellipsis") { sessionMenu }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button(model.isEditingSaved ? "Save" : "Finish") {
                        if model.isEditingSaved {
                            if let message = model.saveWorkoutEdit() { editError = message } else { dismiss() }
                        } else { confirmFinish = true }
                    }
                    .buttonStyle(.glassProminent)
                    .foregroundStyle(Theme.ink)
                }
            }
            // The watch's next set lives on the exercise card; the list keeps the rest timer.
            .safeAreaInset(edge: .bottom) { if timer.end != nil { RestBar() } }
            .overlay { if timer.flashing { Color.white.opacity(0.85).ignoresSafeArea().allowsHitTesting(false) } }
            .navigationDestination(for: Int.self) { ExerciseCards(start: $0) { act($0) } }
            // Finish asks whether to keep the session: a practice run can be thrown away.
            // Alerts, not a dialog: a dialog on the toolbar opens as a popover, and a second question
            // shown as it closes stopped taking taps in the simulator.
            .onChange(of: confirmFinish) {
                if !confirmFinish && wantsDiscard { wantsDiscard = false; confirmDiscard = true }
            }
            .alert("Save this workout?", isPresented: $confirmFinish) {
                Button("Save workout") {
                    timer.stop()
                    let activeSnapshot = model.active
                    let routineDiff = activeSnapshot.flatMap {
                        RoutineOps.diffActiveRoutine(model.root, active: $0, catalog: model.catalog)
                    }
                    if let saved = model.finishWorkout() {
                        summary = Summary(saved, diff: routineDiff, active: activeSnapshot)
                    }
                }
                Button("Discard workout", role: .destructive) {
                    // The second question opens once this one has closed.
                    wantsDiscard = true
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text(unfinished == 0 ? String(localized: "Every set is done.")
                     : tr(unfinished == 1 ? "{0} planned set is not done and will be left out." : "{0} planned sets are not done and will be left out.", unfinished))
            }
            .sheet(isPresented: $picking) { ExercisePicker { model.addExercise($0) } }
        }
        // Asked from the list or from an exercise card: on the stack, so either page can show them.
            .sheet(isPresented: present($noteFor)) {
                if let i = noteFor, let e = entry(i) { ExerciseNoteSheet(index: i, entry: e) }
            }
            .alert("Could not save", isPresented: Binding(get: { editError != nil }, set: { if !$0 { editError = nil } }), presenting: editError) { _ in
                Button("OK", role: .cancel) {}
            } message: { Text($0) }
            .alert("Discard your changes?", isPresented: $confirmDropEdits) {
                Button("Discard changes", role: .destructive) {
                    model.change { WorkoutEdit.discard(&$0) }
                    dismiss()
                }
                Button("Keep editing", role: .cancel) {}
            } message: {
                Text("The saved workout stays as it was.")
            }
            .alert("Session note", isPresented: $editingSessionNote) {
                TextField("How did it go?", text: $noteText)
                Button("Save") { let t = noteText; model.changeActive { ActiveEdit.setNote(&$0, t) } }
                Button("Cancel", role: .cancel) {}
            }
            .alert("Rename workout", isPresented: $renaming) {
                TextField("Workout title", text: $noteText)
                Button("Save") { let t = noteText; model.changeActive { ActiveEdit.rename(&$0, t) } }
                Button("Cancel", role: .cancel) {}
            }
            .alert("Set note", isPresented: Binding(get: { setNoteFor != nil }, set: { if !$0 { setNoteFor = nil } }), presenting: setNoteFor) { action in
                TextField("A word about this set", text: $noteText)
                Button("Save") {
                    if case .setNote(let e, let i) = action { model.changeSets(e) { $0 = SetEdit.setNote($0, i, noteText) } }
                }
                Button("Cancel", role: .cancel) {}
            }
            .alert("Remove \(removeFor.flatMap(entry).map(name) ?? String(localized: "exercise"))?", isPresented: present($removeFor), presenting: removeFor) { i in
                Button("Remove", role: .destructive) { model.changeActive { ActiveEdit.remove(&$0, i) } }
                Button("Cancel", role: .cancel) {}
            } message: { i in
                Text(entry(i).map(ActiveEdit.hasLoggedSet) == true ? "The sets you logged for this exercise in this session will be lost." : "This removes the exercise from your current session.")
            }
            .confirmationDialog("Swap exercise?", isPresented: Binding(get: { pendingSwap != nil }, set: { if !$0 { pendingSwap = nil } }), titleVisibility: .visible) {
                if let p = pendingSwap {
                    let current = entry(p.index)
                    let inSuperset = current?["sg"]?.stringValue.map { !$0.isEmpty } ?? false
                    let compat = current.map {
                        ActiveEdit.moveSwapCompatibility(current: $0, replacement: p.entry, state: model.root, catalog: model.catalog)
                    } ?? .incompatibleMode
                    if compat == .compatible {
                        Button("Move logged sets to new exercise") { commitSwap(keepGroup: false, moveLoggedSets: true) }
                    }
                    if inSuperset {
                        Button("Keep in the superset") { commitSwap(keepGroup: true) }
                        Button("Put after the superset") { commitSwap(keepGroup: false) }
                    } else {
                        Button("Keep logged sets & add after") { commitSwap(keepGroup: false) }
                    }
                }
                Button("Cancel", role: .cancel) { pendingSwap = nil }
            } message: {
                if let p = pendingSwap, let current = entry(p.index),
                   ActiveEdit.moveSwapCompatibility(current: current, replacement: p.entry, state: model.root, catalog: model.catalog) == .compatible {
                    Text("You can move already logged sets to the new exercise, or keep them on the original and add the replacement after.")
                } else {
                    Text("Logged sets stay with the original exercise because the load type differs. The replacement will be inserted afterward.")
                }
            }
            .sheet(item: $swapFor) { action in
                if case .swap(let i) = action { ExercisePicker(title: "Swap exercise") { swap(i, to: $0) } }
            }
            .sheet(item: $detailFor) { action in
                if case .detail(let id) = action {
                    NavigationStack {
                        ExerciseDetailView(id: id)
                            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { detailFor = nil } } }
                    }
                }
            }
            .fullScreenCover(item: $recordVideoFor) { action in
                if case .recordVideo(let e, let i) = action, let ent = entry(e) {
                    FormVideoRecorderSheet(exerciseName: name(ent)) { ref in
                        model.changeSets(e) { sets in
                            guard sets.indices.contains(i), var row = sets[i].object else { return }
                            if let old = FormVideos.ofSet(sets[i]), old.id != ref.id {
                                FormVideoStore.delete(old)
                            }
                            FormVideos.setVideo(&row, ref)
                            sets[i] = .object(row)
                        }
                    }
                }
            }
            .fullScreenCover(item: $playVideoFor) { action in
                if case .playVideo(let e, let i) = action,
                   let ent = entry(e),
                   let rawSet = ent["sets"]?.arrayValue?[safe: i],
                   let ref = FormVideos.ofSet(rawSet) {
                    let exId = ent["id"]?.stringValue ?? ""
                    let storedUnit = model.settings.unit
                    let displayUnit = Session.exerciseUnit(model.root, exId)
                    let target = ent["target"]?.object ?? [:]
                    let mode = RoutineOps.mode(target.merging(["id": .string(exId)]) { a, _ in a }, catalog: model.catalog)
                    let setLabel = SetRow.describe(rawSet.object ?? [:], mode: mode, storedUnit: storedUnit, displayUnit: displayUnit)
                    let rawVelReps: [Double] = {
                        guard !Session.isWarmup(rawSet),
                              let arr = rawSet.object?["vel"]?.object?["reps"]?.arrayValue else { return [] }
                        return arr.compactMap(\.numberValue)
                    }()
                    let hud = FormVideoHUD(
                        exerciseName: name(ent),
                        setLabel: setLabel,
                        rir: rawSet.object?["rir"]?.numberValue,
                        rpe: rawSet.object?["rpe"]?.numberValue,
                        velocityLoss: Session.isWarmup(rawSet) ? nil : rawSet.object?["vel"]?.object?["loss"]?.numberValue,
                        repSpeeds: rawVelReps,
                        date: model.active?["d"]?.stringValue
                    )
                    FormVideoPlayerSheet(ref: ref, hud: hud) {
                        model.changeSets(e) { sets in
                            guard sets.indices.contains(i), var row = sets[i].object else { return }
                            FormVideos.setVideo(&row, nil)
                            sets[i] = .object(row)
                        }
                    }
                }
            }
            .sheet(item: Binding(get: { summary }, set: { if $0 == nil { summary = nil; dismiss() } })) { FinishSummary(summary: $0) }
            // A removed exercise takes its card with it.
            .onChange(of: model.activeEntries.count) { _, n in path.removeAll { $0 >= n } }
    }

    private var unfinished: Int {
        model.activeEntries.flatMap { $0["sets"]?.arrayValue ?? [] }.filter { !Session.hasCompletedWork($0) && !Session.isWarmup($0) }.count
    }

    /// The workout's own ⋯: the rest and sound used now, what to add,
    /// the note and name, progression, and throwing the session away.
    @ViewBuilder private var sessionMenu: some View {
        let a = model.active ?? [:]
        let inSession = Set((a["routineIds"]?.arrayValue ?? []).compactMap(\.stringValue).map { Schedule.canonical(model.root, $0) })
        let routines = (model.root["routines"]?.arrayValue ?? []).compactMap(\.object)
        let addableRoutines = routines.filter { !RoutineOps.isAIClone($0) && !RoutineOps.isArchived($0) }
        Section("Workout settings") {
            Picker(selection: Binding(get: { model.defaultRest }, set: { model.set("restSec", .number($0)) })) {
                Text("No timer").tag(0.0)
                ForEach([30.0, 45, 60, 90, 120, 150, 180, 240, 300], id: \.self) { Text(Format.seconds($0)).tag($0) }
            } label: { Label("Rest timer", systemImage: "timer") }
            .pickerStyle(.menu)
            Toggle("Sound", systemImage: "speaker.wave.2", isOn: Binding(get: { model.root["sound"] != .bool(false) }, set: { model.set("sound", .bool($0)) }))
        }
        Section {
            Button("Add exercise", systemImage: "plus.circle") { picking = true }
            if model.isBackfill && !model.activeEntries.isEmpty {
                Button("Mark all sets done", systemImage: "checkmark.circle") {
                    model.changeActive { $0["entries"] = .array(Backfill.markAllDone($0["entries"]?.arrayValue ?? [])) }
                }
            }
            Button(a["note"] == nil ? "Add session note" : "Edit session note", systemImage: "note.text") {
                noteText = a["note"]?.stringValue ?? ""; editingSessionNote = true
            }
            if !model.isEditingSaved { Menu("Add routine", systemImage: "list.clipboard") {
                ForEach(addableRoutines.indices, id: \.self) { i in
                    let r = addableRoutines[i], id = r["id"]?.stringValue ?? ""
                    let empty = (r["ex"]?.arrayValue ?? []).isEmpty
                    Button(r["name"]?.stringValue ?? String(localized: "Routine")) {
                        let tol = AutoRegulation.deficitStallTolerance(model.root, today: model.today)
                        model.changeActive { ActiveEdit.addRoutine(&$0, model.root, r, catalog: model.catalog, extraStallTolerance: tol) }
                    }
                        .disabled(inSession.contains(Schedule.canonical(model.root, id)) || empty)
                }
            } }
            Button("Rename workout", systemImage: "pencil") { noteText = a["name"]?.stringValue ?? ""; renaming = true }
            Toggle("Don’t count for progression", systemImage: "chart.line.downtrend.xyaxis", isOn: Binding(
                get: { a["noProg"] == .bool(true) },
                set: { on in
                    let out = Set(routines.filter { $0["excludeFromProgression"] == .bool(true) }.compactMap { $0["id"]?.stringValue })
                    model.changeActive { ActiveEdit.setSessionNoProg(&$0, on) { out.contains($0["rid"]?.stringValue ?? "") } }
                }))
        }
        Section {
            if model.isEditingSaved {
                Button("Discard changes", systemImage: "arrow.uturn.backward", role: .destructive) { confirmDropEdits = true }
            } else {
                Button("Discard workout", systemImage: "trash", role: .destructive) { confirmDiscard = true }
            }
        }
    }

    private func entry(_ i: Int) -> AppModel.Object? { model.activeEntries.indices.contains(i) ? model.activeEntries[i] : nil }
    private func name(_ e: AppModel.Object) -> String { e["id"]?.stringValue.map { model.catalog[$0]?.displayName ?? $0 } ?? String(localized: "exercise") }
    private func present(_ v: Binding<Int?>) -> Binding<Bool> { Binding(get: { v.wrappedValue != nil }, set: { if !$0 { v.wrappedValue = nil } }) }

    private func act(_ a: EntryAction) {
        switch a {
        case .note(let i): noteFor = i
        case .remove(let i): removeFor = i
        case .swap: swapFor = a
        case .detail: detailFor = a
        case .setNote(let e, let i):
            noteText = SetEdit.note(entry(e)?["sets"]?.arrayValue?[safe: i])
            setNoteFor = a
        case .recordVideo: recordVideoFor = a
        case .playVideo: playVideoFor = a
        }
    }

    /// The picked exercise takes the slot; with sets logged it asks first.
    private func swap(_ i: Int, to id: String) {
        guard let current = entry(i) else { return }
        var replacement = Session.pickedEntry(model.root, id: id, catalog: model.catalog).object ?? [:]
        if let rid = current["rid"] { replacement["rid"] = rid }
        if current["noProg"] == .bool(true) { replacement["noProg"] = .bool(true) }
        if ActiveEdit.hasLoggedSet(current) { pendingSwap = (i, replacement) } else {
            timer.stop()
            model.changeActive { ActiveEdit.swap(&$0, i, with: replacement) }
        }
    }

    private func commitSwap(keepGroup: Bool, moveLoggedSets: Bool = false) {
        guard let p = pendingSwap else { return }
        pendingSwap = nil
        timer.stop()
        model.changeActive { ActiveEdit.swap(&$0, p.index, with: p.entry, keepGroup: keepGroup, moveLoggedSets: moveLoggedSets) }
    }

}

/// The superset partner that comes next after entry `i`, if any.
func supersetNext(after i: Int, in entries: [AppModel.Object]) -> Int? {
    // SwiftUI can still ask for a row of a session that just finished.
    guard entries.indices.contains(i), let sg = entries[i]["sg"]?.stringValue, !sg.isEmpty else { return nil }
    return entries.indices.first { $0 > i && entries[$0]["sg"]?.stringValue == sg }
}

/// What an exercise's ⋯ menu asks the workout screen to show.
enum EntryAction: Identifiable {
    case note(Int), swap(Int), remove(Int), detail(String), setNote(Int, Int), recordVideo(Int, Int), playVideo(Int, Int)
    var id: String {
        switch self {
        case .setNote(let e, let i): "setNote\(e)-\(i)"
        case .recordVideo(let e, let i): "recordVideo\(e)-\(i)"
        case .playVideo(let e, let i): "playVideo\(e)-\(i)"
        case .note(let i): "note\(i)"
        case .swap(let i): "swap\(i)"
        case .remove(let i): "remove\(i)"
        case .detail(let id): "detail\(id)"
        }
    }
}

struct EntrySection: View {
    @Environment(AppModel.self) private var model
    @Environment(RestTimer.self) private var timer
    @Environment(\.dynamicTypeSize) private var typeSize
    let index: Int
    let entry: AppModel.Object
    let next: Int?
    /// On the exercise card: the big picture always, never folded.
    var card = false
    let onAction: (EntryAction) -> Void

    private var id: String { entry["id"]?.stringValue ?? "" }
    private var target: AppModel.Object { entry["target"]?.object ?? [:] }
    private var mode: String { RoutineOps.mode(target.merging(["id": .string(id)]) { a, _ in a }, catalog: model.catalog) }
    private var sets: [JSONValue] { entry["sets"]?.arrayValue ?? [] }
    private var gifSize: String { model.root["gifSize"]?.stringValue ?? "full" }
    private var storedUnit: String { model.settings.unit }
    private var displayUnit: String { mode == "reps" ? Session.exerciseUnit(model.root, id) : storedUnit }
    private var step: Double { Session.increment(target, unit: displayUnit, catalog: model.catalog, storedUnit: storedUnit) }

    @State private var expanded = false
    /// UI-local dismiss state for in-workout load suggestions; resets on relaunch.
    @State private var dismissedSuggestionAfterSet: Int?
    @State private var dismissedWeeklyCheckIn = false

    /// The set table, until the text is too large for its columns; then each set stacks.
    private var tabular: Bool { typeSize <= .xxLarge }
    private var effortKind: String? { mode == "reps" ? model.effortKind : nil }

    private var lastEntry: AppModel.Object? { Session.lastEntry(model.root, id, entry["rid"]?.stringValue) }

    /// Settings → Collapse completed exercises: a finished exercise folds into one line.
    private var folded: Bool {
        let on = model.active?["collapseCompleted"].flatMap { $0 == .null ? nil : $0 == .bool(true) } ?? (model.root["collapseCompleted"] == .bool(true))
        return !card && on && !expanded && !sets.isEmpty && sets.allSatisfy(SetTrend.isDone)
    }

    /// Each finished set against last time (Settings → Compare sets with last time).
    private var trends: [SetTrend.Trend?] {
        guard SetTrend.on(model.root), !model.isPastSession else { return [] }
        return SetTrend.trends(entry, last: lastEntry,
                               catalog: model.catalog, formula: model.root["oneRmFormula"]?.stringValue ?? "epley")
    }

    var body: some View {
        if folded {
            Section {
                Button { withAnimation { expanded = true } } label: {
                    HStack {
                        Image(systemName: "checkmark.circle.fill")
                            .foregroundStyle(.tint)
                            .accessibilityHidden(true)
                        Text(name)
                            .foregroundStyle(Theme.Ink.primary)
                        Spacer()
                        Text(tr(sets.count == 1 ? "{0} set" : "{0} sets", sets.count))
                            .foregroundStyle(Theme.Ink.secondary)
                            .monospacedDigit()
                    }
                }
                .accessibilityHint(Text("Shows the sets again"))
            }
            .bentoRowSurface()
        } else {
            full
        }
    }

    private var full: some View {
        let trends = trends
        // A past session has no "last time": it could be the very workout being edited.
        let previous = model.isPastSession ? [] : SetTrend.previous(entry, last: lastEntry, catalog: model.catalog)
        return Section {
            if gifSize == "full" || card {
                WorkoutMedia(id: id, compact: !card && (entry["sg"]?.stringValue.map { !$0.isEmpty } ?? false), minimisable: !card)
                    .listRowInsets(EdgeInsets())
                    .id(id)
            }
            if card, let exercise = model.catalog[id] {
                Link(destination: exercise.tutorialURL) { Label("YouTube tutorial", systemImage: "play.rectangle") }
                    .font(.subheadline)
            }
            // The plan's instruction, the standing note, last time's pin, then today's note
            // (four notes with four lifetimes, each on its own line).
            if let plan = target["note"]?.stringValue, !plan.isEmpty {
                Label(plan, systemImage: "list.clipboard").font(.subheadline)
            }
            if let standing = ActiveEdit.standingNote(model.root, id) {
                Label(standing, systemImage: "info.circle").font(.subheadline)
            }
            if let pin = ActiveEdit.pinnedNote(model.root, id) {
                Label("From \(Day.date(pin.day)?.formatted(.dateTime.day().month().locale(Theme.locale)) ?? pin.day): \(pin.note)", systemImage: "pin")
                    .font(.subheadline).foregroundStyle(.tint)
            }
            if let note = entry["note"]?.stringValue, !note.isEmpty {
                Label(note, systemImage: "note.text").font(.subheadline)
            }
            if entry["noProg"] == .bool(true) {
                HStack {
                    Label("Not counted for progression", systemImage: "chart.line.downtrend.xyaxis").font(.subheadline).foregroundStyle(.secondary)
                    Spacer()
                    if !routineKeepsOut { Button("Undo") { model.changeActive { ActiveEdit.setNoProg(&$0, index, false) } }.buttonStyle(.borderless).font(.subheadline) }
                }
            }
            if let line = lastLine(previous) { Label(line, systemImage: "clock.arrow.circlepath").font(.subheadline).foregroundStyle(Theme.Ink.secondary) }
            if let why = advice { Label(why.text, systemImage: why.symbol).font(.subheadline).foregroundStyle(Theme.Ink.secondary) }
            if !model.isPastSession,
               let active = model.active,
               let suggestion = AutoRegulation.evaluateWithFatigue(entry: entry, active: active, state: model.root, now: model.now, catalog: model.catalog),
               dismissedSuggestionAfterSet != suggestion.afterSetNumber {
                autoRegBanner(suggestion)
            }
            if !model.isPastSession,
               !dismissedWeeklyCheckIn,
               EffortStop.weeklyLimitCheckInExerciseId(model.root, now: model.now, catalog: model.catalog) == id {
                HStack(spacing: 8) {
                    Label("Weekly check-in: take the last set to Limit if it feels safe.", systemImage: "flag")
                        .font(.caption)
                        .foregroundStyle(Theme.Ink.secondary)
                    Spacer(minLength: 4)
                    Button {
                        dismissedWeeklyCheckIn = true
                    } label: {
                        Image(systemName: "xmark")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(Theme.Ink.tertiary)
                    }
                    .buttonStyle(.borderless)
                    .accessibilityLabel("Dismiss check-in")
                }
            }
            if tabular && !sets.isEmpty { heading }
            ForEach(Array(sets.enumerated()), id: \.offset) { i, row in
                SetRow(entry: index, index: i, number: number(of: i), row: row, mode: mode, step: step,
                       storedUnit: storedUnit, displayUnit: displayUnit, rows: sets,
                       tabular: tabular, showsPrevious: !model.isPastSession, previous: previous.indices.contains(i) ? previous[i] : nil,
                       trend: trends.indices.contains(i) ? trends[i] : nil, onAction: onAction, onDone: { completed(set: i) })
                    .swipeActions(edge: .trailing) { deleteButton(i) }
                    .swipeActions(edge: .leading) { setButtons(i, row) }
                    // The card pager takes horizontal drags, so a long press offers the same actions there.
                    .contextMenu { if card { setButtons(i, row); deleteButton(i) } }
            }
            let addRowLayout = typeSize.isAccessibilitySize
                ? AnyLayout(VStackLayout(alignment: .leading, spacing: 10))
                : AnyLayout(HStackLayout())
            addRowLayout {
                Button("Add set", systemImage: "plus") { model.changeSets(index) { sets in addSet(&sets) } }
                if !typeSize.isAccessibilitySize { Spacer() }
                if mode != "cardio" {
                    Button {
                        let floor = Session.barFloor(model.root, id, model.catalog, inUnit: displayUnit)
                        model.changeSets(index) { $0 = Session.addingWarmup($0, step: step, floor: floor, storedUnit: storedUnit, displayUnit: displayUnit) }
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "flame.fill")
                                .font(.system(size: 11, weight: .bold))
                                .foregroundStyle(Theme.onWarmup)
                                .frame(width: 22, height: 22)
                                .background(Theme.warmup, in: Circle())
                                .accessibilityHidden(true)
                            Text("Warm-up")
                                .foregroundStyle(Theme.Ink.primary)
                        }
                    }
                }
            }
            .buttonStyle(.borderless)
            .font(.subheadline)
        } header: {
            let superset = entry["sg"]?.stringValue.map { !$0.isEmpty } ?? false
            let record = model.isRecord(entry)
            // On the card the name is the page's title and the ⋯ menu sits in the top bar.
            if !card || superset || record {
                HStack(spacing: 8) {
                    if gifSize == "mini" && !card { WorkoutThumb(id: id).textCase(nil) }
                    if !card { Text(name) }
                    if superset { StatusPill(text: "Superset", color: Theme.superset).textCase(nil) }
                    if record { StatusPill(text: "PR", color: Theme.record).textCase(nil) }
                    Spacer()
                    if !card { EntryMenu(index: index, entry: entry, onAction: onAction).textCase(nil) }
                }
            }
        }
        .bentoRowSurface()
    }

    private var name: String { model.catalog[id]?.displayName ?? id }

    /// The set table's column names; the weight header toggles per-exercise kg/lb in place.
    private var heading: some View {
        SetColumns(showsPrevious: !model.isPastSession, showsEffort: effortKind != nil) {
            Text("Set").accessibilityHidden(true)
        } previous: {
            Text("Previous").accessibilityHidden(true)
        } load: {
            if mode == "reps" {
                Button {
                    let toggled = displayUnit == "lb" ? "kg" : "lb"
                    let now = model.now
                    model.change { Session.setExerciseUnit(&$0, id, unit: toggled, now: now) }
                } label: {
                    HStack(spacing: 3) {
                        Text("Weight")
                        Text(verbatim: displayUnit)
                            .padding(.horizontal, 4)
                            .padding(.vertical, 1)
                            .background(Theme.Surface.inset, in: Capsule())
                    }
                    .foregroundStyle(Theme.Ink.primary)
                }
                .buttonStyle(.plain)
                .sensoryFeedback(.selection, trigger: displayUnit)
                .accessibilityLabel(tr("Weight unit: {0}. Tap to switch.", displayUnit))
            } else {
                Text("Time").accessibilityHidden(true)
            }
        } reps: {
            if mode != "time" { Text(mode == "cardio" ? "Speed" : "Reps").accessibilityHidden(true) }
        } effort: {
            if effortKind == "stop" {
                Text("Effort").accessibilityHidden(true)
            } else {
                Text(verbatim: effortKind?.uppercased() ?? "").accessibilityHidden(true)
            }
        } check: {
            EmptyView()
        }
        .font(.caption2.weight(.semibold))
        .foregroundStyle(Theme.Ink.secondary)
        .lineLimit(1)
        .minimumScaleFactor(0.65)
    }

    /// A deload or rehab routine keeps its exercises out of progression itself.
    private var routineKeepsOut: Bool {
        guard let rid = entry["rid"]?.stringValue else { return false }
        return model.root["routines"]?.arrayValue?.contains { $0.object?["id"]?.stringValue == rid && $0.object?["excludeFromProgression"] == .bool(true) } ?? false
    }

    private var alerts: RestTimer.Alerts { .init(model.root) }

    private func deleteButton(_ i: Int) -> some View {
        Button("Delete", systemImage: "trash", role: .destructive) { model.changeSets(index) { $0.remove(at: i) } }
    }

    @ViewBuilder private func setButtons(_ i: Int, _ row: JSONValue) -> some View {
        if mode == "reps" && !Session.isWarmup(row) {
            Button("Drop set", systemImage: "arrow.down.right") {
                model.changeSets(index) { $0[i] = Session.addingDrop($0[i], step: step, storedUnit: storedUnit, displayUnit: displayUnit) }
            }
            Button("Rest-pause", systemImage: "pause") {
                let rest = model.root["restPauseSec"]?.numberValue ?? 15
                model.changeSets(index) { $0[i] = Session.addingCluster($0[i], restSec: rest) }
                timer.start(rest, alerts: alerts)
            }
        }
    }

    private func number(of i: Int) -> String {
        if Session.isWarmup(sets[i]) { return "W" }
        return "\(sets[..<i].filter { !Session.isWarmup($0) }.count + 1)"
    }

    private func addSet(_ sets: inout [JSONValue]) {
        sets = SetEdit.addSet(sets)
    }

    @ViewBuilder private func autoRegBanner(_ s: AutoRegulation.Suggestion) -> some View {
        let sign = s.deltaDisplay > 0 ? "+" : "−"
        let deltaText = "\(sign)\(Format.number(abs(s.deltaDisplay))) \(s.displayUnit)"
        let targetText = "\(Format.number(s.suggestedDisplayWeight)) \(s.displayUnit)"
        HStack(spacing: 10) {
            Image(systemName: s.direction == .lighter ? "arrow.down.circle.fill" : "arrow.up.circle.fill")
                .foregroundStyle(.tint)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(tr("Try {0} ({1}) for remaining sets", targetText, deltaText))
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(Theme.Ink.primary)
                Text(autoRegReason(s))
                    .font(.caption)
                    .foregroundStyle(Theme.Ink.secondary)
            }
            Spacer(minLength: 4)
            Button("Apply") {
                model.changeSets(index) { AutoRegulation.apply(s, to: &$0) }
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.small)
            .foregroundStyle(Theme.ink)
            Button {
                dismissedSuggestionAfterSet = s.afterSetNumber
            } label: {
                Image(systemName: "xmark")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(Theme.Ink.tertiary)
            }
            .buttonStyle(.borderless)
            .accessibilityLabel("Dismiss suggestion")
        }
        .padding(.vertical, 4)
    }

    private func autoRegReason(_ s: AutoRegulation.Suggestion) -> String {
        let base: String = switch s.reason {
        case .repsBelowTarget: tr("Set {0} was below your target reps.", s.afterSetNumber)
        case .highEffort: tr("Set {0} was near failure.", s.afterSetNumber)
        case .repsAboveTarget: tr("Set {0} beat your target reps.", s.afterSetNumber)
        case .lowEffort: tr("Set {0} had plenty in reserve.", s.afterSetNumber)
        }
        guard let pred = s.prediction else { return base }
        let repsText = Format.number(pred.predictedReps, decimals: 1)
        let rirText = Format.number(pred.estimatedRIR, decimals: 1)
        if pred.isValidated, let today = pred.todayMaxKg, let normal = pred.normalMaxKg {
            let todayText = Format.number(today, decimals: 0)
            let normalText = Format.number(normal, decimals: 0)
            return tr("Today max ~{0} kg vs {1} kg normal · Est. {2} reps.", todayText, normalText, repsText)
        }
        return tr("{0} (Est. ~{1} reps, RIR {2})", base, repsText, rirText)
    }

    /// After a set: on to the superset partner, or rest.
    private func completed(set i: Int) {
        guard let rest = model.restAfter(entry: index, set: i), rest > 0 else { return }
        timer.start(rest, alerts: alerts)
        if alerts.speak { AlertAudio.say(Cues.restStart(model, after: index), rate: alerts.rate, onSilent: alerts.onSilent) }
    }

    /// Last time's sets and the best weight. When every one of those sets already shows beside
    /// today's (the Previous column), only the best is left to say.
    private func lastLine(_ previous: [JSONValue?]) -> String? {
        let rows = Session.lastRows(model.root, id, routineId: entry["rid"]?.stringValue)
        guard !rows.isEmpty else { return nil }
        let bestRaw = Session.bestWeightFor(model.root, id, catalog: model.catalog)
        let bestShown = Session.weightToDisplay(bestRaw, storedUnit: storedUnit, displayUnit: displayUnit)
        let bestText = bestShown > 0 && mode == "reps" ? "\(Format.number(bestShown)) \(displayUnit)" : nil
        if previous.compactMap({ $0 }).count >= rows.count { return bestText.map { tr("Best before {0}", $0) } }
        let parts = rows.map { SetRow.describe($0.object ?? [:], mode: mode, storedUnit: storedUnit, displayUnit: displayUnit) }
        return String(localized: "Last") + " " + parts.joined(separator: ", ") + (bestText.map { " · " + String(localized: "best") + " " + $0 } ?? "")
    }

    /// The progression note, with its placeholders filled in.
    private var advice: (text: String, symbol: String)? {
        guard let plan = entry["plan"]?.object, let why = plan["why"]?.arrayValue, let raw = why.first?.stringValue else { return nil }
        // The note's template in the app's language (zh-Hant.lproj), placeholders kept.
        var text = Bundle.main.localizedString(forKey: raw, value: nil, table: nil)
        for (k, v) in why.dropFirst().enumerated() {
            text = text.replacingOccurrences(of: "{\(k)}", with: v.stringValue ?? Format.number(v.numberValue ?? 0))
        }
        let kind = plan["kind"]?.stringValue
        return (text, kind == "up" ? "arrow.up.right" : kind == "deload" ? "arrow.down.right" : kind == "programme" ? "calendar" : "equal")
    }
}

/// An exercise's ⋯ menu, on its list row and on its card.
struct EntryMenu: View {
    @Environment(AppModel.self) private var model
    let index: Int
    let entry: AppModel.Object
    let onAction: (EntryAction) -> Void

    private var id: String { entry["id"]?.stringValue ?? "" }
    private var target: AppModel.Object { entry["target"]?.object ?? [:] }
    private var name: String { model.catalog[id]?.displayName ?? id }

    /// A deload or rehab routine keeps its exercises out of progression itself.
    private var routineKeepsOut: Bool {
        guard let rid = entry["rid"]?.stringValue else { return false }
        return model.root["routines"]?.arrayValue?.contains { $0.object?["id"]?.stringValue == rid && $0.object?["excludeFromProgression"] == .bool(true) } ?? false
    }

    var body: some View {
        let a = model.active ?? [:]
        let count = model.activeEntries.count
        let units = ActiveEdit.units(a["entries"]?.arrayValue ?? [])
        let unit = units.first { $0.contains(index) } ?? [index]
        return Menu {
            Section {
                Button(entry["note"] == nil ? "Add note" : "Edit note", systemImage: "note.text") { onAction(.note(index)) }
                Button("Swap exercise", systemImage: "arrow.left.arrow.right") { onAction(.swap(index)) }
                Button("How to do it and history", systemImage: "info.circle") { onAction(.detail(id)) }
                Picker(selection: Binding(get: { ActiveEdit.exerciseRest(target) ?? -1 }, set: { v in model.changeActive { ActiveEdit.setExerciseRest(&$0, index, v < 0 ? nil : v) } })) {
                    Text("Default (\(Format.seconds(model.defaultRest)))").tag(-1.0)
                    Text("No timer").tag(0.0)
                    ForEach([30.0, 45, 60, 90, 120, 150, 180, 240, 300], id: \.self) { Text(Format.seconds($0)).tag($0) }
                } label: { Label("Rest timer", systemImage: "timer") }
                .pickerStyle(.menu)
                if RoutineOps.mode(target.merging(["id": .string(id)]) { a, _ in a }, catalog: model.catalog) == "reps" {
                    Picker(selection: Binding(
                        get: { Session.pinnedExerciseUnit(model.root, id) ?? "" },
                        set: { v in
                            let now = model.now
                            model.change { Session.setExerciseUnit(&$0, id, unit: v.isEmpty ? nil : v, now: now) }
                        }
                    )) {
                        Text("Default (\(model.settings.unit))").tag("")
                        Text(verbatim: "kg").tag("kg")
                        Text(verbatim: "lb").tag("lb")
                    } label: { Label("Weight unit", systemImage: "scalemass") }
                    .pickerStyle(.menu)
                }
            }
            Section("Order and supersets") {
                if unit.count == 1 {
                    if index > 0 { Button("Make superset with previous", systemImage: "link") { model.changeActive { ActiveEdit.pair(&$0, index - 1, index) } } }
                    if index < count - 1 { Button("Make superset with next", systemImage: "link") { model.changeActive { ActiveEdit.pair(&$0, index, index + 1) } } }
                } else {
                    Button("Take out of the superset", systemImage: "personalhotspot.slash") { model.changeActive { ActiveEdit.unpair(&$0, index) } }
                }
                Button("Move up", systemImage: "chevron.up") { model.changeActive { ActiveEdit.move(&$0, index, -1) } }
                    .disabled(!ActiveEdit.canMove(a, index, -1))
                Button("Move down", systemImage: "chevron.down") { model.changeActive { ActiveEdit.move(&$0, index, 1) } }
                    .disabled(!ActiveEdit.canMove(a, index, 1))
            }
            if !routineKeepsOut {
                Section("This session") {
                    Toggle("Don’t count for progression", systemImage: "chart.line.downtrend.xyaxis", isOn: Binding(
                        get: { entry["noProg"] == .bool(true) },
                        set: { on in model.changeActive { ActiveEdit.setNoProg(&$0, index, on) } }))
                }
            }
            Section {
                Button("Remove exercise", systemImage: "trash", role: .destructive) { onAction(.remove(index)) }
            }
        } label: {
            Image(systemName: "ellipsis.circle").font(.title3).accessibilityLabel("More for \(name)")
        }
    }

}

/// Widths of the set table's fixed columns; Previous takes what is left.
private enum SetColumn {
    static let spacing: CGFloat = 6
    static let number: CGFloat = 32
    static let load: CGFloat = 70
    static let reps: CGFloat = 54
    static let effort: CGFloat = 40
    static let check: CGFloat = 30
}

/// One line of the set table. The heading and every set use it, so the columns line up.
private struct SetColumns<Number: View, Previous: View, Load: View, Reps: View, Effort: View, Check: View>: View {
    let showsPrevious: Bool
    let showsEffort: Bool
    @ViewBuilder let number: Number
    @ViewBuilder let previous: Previous
    @ViewBuilder let load: Load
    @ViewBuilder let reps: Reps
    @ViewBuilder let effort: Effort
    @ViewBuilder let check: Check

    var body: some View {
        HStack(spacing: SetColumn.spacing) {
            // Each in a stack, so an empty column still takes its width.
            VStack { number }.frame(width: SetColumn.number, alignment: .leading)
            if showsPrevious {
                VStack { previous }.frame(maxWidth: .infinity, alignment: .leading)
            } else {
                Spacer(minLength: 0)
            }
            VStack { load }.frame(width: SetColumn.load)
            VStack { reps }.frame(width: SetColumn.reps)
            if showsEffort { VStack { effort }.frame(width: SetColumn.effort) }
            VStack { check }.frame(width: SetColumn.check, alignment: .trailing)
        }
    }
}

private struct SetRow: View {
    @Environment(AppModel.self) private var model
    @Environment(RestTimer.self) private var timer
    let entry: Int
    let index: Int
    let number: String
    let row: JSONValue
    let mode: String
    let step: Double
    let storedUnit: String
    let displayUnit: String
    let rows: [JSONValue]
    let tabular: Bool
    let showsPrevious: Bool
    /// Last time's row at this place, if there was one.
    let previous: JSONValue?
    var trend: SetTrend.Trend?
    let onAction: (EntryAction) -> Void
    let onDone: () -> Void

    private var o: AppModel.Object { row.object ?? [:] }
    private var showsEffort: Bool { mode == "reps" && model.effortKind != nil }

    /// A logged row in a few characters: "60 × 8", "45s", "20 min".
    static func describe(_ o: AppModel.Object, mode: String, storedUnit: String = "kg", displayUnit: String? = nil) -> String {
        if mode == "time" { return "\(Int(o["sec"]?.numberValue ?? 0))s" }
        if mode == "cardio" { return "\(Format.number(o["min"]?.numberValue ?? 0)) min" }
        let raw = o["w"]?.numberValue ?? 0
        let w = Session.weightToDisplay(raw, storedUnit: storedUnit, displayUnit: displayUnit ?? storedUnit)
        return w > 0 ? "\(Format.number(w)) × \(Int(o["r"]?.numberValue ?? 0))" : "\(Int(o["r"]?.numberValue ?? 0))"
    }

    private func previousText(_ side: String?) -> String? {
        guard var o = previous?.object else { return nil }
        if let side, let one = o["sides"]?.object?[side]?.object { o = one }
        return Self.describe(o, mode: mode, storedUnit: storedUnit, displayUnit: displayUnit)
    }

    private func displayWeight(_ v: JSONValue?) -> JSONValue? {
        guard let n = v?.numberValue else { return v }
        return .number(Session.weightToDisplay(n, storedUnit: storedUnit, displayUnit: displayUnit))
    }

    var body: some View {
        if Session.isSideSet(row), let sides = o["sides"]?.object {
            ForEach(["L", "R"], id: \.self) { side in
                line(label: number + side, fields: sides[side]?.object ?? [:], side: side)
            }
        } else {
            line(label: number, fields: o, side: nil)
        }
        if !SetEdit.note(row).isEmpty {
            Label(SetEdit.note(row), systemImage: "note.text").font(.caption).foregroundStyle(.secondary).padding(.leading, 42)
        }
        ForEach(Array((o["drops"]?.arrayValue ?? []).enumerated()), id: \.offset) { k, drop in
            extraRow(StatusPill(text: "Drop", systemImage: "arrow.down.right")) {
                field(displayWeight(drop.object?["w"]), unit: displayUnit) { v in
                    let stored = Session.weightToStored(v, displayUnit: displayUnit, storedUnit: storedUnit)
                    edit { $0.edited("drops", k, "w", stored) }
                }
            } reps: {
                field(drop.object?["r"], unit: String(localized: "reps")) { v in edit { $0.edited("drops", k, "r", v) } }
            }
        }
        ForEach(Array((o["clusters"]?.arrayValue ?? []).enumerated()), id: \.offset) { k, burst in
            let isMyo = o["type"] == .string("myorep")
            extraRow(StatusPill(text: isMyo ? "Myo" : "Burst", systemImage: isMyo ? "bolt.fill" : "bolt")) {
                EmptyView()
            } reps: {
                field(burst.object?["r"], unit: String(localized: "reps")) { v in edit { $0.edited("clusters", k, "r", v) } }
            }
        }
        let velLoss = !Session.isWarmup(row) && Session.hasCompletedWork(row) ? o["vel"]?.object?["loss"]?.numberValue.flatMap { $0 >= 0 && $0 <= 1 ? $0 : nil } : nil
        let velRirHint: Int? = {
            guard Modules.isOn(model.root, "effort"),
                  model.root["velRirHint"] == .bool(true),
                  !Session.isWarmup(row), Session.hasCompletedWork(row),
                  let arr = o["vel"]?.object?["reps"]?.arrayValue else { return nil }
            let reps = arr.compactMap(\.numberValue)
            return WorkoutSet.Velocity.experimentalRIRHint(normalizedReps: reps)
        }()
        let videoRef = Modules.isOn(model.root, "videos") ? FormVideos.ofSet(row) : nil
        if velLoss != nil || velRirHint != nil || videoRef != nil {
            HStack(spacing: 10) {
                if let loss = velLoss {
                    let pct = Int((loss * 100).rounded())
                    Label {
                        Text(verbatim: "−\(pct)% vel")
                    } icon: {
                        Image(systemName: "gauge.with.dots.needle.67percent")
                            .accessibilityHidden(true)
                    }
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(Theme.Ink.secondary)
                    .accessibilityLabel(tr("Relative velocity loss {0}%", pct))
                }
                if let hint = velRirHint {
                    Text(verbatim: "~\(hint) RIR (exp.)")
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(Theme.Ink.secondary)
                        .accessibilityLabel(tr("Experimental velocity hint: about {0} RIR", hint))
                }
                if videoRef != nil {
                    Button {
                        onAction(.playVideo(entry, index))
                    } label: {
                        Label("Form video", systemImage: "video.fill")
                            .font(.caption.weight(.medium))
                    }
                    .buttonStyle(.borderless)
                }
                Spacer(minLength: 0)
            }
            .padding(.leading, 36)
        }
    }

    /// A drop or a rest-pause burst under its set, its badge across the first two columns.
    @ViewBuilder private func extraRow(_ badge: StatusPill, @ViewBuilder load: () -> some View, @ViewBuilder reps: () -> some View) -> some View {
        if tabular {
            HStack(spacing: SetColumn.spacing) {
                badge.frame(maxWidth: .infinity, alignment: .leading)
                VStack { load() }.frame(width: SetColumn.load)
                VStack { reps() }.frame(width: SetColumn.reps)
                Color.clear.frame(width: SetColumn.check + (showsEffort ? SetColumn.effort + SetColumn.spacing : 0), height: 1)
            }
            .alignmentGuide(.listRowSeparatorLeading) { $0[.leading] }
        } else {
            // Large text: the badge on its own line, so the numbers keep their width.
            VStack(alignment: .leading, spacing: 4) {
                badge
                HStack {
                    load()
                    reps()
                }
            }
            .padding(.leading, 12)
        }
    }

    @ViewBuilder private func line(label: String, fields: AppModel.Object, side: String?) -> some View {
        let isDone = fields["done"] == .bool(true)
        let warm = Session.isWarmup(row)
        let before = previousText(side)
        if tabular {
            SetColumns(showsPrevious: showsPrevious, showsEffort: showsEffort) {
                numberMenu(label, warm: warm)
            } previous: {
                HStack(spacing: 3) {
                    Text(verbatim: before ?? "–")
                        .accessibilityLabel(before.map { tr("Previous {0}", $0) } ?? "")
                        .accessibilityHidden(before == nil)
                    trendMark(side)
                }
                .font(.caption)
                .monospacedDigit()
                .foregroundStyle(Theme.Ink.secondary)
                .lineLimit(1)
                .minimumScaleFactor(0.6)
            } load: {
                firstField(fields, side: side)
            } reps: {
                secondField(fields, side: side, isDone: isDone)
            } effort: {
                if !warm { effortMenu(fields, side: side, compact: true) }
            } check: {
                doneButton(isDone, side: side)
            }
            // The hairline spans the table; without this it starts at the warm-up badge's text.
            .alignmentGuide(.listRowSeparatorLeading) { $0[.leading] }
        } else {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 10) {
                    numberMenu(label, warm: warm)
                    firstField(fields, side: side)
                    if mode == "reps" { Text("×").foregroundStyle(.secondary) }
                    secondField(fields, side: side, isDone: isDone)
                    Spacer(minLength: 0)
                    trendMark(side)
                    doneButton(isDone, side: side)
                }
                // On its own line: beside the fields the pill broke letter by letter at large sizes.
                if mode == "reps" && !warm { effortMenu(fields, side: side, compact: false) }
                if let before {
                    Text(tr("Previous {0}", before))
                        .font(.caption)
                        .monospacedDigit()
                        .foregroundStyle(Theme.Ink.secondary)
                }
            }
        }
    }

    private func numberMenu(_ label: String, warm: Bool) -> some View {
        Menu { setMenu(warm: warm) } label: {
            if warm {
                Text(label)
                    .font(.system(.caption, design: .rounded).weight(.bold))
                    .dynamicTypeSize(...DynamicTypeSize.accessibility2)
                    .foregroundStyle(Theme.onWarmup)
                    .lineLimit(1)
                    .fixedSize()
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .frame(minWidth: 26, minHeight: 24)
                    .background(Theme.warmup, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                    .frame(minWidth: 32, alignment: .leading)
                    .contentShape(.rect)
            } else {
                Text(label)
                    .font(.system(.subheadline, design: .rounded).weight(.semibold))
                    .monospacedDigit()
                    .foregroundStyle(Theme.Ink.secondary)
                    .frame(minWidth: 32, alignment: .leading)
                    .contentShape(.rect)
            }
        }
        .buttonStyle(.borderless)
        .accessibilityLabel(warm ? "Warm-up, options" : "Set \(label), options")
    }

    /// Weight, or the time of a hold or a cardio set.
    @ViewBuilder private func firstField(_ fields: AppModel.Object, side: String?) -> some View {
        switch mode {
        case "time": field(fields["sec"], unit: "s") { v in set("sec", v, side) }
        case "cardio": field(fields["min"], unit: "min") { v in set("min", v, side) }
        default:
            field(displayWeight(fields["w"]), unit: displayUnit) { v in
                set("w", Session.weightToStored(v, displayUnit: displayUnit, storedUnit: storedUnit), side)
            }
        }
    }

    /// Reps, speed, or the button that starts a hold.
    @ViewBuilder private func secondField(_ fields: AppModel.Object, side: String?, isDone: Bool) -> some View {
        switch mode {
        case "time":
            if !isDone {
                Button("Start hold", systemImage: "play.fill") { hold(fields["sec"]?.numberValue ?? 0, side) }
                    .labelStyle(.iconOnly).buttonStyle(.borderless)
            }
        case "cardio":
            field(fields["speed"], unit: model.settings.speedUnit == "mph" ? "mph" : "km/h") { v in set("speed", v, side) }
        default:
            field(fields["r"], unit: String(localized: "reps")) { v in set("r", v, side) }
        }
    }

    @ViewBuilder private func trendMark(_ side: String?) -> some View {
        if let trend, side != "L" {
            Text(SetTrend.glyph(trend))
                .font(.subheadline.bold())
                .foregroundStyle(trend.dir > 0 ? AnyShapeStyle(.tint) : trend.dir < 0 ? AnyShapeStyle(Theme.destructive) : AnyShapeStyle(.secondary))
                .accessibilityLabel(Text(trend.dir > 0 ? "Better than last time" : trend.dir < 0 ? "Not as good as last time" : "Same as last time"))
        }
    }

    @ViewBuilder private func effortMenu(_ fields: AppModel.Object, side: String?, compact: Bool) -> some View {
        if let kind = model.effortKind {
            if kind == "stop" {
                if side == nil || side == "R" {
                    let rowDone = o["done"] == .bool(true)
                    let current = EffortStop.of(o) ?? (SetEdit.isFailure(row) ? .limit : nil)
                    StopTagMenu(value: current, isDone: rowDone, compact: compact) { next in
                        change { SetEdit.setStop($0, index, next) }
                    }
                }
            } else {
                EffortMenu(kind: kind, value: fields[kind]?.numberValue, compact: compact) { v in set(kind, v, side) }
            }
        }
    }

    private func doneButton(_ isDone: Bool, side: String?) -> some View {
        Button {
            let now = model.now
            model.changeSets(entry) { $0[index] = Session.settingDone($0[index], !isDone, side: side, at: now) }
            if !isDone && (side == nil || side == "R") { onDone() }
        } label: {
            Image(systemName: isDone ? "checkmark.circle.fill" : "circle")
                .font(.title2)
                .foregroundStyle(isDone ? AnyShapeStyle(.tint) : AnyShapeStyle(.tertiary))
        }
        .buttonStyle(.borderless)
        .accessibilityLabel(isDone ? "Done" : "Mark done")
    }

    /// The set's own menu.
    @ViewBuilder private func setMenu(warm: Bool) -> some View {
        let start = SetEdit.span(rows, index).start
        let own = SetEdit.ownRest(rows[safe: start])
        let rest = model.restSeconds(after: entry) ?? 0
        Section(warm ? "Warm-up" : "Set \(number)") {
            if !warm && mode != "cardio" {
                Toggle("Taken to failure", systemImage: "gauge.with.dots.needle.100percent", isOn: Binding(
                    get: { SetEdit.isFailure(row) }, set: { on in change { SetEdit.setFailure($0, index, on: on) } }))
            }
            if !warm && mode == "reps" && o["type"] != .string("restpause") && o["type"] != .string("myorep") {
                Button("Drop set", systemImage: "arrow.down.right") {
                    change { var r = $0; r[index] = Session.addingDrop(r[index], step: step, storedUnit: storedUnit, displayUnit: displayUnit); return r }
                }
            }
            if !warm && mode == "reps" && o["type"] != .string("dropset") && o["type"] != .string("myorep") {
                Button("Rest-pause burst", systemImage: "bolt") {
                    let sec = model.root["restPauseSec"]?.numberValue ?? 15
                    change { var r = $0; r[index] = Session.addingCluster(r[index], restSec: sec); return r }
                    timer.start(sec, alerts: .init(model.root))
                }
            }
            if !warm && mode == "reps" && o["type"] != .string("dropset") && o["type"] != .string("restpause") {
                Button("Myo-reps mini-set", systemImage: "bolt.fill") {
                    let sec = model.root["restPauseSec"]?.numberValue ?? 15
                    change { var r = $0; r[index] = Session.addingMyoRep(r[index], restSec: sec); return r }
                    timer.start(sec, alerts: .init(model.root))
                }
            }
            Button("Copy this set", systemImage: "plus.square.on.square") { change { SetEdit.copy($0, index) } }
            Button(SetEdit.note(rows[safe: start]).isEmpty ? "Note" : "Edit note", systemImage: "note.text") { onAction(.setNote(entry, index)) }
            if Modules.isOn(model.root, "videos") {
                if let ref = FormVideos.ofSet(row) {
                    Button("Watch form video", systemImage: "play.rectangle") { onAction(.playVideo(entry, index)) }
                    Button("Replace form video", systemImage: "video.badge.plus") { onAction(.recordVideo(entry, index)) }
                    Button("Remove form video", systemImage: "video.slash", role: .destructive) {
                        FormVideoStore.delete(ref)
                        edit { FormVideos.setVideo(&$0, nil) }
                    }
                } else {
                    Button("Record form video", systemImage: "video") { onAction(.recordVideo(entry, index)) }
                }
            }
        }
        Section {
            if !warm && mode == "reps" && SetEdit.canBeWarmup(row) && rows.indices.contains(where: { $0 != index && !Session.isWarmup(rows[$0]) }) {
                Button("Make it a warm-up set", systemImage: "sunrise") { change { SetEdit.makeWarmup($0, index) } }
            }
            if warm && mode == "reps" {
                Button("Count it as a working set", systemImage: "dumbbell") { change { SetEdit.makeWork($0, index) } }
            }
            Picker(selection: Binding(get: { own ?? -1 }, set: { v in change { SetEdit.setRest($0, index, v < 0 ? nil : v) } })) {
                Text("Default (\(Format.seconds(rest)))").tag(-1.0)
                Text("No timer").tag(0.0)
                ForEach([30.0, 45, 60, 90, 120, 150, 180, 240, 300], id: \.self) { Text(Format.seconds($0)).tag($0) }
            } label: {
                Label("Rest after this set", systemImage: "timer")
            }
            .pickerStyle(.menu)
        }
        Section {
            Button("Remove this set", systemImage: "trash", role: .destructive) { change { SetEdit.remove($0, index) } }
                .disabled(rows.count <= SetEdit.span(rows, index).count)
        }
    }

    private func change(_ f: @escaping ([JSONValue]) -> [JSONValue]) {
        model.changeSets(entry) { $0 = f($0) }
    }

    private func field(_ value: JSONValue?, unit: String, _ commit: @escaping (Double) -> Void) -> some View {
        NumberField(value: value?.numberValue, unit: unit, commit: commit)
    }

    private func edit(_ mutate: @escaping (inout AppModel.Object) -> Void) {
        model.changeSets(entry) { sets in
            guard case .object(var o) = sets[index] else { return }
            mutate(&o)
            sets[index] = .object(o)
        }
    }

    /// Sets one field of the row (or of one side); nil removes it.
    private func set(_ key: String, _ v: Double?, _ side: String?) {
        if key == "w" {
            model.changeSets(entry) { [index] in $0 = Session.settingWeight($0, index, v, side: side) }
            return
        }
        edit { o in
            if key == "r", side == "R" { o["rOrigin"] = .string("manual") }
            if let side, var sides = o["sides"]?.object, var one = sides[side]?.object {
                one[key] = v.map(JSONValue.number)
                sides[side] = .object(one)
                o["sides"] = .object(sides)
                o = Session.syncSides(o).object ?? o
            } else {
                o[key] = v.map(JSONValue.number)
            }
        }
    }

    /// A timed set: counts down, then logs the hold and starts the rest.
    private func hold(_ seconds: Double, _ side: String?) {
        timer.start(seconds, kind: .hold, alerts: RestTimer.Alerts(model.root), keepTiming: model.root["timedSetOvertime"] == .bool(true)) { [model, entry, index] held in
            let now = model.now
            if held != seconds { set("sec", held, side) }
            model.changeSets(entry) { $0[index] = Session.settingDone($0[index], true, side: side, at: now) }
            if side == nil || side == "R" { onDone() }
        }
    }
}

private extension Dictionary where Key == String, Value == JSONValue {
    /// Sets `key` of item `k` in the array under `list`.
    mutating func edited(_ list: String, _ k: Int, _ key: String, _ v: Double) {
        guard var items = self[list]?.arrayValue, items.indices.contains(k), var item = items[k].object else { return }
        item[key] = .number(v)
        items[k] = .object(item)
        self[list] = .array(items)
    }
}

/// How hard a set was: reps in reserve or RPE.
private struct EffortMenu: View {
    let kind: String
    let value: Double?
    /// In the set table the column names the scale, so the pill holds only the number.
    var compact = false
    let commit: (Double?) -> Void

    static let rir: [(Double, LocalizedStringResource)] = [(0, "Nothing left, went to failure"), (0.5, "Maybe half a rep left"), (1, "One more rep in the tank"),
                                                          (2, "Two more reps"), (3, "Three more reps"), (4, "Easy, warm-up territory")]
    static let rpe: [Double] = Array(stride(from: 10.0, through: 6, by: -0.5))

    var body: some View {
        Menu {
            if kind == "rir" {
                ForEach(Self.rir, id: \.0) { v, feel in
                    Button { commit(v) } label: { Text("\(Format.number(v))\(v == 4 ? "+" : "") · \(String(localized: feel))") }
                }
            } else {
                ForEach(Self.rpe, id: \.self) { v in Button("RPE \(Format.number(v))") { commit(v) } }
            }
            if value != nil { Button("Clear", role: .destructive) { commit(nil) } }
        } label: {
            Text(verbatim: value.map { (compact ? "" : kind == "rir" ? "RIR " : "RPE ") + Format.number($0) } ?? (compact ? "–" : kind.uppercased()))
                .font(.system(.caption, design: .rounded).weight(.semibold))
                .monospacedDigit()
                .foregroundStyle(value == nil ? Theme.Ink.tertiary : Theme.Ink.primary)
                .padding(.horizontal, 8).padding(.vertical, 5)
                .background(Theme.Surface.inset, in: .capsule)
        }
        .accessibilityLabel(kind == "rir" ? "Reps in reserve" : "Effort, RPE")
        .accessibilityValue(value.map { Format.number($0) } ?? String(localized: "Not set"))
    }
}

/// Observable end-of-set effort tag menu (`Easy · Slowed · Limit · Pain / Form`).
/// Pain / Form targets completed working sets only (finish the shortened set, then tag Pain).
private struct StopTagMenu: View {
    let value: EffortStop?
    let isDone: Bool
    var compact = false
    let commit: (EffortStop?) -> Void

    private var shortTitle: LocalizedStringKey {
        switch value {
        case .easy: "Easy"
        case .slowed: "Slowed"
        case .limit: "Limit"
        case .pain: "Pain"
        case nil: "–"
        }
    }

    private var fullTitle: LocalizedStringKey {
        switch value {
        case .easy: "Easy"
        case .slowed: "Slowed"
        case .limit: "Limit"
        case .pain: "Pain / Form"
        case nil: "Effort"
        }
    }

    private var spokenValue: String {
        switch value {
        case .easy: String(localized: "Easy")
        case .slowed: String(localized: "Slowed")
        case .limit: String(localized: "Limit")
        case .pain: String(localized: "Pain / Form")
        case nil: String(localized: "Not set")
        }
    }

    var body: some View {
        Menu {
            Button { commit(.easy) } label: {
                Text("Easy · All reps fast")
            }
            Button { commit(.slowed) } label: {
                Text("Slowed · Last rep slowed")
            }
            Button { commit(.limit) } label: {
                Text("Limit · Could not do another")
            }
            Button { commit(.pain) } label: {
                Text("Pain / Form · Stopped early")
            }
            .disabled(!isDone)
            if value != nil {
                Button("Clear", role: .destructive) { commit(nil) }
            }
        } label: {
            Text(compact ? shortTitle : fullTitle)
                .font(.system(.caption, design: .rounded).weight(.semibold))
                .lineLimit(1)
                .minimumScaleFactor(0.6)
                .foregroundStyle(value == nil ? Theme.Ink.tertiary : (value == .pain ? Theme.destructive : Theme.Ink.primary))
                .padding(.horizontal, compact ? 6 : 8).padding(.vertical, 5)
                .background(Theme.Surface.inset, in: .capsule)
        }
        .accessibilityLabel("Effort tag")
        .accessibilityValue(spokenValue)
    }
}

/// A compact number entry; commits when editing ends.
private struct NumberField: View {
    let value: Double?
    let unit: String
    let commit: (Double) -> Void
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var text = ""
    @FocusState private var focused: Bool

    var body: some View {
        TextField(unit, text: $text)
            .keyboardType(.decimalPad)
            .multilineTextAlignment(.center)
            .font(.system(.body, design: .rounded).weight(.medium))
            .monospacedDigit()
            .foregroundStyle(Theme.Ink.primary)
            .focused($focused)
            // Larger than this the number is cut to "...", so cap the size and widen the box.
            .dynamicTypeSize(...DynamicTypeSize.accessibility2)
            .frame(minWidth: 52, maxWidth: typeSize.isAccessibilitySize ? 104 : 72)
            .padding(.vertical, 6)
            .background(Theme.Surface.inset, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
            .accessibilityLabel(unit)
            // Two decimals: one would show 15.25 as "15.3" and save that on leaving the field.
            .onAppear { text = value.map { Format.number($0, decimals: 2) } ?? "" }
            .onChange(of: value) { if !focused { text = value.map { Format.number($0, decimals: 2) } ?? "" } }
            .onChange(of: focused) {
                guard !focused else { return }
                if let v = Double(text.replacingOccurrences(of: ",", with: ".")), v != value { commit(v) }
            }
    }
}

struct RestBar: View {
    @Environment(AppModel.self) private var model
    @Environment(RestTimer.self) private var timer
    /// Shared with the watch bar so the two morph into each other.
    var glassSpace: Namespace.ID? = nil
    @Namespace private var own

    var body: some View {
        if let end = timer.end {
            TimelineView(.periodic(from: .now, by: 0.5)) { context in
                let left = end.timeIntervalSince(context.date)
                let over = -left
                // Green: the rest can end. Red: a minute past it.
                let colour: Color = left > 0 ? Theme.accent : over < 60 ? .green : Theme.destructive
                HStack(spacing: 8) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(timer.kind == .hold ? (timer.overtime ? "Past the target" : "Hold") : left > 0 ? "Rest" : "Rest over")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(colour)
                        Text((left < 0 ? "+" : "") + Format.seconds(abs(left.rounded(.up))))
                            .font(.system(.title2, design: .rounded).weight(.semibold))
                            .monospacedDigit()
                            .foregroundStyle(Theme.Ink.primary)
                            .contentTransition(.numericText(countsDown: true))
                    }
                    Spacer(minLength: 6)
                    if timer.kind == .rest {
                        Button("−15 s") { timer.add(-15, alerts: alerts) }
                        Button("+15 s") { timer.add(15, alerts: alerts) }
                    }
                    if timer.overtime {
                        Button("Done") { timer.finishHold() }.fontWeight(.semibold)
                    } else {
                        Button(timer.kind == .hold ? "Stop" : "Skip") { timer.stop() }
                            .fontWeight(.semibold)
                    }
                }
                .buttonStyle(.glass)
                // Longer translations shrink instead of wrapping inside a button.
                .lineLimit(1)
                .minimumScaleFactor(0.7)
                // A floating bar: past this size it would cover the card it belongs to.
                .dynamicTypeSize(...DynamicTypeSize.accessibility1)
                .padding(.horizontal, 18)
                .padding(.vertical, 10)
                .glassEffect(.regular, in: .capsule)
                .glassEffectID("bottomBar", in: glassSpace ?? own)
                .padding(.horizontal, 12)
                .accessibilityElement(children: .contain)
            }
        }
    }

    private var alerts: RestTimer.Alerts { .init(model.root) }
}

// MARK: - After finishing

private struct Summary: Identifiable {
    let workout: AppModel.Object
    let diff: RoutineOps.RoutineDiff?
    let active: AppModel.Object?
    var id: String { workout["id"]?.stringValue ?? "" }
    init(_ w: AppModel.Object, diff: RoutineOps.RoutineDiff? = nil, active: AppModel.Object? = nil) {
        workout = w
        self.diff = diff
        self.active = active
    }
}

private struct FinishSummary: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let summary: Summary
    @State private var selectedIds: Set<String> = []
    @State private var routineApplied = false
    @State private var initializedDiff = false
    @State private var feedbackDraft: [String: AutoRegulation.MuscleFeedback] = [:]
    @State private var feedbackSaved = false

    var body: some View {
        let w = summary.workout
        let entries = (w["entries"]?.arrayValue ?? []).compactMap(\.object)
        let sets = entries.flatMap { $0["sets"]?.arrayValue ?? [] }.filter { Session.hasCompletedWork($0) && !Session.isWarmup($0) }.count
        let minutes = ((w["end"]?.numberValue ?? 0) - (w["start"]?.numberValue ?? 0)) / 1000
        let prs = (w["prs"]?.arrayValue ?? []).compactMap(\.stringValue)
        let showBioFeedback = Modules.isOn(model.root, "effort") && model.root["autoRegSuggest"] != .bool(false)
        let workedMuscles = showBioFeedback ? AutoRegulation.trainedMuscles(in: w, catalog: model.catalog, limit: 3) : []
        let workoutKey = WorkoutEdit.key(w)
        NavigationStack {
            List {
                Section {
                    LabeledContent("Duration", value: Format.seconds(minutes))
                        .monospacedDigit()
                    LabeledContent("Sets", value: "\(sets)")
                        .monospacedDigit()
                    LabeledContent("Volume", value: "\(Format.number(w["vol"]?.numberValue ?? 0)) \(model.settings.unit)")
                        .monospacedDigit()
                }
                .bentoRowSurface()
                if !prs.isEmpty {
                    Section("Personal records") {
                        ForEach(prs, id: \.self) { id in
                            Label(model.catalog[id]?.displayName ?? id, systemImage: "trophy.fill").foregroundStyle(Theme.record)
                        }
                    }
                    .bentoRowSurface()
                }
                if !workedMuscles.isEmpty {
                    Section {
                        ForEach(workedMuscles, id: \.self) { slug in
                            let hasPicked = feedbackDraft[slug] != nil
                            let current = feedbackDraft[slug] ?? AutoRegulation.MuscleFeedback(pump: 2, soreness: 2, joint: 1)
                            VStack(alignment: .leading, spacing: 8) {
                                Text(LocalizedStringKey(model.catalog.muscleName(slug)))
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(Theme.Ink.primary)
                                feedbackRow(
                                    title: "Pump",
                                    selection: current.pump,
                                    isPicked: hasPicked,
                                    labels: ["Low", "Good", "High"]
                                ) { val in
                                    saveFeedback(workoutKey: workoutKey, slug: slug, next: .init(pump: val, soreness: current.soreness, joint: current.joint))
                                }
                                feedbackRow(
                                    title: "Soreness",
                                    selection: current.soreness,
                                    isPicked: hasPicked,
                                    labels: ["Fresh", "Moderate", "High"]
                                ) { val in
                                    saveFeedback(workoutKey: workoutKey, slug: slug, next: .init(pump: current.pump, soreness: val, joint: current.joint))
                                }
                                feedbackRow(
                                    title: "Joints",
                                    selection: current.joint,
                                    isPicked: hasPicked,
                                    labels: ["Good", "Tight", "Discomfort"]
                                ) { val in
                                    saveFeedback(workoutKey: workoutKey, slug: slug, next: .init(pump: current.pump, soreness: current.soreness, joint: val))
                                }
                            }
                            .padding(.vertical, 2)
                        }
                    } header: {
                        HStack {
                            Text("How did it feel?").editorialHeader()
                            Spacer()
                            if feedbackSaved {
                                Text("Saved")
                                    .font(.caption.weight(.medium))
                                    .foregroundStyle(Theme.accent)
                            }
                        }
                    } footer: {
                        Text("Optional. Quick muscle feel feeds weekly recovery cues in Analysis.")
                    }
                    .bentoRowSurface()
                }
                if let diff = summary.diff, let active = summary.active, !diff.items.isEmpty {
                    Section {
                        if routineApplied {
                            Label("Routine updated", systemImage: "checkmark.circle.fill")
                                .foregroundStyle(Theme.accent)
                        } else {
                            ForEach(diff.items) { item in
                                let checked = selectedIds.contains(item.id)
                                Button {
                                    if checked { selectedIds.remove(item.id) } else { selectedIds.insert(item.id) }
                                } label: {
                                    HStack(spacing: 10) {
                                        Image(systemName: checked ? "checkmark.circle.fill" : "circle")
                                            .foregroundStyle(checked ? AnyShapeStyle(Theme.accent) : AnyShapeStyle(.tertiary))
                                        Text(diffLabel(item))
                                            .foregroundStyle(Theme.Ink.primary)
                                            .multilineTextAlignment(.leading)
                                        Spacer(minLength: 0)
                                    }
                                    .contentShape(.rect)
                                }
                                .buttonStyle(.plain)
                            }
                            Button {
                                let picked = selectedIds
                                model.change { RoutineOps.applyActiveDiff(&$0, diff: diff, active: active, selectedIds: picked, catalog: model.catalog) }
                                routineApplied = true
                            } label: {
                                Text(tr("Update {0}", diff.routineName.isEmpty ? String(localized: "routine") : diff.routineName))
                                    .fontWeight(.semibold)
                                    .frame(maxWidth: .infinity)
                            }
                            .buttonStyle(.borderedProminent)
                            .foregroundStyle(Theme.ink)
                            .disabled(selectedIds.isEmpty)
                        }
                    } header: {
                        Text("Update routine?").editorialHeader()
                    }
                    .bentoRowSurface()
                }
            }
            .bentoListCanvas()
            .navigationTitle("Workout saved")
            .toolbar { Button("Done") { dismiss() }.fontWeight(.semibold) }
            .onAppear {
                guard !initializedDiff, let diff = summary.diff else { return }
                initializedDiff = true
                selectedIds = Set(diff.items.filter { $0.kind != .repsChanged }.map(\.id))
            }
        }
        .presentationDetents(summary.diff == nil && workedMuscles.isEmpty ? [.medium] : [.medium, .large])
    }

    private func saveFeedback(workoutKey: String, slug: String, next: AutoRegulation.MuscleFeedback) {
        feedbackDraft[slug] = next
        let valid = Set(model.catalog.meta.muscles)
        let snapshot = feedbackDraft
        let now = model.now
        model.change { s in
            _ = AutoRegulation.setWorkoutFeedback(&s, workoutId: workoutKey, feedback: snapshot, validMuscles: valid, now: now)
        }
        feedbackSaved = true
    }

    @ViewBuilder
    private func feedbackRow(title: LocalizedStringKey, selection: Int, isPicked: Bool, labels: [LocalizedStringKey], onPick: @escaping (Int) -> Void) -> some View {
        HStack(spacing: 8) {
            Text(title)
                .font(.caption)
                .foregroundStyle(Theme.Ink.secondary)
                .frame(width: 66, alignment: .leading)
            HStack(spacing: 6) {
                ForEach(Array(labels.enumerated()), id: \.offset) { idx, label in
                    let value = idx + 1
                    let active = selection == value && isPicked
                    Button {
                        onPick(value)
                    } label: {
                        Text(label)
                            .font(.caption2.weight(active ? .semibold : .regular))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 5)
                            .background(
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .fill(active ? Theme.accent.opacity(0.22) : Color.secondary.opacity(0.10))
                            )
                            .foregroundStyle(active ? Theme.accent : Theme.Ink.primary)
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    private func exName(_ id: String) -> String { model.catalog[id]?.displayName ?? id }

    private func diffLabel(_ item: RoutineOps.RoutineDiffItem) -> String {
        switch item.kind {
        case .addedExercise:
            return tr("Add {0} ({1} sets)", exName(item.exerciseId), item.newSets ?? 1)
        case .removedExercise:
            return tr("Remove {0}", exName(item.exerciseId))
        case .replacedExercise:
            return tr("Replace {0} with {1}", exName(item.oldExerciseId ?? ""), exName(item.exerciseId))
        case .setsChanged:
            return tr("{0}: {1} → {2} sets", exName(item.exerciseId), item.oldSets ?? 1, item.newSets ?? 1)
        case .repsChanged:
            return tr("{0}: {1} → {2} reps", exName(item.exerciseId), item.oldReps ?? 1, item.newReps ?? 1)
        case .reordered:
            return String(localized: "Update exercise order")
        }
    }
}

/// Two notes for one exercise: today's, saved on the entry and
/// optionally pinned for next time, and the standing one in `S.exNotes`, shown every session.
/// While a saved workout is edited only today's note is offered.
struct ExerciseNoteSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let index: Int
    let entry: AppModel.Object
    @State private var note = ""
    @State private var pin = false
    @State private var standing = ""

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("How it went, what to change.", text: $note, axis: .vertical).lineLimit(3...6)
                    Toggle("Show this next time", isOn: $pin).disabled(note.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                } header: { Text("This session") } footer: { Text("Brings it up again the next time you train this exercise.") }
                if !model.isEditingSaved {
                    Section("Always for this exercise") {
                        TextField("Seat height, pin position, a form cue.", text: $standing, axis: .vertical).lineLimit(2...4)
                    }
                }
            }
            .navigationTitle(model.catalog[entry["id"]?.stringValue ?? ""]?.displayName ?? String(localized: "Note"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button("Save") { save(); dismiss() } }
            }
        }
        .presentationDetents([.medium, .large])
        .onAppear {
            note = entry["note"]?.stringValue ?? ""
            pin = entry["notePin"] == .bool(true)
            standing = ActiveEdit.standingNote(model.root, entry["id"]?.stringValue ?? "") ?? ""
        }
    }

    private func save() {
        let today = String(note.trimmingCharacters(in: .whitespacesAndNewlines).prefix(ActiveEdit.noteMax))
        let always = String(standing.trimmingCharacters(in: .whitespacesAndNewlines).prefix(ActiveEdit.noteMax))
        let (i, id, keep, pinned) = (index, entry["id"]?.stringValue ?? "", !model.isEditingSaved, pin)
        model.change { s in
            if var a = s["active"]?.object, var list = a["entries"]?.arrayValue, list.indices.contains(i), var e = list[i].object {
                e["note"] = today.isEmpty ? nil : .string(today)
                e["notePin"] = !today.isEmpty && pinned ? .bool(true) : nil
                list[i] = .object(e); a["entries"] = .array(list); s["active"] = .object(a)
            }
            if keep {
                var notes = s["exNotes"]?.object ?? [:]
                notes[id] = always.isEmpty ? nil : .string(always)
                s["exNotes"] = .object(notes)
            }
        }
    }
}

/// The weigh-in before a workout: today's body weight, or skip.
private struct WeighInRow: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dynamicTypeSize) private var typeSize
    let done: (Double?) -> Void
    @State private var text = ""

    var body: some View {
        // At accessibility sizes the buttons get their own line instead of breaking letter by letter.
        let layout = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 10))
            : AnyLayout(HStackLayout())
        layout {
            HStack {
                TextField(BodyData.weights(model.root).last.map { Format.number($0.weight) } ?? "–", text: $text)
                    .keyboardType(.decimalPad)
                    .font(.system(.title3, design: .rounded).weight(.medium))
                    .monospacedDigit()
                Text(model.settings.unit).foregroundStyle(Theme.Ink.secondary)
            }
            HStack {
                Button("Skip") { done(nil) }
                    .buttonStyle(.bordered)
                    .buttonBorderShape(.capsule)
                Button("Save") { done(Double(text.replacingOccurrences(of: ",", with: "."))) }
                    .buttonStyle(.borderedProminent)
                    .buttonBorderShape(.capsule)
                    .foregroundStyle(Theme.ink)
                    .disabled(Double(text.replacingOccurrences(of: ",", with: ".")).map { $0 <= 0 } ?? true)
            }
        }
    }
}
