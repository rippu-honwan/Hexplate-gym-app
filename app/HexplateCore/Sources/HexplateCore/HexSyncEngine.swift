import Foundation

/// Native Swift state-document merge and change-count engine.
/// Supporting helpers live in `HexSyncParts.swift`. Keys it does not merge individually,
/// `meals` among them, follow newer-copy precedence (`HexMerge` merges `meals` itself).
///
/// Verified against the frozen 1,070-case canonical regression corpus in `HexSyncEngineTests`
/// and `MergeGoldenTests`. Neither function reads a wall clock.
///
/// Malformed list keys or null weigh-ins during a unit switch are handled gracefully as empty or
/// preserved rather than crashing.
enum HexSyncEngine {
    typealias Object = [String: JSONValue]

    // MARK: Merge

    /// Both copies' entries kept, the newer copy deciding the rest.
    static func merge(_ local: Object, _ server: Object) -> Object {
        var a = local, b = server
        var aIsNewer = !greater(or(server["_ts"], 0), or(local["_ts"], 0))
        let ra = num(a["resetAt"]), rb = num(b["resetAt"])
        if ra > rb { b = sinceReset(b, at: ra, ids: a["resetIds"]); aIsNewer = true }
        else if rb > ra { a = sinceReset(a, at: rb, ids: b["resetIds"]); aIsNewer = false }
        let resetAt = max(ra, rb)
        var resetIds: JSONValue?
        if ra == rb {
            if truthy(local["resetIds"]) || truthy(server["resetIds"]) { resetIds = .object(mergeResetIds(local["resetIds"], server["resetIds"])) }
        } else {
            resetIds = (ra > rb ? local : server)["resetIds"]
            if !truthy(resetIds) { resetIds = nil }
        }

        // Weights of one copy are brought into the other's unit first: the unit chosen last leads.
        var leadIsA: Bool?
        // Whether a unit switch rewrote one copy's per-side rows (see `textDiffers`).
        var rewritten = false
        if unit(a) != unit(b) {
            let lead = unitStamp(a) == unitStamp(b) ? aIsNewer : unitStamp(a) > unitStamp(b)
            leadIsA = lead
            rewritten = (lead ? a : b)["unitSet"]?.object?["convert"] != .bool(false)
            if lead { b = inUnit(of: a, b) } else { a = inUnit(of: b, a) }
        }
        let n = aIsNewer ? a : b, o = aIsNewer ? b : a
        var out = n
        let unitBy = (leadIsA ?? (unitStamp(a) >= unitStamp(b))) ? a : b
        if truthy(unitBy["unitSet"]) { out["unitSet"] = unitBy["unitSet"] }

        // Exercises whose kept working load has to be read again, in the order met, each with the
        // copies whose stored value still counts.
        var edited = EditedExercises()
        var workouts = mergeWorkouts(n, o, rewritten: rewritten, &edited)
        workouts = stableSorted(workouts, byDayStart)
        out["workouts"] = .array(workouts)

        let entryLists = ["routines", "customEx", "equipProfiles", "gymCards"]
        for f in entryLists where !list(n[f]).isEmpty || !list(o[f]).isEmpty {
            out[f] = .array(f == "routines" ? unionByNeighbours(list(n[f]), list(o[f])) : unionById(list(n[f]), list(o[f]), byId))
        }
        // The routines in the order chosen last.
        if out["routines"]?.arrayValue != nil, num(o["edited"]?.object?[orderKey]) > num(n["edited"]?.object?[orderKey]) {
            let mine = index(list(n["routines"]), byId)
            out["routines"] = .array(unionByNeighbours(list(o["routines"]), list(n["routines"])).map { r in
                ident(r.object?["id"]).flatMap { mine[$0] } ?? r
            })
        }
        // An entry on both sides is merged field by field.
        for f in entryLists {
            guard let entries = out[f]?.arrayValue else { continue }
            let other = index(list(o[f]), byId)
            out[f] = .array(entries.map { x in
                guard let k = ident(x.object?["id"]), let alt = other[k] else { return x }
                return mergeEntry(x, alt)
            })
        }

        out["bodyweight"] = .array(mergeDays(n["bodyweight"], o["bodyweight"], mode: dailyMode(out)))
        if !list(n["measurements"]).isEmpty || !list(o["measurements"]).isEmpty {
            out["measurements"] = .array(mergeDays(n["measurements"], o["measurements"], mode: "first"))
        }
        if !list(n["favEx"]).isEmpty || !list(o["favEx"]).isEmpty {
            out["favEx"] = .array(unique(list(n["favEx"]) + list(o["favEx"])))
        }

        // What either device removed stays removed.
        let deleted = mergeDeletions(a["deleted"], b["deleted"])
        for w in applyDeletions(&out, deleted) {
            let k = key(workoutKey(w))
            let by = [n, o].enumerated().filter { num($0.element["deleted"]?.object?["workouts"]?.object?[k]) > 0 }.map { $0.offset }
            for e in list(w.object?["entries"]) { edited.add(e.object?["id"], by) }
        }

        out["exWeights"] = .object(mergeExWeights(n["exWeights"], o["exWeights"]))
        var exWeights = out["exWeights"]?.object ?? [:]
        for item in edited.items {
            let sources = item.sources.map { [n, o][$0]["exWeights"] }
            let kept = correctedExWeight(item.id, list(out["workouts"]), sources)
            exWeights[key(item.id)] = kept
        }
        out["exWeights"] = .object(exWeights)

        for f in ["exNotes", "barWeights", "exAliases", "programmes", "modules"] where truthy(n[f]) || truthy(o[f]) {
            out[f] = .object(spread(o[f]).merging(spread(n[f])) { _, mine in mine })
        }
        // The order `exMerged` ids are met in decides how two opposite exercise merges settle.
        var mergedOrder: [String] = []
        for f in SyncStamps.stampedMaps where truthy(n[f]) || truthy(o[f]) {
            out[f] = .object(mergeStampedMap(n[f], o[f]))
            if f == "exMerged" {
                let theirs = spread(o[f].flatMap { $0.object == nil ? nil : $0 })
                let mine = spread(n[f].flatMap { $0.object == nil ? nil : $0 })
                mergedOrder = jsKeyOrder(theirs.keys.sorted() + mine.keys.filter { theirs[$0] == nil }.sorted(), sorted: false)
            }
        }

        let bumps = applyEdits(&out, n, o)
        let stamps = mergeEdits(n["edited"], o["edited"])?.merging(bumps.mapValues { .number($0) }) { _, bumped in bumped }
        out["edited"] = stamps.map(JSONValue.object)
        var undone: Object = [:]
        for k in Set((n["undone"]?.object ?? [:]).keys).union((o["undone"]?.object ?? [:]).keys) {
            let at = num(stamps?[k])
            if bumps[k] == nil, let m = undoOf(n["undone"], k, at) ?? undoOf(o["undone"], k, at) { undone[k] = .array(m) }
        }
        out["undone"] = undone.isEmpty ? nil : .object(undone)
        if let coach = out["coach"]?.object {
            let other = out["coach"] == n["coach"] ? o["coach"] : n["coach"]
            if let other = other?.object { out["coach"] = .object(mergeCoach(coach, other)) }
        }

        if let advent = mergeAdvent(n["advent"], o["advent"]) { out["advent"] = advent }
        if let challenges = mergeChallenges(n["challenges"], o["challenges"]) { out["challenges"] = challenges }

        out["deleted"] = deleted.map(JSONValue.object)
        let ta = jsNumber(or(a["_ts"], 0)), tb = jsNumber(or(b["_ts"], 0))
        out["_ts"] = .number(ta.isNaN || tb.isNaN ? .nan : max(ta, tb))
        if resetAt != 0 { out["resetAt"] = .number(resetAt) }
        out["resetIds"] = resetIds
        for k in ["_rev", "_wid", "_wids", "_unstamped", "_prior"] { out[k] = nil }
        sanitizeAccent(&out)
        settleAll(&out)
        applyExerciseMerges(&out, order: mergedOrder)
        return out.mapValues(written)
    }

