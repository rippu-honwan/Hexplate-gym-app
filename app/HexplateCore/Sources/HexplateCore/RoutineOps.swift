import Foundation

/// Editing a plan: routines and the exercises in them.
/// history.js and superset-meta.js; RoutineGoldenTests holds it to their output. A planned
/// exercise ("slot") is kept as the document has it, so fields Hexplate does not edit survive.
public enum RoutineOps {
    public typealias Object = [String: JSONValue]

    // MARK: Routines

    /// Ephemeral date-scoped AI Coach clones (`aiClone: true`) live in `routines[]` for sync
    /// compatibility but stay hidden from user-facing routine lists.
    public static func isAIClone(_ routine: Object) -> Bool {
        routine["aiClone"] == .bool(true)
    }

    /// Archived routines remain in `routines[]` for historical references and sync compatibility,
    /// but are hidden from active plan lists, schedule pickers, Watch snapshots, and AI Coach.
    public static func isArchived(_ routine: Object) -> Bool {
        routine["archived"] == .bool(true)
    }

    // MARK: Folders & Archive

    public struct RoutineFolder: Identifiable, Codable, Equatable, Sendable {
        public let id: String
        public var name: String

        public init(id: String, name: String) {
            self.id = id
            self.name = name
        }
    }

    public static let folderNameMax = 40
    public static let folderCountMax = 30

    /// Validated routine folders in display order (trimmed names, deduplicated IDs).
    public static func folders(_ s: Object) -> [RoutineFolder] {
        var seen = Set<String>()
        var out: [RoutineFolder] = []
        for item in s["routineFolders"]?.arrayValue ?? [] {
            guard let o = item.object,
                  let rawId = o["id"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines), !rawId.isEmpty,
                  let rawName = o["name"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines), !rawName.isEmpty,
                  seen.insert(rawId).inserted else { continue }
            out.append(RoutineFolder(id: rawId, name: String(rawName.prefix(folderNameMax))))
        }
        return out
    }

    /// Resolves a routine's `folderId` only if that folder still exists in `s`; otherwise returns `nil`
    /// so orphaned routines fall back safely to Unfiled after concurrent delete-vs-move sync merges.
    public static func folderId(_ routine: Object, in s: Object) -> String? {
        guard let fid = routine["folderId"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines),
              !fid.isEmpty else { return nil }
        return folders(s).contains { $0.id == fid } ? fid : nil
    }

    private static func saveFolders(_ s: inout Object, _ list: [RoutineFolder]) {
        s["routineFolders"] = .array(list.map { .object(["id": .string($0.id), "name": .string($0.name)]) })
    }

    @discardableResult
    public static func createFolder(_ s: inout Object, name: String, id: String = newId()) -> RoutineFolder? {
        let clean = String(name.trimmingCharacters(in: .whitespacesAndNewlines).prefix(folderNameMax))
        guard !clean.isEmpty, !id.isEmpty else { return nil }
        var list = folders(s)
        guard list.count < folderCountMax, !list.contains(where: { $0.id == id }) else { return nil }
        let created = RoutineFolder(id: id, name: clean)
        list.append(created)
        saveFolders(&s, list)
        return created
    }

    @discardableResult
    public static func renameFolder(_ s: inout Object, id: String, name: String) -> Bool {
        let clean = String(name.trimmingCharacters(in: .whitespacesAndNewlines).prefix(folderNameMax))
        guard !clean.isEmpty else { return false }
        var list = folders(s)
        guard let idx = list.firstIndex(where: { $0.id == id }) else { return false }
        list[idx].name = clean
        saveFolders(&s, list)
        return true
    }

    /// Deletes a folder and moves its routines back to Unfiled (never deletes routines).
    public static func deleteFolder(_ s: inout Object, id: String) {
        let list = folders(s)
        guard list.contains(where: { $0.id == id }) else { return }
        saveFolders(&s, list.filter { $0.id != id })
        if var routines = s["routines"]?.arrayValue {
            var changed = false
            for i in routines.indices {
                guard var r = routines[i].object, r["folderId"]?.stringValue == id else { continue }
                r["folderId"] = nil
                routines[i] = .object(r)
                changed = true
            }
            if changed { s["routines"] = .array(routines) }
        }
    }

    private static func moveElements<T>(_ array: inout [T], fromOffsets offsets: IndexSet, toOffset destination: Int) {
        let valid = offsets.filter { array.indices.contains($0) }.sorted()
        guard !valid.isEmpty else { return }
        let moving = valid.map { array[$0] }
        let removedBefore = valid.filter { $0 < destination }.count
        for idx in valid.reversed() { array.remove(at: idx) }
        let insertAt = max(0, min(array.count, destination - removedBefore))
        array.insert(contentsOf: moving, at: insertAt)
    }

    public static func moveFolders(_ s: inout Object, from offsets: IndexSet, to destination: Int) {
        var list = folders(s)
        guard !list.isEmpty else { return }
        moveElements(&list, fromOffsets: offsets, toOffset: destination)
        saveFolders(&s, list)
    }

