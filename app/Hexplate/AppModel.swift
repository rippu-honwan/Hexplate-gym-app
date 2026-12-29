import Foundation
import HexplateCore
import Observation

/// The app's state: the loaded document and what the screens show of it.
@MainActor
@Observable
final class AppModel {
    private let store = StateStore(directory: URL.applicationSupportDirectory.appending(path: "Hexplate"))

    private(set) var document: StateDocument?
    /// Monotonic counter incremented whenever `document` reloads (cheap staleness trigger for views).
    private(set) var documentRevision: Int = 0
    private(set) var history: History?
    /// The History list: one section per month, newest first.
    private(set) var months: [Month] = []
    var errorMessage: String?

    struct Month: Identifiable {
        let id: String        // "2026-11"
        let title: String     // "November 2026"
        var items: [Item]
    }

    /// One workout as the History list shows it, worked out once.
    struct Item: Identifiable {
        let id: String
        let workout: Workout
        let weekday: String   // "SAT"
        let day: String       // "14"
        let dateSpoken: String
        let metrics: [String]
    }

    /// The device's day, refreshed when the app comes to the front.
    var today = Day.today()
    /// The live workout screen is up (it can be minimised while the session runs).
    var showWorkout = false
    /// The year "Your year" shows full screen (WrappedStory), nil when closed.
    var wrappedYear: Int?
    enum GymSegment: String {
        case plan, programmes, exercises
    }

    /// The tab on screen.
    var tab = "today"
    /// Active segment inside the Gym tab.
    var gymSegment: GymSegment = .plan
    /// Incremented by Gym deep links so GymView pops its NavigationStack even if gymSegment did not change.
    var gymResetToken = 0
    /// Presents the Body weight entry sheet on the Profile tab.
    var presentWeightSheet = false
    /// Set when hexplate://weigh-in arrived while a RootView fullScreenCover was open; promoted in cover onDismiss.
    var pendingCoverWeighIn = false
    /// Consumed by ProfileView once no modal sheet is open (dismissing Settings/Import/LogPast first if needed).
    var weighInRequested = false
    /// True while a sheet owned by NutritionView is presented; cleared ONLY in the sheet's `onDismiss`
    /// so ProfileView waits for dismissal animation completion before presenting `WeightEntry`.
    var nutritionSheetOpen = false
    /// True while a sheet owned by HomeView is presented; cleared ONLY in the sheet's `onDismiss`
    /// so ProfileView waits for dismissal animation completion before presenting `WeightEntry`.
    var homeSheetOpen = false
    /// True while a top-level sheet owned by AnalysisView is presented; cleared ONLY in `onDismiss`.
    var analysisSheetOpen = false
    /// In-flight off-main-actor fatigue model solver task (R3).
    private var fatigueRefreshTask: Task<Void, Never>?

    private static let aiUndoStackKey = "aiCoachUndoStack"
    private static let aiAppliedTokensKey = "aiCoachAppliedTokens"

    /// Device-local LIFO stack of accepted AI Coach batches for the current day (never persisted in `state.json`).
    private(set) var aiUndoStack: [AIUndoRecord] = []
    private var aiAppliedTokens: [String: String] = [:]

    var lastAIUndoRecord: AIUndoRecord? { aiUndoStack.last }
    var aiUndoStatus: AIUndo.Status? {
        lastAIUndoRecord.map { AIUndo.status(of: $0, in: root, today: today) }
    }
    /// Start set pressed on the phone, and the set the watch says it records.
    var watchStart: WatchSet?
    var watchDone: WatchSet?
    var watchRecording: WatchSet?

    /// The watch's active calories so far for the running workout (its id), from Apple Health.
    var watchKcal: (wid: String, kcal: Double)?

    struct WatchSet: Equatable {
        let entryIdx: Int
        let setIdx: Int
        let at: Double
    }

    init() {
        load(store.load())
        loadAIUndoState()
        pruneExpiredAIUndo()
    }

    // MARK: Reading

    var root: [String: JSONValue] { document?.root ?? [:] }
    var catalog: ExerciseCatalog { history?.catalog ?? .builtIn }
    var settings: ProfileSettings { history?.settings ?? ProfileSettings([:]) }

    /// A routine as the plan screens show it; `slots` are its planned exercises as stored.
    struct Routine: Identifiable {
        let id: String
        let name: String
        let symbol: String
        let slots: [[String: JSONValue]]
        let isAIClone: Bool
        let cloneOf: String?
        let folderId: String?
        let isArchived: Bool
    }

