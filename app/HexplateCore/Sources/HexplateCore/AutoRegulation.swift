import Foundation

/// Pure, `O(sets)` in-workout load suggestion engine (F10 scoped).
/// Evaluates the latest completed work set against target reps / effort (RIR or RPE) and proposes
/// a conservative `±1 step` adjustment in the exercise's active display unit for remaining undone
/// work sets. Never mutates sets automatically; the user chooses Apply or Dismiss.
public enum AutoRegulation {
    public typealias Object = [String: JSONValue]

    public enum Direction: String, Equatable, Sendable {
        case lighter
        case heavier
    }

    public enum Reason: String, Equatable, Sendable {
        case repsBelowTarget
        case highEffort
        case repsAboveTarget
        case lowEffort
    }

    public struct Suggestion: Equatable, Sendable {
        public let direction: Direction
        public let suggestedStoredWeight: Double
        public let suggestedDisplayWeight: Double
        public let deltaDisplay: Double
        public let displayUnit: String
        public let nextSetIndex: Int
        public let afterSetNumber: Int
        public let reason: Reason
        public let prediction: FatigueModel.NextSetPrediction?

        public init(
            direction: Direction,
            suggestedStoredWeight: Double,
            suggestedDisplayWeight: Double,
            deltaDisplay: Double,
            displayUnit: String,
            nextSetIndex: Int,
            afterSetNumber: Int,
            reason: Reason,
            prediction: FatigueModel.NextSetPrediction? = nil
        ) {
            self.direction = direction
            self.suggestedStoredWeight = suggestedStoredWeight
            self.suggestedDisplayWeight = suggestedDisplayWeight
            self.deltaDisplay = deltaDisplay
            self.displayUnit = displayUnit
            self.nextSetIndex = nextSetIndex
            self.afterSetNumber = afterSetNumber
            self.reason = reason
            self.prediction = prediction
        }
    }

