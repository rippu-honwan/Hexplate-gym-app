import Foundation

/// Persisted daily Apple Health recovery summaries (`sleepH`, `hrvMs`, `rhr`) stored under
/// `state["dailyHealth"]` as a per-field LWW CRDT map keyed by local ISO date (`YYYY-MM-DD`).
///
/// Shape per day:
/// `{ "sleepH": 7.42, "hrvMs": 54.5, "rhr": 52.0, "_f": { "sleepH": <ms>, ... }, "_by": { "sleepH": "<writerId>", ... } }`
public enum DailyHealth {
    public typealias Object = [String: JSONValue]

    public static let metricKeys: [String] = ["sleepH", "hrvMs", "rhr"]

    public struct DayInput: Equatable, Sendable {
        public let day: String
        public let sleepH: Double?
        public let hrvMs: Double?
        public let rhr: Double?

        public init(day: String, sleepH: Double? = nil, hrvMs: Double? = nil, rhr: Double? = nil) {
            self.day = day
            self.sleepH = sleepH
            self.hrvMs = hrvMs
            self.rhr = rhr
        }
    }

    // MARK: - Normalization

    public static func normalize(_ key: String, value: Double?) -> Double? {
        guard let v = value, v.isFinite, v > 0 else { return nil }
        let scale: Double = key == "sleepH" ? 100.0 : 10.0
        let rounded = (v * scale).rounded() / scale
        return rounded > 0 ? rounded : nil
    }

    // MARK: - Trailing Window Writer

    /// Applies completed daily summaries in the trailing `[today - windowDays, today - 1]` window
    /// into `root["dailyHealth"]`. Returns `true` only when at least one field changed.
    ///
    /// Invariants:
    /// - Strictly excludes `today`, future dates, and days older than `windowDays` ago.
    /// - Missing (`nil`) fields never wipe stored values.
    /// - Never writes JSON `null`.
    /// - First-writer-wins `_by` guard prevents two synced iPhones with slightly different HealthKit
    ///   aggregates from oscillating over the same day/field.
    ///
    /// ponytail: `_by` is a per-install writer ID (first-writer-wins). Reinstalling the app creates a
    /// new writer ID, so fields written by the old install inside D-1...D-7 stay frozen until they
    /// roll out of the 7-day window (self-heals automatically). Likewise, a secondary iPhone with
    /// partial data that writes a field first locks the primary iPhone out of that field for that day.
    @discardableResult
    public static func applyWindow(
        _ points: [DayInput],
        into root: inout Object,
        today: String,
        writerId: String,
        windowDays: Int = 7
    ) -> Bool {
        guard windowDays > 0, let minDay = Day.adding(-windowDays, to: today) else { return false }

        var map = root["dailyHealth"]?.object ?? [:]
        var changed = false

        for point in points {
            let day = point.day
            guard day >= minDay && day < today else { continue }

            let values: [(String, Double?)] = [
                ("sleepH", normalize("sleepH", value: point.sleepH)),
                ("hrvMs", normalize("hrvMs", value: point.hrvMs)),
                ("rhr", normalize("rhr", value: point.rhr)),
            ]

            var dayObj = map[day]?.object ?? [:]
            var byMap = dayObj["_by"]?.object ?? [:]
            var dayChanged = false

            for (key, maybeVal) in values {
                guard let val = maybeVal else { continue }
                let existing = dayObj[key]?.numberValue
                let existingWriter = byMap[key]?.stringValue

                // Two-iPhone anti-oscillation guard: another install already owns this field.
                if existing != nil, let existingWriter, !existingWriter.isEmpty, existingWriter != writerId {
                    continue
                }
                if existing == val {
                    continue
                }

                dayObj[key] = .number(val)
                if !writerId.isEmpty {
                    byMap[key] = .string(writerId)
                }
                dayChanged = true
            }

            if dayChanged {
                if !byMap.isEmpty {
                    dayObj["_by"] = .object(byMap)
                }
                map[day] = .object(dayObj)
                changed = true
            }
        }

        if changed {
            root["dailyHealth"] = .object(map)
        }
        return changed
    }

    // MARK: - Stamping

    /// Highest field timestamp across `root["dailyHealth"][*]._f[*]` (0 when absent).
    public static func highestTs(_ root: Object) -> Double {
        var highest = 0.0
        for value in root["dailyHealth"]?.object?.values ?? [:].values {
            guard let f = value.object?["_f"]?.object else { continue }
            for ts in f.values {
                highest = max(highest, abs(ts.num))
            }
        }
        return highest
    }