    public static func setRoutineFolder(_ s: inout Object, routineId: String, folderId: String?) {
        let targetFolder: String?
        if let raw = folderId?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty {
            guard folders(s).contains(where: { $0.id == raw }) else { return }
            targetFolder = raw
        } else {
            targetFolder = nil
        }
        guard var routines = s["routines"]?.arrayValue,
              let idx = routines.firstIndex(where: { $0.object?["id"] == .string(routineId) }),
              var r = routines[idx].object else { return }
        r["folderId"] = targetFolder.map(JSONValue.string)
        routines[idx] = .object(r)
        s["routines"] = .array(routines)
    }

    /// Reorders the subset of routines identified by `visibleIds` in place while keeping clones,
    /// archived routines, and routines in other folders anchored at their exact original indices.
    public static func moveRoutines(_ s: inout Object, visibleIds: [String], from offsets: IndexSet, to destination: Int) {
        guard var list = s["routines"]?.arrayValue, visibleIds.count > 1 else { return }
        let visibleSet = Set(visibleIds)
        let slots = list.indices.filter {
            guard let id = list[$0].object?["id"]?.stringValue else { return false }
            return visibleSet.contains(id)
        }
        guard slots.count == visibleIds.count else { return }
        var subset = slots.map { list[$0] }
        moveElements(&subset, fromOffsets: offsets, toOffset: destination)
        for (slot, item) in zip(slots, subset) { list[slot] = item }
        s["routines"] = .array(list)
    }

    /// Whether a routine may be archived: rejects `aiClone` routines and any routine referenced by
    /// the currently running programme (`Programmes.status(s, today:)?.programme`).
    public static func canArchive(_ s: Object, id: String, today: String) -> Bool {
        guard let routine = (s["routines"]?.arrayValue ?? []).compactMap(\.object)
            .first(where: { $0["id"] == .string(id) }),
              !isAIClone(routine) else { return false }
        if let st = Programmes.status(s, today: today),
           Programmes.routineIds(s, st.programme).contains(id) {
            return false
        }
        return true
    }

    /// Archives or unarchives a routine. Mirrors `mcp_write.set_routine_archived` (verified against
    /// shared fixture `Fixtures/archive-cases.json`).
    ///
    /// When archiving: removes the target routine ID and its child `aiClone` IDs from `week`,
    /// `dayPlan` (`iso >= today`), `queue.ids`, and `rotation.sequence` (wrapping `rotation.at`
    /// modulo remaining count, or dropping `rotation` when empty/rest-only). Does NOT delete child
    /// `aiClone` objects from `routines` (left for `pruneExpiredClones`).
    @discardableResult
    public static func setRoutineArchived(_ s: inout Object, id: String, archived: Bool, today: String) -> Bool {
        guard var routines = s["routines"]?.arrayValue,
              let idx = routines.firstIndex(where: { $0.object?["id"] == .string(id) }),
              var target = routines[idx].object,
              !isAIClone(target) else { return false }
        if archived && !canArchive(s, id: id, today: today) {
            return false
        }

        if archived {
            target["archived"] = .bool(true)
            routines[idx] = .object(target)
            s["routines"] = .array(routines)
        } else {
            target["archived"] = nil
            routines[idx] = .object(target)
            s["routines"] = .array(routines)
            return true
        }

        var toClear: Set<String> = [id]
        for r in routines.compactMap(\.object) where isAIClone(r) && r["cloneOf"] == .string(id) {
            if let cid = r["id"]?.stringValue, !cid.isEmpty { toClear.insert(cid) }
        }

        // 1. week
        if var week = s["week"]?.object {
            for (day, v) in week {
                let ids = v.stringValue.map { [$0] } ?? Schedule.strings(v)
                guard ids.contains(where: toClear.contains) else { continue }
                let left = ids.filter { !toClear.contains($0) }
                week[day] = left.isEmpty ? nil : .array(left.map(JSONValue.string))
            }
            s["week"] = .object(week)
        }

        // 2. dayPlan (clear today and future only; preserve past iso < today)
        if var plan = s["dayPlan"]?.object {
            for (iso, v) in plan where iso >= today && v.stringValue.map(toClear.contains) == true {
                plan[iso] = nil
            }
            s["dayPlan"] = .object(plan)
        }

        // 3. queue
        if var queue = s["queue"]?.object, let rawIds = queue["ids"]?.arrayValue {
            let kept = rawIds.filter { v in !(v.stringValue.map(toClear.contains) ?? false) }
            if kept.isEmpty {
                s["queue"] = nil
            } else {
                queue["ids"] = .array(kept)
                s["queue"] = .object(queue)
            }
        }

        // 4. rotation (wrap `at` modulo remaining count; drop rotation if empty or rest-only)
        if var rot = s["rotation"]?.object, let rawSeq = rot["sequence"]?.arrayValue {
            let seq = rawSeq.compactMap(\.stringValue)
            let oldAt = Int(rot["at"]?.num ?? 0)
            var removedBefore = 0
            for (i, item) in seq.enumerated() where i < oldAt && toClear.contains(item) {
                removedBefore += 1
            }
            let remaining = seq.filter { !toClear.contains($0) }
            if remaining.isEmpty || !remaining.contains(where: { $0 != Schedule.rest }) {
                s["rotation"] = nil
            } else {
                let count = remaining.count
                let wrapped = ((oldAt - removedBefore) % count + count) % count
                rot["sequence"] = .array(remaining.map(JSONValue.string))
                rot["at"] = .number(Double(wrapped))
                s["rotation"] = .object(rot)
            }
        }

        return true
    }