    /// A number JavaScript writes as null.
    static func written(_ v: JSONValue) -> JSONValue {
        switch v {
        case .number(let n): n.isFinite ? v : .null
        case .array(let a): .array(a.map(written))
        case .object(let o): .object(o.mapValues(written))
        default: v
        }
    }

    private struct EditedExercises {
        var items: [(id: JSONValue, sources: [Int])] = []
        private var at: [String: Int] = [:]

        /// `sources`: 0 for the newer copy's `exWeights`, 1 for the older's.
        mutating func add(_ id: JSONValue?, _ sources: [Int]) {
            guard let id, id != .null, let k = HexSyncEngine.ident(id) else { return }
            let i = at[k] ?? items.count
            if i == items.count { at[k] = i; items.append((id, [])) }
            for s in sources where !items[i].sources.contains(s) { items[i].sources.append(s) }
        }
    }

    private static func mergeWorkouts(_ n: Object, _ o: Object, rewritten: Bool, _ edited: inout EditedExercises) -> [JSONValue] {
        let mine = index(list(n["workouts"]), { workoutKey($0) }), other = index(list(o["workouts"]), { workoutKey($0) })
        var out = unionById(list(n["workouts"]), list(o["workouts"]), { workoutKey($0) })
        for i in out.indices {
            let w = out[i]
            guard let k = ident(workoutKey(w)), mine[k] != nil, let alt = other[k], truthy(alt) else { continue }
            let (kept, entriesFromAlt) = mergeFields(w, alt)
            out[i] = kept
            let altLater = greater(or(alt.object?["_ts"], 0), or(w.object?["_ts"], 0))
            let (last, first, byLast, byFirst) = altLater ? (alt, w, 1, 0) : (w, alt, 0, 1)
            // `w` is the newer copy's (0), `alt` the older's (1).
            let (mineEntries, theirEntries) = (w.object?["entries"], alt.object?["entries"])
            let differ = textDiffers(mineEntries, theirEntries, rewritten: rewritten)
            if or(last.object?["_ts"], 0) != or(first.object?["_ts"], 0), differ {
                // `kept` took its entries whole from one of the two.
                let by = (entriesFromAlt ? 1 : 0) == byFirst ? byFirst : byLast
                for e in list(kept.object?["entries"]) + list(w.object?["entries"]) + list(alt.object?["entries"]) {
                    edited.add(e.object?["id"], [by])
                }
            }
        }
        // Photos added on either device are all kept.
        let mineLast = index(list(n["workouts"]), { workoutKey($0) })
        for i in out.indices {
            guard let k = ident(workoutKey(out[i])), let x = mineLast[k], let y = other[k] else { continue }
            mergeMedia(&out[i], x)
            mergeMedia(&out[i], y)
        }
        return out
    }