    /// Stage 2 fatigue-aware evaluator combining `AutoRegulation.evaluate` with `FatigueModel.predictNextSet`.
    ///
    /// Go/No-Go gate (Condition R1):
    /// - Until `params.validated == true`, this NEVER shifts weight beyond the legacy `evaluate(...)`
    ///   heuristic; any available `NextSetPrediction` is attached strictly as display-only metadata.
    /// - Once `params.validated == true` and the exercise has a persisted baseline plus a clean-tagged
    ///   completed set (`limit` / `slowed` / `failure`), suggests a conservatively capped `±2 step`
    ///   load adjustment driven by live `u_day` + two-compartment `F_mech`.
    public static func evaluateWithFatigue(
        entry: Object,
        active: Object,
        state: Object,
        now: Double,
        catalog: ExerciseCatalog
    ) -> Suggestion? {
        guard state["autoRegSuggest"] != .bool(false) else { return nil }
        let params = FatigueModel.resolveParams(state)
        let pred = FatigueModel.predictNextSet(
            entry: entry,
            active: active,
            state: state,
            params: params,
            now: now,
            catalog: catalog
        )

        let legacy = evaluate(entry: entry, state: state, catalog: catalog)
        guard params.validated, let pred, let recDisplay = pred.recommendedDisplayWeight else {
            guard let legacy else { return nil }
            return Suggestion(
                direction: legacy.direction,
                suggestedStoredWeight: legacy.suggestedStoredWeight,
                suggestedDisplayWeight: legacy.suggestedDisplayWeight,
                deltaDisplay: legacy.deltaDisplay,
                displayUnit: legacy.displayUnit,
                nextSetIndex: legacy.nextSetIndex,
                afterSetNumber: legacy.afterSetNumber,
                reason: legacy.reason,
                prediction: pred
            )
        }

        // Scope guards matching `evaluate(...)`
        let exId = entry["id"]?.stringValue ?? ""
        guard !exId.isEmpty,
              entry["noProg"] != .bool(true),
              entry["plan"]?.object?["kind"] != .string("programme") else {
            return legacy
        }
        var cfg = entry["target"]?.object ?? [:]
        cfg["id"] = .string(exId)
        guard RoutineOps.mode(cfg, catalog: catalog) == "reps",
              !RoutineOps.isBodyweight(cfg, catalog: catalog),
              !Session.isAssisted(cfg, catalog),
              !Session.isPerSide(cfg) else {
            return legacy
        }

        let storedUnit = state["unit"] == .string("lb") ? "lb" : "kg"
        let displayUnit = Session.exerciseUnit(state, exId)
        let rawInc = cfg["inc"]?.num ?? 0
        let step = rawInc > 0
            ? Session.convertIncrement(rawInc, from: storedUnit, to: displayUnit)
            : Session.defaultIncrement(exId, unit: displayUnit, catalog)
        guard step > 0 else { return legacy }
        let floor = Session.barFloor(state, exId, catalog, inUnit: displayUnit)

        let sets = entry["sets"]?.arrayValue ?? []
        var workCount = 0
        var lastDoneRow: Object?
        var lastDoneNum = 0
        var nextIdx: Int?
        var nextRow: Object?
        for (i, val) in sets.enumerated() {
            guard !Session.isWarmup(val), let row = val.object else { continue }
            workCount += 1
            if row["done"] == .bool(true) {
                lastDoneRow = row
                lastDoneNum = workCount
            } else if nextIdx == nil {
                nextIdx = i
                nextRow = row
            }
        }
        guard let doneRow = lastDoneRow, let nIdx = nextIdx, let nRow = nextRow,
              !isSpecialRow(doneRow), !isSpecialRow(nRow),
              nRow["weightOrigin"] != .string("manual"),
              let doneStoredW = doneRow["w"]?.numberValue, doneStoredW > 0,
              let nextStoredW = nRow["w"]?.numberValue, nextStoredW > 0 else {
            return legacy
        }

        let stop = EffortStop.of(doneRow)
        if stop == .pain { return nil }
        let hasCleanSignal = stop == .limit || stop == .slowed || doneRow["failure"] == .bool(true)
        guard hasCleanSignal else { return legacy }

        let doneDisplay = Session.weightToDisplay(doneStoredW, storedUnit: storedUnit, displayUnit: displayUnit)
        let nextDisplay = Session.weightToDisplay(nextStoredW, storedUnit: storedUnit, displayUnit: displayUnit)

        // Cap adjustment conservatively to ±2 steps from completed set weight
        let clamped = min(doneDisplay + 2.0 * step, max(floor, max(doneDisplay - 2.0 * step, recDisplay)))
        let suggestedDisplay = Session.snapWeight(max(floor, clamped), step)
        let delta = Session.round1(suggestedDisplay - nextDisplay)
        guard abs(delta) >= step - 1e-6 else { return nil }

        let direction: Direction = delta < 0 ? .lighter : .heavier
        let reason: Reason = direction == .lighter ? .highEffort : .lowEffort
        let suggestedStored = Session.weightToStored(suggestedDisplay, displayUnit: displayUnit, storedUnit: storedUnit)
        return Suggestion(
            direction: direction,
            suggestedStoredWeight: suggestedStored,
            suggestedDisplayWeight: suggestedDisplay,
            deltaDisplay: delta,
            displayUnit: displayUnit,
            nextSetIndex: nIdx,
            afterSetNumber: lastDoneNum,
            reason: reason,
            prediction: pred
        )
    }

    /// Convenience wrapper that resolves exercise unit, converted increment, bar floor, and mode
    /// once per entry before calling the pure `O(sets)` evaluator.
    public static func evaluate(entry: Object, state: Object, catalog: ExerciseCatalog) -> Suggestion? {
        guard state["autoRegSuggest"] != .bool(false) else { return nil }
        let exId = entry["id"]?.stringValue ?? ""
        guard !exId.isEmpty else { return nil }
        var cfg = entry["target"]?.object ?? [:]
        cfg["id"] = .string(exId)
        let storedUnit = state["unit"] == .string("lb") ? "lb" : "kg"
        let displayUnit = Session.exerciseUnit(state, exId)
        let mode = RoutineOps.mode(cfg, catalog: catalog)
        let isBodyweight = RoutineOps.isBodyweight(cfg, catalog: catalog)
        let isAssisted = Session.isAssisted(cfg, catalog)
        let isPerSide = Session.isPerSide(cfg)

        let rawInc = cfg["inc"]?.num ?? 0
        let step: Double = if rawInc > 0 {
            Session.convertIncrement(rawInc, from: storedUnit, to: displayUnit)
        } else {
            Session.defaultIncrement(exId, unit: displayUnit, catalog)
        }
        let floor = Session.barFloor(state, exId, catalog, inUnit: displayUnit)

        return evaluate(
            entry: entry,
            storedUnit: storedUnit,
            displayUnit: displayUnit,
            step: step,
            floor: floor,
            mode: mode,
            isBodyweight: isBodyweight,
            isAssisted: isAssisted,
            isPerSide: isPerSide,
            enabled: true
        )
    }