    /// Routine IDs currently referenced by any schedule pointer or active session.
    /// When `dayPlanFrom` is provided, only `dayPlan` pins on or after `dayPlanFrom` count as
    /// active references (so past pins do not keep expired `aiClone` routines alive forever).
    static func referencedRoutineIds(in s: Object, dayPlanFrom: String? = nil) -> Set<String> {
        var ids = Set<String>()
        for (iso, value) in s["dayPlan"]?.object ?? [:] {
            if let from = dayPlanFrom, iso < from { continue }
            if let id = value.stringValue, !id.isEmpty, id != Schedule.rest { ids.insert(id) }
        }
        for value in s["week"]?.object?.values ?? [:].values {
            if let id = value.stringValue, !id.isEmpty { ids.insert(id) }
            for id in Schedule.strings(value) where !id.isEmpty { ids.insert(id) }
        }
        for id in Schedule.strings(s["rotation"]?.object?["sequence"]) where !id.isEmpty && id != Schedule.rest {
            ids.insert(id)
        }
        for id in Schedule.strings(s["queue"]?.object?["ids"]) where !id.isEmpty {
            ids.insert(id)
        }
        if let active = s["active"]?.object {
            for id in Schedule.strings(active["routineIds"]) where !id.isEmpty { ids.insert(id) }
            if let id = active["routineId"]?.stringValue, !id.isEmpty { ids.insert(id) }
        }
        return ids
    }

    /// Removes a routine, any `aiClone` routines derived from it (1d cascade), and every pointer to
    /// them in `week` (a day left empty loses its key) and `dayPlan`.
    public static func deleteRoutine(_ s: inout Object, id: String) {
        let raw = s["routines"]?.arrayValue ?? []
        var toDelete: Set<String> = [id]
        for r in raw.compactMap(\.object) where isAIClone(r) && r["cloneOf"] == .string(id) {
            if let cid = r["id"]?.stringValue { toDelete.insert(cid) }
        }
        s["routines"] = .array(raw.filter { v in
            guard let rid = v.object?["id"]?.stringValue else { return true }
            return !toDelete.contains(rid)
        })
        if var week = s["week"]?.object {
            for (day, v) in week {
                let ids = v.stringValue.map { [$0] } ?? Schedule.strings(v)
                guard ids.contains(where: toDelete.contains) else { continue }
                let left = ids.filter { !toDelete.contains($0) }
                week[day] = left.isEmpty ? nil : .array(left.map(JSONValue.string))
            }
            s["week"] = .object(week)
        }
        if var plan = s["dayPlan"]?.object {
            for (iso, v) in plan where v.stringValue.map(toDelete.contains) == true { plan[iso] = nil }
            s["dayPlan"] = .object(plan)
        }
    }

    /// Garbage-collects stale or past-orphan `aiClone` routines on app launch, clearing any past
    /// `dayPlan` pins pointing to pruned clones:
    /// 1. Clones not referenced by any current/future `dayPlan` (`iso >= today`), `week`,
    ///    `rotation`, `queue`, or `active` with missing/invalid `ephemeralDate` or
    ///    `ephemeralDate < today - maxAgeDays`.
    /// 2. Orphan clones (parent deleted/missing) with missing/invalid `ephemeralDate` or
    ///    `ephemeralDate < today` (keeping today's and future orphans runnable until their date passes).
    public static func pruneExpiredClones(_ s: inout Object, today: String, maxAgeDays: Int = 30) {
        guard let cutoff = Day.adding(-maxAgeDays, to: today),
              let raw = s["routines"]?.arrayValue, !raw.isEmpty else { return }
        let liveParents = Set(raw.compactMap(\.object).filter { !isAIClone($0) }.compactMap { $0["id"]?.stringValue })
        let activeReferences = referencedRoutineIds(in: s, dayPlanFrom: today)

        var kept: [JSONValue] = []
        var prunedIds = Set<String>()
        kept.reserveCapacity(raw.count)

        for value in raw {
            guard let r = value.object, isAIClone(r), let rid = r["id"]?.stringValue else {
                kept.append(value)
                continue
            }
            let ephem = r["ephemeralDate"]?.stringValue
            let validDate = ephem.map { Programmes.isISO(.string($0)) } ?? false
            let parentId = r["cloneOf"]?.stringValue
            let isOrphan = (parentId == nil || parentId!.isEmpty || !liveParents.contains(parentId!))
            let pruneOrphan = isOrphan && (!validDate || ephem! < today)
            let pruneExpiredUnreferenced = !activeReferences.contains(rid) && (!validDate || ephem! < cutoff)

            if pruneOrphan || pruneExpiredUnreferenced {
                prunedIds.insert(rid)
            } else {
                kept.append(value)
            }
        }

        if kept.count != raw.count {
            s["routines"] = .array(kept)
        }
        if !prunedIds.isEmpty, var plan = s["dayPlan"]?.object {
            var planChanged = false
            for (iso, v) in plan where v.stringValue.map(prunedIds.contains) == true {
                plan[iso] = nil
                planChanged = true
            }
            if planChanged { s["dayPlan"] = .object(plan) }
        }
    }