    /// Whether two entry lists read differently as JSON text. One of them rewritten by a unit
    /// switch orders a per-side row's keys differently even where the values match.
    private static func textDiffers(_ a: JSONValue?, _ b: JSONValue?, rewritten: Bool) -> Bool {
        if a != b { return true }
        return rewritten && list(a).contains { e in
            list(e.object?["sets"]).contains { truthy($0.object?["sides"]?.object?["L"]) && truthy($0.object?["sides"]?.object?["R"]) }
        }
    }

    private static func mergeMedia(_ kept: inout JSONValue, _ other: JSONValue) {
        guard var w = kept.object else { return }
        let theirs = list(other.object?["media"])
        if theirs.isEmpty { return }
        let hash = { (m: JSONValue) -> String? in
            guard let h = m.object?["hash"]?.stringValue, !h.isEmpty else { return nil }
            return h
        }
        let mine = list(w["media"])
        var seen = Set(mine.compactMap(hash))
        let extra = theirs.filter { m in hash(m).map { seen.insert($0).inserted } ?? false }
        if !extra.isEmpty { w["media"] = .array(mine + extra); kept = .object(w) }
    }

    // ponytail: a workout without a date (the app always writes one) makes this order
    // inconsistent, as it is in JavaScript, and the two may then arrange such rows differently.
    private static func byDayStart(_ a: JSONValue, _ b: JSONValue) -> Bool {
        let x = a.object, y = b.object
        if x?["d"] == y?["d"] { return num(x?["start"]) - num(y?["start"]) < 0 }
        return less(x?["d"], y?["d"])
    }