    /// Pure `O(sets)` evaluator taking pre-resolved inputs (safe to call on hot view passes).
    public static func evaluate(
        entry: Object,
        storedUnit: String,
        displayUnit: String,
        step: Double,
        floor: Double,
        mode: String,
        isBodyweight: Bool,
        isAssisted: Bool,
        isPerSide: Bool,
        enabled: Bool
    ) -> Suggestion? {
        guard enabled,
              mode == "reps",
              !isBodyweight,
              !isAssisted,
              !isPerSide,
              step > 0,
              entry["noProg"] != .bool(true),
              entry["plan"]?.object?["kind"] != .string("programme") else { return nil }

        let target = entry["target"]?.object ?? [:]
        let targetCeiling = target["reps"]?.num ?? 0
        guard targetCeiling >= 1 else { return nil }
        let rawMin = target["repsMin"]?.num ?? 0
        let targetFloor = (rawMin > 0 && rawMin < targetCeiling) ? rawMin : targetCeiling

        let sets = entry["sets"]?.arrayValue ?? []
        guard !sets.isEmpty else { return nil }

        // Locate the latest completed work set and the first remaining undone work set.
        var workCount = 0
        var lastDoneRow: Object?
        var lastDoneSetNumber = 0
        var nextUndoneIndex: Int?
        var nextUndoneRow: Object?
        var remainingUndoneCount = 0

        for (i, val) in sets.enumerated() {
            guard !Session.isWarmup(val), let row = val.object else { continue }
            workCount += 1
            let isDone = row["done"] == .bool(true)
            if isDone {
                lastDoneRow = row
                lastDoneSetNumber = workCount
            } else {
                remainingUndoneCount += 1
                if nextUndoneIndex == nil {
                    nextUndoneIndex = i
                    nextUndoneRow = row
                }
            }
        }

        guard let doneRow = lastDoneRow,
              let nextIdx = nextUndoneIndex,
              let nextRow = nextUndoneRow else { return nil }

        // Skip special intensity rows (drop sets, rest-pause clusters, per-side rows) and manual overrides.
        guard !isSpecialRow(doneRow), !isSpecialRow(nextRow) else { return nil }
        if nextRow["weightOrigin"] == .string("manual") { return nil }

        guard let doneReps = doneRow["r"]?.numberValue, doneReps.isFinite, doneReps > 0 else { return nil }
        guard let doneStoredW = doneRow["w"]?.numberValue, doneStoredW.isFinite, doneStoredW > 0 else { return nil }
        guard let nextStoredW = nextRow["w"]?.numberValue, nextStoredW.isFinite, nextStoredW > 0 else { return nil }

        let doneDisplay = Session.weightToDisplay(doneStoredW, storedUnit: storedUnit, displayUnit: displayUnit)
        let nextDisplay = Session.weightToDisplay(nextStoredW, storedUnit: storedUnit, displayUnit: displayUnit)

        let stop = EffortStop.of(doneRow)
        if stop == .pain { return nil }
        let rir = doneRow["rir"]?.numberValue
        let rpe = doneRow["rpe"]?.numberValue
        let failure = doneRow["failure"] == .bool(true) || stop == .limit
        let effectiveRIR: Double? = rir ?? rpe.map { max(0, 10 - $0) } ?? EffortStop.transitionalRir(stop)

        // Determine direction and reason conservatively.
        let decision: (Direction, Reason)?
        if doneReps <= targetFloor - 2 {
            decision = (.lighter, .repsBelowTarget)
        } else if failure && doneReps < targetFloor {
            decision = (.lighter, .highEffort)
        } else if let eff = effectiveRIR, (eff <= 0.5 && doneReps < targetFloor) || (eff == 0 && remainingUndoneCount >= 2) {
            decision = (.lighter, .highEffort)
        } else if doneReps >= targetCeiling + 3 {
            decision = (.heavier, .repsAboveTarget)
        } else if let eff = effectiveRIR, eff >= 4.0 && doneReps >= targetCeiling {
            decision = (.heavier, .lowEffort)
        } else {
            decision = nil
        }

        guard let (direction, reason) = decision else { return nil }

        // Anchor the suggested load to the completed set's weight, snapped in display unit.
        let rawTarget = direction == .lighter ? max(floor, doneDisplay - step) : (doneDisplay + step)
        let suggestedDisplay = Session.snapWeight(max(floor, rawTarget), step)
        let delta = Session.round1(suggestedDisplay - doneDisplay)
        if direction == .lighter && delta >= -1e-6 { return nil }
        if direction == .heavier && delta <= 1e-6 { return nil }

        // Display-space idempotence: if the next undone set already matches the suggestion, return nil.
        let snappedNextDisplay = Session.snapWeight(nextDisplay, step)
        if abs(suggestedDisplay - nextDisplay) < 1e-3 || abs(suggestedDisplay - snappedNextDisplay) < 1e-6 {
            return nil
        }

        let suggestedStored = Session.weightToStored(suggestedDisplay, displayUnit: displayUnit, storedUnit: storedUnit)
        return Suggestion(
            direction: direction,
            suggestedStoredWeight: suggestedStored,
            suggestedDisplayWeight: suggestedDisplay,
            deltaDisplay: delta,
            displayUnit: displayUnit,
            nextSetIndex: nextIdx,
            afterSetNumber: lastDoneSetNumber,
            reason: reason
        )
    }

