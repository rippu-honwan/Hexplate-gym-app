import Foundation

/// What `HexSyncEngine.merge` calls into, ported from the web client's library: how JavaScript
/// reads a value, set and entry rules (history.js, workout-model.js, exercises.js), unit switches
/// (units.js, bar.js), days with several weigh-ins (weigh-ins.js), the coach history, calendar and
/// challenges, and merged exercises (exercise-merge.js, muscles.js).
extension HexSyncEngine {

    // MARK: JavaScript values

    static func list(_ v: JSONValue?) -> [JSONValue] { v?.arrayValue ?? [] }
    static func truthy(_ v: JSONValue?) -> Bool { Session.truthy(v) }
    /// `v || fallback`.
    static func or(_ v: JSONValue?, _ fallback: Double) -> JSONValue { truthy(v) ? v! : .number(fallback) }
    /// `Number(v) || 0`, an infinity written as text included (unlike a stamp's `JSONValue.num`).
    static func num(_ v: JSONValue?) -> Double {
        let n = jsNumber(v)
        return n.isNaN ? 0 : n
    }
    /// `Number(v)`, NaN included.
    static func jsNumber(_ v: JSONValue?) -> Double {
        switch v {
        case nil: .nan
        case .null?: 0
        case .bool(let b)?: b ? 1 : 0
        case .number(let n)?: n
        case .string(let s)?: JSONValue.number(from: s) ?? .nan
        case .array(let a)?: a.isEmpty ? 0 : .nan
        case .object?: .nan
        }
    }
    /// `a < b`: two strings compare as text, anything else as numbers.
    static func less(_ a: JSONValue?, _ b: JSONValue?) -> Bool {
        if case .string(let x)? = a, case .string(let y)? = b { return x.utf16.lexicographicallyPrecedes(y.utf16) }
        return jsNumber(a) < jsNumber(b)
    }
    static func greater(_ a: JSONValue?, _ b: JSONValue?) -> Bool { less(b, a) }
    static func jsRound(_ v: Double) -> Double { Session.jsRound(v) }
    /// `String(v)`.
    static func key(_ v: JSONValue) -> String { SyncStamps.key(v) }
    /// `${v}` of a field that may be missing.
    static func template(_ v: JSONValue?) -> String { v.map(key) ?? "undefined" }
    /// What a JavaScript Set or Map tells apart: 7 and "7" differ; objects are never the same.
    static func ident(_ v: JSONValue?) -> String? {
        switch v {
        case .string(let s)?: "s" + s
        case .number(let n)?: "n" + Format.plain(n)
        case .bool(let b)?: b ? "true" : "false"
        default: nil
        }
    }
    static func byId(_ x: JSONValue) -> JSONValue? { x.object?["id"] }
    static func workoutKey(_ w: JSONValue) -> JSONValue {
        if let id = w.object?["id"], id != .null { return id }
        return .string("\(template(w.object?["d"]))|\(template(w.object?["start"]))")
    }
    /// `{ ...v }`.
    static func spread(_ v: JSONValue?) -> Object {
        switch v {
        case .object(let o)?: o
        case .array(let a)?: Dictionary(uniqueKeysWithValues: a.enumerated().map { (String($0.offset), $0.element) })
        case .string(let s)?: Dictionary(uniqueKeysWithValues: s.enumerated().map { (String($0.offset), JSONValue.string(String($0.element))) })
        default: [:]
        }
    }
    static func unique(_ values: [JSONValue]) -> [JSONValue] {
        var seen: Set<String> = []
        var nulls = false
        return values.filter { v in
            if v == .null { defer { nulls = true }; return !nulls }
            return ident(v).map { seen.insert($0).inserted } ?? true
        }
    }
    /// The last entry of each key.
    static func index(_ values: [JSONValue], _ keyOf: (JSONValue) -> JSONValue?) -> [String: JSONValue] {
        var out: [String: JSONValue] = [:]
        for x in values {
            if let k = ident(keyOf(x)) { out[k] = x }
        }
        return out
    }
    /// A key listed once, the newer side's first; entries without one are all kept.
    static func unionById(_ newer: [JSONValue], _ older: [JSONValue], _ keyOf: (JSONValue) -> JSONValue?) -> [JSONValue] {
        var seen: Set<String> = []
        return (newer + older).filter { x in
            guard let k = ident(keyOf(x)) else { return true }
            return seen.insert(k).inserted
        }
    }
    /// The same, an entry only the older side has placed after its neighbour there.
    static func unionByNeighbours(_ newer: [JSONValue], _ older: [JSONValue]) -> [JSONValue] {
        let keyOf = { (x: JSONValue) in ident(x.object?["id"]) }
        var out = unionById(newer, [], byId)
        var at = Set(out.compactMap(keyOf))
        var keyless: [JSONValue] = []
        var previous: String?
        for x in older {
            guard let k = keyOf(x) else { keyless.append(x); continue }
            if !at.contains(k) {
                let i = previous.flatMap { p in out.firstIndex { keyOf($0) == p } } ?? -1
                out.insert(x, at: i + 1)
                at.insert(k)
            }
            previous = k
        }
        return out + keyless
    }
    static func stableSorted<T>(_ values: [T], _ before: (T, T) -> Bool) -> [T] {
        values.enumerated().sorted { a, b in
            if before(a.element, b.element) { return true }
            if before(b.element, a.element) { return false }
            return a.offset < b.offset
        }.map(\.element)
    }
    /// A JavaScript object's key order: array indexes first by value, then as inserted (here as
    /// given, or sorted, which is how the documents arrive).
    static func jsKeyOrder(_ keys: [String], sorted: Bool = true) -> [String] {
        var indexes: [(UInt32, String)] = [], rest: [String] = []
        for k in keys {
            if let n = UInt32(k), String(n) == k, n < .max { indexes.append((n, k)) } else { rest.append(k) }
        }
        return indexes.sorted { $0.0 < $1.0 }.map(\.1) + (sorted ? rest.sorted() : rest)
    }

    // MARK: Sets and entries

    private static var catalog: ExerciseCatalog { .builtIn }