    private static func mergeExWeights(_ n: JSONValue?, _ o: JSONValue?) -> Object {
        let mine = spread(n), theirs = spread(o)
        var out = theirs.merging(mine) { _, m in m }
        for (k, v) in theirs {
            guard truthy(v), let m = mine[k], truthy(m) else { continue }
            if beats(.string(k), or(v.object?["w"], 0), or(m.object?["w"], 0)) { out[k] = v }
        }
        return out
    }

    /// The kept load of an exercise whose history was edited, read again from that history.
    private static func correctedExWeight(_ id: JSONValue, _ workouts: [JSONValue], _ sources: [JSONValue?]) -> JSONValue? {
        var best: JSONValue?
        func consider(_ c: JSONValue?) {
            guard let c, truthy(c), greater(c.object?["w"], .number(0)) else { return }
            if best == nil || beats(id, c.object?["w"] ?? .null, best?.object?["w"] ?? .null) { best = c }
        }
        for w in workouts {
            for e in list(w.object?["entries"]) where e.object?["id"] == id {
                var c: Object = ["w": .number(bestWeight(e.object ?? [:]))]
                c["d"] = w.object?["d"]
                consider(.object(c))
            }
        }
        for src in sources { consider(src?.object?[key(id)]) }
        return best
    }

    private static func mergeStampedMap(_ newer: JSONValue?, _ older: JSONValue?) -> Object {
        let n = newer?.object ?? [:], o = older?.object ?? [:]
        var out = o.merging(n) { _, mine in mine }
        for (k, v) in o { if let m = n[k], stamp(v) > stamp(m) { out[k] = v } }
        return out
    }

    private static func stamp(_ v: JSONValue) -> Double { num(v.object?["_ts"]) }

    // MARK: Entries, field by field

    private static let entryMeta: Set<String> = ["id", "_ts", "_f", "_u"]

    private static func undoOf(_ marks: JSONValue?, _ k: String, _ at: Double) -> [JSONValue]? {
        guard let u = marks?.object?[k]?.arrayValue, u.count == 3, at > 0, jsNumber(u[2]) == at else { return nil }
        return u
    }

    /// Which side a field comes from ("x", "y" or neither) and its time, an Undo taken into account.
    private static func undoPick(_ tx: Double, _ ux: [JSONValue]?, _ ty: Double, _ uy: [JSONValue]?) -> (side: String, at: Double) {
        if tx > ty {
            if let ux, ty > jsNumber(ux[0]), ty < jsNumber(ux[1]) { return ("y", tx + 1) }
            return ("x", tx)
        }
        if ty > tx {
            if let uy, tx > jsNumber(uy[0]), tx < jsNumber(uy[1]) { return ("x", ty + 1) }
            return ("y", ty)
        }
        if ux != nil && uy == nil { return ("x", tx) }
        if uy != nil && ux == nil { return ("y", ty) }
        return ("", tx)
    }

    private static func mergeEntry(_ a: JSONValue, _ b: JSONValue) -> JSONValue { mergeFields(a, b).entry }