    /// Applies `suggestion.suggestedStoredWeight` to all remaining undone straight work sets
    /// starting at `suggestion.nextSetIndex`. Completed sets and warm-ups are never touched.
    public static func apply(_ suggestion: Suggestion, to sets: inout [JSONValue]) {
        guard sets.indices.contains(suggestion.nextSetIndex) else { return }
        for i in suggestion.nextSetIndex..<sets.count {
            guard !Session.isWarmup(sets[i]), var row = sets[i].object else { continue }
            guard row["done"] != .bool(true), !isSpecialRow(row) else { continue }
            row["w"] = .number(suggestion.suggestedStoredWeight)
            sets[i] = .object(row)
        }
    }

    private static func isSpecialRow(_ row: Object) -> Bool {
        if row["type"] == .string("dropset") || row["type"] == .string("restpause") || row["type"] == .string("myorep") { return true }
        if let drops = row["drops"]?.arrayValue, !drops.isEmpty { return true }
        if let clusters = row["clusters"]?.arrayValue, !clusters.isEmpty { return true }
        if Session.isSideSet(.object(row)) { return true }
        return false
    }

    // MARK: - F10b: Post-Workout Micro Bio-Feedback & Per-Muscle Volume Guidance

    /// Quick 3-axis subjective check-in stored on a completed workout under `workout["feedback"][muscleSlug]`.
    /// Sync semantics: `SyncStamps.stampEntry` tracks `feedback` as a single `_f["feedback"]` field,
    /// so concurrent edits to different muscles on two devices resolve whole-object LWW.
    public struct MuscleFeedback: Codable, Equatable, Sendable {
        /// 1 = Low, 2 = Good, 3 = High
        public let pump: Int
        /// 1 = Fresh, 2 = Moderate, 3 = High
        public let soreness: Int
        /// 1 = Good, 2 = Tight, 3 = Discomfort
        public let joint: Int

        public init(pump: Int, soreness: Int, joint: Int) {
            self.pump = Self.clamp(pump)
            self.soreness = Self.clamp(soreness)
            self.joint = Self.clamp(joint)
        }

        private static func clamp(_ v: Int) -> Int { min(3, max(1, v)) }

        public var jsonValue: JSONValue {
            .object([
                "pump": .number(Double(pump)),
                "soreness": .number(Double(soreness)),
                "joint": .number(Double(joint)),
            ])
        }

        public static func from(_ value: JSONValue?) -> MuscleFeedback? {
            guard let o = value?.object,
                  let p = o["pump"]?.numberValue, p.isFinite,
                  let s = o["soreness"]?.numberValue, s.isFinite,
                  let j = o["joint"]?.numberValue, j.isFinite else { return nil }
            return MuscleFeedback(pump: Int(p.rounded()), soreness: Int(s.rounded()), joint: Int(j.rounded()))
        }
    }

    /// Per-muscle advice derived in strict top-down precedence from recent 21-day bio-feedback.
    /// Joint discomfort maps to per-muscle `.swapOrReduce` / `.monitorJoint`, never a global deload.
    public enum VolumeAdvice: String, Equatable, Sendable {
        case swapOrReduce
        case monitorJoint
        case reduceSets
        case roomForMore
        case onTrack

