import Foundation

/// Deterministic offline adapter that trims and swaps a planned routine to fit today's available
/// time and equipment without modifying the user's saved `week` or `routines`.
///
/// Adapted workouts credit today's schedule/rotation via `routineIds = sourceRoutineIds`, isolate
/// progression via `noProg = true` on every entry (`excludeFromProgression = true`), skip
/// `RoutineOps.diffActiveRoutine` via `adaptedFrom`, and carry `gym` via `Gyms.tagSession`.
/// Note (v1): other "last time" readers (e.g., set prefill when progression is off, or `setTrend`)
/// may still read sets logged during an adapted session.
public enum SessionGenerator {
    public typealias Object = [String: JSONValue]

    public enum EquipmentPreset: String, CaseIterable, Identifiable, Sendable {
        case currentGym
        case dumbbellsOnly
        case hotelGym
        case bodyweightOnly

        public var id: String { rawValue }

        /// Built-in equipment vocabulary tokens matching `ExerciseCatalog.builtIn.meta.equipment`.
        public var presetTokens: [String]? {
            switch self {
            case .currentGym: nil
            case .dumbbellsOnly: ["dumbbell", "body weight", "bench"]
            case .hotelGym: ["dumbbell", "cable", "body weight", "bench"]
            case .bodyweightOnly: ["body weight", "pull-up bar"]
            }
        }
    }

    public enum Focus: String, CaseIterable, Identifiable, Sendable {
        case auto
        case push
        case pull
        case legs
        case upper
        case fullBody

        public var id: String { rawValue }
    }

    public static let timePresets: [Int] = [20, 30, 45, 60]
    static let workSetSeconds: Double = 45

    /// Fixed primary-muscle antagonistic pairs eligible for time-saving supersets (`<= 30m`) in `generate`.
    public static let antagonisticPairs: [(String, String)] = [
        ("chest", "upper-back"),
        ("biceps", "triceps"),
        ("quadriceps", "hamstring"),
    ]

    public struct SwapSummary: Equatable, Sendable {
        public let fromId: String
        public let toId: String

        public init(fromId: String, toId: String) {
            self.fromId = fromId
            self.toId = toId
        }
    }

    public struct AdaptedPlan: Equatable, Sendable {
        public let title: String
        public let sourceRoutineIds: [String]
        public let targetMinutes: Int
        public let equipment: EquipmentPreset
        public let estimatedMinutes: Int
        public let slots: [Object]
        public let swaps: [SwapSummary]
        public let trimmedSets: Int
        public let removedExercises: Int

        public init(
            title: String,
            sourceRoutineIds: [String],
            targetMinutes: Int,
            equipment: EquipmentPreset,
            estimatedMinutes: Int,
            slots: [Object],
            swaps: [SwapSummary],
            trimmedSets: Int,
            removedExercises: Int
        ) {
            self.title = title
            self.sourceRoutineIds = sourceRoutineIds
            self.targetMinutes = targetMinutes
            self.equipment = equipment
            self.estimatedMinutes = estimatedMinutes
            self.slots = slots
            self.swaps = swaps
            self.trimmedSets = trimmedSets
            self.removedExercises = removedExercises
        }
    }

    /// Resolves available equipment tokens for `preset`. Returns `nil` when unrestricted.
    public static func equipmentList(for preset: EquipmentPreset, state: Object) -> [String]? {
        if let tokens = preset.presetTokens { return tokens }
        return ExerciseCatalog.activeProfile(state).map(ExerciseCatalog.equipment(of:))
    }

    /// Effective rest duration in seconds for a routine slot, using the same resolution as the
    /// live rest timer (`sgRest` inside a superset, then `ActiveEdit.exerciseRest`, then `ActiveEdit.defaultRest`).
    public static func slotRestSeconds(_ slot: Object, defaultRest: Double) -> Double {
        let hasSg = slot["sg"]?.stringValue.map { !$0.isEmpty } ?? false
        if hasSg, let sg = slot["sgRest"]?.num, sg > 0 { return sg }
        if let own = ActiveEdit.exerciseRest(slot) { return own }
        return defaultRest
    }

