import Foundation

/// How tired each muscle still is and the Home hint built on it.
/// Each session's effective sets per muscle, weighted by effort, decay
/// with the muscle's half-life; the gain on a session grows when the week is heavier than the
/// month. Fatigue is 0...1, above 0.5 counts as still recovering.
public enum Recovery {
    public typealias Object = [String: JSONValue]

    static let day = 86_400_000.0
    static let scanMs = 30 * day, rirWindowMs = 90 * day, acuteMs = 7 * day, chronicMs = 28 * day
    static let setsPerUnit = 8.0, cardioMinutes = 30.0, maxSets = 12.0, rirFloor = 0.3
    static let noviceWeekly = 4.0, bodyweightRef = 75.0, lbToKg = 0.45359237, hardRir = 3.0, repCap = 12.0
    static let hours24 = ["deltoids", "serratus", "biceps", "triceps", "forearm", "abs", "obliques", "hip-flexors", "tibialis"]
    static let hours48 = ["lower-back", "gluteal", "quadriceps", "hamstring", "adductors", "calves"]

    static func halfLife(_ slug: String) -> Double {
        (hours24.contains(slug) ? 24 : hours48.contains(slug) ? 48 : 30) * 3_600_000
    }

    // MARK: Reading rows the way JavaScript does

    /// `numeric`: nil for missing, null, "" or a boolean, else a finite Number().
    static func numeric(_ v: JSONValue?) -> Double? {
        switch v {
        case .number(let x)?: return x.isFinite ? x : nil
        case .string(let s)?:
            guard !s.isEmpty else { return nil }
            let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
            if t.isEmpty { return 0 }
            return Double(t).flatMap { $0.isFinite ? $0 : nil }
        default: return nil
        }
    }

    /// `workoutAt`: the start, else noon of the day, else NaN.
    static func at(_ w: Object) -> Double {
        if case .number(let s)? = w["start"], s.isFinite { return s }
        return Day.noon(w["d"]?.stringValue ?? "")
    }

    /// `isWarmupRow`: an explicit phase wins over the old warm-up flag.
    static func isWarmupRow(_ row: Object?) -> Bool {
        guard let row else { return false }
        if let p = row["phase"], p != .null, p != .string("") {
            let token = p.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
            return ["warmup", "warm-up", "warm_up"].contains(token)
        }
        return row["warmup"] == .bool(true)
    }

    /// `rirOf`: rated reps in reserve, RPE turned into RIR, in-memory `stop` transitional bridge
    /// (`limit -> 0`, `slowed -> 1.5`, `easy -> 4.0`; `pain` returns `nil` to keep normal dose),
    /// or 0 for a set taken to failure.
    // ponytail: a rating stored as a string is read as its number; JavaScript would concatenate it.
    static func rir(_ row: Object?) -> Double? {
        guard let row else { return nil }
        if let v = row["rir"], v != .null { return numeric(v) }
        if let v = row["rpe"], v != .null { return numeric(v).map { 10 - $0 } }
        if let mapped = EffortStop.transitionalRir(EffortStop.of(row)) { return mapped }
        return row["failure"] == .bool(true) && !isWarmupRow(row) ? 0 : nil
    }

    static func done(_ row: Object?) -> Bool { row?["done"] == .bool(true) }

    // MARK: Units and loads

    static let unitKeys = ["unit", "u", "weightUnit", "weight_unit", "loadUnit"]
    static func stamped(_ v: JSONValue?) -> Bool {
        switch v {
        case nil, .null?: return false
        case .string(let s)?: return !s.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        default: return true
        }
    }
    static func unit(_ records: Object?...) -> JSONValue {
        for r in records.compactMap({ $0 }) { if let k = unitKeys.first(where: { stamped(r[$0]) }) { return r[k]! } }
        return .string("kg")
    }
    static func hasUnitStamp(_ records: Object?...) -> Bool {
        records.compactMap { $0 }.contains { r in unitKeys.contains { stamped(r[$0]) } }
    }
    static func isPounds(_ u: JSONValue) -> Bool {
        if u == .string("kg") || u == .null { return false }
        guard case .string(let s) = u else { return false }
        return ["lb", "lbs", "pound", "pounds"].contains(s.trimmingCharacters(in: .whitespacesAndNewlines).lowercased())
    }
    static func kg(_ v: JSONValue?, _ u: JSONValue) -> Double {
        guard let n = numeric(v) else { return 0 }
        return max(0, n) * (isPounds(u) ? lbToKg : 1)
    }

    /// The profile settings the loads are read against (`opts`).
    struct Opts { let record: Object; let bodyweightKg: Double? }