        var priorityRank: Int {
            switch self {
            case .swapOrReduce: 0
            case .monitorJoint: 1
            case .reduceSets: 2
            case .roomForMore: 3
            case .onTrack: 4
            }
        }
    }

    public struct FeedbackSample: Equatable, Sendable {
        public let day: String
        public let feedback: MuscleFeedback

        public init(day: String, feedback: MuscleFeedback) {
            self.day = day
            self.feedback = feedback
        }
    }

    public struct FeedbackGuidance: Identifiable, Equatable, Sendable {
        public var id: String { muscle }
        public let muscle: String
        public let advice: VolumeAdvice
        public let latest: MuscleFeedback
        public let sessionsCount: Int

        public init(muscle: String, advice: VolumeAdvice, latest: MuscleFeedback, sessionsCount: Int) {
            self.muscle = muscle
            self.advice = advice
            self.latest = latest
            self.sessionsCount = sessionsCount
        }
    }

    /// Top `limit` worked muscles in a completed workout (using canonical muscle slugs with completed work sets).
    public static func trainedMuscles(in workout: Object, catalog: ExerciseCatalog, limit: Int = 3) -> [String] {
        let canonical = Set(Stats.defaultTargets.map(\.slug))
        var scores: [String: Double] = [:]
        for entry in (workout["entries"]?.arrayValue ?? []).compactMap(\.object) {
            let workSets = (entry["sets"]?.arrayValue ?? []).filter { Session.hasCompletedWork($0) && !Session.isWarmup($0) }.count
            guard workSets > 0,
                  let exId = entry["id"]?.stringValue,
                  let ex = catalog[exId] else { continue }
            for (slug, share) in catalog.muscleWeights(of: ex) where share > 0 && canonical.contains(slug) {
                scores[slug, default: 0] += Double(workSets) * share
            }
        }
        return scores
            .sorted { a, b in abs(a.value - b.value) > 1e-6 ? a.value > b.value : a.key < b.key }
            .prefix(max(0, limit))
            .map(\.key)
    }

    /// Reads normalized `workout["feedback"]`, optionally filtering to `validMuscles`.
    public static func workoutFeedback(of workout: Object, validMuscles: Set<String>? = nil) -> [String: MuscleFeedback] {
        guard let map = workout["feedback"]?.object else { return [:] }
        var out: [String: MuscleFeedback] = [:]
        for (slug, raw) in map {
            if let validMuscles, !validMuscles.contains(slug) { continue }
            if let fb = MuscleFeedback.from(raw) { out[slug] = fb }
        }
        return out
    }

    /// Writes clamped bio-feedback onto a saved workout and bumps `_ts` so `SyncStamps.stampChange`
    /// stamps `_f["feedback"]` for `HexMerge`. Unknown muscle slugs are dropped.
    @discardableResult
    public static func setWorkoutFeedback(
        _ state: inout Object,
        workoutId: String,
        feedback: [String: MuscleFeedback],
        validMuscles: Set<String>,
        now: Double
    ) -> Bool {
        guard var workouts = state["workouts"]?.arrayValue,
              let idx = workouts.firstIndex(where: { $0.object.map(WorkoutEdit.key) == workoutId }),
              var w = workouts[idx].object else { return false }

        var clean: Object = [:]
        for (slug, fb) in feedback where validMuscles.contains(slug) {
            clean[slug] = MuscleFeedback(pump: fb.pump, soreness: fb.soreness, joint: fb.joint).jsonValue
        }
        let nextVal: JSONValue? = clean.isEmpty ? nil : .object(clean)
        if w["feedback"] == nextVal { return false }
        w["feedback"] = nextVal
        w["_ts"] = .number(now)
        workouts[idx] = .object(w)
        state["workouts"] = .array(workouts)
        return true
    }

