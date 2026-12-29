import Foundation

/// The phone's side of the Apple Watch link: the snapshot the watch runs a
/// workout from, and the events it sends back. The watch app is app/Watch; its model of the
/// snapshot is WatchCore/Model.swift.
///
/// ponytail: not sent yet: each exercise's best set, the Health workout type, per-exercise units,
/// streaks and exercise animations; `recording` and `watchStatus` are handled by `WatchBridge`,
/// and `healthDeleted` events are acknowledged and dropped.
public enum WatchLink {
    public typealias Object = [String: JSONValue]

    // MARK: Phone -> Watch auto-launch gating

    public enum LaunchDecision: Equatable, Sendable {
        case attempt(healthLabel: String)
        case deferUntilActivated
        case skipNotReady(reason: String)
        case skipWatchHealthDisabled(status: String)
    }

    /// Evaluates whether the phone should call `HKHealthStore.startWatchApp(toHandle:)`.
    /// Skips only on an explicit `"off"` or `"denied"` from the Watch's last `watchStatus`;
    /// if `watchHealth` is `nil` (first run / never received), still attempts with `"unknown"`.
    public static func launchDecision(
        supported: Bool,
        activated: Bool,
        paired: Bool,
        installed: Bool,
        healthAvailable: Bool,
        watchHealth: String?
    ) -> LaunchDecision {
        guard supported else { return .skipNotReady(reason: "unsupported") }
        guard healthAvailable else { return .skipNotReady(reason: "healthUnavailable") }
        if !activated { return .deferUntilActivated }
        guard paired && installed else {
            return .skipNotReady(reason: "paired=\(paired) installed=\(installed)")
        }
        if let h = watchHealth, h == "off" || h == "denied" {
            return .skipWatchHealthDisabled(status: h)
        }
        return .attempt(healthLabel: watchHealth ?? "unknown")
    }

    /// Scoped single-fire retry when `openOnWatch` runs before `WCSession` finishes activating.
    public struct PendingOpen: Equatable, Sendable {
        public let workoutId: String
        public let deadline: Double

        public static let ttlSeconds: Double = 15

        public init(workoutId: String, now: Double, ttl: Double = ttlSeconds) {
            self.workoutId = workoutId
            self.deadline = now + ttl
        }

        /// Returns `true` iff this retry has not expired and still targets the running workout.
        public func shouldFire(now: Double, activeWorkoutId: String?) -> Bool {
            now <= deadline && activeWorkoutId == workoutId
        }
    }

    static func num(_ v: JSONValue?) -> JSONValue {
        if case .number(let x)? = v, x.isFinite { return .number(x) }
        return .null
    }
    static func n(_ v: JSONValue?) -> Double? { if case .number(let x)? = v, x.isFinite { return x }; return nil }

    // MARK: Snapshot

    static func watchSet(_ s: JSONValue) -> JSONValue {
        let o = s.object ?? [:]
        var out: Object = ["w": num(o["w"]), "r": num(o["r"]), "sec": num(o["sec"]), "done": .bool(Session.truthy(o["done"])), "warmup": .bool(Session.isWarmup(s))]
        if let at = n(o["at"]), at != 0 { out["at"] = .number(at) }
        if SetEdit.isFailure(s) { out["failure"] = .bool(true) }
        if let stop = EffortStop.of(o) { out["stop"] = .string(stop.rawValue) }
        if let t = o["type"]?.stringValue, !t.isEmpty { out["type"] = .string(t) }
        if Session.isSideSet(s), let sides = o["sides"]?.object {
            func row(_ v: JSONValue?) -> JSONValue {
                let x = v?.object ?? [:]
                return .object(["w": num(x["w"]), "r": num(x["r"]), "done": .bool(x["done"] == .bool(true))])
            }
            out["sides"] = .object(["L": row(sides["L"]), "R": row(sides["R"])])
        }
        return .object(out)
    }