    /// Estimates total session duration in seconds for a list of routine slots.
    public static func estimatedSeconds(slots: [Object], state: Object, catalog: ExerciseCatalog) -> Double {
        let defaultRest = ActiveEdit.defaultRest(state)
        var total = 0.0
        for slot in slots {
            let mode = RoutineOps.mode(slot, catalog: catalog)
            let sets = max(1, Int((slot["sets"]?.num ?? 1).rounded()))
            let rest = slotRestSeconds(slot, defaultRest: defaultRest)
            if mode == "cardio" {
                let mins = max(1, slot["min"]?.num ?? 20)
                total += Double(sets) * (mins * 60 + rest)
            } else if mode == "time" {
                let sec = max(15, slot["sec"]?.num ?? 45)
                let mult = slot["side"] == .bool(true) ? 2.0 : 1.0
                total += Double(sets) * (sec * mult + rest)
            } else {
                total += Double(sets) * (workSetSeconds + rest)
            }
        }
        return total
    }

    public static func estimatedMinutes(slots: [Object], state: Object, catalog: ExerciseCatalog) -> Int {
        max(1, Int((estimatedSeconds(slots: slots, state: state, catalog: catalog) / 60).rounded()))
    }

    /// Deterministically adapts `routineIds` to fit `targetMinutes` and `equipment`.
    public static func adapt(
        _ state: Object,
        routineIds: [String],
        targetMinutes: Int,
        equipment: EquipmentPreset,
        catalog: ExerciseCatalog
    ) -> AdaptedPlan? {
        let clampedMinutes = max(10, min(180, targetMinutes))
        let allRoutines = (state["routines"]?.arrayValue ?? []).compactMap(\.object)
        var seenCanonical = Set<String>()
        var canonicalIds: [String] = []
        var names: [String] = []
        var rawSlots: [Object] = []

        for rid in routineIds {
            guard let r = allRoutines.first(where: { $0["id"] == .string(rid) }) else { continue }
            let canonical = Schedule.canonical(state, rid)
            guard seenCanonical.insert(canonical).inserted else { continue }
            let slots = (r["ex"]?.arrayValue ?? []).compactMap(\.object)
            guard !slots.isEmpty else { continue }
            canonicalIds.append(canonical)
            if let nm = r["name"]?.stringValue, !nm.isEmpty { names.append(nm) }
            rawSlots.append(contentsOf: slots)
        }
        guard !rawSlots.isEmpty else { return nil }

        let trainedIds = trainedExerciseIds(in: state)
        let allowedEquipment = equipmentList(for: equipment, state: state)

        var adaptedSlots: [Object] = []
        var usedExIds = Set<String>()
        var swaps: [SwapSummary] = []
        var removedExercises = 0

        // 1. Equipment adaptation: preserve available exercises, substitute unavailable ones cleanly.
        for slot in rawSlots {
            guard let exId = slot["id"]?.stringValue, !exId.isEmpty else { continue }
            let ex = catalog[exId]
            let available = allowedEquipment == nil || ex.map { catalog.isAvailable($0, with: allowedEquipment!) } ?? true
            if available {
                adaptedSlots.append(slot)
                usedExIds.insert(exId)
            } else if let eq = allowedEquipment,
                      let orig = ex,
                      let sub = findSubstitute(for: orig, mode: RoutineOps.mode(slot, catalog: catalog), equipment: eq, excluding: usedExIds, trainedIds: trainedIds, catalog: catalog) {
                var fresh = RoutineOps.pickedConfig(id: sub.id, catalog: catalog)
                fresh["id"] = .string(sub.id)
                if let sets = slot["sets"]?.num, sets >= 1 { fresh["sets"] = .number(sets) }
                let subMode = RoutineOps.mode(fresh, catalog: catalog)
                if subMode == "reps", let reps = slot["reps"]?.num, reps >= 1 {
                    // Bilateral -> one-limb swap: scale total reps & repsMin by 2 so per-side work stays intact.
                    let doubleForOneLimb = slot["side"] != .bool(true) && fresh["side"] == .bool(true)
                    fresh["reps"] = .number(doubleForOneLimb ? reps * 2 : reps)
                    if let rMin = slot["repsMin"]?.num, rMin > 0, rMin < reps {
                        fresh["repsMin"] = .number(doubleForOneLimb ? rMin * 2 : rMin)
                    }
                } else if subMode == "time", let sec = slot["sec"]?.num, sec >= 5 {
                    fresh["sec"] = .number(sec)
                } else if subMode == "cardio", let min = slot["min"]?.num, min >= 1 {
                    fresh["min"] = .number(min)
                }
                if let rest = ActiveEdit.exerciseRest(slot) {
                    if rest > 0 { fresh["restSec"] = .number(rest) } else { fresh["restOff"] = .bool(true) }
                }
                adaptedSlots.append(fresh)
                usedExIds.insert(sub.id)
                swaps.append(SwapSummary(fromId: exId, toId: sub.id))
            } else {
                removedExercises += 1
            }
        }

        guard !adaptedSlots.isEmpty else { return nil }

        // 2. Time-budget trimming: deterministic back-to-front set trim (floor 2), then trailing exercise trim.
        var trimmedSets = 0
        let budgetSeconds = Double(clampedMinutes) * 60.0

        // Pass 1: trim sets from the back down to 2 sets per exercise (cardio kept as-is).
        while estimatedSeconds(slots: adaptedSlots, state: state, catalog: catalog) > budgetSeconds {
            var trimmedOne = false
            for idx in adaptedSlots.indices.reversed() {
                if RoutineOps.mode(adaptedSlots[idx], catalog: catalog) == "cardio" { continue }
                let sets = Int((adaptedSlots[idx]["sets"]?.num ?? 1).rounded())
                if sets > 2 {
                    adaptedSlots[idx]["sets"] = .number(Double(sets - 1))
                    if let maxS = adaptedSlots[idx]["setsMax"]?.num, Int(maxS) > sets - 1 {
                        adaptedSlots[idx]["setsMax"] = nil
                    }
                    trimmedSets += 1
                    trimmedOne = true
                    if estimatedSeconds(slots: adaptedSlots, state: state, catalog: catalog) <= budgetSeconds {
                        break
                    }
                }
            }
            if !trimmedOne { break }
        }

        // Pass 2: if still over budget, trim trailing exercises while keeping at least 2 (or 1 if <= 2).
        let minExercises = min(2, adaptedSlots.count)
        while adaptedSlots.count > minExercises && estimatedSeconds(slots: adaptedSlots, state: state, catalog: catalog) > budgetSeconds {
            adaptedSlots.removeLast()
            removedExercises += 1
        }

        // Clean up any orphaned superset tags after trimming.
        var jsonSlots = adaptedSlots.map(JSONValue.object)
        RoutineOps.cleanupSupersets(&jsonSlots)
        adaptedSlots = jsonSlots.compactMap(\.object)

        let title = names.isEmpty ? "Adapted workout" : names.joined(separator: " + ")
        return AdaptedPlan(
            title: title,
            sourceRoutineIds: canonicalIds,
            targetMinutes: clampedMinutes,
            equipment: equipment,
            estimatedMinutes: estimatedMinutes(slots: adaptedSlots, state: state, catalog: catalog),
            slots: adaptedSlots,
            swaps: swaps,
            trimmedSets: trimmedSets,
            removedExercises: removedExercises
        )
    }