    /// `mergeEntry`, also telling whether the `entries` field is `b`'s.
    private static func mergeFields(_ a: JSONValue, _ b: JSONValue) -> (entry: JSONValue, entriesFromB: Bool) {
        guard let ao = a.object, let bo = b.object else { return (a, false) }
        let bIsNewer = num(bo["_ts"]) > num(ao["_ts"])
        let (n, o) = bIsNewer ? (bo, ao) : (ao, bo)
        var entriesFromB = bIsNewer
        var out = n
        var f = o["_f"]?.object ?? [:]
        for (k, v) in n["_f"]?.object ?? [:] where !(num(f[k]) > num(v)) { f[k] = v }
        var u: Object = [:]
        var bumped = 0.0
        for k in Set(n.keys).union(o.keys).union(f.keys) where !entryMeta.contains(k) {
            let tn = num(n["_f"]?.object?[k]), to = num(o["_f"]?.object?[k])
            let (side, at) = undoPick(tn, undoOf(n["_u"], k, tn), to, undoOf(o["_u"], k, to))
            if side == "y" { out[k] = o[k] }
            if side == "y" && k == "entries" { entriesFromB = !bIsNewer }
            if at > max(tn, to) { f[k] = .number(at); bumped = max(bumped, at) }
            let kept = side == "y" ? undoOf(o["_u"], k, at) : side == "x" ? undoOf(n["_u"], k, at) : undoOf(n["_u"], k, at) ?? undoOf(o["_u"], k, at)
            if let kept { u[k] = .array(kept) }
        }
        out["_f"] = f.isEmpty ? nil : .object(f)
        out["_u"] = u.isEmpty ? nil : .object(u)
        let ts = max(num(ao["_ts"]), num(bo["_ts"]), bumped)
        if ts != 0 { out["_ts"] = .number(ts) }
        return (.object(out), entriesFromB)
    }

    // MARK: Resets

    private static func dayTimeKey(_ x: JSONValue) -> JSONValue {
        let t = x.object?["t"]
        return .string("\(template(x.object?["d"]))|\(t == nil || t == .null ? "" : key(t!))")
    }

    private static let resetLists: [(String, @Sendable (JSONValue) -> JSONValue?)] = [
        ("workouts", { workoutKey($0) }), ("routines", { byId($0) }), ("customEx", { byId($0) }), ("bodyweight", { dayTimeKey($0) }),
        ("measurements", { dayTimeKey($0) }), ("gymCards", { byId($0) }), ("equipProfiles", { byId($0) }), ("favEx", { $0 }),
    ]
    private static let resetMaps = ["exNotes", "barWeights", "exAliases", "programmes"] + SyncStamps.stampedMaps
    private static let resetIdMax = 20000

    private static func mergeResetIds(_ a: JSONValue?, _ b: JSONValue?) -> Object {
        var out: Object = [:]
        for f in resetLists.map(\.0) + resetMaps {
            let xs = unique(list(a?.object?[f]) + list(b?.object?[f])).filter { $0 != .null }.map { JSONValue.string(key($0)) }
            if !xs.isEmpty { out[f] = .array(Array(xs.suffix(resetIdMax))) }
        }
        return out
    }

    private static func workoutTime(_ w: JSONValue) -> Double {
        let o = w.object
        for k in ["_ts", "end", "start"] where num(o?[k]) != 0 { return num(o?[k]) }
        return 0
    }