    static func bodyweightKg(_ w: Object, _ o: Opts, _ loadUnit: JSONValue?) -> Double {
        if let s = numeric(w["bw"]) ?? numeric(w["bodyweight"]) {
            return kg(.number(s), unit(["unit": w["bwUnit"] ?? .null], ["unit": w["bodyweightUnit"] ?? .null], w, loadUnit.map { ["unit": $0] }, o.record))
        }
        if let b = o.bodyweightKg { return max(0, b) }
        return bodyweightRef
    }

    /// The catalogue's exercise, or the entry itself for one the catalogue does not know.
    static func equipment(_ entry: Object, _ c: ExerciseCatalog) -> String? {
        entry["id"]?.stringValue.flatMap { c[$0] }?.equipment ?? entry["eq"]?.stringValue
    }

    static func bodyweightConfigured(_ entry: Object, _ set: Object, _ w: Object, _ o: Opts, _ c: ExerciseCatalog) -> Bool {
        let target = entry["target"]?.object
        if let t = target, let v = t["bodyweight"] { return Session.truthy(v) }
        if let v = entry["bodyweight"] { return Session.truthy(v) }
        guard equipment(entry, c) == "body weight" else { return false }
        let added = kg(set["w"], unit(set, target, entry, w, o.record))
        let context = numeric(w["bw"]) != nil || numeric(w["bodyweight"]) != nil || o.bodyweightKg != nil
            || hasUnitStamp(set, target, entry, w)
        return added == 0 || context
    }

    /// `loadKgFor`: the row's load in kg, with the lifter's body added for body weight work.
    static func loadKg(_ entry: Object, _ set: Object, _ w: Object, _ o: Opts, row: Object, _ c: ExerciseCatalog) -> Double {
        let target = entry["target"]?.object
        let rowUnit = unit(row, set, target, entry, w, o.record)
        let added = kg(row["w"], rowUnit)
        guard bodyweightConfigured(entry, set, w, o, c) else { return added }
        let loadUnit = hasUnitStamp(row, set, target, entry) ? rowUnit : nil
        return bodyweightKg(w, o, loadUnit) + added
    }

    // MARK: Muscles

    static func snapshot(_ ex: Object?, _ c: ExerciseCatalog) -> [String: Double]? {
        guard let mw = ex?["muscleWeights"]?.object else { return nil }
        var out: [String: Double] = [:]
        for slug in c.meta.muscles { if let v = numeric(mw[slug]), v >= 0, v <= 1 { out[slug] = v } }
        return out.isEmpty ? nil : out.filter { $0.value > 0 }
    }

    /// `musclesOf(exerciseFor(entry))`: the catalogue first, a stored snapshot for an unknown one.
    // ponytail: an unknown exercise without a muscleWeights snapshot counts for nothing; JS also
    // reads its target, group and body part.
    static func muscles(_ entry: Object, _ c: ExerciseCatalog) -> [String: Double] {
        if let ex = entry["id"]?.stringValue.flatMap({ c[$0] }) {
            return c.muscleWeights(of: ex).filter { $0.value > 0 && c.meta.muscles.contains($0.key) }
        }
        return snapshot(entry, c) ?? [:]
    }

    /// `loadOf`: a stored snapshot wins over the catalogue.
    static func historicalMuscles(_ entry: Object, _ c: ExerciseCatalog) -> [String: Double] {
        let historical = entry["exercise"]?.object ?? entry
        if historical["muscleWeights"].map(Session.truthy) == true { return snapshot(historical, c) ?? [:] }
        return muscles(entry, c)
    }

    static func entries(_ w: Object) -> [Object] { (w["entries"]?.arrayValue ?? []).compactMap(\.object) }
    static func rows(_ e: Object) -> [Object] { (e["sets"]?.arrayValue ?? []).map { $0.object ?? [:] } }

    // MARK: Effort

    static func rirWeight(_ rir: Double?) -> Double {
        guard let rir, rir > hardRir else { return 1 }
        if rir >= 6 { return rirFloor }
        return 1 - (1 - rirFloor) * (rir - hardRir) / (6 - hardRir)
    }

    static func estimateRir(load: Double, reps: Double?, anchor: Double) -> Double? {
        guard anchor > 0, load > 0, let r = reps, r >= 1, r <= repCap else { return nil }
        return min(10, max(0, 30 * (anchor / load - 1) - r))
    }

    /// `resolveSetRir`: (rir, logged).
    static func resolveRir(_ row: Object, _ set: Object, _ entry: Object, _ w: Object, _ anchors: [String: Double], _ o: Opts, _ c: ExerciseCatalog) -> (Double, Bool)? {
        if let logged = rir(row) { return (logged, true) }
        guard let anchor = anchors[entry["id"]?.stringValue ?? ""], anchor > 0 else { return nil }
        let load = loadKg(entry, set, w, o, row: row, c)
        return estimateRir(load: load, reps: numeric(row["r"]), anchor: anchor).map { ($0, false) }
    }