    /// Deterministically generates a fresh offline workout from recovery & weekly muscle targets
    /// without modifying saved routines or schedule.
    public static func generate(
        _ state: Object,
        targetMinutes: Int,
        equipment: EquipmentPreset,
        focus: Focus,
        now: Double,
        today: String,
        catalog: ExerciseCatalog,
        title: String? = nil
    ) -> AdaptedPlan? {
        let clampedMinutes = max(10, min(180, targetMinutes))
        let knownEquipment = Set(catalog.meta.equipment)
        let allowedEquipment = equipmentList(for: equipment, state: state) ?? catalog.meta.equipment
        let trainedIds = trainedExerciseIds(in: state)

        let targetMuscles = resolveTargetMuscles(focus: focus, state: state, now: now, today: today, catalog: catalog)
        let desiredExercises = clampedMinutes <= 20 ? 3 : clampedMinutes <= 30 ? 4 : clampedMinutes <= 45 ? 5 : 6
        let baseSets = clampedMinutes >= 55 ? 4 : 3

        var slots: [Object] = []
        var usedIds = Set<String>()
        var muscleCursor = 0
        var emptyPasses = 0

        while slots.count < desiredExercises && emptyPasses < targetMuscles.count {
            let slug = targetMuscles[muscleCursor % targetMuscles.count]
            muscleCursor += 1
            if let picked = pickGeneratedExercise(
                for: slug,
                equipment: allowedEquipment,
                knownEquipment: knownEquipment,
                excluding: usedIds,
                trainedIds: trainedIds,
                preferCompound: slots.count < 2,
                catalog: catalog
            ) {
                var cfg = RoutineOps.pickedConfig(id: picked.id, catalog: catalog)
                cfg["id"] = .string(picked.id)
                cfg["sets"] = .number(Double(baseSets))
                let isCompound = isCompoundExercise(picked, catalog: catalog)
                let baseReps: Double = isCompound ? 8 : 12
                let perSide = cfg["side"] == .bool(true)
                cfg["reps"] = .number(perSide ? baseReps * 2 : baseReps)
                slots.append(cfg)
                usedIds.insert(picked.id)
                emptyPasses = 0
            } else {
                emptyPasses += 1
            }
        }

        guard !slots.isEmpty else { return nil }

        // Pair one antagonistic superset when time is tight (<= 30m) and both exercises pass strict checks.
        if clampedMinutes <= 30 && slots.count >= 2 {
            pairAntagonisticSuperset(&slots, equipment: allowedEquipment, knownEquipment: knownEquipment, catalog: catalog)
        }

        // Time-budget trimming (identical deterministic back-to-front pass as `adapt`).
        var trimmedSets = 0
        var removedExercises = 0
        let budgetSeconds = Double(clampedMinutes) * 60.0

        while estimatedSeconds(slots: slots, state: state, catalog: catalog) > budgetSeconds {
            var trimmedOne = false
            for idx in slots.indices.reversed() {
                let sets = Int((slots[idx]["sets"]?.num ?? 1).rounded())
                if sets > 2 {
                    slots[idx]["sets"] = .number(Double(sets - 1))
                    trimmedSets += 1
                    trimmedOne = true
                    if estimatedSeconds(slots: slots, state: state, catalog: catalog) <= budgetSeconds { break }
                }
            }
            if !trimmedOne { break }
        }

        let minExercises = min(2, slots.count)
        while slots.count > minExercises && estimatedSeconds(slots: slots, state: state, catalog: catalog) > budgetSeconds {
            slots.removeLast()
            removedExercises += 1
        }

        var jsonSlots = slots.map(JSONValue.object)
        RoutineOps.cleanupSupersets(&jsonSlots)
        slots = jsonSlots.compactMap(\.object)

        let customTitle = title?.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedTitle = (customTitle?.isEmpty == false) ? customTitle! : focusTitle(focus)
        return AdaptedPlan(
            title: resolvedTitle,
            sourceRoutineIds: [],
            targetMinutes: clampedMinutes,
            equipment: equipment,
            estimatedMinutes: estimatedMinutes(slots: slots, state: state, catalog: catalog),
            slots: slots,
            swaps: [],
            trimmedSets: trimmedSets,
            removedExercises: removedExercises
        )
    }