    /// The copy as it stands after a reset made elsewhere: what the reset named (or, without
    /// names, what is older than it) is gone.
    private static func sinceReset(_ s: Object, at: Double, ids: JSONValue?) -> Object {
        var out = s
        if let ids, truthy(ids), ids.object != nil || ids.arrayValue != nil {
            for (f, keyOf) in resetLists {
                let gone = Set(list(ids.object?[f]).map(key))
                guard let entries = s[f]?.arrayValue else { continue }
                out[f] = .array(entries.filter { x in
                    x == .null || !gone.contains(keyOf(x).map(key) ?? "undefined")
                })
            }
            for f in resetMaps {
                let gone = Set(list(ids.object?[f]).map(key))
                guard let map = s[f]?.object else { continue }
                out[f] = .object(map.filter { !gone.contains($0.key) })
            }
        } else {
            let after = { (v: Double) in v > at }
            out["workouts"] = .array(list(s["workouts"]).filter { truthy($0) && after(workoutTime($0)) })
            for f in ["routines", "customEx"] { out[f] = .array(list(s[f]).filter { truthy($0) && after(num($0.object?["_ts"])) }) }
            for f in ["bodyweight", "measurements"] { out[f] = .array(list(s[f]).filter { truthy($0) && after(num($0.object?["t"])) }) }
            for f in ["equipProfiles", "gymCards", "favEx"] { out[f] = .array([]) }
            for f in ["exNotes", "exAliases", "programmes", "barWeights"] { out[f] = .object([:]) }
            for f in SyncStamps.stampedMaps { out[f] = .object((s[f]?.object ?? [:]).filter { after(stamp($0.value)) }) }
        }
        var ex: Object = [:]
        for w in list(out["workouts"]) {
            for e in list(w.object?["entries"]) {
                guard let id = e.object?["id"], id != .null else { continue }
                let weight = bestWeight(e.object ?? [:])
                if weight > 0, ex[key(id)] == nil || beats(id, .number(weight), ex[key(id)]?.object?["w"] ?? .null) {
                    var kept: Object = ["w": .number(weight)]
                    kept["d"] = w.object?["d"]
                    ex[key(id)] = .object(kept)
                }
            }
        }
        out["exWeights"] = .object(ex)
        if var coach = out["coach"]?.object {
            for f in ["chat", "log", "snapshots"] {
                if let lines = coach[f]?.arrayValue { coach[f] = .array(lines.filter { num($0.object?["at"]) > at }) }
            }
            out["coach"] = .object(coach)
        }
        for k in ["edited", "undone", "unitSet"] { out[k] = nil }
        return out
    }

    // MARK: Removals

    private static let deletionLists: [(String, @Sendable (JSONValue) -> JSONValue?, @Sendable (JSONValue) -> Double)] = [
        ("workouts", { workoutKey($0) }, { workoutTime($0) }),
        ("routines", { byId($0) }, { num($0.object?["_ts"]) }),
        ("customEx", { byId($0) }, { num($0.object?["_ts"]) }),
        ("bodyweight", { $0.object?["d"] }, { num($0.object?["t"]) }),
        ("measurements", { $0.object?["d"] }, { num($0.object?["t"]) }),
        ("gymCards", { byId($0) }, { num($0.object?["_ts"]) }),
        ("equipProfiles", { byId($0) }, { num($0.object?["_ts"]) }),
        ("favEx", { $0 }, { _ in 0 }),
    ]
    private static let deletedMax = 5000

    /// Keeps the newest `deletedMax` removal records.
    private static func capStamps(_ m: Object, added: Set<String>) -> Object {
        guard m.count > deletedMax else { return m }
        let inserted = m.keys.filter { !added.contains($0) }.sorted() + added.sorted()
        let keys = stableSorted(jsKeyOrder(inserted, sorted: false)) { abs(jsNumber(m[$0])) < abs(jsNumber(m[$1])) }
        var out = m
        for k in keys.prefix(m.count - deletedMax) { out[k] = nil }
        return out
    }

    private static func mergeDeletions(_ a: JSONValue?, _ b: JSONValue?) -> Object? {
        var out: Object = [:]
        for (f, _, _) in deletionLists {
            var m = a?.object?[f]?.object ?? [:]
            var added: Set<String> = []
            for (k, v) in b?.object?[f]?.object ?? [:] {
                guard let current = m[k] else { m[k] = v; added.insert(k); continue }
                let x = num(v), y = num(current)
                if abs(x) > abs(y) || (abs(x) == abs(y) && x < y) { m[k] = v }
            }
            if !m.isEmpty { out[f] = .object(capStamps(m, added: added)) }
        }
        return out.isEmpty ? nil : out
    }