    static func sessionEffSets(_ w: Object, _ anchors: [String: Double], _ o: Opts, _ c: ExerciseCatalog) -> [String: Double] {
        var sums: [String: Double] = [:]
        for entry in entries(w) {
            let weights = muscles(entry, c)
            let id = entry["id"] ?? .null
            let mode = RoutineOps.mode((entry["target"]?.object ?? [:]).merging(["id": id]) { _, b in b }, catalog: c)
            func score(_ row: Object, _ set: Object, requireDone: Bool) {
                if requireDone && !done(row) { return }
                let resolved = resolveRir(row, set, entry, w, anchors, o, c)
                let count = resolved?.1 != true && isWarmupRow(set) ? rirFloor : rirWeight(resolved?.0)
                // Number(row.min): missing is NaN (no scaling), null is 0.
                let minutes: Double? = row["min"] == nil ? nil : row["min"] == .null ? 0 : numeric(row["min"])
                let scale = mode == "cardio" && minutes != nil ? max(0, minutes!) / cardioMinutes : 1
                for (slug, weight) in weights { sums[slug, default: 0] += count * scale * weight }
            }
            for set in rows(entry) {
                score(set, set, requireDone: true)
                if done(set), set["type"] == .string("dropset"), let drops = set["drops"]?.arrayValue {
                    for d in drops { score(d.object ?? [:], set, requireDone: false) }
                }
            }
        }
        return sums.mapValues { min($0, maxSets) }
    }

    /// `sessionBests`: each exercise's best estimated one-rep max in kg, effort included.
    static func sessionBests(_ w: Object, _ o: Opts, _ c: ExerciseCatalog) -> [String: Double] {
        var best: [String: Double] = [:]
        for entry in entries(w) {
            let id = entry["id"]?.stringValue ?? ""
            if Session.isAssisted(["id": entry["id"] ?? .null], c) { continue }
            for set in rows(entry) where done(set) {
                if EffortStop.isPain(set) { continue }
                let pair = set["sides"]?.object
                let sides: [Object] = Session.isSideSet(.object(set))
                    ? [pair?["L"]?.object ?? [:], pair?["R"]?.object ?? [:]].filter { done($0) } : [set]
                for side in sides {
                    if EffortStop.isPain(side) { continue }
                    let reps = numeric(side["r"])
                    let logged = rir(side) ?? rir(set)
                    let eff = reps.map { r in logged.map { r + $0 } ?? r }
                    guard let eff, let est = Stats.estimate1RM(loadKg(entry, set, w, o, row: side, c), eff) else { continue }
                    if est > (best[id] ?? -.infinity) { best[id] = est }
                }
            }
        }
        return best
    }

    // MARK: Fatigue & Load Summary

    public struct MuscleDetail: Equatable, Sendable {
        public let fatigue: Double
        public let lastSessionSets: Double
        public let hoursToRecovered: Double
        public let capacityLossPct: Double
        public let calibrating: Bool
        public let noMeasurableMultiDay: Bool
        public let modelHalfLifeHours: Double

        public init(
            fatigue: Double,
            lastSessionSets: Double,
            hoursToRecovered: Double,
            capacityLossPct: Double = 0,
            calibrating: Bool = true,
            noMeasurableMultiDay: Bool = false,
            modelHalfLifeHours: Double = FatigueModel.hRefPrior
        ) {
            self.fatigue = fatigue
            self.lastSessionSets = lastSessionSets
            self.hoursToRecovered = hoursToRecovered
            self.capacityLossPct = capacityLossPct
            self.calibrating = calibrating
            self.noMeasurableMultiDay = noMeasurableMultiDay
            self.modelHalfLifeHours = modelHalfLifeHours
        }
    }

    public struct GlobalLoad: Equatable, Sendable {
        public let acute: Double
        public let chronic: Double
        public let ratio: Double?

        public init(acute: Double, chronic: Double, ratio: Double?) {
            self.acute = acute
            self.chronic = chronic
            self.ratio = ratio
        }
    }

    public struct LoadSummary: Equatable, Sendable {
        public let muscles: [String: MuscleDetail]
        public let global: GlobalLoad

        public init(muscles: [String: MuscleDetail], global: GlobalLoad) {
            self.muscles = muscles
            self.global = global
        }

        public var fatigueMap: [String: Double] {
            muscles.mapValues(\.fatigue)
        }
    }

    struct Item { let w: Object; let index: Int; let ts: Double }