    /// Stamps `_f[k] = now` for every metric field `k` added or changed between `prev` and `next`,
    /// preserving existing `_f[k]` on unchanged fields and leaving unchanged days untouched.
    public static func stamp(prev: Object, next: inout Object, now: Double) {
        let prevMap = prev["dailyHealth"]?.object ?? [:]
        guard var nextMap = next["dailyHealth"]?.object else { return }

        var mutated = false
        for (day, value) in nextMap {
            guard var entry = value.object else { continue }
            let old = prevMap[day]?.object
            let oldF = old?["_f"]?.object ?? [:]
            var nextF = entry["_f"]?.object ?? [:]
            var nextBy = entry["_by"]?.object ?? [:]
            var entryChanged = false

            for key in metricKeys {
                if let cur = entry[key], cur != .null {
                    let prevVal = old?[key]
                    if prevVal == cur {
                        if let preserved = oldF[key], preserved != .null {
                            if nextF[key] != preserved {
                                nextF[key] = preserved
                                entryChanged = true
                            }
                        } else if nextF[key] == nil || nextF[key] == .null {
                            nextF[key] = .number(now)
                            entryChanged = true
                        }
                    } else {
                        if nextF[key] != .number(now) {
                            nextF[key] = .number(now)
                            entryChanged = true
                        }
                    }
                } else {
                    if entry[key] == .null {
                        entry[key] = nil
                        entryChanged = true
                    }
                    if nextF[key] != nil {
                        nextF[key] = nil
                        entryChanged = true
                    }
                    if nextBy[key] != nil {
                        nextBy[key] = nil
                        entryChanged = true
                    }
                }
            }

            if entryChanged {
                entry["_f"] = nextF.isEmpty ? nil : .object(nextF)
                entry["_by"] = nextBy.isEmpty ? nil : .object(nextBy)
                nextMap[day] = .object(entry)
                mutated = true
            }
        }

        if mutated {
            next["dailyHealth"] = .object(nextMap)
        }
    }

    // MARK: - Per-Field LWW Merge

    /// Commutative, associative, idempotent per-day and per-field LWW merge for `dailyHealth`.
    public static func merge(
        local: Object,
        server: Object,
        localReset: Double,
        serverReset: Double,
        localResetIds: Object?,
        serverResetIds: Object?
    ) -> Object {
        var a = local
        var b = server
        if localReset > serverReset {
            b = applyReset(b, resetAt: localReset, resetIds: localResetIds)
        } else if serverReset > localReset {
            a = applyReset(a, resetAt: serverReset, resetIds: serverResetIds)
        }

        var out: Object = [:]
        for day in Set(a.keys).union(b.keys) {
            let lhs = a[day]?.object
            let rhs = b[day]?.object
            if let mergedDay = mergeDay(lhs, rhs) {
                out[day] = .object(mergedDay)
            }
        }
        return out
    }

    private static func applyReset(_ days: Object, resetAt: Double, resetIds: Object?) -> Object {
        if let resetIds {
            let dropped = Set((resetIds["dailyHealth"]?.arrayValue ?? []).filter { $0 != .null }.map(SyncStamps.key))
            if dropped.isEmpty { return days }
            return days.filter { !dropped.contains($0.key) }
        }
        var out: Object = [:]
        for (day, value) in days {
            guard let entry = value.object else { continue }
            let fMap = entry["_f"]?.object ?? [:]
            let byMap = entry["_by"]?.object ?? [:]
            var kept: Object = [:]
            var keptF: Object = [:]
            var keptBy: Object = [:]
            for key in metricKeys {
                guard let v = entry[key], v != .null else { continue }
                let ts = fMap[key]?.num ?? 0
                if ts > resetAt {
                    kept[key] = v
                    if let fVal = fMap[key], fVal != .null { keptF[key] = fVal }
                    if let byVal = byMap[key], byVal != .null { keptBy[key] = byVal }
                }
            }
            if !kept.isEmpty {
                if !keptF.isEmpty { kept["_f"] = .object(keptF) }
                if !keptBy.isEmpty { kept["_by"] = .object(keptBy) }
                out[day] = .object(kept)
            }
        }
        return out
    }

    private struct FieldCandidate {
        let value: JSONValue
        let ts: Double
        let rawTs: JSONValue?
        let by: String
        let rawBy: JSONValue?
    }

    private static func candidate(for key: String, in obj: Object?) -> FieldCandidate? {
        guard let obj, let val = obj[key], val != .null else { return nil }
        let rawTs = obj["_f"]?.object?[key]
        let ts = rawTs?.num ?? 0
        let rawBy = obj["_by"]?.object?[key]
        let by = rawBy?.stringValue ?? ""
        return FieldCandidate(value: val, ts: ts, rawTs: rawTs, by: by, rawBy: rawBy)
    }

    private static func pick(_ a: FieldCandidate, _ b: FieldCandidate) -> FieldCandidate {
        if a.ts != b.ts { return a.ts > b.ts ? a : b }
        if a.by != b.by { return a.by > b.by ? a : b }
        if let an = a.value.numberValue, let bn = b.value.numberValue, an != bn {
            return an > bn ? a : b
        }
        return canonicalJSON(a.value) >= canonicalJSON(b.value) ? a : b
    }

    private static func mergeDay(_ lhs: Object?, _ rhs: Object?) -> Object? {
        var out: Object = [:]
        var fOut: Object = [:]
        var byOut: Object = [:]

        for key in metricKeys {
            let ca = candidate(for: key, in: lhs)
            let cb = candidate(for: key, in: rhs)
            let winner: FieldCandidate
            switch (ca, cb) {
            case let (a?, b?):
                winner = pick(a, b)
            case let (a?, nil):
                winner = a
            case let (nil, b?):
                winner = b
            case (nil, nil):
                continue
            }
            out[key] = winner.value
            if let rawTs = winner.rawTs, rawTs != .null {
                fOut[key] = rawTs
            }
            if let rawBy = winner.rawBy, rawBy != .null, !winner.by.isEmpty {
                byOut[key] = rawBy
            }
        }

        guard !out.isEmpty else { return nil }
        if !fOut.isEmpty { out["_f"] = .object(fOut) }
        if !byOut.isEmpty { out["_by"] = .object(byOut) }
        return out
    }

    private static func canonicalJSON(_ v: JSONValue) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        guard let data = try? encoder.encode(v) else { return "" }
        return String(decoding: data, as: UTF8.self)
    }
}