    /// Builds a live `active` session object from an `AdaptedPlan`.
    /// When `sourceRoutineIds` is non-empty, credits `routineIds` and stamps `adaptedFrom`.
    /// When `sourceRoutineIds` is empty (fresh generated session), stamps `generated = true`.
    /// Always marks every entry `noProg = true` and delegates gym tagging to `Gyms.tagSession`.
    public static func beginAdapted(
        _ state: Object,
        plan: AdaptedPlan,
        bodyweight: Double?,
        id: String,
        now: Double,
        day: String,
        catalog: ExerciseCatalog
    ) -> Object {
        let primaryRid = plan.sourceRoutineIds.first ?? id
        let syntheticRoutine: Object = [
            "id": .string(primaryRid),
            "name": .string(plan.title),
            "ex": .array(plan.slots.map(JSONValue.object)),
        ]
        let rawEntries = Session.entries(state, routine: syntheticRoutine, catalog: catalog, today: day)
        let isolatedEntries: [JSONValue] = rawEntries.map { val in
            guard var e = val.object else { return val }
            e["noProg"] = .bool(true)
            return .object(e)
        }
        var active: Object = [
            "id": .string(id),
            "d": .string(day),
            "start": .number(now),
            "routineIds": .array(plan.sourceRoutineIds.map(JSONValue.string)),
            "name": .string(plan.title),
            "bw": bodyweight.map(JSONValue.number) ?? .null,
            "cur": .number(0),
            "entries": .array(isolatedEntries),
        ]
        if plan.sourceRoutineIds.isEmpty {
            active["generated"] = .bool(true)
        } else {
            active["adaptedFrom"] = .array(plan.sourceRoutineIds.map(JSONValue.string))
        }
        var tempState = state
        tempState["active"] = .object(active)
        Gyms.tagSession(&tempState)
        return tempState["active"]?.object ?? active
    }