    private struct FatigueComputation {
        let values: [String: Double]
        let lastSessionSets: [String: Double]
        let globalAcute: Double
        let globalChronic: Double
    }

    static func ordered(_ ws: [Object], after cutoff: Double = -.infinity) -> [Item] {
        ws.enumerated().map { Item(w: $1, index: $0, ts: at($1)) }
            .filter { $0.ts.isFinite && $0.ts > cutoff }
            .sorted { $0.ts != $1.ts ? $0.ts < $1.ts : $0.index < $1.index }
    }

    private static func computeFatigueState(
        _ workouts: [Object],
        now: Double,
        unit: String?,
        bodyweightKg: Double?,
        catalog c: ExerciseCatalog
    ) -> FatigueComputation {
        var values = Dictionary(uniqueKeysWithValues: c.meta.muscles.map { ($0, 0.0) })
        var lastSets = Dictionary(uniqueKeysWithValues: c.meta.muscles.map { ($0, 0.0) })
        guard now.isFinite else {
            return FatigueComputation(values: values, lastSessionSets: lastSets, globalAcute: 0, globalChronic: 0)
        }
        let o = Opts(record: unit.map { ["unit": .string($0)] } ?? [:], bodyweightKg: bodyweightKg)
        let pool = ordered(workouts, after: now - (scanMs + rirWindowMs))
        let bests = pool.map { sessionBests($0.w, o, c) }
        var effSets: [[String: Double]] = []
        for (i, item) in pool.enumerated() {
            var anchors: [String: Double] = [:]
            for j in 0...i where pool[j].ts > item.ts - rirWindowMs {
                for (id, est) in bests[j] where est > (anchors[id] ?? -.infinity) { anchors[id] = est }
            }
            effSets.append(sessionEffSets(item.w, anchors, o, c))
        }
        var events: [String: [(ts: Double, stim: Double)]] = [:]
        var globalAcute = 0.0
        var globalChronic28d = 0.0
        for (i, item) in pool.enumerated() where item.ts > now - scanMs {
            var acute: [String: Double] = [:], chronic: [String: Double] = [:]
            for j in 0...i {
                let age = item.ts - pool[j].ts
                guard age >= 0, age <= chronicMs else { continue }
                for (slug, v) in effSets[j] {
                    if age <= acuteMs { acute[slug, default: 0] += v }
                    chronic[slug, default: 0] += v
                }
            }
            for (slug, stim) in effSets[i] where stim > 0 {
                let gain = min(2, max(0.5, ((acute[slug] ?? 0) + noviceWeekly) / ((chronic[slug] ?? 0) / 4 + noviceWeekly)))
                events[slug, default: []].append((item.ts, stim / setsPerUnit * gain))
                if item.ts <= now, lastSets[slug] != nil {
                    lastSets[slug] = stim
                }
            }
            let ageAtNow = now - item.ts
            if ageAtNow >= 0, ageAtNow <= chronicMs {
                let sessionTotal = effSets[i].values.reduce(0, +)
                globalChronic28d += sessionTotal
                if ageAtNow <= acuteMs {
                    globalAcute += sessionTotal
                }
            }
        }
        for (slug, list) in events where values[slug] != nil {
            let hl = halfLife(slug)
            var value = 0.0, last = list[0].ts
            for e in list {
                value = value * pow(0.5, (e.ts - last) / hl) + e.stim
                last = e.ts
            }
            value *= pow(0.5, max(0, now - last) / hl)
            values[slug] = value
        }
        return FatigueComputation(
            values: values,
            lastSessionSets: lastSets,
            globalAcute: globalAcute,
            globalChronic: globalChronic28d / 4.0
        )
    }

    /// The muscle → fatigue (0...1) map at `now`.
    public static func fatigue(_ workouts: [Object], now: Double, unit: String?, bodyweightKg: Double?, catalog c: ExerciseCatalog) -> [String: Double] {
        let computed = computeFatigueState(workouts, now: now, unit: unit, bodyweightKg: bodyweightKg, catalog: c)
        return computed.values.mapValues { 1 - exp(-$0) }
    }