    static func watchEntry(_ e: Object, _ s: Object, _ c: ExerciseCatalog, _ settings: ProfileSettings,
                           includeInfo: Bool = false, localize: (String) -> String = { $0 }) -> JSONValue {
        let id = e["id"]?.stringValue ?? ""
        let ex = c[id]
        let target = e["target"]?.object ?? [:]
        var cfg = target; cfg["id"] = .string(id)
        let mode = Session.mode(cfg, c)
        let lastRows = Session.lastSets(s, id, e["rid"]?.stringValue)
        var last: JSONValue = .null
        if let rows = lastRows, !rows.isEmpty {
            let lastTarget = lastTargetOf(s, id, e["rid"]?.stringValue)
            let t = try? JSONValue.object(lastTarget ?? [:]).decoded(as: Target.self)
            last = .string(rows.compactMap { try? $0.decoded(as: WorkoutSet.self) }
                .map { SetLabel.text(exerciseId: id, set: $0, target: lastTarget == nil ? nil : t, catalog: c, settings: settings) }
                .joined(separator: ", "))
        }
        var out: Object = [
            "id": .string(id),
            "name": .string(ex?.displayName ?? target["name"]?.stringValue ?? e["name"]?.stringValue ?? id),
            "mode": .string(mode), "restSec": num(target["restSec"]), "last": last,
            "sets": .array((e["sets"]?.arrayValue ?? []).map(watchSet)),
        ]
        if RoutineOps.isBodyweight(cfg, catalog: c) { out["bodyweight"] = .bool(true) }
        if Session.isPerSide(cfg) { out["perSide"] = .bool(true) }
        if let sg = e["sg"]?.stringValue, !sg.isEmpty { out["group"] = .string(sg) }
        if mode == "reps" && (ex?.isAssisted ?? false) { out["assisted"] = .bool(true) }
        if mode == "reps" { out["step"] = .number(Session.weightIncrement(cfg, unit: settings.unit, c)) }
        if let bp = ex?.bodyPart, !bp.isEmpty { out["bodyPart"] = .string(bp) }
        if includeInfo {
            let muscles = watchMuscles(ex, catalog: c, localize: localize)
            if !muscles.isEmpty { out["muscles"] = .array(muscles.map(JSONValue.string)) }
            if let note = watchNote(e, state: s, exId: id) { out["note"] = .string(note) }
        }
        return .object(out)
    }

    static func watchMuscles(_ ex: Exercise?, catalog c: ExerciseCatalog, localize: (String) -> String) -> [String] {
        guard let ex else { return [] }
        let weights = c.muscleWeights(of: ex).filter { $0.value > 0 && c.meta.muscles.contains($0.key) }
        guard !weights.isEmpty else { return [] }
        let primary = weights.filter { $0.value >= 1 }
        let chosen: [String]
        if !primary.isEmpty {
            chosen = Array(primary.keys)
        } else if let top = weights.values.max() {
            chosen = weights.filter { $0.value == top }.map(\.key)
        } else {
            chosen = []
        }
        let order = Dictionary(uniqueKeysWithValues: c.meta.muscles.enumerated().map { ($0.element, $0.offset) })
        return chosen
            .sorted { (order[$0] ?? Int.max) < (order[$1] ?? Int.max) }
            .map { localize(c.muscleName($0)) }
    }