    /// A copy under a new id: "Push (Copy)", and "Push (Copy 2)" for a copy of that.
    /// Strips ephemeral AI clone markers so user-duplicated routines stay visible and are never GC'd.
    public static func copyRoutine(_ routine: Object, newId: String) -> Object {
        var copy = routine
        copy["id"] = .string(newId)
        copy["aiClone"] = nil
        copy["cloneOf"] = nil
        copy["ephemeralDate"] = nil
        copy["archived"] = nil
        let name = routine["name"]?.stringValue ?? ""
        if let m = name.wholeMatch(of: /^(.*) \(Copy(?: (\d+))?\)$/) {
            copy["name"] = .string("\(m.1) (Copy \((m.2.flatMap { Int($0) } ?? 1) + 1))")
        } else {
            copy["name"] = .string(name + " (Copy)")
        }
        return copy
    }

    public static func newRoutine(id: String, name: String) -> Object {
        ["id": .string(id), "name": .string(name), "emoji": .string("figureStrength"), "ex": .array([])]
    }

    /// A new id: the time in base 36 and five random characters.
    public static func newId(now: Double = Date().timeIntervalSince1970 * 1000) -> String {
        let alphabet = Array("0123456789abcdefghijklmnopqrstuvwxyz")
        return String(Int(now), radix: 36) + String((0..<5).map { _ in alphabet.randomElement()! })
    }

    // MARK: Supersets

    private static func sg(_ e: JSONValue?) -> String? { e?.object?["sg"]?.stringValue.flatMap { $0.isEmpty ? nil : $0 } }

    private static func group(_ items: [JSONValue], around i: Int) -> ClosedRange<Int> {
        guard let tag = sg(items[i]) else { return i...i }
        var first = i, last = i
        while first > 0, sg(items[first - 1]) == tag { first -= 1 }
        while last + 1 < items.count, sg(items[last + 1]) == tag { last += 1 }
        return first...last
    }

    /// Supersets two neighbours; either one's group, when it has one, takes the other in.
    /// Nil when the two are not neighbours in the list.
    public static func pairAdjacent(_ items: [JSONValue], _ first: Int, _ second: Int) -> [JSONValue]? {
        guard items.indices.contains(first), items.indices.contains(second), abs(first - second) == 1 else { return nil }
        var next = items
        let left = min(first, second), right = max(first, second)
        var tag = sg(next[left]) ?? sg(next[right])
        if tag == nil {
            let base = "sg-\(left)-\(right)"
            var candidate = base, n = 2
            while next.contains(where: { sg($0) == candidate }) { candidate = "\(base)-\(n)"; n += 1 }
            tag = candidate
        }
        for i in Set(group(next, around: left)).union(group(next, around: right)) {
            guard var e = next[i].object else { continue }
            e["sg"] = .string(tag!)
            next[i] = .object(e)
        }
        return next
    }

    /// Takes one exercise out of its superset; a neighbour left alone loses its tag too.
    public static func unpairSuperset(_ items: [JSONValue], _ idx: Int) -> [JSONValue]? {
        guard items.indices.contains(idx), var e = items[idx].object else { return nil }
        var next = items
        e["sg"] = nil
        next[idx] = .object(e)
        dropLonelyTags(&next)
        return next
    }

    private static func dropLonelyTags(_ ex: inout [JSONValue]) {
        // Each entry is judged against its neighbours as they are at that moment, front to back.
        for i in ex.indices {
            guard let tag = sg(ex[i]), var e = ex[i].object else { continue }
            let before = i > 0 ? sg(ex[i - 1]) : nil, after = i + 1 < ex.count ? sg(ex[i + 1]) : nil
            if before != tag && after != tag { e["sg"] = nil; ex[i] = .object(e) }
        }
    }

    /// After any edit of the list: tags that lost their partner go, and every member of a group
    /// carries the group's name and rest.
    public static func cleanupSupersets(_ ex: inout [JSONValue]) {
        dropLonelyTags(&ex)
        var names: [String: String] = [:], rests: [String: Double] = [:], order: [String] = []
        for i in ex.indices {
            guard var e = ex[i].object else { continue }
            guard let tag = sg(ex[i]) else {
                e["sgName"] = nil; e["sgRest"] = nil
                ex[i] = .object(e)
                continue
            }
            if !order.contains(tag) { order.append(tag) }
            if names[tag] == nil, let name = e["sgName"]?.stringValue, !name.isEmpty { names[tag] = name }
            if rests[tag] == nil, let rest = e["sgRest"]?.num, rest > 0 { rests[tag] = rest }
        }
        for tag in order {
            let name = String((names[tag] ?? "").trimmingCharacters(in: .whitespaces).prefix(40))
            let rest = rests[tag].map { ($0 + 0.5).rounded(.down) } ?? 0
            for i in ex.indices where sg(ex[i]) == tag {
                guard var e = ex[i].object else { continue }
                e["sgName"] = name.isEmpty ? nil : .string(name)
                e["sgRest"] = rest > 0 ? .number(rest) : nil
                ex[i] = .object(e)
            }
        }
    }

    // MARK: A planned exercise

    /// What a freshly picked exercise starts with: a hold is timed, cardio has minutes and a
    /// speed, a one-limb exercise is per side.
    public static func pickedConfig(id: String, catalog: ExerciseCatalog) -> Object {
        let ex = catalog[id]
        if ex?.isHold != true, ex?.isCardio == true {
            return ["sets": .number(1), "min": .number(20), "speed": .number(8)]
        }
        let timed = ex?.isHold == true
        var cfg: Object = ["sets": .number(3), "weight": .number(0), "mode": .string(timed ? "time" : "reps")]
        cfg[timed ? "sec" : "reps"] = .number(timed ? 45 : 10)
        if ex?.isBodyweightEquipment == true { cfg["bodyweight"] = .bool(true) }
        if ex?.isOneLimb == true {
            cfg["side"] = .bool(true)
            if !timed { cfg["reps"] = .number(20) }
        }
        return cfg
    }