    /// Per-muscle fatigue details powered by the Stage 2 two-compartment mechanical fatigue model
    /// (`FatigueModel.muscleFatigue`, no ACWR gain multiplier, preserving per-muscle 24/30/48 h
    /// prior half-lives scaled by personal evidence) plus informational 7d acute vs 28d chronic load.
    public static func loadSummary(
        _ workouts: [Object],
        now: Double,
        unit: String?,
        bodyweightKg: Double?,
        params: FatigueModel.StoredParams = .prior(),
        catalog c: ExerciseCatalog
    ) -> LoadSummary {
        let computed = computeFatigueState(workouts, now: now, unit: unit, bodyweightKg: bodyweightKg, catalog: c)
        let mech = FatigueModel.muscleFatigue(
            workouts,
            now: now,
            unit: unit,
            bodyweightKg: bodyweightKg,
            params: params,
            catalog: c
        )
        var muscles: [String: MuscleDetail] = [:]
        muscles.reserveCapacity(c.meta.muscles.count)
        for slug in c.meta.muscles {
            if let m = mech[slug] {
                muscles[slug] = MuscleDetail(
                    fatigue: m.fatigue,
                    lastSessionSets: m.lastSessionSets,
                    hoursToRecovered: m.hoursToRecovered,
                    capacityLossPct: m.capacityLossPct,
                    calibrating: m.calibrating,
                    noMeasurableMultiDay: m.noMeasurableMultiDay,
                    modelHalfLifeHours: m.effectiveHalfLifeHours
                )
            } else {
                muscles[slug] = MuscleDetail(
                    fatigue: 0,
                    lastSessionSets: 0,
                    hoursToRecovered: 0,
                    capacityLossPct: 0,
                    calibrating: params.hCalibrating,
                    noMeasurableMultiDay: params.noMeasurableMultiDay,
                    modelHalfLifeHours: FatigueModel.effectiveHalfLifeHours(for: slug, params: params)
                )
            }
        }
        let ratio: Double? = computed.globalChronic >= noviceWeekly ? (computed.globalAcute / computed.globalChronic) : nil
        return LoadSummary(
            muscles: muscles,
            global: GlobalLoad(acute: computed.globalAcute, chronic: computed.globalChronic, ratio: ratio)
        )
    }

    /// Convenience overload reading workouts, unit, bodyweight, and synced `fatigueModel` params
    /// directly from the profile document.
    public static func loadSummary(_ root: Object, now: Double, catalog c: ExerciseCatalog) -> LoadSummary {
        let ws = (root["workouts"]?.arrayValue ?? []).compactMap(\.object)
        let params = FatigueModel.resolveParams(root)
        return loadSummary(ws, now: now, unit: root["unit"]?.stringValue, bodyweightKg: Balance.bodyweightKg(root), params: params, catalog: c)
    }

    /// Expected effective sets per muscle for the routines scheduled on `iso` (respecting `dayPlan` pins).
    public static func plannedMuscleLoad(_ root: Object, on iso: String, today: String, catalog c: ExerciseCatalog) -> [String: Double] {
        let all = (root["routines"]?.arrayValue ?? []).compactMap(\.object)
        let routines = Schedule.routineIds(root, on: iso, today: today)
            .compactMap { id in all.first { $0["id"]?.stringValue == id } }
            .filter { !($0["ex"]?.arrayValue ?? []).isEmpty }
        var load: [String: Double] = [:]
        for cfg in routines.flatMap({ ($0["ex"]?.arrayValue ?? []).compactMap(\.object) }) {
            let sets = Session.or(cfg["sets"], 1)
            for (slug, v) in historicalMuscles(cfg, c) {
                load[slug, default: 0] += v * sets
            }
        }
        return load
    }

    // MARK: The Home hint

    public struct Hint: Equatable, Sendable {
        /// "rest", "lighter", "split", "covered" or "neglect".
        public let kind: String
        public var region: String?, group: String?, day: String?, routine: String?
        public var days: Int?
    }

    static let regions: KeyValuePairs = ["legs": ["quadriceps", "hamstring", "gluteal"], "upper": ["chest", "upper-back", "deltoids"]]
    static let groups: KeyValuePairs = ["legs": ["quadriceps", "hamstring", "gluteal"], "back": ["upper-back"], "chest": ["chest"], "shoulders": ["deltoids"]]
    static func region(_ r: String) -> [String] { regions.first { $0.key == r }!.value }

    static func daysBetween(_ a: String, _ b: String) -> Int { Int(((Day.noon(b) - Day.noon(a)) / day).rounded()) }

    /// When each muscle last had one effective set of work or more, ms.
    static func lastWorked(_ ws: [Object], _ c: ExerciseCatalog) -> [String: Double] {
        var out: [String: Double] = [:]
        for w in ws {
            let ts = at(w)
            guard ts.isFinite else { continue }
            var load: [String: Double] = [:]
            for e in entries(w) {
                let sets = Double(rows(e).filter { Session.truthy($0["done"]) && !isWarmupRow($0) }.count)
                guard sets > 0 else { continue }
                for (slug, v) in historicalMuscles(e, c) { load[slug, default: 0] += v * sets }
            }
            for (slug, v) in load where v >= 1 && !((out[slug] ?? -.infinity) >= ts) { out[slug] = ts }
        }
        return out
    }