    private static func focusTitle(_ focus: Focus) -> String {
        switch focus {
        case .auto: "Quick workout"
        case .push: "Push"
        case .pull: "Pull"
        case .legs: "Legs"
        case .upper: "Upper body"
        case .fullBody: "Full body"
        }
    }

    private static func resolveTargetMuscles(
        focus: Focus,
        state: Object,
        now: Double,
        today: String,
        catalog: ExerciseCatalog
    ) -> [String] {
        switch focus {
        case .push: return ["chest", "deltoids", "triceps"]
        case .pull: return ["upper-back", "biceps"]
        case .legs: return ["quadriceps", "hamstring", "gluteal", "calves"]
        case .upper: return ["chest", "upper-back", "deltoids", "biceps", "triceps"]
        case .fullBody: return ["quadriceps", "chest", "upper-back", "hamstring", "deltoids"]
        case .auto:
            let load = Recovery.loadSummary(state, now: now, catalog: catalog)
            let weekly = Stats.weeklyMuscleSets(state, today: today, catalog: catalog)
            let qualifying = weekly
                .filter { mw in
                    let fat = load.muscles[mw.slug]?.fatigue ?? 0
                    return fat < 0.5 && mw.sets < mw.high
                }
                .sorted { a, b in
                    let aBelow = a.sets < a.low
                    let bBelow = b.sets < b.low
                    if aBelow != bBelow { return aBelow }
                    let aDef = a.low > 0 ? (a.low - a.sets) / a.low : 0
                    let bDef = b.low > 0 ? (b.low - b.sets) / b.low : 0
                    if abs(aDef - bDef) > 1e-6 { return aDef > bDef }
                    let aFat = load.muscles[a.slug]?.fatigue ?? 0
                    let bFat = load.muscles[b.slug]?.fatigue ?? 0
                    if abs(aFat - bFat) > 1e-6 { return aFat < bFat }
                    return a.slug < b.slug
                }
            if qualifying.count >= 2 {
                return Array(qualifying.prefix(3).map(\.slug))
            }
            // Explicit fallback to .fullBody ordered by freshest fatigue then slug.
            let fallback = ["quadriceps", "chest", "upper-back", "hamstring", "deltoids"]
            return fallback.sorted { a, b in
                let af = load.muscles[a]?.fatigue ?? 0
                let bf = load.muscles[b]?.fatigue ?? 0
                if abs(af - bf) > 1e-6 { return af < bf }
                return a < b
            }
        }
    }

    private static func isCompoundExercise(_ ex: Exercise, catalog: ExerciseCatalog) -> Bool {
        ex.secondary.count >= 2 || catalog.muscleWeights(of: ex).count >= 3
    }

    /// Single shared strict equipment filter used by both `findSubstitute` and `generate`.
    /// Requires non-empty equipment present in `knownEquipment`, allowed by `equipment` (or `"body weight"`),
    /// and every accessory present in `equipment`.
    private static func isStrictCandidate(
        _ ex: Exercise,
        equipment: [String],
        knownEquipment: Set<String>
    ) -> Bool {
        guard let eq = ex.equipment, !eq.isEmpty,
              knownEquipment.contains(eq),
              eq == "body weight" || equipment.contains(eq) else { return false }
        return ex.accessories.allSatisfy(equipment.contains)
    }