    /// Strict top-down matrix evaluation for a single muscle's chronological samples within 21 days of `today`.
    public static func evaluateFeedbackAdvice(
        samples: [FeedbackSample],
        today: String,
        weekStart: Int
    ) -> VolumeAdvice {
        guard let todayDate = Day.date(today) else { return .onTrack }
        let cal = Calendar(identifier: .gregorian)
        let recent = samples.compactMap { sample -> (sample: FeedbackSample, daysAgo: Int)? in
            guard let d = Day.date(sample.day),
                  let diff = cal.dateComponents([.day], from: d, to: todayDate).day,
                  diff >= 0, diff <= 21 else { return nil }
            return (sample, diff)
        }
        guard let latest = recent.last else { return .onTrack }

        // Row 1: joint == 3 in >= 2 sessions within 14d OR across >= 2 distinct weeks within 21d.
        let jointDiscomfort = recent.filter { $0.sample.feedback.joint == 3 }
        let discomfortIn14d = jointDiscomfort.filter { $0.daysAgo <= 14 }.count
        let discomfortWeeks = Set(jointDiscomfort.compactMap { Schedule.weekKey($0.sample.day, weekStart: weekStart) }).count
        if discomfortIn14d >= 2 || discomfortWeeks >= 2 {
            return .swapOrReduce
        }

        // Row 2: joint == 3 in latest session only.
        if latest.sample.feedback.joint == 3 {
            return .monitorJoint
        }

        // Row 3: joint <= 2 && soreness == 3 && pump == 1 in >= 2 recent sessions within 21d.
        let overloadCount = recent.filter {
            let fb = $0.sample.feedback
            return fb.joint <= 2 && fb.soreness == 3 && fb.pump == 1
        }.count
        if overloadCount >= 2 {
            return .reduceSets
        }

        // Row 4: joint == 1 && soreness == 1 && pump <= 2 in >= 2 recent sessions within 21d.
        let underStimCount = recent.filter {
            let fb = $0.sample.feedback
            return fb.joint == 1 && fb.soreness == 1 && fb.pump <= 2
        }.count
        if underStimCount >= 2 {
            return .roomForMore
        }

        return .onTrack
    }

    /// Per-muscle actionable guidance from recent 21-day workout bio-feedback, ordered by severity then slug.
    public static func weeklyVolumeGuidance(
        _ state: Object,
        today: String,
        catalog: ExerciseCatalog
    ) -> [FeedbackGuidance] {
        guard Day.date(today) != nil else { return [] }
        let weekStart = state["weekStart"] == .number(0) ? 0 : 1
        let validMuscles = Set(catalog.meta.muscles)
        let workouts = (state["workouts"]?.arrayValue ?? []).compactMap(\.object).enumerated()
            .compactMap { idx, w -> (day: String, start: Double, idx: Int, w: Object)? in
                guard let d = w["d"]?.stringValue, d.count == 10 else { return nil }
                return (d, w["start"]?.num ?? 0, idx, w)
            }
            .sorted { a, b in
                if a.day != b.day { return a.day < b.day }
                if a.start != b.start { return a.start < b.start }
                return a.idx < b.idx
            }

        var byMuscle: [String: [FeedbackSample]] = [:]
        for item in workouts {
            let fbMap = workoutFeedback(of: item.w, validMuscles: validMuscles)
            for (slug, fb) in fbMap {
                byMuscle[slug, default: []].append(FeedbackSample(day: item.day, feedback: fb))
            }
        }

        var out: [FeedbackGuidance] = []
        for (slug, samples) in byMuscle {
            let advice = evaluateFeedbackAdvice(samples: samples, today: today, weekStart: weekStart)
            guard advice != .onTrack, let latest = samples.last else { continue }
            out.append(FeedbackGuidance(muscle: slug, advice: advice, latest: latest.feedback, sessionsCount: samples.count))
        }
        return out.sorted { a, b in
            if a.advice.priorityRank != b.advice.priorityRank { return a.advice.priorityRank < b.advice.priorityRank }
            return a.muscle < b.muscle
        }
    }

    // MARK: - F10c: Mesocycle Muscle Priority (Option b — Writes Explicit `muscleTargets`)

    public enum MusclePriority: String, CaseIterable, Equatable, Sendable {
        case maintain
        case normal
        case focus
    }

    /// Exact fallback weekly set range `Stats.target` uses for `slug`.
    public static func defaultTargetBand(for slug: String) -> [Double]? {
        Stats.defaultTargets.first(where: { $0.slug == slug })?.range
    }

    /// Integer `[lo, hi]` weekly set band in `0...40` (`lo <= hi`) for a priority preset.
    /// Matches `server/hexserver/stats.py target_of()` constraints directly.
    public static func targetBand(for slug: String, priority: MusclePriority) -> [Double]? {
        guard let def = defaultTargetBand(for: slug), def.count == 2 else { return nil }
        let lo0 = max(0, min(40, def[0].rounded()))
        let hi0 = max(lo0, min(40, def[1].rounded()))
        switch priority {
        case .normal:
            return [lo0, hi0]
        case .focus:
            let lo = min(40, lo0 + 2)
            let hi = max(lo, min(40, hi0 + 2))
            return [lo, hi]
        case .maintain:
            let lo = max(2, lo0 - 2)
            let hi = max(lo, min(40, max(4, lo0)))
            return [lo, hi]
        }
    }

