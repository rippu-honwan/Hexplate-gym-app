import Foundation

/// Canonical observable end-of-set effort tags replacing abstract numeric RIR/RPE input.
/// Stored additively on set rows under `stop` (`"easy" | "slowed" | "limit" | "pain"`).
/// Nil means zero-tap default (planned / normal completion).
public enum EffortStop: String, CaseIterable, Codable, Equatable, Sendable {
    case easy
    case slowed
    case limit
    case pain

    public typealias Object = [String: JSONValue]

    /// Safe equipment values verified against `exercises.json` for optional weekly Limit check-ins.
    /// Free barbells, bodyweight, and assisted movements are excluded to avoid unspotted failure risk.
    public static let safeCheckInEquipment: Set<String> = [
        "leverage machine",
        "sled machine",
        "smith machine",
        "cable",
        "dumbbell",
        "band",
        "resistance band",
    ]

    /// Severity order used when aggregating per-side sets: `pain > limit > slowed > easy`.
    public var severityRank: Int {
        switch self {
        case .easy: 0
        case .slowed: 1
        case .limit: 2
        case .pain: 3
        }
    }

    /// Parses a JSON value into an `EffortStop`, returning `nil` for absent or unknown values.
    public static func parse(_ value: JSONValue?) -> EffortStop? {
        guard let raw = value?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
              !raw.isEmpty else { return nil }
        return EffortStop(rawValue: raw)
    }

    /// Parses the `stop` field from a set row (returns `nil` for warm-ups).
    public static func of(_ row: Object?) -> EffortStop? {
        guard let row, !Recovery.isWarmupRow(row) else { return nil }
        return parse(row["stop"])
    }

    /// True when the row was stopped for pain/form rather than muscular fatigue.
    public static func isPain(_ row: Object?) -> Bool {
        of(row) == .pain
    }

    /// Returns the more severe of two stop tags (`pain > limit > slowed > easy`).
    public static func maxSeverity(_ a: EffortStop?, _ b: EffortStop?) -> EffortStop? {
        switch (a, b) {
        case let (lhs?, rhs?): lhs.severityRank >= rhs.severityRank ? lhs : rhs
        case let (lhs?, nil): lhs
        case let (nil, rhs?): rhs
        case (nil, nil): nil
        }
    }

    /// Single shared resolver for the profile's effective effort mode:
    /// - `"stop"` -> `"stop"`
    /// - `"rir"` / `"rpe"` -> preserved verbatim
    /// - `"none"` -> `nil` (off)
    /// - `nil` + `showRir == true` -> `"rir"` (legacy openGym flag preserved)
    /// - `nil` otherwise -> `"stop"` (new default when effort module is on)
    /// Returns `nil` whenever the `effort` module is switched off.
    public static func effectiveMode(_ root: Object) -> String? {
        guard Modules.isOn(root, "effort") else { return nil }
        switch root["effort"]?.stringValue {
        case "stop": return "stop"
        case "rir": return "rir"
        case "rpe": return "rpe"
        case "none": return nil
        default:
            return root["showRir"] == .bool(true) ? "rir" : "stop"
        }
    }

    /// Settings picker value (never `nil`; maps Off to `"none"`).
    public static func settingsChoice(_ root: Object) -> String {
        switch root["effort"]?.stringValue {
        case "stop": return "stop"
        case "rir": return "rir"
        case "rpe": return "rpe"
        case "none": return "none"
        default:
            return root["showRir"] == .bool(true) ? "rir" : "stop"
        }
    }

    /// In-memory transitional RIR bridge for Stage 1 (NEVER written back to JSON).
    /// - `.limit` -> `0.0`
    /// - `.slowed` -> `1.5`
    /// - `.easy` -> `4.0`
    /// - `.pain` -> `nil` (falls through to normal RIR/Epley resolution so mechanical dose is preserved)
    public static func transitionalRir(_ stop: EffortStop?) -> Double? {
        switch stop {
        case .limit: 0.0
        case .slowed: 1.5
        case .easy: 4.0
        case .pain, nil: nil
        }
    }

    /// Mutates a set row's `stop` and `failure` keys consistently, removing keys rather than writing JSON nulls.
    /// Does NOT touch `at`, `startedAt`, `rir`, or `rpe`.
    public static func apply(_ stop: EffortStop?, to row: inout Object) {
        guard !Recovery.isWarmupRow(row) else { return }
        let prev = parse(row["stop"])
        switch stop {
        case .limit:
            row["stop"] = .string(EffortStop.limit.rawValue)
            row["failure"] = .bool(true)
        case .easy, .slowed, .pain:
            row["stop"] = .string(stop!.rawValue)
            row["failure"] = nil
        case nil:
            row["stop"] = nil
            if prev == .limit {
                row["failure"] = nil
            }
        }
    }

