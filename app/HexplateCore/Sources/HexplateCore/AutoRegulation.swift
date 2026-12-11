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

        public init(
            direction: Direction,
            suggestedStoredWeight: Double,
            suggestedDisplayWeight: Double,
            deltaDisplay: Double,
            displayUnit: String,
            nextSetIndex: Int,
            afterSetNumber: Int,
            reason: Reason
        ) {
            self.direction = direction
            self.suggestedStoredWeight = suggestedStoredWeight
            self.suggestedDisplayWeight = suggestedDisplayWeight
            self.deltaDisplay = deltaDisplay
            self.displayUnit = displayUnit
            self.nextSetIndex = nextSetIndex
            self.afterSetNumber = afterSetNumber
            self.reason = reason
        }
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

        let rir = doneRow["rir"]?.numberValue
        let rpe = doneRow["rpe"]?.numberValue
        let failure = doneRow["failure"] == .bool(true)
        let effectiveRIR: Double? = rir ?? rpe.map { max(0, 10 - $0) }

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
        if row["type"] == .string("dropset") || row["type"] == .string("restpause") { return true }
        if let drops = row["drops"]?.arrayValue, !drops.isEmpty { return true }
        if let clusters = row["clusters"]?.arrayValue, !clusters.isEmpty { return true }
        if Session.isSideSet(.object(row)) { return true }
        return false
    }
}