    /// Writes explicit `muscleTargets[slug]` and `musclePriority[slug]` as a single source of truth.
    /// Selecting `.normal` removes both keys so `Stats.target` and `server/hexserver/stats.py` use defaults.
    public static func setMusclePriority(_ state: inout Object, slug: String, priority: MusclePriority) {
        var targets = state["muscleTargets"]?.object ?? [:]
        var priorities = state["musclePriority"]?.object ?? [:]
        switch priority {
        case .normal:
            targets[slug] = nil
            priorities[slug] = nil
        case .focus, .maintain:
            guard let band = targetBand(for: slug, priority: priority) else { return }
            targets[slug] = .array(band.map(JSONValue.number))
            priorities[slug] = .string(priority.rawValue)
        }
        state["muscleTargets"] = targets.isEmpty ? nil : .object(targets)
        state["musclePriority"] = priorities.isEmpty ? nil : .object(priorities)
    }

    /// Returns the effective preset priority for `slug`, or `nil` when `muscleTargets[slug]` holds
    /// a custom band that does not match the default or a stored preset (e.g., pre-existing custom
    /// targets, manual stepper edits after Focus/Maintain, or LWW sync drift).
    public static func effectiveMusclePriority(_ state: Object, slug: String) -> MusclePriority? {
        guard let actual = state["muscleTargets"]?.object?[slug]?.arrayValue?.compactMap(\.numberValue),
              actual.count == 2 else {
            return .normal
        }
        let lo = actual[0].rounded()
        let hi = actual[1].rounded()
        if let raw = state["musclePriority"]?.object?[slug]?.stringValue,
           let stored = MusclePriority(rawValue: raw),
           stored != .normal,
           let expected = targetBand(for: slug, priority: stored),
           lo == expected[0], hi == expected[1] {
            return stored
        }
        if let def = targetBand(for: slug, priority: .normal),
           lo == def[0], hi == def[1] {
            return .normal
        }
        return nil
    }

    // MARK: - F10d: Nutrition-Aware Expectations (Theil–Sen Slope + Manual Override)

    public enum NutritionPhase: String, CaseIterable, Equatable, Sendable {
        case surplus
        case maintenance
        case deficit
        case unknown
    }

    public enum NutritionPhaseOverride: String, CaseIterable, Equatable, Sendable {
        case auto
        case deficit
        case maintenance
        case surplus
    }

    public struct PhaseEstimate: Equatable, Sendable {
        public let phase: NutritionPhase
        public let slopeKgPerWeek: Double?
        public let distinctDaysCount: Int
        public let spanDays: Int
        public let isManualOverride: Bool

        public init(
            phase: NutritionPhase,
            slopeKgPerWeek: Double?,
            distinctDaysCount: Int,
            spanDays: Int,
            isManualOverride: Bool
        ) {
            self.phase = phase
            self.slopeKgPerWeek = slopeKgPerWeek
            self.distinctDaysCount = distinctDaysCount
            self.spanDays = spanDays
            self.isManualOverride = isManualOverride
        }
    }

    public static func nutritionPhaseOverride(_ state: Object) -> NutritionPhaseOverride {
        state["nutritionPhaseOverride"]?.stringValue.flatMap(NutritionPhaseOverride.init(rawValue:)) ?? .auto
    }