    private static func isSide(_ s: JSONValue?) -> Bool {
        let sides = s?.object?["sides"]?.object
        return truthy(sides?["L"]) && truthy(sides?["R"])
    }
    // Their own readers, not the app's `Recovery` and `SessionCopy` ones: a merge has to trim
    // what the web client trims (workout-model.js), or two clients disagree on the same row.
    private static func token(_ v: JSONValue?) -> String {
        v?.stringValue?.trimmingCharacters(in: JSONValue.jsBlanks).lowercased() ?? ""
    }
    private static func isWarmup(_ s: JSONValue) -> Bool {
        if let p = s.object?["phase"], p != .null, p != .string("") { return ["warmup", "warm-up", "warm_up"].contains(token(p)) }
        return s.object?["warmup"] == .bool(true)
    }
    private static func explicitMode(_ o: Object) -> String? {
        let m = token(o["mode"])
        if ["reps", "time", "cardio"].contains(m) { return m }
        switch token(o["unit"]) {
        case "rep", "reps", "repetition", "repetitions": return "reps"
        case "sec", "secs", "second", "seconds": return "time"
        case "min", "mins", "minute", "minutes": return "cardio"
        default: return nil
        }
    }
    private static func inferredMode(_ o: Object) -> String? {
        if let m = explicitMode(o) { return m }
        let has = { (keys: [String]) in keys.contains { o[$0] != nil && o[$0] != .null } }
        let named = truthy(o["mode"]) ? key(o["mode"]!) : ""
        if named.trimmingCharacters(in: JSONValue.jsBlanks).lowercased() == "amrap" { return "reps" }
        if has(["min", "speed"]) { return "cardio" }
        if has(["sec", "seconds", "durationSec"]) { return "time" }
        return has(["r", "reps", "actualReps"]) ? "reps" : nil
    }
    private static func mode(_ row: JSONValue?, _ target: JSONValue?) -> String {
        explicitMode(row?.object ?? [:]) ?? inferredMode(target?.object ?? [:]) ?? inferredMode(row?.object ?? [:]) ?? "reps"
    }
    private static func hasCompletedWork(_ s: JSONValue) -> Bool {
        let done = { (v: JSONValue?) in v?.object?["done"] == .bool(true) }
        if isSide(s) { return done(s.object?["sides"]?.object?["L"]) || done(s.object?["sides"]?.object?["R"]) }
        return done(s)
    }
    private static func completedVolume(_ s: JSONValue?) -> Double {
        if isSide(s) {
            let sides = s?.object?["sides"]?.object
            return completedVolume(sides?["L"]) + completedVolume(sides?["R"])
        }
        guard let o = s?.object, truthy(o["done"]) else { return 0 }
        var v = num(o["w"]) * num(o["r"])
        if o["type"] == .string("dropset") {
            for d in list(o["drops"]) { v += num(d.object?["w"]) * num(d.object?["r"]) }
        }
        return v
    }
    private static func volume(_ entries: [JSONValue]) -> Double {
        var v = 0.0
        for e in entries {
            let target = e.object?["target"]?.object
            let load = target?["dbLoad"]?.object?["mode"] ?? target?["dbLoad"]
            var factor = 1.0
            // A weight logged per bell counts both bells.
            if load == .string("each") {
                let ex = e.object?["id"].flatMap { catalog[key($0)] }
                factor = truthy(target?["side"]) || ex?.isOneArm == true ? 1 : 2
            }
            for s in list(e.object?["sets"]) where !isWarmup(s) { v += completedVolume(s) * factor }
        }
        return v
    }