    private static func pickGeneratedExercise(
        for slug: String,
        equipment: [String],
        knownEquipment: Set<String>,
        excluding used: Set<String>,
        trainedIds: Set<String>,
        preferCompound: Bool,
        catalog: ExerciseCatalog
    ) -> Exercise? {
        var best: (ex: Exercise, score: Double)?
        for cand in catalog.all {
            if used.contains(cand.id) || cand.isCardio || cand.isHold { continue }
            guard isStrictCandidate(cand, equipment: equipment, knownEquipment: knownEquipment) else { continue }
            let weights = catalog.muscleWeights(of: cand)
            let w = weights[slug] ?? 0
            let primary = catalog.primaryMuscle(of: cand) == slug
            guard primary || w >= 0.5 else { continue }

            var score = w + (primary ? 2.0 : 0.0)
            if trainedIds.contains(cand.id) { score += 1.5 }
            if preferCompound && isCompoundExercise(cand, catalog: catalog) { score += 0.5 }
            if let cur = best {
                if score > cur.score + 1e-9 || (abs(score - cur.score) <= 1e-9 && cand.id < cur.ex.id) {
                    best = (cand, score)
                }
            } else {
                best = (cand, score)
            }
        }
        return best?.ex
    }

    private static func isAntagonisticPair(_ a: String?, _ b: String?) -> Bool {
        guard let a, let b, a != b else { return false }
        return antagonisticPairs.contains { ($0.0 == a && $0.1 == b) || ($0.0 == b && $0.1 == a) }
    }

    private static func pairAntagonisticSuperset(
        _ slots: inout [Object],
        equipment: [String],
        knownEquipment: Set<String>,
        catalog: ExerciseCatalog
    ) {
        let exs = slots.map { $0["id"]?.stringValue.flatMap { catalog[$0] } }
        for i in 0..<slots.count {
            guard let exA = exs[i], isStrictCandidate(exA, equipment: equipment, knownEquipment: knownEquipment) else { continue }
            let primA = catalog.primaryMuscle(of: exA)
            for j in (i + 1)..<slots.count {
                guard let exB = exs[j], isStrictCandidate(exB, equipment: equipment, knownEquipment: knownEquipment) else { continue }
                let primB = catalog.primaryMuscle(of: exB)
                if isAntagonisticPair(primA, primB) {
                    var partner = slots.remove(at: j)
                    slots[i]["sg"] = .string("A")
                    slots[i]["sgRest"] = .number(60)
                    partner["sg"] = .string("A")
                    partner["sgRest"] = .number(60)
                    slots.insert(partner, at: i + 1)
                    return
                }
            }
        }
    }

    private static func trainedExerciseIds(in state: Object) -> Set<String> {
        var ids = Set<String>()
        for w in state["workouts"]?.arrayValue ?? [] {
            for e in w.object?["entries"]?.arrayValue ?? [] {
                if let id = e.object?["id"]?.stringValue, !id.isEmpty { ids.insert(id) }
            }
        }
        return ids
    }

    private static func findSubstitute(
        for orig: Exercise,
        mode: String,
        equipment: [String],
        excluding used: Set<String>,
        trainedIds: Set<String>,
        catalog: ExerciseCatalog
    ) -> Exercise? {
        let origWeights = catalog.muscleWeights(of: orig)
        let origPrimary = catalog.primaryMuscle(of: orig)
        let knownEquipment = Set(catalog.meta.equipment)

        var best: (ex: Exercise, score: Double)?
        for cand in catalog.all {
            if cand.id == orig.id || used.contains(cand.id) { continue }
            guard isStrictCandidate(cand, equipment: equipment, knownEquipment: knownEquipment) else { continue }
            let candMode = cand.isHold ? "time" : cand.isCardio ? "cardio" : "reps"
            if candMode != mode { continue }

            let candWeights = catalog.muscleWeights(of: cand)
            let candPrimary = catalog.primaryMuscle(of: cand)
            var dot = 0.0
            for (slug, w) in origWeights where w > 0 {
                if let cw = candWeights[slug], cw > 0 { dot += w * cw }
            }
            let primaryHit = (origPrimary != nil && candPrimary == origPrimary)
            guard primaryHit || dot > 0.25 else { continue }

            var score = dot + (primaryHit ? 2.0 : 0.0)
            if trainedIds.contains(cand.id) { score += 0.5 }
            if let cur = best {
                if score > cur.score + 1e-9 || (abs(score - cur.score) <= 1e-9 && cand.id < cur.ex.id) {
                    best = (cand, score)
                }
            } else {
                best = (cand, score)
            }
        }
        return best?.ex
    }
}