    static func watchNote(_ entry: Object, state s: Object, exId: String) -> String? {
        let session = (entry["note"]?.stringValue ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let raw = !session.isEmpty
            ? session
            : (ActiveEdit.standingNote(s, exId) ?? ActiveEdit.pinnedNote(s, exId)?.note ?? "")
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        return String(trimmed.prefix(160))
    }

    /// Deduplicated exercise picker list for active Watch sessions (favourites -> recent workouts -> routines).
    static func watchPicks(_ s: Object, _ c: ExerciseCatalog, limit: Int = 30) -> [JSONValue] {
        guard limit > 0 else { return [] }
        var seen = Set<String>()
        var out: [JSONValue] = []
        func append(_ id: String?) {
            guard out.count < limit, let id, !id.isEmpty, let ex = c[id], seen.insert(id).inserted else { return }
            var item: Object = ["id": .string(id), "name": .string(ex.displayName)]
            if let bp = ex.bodyPart, !bp.isEmpty { item["bodyPart"] = .string(bp) }
            out.append(.object(item))
        }
        for v in s["favEx"]?.arrayValue ?? [] {
            append(v.stringValue)
        }
        for w in Schedule.workouts(s).reversed() {
            for e in w["entries"]?.arrayValue ?? [] {
                append(e.object?["id"]?.stringValue)
            }
            if out.count >= limit { break }
        }
        for r in (s["routines"]?.arrayValue ?? []).compactMap(\.object) {
            guard !RoutineOps.isAIClone(r) && !RoutineOps.isArchived(r) else { continue }
            for slot in r["ex"]?.arrayValue ?? [] {
                append(slot.object?["id"]?.stringValue)
            }
            if out.count >= limit { break }
        }
        return out
    }

    /// The target of the entry `lastSets` read.
    static func lastTargetOf(_ s: Object, _ exId: String, _ rid: String?) -> Object? {
        func lastIn(_ rid: String?) -> Object?? {
            for w in Session.workouts(s).reversed() {
                guard let e = Session.entry(in: w, exId, rid), !Session.excluded(w, e) else { continue }
                if (e["sets"]?.arrayValue ?? []).contains(where: { Session.done($0) && !Session.isWarmup($0) }) { return .some(e["target"]?.object) }
            }
            return nil
        }
        if let rid, !Session.across(s), let own = lastIn(rid) { return own }
        return lastIn(nil) ?? nil
    }

    /// Today's planned session and up to eight other routines, ready to start on the watch.
    public static func ready(_ s: Object, today: String, catalog c: ExerciseCatalog) -> JSONValue {
        let settings = ProfileSettings(s)
        let tolerance = AutoRegulation.deficitStallTolerance(s, today: today)
        func session(_ ids: [String]) -> JSONValue? {
            let a = Session.begin(s, routineIds: ids, bodyweight: nil, id: "", now: 0, day: today, catalog: c, extraStallTolerance: tolerance)
            guard let rids = a["routineIds"]?.arrayValue, !rids.isEmpty else { return nil }
            return .object(["routineIds": .array(rids), "name": a["name"] ?? .string(""),
                            "entries": .array((a["entries"]?.arrayValue ?? []).compactMap(\.object).map { watchEntry($0, s, c, settings) })])
        }
        let todayIds = Schedule.routineIds(s, on: today, today: today)
        let todayCanonical = Set(todayIds.map { Schedule.canonical(s, $0) })
        let others = (s["routines"]?.arrayValue ?? []).compactMap(\.object)
            .filter { !RoutineOps.isAIClone($0) && !RoutineOps.isArchived($0) }
            .compactMap { $0["id"]?.stringValue }
            .filter { !todayCanonical.contains($0) }.prefix(8).compactMap { session([$0]) }
        return .object(["today": todayIds.isEmpty ? .null : session(todayIds) ?? .null, "others": .array(others)])
    }

    /// What the watch shows and runs; `restEndsAt` in ms.
    /// `startSet`: the Start set pressed on the phone ({entryIdx, setIdx, at}), sent while fresh.
    /// `lastEditId`: transient in-memory echo of the last applied Watch `edit` event id (never persisted).
    public static func snapshot(_ s: Object, today: String, restEndsAt: Double?, health: Bool, lang: String = "en", startSet: Object? = nil, doneSet: Object? = nil, lastEditId: String? = nil, localize: (String) -> String = { $0 }, catalog c: ExerciseCatalog) -> Object {
        let unit = s["unit"] == .string("lb") ? "lb" : "kg"
        let restSec = n(s["restSec"]) ?? 0
        var snap: Object = ["v": .number(1), "unit": .string(unit), "restSec": .number(restSec), "ready": ready(s, today: today, catalog: c), "active": .null]
        let bw = BodyData.weights(s).last?.weight
        var settings: Object = ["health": .bool(health), "lang": .string(lang), "weighIn": .bool(s["weighIn"] != .bool(false)), "edits": .bool(true)]
        if let bw { settings["lastBw"] = .number(bw) }
        if let e = EffortStop.effectiveMode(s) { settings["effort"] = .string(e) }
        if s["autoHolds"] == .bool(true) { settings["autoHolds"] = .bool(true) }
        if Modules.isOn(s, "effort") && s["velRirHint"] == .bool(true) { settings["velRirHint"] = .bool(true) }
        if let checkIn = EffortStop.weeklyLimitCheckInExerciseId(s, now: Day.noon(today), catalog: c) {
            settings["weeklyLimitExId"] = .string(checkIn)
        }
        settings["accent"] = .string(Accent.hex(Accent.swatch(Accent.id(s, for: .watch)).dark))
        snap["settings"] = .object(settings)
        guard let a = s["active"]?.object, let entries = a["entries"]?.arrayValue else { return snap }
        let ps = ProfileSettings(s)
        let list = entries.compactMap(\.object).filter { $0["id"] != nil && $0["id"] != .null }
        var active: Object = [
            "id": a["id"] ?? .null, "name": a["name"] ?? .string(""), "unit": .string(unit),
            "cur": .number(Double(max(0, min(entries.count - 1, Int(n(a["cur"]) ?? 0))))),
            "restSec": .number(restSec), "rest": restEndsAt.map { .object(["endsAt": .number($0)]) } ?? .null,
            "entries": .array(list.map { watchEntry($0, s, c, ps, includeInfo: true, localize: localize) }),
        ]
        if let start = n(a["start"]), start != 0 { active["start"] = .number(start) }
        if let startSet { active["startSet"] = .object(startSet) }
        if let doneSet { active["doneSet"] = .object(doneSet) }
        if let lastEditId, !lastEditId.isEmpty { active["lastEditId"] = .string(lastEditId) }
        let picks = watchPicks(s, c)
        if !picks.isEmpty { active["picks"] = .array(picks) }
        snap["active"] = .object(active)
        return snap
    }

    // MARK: Events

    /// Maximum age for phone-confirmed Watch `edit` events (ms); Watch busy timeout is strictly larger.
    public static let editTTLMs: Double = 8_000

    /// Returns events with a non-empty `id` not yet in `applied`, deduplicating within the batch too.
    public static func unseenEvents(_ events: [Object], applied: [String]) -> [Object] {
        var seen = Set(applied)
        var out: [Object] = []
        for ev in events {
            guard let id = ev["id"]?.stringValue, !id.isEmpty, seen.insert(id).inserted else { continue }
            out.append(ev)
        }
        return out
    }

    /// Appends newly applied event ids while keeping at most the last `cap` entries.
    public static func recordApplied(_ applied: [String], adding ids: [String], cap: Int = 300) -> [String] {
        guard !ids.isEmpty else { return Array(applied.suffix(cap)) }
        return Array((applied + ids).suffix(cap))
    }

    /// Resolves a target exercise entry by `exId` + `entryIdx` hint (including swapped `was` history).
    static func resolveEntryIndex(in entries: [JSONValue], exId: String, entryIdx: Int) -> Int? {
        func wasContains(_ entry: JSONValue) -> Bool {
            guard !exId.isEmpty, let was = entry.object?["was"] else { return false }
            if let s = was.stringValue { return s == exId }
            return (was.arrayValue ?? []).contains { $0.stringValue == exId }
        }
        if entries.indices.contains(entryIdx), entries[entryIdx].object?["id"]?.stringValue == exId { return entryIdx }
        if let direct = entries.firstIndex(where: { $0.object?["id"]?.stringValue == exId }) { return direct }
        if entries.indices.contains(entryIdx), wasContains(entries[entryIdx]) { return entryIdx }
        return entries.firstIndex(where: wasContains)
    }

    /// `tick`: a work set of the running session was done on the watch; the phone starts its rest
    /// as a tick there does (the watch follows the phone's rest and would end its own otherwise).
    /// `edited`: a Watch `edit` event applied cleanly to `active`; `WatchBridge` echoes `id` in memory.
    public enum Effect: Equatable, Sendable { case none, finish, discard, rest(endsAt: Double?), tick(entryIdx: Int, at: Double?), edited(id: String) }

    static func hr(_ v: JSONValue?) -> JSONValue? {
        guard let o = v?.object, let a = n(o["avg"]), let m = n(o["max"]) else { return nil }
        let avg = Session.jsRound(a), max = Session.jsRound(m)
        guard avg >= 25, avg <= 250, max >= 25, max <= 250, max >= avg else { return nil }
        return .object(["avg": .number(avg), "max": .number(max)])
    }

    static func effort(_ ev: Object) -> Object {
        for (k, lo) in [("rpe", 1.0), ("rir", 0.0)] {
            guard let v = n(ev[k]) else { continue }
            let snapped = Session.jsRound(v * 2) / 2
            return snapped >= lo && snapped <= 10 ? [k: .number(snapped)] : [:]
        }
        return [:]
    }

    /// Writes fields into one set of the running session or of a saved workout.
    /// `ifNewer`: a saved set logged after the event keeps its
    /// numbers and only takes heart rate and a missing effort.
    @discardableResult
    public static func patchSet(_ s: inout Object, wid: String, exId: String, entryIdx: Int, setIdx: Int, side: String?, _ fields: Object, ifNewer: Double? = nil) -> Bool {
        func write(_ set: inout Object, _ f: Object) {
            let cur = side.flatMap { set["sides"]?.object?[$0]?.object } ?? set
            if Session.isWarmup(.object(set)) && ((f["w"] != nil && f["w"] != cur["w"]) || (f["r"] != nil && f["r"] != cur["r"])) { set["edited"] = .bool(true) }
            // Timestamp hygiene: fill `at` / `startedAt` only when missing on target set (never overwrite on Watch resend).
            var clean = f
            if (n(set["at"]) ?? 0) > 0 {
                // For per-side sets, allow R-side completion to advance provisional L `at`, but never overwrite on resend.
                let advancingRightSide = side == "R" && f["done"] == .bool(true) && set["sides"]?.object?["R"]?.object?["done"] != .bool(true)
                if !advancingRightSide { clean["at"] = nil }
            }
            if (n(set["startedAt"]) ?? 0) > 0 { clean["startedAt"] = nil }
            if let side, Session.isSideSet(.object(set)), var sides = set["sides"]?.object {
                var one = sides[side]?.object ?? [:]
                for k in ["w", "r", "rpe", "rir", "stop"] { if let v = clean[k], v != .null { one[k] = v } }
                if clean["done"] == .bool(true) { one["done"] = .bool(true) }
                sides[side] = .object(one)
                set["sides"] = .object(sides)
                var agg = Session.syncSides(set).object ?? set
                for (k, v) in clean where !["w", "r", "done", "rpe", "rir", "stop"].contains(k) { agg[k] = v }
                set = agg
            } else {
                set.merge(clean) { $1 }
            }
        }
        func patch(_ w: inout Object, saved: Bool) -> Bool {
            guard var entries = w["entries"]?.arrayValue, let i = resolveEntryIndex(in: entries, exId: exId, entryIdx: entryIdx), var e = entries[i].object,
                  var sets = e["sets"]?.arrayValue, sets.indices.contains(setIdx), var set = sets[setIdx].object else { return false }
            var f = fields
            if saved, let ifNewer, set["done"] == .bool(true), (n(set["at"]) ?? 0) > ifNewer {
                f = [:]
                if let h = fields["hr"] { f["hr"] = h }
                if let h = fields["restHr"] { f["restHr"] = h }
                if set["rpe"] == nil && set["rir"] == nil { f.merge(effort(fields)) { $1 } }
                if f.isEmpty { return false }
            }
            write(&set, f)
            sets[setIdx] = .object(set); e["sets"] = .array(sets); entries[i] = .object(e); w["entries"] = .array(entries)
            return true
        }
        if var a = s["active"]?.object, a["id"]?.stringValue == wid {
            let ok = patch(&a, saved: false)
            s["active"] = .object(a)
            return ok
        }
        guard var list = s["workouts"]?.arrayValue, let k = list.firstIndex(where: { $0.object?["id"]?.stringValue == wid }), var w = list[k].object else { return false }
        let ok = patch(&w, saved: true)
        list[k] = .object(w); s["workouts"] = .array(list)
        return ok
    }

    /// Applies an observable `EffortStop` tag (or clears it when `nil`) to a completed, non-warmup,
    /// reps-mode working set in either the active workout or a saved workout (by `wid`), regardless
    /// of `ifNewer`, removing keys rather than writing JSON nulls and bumping saved workout `_ts`.
    @discardableResult
    public static func patchStop(
        _ s: inout Object,
        wid: String,
        exId: String,
        entryIdx: Int,
        setIdx: Int,
        stop: EffortStop?,
        now: Double,
        catalog c: ExerciseCatalog
    ) -> Bool {
        func applyTo(_ w: inout Object, saved: Bool) -> Bool {
            guard var entries = w["entries"]?.arrayValue,
                  let i = resolveEntryIndex(in: entries, exId: exId, entryIdx: entryIdx),
                  var e = entries[i].object,
                  var sets = e["sets"]?.arrayValue,
                  sets.indices.contains(setIdx),
                  var set = sets[setIdx].object else { return false }
            let id = e["id"]?.stringValue ?? ""
            var cfg = e["target"]?.object ?? [:]
            cfg["id"] = .string(id)
            guard Session.mode(cfg, c) == "reps",
                  !Recovery.isWarmupRow(set),
                  Session.done(.object(set)) else { return false }
            // Side sets: tag at whole-set aggregate level (clear any per-side stop to keep aggregate authoritative).
            if Session.isSideSet(.object(set)), var sides = set["sides"]?.object {
                for sideKey in ["L", "R"] {
                    if var one = sides[sideKey]?.object {
                        one["stop"] = nil
                        sides[sideKey] = .object(one)
                    }
                }
                set["sides"] = .object(sides)
            }
            let before = set
            EffortStop.apply(stop, to: &set)
            if set == before { return false }
            sets[setIdx] = .object(set)
            e["sets"] = .array(sets)
            entries[i] = .object(e)
            w["entries"] = .array(entries)
            if saved {
                let prevTs = w["_ts"]?.num ?? 0
                w["_ts"] = .number(max(now, prevTs + 1))
            }
            return true
        }
        if var a = s["active"]?.object, a["id"]?.stringValue == wid {
            let ok = applyTo(&a, saved: false)
            if ok { s["active"] = .object(a) }
            return ok
        }
        guard var list = s["workouts"]?.arrayValue,
              let k = list.firstIndex(where: { $0.object?["id"]?.stringValue == wid }),
              var w = list[k].object else { return false }
        let ok = applyTo(&w, saved: true)
        if ok {
            list[k] = .object(w)
            s["workouts"] = .array(list)
        }
        return ok
    }

    /// A watch start that is the phone's running workout: started on the phone (not from a watch),
    /// same routines, same day, within half an hour of each other.
    static func adopts(_ a: Object, start ev: Object, wid: String, at: Double) -> Bool {
        guard wid.hasPrefix("watch-"), let id = a["id"]?.stringValue, !id.hasPrefix("watch-"), let begun = n(a["start"]) else { return false }
        let ids = { (o: Object) in Set((o["routineIds"]?.arrayValue ?? []).compactMap(\.stringValue)) }
        return !ids(a).isEmpty && ids(a) == ids(ev) && a["d"]?.stringValue == Day.iso(at) && abs(begun - at) <= 30 * 60_000
    }

    /// `sessionEffort` on the saved workout `wid`, or on the running one when it is still that.
    static func setEffort(_ s: inout Object, wid: String, _ v: Double) {
        if var list = s["workouts"]?.arrayValue, let k = list.firstIndex(where: { $0.object?["id"]?.stringValue == wid }), var w = list[k].object {
            w["sessionEffort"] = .number(v)
            list[k] = .object(w)
            s["workouts"] = .array(list)
        } else if var a = s["active"]?.object, a["id"]?.stringValue == wid {
            a["sessionEffort"] = .number(v)
            s["active"] = .object(a)
        }
    }

    /// Whether entry `i` (or any member of its superset group) still has at least one undone set.
    /// Used so completing the final set of an exercise or superset does not start a rest timer.
    public static func hasRemainingSets(in entries: [Object], entryIndex i: Int) -> Bool {
        guard entries.indices.contains(i) else { return false }
        let sg = entries[i]["sg"]?.stringValue.flatMap { $0.isEmpty ? nil : $0 }
        let group = sg.map { g in entries.filter { $0["sg"]?.stringValue == g } } ?? [entries[i]]
        return group.contains { entry in
            (entry["sets"]?.arrayValue ?? []).contains { !Session.done($0) }
        }
    }

    /// What the phone's rest timer should do after a Watch `.tick` event.
    public enum TickRestAction: Equatable, Sendable {
        case start(seconds: Double)
        case stop
        case keep
    }

    /// Decides whether a Watch `.tick` starts a new rest, stops an already-running rest (fresh tick
    /// with no sets left or rest disabled), or leaves the current timer untouched (stale/expired tick).
    public static func tickRestAction(
        entries: [Object],
        entryIndex i: Int,
        restSeconds: Double?,
        now: Double,
        tickAt: Double?
    ) -> TickRestAction {
        if hasRemainingSets(in: entries, entryIndex: i), let rest = restSeconds, rest > 0 {
            let left = rest - max(0, (now - (tickAt ?? now)) / 1000)
            return left > 0 ? .start(seconds: left) : .keep
        }
        let fresh = tickAt.map { now - $0 < 60_000 } ?? true
        return fresh ? .stop : .keep
    }

    /// Applies one watch event to the document; what the app must still do comes back.
    public static func apply(_ ev: Object, to s: inout Object, today: String, now: Double, newId: String, catalog c: ExerciseCatalog) -> Effect {
        let active = s["active"]?.object
        let wid = ev["wid"]?.stringValue
        let ours = active != nil && (wid == nil || wid == active?["id"]?.stringValue)
        let at = n(ev["at"])
        let ref = (exId: ev["exId"]?.stringValue ?? "", entryIdx: Int(n(ev["entryIdx"]) ?? -1), setIdx: Int(n(ev["setIdx"]) ?? -1))
        let side = ev["side"]?.stringValue.flatMap { ["L", "R"].contains($0) ? $0 : nil }
        switch ev["type"]?.stringValue {
        case "start" where active == nil:
            let ids = (ev["routineIds"]?.arrayValue ?? []).compactMap(\.stringValue)
            let bw = n(ev["bw"]).flatMap { $0 > 0 && $0 < 700 ? $0 : nil }
            let start = at ?? now
            let day = wid != nil && at != nil ? Day.iso(start) : today
            // Clone-and-Pin 1b: Watch snapshots carry canonical parent IDs (1a), so resolve
            // through any aiClone pinned on `day`. Midnight boundary: if a snapshot built on day D
            // starts after 00:00 on D+1, `Day.iso(start)` resolves on D+1, finds no D pin, and
            // starts the parent routine.
            let resolvedIds = Schedule.resolvePin(s, ids: ids, day: day)
            let tolerance = AutoRegulation.deficitStallTolerance(s, today: day)
            s["active"] = .object(Session.begin(s, routineIds: resolvedIds, bodyweight: bw, id: wid ?? newId, now: start, day: day, catalog: c, extraStallTolerance: tolerance))
        case "start":
            // The watch started a workout, the phone started the same one before that start reached it
            // (the phone app was asleep): one workout, not two. The phone's takes the watch's id, so
            // the watch's sets land in it and the watch takes the phone's snapshots as its own.
            if let wid, var a = active, adopts(a, start: ev, wid: wid, at: at ?? now) {
                a["id"] = .string(wid)
                s["active"] = .object(a)
            }
        case "setDone":
            var f: Object = ["done": .bool(true)]
            for k in ["w", "r", "sec", "at"] { if let v = n(ev[k]) { f[k] = .number(v) } }
            if let h = hr(ev["hr"]) { f["hr"] = h }
            f.merge(effort(ev)) { $1 }
            if let st = n(ev["startedAt"]), st > 0, at == nil || (st <= at! && at! - st < 3_600_000) { f["startedAt"] = .number(st) }
            if case .bool? = ev["checked"] { f["checked"] = ev["checked"] }
            if let v = ev["vel"]?.object, let best = n(v["best"]), let last = n(v["last"]), let loss = n(v["loss"]),
               best > 0, best <= 50, last >= 0, last <= 50, loss >= 0, loss <= 1 {
                var velObj: Object = ["best": .number(best), "last": .number(last), "loss": .number(loss)]
                if let rawReps = v["reps"]?.arrayValue,
                   rawReps.count >= 4, rawReps.count <= WorkoutSet.Velocity.maxRepSeries {
                    let parsed = rawReps.compactMap(n)
                    if parsed.count == rawReps.count, parsed.allSatisfy({ $0 >= 0 && $0 <= 1 }) {
                        velObj["reps"] = .array(parsed.map { .number(($0 * 1000).rounded() / 1000) })
                    }
                }
                f["vel"] = .object(velObj)
            }
            let target = ours ? active!["id"]?.stringValue ?? "" : wid ?? ""
            // The row as it was, to tell a new tick from one the watch sends again.
            let entries = active?["entries"]?.arrayValue ?? []
            let i = resolveEntryIndex(in: entries, exId: ref.exId, entryIdx: ref.entryIdx)
            let row = i.flatMap { i in entries[i].object?["sets"]?.arrayValue.flatMap { $0.indices.contains(ref.setIdx) ? $0[ref.setIdx] : nil } }
            let wasDone = side.flatMap { row?.object?["sides"]?.object?[$0] }.map(Session.done) ?? Session.done(row)
            let ok = patchSet(&s, wid: target, exId: ref.exId, entryIdx: ref.entryIdx, setIdx: ref.setIdx, side: side, f, ifNewer: ours ? nil : at)
            // As a tick on the phone: a new weight carries down, and the right side starts from the left's reps.
            if ours, ok, !wasDone, let i, let row, var a = s["active"]?.object, var es = a["entries"]?.arrayValue,
               es.indices.contains(i), var e = es[i].object, var sets = e["sets"]?.arrayValue, sets.indices.contains(ref.setIdx) {
                let before = side.flatMap { row.object?["sides"]?.object?[$0]?.object } ?? row.object
                if let w = f["w"], w != before?["w"] { sets = Session.settingWeight(sets, ref.setIdx, w.numberValue, side: side) }
                if side == "L", case .object(var o) = sets[ref.setIdx] { Session.rightFollowsLeft(&o); sets[ref.setIdx] = Session.syncSides(o) }
                e["sets"] = .array(sets); es[i] = .object(e); a["entries"] = .array(es); s["active"] = .object(a)
            }
            if ours, ok, !wasDone, let i, let row, !Session.isWarmup(row), side == nil || side == "R" { return .tick(entryIdx: i, at: at) }
        case "setStop":
            let target = ours ? active!["id"]?.stringValue ?? "" : wid ?? ""
            guard !target.isEmpty else { return .none }
            let rawStop = ev["stop"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let parsed: EffortStop?
            if rawStop.isEmpty {
                parsed = nil
            } else if let valid = EffortStop(rawValue: rawStop.lowercased()) {
                parsed = valid
            } else {
                return .none
            }
            patchStop(&s, wid: target, exId: ref.exId, entryIdx: ref.entryIdx, setIdx: ref.setIdx, stop: parsed, now: at ?? now, catalog: c)
        case "setHr":
            var f: Object = [:]
            if let h = hr(ev["hr"]) { f["hr"] = h }
            if let h = hr(ev["restHr"]) { f["restHr"] = h }
            if !f.isEmpty, let wid { patchSet(&s, wid: wid, exId: ref.exId, entryIdx: ref.entryIdx, setIdx: ref.setIdx, side: nil, f) }
        case "weighIn":
            if let w = n(ev["w"]), w > 0, w < 700 {
                let when = at ?? now
                BodyData.addWeighIn(&s, day: Day.iso(when), time: nil, weight: w, at: when, id: newId)
            }
        case "effort":
            // How hard the whole workout was (1-5), asked on the watch once it ended.
            if let wid, let v = n(ev["effort"]), (1...5).contains(v), v == v.rounded() { setEffort(&s, wid: wid, v) }
        case "edit" where ours:
            guard let evId = ev["id"]?.stringValue, !evId.isEmpty,
                  let op = ev["op"]?.stringValue,
                  let at, abs(now - at) <= editTTLMs,
                  var a = active,
                  var entries = a["entries"]?.arrayValue else { return .none }
            switch op {
            case "addExercise":
                guard let newExId = ev["newExId"]?.stringValue, !newExId.isEmpty, c[newExId] != nil else { return .none }
                ActiveEdit.addExercise(&a, state: s, id: newExId, catalog: c)
                s["active"] = .object(a)
                return .edited(id: evId)
            case "replaceExercise":
                guard let i = resolveEntryIndex(in: entries, exId: ref.exId, entryIdx: ref.entryIdx),
                      let current = entries[i].object,
                      !ActiveEdit.hasLoggedSet(current),
                      let newExId = ev["newExId"]?.stringValue, !newExId.isEmpty,
                      c[newExId] != nil,
                      newExId != current["id"]?.stringValue,
                      var replacement = Session.pickedEntry(s, id: newExId, catalog: c).object else { return .none }
                if let rid = current["rid"] { replacement["rid"] = rid }
                if current["noProg"] == .bool(true) { replacement["noProg"] = .bool(true) }
                ActiveEdit.swap(&a, i, with: replacement)
                s["active"] = .object(a)
                return .edited(id: evId)
            case "deleteExercise":
                guard let i = resolveEntryIndex(in: entries, exId: ref.exId, entryIdx: ref.entryIdx),
                      let current = entries[i].object,
                      !ActiveEdit.hasLoggedSet(current) else { return .none }
                ActiveEdit.remove(&a, i)
                s["active"] = .object(a)
                return .edited(id: evId)
            case "addSet", "setFailure", "setWarmup":
                guard let i = resolveEntryIndex(in: entries, exId: ref.exId, entryIdx: ref.entryIdx),
                      var entry = entries[i].object,
                      let sets = entry["sets"]?.arrayValue else { return .none }
                let id = entry["id"]?.stringValue ?? ""
                var cfg = entry["target"]?.object ?? [:]
                cfg["id"] = .string(id)
                let mode = Session.mode(cfg, c)
                let nextSets: [JSONValue]
                switch op {
                case "addSet":
                    guard !sets.isEmpty else { return .none }
                    nextSets = SetEdit.addSet(sets)
                case "setFailure":
                    guard case .bool(let on)? = ev["on"],
                          sets.indices.contains(ref.setIdx),
                          mode != "cardio",
                          !Recovery.isWarmupRow(sets[ref.setIdx].object) else { return .none }
                    nextSets = SetEdit.setFailure(sets, ref.setIdx, on: on)
                case "setWarmup":
                    guard case .bool(let on)? = ev["on"],
                          sets.indices.contains(ref.setIdx),
                          mode == "reps",
                          !Session.done(sets[ref.setIdx]) else { return .none }
                    if on {
                        guard ref.setIdx == sets.firstIndex(where: { !Recovery.isWarmupRow($0.object) }),
                              SetEdit.canBeWarmup(sets[ref.setIdx]),
                              sets.indices.contains(where: { $0 != ref.setIdx && !Recovery.isWarmupRow(sets[$0].object) }) else { return .none }
                        nextSets = SetEdit.makeWarmup(sets, ref.setIdx)
                    } else {
                        guard ref.setIdx == sets.lastIndex(where: { Recovery.isWarmupRow($0.object) }) else { return .none }
                        nextSets = SetEdit.makeWork(sets, ref.setIdx)
                    }
                default:
                    return .none
                }
                entry["sets"] = .array(nextSets)
                entries[i] = .object(entry)
                a["entries"] = .array(entries)
                s["active"] = .object(a)
                return .edited(id: evId)
            default:
                return .none
            }
        case "rest" where ours: return .rest(endsAt: n(ev["endsAt"]))
        case "finish" where ours: return .finish
        case "discard" where ours: return .discard
        default: break
        }
        return .none
    }
}