    private static func isAssisted(id: JSONValue?) -> Bool {
        id?.stringValue.flatMap { catalog[$0] }?.isAssisted ?? false
    }
    private static func isAssisted(entry: Object) -> Bool {
        let id = entry["id"]
        let subject: Object = truthy(id) ? ["id": id!] : entry
        if case .bool(let b)? = subject["assisted"] { return b }
        if case .bool(let b)? = subject["target"]?.object?["assisted"] { return b }
        if truthy(subject["id"]), let known = catalog[key(subject["id"]!)] { return known.isAssisted }
        return subject["eq"] == .string("leverage machine") && template(subject["n"]).matches(#"\bassist(ed)?\b"#)
    }
    /// Whether load `w` is better than `previous`: more weight, or less on an assistance machine.
    static func beats(_ id: JSONValue, _ w: JSONValue, _ previous: JSONValue) -> Bool {
        guard greater(w, .number(0)) else { return false }
        let p = jsNumber(previous), zero = JSONValue.number(0)
        let nothing = p.isNaN ? false : !greater(previous, zero)
        return nothing || (isAssisted(id: id) ? less(w, previous) : greater(w, previous))
    }

    /// The best load of an entry's completed work sets (history.js bestWeightForEntry).
    static func bestWeight(_ entry: Object) -> Double {
        let target = truthy(entry["target"]) ? entry["target"]! : .object(entry)
        let sets = list(entry["sets"])
        let work = sets.filter { !isWarmup($0) }
        let reps = work.filter { mode($0, target) == "reps" && hasCompletedWork($0) }
        let rows = reps.isEmpty ? work.filter(hasCompletedWork) : reps
        let assisted = isAssisted(entry: entry)
        var best = 0.0
        var usable = false
        for set in rows {
            let sides = set.object?["sides"]?.object
            let done = isSide(set) ? [sides?["L"], sides?["R"]].compactMap { $0 }.filter { $0.object?["done"] == .bool(true) } : [set]
            for s in done {
                let w = jsNumber(s.object?["w"])
                if !w.isFinite || (assisted && !(w > 0)) { continue }
                best = usable ? (isAssisted(id: entry["id"]) ? min(best, w) : max(best, w)) : w
                usable = true
            }
        }
        if usable { return best }
        // Old records without a usable row kept the load in `topW`.
        let top = jsNumber(entry["topW"])
        if mode(nil, target) == "reps", !work.contains(where: { mode($0, target) != "reps" }), !sets.contains(where: isWarmup),
           top.isFinite, best <= 0 || (assisted ? top > 0 && top < best : top > best) {
            best = top
        }
        return best
    }

    private static func sideType(_ side: Object) -> JSONValue? {
        side["type"] == .string("dropset") || side["type"] == .string("restpause") ? side["type"] : nil
    }
    /// A per-side row's own `w`, `r` and `done`, read from its sides (syncSideAggregate).
    private static func syncSides(_ row: Object) -> Object {
        func side(_ v: JSONValue?) -> Object {
            let o = v?.object ?? [:]
            var out: Object = ["w": .number(num(o["w"])), "r": .number(num(o["r"])), "done": .bool(o["done"] == .bool(true))]
            for k in ["rir", "rpe"] where o[k] != nil && o[k] != .null { out[k] = o[k] }
            if o["weightOrigin"] == .string("manual") { out["weightOrigin"] = o["weightOrigin"] }
            out["type"] = sideType(o)
            for k in ["drops", "clusters"] where o[k]?.arrayValue != nil { out[k] = o[k] }
            return out
        }
        let L = side(row["sides"]?.object?["L"]), R = side(row["sides"]?.object?["R"])
        var out = row
        out["sides"] = .object(["L": .object(L), "R": .object(R)])
        out["r"] = .number(num(L["r"]) + num(R["r"]))
        out["w"] = .number(max(num(L["w"]), num(R["w"])))
        out["done"] = .bool(L["done"] == .bool(true) && R["done"] == .bool(true))
        for k in ["rir", "rpe", "drops", "clusters", "type"] { out[k] = nil }
        let rated = { (k: String) -> [Double] in
            let ratings: [JSONValue] = [L, R].compactMap { $0[k] }
            return ratings.map(jsNumber)
        }
        let rir = rated("rir"), rpe = rated("rpe")
        let finite = { (v: [Double], pick: Double?) -> JSONValue in .number(v.contains { !$0.isFinite } ? .nan : pick ?? 0) }
        if !rir.isEmpty { out["rir"] = finite(rir, rir.min()) } else if !rpe.isEmpty { out["rpe"] = finite(rpe, rpe.max()) }
        out["type"] = sideType(L) ?? sideType(R)
        return out
    }

    // MARK: Units

    private static let lbPerKg = 2.2046226218, lbToKg = 0.45359237
    private static let stepPairs: [(kg: Double, lb: Double)] = [(0.5, 1), (1, 2), (1.25, 2.5), (2.5, 5), (5, 10), (10, 20)]
    private typealias Convert = (JSONValue?) -> JSONValue?

    static func unit(_ s: Object) -> String { s["unit"] == .string("lb") ? "lb" : "kg" }
    static func unitStamp(_ s: Object) -> Double { num(s["unitSet"]?.object?["at"]) }

    private static func finiteInput(_ v: JSONValue?) -> Double? {
        if v == nil || v == .null || v == .string("") { return nil }
        let n = jsNumber(v)
        return n.isFinite ? n : nil
    }
    /// A logged weight, on the grid a gym's plates allow.
    private static func grid(_ v: JSONValue?, to: String) -> JSONValue? {
        guard let n = finiteInput(v) else { return v }
        return .number(to == "lb" ? jsRound(n * lbPerKg * 2) / 2 : jsRound(n / lbPerKg * 4) / 4)
    }
    private static func exact(_ v: JSONValue?, to: String, places: Int) -> JSONValue? {
        guard let n = finiteInput(v) else { return v }
        let p = places == 3 ? 1000.0 : 10000.0
        return .number(jsRound((to == "lb" ? n / lbToKg : n * lbToKg) * p) / p)
    }
    private static func step(_ v: JSONValue?, to: String) -> JSONValue? {
        let n = jsNumber(v)
        guard n > 0 else { return v }
        if let pair = stepPairs.first(where: { abs((to == "lb" ? $0.kg : $0.lb) - n) < 1e-6 }) { return .number(to == "lb" ? pair.lb : pair.kg) }
        return exact(.number(n), to: to, places: 4)
    }
    private static func bodyWeight(_ v: JSONValue?, to: String) -> JSONValue? {
        guard let n = finiteInput(v) else { return v }
        return .number(jsRound((to == "lb" ? n * lbPerKg : n / lbPerKg) * 10) / 10)
    }
    /// `f` over an object's value, anything else kept.
    private static func mapObject(_ v: JSONValue, _ f: (inout Object) -> Void) -> JSONValue {
        guard var o = v.object else { return v }
        f(&o)
        return .object(o)
    }
    private static func mapSet(_ set: JSONValue, _ c: Convert) -> JSONValue {
        guard var o = set.object else { return set }
        if isSide(set) {
            var sides = o["sides"]?.object ?? [:]
            for k in ["L", "R"] { sides[k] = sides[k].map { mapSet($0, c) } }
            o["sides"] = .object(sides)
            return .object(syncSides(o))
        }
        if let w = o["w"], w != .null { o["w"] = c(w) }
        if let drops = o["drops"]?.arrayValue {
            o["drops"] = .array(drops.map { d in
                var out = spread(d)
                out["w"] = c(out["w"])
                return .object(out)
            })
        }
        return .object(o)
    }
    private static func mapTarget(_ cfg: JSONValue, _ c: Convert, _ inc: Convert) -> JSONValue {
        mapObject(cfg) { o in
            if let w = o["weight"], w != .null { o["weight"] = c(w) }
            let mode = o["mode"]
            if greater(o["inc"], .number(0)), mode == nil || mode == .null || mode == .string("reps") { o["inc"] = inc(o["inc"]) }
            if greater(o["backoffStep"], .number(0)) { o["backoffStep"] = inc(o["backoffStep"]) }
            if let warmup = o["warmup"]?.arrayValue {
                o["warmup"] = .array(warmup.map { row in
                    mapObject(row) { r in if let w = r["weight"], w != .null { r["weight"] = c(w) } }
                })
            }
            if let pyramid = o["pyramidWeight"]?.arrayValue {
                o["pyramidWeight"] = .array(pyramid.map { w in greater(w, .number(0)) ? c(w) ?? .null : w })
            }
        }
    }
    private static func mapEntry(_ e: JSONValue, _ c: Convert, _ inc: Convert) -> JSONValue {
        mapObject(e) { o in
            if let top = o["topW"], top != .null { o["topW"] = c(top) }
            for k in ["target", "planned"] where truthy(o[k]) { o[k] = mapTarget(o[k]!, c, inc) }
            if let sets = o["sets"]?.arrayValue { o["sets"] = .array(sets.map { mapSet($0, c) }) }
        }
    }
    /// The weight of an empty bar: your own for its type, else the usual one. nil: not a bar.
    private static func barWeight(_ eq: String, unit: String, own: JSONValue?) -> Double? {
        guard let bar = Session.barEquipment[eq] else { return nil }
        if let v = own?.object?[unit]?.object?[eq]?.numberValue, v.isFinite, v > 0 { return v }
        return unit == "lb" ? bar.lb : bar.kg
    }

    private static func converted(_ s: Object, to: String) -> Object {
        let from = unit(s)
        if from == to { return s }
        let pin = { (id: JSONValue?) -> String? in
            let v = s["exUnit"]?.object?[template(id)]
            let u = v?.object != nil ? v?.object?["unit"] : v
            return u == .string("kg") || u == .string("lb") ? u?.stringValue : nil
        }
        let convert = { (id: JSONValue?) -> Convert in
            if let p = pin(id) { return { exact($0, to: to, places: p == to ? 3 : 4) } }
            return { grid($0, to: to) }
        }
        let increment = { (id: JSONValue?) -> Convert in
            if pin(id) != nil { return { step($0, to: to) } }
            return { grid($0, to: to) }
        }
        let body = { (v: JSONValue?) in bodyWeight(v, to: to) }
        let session = { (w: JSONValue) -> JSONValue in
            mapObject(w) { o in
                let entries = list(o["entries"]).map { e in mapEntry(e, convert(e.object?["id"]), increment(e.object?["id"])) }
                o["entries"] = .array(entries)
                if let bw = o["bw"], bw != .null { o["bw"] = body(bw) }
                if let vol = o["vol"]?.numberValue, vol.isFinite {
                    o["vol"] = .number(volume(entries.filter { $0.object?["sets"]?.arrayValue != nil }))
                }
            }
        }
        var out = s
        out["unit"] = .string(to)
        if let days = s["bodyweight"]?.arrayValue {
            out["bodyweight"] = .array(days.map { day in
                mapObject(day) { b in
                    b["w"] = body(b["w"])
                    if let ins = b["ins"]?.arrayValue {
                        b["ins"] = .array(ins.map { r in mapObject(r) { o in if let w = o["w"], w != .null { o["w"] = body(w) } } })
                    }
                }
            })
        }
        if let target = s["targetW"], target != .null { out["targetW"] = body(target) }
        if var goal = s["rateGoal"]?.object, goal["by"] == .string("w") {
            for k in ["lo", "hi"] {
                let n = jsNumber(or(goal[k], 0))
                let v = jsRound((to == "lb" ? n * lbPerKg : n / lbPerKg) * 100) / 100
                goal[k] = .number(v)
            }
            out["rateGoal"] = .object(goal)
        }
        if truthy(s["exWeights"]) {
            var weights: Object = [:]
            for (k, v) in spread(s["exWeights"]) {
                let c = convert(.string(k))
                if v.object != nil || v.arrayValue != nil {
                    var o = spread(v)
                    o["w"] = c(o["w"])
                    weights[k] = .object(o)
                } else {
                    weights[k] = c(v)
                }
            }
            out["exWeights"] = .object(weights)
        }
        if truthy(s["barWeights"]) {
            var bars: Object = [:]
            for (id, v) in spread(s["barWeights"]) {
                guard let w = v.numberValue, w.isFinite, w >= 0 else { continue }
                if w == 0 { bars[id] = .number(0); continue }
                let eq = catalog[id]?.equipment ?? ""
                let usual = Session.barEquipment[eq].map { from == "lb" ? $0.lb : $0.kg }
                let c = w == usual ? barWeight(eq, unit: to, own: nil).map(JSONValue.number) : convert(.string(id))(v)
                if let own = barWeight(eq, unit: to, own: s["barDefaults"]), c == .number(own) { continue }
                bars[id] = c
            }
            out["barWeights"] = .object(bars)
        }
        if let routines = s["routines"]?.arrayValue {
            out["routines"] = .array(routines.map { r in
                mapObject(r) { o in
                    o["ex"] = .array(list(o["ex"]).map { cfg in mapTarget(cfg, convert(cfg.object?["id"]), increment(cfg.object?["id"])) })
                }
            })
        }
        if let workouts = s["workouts"]?.arrayValue { out["workouts"] = .array(workouts.map(session)) }
        if truthy(s["active"]) { out["active"] = session(s["active"]!) }
        return out
    }

    /// `follow` with its weights in `lead`'s unit; only relabelled when the switch said so.
    static func inUnit(of lead: Object, _ follow: Object) -> Object {
        let to = unit(lead)
        if unit(follow) == to { return follow }
        var out = follow
        if lead["unitSet"]?.object?["convert"] == .bool(false) {
            out["unit"] = .string(to)
            return out
        }
        out["unit"] = .string(unit(follow))
        return converted(out, to: to)
    }

    // MARK: Weigh-ins

    static func dailyMode(_ s: Object) -> String {
        let mode = s["bwDaily"]?.stringValue ?? ""
        return ["first", "avg", "last"].contains(mode) ? mode : "first"
    }
    private static func clock(_ ms: Double) -> (day: String, time: String)? {
        guard ms.isFinite, abs(ms) <= 8.64e15 else { return nil }
        let c = Calendar(identifier: .gregorian).dateComponents([.year, .month, .day, .hour, .minute], from: Date(timeIntervalSince1970: ms / 1000))
        let two = { (n: Int?) in String(format: "%02d", n ?? 0) }
        return ("\(c.year ?? 0)-\(two(c.month))-\(two(c.day))", "\(two(c.hour)):\(two(c.minute))")
    }
    private static func cleanTime(_ v: JSONValue?) -> JSONValue {
        let text = (v == nil || v == .null ? "" : key(v!)).trimmingCharacters(in: JSONValue.jsBlanks)
        guard let m = text.prefixMatch(of: /([0-9]{1,2}):([0-9]{2})/), let h = Int(m.1), let min = Int(m.2), h <= 23, min <= 59 else { return .null }
        return .string(String(format: "%02d:", h) + String(m.2))
    }
    private static func readingBefore(_ a: JSONValue, _ b: JSONValue) -> Bool {
        let x = a.object?["at"]?.stringValue ?? "", y = b.object?["at"]?.stringValue ?? ""
        if x != y { return x.utf16.lexicographicallyPrecedes(y.utf16) }
        return num(a.object?["t"]) - num(b.object?["t"]) < 0
    }
    private static func cleanReading(_ r: JSONValue) -> JSONValue? {
        guard var o = r.object, let id = o["id"], id != .null, jsNumber(o["w"]) > 0 else { return nil }
        o["id"] = .string(key(id))
        o["at"] = cleanTime(o["at"])
        o["w"] = .number(jsNumber(o["w"]))
        if let t = o["t"], t != .null { o["t"] = .number(num(t)) }
        return .object(o)
    }
    /// A day's readings; an entry from before several a day has the one its value is.
    private static func readings(_ e: Object) -> [JSONValue] {
        if let ins = e["ins"]?.arrayValue { return stableSorted(ins.compactMap(cleanReading), readingBefore) }
        guard jsNumber(e["w"]) > 0 else { return [] }
        let t = num(e["t"])
        let at = t > 0 ? clock(t).flatMap { .string($0.day) == e["d"] ? JSONValue.string($0.time) : nil } : nil
        var r: Object = ["id": .string("0"), "at": at ?? .null, "w": .number(jsNumber(e["w"])), "t": .number(t)]
        if truthy(e["src"]) { r["src"] = e["src"] }
        return [.object(r)]
    }
    private static func dailyValue(_ rs: [JSONValue], _ mode: String) -> Double? {
        let weights = rs.map { jsNumber($0.object?["w"]) }.filter { $0 > 0 }
        guard let first = weights.first, let last = weights.last else { return nil }
        if mode == "last" { return last }
        if mode == "avg" { return jsRound(weights.reduce(0, +) / Double(weights.count) * 100) / 100 }
        return first
    }
    private static func readingStamp(_ e: Object) -> Double {
        var m = 0.0
        for r in list(e["ins"]) { m = max(m, num(r.object?["t"])) }
        for v in (e["gone"]?.object ?? [:]).values { m = max(m, num(v)) }
        return m
    }
    /// A day an older app changed by its value alone: the reading behind that value takes it.
    private static func absorbLegacyEdit(_ e: inout Object, _ mode: String) {
        guard var ins = e["ins"]?.arrayValue, !ins.isEmpty else { return }
        let stamp = readingStamp(e), t = num(e["t"])
        guard t != stamp, jsNumber(e["w"]) > 0 else { return }
        let rs = readings(e)
        guard !rs.isEmpty, dailyValue(rs, mode) != jsNumber(e["w"]) else { return }
        let pick = (mode == "last" ? rs.last : rs.first)?.object?["id"]
        guard let i = ins.firstIndex(where: { .string(template($0.object?["id"])) == pick }), var r = ins[i].object else { return }
        r["w"] = .number(jsRound(jsNumber(e["w"]) * 10) / 10)
        let at = max(t, stamp + 1)
        r["t"] = .number(at)
        r["src"] = truthy(e["src"]) ? e["src"] : nil
        ins[i] = .object(r)
        e["ins"] = .array(ins)
        e["t"] = .number(at)
    }
    /// The day as its readings and removals leave it; nil when nothing is left.
    private static func settleDay(_ day: Object, _ mode: String) -> Object? {
        var e = day
        guard e["ins"]?.arrayValue != nil else { return jsNumber(e["w"]) > 0 ? e : nil }
        absorbLegacyEdit(&e, mode)
        let gone = e["gone"]?.object ?? [:]
        let rs = stableSorted(list(e["ins"]).compactMap(cleanReading).filter { r in
            let removed = num(gone[r.object?["id"]?.stringValue ?? ""])
            return !(removed > 0 && removed >= num(r.object?["t"]))
        }, readingBefore)
        let ins = stableSorted(latestReadings(rs), readingBefore)
        e["ins"] = .array(ins)
        if ins.isEmpty { return nil }
        if let g = e["gone"]?.object {
            let kept = g.filter { num($0.value) > 0 }
            e["gone"] = kept.isEmpty ? nil : .object(kept)
        }
        e["w"] = dailyValue(ins, mode).map(JSONValue.number) ?? .null
        let untimed = ins.contains { $0.object?["t"] == nil || $0.object?["t"] == .null }
        e["t"] = .number(max(readingStamp(e), untimed ? num(e["t"]) : 0))
        e["src"] = ins.allSatisfy({ truthy($0.object?["src"]) }) ? ins[0].object?["src"] : nil
        return e
    }
    /// One reading per id, the one edited last, in the order the ids were first met.
    private static func latestReadings(_ rs: [JSONValue]) -> [JSONValue] {
        var order: [String] = [], by: [String: JSONValue] = [:]
        for r in rs {
            let id = r.object?["id"]?.stringValue ?? ""
            if let current = by[id] {
                if num(r.object?["t"]) > num(current.object?["t"]) { by[id] = r }
            } else {
                order.append(id)
                by[id] = r
            }
        }
        return order.compactMap { by[$0] }
    }
    private static func mergeDay(_ a: Object, _ b: Object, _ mode: String) -> Object? {
        if a["ins"]?.arrayValue == nil && b["ins"]?.arrayValue == nil {
            if truthy(a["src"]) != truthy(b["src"]) { return truthy(a["src"]) ? b : a }
            return num(b["t"]) > num(a["t"]) ? b : a
        }
        var A = a, B = b
        absorbLegacyEdit(&A, mode)
        absorbLegacyEdit(&B, mode)
        var gone: Object = [:]
        for g in [A["gone"]?.object, B["gone"]?.object].compactMap({ $0 }) {
            for (k, v) in g where num(v) > num(gone[k]) { gone[k] = .number(num(v)) }
        }
        var out = num(B["t"]) > num(A["t"]) ? B : A
        out["ins"] = .array(latestReadings(readings(A) + readings(B)))
        out["t"] = .number(max(num(A["t"]), num(B["t"])))
        out["gone"] = gone.isEmpty ? nil : .object(gone)
        return settleDay(out, mode)
    }
    /// One entry per day, both sides' readings joined (mergeBodyweight).
    static func mergeDays(_ a: JSONValue?, _ b: JSONValue?, mode: String) -> [JSONValue] {
        var byDay: [String: JSONValue] = [:]
        for e in list(a) + list(b) {
            guard let d = e.object?["d"], d != .null, let k = ident(d) else { continue }
            guard let current = byDay[k]?.object else { byDay[k] = e; continue }
            byDay[k] = mergeDay(current, e.object ?? [:], mode).map(JSONValue.object)
        }
        return byDay.sorted { $0.key < $1.key }.map(\.value).sorted { less($0.object?["d"], $1.object?["d"]) }
    }
    static func settleAll(_ s: inout Object) {
        guard let days = s["bodyweight"]?.arrayValue else { return }
        let mode = dailyMode(s)
        s["bodyweight"] = .array(days.compactMap { e in
            if let o = e.object, o["ins"]?.arrayValue != nil { return settleDay(o, mode).map(JSONValue.object) }
            return e == .null ? nil : e
        })
    }

    // MARK: Coach history

    private static func snapshotKey(_ x: JSONValue) -> String? {
        guard let o = x.object else { return nil }
        if let id = o["id"], id != .null { return key(id) }
        let proposal = o["proposalId"]
        return "\(Format.plain(num(o["at"])))|\(proposal == nil || proposal == .null ? "" : key(proposal!))"
    }
    private static func lineKey(_ x: JSONValue) -> String? {
        guard let id = x.object?["id"], id != .null else { return nil }
        return key(id)
    }
    private static func unionInTime(_ xs: JSONValue?, _ ys: JSONValue?, _ keyOf: (JSONValue) -> String?) -> [JSONValue] {
        var seen: Set<String> = []
        var out: [(x: JSONValue, at: Double, from: Int)] = []
        for (from, lines) in [list(xs), list(ys)].enumerated() {
            var at = 0.0
            for x in lines where x != .null {
                let k = keyOf(x)
                if jsNumber(x.object?["at"]) > 0 { at = jsNumber(x.object?["at"]) }
                if let k {
                    if !seen.insert(k).inserted { continue }
                } else if from != 0 {
                    continue
                }
                out.append((x, at, from))
            }
        }
        return stableSorted(out) { ($0.at, $0.from) < ($1.at, $1.from) }.map(\.x)
    }
    private static let coachCaps = [("chat", 40), ("log", 50), ("snapshots", 3)]
    private static let coachSizeMax = 256 * 1024

    /// The length of `JSON.stringify(v)`, in the UTF-16 units JavaScript counts.
    private static func jsonLength(_ v: JSONValue) -> Int {
        func text(_ s: String) -> Int {
            s.utf16.reduce(2) { n, c in
                switch c {
                case 0x22, 0x5C, 0x08, 0x09, 0x0A, 0x0C, 0x0D: n + 2
                case ..<0x20: n + 6
                default: n + 1
                }
            }
        }
        switch v {
        case .null: return 4
        case .bool(let b): return b ? 4 : 5
        case .number(let n): return n.isFinite ? Format.plain(n).count : 4
        case .string(let s): return text(s)
        case .array(let a): return a.reduce(2 + max(0, a.count - 1)) { $0 + jsonLength($1) }
        case .object(let o): return o.reduce(2 + max(0, o.count - 1)) { $0 + text($1.key) + 1 + jsonLength($1.value) }
        }
    }

    static func mergeCoach(_ win: Object, _ other: Object) -> Object {
        var out = win
        for (f, _) in coachCaps where win[f]?.arrayValue != nil || other[f]?.arrayValue != nil {
            out[f] = .array(unionInTime(win[f], other[f], f == "snapshots" ? snapshotKey : lineKey))
        }
        // A snapshot an Undo used up stays used.
        var used: Set<String> = [], byProposal: [Object] = []
        for e in list(out["log"]).compactMap(\.object) where e["kind"] == .string("revert") {
            if let snap = e["snap"], snap != .null { used.insert(key(snap)) }
            else if let p = e["proposalId"], p != .null { byProposal.append(e) }
        }
        if let snapshots = out["snapshots"]?.arrayValue {
            out["snapshots"] = .array(snapshots.filter { x in
                if let k = snapshotKey(x), used.contains(k) { return false }
                return !byProposal.contains { e in x.object?["proposalId"] == e["proposalId"] && num(x.object?["at"]) <= num(e["at"]) }
            })
        }
        for (f, cap) in coachCaps {
            if let lines = out[f]?.arrayValue, lines.count > cap { out[f] = .array(Array(lines.suffix(cap))) }
        }
        var guardCount = 0
        while jsonLength(.object(out)) > coachSizeMax && guardCount < 60 {
            guardCount += 1
            let drop: String
            if list(out["chat"]).count > 8 { drop = "chat" }
            else if list(out["snapshots"]).count > 1 { drop = "snapshots" }
            else if list(out["log"]).count > 1 { drop = "log" }
            else { break }
            out[drop] = .array(Array(list(out[drop]).dropFirst()))
        }
        return out
    }

    // MARK: Advent calendar and challenges

    private static func cleanAdvent(_ v: JSONValue?) -> (year: Double, opened: [Double], done: [Double])? {
        guard let o = v?.object else { return nil }
        let year = jsNumber(o["year"])
        guard year.isFinite, year == year.rounded(), year >= 2000, year <= 3000 else { return nil }
        let days = { (v: JSONValue?) in
            Set(list(v).map(jsNumber).filter { $0 == $0.rounded() && $0 >= 1 && $0 <= 24 }).sorted()
        }
        let opened = days(o["opened"])
        return (year, opened, days(o["done"]).filter(opened.contains))
    }
    private static func advent(_ c: (year: Double, opened: [Double], done: [Double])) -> JSONValue {
        .object(["year": .number(c.year), "opened": .array(c.opened.map(JSONValue.number)), "done": .array(c.done.map(JSONValue.number))])
    }
    static func mergeAdvent(_ a: JSONValue?, _ b: JSONValue?) -> JSONValue? {
        let x = cleanAdvent(a), y = cleanAdvent(b)
        guard let x, let y else { return (x ?? y).map(advent) }
        if x.year != y.year { return advent(x.year > y.year ? x : y) }
        return advent((x.year, Set(x.opened + y.opened).sorted(), Set(x.done + y.done).sorted()))
    }

    private struct Month {
        var picked: [Object]
        var done: [String]
        var at: Double
        var value: JSONValue {
            .object(["picked": .array(picked.map(JSONValue.object)), "done": .array(done.map(JSONValue.string)), "at": .number(at)])
        }
    }
    private static func isChallengeId(_ s: String) -> Bool { s.wholeMatch(of: /[a-z][a-z0-9-]{0,31}/) != nil }
    private static func cleanPick(_ p: JSONValue) -> Object? {
        guard let o = p.object, isChallengeId(template(o["id"])) else { return nil }
        let n = jsNumber(o["n"])
        guard n.isFinite, n > 0, n <= 1e7 else { return nil }
        var out: Object = ["n": .number(n)]
        out["id"] = o["id"]
        if o["u"] == .string("kg") || o["u"] == .string("lb") { out["u"] = o["u"] }
        return out
    }
    private static func cleanMonth(_ v: JSONValue?) -> Month? {
        guard let o = v?.object else { return nil }
        var picked: [Object] = []
        for p in list(o["picked"]) {
            if let c = cleanPick(p), !picked.contains(where: { $0["id"] == c["id"] }) { picked.append(c) }
            if picked.count >= 3 { break }
        }
        let ids = picked.compactMap { $0["id"]?.stringValue }
        var seen: Set<String> = []
        let done = list(o["done"]).compactMap(\.stringValue)
            .filter { isChallengeId($0) && seen.insert($0).inserted && (picked.isEmpty || ids.contains($0)) }
        let at = jsNumber(o["at"])
        if picked.isEmpty && done.isEmpty { return nil }
        return Month(picked: picked, done: done.prefix(3).sorted(), at: at.isFinite && at > 0 ? at : 0)
    }
    private static func cleanChallenges(_ v: JSONValue?) -> [String: Month]? {
        guard let o = v?.object else { return nil }
        var out: [String: Month] = [:]
        for k in o.keys.filter({ $0.wholeMatch(of: /[0-9]{4}-(0[1-9]|1[0-2])/) != nil }).sorted().suffix(24) {
            if let m = cleanMonth(o[k]) { out[k] = m }
        }
        return out.isEmpty ? nil : out
    }
    /// `JSON.stringify(picked)`, keys in the order they are stored: what breaks a tie.
    private static func pickedText(_ picked: [Object]) -> String {
        let one = picked.map { p in
            let id = p["id"].map { v in v.stringValue.map { "\"id\":\"\($0)\"," } ?? "\"id\":\(key(v))," } ?? ""
            let unit = p["u"]?.stringValue.map { ",\"u\":\"\($0)\"" } ?? ""
            return "{\(id)\"n\":\(Format.plain(num(p["n"])))\(unit)}"
        }
        return "[\(one.joined(separator: ","))]"
    }
    static func mergeChallenges(_ a: JSONValue?, _ b: JSONValue?) -> JSONValue? {
        let x = cleanChallenges(a), y = cleanChallenges(b)
        let value = { (months: [String: Month]) in JSONValue.object(months.mapValues(\.value)) }
        guard let x, let y else { return (x ?? y).map(value) }
        var out: [String: Month] = [:]
        for k in Set(x.keys).union(y.keys) {
            guard let p = x[k], let q = y[k] else { out[k] = x[k] ?? y[k]; continue }
            let pAt = p.at == 0 ? .infinity : p.at, qAt = q.at == 0 ? .infinity : q.at
            let first: Month
            if q.picked.isEmpty { first = p }
            else if p.picked.isEmpty { first = q }
            else if pAt != qAt { first = pAt < qAt ? p : q }
            else { first = pickedText(q.picked).utf16.lexicographicallyPrecedes(pickedText(p.picked).utf16) ? q : p }
            out[k] = Month(picked: first.picked, done: p.done + q.done, at: first.at)
        }
        return cleanChallenges(value(out)).map(value)
    }

    // MARK: Accent

    static func sanitizeAccent(_ s: inout Object) {
        if let custom = s["accentCustom"] {
            let hex = custom.stringValue?.trimmingCharacters(in: JSONValue.jsBlanks) ?? ""
            s["accentCustom"] = hex.wholeMatch(of: /#[0-9a-fA-F]{6}/) != nil ? .string(hex.lowercased()) : nil
        }
        if let accent = s["accent"], accent.stringValue?.wholeMatch(of: /[a-z][a-z0-9-]{0,23}/) == nil {
            s["accent"] = .string("lime")
        }
    }

    // MARK: Merged exercises

    /// Everything still logged against an exercise merged into another is moved there. `order`:
    /// the merged ids as the document lists them.
    static func applyExerciseMerges(_ s: inout Object, order: [String]) {
        guard let merged = s["exMerged"]?.object else { return }
        let into = { (id: String) -> String? in
            guard let v = merged[id]?.object?["into"], truthy(v) else { return nil }
            return key(v)
        }
        // A merge of a merge is followed; two opposite merges stop where they started.
        func destination(_ id: String) -> String {
            var current = id
            for _ in 0..<16 {
                guard let next = into(current), next != id else { return current }
                current = next
            }
            return current
        }
        let listed = order.isEmpty ? jsKeyOrder(Array(merged.keys)) : order
        for from in listed where into(from) != nil {
            let to = destination(from)
            if to.isEmpty || to == from { continue }
            redirect(&s, from: from, to: to)
            if let custom = s["customEx"]?.arrayValue, custom.contains(where: { $0.object?["id"] == .string(from) }) {
                s["customEx"] = .array(custom.filter { $0.object?["id"] != .string(from) })
            }
        }
    }

    private static func redirect(_ s: inout Object, from: String, to: String) {
        let old = JSONValue.string(from), new = JSONValue.string(to)
        let own = list(s["customEx"]).first { $0.object?["id"] == new }?.object
        if let workouts = s["workouts"]?.arrayValue {
            s["workouts"] = .array(workouts.map { w in
                guard list(w.object?["entries"]).contains(where: { $0.object?["id"] == old }) else { return w }
                return mapObject(w) { o in
                    o["entries"] = .array(list(o["entries"]).map { e in
                        guard e.object?["id"] == old else { return e }
                        return mapObject(e) { entry in retarget(&entry, to: new, own) }
                    })
                    if let prs = o["prs"]?.arrayValue, prs.contains(old) { o["prs"] = .array(unique(prs.map { $0 == old ? new : $0 })) }
                }
            })
        }
        if let routines = s["routines"]?.arrayValue {
            s["routines"] = .array(routines.map { r in
                let has = list(r.object?["ex"]).contains { $0.object?["id"] == old || list($0.object?["subs"]).contains(old) }
                guard has else { return r }
                return mapObject(r) { o in
                    o["ex"] = .array(list(o["ex"]).map { cfg in
                        mapObject(cfg) { c in
                            if c["id"] == old { c["id"] = new }
                            if let subs = c["subs"]?.arrayValue {
                                let kept = unique(subs.map { $0 == old ? new : $0 }).filter { $0 != c["id"] }
                                c["subs"] = kept.isEmpty ? nil : .array(kept)
                            }
                        }
                    })
                }
            })
        }
        if let programmes = s["programmes"]?.object {
            s["programmes"] = .object(programmes.mapValues { p in
                mapObject(p) { o in
                    let weeks = list(o["weeks"])
                    let names = { (k: String) in k == from || k.hasSuffix(":" + from) }
                    guard weeks.contains(where: { $0.object?["t"]?.object?.keys.contains(where: names) == true }) else { return }
                    o["weeks"] = .array(weeks.map { week in
                        mapObject(week) { wk in
                            guard let t = wk["t"]?.object else { return }
                            var moved: Object = [:]
                            // What is already filed under the target wins over what moves onto it.
                            for (k, v) in t where !names(k) { moved[k] = v }
                            for k in t.keys.filter(names).sorted() {
                                let target = k == from ? to : String(k.dropLast(from.count)) + to
                                if moved[target] == nil { moved[target] = t[k] }
                            }
                            wk["t"] = .object(moved)
                        }
                    })
                }
            })
        }
    }

    /// The entry's history snapshot follows the target: a custom target's own muscles and name,
    /// none for a catalogue one.
    private static func retarget(_ e: inout Object, to: JSONValue, _ own: Object?) {
        e["id"] = to
        if let own, own["custom"] == .bool(true) {
            let snapshot = muscleSnapshot(own)
            e["muscleSnapshot"] = snapshot.isEmpty ? nil : .object(snapshot)
            if truthy(own["n"]) { e["n"] = own["n"] }
        } else {
            e["muscleSnapshot"] = nil
            e["n"] = nil
        }
    }

    // MARK: A custom exercise's muscles (muscles.js)

    private static let secondaryShare = 0.4
    /// The order a body part's own muscles are listed in.
    private static let bodyPartOrder = ["chest", "upper-back", "lower-back", "deltoids", "biceps", "triceps", "forearm", "gluteal",
                                        "quadriceps", "hamstring", "abs", "obliques", "calves", "tibialis", "trapezius"]
    private static let upperLegsOrder = ["quadriceps", "hamstring", "gluteal"]

    private static func arrayOf(_ v: JSONValue?) -> [JSONValue] {
        if let a = v?.arrayValue { return a }
        guard let v, v != .null, v != .string("") else { return [] }
        return [v]
    }
    private static func canonical(_ v: JSONValue) -> String? { catalog.muscle(truthy(v) ? key(v).trimmingCharacters(in: JSONValue.jsBlanks) : "") }
    private static func canonicalUnique(_ values: [JSONValue]) -> [String] {
        var out: [String] = []
        for slug in values.compactMap(canonical) where !out.contains(slug) { out.append(slug) }
        return out
    }
    private static func secondaries(_ ex: Object) -> [JSONValue] {
        unique(ex["sm"]?.arrayValue ?? (truthy(ex["sm"]) ? [ex["sm"]!] : []))
    }
    private static func named(_ ex: Object) -> [JSONValue] { [ex["tg"], ex["mg"]].compactMap { $0 } + secondaries(ex) }
    /// An exercise without muscle fields of its own may carry them in a snapshot.
    private static func metadata(_ ex: Object) -> Object {
        let direct = ["muscleGroups", "muscles", "targetMuscles", "muscleWeights", "primaries", "primaryMuscles", "primary", "secondaries", "secondaryMuscles", "secondary"]
        let has = direct.contains { ex[$0] != nil }
            || ([ex["tg"], ex["mg"]].compactMap { $0 } + arrayOf(ex["sm"])).contains { $0 != .null && $0 != .string("") }
        return has ? ex : ex["muscleSnapshot"]?.object ?? ex
    }
    private static func explicitParts(_ ex: Object) -> (primary: [JSONValue], secondary: [JSONValue])? {
        let first = { (keys: [String]) -> JSONValue? in
            let v = keys.lazy.compactMap { ex[$0] }.first
            return v == .null ? nil : v
        }
        let p = first(["primaries", "primaryMuscles", "primary"]), s = first(["secondaries", "secondaryMuscles", "secondary"])
        return p == nil && s == nil ? nil : (arrayOf(p), arrayOf(s))
    }
    private static func explicitGroups(_ ex: Object) -> [JSONValue]? {
        guard let k = ["muscleGroups", "muscles", "targetMuscles"].first(where: { ex[$0] != nil }) else { return nil }
        let groups = arrayOf(ex[k])
        return groups.isEmpty ? nil : groups
    }
    private static func usableParts(_ ex: Object) -> (primary: [JSONValue], secondary: [JSONValue])? {
        guard let parts = explicitParts(ex), (parts.primary + parts.secondary).contains(where: { canonical($0) != nil }) else { return nil }
        return parts
    }
    private static func muscleGroups(_ entry: Object) -> [String] {
        let ex = metadata(entry)
        let parts = usableParts(ex)
        var out = canonicalUnique(parts.map { $0.primary + $0.secondary } ?? explicitGroups(ex) ?? named(ex))
        if out.isEmpty && parts == nil {
            let part = ex["bp"]?.stringValue ?? ""
            let own = catalog.meta.byBodyPart[part] ?? [:]
            out = (part == "upper legs" ? upperLegsOrder : bodyPartOrder).filter { own[$0] != nil }
        }
        return out
    }
    private static func muscleWeights(_ entry: Object) -> [String: Double] {
        let ex = metadata(entry)
        if ex != entry { return muscleWeights(ex) }
        if let stated = ex["muscleWeights"]?.object {
            var snapshot: [String: Double] = [:]
            for slug in catalog.meta.muscles {
                let w = jsNumber(stated[slug])
                if w.isFinite, w >= 0, w <= 1 { snapshot[slug] = w }
            }
            if !snapshot.isEmpty { return snapshot }
        }
        var out: [String: Double] = [:]
        func add(_ name: JSONValue?, _ w: Double) {
            if let name, let slug = canonical(name) { out[slug] = max(out[slug] ?? 0, w) }
        }
        if let parts = usableParts(ex) {
            parts.primary.forEach { add($0, 1) }
            parts.secondary.forEach { add($0, secondaryShare) }
        } else if let explicit = explicitGroups(ex) {
            explicit.forEach { add($0, 1) }
        } else {
            add(ex["tg"], 1)
            add(ex["mg"], secondaryShare)
            secondaries(ex).forEach { add($0, secondaryShare) }
        }
        return out.isEmpty ? catalog.meta.byBodyPart[ex["bp"]?.stringValue ?? ""] ?? [:] : out
    }
    private static func muscleSnapshot(_ ex: Object) -> Object {
        var out: Object = [:]
        for k in ["n", "bp"] where ex[k] != nil && ex[k] != .null { out[k] = ex[k] }
        let weights = muscleWeights(ex)
        if !weights.isEmpty { out["muscleWeights"] = .object(weights.mapValues(JSONValue.number)) }
        if let parts = explicitParts(ex) {
            let primaries = canonicalUnique(parts.primary)
            let others = canonicalUnique(parts.secondary).filter { !primaries.contains($0) }
            if !primaries.isEmpty { out["primaries"] = .array(primaries.map(JSONValue.string)) }
            if !others.isEmpty { out["secondaries"] = .array(others.map(JSONValue.string)) }
        }
        let data = metadata(ex)
        let hasExplicit = usableParts(data) != nil
            || explicitGroups(data)?.contains(where: { canonical($0) != nil }) == true
            || named(data).contains(where: { canonical($0) != nil })
        if hasExplicit { out["muscleGroups"] = .array(muscleGroups(ex).map(JSONValue.string)) }
        return out
    }
}