    private func parseRoutine(_ v: JSONValue) -> Routine? {
        guard let r = v.object, let id = r["id"]?.stringValue else { return nil }
        return Routine(
            id: id,
            name: r["name"]?.stringValue ?? "",
            symbol: Glyph.symbol(r["emoji"]?.stringValue),
            slots: (r["ex"]?.arrayValue ?? []).compactMap(\.object),
            isAIClone: RoutineOps.isAIClone(r),
            cloneOf: r["cloneOf"]?.stringValue,
            folderId: RoutineOps.folderId(r, in: root),
            isArchived: RoutineOps.isArchived(r)
        )
    }

    /// Active user-visible routines only (ephemeral `aiClone` and archived routines are hidden from lists/pickers).
    var routines: [Routine] {
        (root["routines"]?.arrayValue ?? []).compactMap(parseRoutine).filter { !$0.isAIClone && !$0.isArchived }
    }

    /// Archived user routines (shown in the collapsible Archived section in Plan).
    var archivedRoutines: [Routine] {
        (root["routines"]?.arrayValue ?? []).compactMap(parseRoutine).filter { !$0.isAIClone && $0.isArchived }
    }

    /// Routine folders in display order.
    var routineFolders: [RoutineOps.RoutineFolder] {
        RoutineOps.folders(root)
    }

    /// Looks up any routine by ID, including ephemeral `aiClone` and archived routines.
    func routine(_ id: String) -> Routine? {
        (root["routines"]?.arrayValue ?? []).first { $0.object?["id"]?.stringValue == id }.flatMap(parseRoutine)
    }

    // MARK: Writing