    /// Today's hint, or nil (recoveryHint). `fatigue` is `fatigue(...)` at `now`.
    public static func hint(_ s: Object, now: Double, today: String, fatigue: [String: Double], catalog c: ExerciseCatalog) -> Hint? {
        if s["recoveryHint"] == .bool(false) || s["recoveryHintDay"] == .string(today) || Session.truthy(s["active"]) { return nil }
        let ws = (s["workouts"]?.arrayValue ?? []).compactMap(\.object)
        if ws.contains(where: { $0["d"] == .string(today) }) { return nil }
        guard ws.filter({ let t = at($0); return t > now - 30 * day && t <= now }).count >= 3 else { return nil }
        let last = lastWorked(ws, c)
        func latest(_ slugs: [String]) -> Double { slugs.map { last[$0] ?? 0 }.max() ?? 0 }
        func lastDay(_ slugs: [String]) -> String? { let t = latest(slugs); return t > 0 ? Day.iso(t) : nil }
        let recovering = regions.filter { $0.value.contains { (fatigue[$0] ?? 0) > 0.5 } }.map(\.key)
        let neglected = groups.map { g -> (group: String, at: Double, days: Int?) in
            let t = latest(g.value)
            return (g.key, t, t > 0 ? daysBetween(Day.iso(t), today) : nil)
        }
        .filter { $0.at > now - 60 * day && ($0.days ?? 0) >= 7 }
        .enumerated().sorted { $0.element.days! != $1.element.days! ? $0.element.days! > $1.element.days! : $0.offset < $1.offset }.map(\.element)
        let all = (s["routines"]?.arrayValue ?? []).compactMap(\.object)
        let routines = Schedule.routineIds(s, on: today, today: today)
            .compactMap { id in all.first { $0["id"]?.stringValue == id } }
            .filter { !($0["ex"]?.arrayValue ?? []).isEmpty }
        let hasPlan = (s["week"]?.object ?? [:]).values.contains { v in
            switch v { case .array(let a): return !a.isEmpty; default: return Session.truthy(v) }
        } || !(s["queue"]?.object?["ids"]?.arrayValue ?? []).isEmpty
        if routines.isEmpty && (hasPlan || s["dayPlan"]?.object?[today] == .string("rest")) {
            return recovering.first.map { Hint(kind: "rest", region: $0, day: lastDay(region($0))) }
        }
        if !routines.isEmpty {
            var load: [String: Double] = [:]
            for cfg in routines.flatMap({ ($0["ex"]?.arrayValue ?? []).compactMap(\.object) }) {
                let sets = Session.or(cfg["sets"], 1)
                for (slug, v) in historicalMuscles(cfg, c) { load[slug, default: 0] += v * sets }
            }
            func sets(_ r: String) -> Double { region(r).reduce(0) { $0 + (load[$1] ?? 0) } }
            let heavy = recovering.filter { sets($0) >= 3 }.enumerated()
                .sorted { sets($0.element) != sets($1.element) ? sets($0.element) > sets($1.element) : $0.offset < $1.offset }.map(\.element)
            if let r = heavy.first {
                return Hint(kind: "lighter", region: r, day: lastDay(region(r)), routine: routines.map { $0["name"]?.stringValue ?? "" }.joined(separator: " + "))
            }
            let covered = neglected.first { g in groups.first { $0.key == g.group }!.value.contains { (load[$0] ?? 0) >= 1 } }
            return covered.map { Hint(kind: "covered", group: $0.group, days: $0.days) }
        }
        if recovering.count == 1 { return Hint(kind: "split", region: recovering[0], day: lastDay(region(recovering[0]))) }
        if !recovering.isEmpty { return nil }
        return neglected.first.map { Hint(kind: "neglect", group: $0.group, days: $0.days) }
    }

    /// The Home card's hint, fatigue worked out from the profile.
    public static func hint(_ s: Object, now: Double, today: String, catalog c: ExerciseCatalog) -> Hint? {
        if s["recoveryHint"] == .bool(false) || s["recoveryHintDay"] == .string(today) { return nil }
        let ws = (s["workouts"]?.arrayValue ?? []).compactMap(\.object)
        let f = fatigue(ws, now: now, unit: s["unit"]?.stringValue, bodyweightKg: Balance.bodyweightKg(s), catalog: c)
        return hint(s, now: now, today: today, fatigue: f, catalog: c)
    }