    /// How a slot is logged.
    public static func mode(_ cfg: Object, catalog: ExerciseCatalog) -> String {
        if let m = cfg["mode"]?.stringValue, ["reps", "time", "cardio"].contains(m) { return m }
        if present(cfg["min"]) || present(cfg["speed"]) { return "cardio" }
        return cfg["id"]?.stringValue.flatMap { catalog[$0] }?.isCardio == true ? "cardio" : "reps"
    }

    public static func isBodyweight(_ cfg: Object, catalog: ExerciseCatalog) -> Bool {
        if let v = cfg["bodyweight"], v != .null { return v == .bool(true) }
        return cfg["id"]?.stringValue.flatMap { catalog[$0] }?.isBodyweightEquipment == true
    }

    private static func present(_ v: JSONValue?) -> Bool { v != nil && v != .null }
    private static func positive(_ v: JSONValue?, or fallback: Double) -> Double { (v?.num ?? 0) != 0 ? v!.num : fallback }

    /// "3 × 8–10 · 62.5 kg", "3 × 12–16 · 20 kg · 6–8/side", "2 × 0:45": what a slot asks for.
    // ponytail: pyramids and back-off sets read as their plain sets × reps; port pyramid.js and
    // backoff.js when the editor can make them.
    public static func line(_ cfg: Object, catalog: ExerciseCatalog, settings: ProfileSettings) -> String {
        let num = { (n: Double) in Format.number(n, decimals: settings.weightDecimals) }
        let m = mode(cfg, catalog: catalog)
        let n = Format.plain(positive(cfg["sets"], or: 1))
        let weight = cfg["weight"]?.num ?? 0
        let load = weight == 0 ? "" : " · " + (isBodyweight(cfg, catalog: catalog) ? "+" : "") + num(weight) + " " + settings.unit
        let side = cfg["side"] == .bool(true)

        if m == "cardio" {
            let kmh = positive(cfg["speed"], or: 8)
            let shown = settings.speedUnit == "mph" ? (kmh / 1.609344 * 100 + 0.5).rounded(.down) / 100 : kmh
            let incline = (cfg["incline"]?.num ?? 0) > 0 ? " · \(num(cfg["incline"]!.num))% incline" : ""
            return "\(n) × \(Format.plain(positive(cfg["min"], or: 20))) min @ \(num(shown)) \(settings.speedUnit == "mph" ? "mph" : "km/h")" + incline
        }
        if m == "time" {
            return "\(n) × \(Format.seconds(positive(cfg["sec"], or: 45)))" + load + (side ? " · per side" : "")
        }
        let reps = cfg["reps"]?.num ?? 0, low = cfg["repsMin"]?.num ?? 0
        let range = { (text: (Double) -> String) in low > 0 && low < reps ? "\(text(low))–\(text(reps))" : text(reps) }
        let setsMax = cfg["setsMax"]?.num ?? 0
        let sets = setsMax > positive(cfg["sets"], or: 1) ? "\(n)–\(Format.plain(setsMax))" : n
        return "\(sets) × \(range(Format.plain))" + load + (side ? " · \(range { num($0 / 2) })/side" : "")
    }

    // MARK: Post-workout routine diff & selective apply

    public struct RoutineDiffItem: Identifiable, Equatable, Sendable {
        public enum Kind: String, Equatable, Sendable {
            case addedExercise
            case removedExercise
            case replacedExercise
            case setsChanged
            case repsChanged
            case reordered
        }

        public let id: String
        public let kind: Kind
        public let exerciseId: String
        public let oldExerciseId: String?
        public let slotIndex: Int?
        public let activeIndex: Int?
        public let oldSets: Int?
        public let newSets: Int?
        public let oldReps: Int?
        public let newReps: Int?

        public init(
            id: String,
            kind: Kind,
            exerciseId: String,
            oldExerciseId: String? = nil,
            slotIndex: Int? = nil,
            activeIndex: Int? = nil,
            oldSets: Int? = nil,
            newSets: Int? = nil,
            oldReps: Int? = nil,
            newReps: Int? = nil
        ) {
            self.id = id
            self.kind = kind
            self.exerciseId = exerciseId
            self.oldExerciseId = oldExerciseId
            self.slotIndex = slotIndex
            self.activeIndex = activeIndex
            self.oldSets = oldSets
            self.newSets = newSets
            self.oldReps = oldReps
            self.newReps = newReps
        }
    }

    public struct RoutineDiff: Equatable, Sendable {
        public let routineId: String
        public let routineName: String
        public let items: [RoutineDiffItem]

        public init(routineId: String, routineName: String, items: [RoutineDiffItem]) {
            self.routineId = routineId
            self.routineName = routineName
            self.items = items
        }
    }

    private struct SlotKey: Hashable {
        let id: String
        let occurrence: Int
    }

    private static func entryWasIds(_ entry: Object) -> [String] {
        if let arr = entry["was"]?.arrayValue { return arr.compactMap(\.stringValue) }
        if let s = entry["was"]?.stringValue, !s.isEmpty { return [s] }
        return []
    }