    /// A profile that has nothing in it yet.
    // ponytail: only the keys Hexplate reads; an absent key means its default.
    private static let empty = try! StateDocument(data: Data(
        #"{"unit":"kg","workouts":[],"routines":[],"week":{},"dayPlan":{},"bodyweight":[],"measurements":[],"customEx":[]}"#.utf8))

    /// Every change to the profile goes through here: stamped for sync, saved, then shown.
    // ponytail: rebuilds the whole history after each change; narrow it when a profile is large
    // enough for an edit to feel slow.
    /// Removes a saved workout from the history for good.
    func deleteWorkout(id: String) {
        change { s in s["workouts"] = .array((s["workouts"]?.arrayValue ?? []).filter { $0.object?["id"]?.stringValue != id }) }
    }

    /// Inserts or updates a meal locally and enqueues its HealthKit write outbox op only when
    /// HealthKit-relevant fields changed (starring or editing notes alone skips Apple Health churn).
    func upsertMeal(_ meal: Nutrition.Meal) {
        let previous = Nutrition.meal(root, id: meal.id)
        change { _ = Nutrition.upsertMeal(&$0, meal) }
        if let stamped = Nutrition.meal(root, id: meal.id),
           previous == nil || stamped.differsForHealthKit(from: previous!) {
            HealthService.shared.enqueueMealUpsert(stamped, root: root)
        }
    }

    /// Toggles a meal's starred flag locally without rewriting Apple Health samples.
    func toggleMealStar(id: String) {
        change { _ = Nutrition.toggleMealStar(&$0, id: id) }
    }

    /// Tombstones a meal locally and enqueues its HealthKit delete outbox op (local meal photos
    /// remain on disk until safe orphan GC after tombstone retention).
    func deleteMeal(id: String) {
        change { _ = Nutrition.deleteMeal(&$0, id: id) }
        if let ts = root["meals"]?.object?[id]?.object?["_ts"]?.numberValue, ts > 0 {
            HealthService.shared.enqueueMealDelete(mealId: id, ts: ts, root: root)
        }
    }

    /// Saves nutrition goal overrides (or `{}` on reset so whole-key LWW propagates across devices).
    func setNutritionGoals(_ goals: Nutrition.Goals) {
        change { Nutrition.setGoals(&$0, goals) }
    }

    /// Manually adds or edits a daily supplement, preserving start/stop history and syncing via `supplements`.
    @discardableResult
    func upsertSupplement(
        existingId: String? = nil,
        presetId: String? = nil,
        name: String,
        nameEn: String? = nil,
        nameZh: String? = nil,
        nameJa: String? = nil,
        dose: Double? = nil,
        unit: Supplements.Unit? = nil,
        kind: Supplements.Kind,
        kcal: Double? = nil,
        protein: Double? = nil,
        carbs: Double? = nil,
        fat: Double? = nil,
        startedOn: String,
        note: String? = nil
    ) throws -> Supplements.ManualEditOutcome {
        var result: Result<Supplements.ManualEditOutcome, Error>!
        change { s in
            var copy = s
            do {
                let outcome = try Supplements.upsertManual(
                    &copy,
                    existingId: existingId,
                    presetId: presetId,
                    name: name,
                    nameEn: nameEn,
                    nameZh: nameZh,
                    nameJa: nameJa,
                    dose: dose,
                    unit: unit,
                    kind: kind,
                    kcal: kcal,
                    protein: protein,
                    carbs: carbs,
                    fat: fat,
                    startedOn: startedOn,
                    note: note,
                    today: today,
                    language: Theme.language
                )
                s = copy
                result = .success(outcome)
            } catch {
                result = .failure(error)
            }
        }
        return try result.get()
    }

    /// Stops an active supplement as of `stoppedOn` (defaults to today), preserving regimen history.
    @discardableResult
    func stopSupplement(id: String, stoppedOn: String? = nil) throws -> Supplements.Item {
        var result: Result<Supplements.Item, Error>!
        change { s in
            var copy = s
            do {
                let stopped = try Supplements.stopManual(&copy, id: id, stoppedOn: stoppedOn, today: today)
                s = copy
                result = .success(stopped)
            } catch {
                result = .failure(error)
            }
        }
        return try result.get()
    }

    /// Permanently deletes a supplement entry by `id` (removes it from historical nutrition totals too).
    func deleteSupplement(id: String) {
        change { _ = Supplements.deleteManual(&$0, id: id) }
    }

    /// Reads the synced AI Coach personality and fitness goal questionnaire.
    var coachProfile: CoachProfile.Profile {
        CoachProfile.read(root)
    }

    /// Saves AI Coach profile preferences (writing concrete `{}` when empty for whole-key LWW).
    func setCoachProfile(_ profile: CoachProfile.Profile) {
        change { CoachProfile.write(&$0, profile) }
    }

    /// Updates only the AI Coach personality (`nil` resets to Default) while preserving goal answers.
    func setCoachPersonality(_ personality: CoachProfile.Personality?) {
        var next = coachProfile
        next.personality = personality
        setCoachProfile(next)
    }

    /// One automatic copy of the document a day (Application Support/Hexplate/backups).
    func backupIfDue() { try? store.autoBackup(today: today) }

    func change(_ mutate: (inout [String: JSONValue]) -> Void) {
        var doc = document ?? Self.empty
        doc.change(mutate)
        guard doc != document else { return }
        do {
            try store.save(doc)
            load(doc)
        } catch {
            errorMessage = String(localized: "The change could not be saved. \(error.localizedDescription)")
        }
    }

    /// Throwing atomic save path: mutates a scratch copy, saves to disk, and updates live state
    /// ONLY if both mutation and `store.save` succeed.
    func tryChange(_ mutate: (inout [String: JSONValue]) throws -> Void) throws {
        var doc = document ?? Self.empty
        var thrown: Error?
        doc.change { s in
            var copy = s
            do {
                try mutate(&copy)
                s = copy
            } catch {
                thrown = error
            }
        }
        if let thrown { throw thrown }
        guard doc != document else { return }
        try store.save(doc)
        load(doc)
    }

    // MARK: AI Coach Undo Stack (Device-Local UserDefaults Only)

    private func loadAIUndoState() {
        let defaults = UserDefaults.standard
        if let data = defaults.data(forKey: Self.aiUndoStackKey),
           let decoded = try? JSONDecoder().decode([AIUndoRecord].self, from: data) {
            aiUndoStack = decoded
        }
        if let data = defaults.data(forKey: Self.aiAppliedTokensKey),
           let decoded = try? JSONDecoder().decode([String: String].self, from: data) {
            aiAppliedTokens = decoded
        }
    }

    private func persistAIUndoState() {
        let defaults = UserDefaults.standard
        if aiUndoStack.isEmpty {
            defaults.removeObject(forKey: Self.aiUndoStackKey)
        } else if let data = try? JSONEncoder().encode(aiUndoStack) {
            defaults.set(data, forKey: Self.aiUndoStackKey)
        }
        if aiAppliedTokens.isEmpty {
            defaults.removeObject(forKey: Self.aiAppliedTokensKey)
        } else if let data = try? JSONEncoder().encode(aiAppliedTokens) {
            defaults.set(data, forKey: Self.aiAppliedTokensKey)
        }
    }

    /// Drops undo records and idempotency tokens from previous calendar days.
    func pruneExpiredAIUndo() {
        let filteredStack = aiUndoStack.filter { today <= $0.acceptedDay }
        let filteredTokens = aiAppliedTokens.filter { $0.value == today }
        if filteredStack != aiUndoStack || filteredTokens != aiAppliedTokens {
            aiUndoStack = filteredStack
            aiAppliedTokens = filteredTokens
            persistAIUndoState()
        }
    }

    /// Atomically applies a validated `CoachOps.Preview` via `tryChange` and pushes its
    /// `AIUndoRecord` onto the device-local LIFO stack ONLY after `store.save` succeeds.
    @discardableResult
    func applyCoachPreview(
        _ preview: CoachOps.Preview,
        tokenId: String
    ) throws -> AIUndoRecord? {
        pruneExpiredAIUndo()
        var scratchTokens = aiAppliedTokens
        var record: AIUndoRecord?
        let acceptedAt = now
        let currentToday = today
        try tryChange { s in
            record = try CoachOps.apply(
                preview,
                to: &s,
                currentToday: currentToday,
                acceptToken: tokenId,
                acceptedAt: acceptedAt,
                appliedTokens: &scratchTokens
            )
        }
        aiAppliedTokens = scratchTokens
        if let record {
            aiUndoStack.append(record)
        }
        persistAIUndoState()
        return record
    }

    /// Pops and applies the latest AI Coach undo record (LIFO).
    @discardableResult
    func undoLastAICoachChange() throws -> AIUndo.Outcome? {
        pruneExpiredAIUndo()
        guard let record = aiUndoStack.last else { return nil }
        var outcome: AIUndo.Outcome?
        let currentToday = today
        try tryChange { s in
            outcome = AIUndo.apply(record, to: &s, today: currentToday)
        }
        if let outcome, outcome.status == .available || outcome.status == .expired {
            aiUndoStack.removeLast()
            persistAIUndoState()
        }
        return outcome
    }

    /// Dismisses the top blocked AI undo banner entry without altering the workout document.
    func dismissTopAIUndoBanner() {
        guard !aiUndoStack.isEmpty else { return }
        aiUndoStack.removeLast()
        persistAIUndoState()
    }

    /// Changes one routine in place.
    func changeRoutine(_ id: String, _ mutate: (inout [String: JSONValue]) -> Void) {
        change { s in
            guard var list = s["routines"]?.arrayValue,
                  let i = list.firstIndex(where: { $0.object?["id"] == .string(id) }), var r = list[i].object else { return }
            mutate(&r)
            list[i] = .object(r)
            s["routines"] = .array(list)
        }
    }

    var now: Double { (Date().timeIntervalSince1970 * 1000).rounded() }

    private func load(_ new: StateDocument?) {
        // Before the screens read the names (Settings → Units & language → English exercise names).
        ExerciseNames.style = ExerciseNames.style(language: Theme.language, profile: new?.root ?? [:])
        document = new
        documentRevision &+= 1
        syncAccent(new?.root)
        history = new.map { History(document: $0) }
        months = []
        guard let history else { return }
        for w in history.workouts {
            let date = Day.date(w.date)
            let item = Item(
                id: w.id,
                workout: w,
                weekday: date?.formatted(.dateTime.weekday(.abbreviated).locale(Theme.locale)).uppercased() ?? "",
                day: date.map { String(Calendar.current.component(.day, from: $0)) } ?? "?",
                dateSpoken: date?.formatted(.dateTime.weekday(.wide).day().month(.wide).locale(Theme.locale)) ?? w.date,
                metrics: [history.durationText(w), Self.sets(history.setsDone(w)), history.volumeText(w)].compactMap { $0 }
            )
            let key = String(w.date.prefix(7))
            if months.last?.id == key {
                months[months.count - 1].items.append(item)
            } else {
                let title = date?.formatted(.dateTime.month(.wide).year().locale(Theme.locale)) ?? key
                months.append(Month(id: key, title: title, items: [item]))
            }
        }
    }

    /// The document holds the accent (`Accent`): a pick made on the web shows here from the next
    /// launch, and a document no phone has set up yet takes this phone's own pick.
    private func syncAccent(_ root: [String: JSONValue]?) {
        guard let root else { return }
        if Accent.isSetUp(root) {
            UserDefaults.standard.set(Accent.id(root, for: .phone), forKey: Theme.accentKey)
            return
        }
        let pick = UserDefaults.standard.string(forKey: Theme.accentKey) ?? Accent.defaultId
        // After this load returns: `change` loads again.
        DispatchQueue.main.async { [weak self] in
            self?.change { s in if let next = Accent.adopting(s, phonePick: pick) { s = next } }
        }
    }

    static func sets(_ n: Int) -> String { n == 1 ? String(localized: "1 set") : String(localized: "\(n) sets") }

    func workout(id: String) -> Workout? { history?.workouts.first { $0.id == id } }

    func importFile(_ url: URL) {
        // A file picked outside the app's own folders needs this access window to be readable.
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        do {
            adopt(try StateDocument(data: try Data(contentsOf: url)))
        } catch let error as StateDocument.ReadError {
            errorMessage = switch error {
            case .notJSON: "This file is not valid JSON. Pick the file from \"Export backup (JSON)\"."
            case .notAnObject, .missingWorkouts: "This JSON file is not a Hexplate backup."
            }
        } catch {
            errorMessage = String(localized: "The file could not be read. \(error.localizedDescription)")
        }
    }

    /// The server's copy taken as this device's own, stamps and all (not a change made here), with
    /// the workout running here kept (ServerSync).
    func takeServerCopy(_ server: [String: JSONValue]) {
        var s = server
        s["active"] = root["active"]
        do {
            let doc = try StateDocument(data: JSONEncoder().encode(JSONValue.object(s)))
            try store.save(doc)
            load(doc)
        } catch {
            errorMessage = String(localized: "The server's copy could not be saved. Nothing was changed. \(error.localizedDescription)")
        }
    }

    /// Adopts a merged document from `HexMerge.merge` without restamping merged entries (except
    /// Gyms-derived inventory deltas when a remote device switched `activeEquipId`), keeping the
    /// running local workout (`active`).
    ///
    /// Deliberately no post-merge full restamping: preserves entry-level `_ts`,
    /// `edited`, and `deleted` stamps untouched so cross-device HealthKit sync versions and meal
    /// LWW stamps never inflate on merge, and never enqueues local HealthKit write-outbox items.
    func takeMergedCopy(_ merged: [String: JSONValue]) throws {
        var s = merged
        s["active"] = root["active"]
        do {
            var doc = try StateDocument(root: s)
            // Runs Gyms.sync(prev: s) so a remote `activeEquipId` change updates top-level
            // inventories and stamps only Gyms-derived deltas; strict no-op otherwise.
            doc.change { _ in }
            try store.save(doc)
            load(doc)
            scheduleFatigueModelRefresh()
        } catch {
            errorMessage = String(localized: "The merged copy could not be saved. Nothing was changed. \(error.localizedDescription)")
            throw error
        }
    }

    /// Recomputes `state["fatigueModel"]` off the main actor when the workout/bodyweight/customEx
    /// fingerprint differs from the stored snapshot, with a stale-guard on write (R3).
    func scheduleFatigueModelRefresh() {
        let currentFp = FatigueModel.fingerprint(of: root)
        let storedFp = root["fatigueModel"]?.object?["fingerprint"]?.stringValue
        guard currentFp != storedFp else { return }

        fatigueRefreshTask?.cancel()
        let snapshot = root
        let cat = catalog
        let nowMs = now
        fatigueRefreshTask = Task { @MainActor [weak self] in
            let solved = await Task.detached(priority: .utility) {
                FatigueModel.fitStoredParams(root: snapshot, catalog: cat, now: nowMs, checkCancellation: true)
            }.value
            guard !Task.isCancelled, let self else { return }
            guard FatigueModel.fingerprint(of: self.root) == solved.fingerprint else { return }
            guard self.root["fatigueModel"]?.object?["fingerprint"]?.stringValue != solved.fingerprint else { return }
            if let encoded = FatigueModel.encodeParams(solved) {
                self.change { $0["fatigueModel"] = encoded }
            }
        }
    }

    private func adopt(_ new: StateDocument) {
        do {
            try store.replace(with: new)
            load(new)
        } catch {
            errorMessage = String(localized: "The data could not be saved. Nothing was changed. \(error.localizedDescription)")
        }
    }
}