    /// The hint's words as "{0}" templates (the app translates them): {0} is the day count when the
    /// hint is about a muscle group left alone, else the day the region was trained (`dayWord`).
    public static func templates(_ h: Hint) -> (String, String) {
        let regionLine = h.region == "legs" ? "Your legs are still recovering from {0}." : "Your upper body is still recovering from {0}."
        let groupLine = switch h.group ?? "" {
        case "legs": "Your legs haven’t had any work in {0} days."
        case "back": "Your back hasn’t had any work in {0} days."
        case "chest": "Your chest hasn’t had any work in {0} days."
        default: "Your shoulders haven’t had any work in {0} days."
        }
        return switch h.kind {
        case "rest": ("Rest day, good timing.", regionLine)
        case "lighter": (regionLine, "Go a bit lighter today, or swap the session.")
        case "split": (regionLine, h.region == "legs" ? "Upper body today?" : "Legs today?")
        case "covered": (groupLine, "Today’s plan takes care of that.")
        default: (groupLine, "A few sets today would be nice.")
        }
    }

    /// The hint's words in English: the main line and the follow-up (hintText).
    public static func text(_ h: Hint, today: String) -> (String, String) {
        let arg = h.group != nil ? String(h.days ?? 0) : dayWord(h.day, today)
        let (a, b) = templates(h)
        return (a.replacingOccurrences(of: "{0}", with: arg), b.replacingOccurrences(of: "{0}", with: arg))
    }

    static let weekdays = ["Sunday", "Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday"]

    /// "yesterday", a weekday within the week, else a short date. With a `locale` the weekday and
    /// date are in its language and `yesterday` is the caller's word for it.
    public static func dayWord(_ d: String?, _ today: String, locale: Locale? = nil, yesterday: String = "yesterday") -> String {
        guard let d, !d.isEmpty, let date = Day.date(d) else { return "" }
        let n = daysBetween(d, today)
        if n == 1 { return yesterday }
        if n > 1 && n < 7, let w = Day.weekday(d) {
            return locale.map { date.formatted(Date.FormatStyle(locale: $0).weekday(.wide)) } ?? weekdays[w]
        }
        return date.formatted(Date.FormatStyle(locale: locale ?? .current).day().month(.abbreviated))
    }

    // MARK: - F12b: Dual-Axis Muscular Load vs Cardio Strain & Descriptive Training Zone

    /// Descriptive load-balance zone (never an injury-risk claim).
    /// `.unknown` is returned whenever 28-day chronic baseline (`loadSummary.global.ratio`) is unavailable.
    public enum TrainingZone: String, Equatable, Sendable {
        case unknown
        case recovery
        case optimal
        case building
        case overreaching
    }

    /// Decoupled 7-day external strength load (`muscularLoad`) and cardio/HR exercise strain (`cardioStrain`),
    /// paired with a plain working-set count (`weeklyWorkSets`) and descriptive `zone`.
    public struct DualLoad: Equatable, Sendable {
        public let muscularLoad: Int
        public let cardioStrain: Int
        public let weeklyWorkSets: Int
        public let weeklyCardioMinutes: Double
        public let zone: TrainingZone

        public init(
            muscularLoad: Int,
            cardioStrain: Int,
            weeklyWorkSets: Int,
            weeklyCardioMinutes: Double,
            zone: TrainingZone
        ) {
            self.muscularLoad = muscularLoad
            self.cardioStrain = cardioStrain
            self.weeklyWorkSets = weeklyWorkSets
            self.weeklyCardioMinutes = weeklyCardioMinutes
            self.zone = zone
        }
    }