    private static func logicalWorkSetCount(_ entry: Object, slot: Object, catalog: ExerciseCatalog) -> Int {
        let workRows = (entry["sets"]?.arrayValue ?? []).filter { !Session.isWarmup($0) }
        let m = mode(slot, catalog: catalog)
        if m == "time" && Session.isPerSide(slot) {
            return max(1, (workRows.count + 1) / 2)
        }
        return workRows.count
    }

    /// Computes structural differences between a live `active` session (before `completedWorkout`
    /// strips `plan`, `carried`, and skipped/undone rows) and its source routine.
    /// Returns `nil` for freestyle, clone-driven (`clonedFrom`), multi-routine, or mixed-`rid` sessions.
    public static func diffActiveRoutine(_ s: Object, active: Object, catalog: ExerciseCatalog) -> RoutineDiff? {
        if let cf = active["clonedFrom"], cf != .null { return nil }
        if let af = active["adaptedFrom"], af != .null { return nil }
        let routineIds: [String]
        if let arr = active["routineIds"]?.arrayValue {
            routineIds = arr.compactMap(\.stringValue).filter { !$0.isEmpty }
        } else if let one = active["routineId"]?.stringValue, !one.isEmpty {
            routineIds = [one]
        } else {
            return nil
        }
        guard routineIds.count == 1, let routineId = routineIds.first else { return nil }
        guard let routine = (s["routines"]?.arrayValue ?? []).compactMap(\.object)
            .first(where: { $0["id"] == .string(routineId) && !isAIClone($0) }) else { return nil }

        let activeEntries = (active["entries"]?.arrayValue ?? []).compactMap(\.object)
        guard !activeEntries.isEmpty else { return nil }
        // Mixed-routine session (another routine added mid-session): suppress diff.
        if activeEntries.contains(where: { e in
            if let rid = e["rid"]?.stringValue, !rid.isEmpty, rid != routineId { return true }
            return false
        }) {
            return nil
        }
        let hasAnyCompleted = activeEntries.contains { e in
            (e["sets"]?.arrayValue ?? []).contains { !Session.isWarmup($0) && Session.hasCompletedWork($0) }
        }
        guard hasAnyCompleted else { return nil }

        let routineSlots = (routine["ex"]?.arrayValue ?? []).compactMap(\.object)

        // Pair routine slots and active entries by (exerciseId, occurrence).
        var routineOcc: [String: Int] = [:]
        var routineKeyToIdx: [SlotKey: Int] = [:]
        var routineKeys: [SlotKey] = []
        for (i, slot) in routineSlots.enumerated() {
            let exId = slot["id"]?.stringValue ?? ""
            let occ = routineOcc[exId, default: 0]
            routineOcc[exId] = occ + 1
            let key = SlotKey(id: exId, occurrence: occ)
            routineKeyToIdx[key] = i
            routineKeys.append(key)
        }

        var activeOcc: [String: Int] = [:]
        var activeKeys: [SlotKey] = []
        for entry in activeEntries {
            let exId = entry["id"]?.stringValue ?? ""
            let occ = activeOcc[exId, default: 0]
            activeOcc[exId] = occ + 1
            activeKeys.append(SlotKey(id: exId, occurrence: occ))
        }

        var matchedRoutineToActive: [Int: Int] = [:]
        var matchedActiveToRoutine: [Int: Int] = [:]
        for (ai, key) in activeKeys.enumerated() {
            if let ri = routineKeyToIdx[key] {
                matchedRoutineToActive[ri] = ai
                matchedActiveToRoutine[ai] = ri
            }
        }

        var unmatchedRoutine = routineSlots.indices.filter { matchedRoutineToActive[$0] == nil }
        var unmatchedActive = activeEntries.indices.filter { matchedActiveToRoutine[$0] == nil }

        // Detect replacements: first via `was` (moved-sets swap), then same-index 1-to-1 swap.
        var replacements: [(slotIdx: Int, activeIdx: Int)] = []
        var usedRoutine = Set<Int>()
        var usedActive = Set<Int>()
        for ai in unmatchedActive {
            let was = entryWasIds(activeEntries[ai])
            guard !was.isEmpty else { continue }
            if let ri = unmatchedRoutine.first(where: { !usedRoutine.contains($0) && was.contains(routineSlots[$0]["id"]?.stringValue ?? "") }) {
                replacements.append((ri, ai))
                usedRoutine.insert(ri)
                usedActive.insert(ai)
            }
        }
        for ri in unmatchedRoutine where !usedRoutine.contains(ri) {
            if unmatchedActive.contains(ri), !usedActive.contains(ri) {
                replacements.append((ri, ri))
                usedRoutine.insert(ri)
                usedActive.insert(ri)
            }
        }
        unmatchedRoutine.removeAll { usedRoutine.contains($0) }
        unmatchedActive.removeAll { usedActive.contains($0) }

        var items: [RoutineDiffItem] = []

        // 1. Replaced exercises
        for pair in replacements.sorted(by: { $0.slotIdx < $1.slotIdx }) {
            let oldId = routineSlots[pair.slotIdx]["id"]?.stringValue ?? ""
            let newId = activeEntries[pair.activeIdx]["id"]?.stringValue ?? ""
            guard !newId.isEmpty, oldId != newId else { continue }
            items.append(RoutineDiffItem(
                id: "replace:\(pair.slotIdx):\(oldId)->\(newId)",
                kind: .replacedExercise,
                exerciseId: newId,
                oldExerciseId: oldId,
                slotIndex: pair.slotIdx,
                activeIndex: pair.activeIdx
            ))
        }

        // 2. Removed exercises (genuinely deleted from active, not merely skipped)
        for ri in unmatchedRoutine {
            let exId = routineSlots[ri]["id"]?.stringValue ?? ""
            guard !exId.isEmpty else { continue }
            items.append(RoutineDiffItem(
                id: "remove:\(ri):\(exId)",
                kind: .removedExercise,
                exerciseId: exId,
                slotIndex: ri
            ))
        }

        // 3. Added exercises (only those with at least one completed working set)
        for ai in unmatchedActive {
            let entry = activeEntries[ai]
            let exId = entry["id"]?.stringValue ?? ""
            guard !exId.isEmpty else { continue }
            let workDone = (entry["sets"]?.arrayValue ?? []).filter { !Session.isWarmup($0) && Session.hasCompletedWork($0) }
            guard !workDone.isEmpty else { continue }
            let newSets = logicalWorkSetCount(entry, slot: entry["target"]?.object ?? ["id": .string(exId)], catalog: catalog)
            items.append(RoutineDiffItem(
                id: "add:\(ai):\(exId)",
                kind: .addedExercise,
                exerciseId: exId,
                activeIndex: ai,
                newSets: max(1, newSets)
            ))
        }

        // 4. Sets & reps changes on matched slots (ignoring programme-driven slots and weight-only changes)
        for ri in routineSlots.indices {
            guard let ai = matchedRoutineToActive[ri] else { continue }
            let slot = routineSlots[ri]
            let entry = activeEntries[ai]
            let exId = slot["id"]?.stringValue ?? ""
            let planKind = entry["plan"]?.object?["kind"]?.stringValue
            if planKind == "programme" { continue }

            let routineSets = max(1, Int(positive(slot["sets"], or: 1)))
            let prescribedSets = max(1, Int(positive(entry["target"]?.object?["sets"] ?? entry["planned"]?.object?["sets"], or: Double(routineSets))))
            let actualRows = logicalWorkSetCount(entry, slot: slot, catalog: catalog)
            if actualRows > 0 && actualRows != prescribedSets && actualRows != routineSets {
                items.append(RoutineDiffItem(
                    id: "sets:\(ri):\(exId)",
                    kind: .setsChanged,
                    exerciseId: exId,
                    slotIndex: ri,
                    activeIndex: ai,
                    oldSets: routineSets,
                    newSets: actualRows
                ))
            }

            if mode(slot, catalog: catalog) == "reps", entry["carried"] != .bool(true) {
                let policy = entry["plan"]?.object?["policy"]?.stringValue
                if policy != "double" && policy != "triple" {
                    let workRows = (entry["sets"]?.arrayValue ?? []).filter { !Session.isWarmup($0) && Session.hasCompletedWork($0) }
                    let doneReps = workRows.compactMap { row -> Int? in
                        let r = Int((row.object?["r"]?.num ?? 0).rounded())
                        return r > 0 ? r : nil
                    }
                    if !doneReps.isEmpty, Set(doneReps).count == 1, let newReps = doneReps.first {
                        let routineReps = Int(slot["reps"]?.num ?? 0)
                        let targetReps = Int(entry["target"]?.object?["reps"]?.num ?? 0)
                        // Never propose lowering a routine's target reps on missed-rep / tired days;
                        // only offer when completed reps cleanly exceed both routine and prescribed targets.
                        if routineReps > 0 && newReps > routineReps && newReps > targetReps {
                            items.append(RoutineDiffItem(
                                id: "reps:\(ri):\(exId)",
                                kind: .repsChanged,
                                exerciseId: exId,
                                slotIndex: ri,
                                activeIndex: ai,
                                oldReps: routineReps,
                                newReps: newReps
                            ))
                        }
                    }
                }
            }
        }

        // 5. Order change across surviving matched slots
        let matchedOrder: [Int] = activeEntries.indices.compactMap { ai in
            if let ri = matchedActiveToRoutine[ai] { return ri }
            if let rep = replacements.first(where: { $0.activeIdx == ai }) { return rep.slotIdx }
            return nil
        }
        if matchedOrder.count >= 2, zip(matchedOrder, matchedOrder.dropFirst()).contains(where: { $0 > $1 }) {
            items.append(RoutineDiffItem(
                id: "reorder:\(routineId)",
                kind: .reordered,
                exerciseId: ""
            ))
        }

        guard !items.isEmpty else { return nil }
        return RoutineDiff(
            routineId: routineId,
            routineName: routine["name"]?.stringValue ?? "",
            items: items
        )
    }