    /// Keeps `stop` consistent when `failure` is explicitly toggled on/off.
    public static func syncFailure(_ on: Bool, on row: inout Object) {
        guard !Recovery.isWarmupRow(row) else { return }
        if on {
            row["failure"] = .bool(true)
            row["stop"] = .string(EffortStop.limit.rawValue)
        } else {
            row["failure"] = nil
            if parse(row["stop"]) == .limit {
                row["stop"] = nil
            }
        }
    }

    /// Concrete target label when displaying a Programme `@RPE` target in `"stop"` effort mode.
    public static func programmeTargetLabel(forRpe rpe: Double) -> String {
        if rpe >= 9.5 { return "Limit" }
        if rpe >= 8.0 { return "Slowed" }
        return "Easy"
    }

    /// True iff `equipmentValues` is non-empty and EVERY value belongs to `safeCheckInEquipment`.
    public static func isSafeEquipment(_ equipmentValues: [String]) -> Bool {
        let cleaned = equipmentValues
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
            .filter { !$0.isEmpty }
        guard !cleaned.isEmpty else { return false }
        return cleaned.allSatisfy { safeCheckInEquipment.contains($0) }
    }

    /// Extracts all equipment tokens for an entry (catalog `equipment` plus any string/array `eq`/`equipment` on the entry or target).
    public static func equipmentTokens(for entry: Object, catalog: ExerciseCatalog) -> [String] {
        var tokens: [String] = []
        func append(_ value: JSONValue?) {
            if let s = value?.stringValue {
                for part in s.split(separator: ",") {
                    let t = part.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                    if !t.isEmpty && !tokens.contains(t) { tokens.append(t) }
                }
            } else if let arr = value?.arrayValue {
                for item in arr { append(item) }
            }
        }
        if let id = entry["id"]?.stringValue, let eq = catalog[id]?.equipment {
            append(.string(eq))
        }
        append(entry["eq"])
        append(entry["equipment"])
        if let target = entry["target"]?.object {
            append(target["eq"])
            append(target["equipment"])
        }
        return tokens
    }

    /// Returns the exercise ID of the first safe candidate in `active` for an optional weekly Limit check-in,
    /// or `nil` when not in `"stop"` mode, a Limit/failure set was already logged within 7 days, or no safe lift qualifies.
    public static func weeklyLimitCheckInExerciseId(
        _ root: Object,
        now: Double,
        catalog: ExerciseCatalog
    ) -> String? {
        guard effectiveMode(root) == "stop",
              let active = root["active"]?.object,
              let entries = active["entries"]?.arrayValue else { return nil }

        let cutoff = now - 7 * 86_400_000.0
        func hasLimitSet(_ workout: Object) -> Bool {
            for e in (workout["entries"]?.arrayValue ?? []).compactMap(\.object) {
                for row in (e["sets"]?.arrayValue ?? []).compactMap(\.object) {
                    guard Session.done(.object(row)), !Recovery.isWarmupRow(row) else { continue }
                    if of(row) == .limit || row["failure"] == .bool(true) { return true }
                }
            }
            return false
        }

        if hasLimitSet(active) { return nil }
        for w in (root["workouts"]?.arrayValue ?? []).compactMap(\.object) {
            let ts = Recovery.at(w)
            guard ts.isFinite, ts >= cutoff, ts <= now + 86_400_000.0 else { continue }
            if hasLimitSet(w) { return nil }
        }

        for e in entries.compactMap(\.object) {
            guard let id = e["id"]?.stringValue, !id.isEmpty else { continue }
            var cfg = e["target"]?.object ?? [:]
            cfg["id"] = .string(id)
            guard RoutineOps.mode(cfg, catalog: catalog) == "reps",
                  !Session.isAssisted(cfg, catalog),
                  !RoutineOps.isBodyweight(cfg, catalog: catalog),
                  isSafeEquipment(equipmentTokens(for: e, catalog: catalog)) else { continue }
            let workSets = (e["sets"]?.arrayValue ?? []).filter { !Recovery.isWarmupRow($0.object) }
            guard workSets.count >= 2, let last = workSets.last, !Session.done(last) else { continue }
            return id
        }
        return nil
    }
}