    /// Removes what was removed after its last edit; returns the workouts that went.
    private static func applyDeletions(_ s: inout Object, _ deleted: Object?) -> [JSONValue] {
        var gone: [JSONValue] = []
        guard let deleted else { return gone }
        for (f, keyOf, time) in deletionLists {
            guard let m = deleted[f]?.object, let entries = s[f]?.arrayValue else { continue }
            s[f] = .array(entries.filter { x in
                if x == .null { return true }
                let at = num(m[keyOf(x).map(key) ?? "undefined"])
                let drop = at > 0 && at >= time(x)
                if drop && f == "workouts" { gone.append(x) }
                return !drop
            })
        }
        return gone
    }

    // MARK: Settings and plan days

    private static let ownMerge: Set<String> = [
        "_ts", "_rev", "_wid", "_wids", "_unstamped", "_prior", "active", "unit", "unitSet", "resetAt", "resetIds", "deleted", "edited", "undone", "routineOrder",
        "workouts", "routines", "customEx", "equipProfiles", "gymCards", "bodyweight", "measurements", "favEx",
        "exWeights", "balanceOverrides", "loadKind", "plates", "dbLoad", "dumbbells", "stackWeights", "exUnit", "dayNotes", "dayPhotos", "exMerged",
    ]
    private static let perKey: Set<String> = ["week", "dayPlan", "exNotes", "barWeights", "exAliases", "programmes", "modules"]
    private static let orderKey = "routineOrder"

    private static func mergeEdits(_ a: JSONValue?, _ b: JSONValue?) -> Object? {
        var out = a?.object ?? [:]
        for (k, v) in b?.object ?? [:] where !(num(out[k]) >= num(v)) { out[k] = v }
        return out.isEmpty ? nil : out
    }

    /// A setting (or one entry of a per-key map) is taken from the side that changed it last.
    private static func applyEdits(_ out: inout Object, _ n: Object, _ o: Object) -> [String: Double] {
        let en = n["edited"]?.object ?? [:], eo = o["edited"]?.object ?? [:]
        var bumps: [String: Double] = [:]
        for k in Set(en.keys).union(eo.keys).sorted() {
            let tn = num(en[k]), to = num(eo[k])
            let un = undoOf(n["undone"], k, tn), uo = undoOf(o["undone"], k, to)
            if tn == to && (un == nil) == (uo == nil) { continue }
            let (side, at) = undoPick(tn, un, to, uo)
            if at > max(tn, to) { bumps[k] = at }
            let src = side == "y" ? o : n
            guard let dot = k.firstIndex(of: ".") else {
                if !ownMerge.contains(k) && !perKey.contains(k) { out[k] = src[k] }
                continue
            }
            let f = String(k[..<dot]), s = String(k[k.index(after: dot)...])
            guard perKey.contains(f) else { continue }
            var into = out[f]?.object ?? [:]
            into[s] = src[f]?.object?[s]
            out[f] = .object(into)
        }
        return bumps
    }

    // MARK: Change count

    private static let countedLists: [(String, @Sendable (JSONValue) -> JSONValue?)] = [
        ("workouts", { workoutKey($0) }), ("bodyweight", { $0.object?["d"] }),
        ("routines", { byId($0) }), ("customEx", { byId($0) }),
    ]

    /// How many workouts, weigh-ins, routines and custom exercises `s` added, changed or removed
    /// compared with `since`, plus one when anything else changed. The JavaScript compares hashes
    /// of the JSON text; comparing the values is the same count.
    static func changes(_ s: Object, since: Object) -> Int {
        var skip: Set<String> = ["_ts", "_rev", "active", "deleted", "edited"]
        for (f, _) in countedLists { skip.insert(f) }
        var n = s.filter { !skip.contains($0.key) } != since.filter { !skip.contains($0.key) } ? 1 : 0
        for (f, keyOf) in countedLists {
            let entries = { (doc: Object) -> [String: JSONValue] in
                var out: [String: JSONValue] = [:]
                for x in list(doc[f]) {
                    if let id = keyOf(x), id != .null { out[key(id)] = x }
                }
                return out
            }
            let a = entries(s), b = entries(since)
            n += a.filter { b[$0.key] != $0.value }.count + b.keys.filter { a[$0] == nil }.count
        }
        return n
    }
}