    /// Evaluates current nutrition phase from manual override or Theil–Sen median body-weight slope.
    /// Automatic detection collapses same-day readings to their daily median and requires:
    /// - >= 8 distinct weigh-in days inside `[today - 30d, today]`
    /// - >= 14 days span between earliest and latest weigh-in day
    /// - latest weigh-in within 7 days of `today`
    /// Threshold: `|slope| >= max(0.25 kg/week, 0.25% of median body weight/week)`.
    public static func nutritionPhase(_ state: Object, today: String) -> PhaseEstimate {
        let override = nutritionPhaseOverride(state)
        switch override {
        case .deficit:
            return PhaseEstimate(phase: .deficit, slopeKgPerWeek: nil, distinctDaysCount: 0, spanDays: 0, isManualOverride: true)
        case .maintenance:
            return PhaseEstimate(phase: .maintenance, slopeKgPerWeek: nil, distinctDaysCount: 0, spanDays: 0, isManualOverride: true)
        case .surplus:
            return PhaseEstimate(phase: .surplus, slopeKgPerWeek: nil, distinctDaysCount: 0, spanDays: 0, isManualOverride: true)
        case .auto:
            break
        }

        guard let todayDate = Day.date(today) else {
            return PhaseEstimate(phase: .unknown, slopeKgPerWeek: nil, distinctDaysCount: 0, spanDays: 0, isManualOverride: false)
        }
        let cal = Calendar(identifier: .gregorian)
        let isLb = state["unit"] == .string("lb")
        let lbToKg = 0.45359237

        // Collect all valid weigh-ins within [today - 30d, today] grouped by day (supports multi-reading `ins`).
        var byDay: [Int: [Double]] = [:]
        for entry in (state["bodyweight"]?.arrayValue ?? []).compactMap(\.object) {
            guard let d = entry["d"]?.stringValue, let date = Day.date(d),
                  let daysAgo = cal.dateComponents([.day], from: date, to: todayDate).day,
                  daysAgo >= 0, daysAgo <= 30 else { continue }
            let dayOffset = -daysAgo // monotonic integer days relative to today (<= 0)
            if let ins = entry["ins"]?.arrayValue, !ins.isEmpty {
                for r in ins {
                    if let w = r.object?["w"]?.numberValue, w.isFinite, w > 0 {
                        byDay[dayOffset, default: []].append(isLb ? w * lbToKg : w)
                    }
                }
            } else if let w = entry["w"]?.numberValue, w.isFinite, w > 0 {
                byDay[dayOffset, default: []].append(isLb ? w * lbToKg : w)
            }
        }

        let daily: [(day: Int, kg: Double)] = byDay.keys.sorted().compactMap { day in
            guard let vals = byDay[day], let med = median(vals) else { return nil }
            return (day, med)
        }
        guard let first = daily.first, let last = daily.last else {
            return PhaseEstimate(phase: .unknown, slopeKgPerWeek: nil, distinctDaysCount: 0, spanDays: 0, isManualOverride: false)
        }
        let spanDays = last.day - first.day
        let daysSinceLatest = -last.day
        guard daily.count >= 8, spanDays >= 14, daysSinceLatest <= 7 else {
            return PhaseEstimate(phase: .unknown, slopeKgPerWeek: nil, distinctDaysCount: daily.count, spanDays: spanDays, isManualOverride: false)
        }

        var pairwiseSlopes: [Double] = []
        pairwiseSlopes.reserveCapacity(daily.count * (daily.count - 1) / 2)
        for i in 0..<daily.count {
            for j in (i + 1)..<daily.count {
                let dt = Double(daily[j].day - daily[i].day)
                guard dt > 0 else { continue }
                let slopePerWeek = (daily[j].kg - daily[i].kg) / (dt / 7.0)
                if slopePerWeek.isFinite { pairwiseSlopes.append(slopePerWeek) }
            }
        }
        guard let slope = median(pairwiseSlopes), let medianBw = median(daily.map(\.kg)) else {
            return PhaseEstimate(phase: .unknown, slopeKgPerWeek: nil, distinctDaysCount: daily.count, spanDays: spanDays, isManualOverride: false)
        }

        let threshold = max(0.25, 0.0025 * medianBw)
        let phase: NutritionPhase = if slope <= -threshold {
            .deficit
        } else if slope >= threshold {
            .surplus
        } else {
            .maintenance
        }
        let roundedSlope = (slope * 100).rounded() / 100
        return PhaseEstimate(
            phase: phase,
            slopeKgPerWeek: roundedSlope,
            distinctDaysCount: daily.count,
            spanDays: spanDays,
            isManualOverride: false
        )
    }

    /// Single Core helper for live progression stall relaxation: returns `1` iff `autoRegSuggest` is
    /// enabled (default true) and the effective nutrition phase on `today` is `.deficit`; else `0`.
    public static func deficitStallTolerance(_ state: Object, today: String) -> Int {
        guard state["autoRegSuggest"] != .bool(false) else { return 0 }
        return nutritionPhase(state, today: today).phase == .deficit ? 1 : 0
    }

    private static func median(_ values: [Double]) -> Double? {
        guard !values.isEmpty else { return nil }
        let s = values.sorted()
        let mid = s.count / 2
        return s.count % 2 == 1 ? s[mid] : (s[mid - 1] + s[mid]) / 2.0
    }
}