    /// Applies only the selected `RoutineDiffItem`s from `active` onto the target routine in `s`,
    /// preserving untouched slot fields (`note`, `prog`, `repsMin`, `setsMax`, `restSec`, `sg`, etc.).
    public static func applyActiveDiff(
        _ s: inout Object,
        diff: RoutineDiff,
        active: Object,
        selectedIds: Set<String>,
        catalog: ExerciseCatalog
    ) {
        let chosen = diff.items.filter { selectedIds.contains($0.id) }
        guard !chosen.isEmpty,
              var routines = s["routines"]?.arrayValue,
              let rIdx = routines.firstIndex(where: { $0.object?["id"] == .string(diff.routineId) }),
              var routine = routines[rIdx].object else { return }

        let activeEntries = (active["entries"]?.arrayValue ?? []).compactMap(\.object)
        var tracked: [(origIdx: Int?, activeIdx: Int?, slot: Object)] = (routine["ex"]?.arrayValue ?? [])
            .compactMap(\.object)
            .enumerated()
            .map { (origIdx: $0.offset, activeIdx: nil, slot: $0.element) }

        // Map matched active indices for optional reorder.
        var routineOcc: [String: Int] = [:]
        var keyToTracked: [SlotKey: Int] = [:]
        for (i, item) in tracked.enumerated() {
            let exId = item.slot["id"]?.stringValue ?? ""
            let occ = routineOcc[exId, default: 0]
            routineOcc[exId] = occ + 1
            keyToTracked[SlotKey(id: exId, occurrence: occ)] = i
        }
        var activeOcc: [String: Int] = [:]
        for (ai, entry) in activeEntries.enumerated() {
            let exId = entry["id"]?.stringValue ?? ""
            let occ = activeOcc[exId, default: 0]
            activeOcc[exId] = occ + 1
            if let ti = keyToTracked[SlotKey(id: exId, occurrence: occ)] {
                tracked[ti].activeIdx = ai
            }
        }

        var removeOrigIndices = Set<Int>()
        var reorderRequested = false

        for item in chosen {
            switch item.kind {
            case .replacedExercise:
                guard let si = item.slotIndex,
                      let ti = tracked.firstIndex(where: { $0.origIdx == si }) else { continue }
                var slot = tracked[ti].slot
                let oldMode = mode(slot, catalog: catalog)
                var fresh = pickedConfig(id: item.exerciseId, catalog: catalog)
                fresh["id"] = .string(item.exerciseId)
                let newMode = mode(fresh, catalog: catalog)
                if oldMode == newMode {
                    slot["id"] = .string(item.exerciseId)
                    slot["bodyweight"] = fresh["bodyweight"]
                    slot["side"] = fresh["side"]
                    slot["weight"] = nil
                    slot["inc"] = nil
                    slot["dbLoad"] = nil
                    slot["stack"] = nil
                } else {
                    for keepKey in ["sg", "sgName", "sgRest", "restSec", "prog"] {
                        if let v = slot[keepKey] { fresh[keepKey] = v }
                    }
                    slot = fresh
                }
                tracked[ti].slot = slot
                tracked[ti].activeIdx = item.activeIndex

            case .setsChanged:
                guard let si = item.slotIndex, let newSets = item.newSets,
                      let ti = tracked.firstIndex(where: { $0.origIdx == si }) else { continue }
                tracked[ti].slot["sets"] = .number(Double(newSets))
                if let maxS = tracked[ti].slot["setsMax"]?.num, maxS > 0, Int(maxS) < newSets {
                    tracked[ti].slot["setsMax"] = .number(Double(newSets))
                }

            case .repsChanged:
                guard let si = item.slotIndex, let newReps = item.newReps,
                      let ti = tracked.firstIndex(where: { $0.origIdx == si }) else { continue }
                tracked[ti].slot["reps"] = .number(Double(newReps))
                if let minR = tracked[ti].slot["repsMin"]?.num, Int(minR) >= newReps {
                    tracked[ti].slot["repsMin"] = nil
                }

            case .removedExercise:
                if let si = item.slotIndex { removeOrigIndices.insert(si) }

            case .addedExercise:
                var cfg = pickedConfig(id: item.exerciseId, catalog: catalog)
                cfg["id"] = .string(item.exerciseId)
                if let newSets = item.newSets { cfg["sets"] = .number(Double(max(1, newSets))) }
                if let ai = item.activeIndex, activeEntries.indices.contains(ai) {
                    let entry = activeEntries[ai]
                    let workDone = (entry["sets"]?.arrayValue ?? []).filter { !Session.isWarmup($0) && Session.hasCompletedWork($0) }
                    if mode(cfg, catalog: catalog) == "reps", let r = workDone.first?.object?["r"]?.num, r > 0 {
                        cfg["reps"] = .number(r)
                    } else if mode(cfg, catalog: catalog) == "time", let sec = workDone.first?.object?["sec"]?.num, sec > 0 {
                        cfg["sec"] = .number(sec)
                    }
                }
                tracked.append((origIdx: nil, activeIdx: item.activeIndex, slot: cfg))

            case .reordered:
                reorderRequested = true
            }
        }

        tracked.removeAll { item in item.origIdx.map(removeOrigIndices.contains) == true }

        if reorderRequested {
            // Reorder items that have an active index into active workout order while keeping
            // non-active items anchored in place.
            let positions = tracked.indices.filter { tracked[$0].activeIdx != nil }
            let sortedActive = positions.map { tracked[$0] }.sorted { ($0.activeIdx ?? 0) < ($1.activeIdx ?? 0) }
            for (pos, element) in zip(positions, sortedActive) {
                tracked[pos] = element
            }
        }

        var ex = tracked.map { JSONValue.object($0.slot) }
        cleanupSupersets(&ex)
        routine["ex"] = .array(ex)
        routines[rIdx] = .object(routine)
        s["routines"] = .array(routines)
    }
}