    /// Computes decoupled muscular load (non-cardio strength sets), cardio strain (load-only cardio minutes
    /// + HR-weighted exercise effort, with zero RHR/HRV mixed in), and descriptive `zone` (combining ACWR
    /// with optional non-calibrating HRV/RHR signals). Leaves `loadSummary` untouched.
    public static func dualLoad(
        _ s: Object,
        now: Double,
        today: String,
        signals: Readiness.HealthSignals? = nil,
        catalog c: ExerciseCatalog
    ) -> DualLoad {
        let summary = loadSummary(s, now: now, catalog: c)
        guard now.isFinite else {
            return DualLoad(muscularLoad: 0, cardioStrain: 0, weeklyWorkSets: 0, weeklyCardioMinutes: 0, zone: .unknown)
        }
        let ws = (s["workouts"]?.arrayValue ?? []).compactMap(\.object)
        let o = Opts(record: s["unit"]?.stringValue.map { ["unit": .string($0)] } ?? [:], bodyweightKg: Balance.bodyweightKg(s))
        let pool = ordered(ws, after: now - (scanMs + rirWindowMs))
        let bests = pool.map { sessionBests($0.w, o, c) }

        var weeklyMuscleSets = 0.0
        var weeklyWorkSets = 0
        var weeklyCardioMinutes = 0.0
        var weightedCardioMinutes = 0.0
        var trainedMuscles28d = Set<String>()

        for (i, item) in pool.enumerated() {
            let age = now - item.ts
            guard age >= 0, age <= chronicMs else { continue }
            let inWeek = age <= acuteMs

            var anchors: [String: Double] = [:]
            if inWeek {
                for j in 0...i where pool[j].ts > item.ts - rirWindowMs {
                    for (id, est) in bests[j] where est > (anchors[id] ?? -.infinity) { anchors[id] = est }
                }
            }

            for entry in entries(item.w) {
                let id = entry["id"] ?? .null
                let mode = RoutineOps.mode((entry["target"]?.object ?? [:]).merging(["id": id]) { _, b in b }, catalog: c)
                let mw = muscles(entry, c)

                if mode != "cardio" {
                    let hasWork = rows(entry).contains { done($0) && !isWarmupRow($0) }
                    if hasWork {
                        for (slug, weight) in mw where weight > 0 { trainedMuscles28d.insert(slug) }
                    }
                }
                guard inWeek else { continue }

                if mode == "cardio" {
                    for set in rows(entry) where done(set) {
                        let mins = max(0, numeric(set["min"]) ?? 0)
                        guard mins > 0 else { continue }
                        weeklyCardioMinutes += mins
                        let avgHr = numeric(set["hr"]?.object?["avg"])
                        let hrWeight: Double = if let hr = avgHr, hr >= 40, hr <= 240 {
                            max(0.6, min(2.0, (hr - 60.0) / 80.0))
                        } else {
                            1.0
                        }
                        weightedCardioMinutes += mins * hrWeight
                    }
                } else {
                    // Plain working-set row count (done, non-warmup, non-cardio) for UI caption.
                    for set in rows(entry) where done(set) && !isWarmupRow(set) {
                        weeklyWorkSets += 1
                        // High-HR strength sets contribute small aerobic equivalent; low-HR heavy lifting = 0.
                        if let hr = numeric(set["hr"]?.object?["avg"]), hr >= 120, hr <= 240 {
                            weightedCardioMinutes += 0.5 * max(0, (hr - 115.0) / 65.0)
                        }
                    }
                    // Per-muscle effective sets (matched to per-muscle low targets for 0-100 ratio).
                    let singleEntryWorkout: Object = [
                        "bw": item.w["bw"] ?? .null,
                        "bodyweight": item.w["bodyweight"] ?? .null,
                        "entries": .array([.object(entry)]),
                    ]
                    let eff = sessionEffSets(singleEntryWorkout, anchors, o, c)
                    weeklyMuscleSets += eff.values.reduce(0, +)
                }
            }
        }

        // Normalize muscularLoad against low weekly targets of muscles trained in last 28d (floor 24).
        var refSets = 0.0
        for (slug, defRange) in Stats.defaultTargets where trainedMuscles28d.contains(slug) {
            let t = Stats.target(s, slug, defRange)
            refSets += max(0, t[0])
        }
        let denom = max(24.0, refSets) * 1.25
        let muscularLoad = Int(min(100, max(0, (weeklyMuscleSets / denom) * 100)).rounded())
        let cardioStrain = Int(min(100, max(0, (weightedCardioMinutes / 150.0) * 100)).rounded())

        // Descriptive training zone: nil ACWR -> .unknown; RHR/HRV response feeds ONLY here (skip calibrating).
        let zone: TrainingZone
        if let ratio = summary.global.ratio, ratio.isFinite {
            var offset = 0.0
            let hrvOk = signals?.hrv.map { !$0.calibrating } == true
            let rhrOk = signals?.rhr.map { !$0.calibrating } == true
            let hrvLow = hrvOk && (signals?.hrv?.deltaPct ?? 0) <= -0.12
            let rhrHigh = rhrOk && (signals?.rhr?.deltaBpm ?? 0) >= 5.0
            let hrvHigh = hrvOk && (signals?.hrv?.deltaPct ?? 0) >= 0.05
            let rhrLow = rhrOk && (signals?.rhr?.deltaBpm ?? 0) <= -2.0
            if hrvLow || rhrHigh {
                offset += 0.15
            } else if hrvHigh && rhrLow {
                offset -= 0.05
            }
            let effRatio = ratio + offset
            if effRatio < 0.75 {
                zone = .recovery
            } else if effRatio < 1.15 {
                zone = .optimal
            } else if effRatio <= 1.40 {
                zone = .building
            } else {
                zone = .overreaching
            }
        } else {
            zone = .unknown
        }

        return DualLoad(
            muscularLoad: muscularLoad,
            cardioStrain: cardioStrain,
            weeklyWorkSets: weeklyWorkSets,
            weeklyCardioMinutes: (weeklyCardioMinutes * 10).rounded() / 10,
            zone: zone
        )
    }
}
