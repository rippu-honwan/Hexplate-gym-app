import Foundation
@testable import HexplateCore

/// Pairs of state documents for the differential test: one document, then two devices' changes to
/// it, so both sides share ids and every merge rule has something to decide. The same seed gives
/// the same pair. Values are mostly what the app writes, with the loose ones JavaScript reads too
/// ("40", "", 1 for true); list keys stay lists, which the JavaScript needs.
struct SyncFuzz {
    typealias Object = [String: JSONValue]
    private var state: UInt64

    init(seed: UInt64) { state = seed &* 0x9E3779B97F4A7C15 &+ 1 }

    // MARK: Chance

    private mutating func next() -> UInt64 {
        state &+= 0x9E3779B97F4A7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
        z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
        return z ^ (z >> 31)
    }
    private mutating func below(_ n: Int) -> Int { Int(next() % UInt64(max(1, n))) }
    private mutating func chance(_ percent: Int) -> Bool { below(100) < percent }
    private mutating func pick<T>(_ values: [T]) -> T { values[below(values.count)] }
    private mutating func some(_ range: ClosedRange<Int>, _ make: (inout SyncFuzz) -> JSONValue) -> JSONValue {
        let n = range.lowerBound + below(range.count)
        return .array((0..<n).map { _ in make(&self) })
    }
    private mutating func subset(_ values: [String]) -> [JSONValue] { values.filter { _ in chance(30) }.map(JSONValue.string) }
    /// An object with each field present `percent` of the time.
    private mutating func object(_ fields: [(String, Int, (inout SyncFuzz) -> JSONValue)]) -> Object {
        var out: Object = [:]
        for (key, percent, make) in fields where chance(percent) { out[key] = make(&self) }
        return out
    }
    private mutating func map(_ keys: [String], _ percent: Int, _ make: (inout SyncFuzz) -> JSONValue) -> JSONValue {
        var out: Object = [:]
        for k in keys where chance(percent) { out[k] = make(&self) }
        return .object(out)
    }

    // MARK: Values

    private static let catalogue: [String] = {
        let all = ExerciseCatalog.builtIn.all
        var ids: [String] = ["0017", "0027", "0293"]
        for eq in Session.barEquipment.keys.sorted() + ["dumbbell", "cable", "body weight", "leverage machine"] {
            ids += all.filter { $0.equipment == eq }.prefix(1).map(\.id)
        }
        ids += all.filter(\.isOneArm).prefix(2).map(\.id)
        ids += all.filter { $0.equipment == "dumbbell" && !$0.isOneArm }.dropFirst().prefix(1).map(\.id)
        ids += all.filter(\.isAssisted).prefix(2).map(\.id)
        return ids
    }()
    private static let customIds = ["c1", "c2", "c3"]
    private static var exerciseIds: [String] { catalogue + customIds + ["x9"] }
    private static let days = ["2026-01-05", "2026-01-06", "2026-02-01", "2026-03-09"]
    private static let routineIds = ["r1", "r2", "r3", "r4"]
    private static let muscles = ["chest", "delts", "Lats", " abs ", "hands", "upper-back", "quads", "glutes", "hip flexors", "cardiovascular system", "nonsense", ""]
    private static let bodyParts = ["chest", "back", "upper legs", "full body", "cardio", "waist", "lower legs", "upper arms", "nowhere"]

    private mutating func exId() -> String { chance(55) ? pick(Array(Self.catalogue.prefix(4)) + Self.customIds) : pick(Self.exerciseIds) }
    /// Now and then followed by a character JavaScript trims (U+2028, U+FEFF) or does not (U+0085).
    private mutating func trailing(_ s: String) -> JSONValue { .string(chance(6) ? s + pick(["\u{85}", "\u{2028}", "\u{FEFF}", "\n"]) : s) }
    private mutating func stamp() -> JSONValue {
        chance(4) ? pick([.string("250"), .null, .number(0), .number(-5), .string("")]) : .number(Double(pick([100, 200, 300, 300, 400, 500, 600])))
    }
    private mutating func weight() -> JSONValue {
        chance(8) ? pick([.string("40"), .string(""), .null, .string("abc"), .number(-5), .string(" 22.5 ")])
            : .number(pick([0, 0.5, 1.25, 2.5, 5, 10, 20, 22.5, 40.25, 45, 60, 100, 137.5]))
    }
    private mutating func count() -> JSONValue { chance(6) ? pick([.string("8"), .null]) : .number(Double(pick([0, 1, 5, 8, 10, 12]))) }
    private mutating func flag() -> JSONValue { chance(10) ? pick([.number(1), .string("true"), .null]) : .bool(chance(70)) }
    private mutating func word() -> JSONValue { .string(pick(["a", "b", "note", "Bench", "x", "lime"])) }
    private mutating func number() -> JSONValue { .number(Double(below(12))) }
    private mutating func day() -> JSONValue { .string(pick(Self.days)) }
    private mutating func muscle() -> JSONValue { trailing(pick(Self.muscles)) }
    private mutating func muscleList() -> JSONValue {
        chance(15) ? pick([muscle(), .null, .string(""), .array([])]) : some(1...3) { $0.muscle() }
    }

    // MARK: Training

    private mutating func drops() -> JSONValue { some(0...2) { f in .object(f.object([("w", 90, { $0.weight() }), ("r", 90, { $0.count() })])) } }

    private mutating func side() -> JSONValue {
        .object(object([
            ("w", 90, { $0.weight() }), ("r", 90, { $0.count() }), ("done", 90, { $0.flag() }), ("rir", 25, { $0.number() }), ("rpe", 20, { $0.number() }),
            ("type", 15, { .string($0.pick(["dropset", "restpause", "straight"])) }), ("drops", 15, { $0.drops() }),
            ("weightOrigin", 10, { .string($0.pick(["manual", "auto"])) }),
        ]))
    }

    private mutating func set() -> JSONValue {
        var s = object([
            ("w", 90, { $0.weight() }), ("r", 85, { $0.count() }), ("done", 90, { $0.flag() }),
            ("phase", 20, { f in f.trailing(f.pick(["work", "warmup", " Warm-Up ", "warm_up", "", "other"])) }),
            ("warmup", 15, { $0.flag() }), ("mode", 15, { f in f.trailing(f.pick(["reps", "time", "cardio", "amrap", "REPS"])) }),
            ("unit", 6, { f in f.trailing(f.pick(["reps", "sec", "min"])) }), ("sec", 8, { $0.number() }), ("min", 5, { $0.number() }),
            ("type", 15, { .string($0.pick(["dropset", "restpause", "straight"])) }), ("drops", 15, { $0.drops() }),
            ("rir", 10, { $0.number() }), ("rpe", 10, { $0.number() }),
        ])
        if chance(14) { s["sides"] = .object(["L": side(), "R": side()]) }
        return .object(s)
    }

    private mutating func target() -> JSONValue {
        .object(object([
            ("mode", 30, { f in f.trailing(f.pick(["reps", "time", "cardio"])) }), ("sets", 60, { $0.number() }), ("reps", 50, { $0.count() }),
            ("weight", 70, { $0.weight() }), ("inc", 35, { $0.weight() }), ("backoffStep", 15, { $0.weight() }),
            ("warmup", 20, { f in f.some(0...2) { g in .object(g.object([("weight", 80, { $0.weight() })])) } }),
            ("pyramidWeight", 12, { f in f.some(0...3) { $0.weight() } }),
            ("dbLoad", 25, { f in f.chance(50) ? .string(f.pick(["each", "total"])) : .object(["mode": .string(f.pick(["each", "total"]))]) }),
            ("side", 15, { $0.flag() }), ("assisted", 8, { $0.flag() }),
        ]))
    }

    private mutating func entry() -> JSONValue {
        let id = exId()
        var e = object([
            ("target", 70, { $0.target() }), ("planned", 10, { $0.target() }), ("topW", 20, { $0.weight() }), ("n", 25, { $0.word() }),
            ("muscleSnapshot", 10, { .object(["muscleWeights": .object(["chest": .number($0.pick([1, 0.4]))])]) }), ("assisted", 5, { $0.flag() }),
            ("mode", 5, { .string($0.pick(["reps", "time"])) }),
        ])
        if chance(97) { e["id"] = chance(4) ? pick([.string(""), .number(0)]) : .string(id) }
        if chance(93) { e["sets"] = some(0...4) { $0.set() } }
        return .object(e)
    }

    private mutating func fieldStamps(_ keys: [String]) -> JSONValue { map(keys, 25) { $0.stamp() } }
    private mutating func undoMarks(_ keys: [String]) -> JSONValue {
        map(keys, 20) { f in
            .array([.number(Double(f.pick([0, 100, 200]))), .number(Double(f.pick([300, 400, 700]))), .number(Double(f.pick([200, 300, 400, 500, 600])))])
        }
    }

    private mutating func media() -> JSONValue {
        some(0...2) { f in .object(f.object([("hash", 85, { .string($0.pick(["h1", "h2", "h3", ""])) }), ("kind", 50, { $0.word() })])) }
    }

    private mutating func workout() -> JSONValue {
        let keys = ["name", "entries", "vol", "bw", "note", "end"]
        var w = object([
            ("start", 85, { $0.number() }), ("end", 60, { $0.stamp() }), ("_ts", 75, { $0.stamp() }),
            ("name", 60, { $0.word() }), ("note", 20, { $0.word() }), ("bw", 15, { $0.weight() }),
            ("vol", 40, { f in f.chance(80) ? .number(Double(f.below(5000))) : .string("12") }),
            ("media", 15, { $0.media() }), ("prs", 15, { f in .array(f.subset(Array(Self.catalogue.prefix(3)) + Self.customIds)) }),
            ("_f", 20, { $0.fieldStamps(keys) }), ("_u", 12, { $0.undoMarks(keys) }),
        ])
        if chance(90) { w["id"] = chance(4) ? .number(7) : .string(pick(["w1", "w2", "w3", "w4", "w5", "w6", "7"])) }
        // Always dated, as the app writes them: without a date the date order is not an order,
        // and JavaScript leaves what a sort then gives to the engine running it.
        w["d"] = day()
        w["entries"] = some(0...3) { $0.entry() }
        return .object(w)
    }

    private mutating func slot() -> JSONValue {
        var c = object([("weight", 60, { $0.weight() }), ("inc", 30, { $0.weight() }), ("backoffStep", 10, { $0.weight() }),
                        ("subs", 20, { f in .array(f.subset(Array(Self.catalogue.prefix(3)) + Self.customIds)) }),
                        ("mode", 15, { .string($0.pick(["reps", "time"])) })])
        c["id"] = .string(exId())
        return .object(c)
    }

    private mutating func routine() -> JSONValue {
        let keys = ["name", "ex", "color"]
        var r = object([("_ts", 70, { $0.stamp() }), ("name", 80, { $0.word() }), ("color", 20, { $0.word() }),
                        ("ex", 85, { f in f.some(0...3) { $0.slot() } }), ("_f", 25, { $0.fieldStamps(keys) }), ("_u", 15, { $0.undoMarks(keys) })])
        if chance(93) { r["id"] = .string(pick(Self.routineIds)) }
        return .object(r)
    }

    private mutating func custom() -> JSONValue {
        var c = object([
            ("custom", 80, { $0.flag() }), ("n", 80, { $0.word() }), ("bp", 60, { .string($0.pick(Self.bodyParts)) }), ("tg", 35, { $0.muscle() }),
            ("mg", 20, { $0.muscle() }), ("sm", 30, { $0.muscleList() }), ("muscleGroups", 8, { $0.muscleList() }), ("muscles", 8, { $0.muscleList() }),
            ("targetMuscles", 6, { $0.muscleList() }), ("primaries", 10, { $0.muscleList() }), ("primaryMuscles", 5, { $0.muscleList() }),
            ("primary", 5, { $0.muscleList() }), ("secondaries", 8, { $0.muscleList() }), ("secondaryMuscles", 5, { $0.muscleList() }),
            ("secondary", 5, { $0.muscleList() }),
            ("muscleWeights", 12, { f in f.map(["chest", "abs", "biceps", "gluteal", "hands"], 40) { g in .number(g.pick([0, 0.4, 1, 2, -1])) } }),
            ("muscleSnapshot", 12, { f in .object(f.object([("muscleWeights", 60, { _ in .object(["calves": .number(1)]) }), ("bp", 40, { _ in .string("upper legs") }),
                                                            ("primaries", 30, { $0.muscleList() }), ("muscles", 30, { $0.muscleList() })])) }),
            ("_ts", 60, { $0.stamp() }), ("_f", 12, { $0.fieldStamps(["n", "bp", "tg"]) }),
        ])
        c["id"] = .string(pick(Self.customIds))
        return .object(c)
    }

    private mutating func named(_ ids: [String]) -> JSONValue {
        var o = object([("_ts", 60, { $0.stamp() }), ("name", 80, { $0.word() }), ("_f", 20, { $0.fieldStamps(["name"]) })])
        o["id"] = .string(pick(ids))
        return .object(o)
    }

    // MARK: Body

    private mutating func reading() -> JSONValue {
        .object(object([
            ("id", 94, { f in f.chance(85) ? .string(f.pick(["0", "a", "b", "c"])) : .number(0) }), ("w", 94, { $0.weight() }),
            ("at", 70, { f in f.trailing(f.pick(["07:00", "7:05", "21:30", "25:00", "", " 08:15 ", "bad"])) }), ("t", 85, { $0.stamp() }),
            ("src", 20, { $0.flag() }),
        ]))
    }

    private mutating func weighDay() -> JSONValue {
        var d = object([("w", 85, { $0.weight() }), ("t", 80, { $0.stamp() }), ("src", 15, { .string($0.pick(["health", ""])) }),
                        ("ins", 45, { f in f.some(0...3) { $0.reading() } }), ("gone", 15, { f in f.map(["0", "a", "b"], 40) { $0.stamp() } })])
        if chance(97) { d["d"] = day() }
        return .object(d)
    }

    // MARK: Coach, calendar, challenges

    private mutating func coach() -> JSONValue {
        let big = chance(3)
        let line = { (f: inout SyncFuzz) -> JSONValue in
            var o = f.object([("at", 90, { $0.stamp() }), ("kind", 40, { .string($0.pick(["apply", "revert", "note"])) }),
                              ("snap", 20, { .string($0.pick(["s1", "s2", "300|p1"])) }), ("proposalId", 30, { .string($0.pick(["p1", "p2"])) })])
            if f.chance(80) { o["id"] = .string("m\(f.below(70))") }
            o["text"] = .string(big ? String(repeating: f.pick(["a", "\u{1F600}", "\"", "\n"]), count: 4000 + f.below(4000)) : f.pick(["hi", "ok", "\u{4E2D}"]))
            return .object(o)
        }
        let snapshot = { (f: inout SyncFuzz) -> JSONValue in
            .object(f.object([("id", 50, { .string($0.pick(["s1", "s2", "s3", "s4", "s5"])) }), ("at", 90, { $0.stamp() }),
                              ("proposalId", 60, { .string($0.pick(["p1", "p2"])) })]))
        }
        return .object(object([
            ("chat", 80, { f in f.some(0...(big ? 40 : 30), line) }), ("log", 70, { f in f.some(0...(big ? 20 : 35), line) }),
            ("snapshots", 60, { f in f.some(0...4, snapshot) }), ("consent", 30, { $0.flag() }),
        ]))
    }

    private mutating func advent() -> JSONValue {
        .object(object([
            ("year", 92, { f in f.pick([.number(2025), .number(2026), .string("2026"), .number(1999), .number(2026.5)]) }),
            ("opened", 80, { f in f.some(0...5) { g in g.pick([.number(1), .number(2), .number(10), .number(24), .number(25), .string("3")]) } }),
            ("done", 70, { f in f.some(0...4) { g in g.pick([.number(1), .number(2), .number(10), .number(11)]) } }),
        ]))
    }

    private mutating func challenges() -> JSONValue {
        map(["2026-01", "2026-02", "2026-13", "bad"], 45) { f in
            .object(f.object([
                ("picked", 85, { g in g.some(0...4) { h in
                    .object(h.object([("id", 92, { i in i.pick([.string("vol"), .string("sets"), .string("days"), .string("pr"), .string("Bad"), .bool(true)]) }),
                                      ("n", 92, { i in i.pick([.number(3), .number(12.5), .number(0), .string("5"), .number(2e7)]) }),
                                      ("u", 30, { .string($0.pick(["kg", "lb", "g"])) })]))
                } }),
                ("done", 50, { g in g.some(0...3) { h in .string(h.pick(["vol", "sets", "days", "pr", "Bad"])) } }),
                ("at", 80, { $0.stamp() }),
            ]))
        }
    }

    // MARK: The document

    private static let editKeys = ["restSec", "theme", "week.mon", "week.tue", "dayPlan.2026-01-05", "routineOrder", "barWeights.0017", "exNotes.c1",
                                   "modules.food", "programmes.p1", "targetW", "unknown.x", "workouts", "meals", "coach"]
    private static var stampedValueKeys: [String] { Array(catalogue.prefix(4)) + customIds + days.prefix(2) }

    private typealias Field = (name: String, percent: Int, make: (inout SyncFuzz) -> JSONValue)

    private static var fields: [Field] {
        let ids = Array(catalogue.prefix(6)) + customIds
        var out: [Field] = [
            ("_ts", 85, { $0.stamp() }), ("_rev", 20, { $0.number() }), ("_wid", 20, { $0.word() }),
            ("unit", 60, { f in .string(f.pick(["kg", "lb", "kg", "lb", "st"])) }),
            ("unitSet", 25, { f in .object(f.object([("at", 90, { $0.stamp() }), ("convert", 35, { .bool($0.chance(40)) })])) }),
            ("workouts", 95, { f in f.some(0...5) { $0.workout() } }),
            ("routines", 80, { f in f.some(0...4) { $0.routine() } }),
            ("customEx", 70, { f in f.some(0...3) { $0.custom() } }),
            ("equipProfiles", 30, { f in f.some(0...3) { $0.named(["e1", "e2", "e3"]) } }),
            ("gymCards", 30, { f in f.some(0...3) { $0.named(["g1", "g2", "g3"]) } }),
            ("bodyweight", 75, { f in f.some(0...4) { $0.weighDay() } }),
            ("measurements", 30, { f in f.some(0...3) { $0.weighDay() } }),
            ("bwDaily", 40, { .string($0.pick(["first", "avg", "last", "other"])) }),
            ("favEx", 40, { f in .array(f.subset(ids)) }),
            ("exWeights", 65, { f in f.map(ids, 35) { g in
                g.chance(85) ? .object(g.object([("w", 90, { $0.weight() }), ("d", 70, { $0.day() })])) : g.weight()
            } }),
            ("exNotes", 30, { f in f.map(ids, 25) { $0.word() } }),
            ("barWeights", 40, { f in f.map(ids, 35) { g in g.chance(60) ? .number(g.pick([0, 9, 10, 15, 20, 25, 45, 55, -1])) : g.weight() } }),
            ("barDefaults", 25, { f in .object(["kg": f.map(["barbell", "ez barbell", "smith machine"], 50) { g in .number(g.pick([0, 15, 20])) },
                                                "lb": f.map(["barbell", "ez barbell", "trap bar"], 50) { g in .number(g.pick([33, 45])) }]) }),
            ("exAliases", 20, { f in f.map(ids, 20) { $0.word() } }),
            ("programmes", 25, { f in f.map(["p1", "p2"], 60) { g in
                .object(["weeks": g.some(0...2) { h in
                    .object(h.object([("t", 85, { i in i.map(ids + ids.map { "r1:" + $0 } + ["r2:x9"], 18) { $0.number() } }), ("label", 30, { $0.word() })]))
                }])
            } }),
            ("modules", 25, { f in f.map(["food", "plates", "coach"], 50) { $0.flag() } }),
            ("exUnit", 30, { f in f.map(ids, 30) { g in
                let u = g.pick(["kg", "lb", "st"])
                return g.chance(60) ? .string(u) : .object(g.object([("unit", 90, { _ in .string(u) }), ("_ts", 80, { $0.stamp() })]))
            } }),
            ("exMerged", 30, { f in f.map(Self.customIds + Array(Self.catalogue.prefix(3)), 30) { g in
                .object(g.object([("into", 88, { h in .string(h.pick(Self.customIds + Array(Self.catalogue.prefix(3)) + ["x9", ""])) }), ("_ts", 85, { $0.stamp() })]))
            } }),
            ("week", 40, { f in f.map(["mon", "tue", "wed"], 50) { $0.word() } }),
            ("dayPlan", 30, { f in f.map(Self.days, 35) { $0.word() } }),
            ("restSec", 40, { $0.number() }), ("theme", 30, { $0.word() }), ("routineOrder", 8, { $0.number() }),
            ("targetW", 25, { $0.weight() }),
            ("rateGoal", 20, { f in .object(f.object([("by", 90, { .string($0.pick(["w", "pct"])) }), ("lo", 80, { $0.weight() }), ("hi", 80, { $0.weight() })])) }),
            ("accent", 20, { f in f.pick([.string("lime"), .string("deep-sea"), .string("Bad Colour"), .number(3)]) }),
            ("accentCustom", 15, { f in f.chance(60) ? f.trailing(f.pick(["#AbCdEf", " #123456 ", "#12"])) : .number(1) }),
            ("edited", 55, { f in f.map(Self.editKeys, 25) { $0.stamp() } }),
            ("undone", 30, { $0.undoMarks(Self.editKeys) }),
            ("deleted", 40, { f in .object(f.object([
                ("workouts", 60, { g in g.map(["w1", "w2", "w3", "7", "2026-01-05|3"], 30) { $0.stamp() } }),
                ("routines", 35, { g in g.map(Self.routineIds, 25) { $0.stamp() } }),
                ("customEx", 25, { g in g.map(Self.customIds, 25) { $0.stamp() } }),
                ("bodyweight", 25, { g in g.map(Self.days, 30) { h in .number(h.pick([-300, -100, 100, 300, 500])) } }),
                ("measurements", 10, { g in g.map(Self.days, 30) { $0.stamp() } }),
                ("gymCards", 10, { g in g.map(["g1", "g2"], 40) { $0.stamp() } }),
                ("equipProfiles", 10, { g in g.map(["e1", "e2"], 40) { $0.stamp() } }),
                ("favEx", 20, { g in g.map(ids, 20) { $0.stamp() } }),
            ])) }),
            ("coach", 25, { $0.coach() }),
            ("advent", 20, { $0.advent() }),
            ("challenges", 20, { $0.challenges() }),
            ("active", 12, { f in .object(["entries": f.some(0...2) { $0.entry() }, "vol": f.number()]) }),
        ]
        for name in ["balanceOverrides", "loadKind", "plates", "dbLoad", "dumbbells", "stackWeights", "dayNotes", "dayPhotos"] {
            out.append((name, 18, { f in f.map(Self.stampedValueKeys, 25) { g in
                g.chance(80) ? .object(g.object([("_ts", 85, { $0.stamp() }), ("v", 85, { $0.word() })])) : g.word()
            } }))
        }
        return out
    }

    private mutating func document() -> Object {
        var out: Object = [:]
        for field in Self.fields where chance(field.percent) { out[field.name] = field.make(&self) }
        return out
    }

    // MARK: Two devices' changes

    /// A small change somewhere inside a value; containers keep their kind.
    private mutating func nudge(_ v: JSONValue, _ percent: Int) -> JSONValue {
        switch v {
        case .object(let o):
            var out = o
            for k in o.keys.sorted() {
                if chance(percent / 3) && k != "id" && k != "d" { out[k] = nil; continue }
                out[k] = nudge(o[k]!, percent)
            }
            return .object(out)
        case .array(let a):
            var out = a.map { nudge($0, percent) }
            if !out.isEmpty && chance(percent) { out.remove(at: below(out.count)) }
            if !out.isEmpty && chance(percent / 2) { out.append(nudge(out[below(out.count)], 60)) }
            if out.count > 1 && chance(percent / 2) { out.swapAt(below(out.count), below(out.count)) }
            return .array(out)
        case .number(let n):
            return chance(percent) ? .number(n + pick([-100, -1, 1, 100])) : v
        case .bool(let b):
            return chance(percent) ? .bool(!b) : v
        default:
            return v
        }
    }

    private mutating func device(from base: Object) -> Object {
        var out = base
        for field in Self.fields {
            if chance(18) {
                out[field.name] = chance(field.percent) ? field.make(&self) : nil
            } else if let v = out[field.name], chance(30), !["unit", "bwDaily"].contains(field.name) {
                out[field.name] = nudge(v, 12)
            }
        }
        // One workout edited later, as a note change does: the entries stay as they were.
        if var workouts = out["workouts"]?.arrayValue, !workouts.isEmpty, chance(30) {
            let i = below(workouts.count)
            if var w = workouts[i].object {
                w["_ts"] = .number(Double(pick([350, 650, 900])))
                w["note"] = word()
                workouts[i] = .object(w)
                out["workouts"] = .array(workouts)
            }
        }
        return out
    }

    mutating func pair() -> (local: Object, server: Object) {
        let base = document()
        var local = device(from: base), server = device(from: base)
        // One device switched units and kept the same history, per-side rows included.
        if chance(12) {
            let to: JSONValue = .string(HexSyncEngine.unit(base) == "kg" ? "lb" : "kg")
            local = HexSyncEngine.inUnit(of: ["unit": to], base).mapValues(HexSyncEngine.written)
            local["unitSet"] = .object(["at": .number(900)])
            local["_ts"] = stamp()
            server = device(from: base)
            if var workouts = local["workouts"]?.arrayValue, !workouts.isEmpty, var w = workouts[0].object {
                w["_ts"] = .number(950)
                workouts[0] = .object(w)
                local["workouts"] = .array(workouts)
            }
        }
        // A reset on one side, with or without the names of what it removed.
        if chance(9) {
            var reset = chance(50) ? local : server
            reset["resetAt"] = .number(Double(pick([150, 250, 350, 450])))
            if chance(50) {
                reset["resetIds"] = .object(object([
                    ("workouts", 70, { .array($0.subset(["w1", "w2", "w3", "7"])) }), ("routines", 40, { .array($0.subset(Self.routineIds)) }),
                    ("bodyweight", 40, { .array($0.subset(["2026-01-05|100", "2026-01-06|300", "2026-02-01|"])) }),
                    ("favEx", 30, { .array($0.subset(Self.catalogue)) }), ("exNotes", 30, { .array($0.subset(Self.customIds)) }),
                    ("plates", 20, { .array($0.subset(Self.customIds)) }),
                ]))
            }
            if chance(50) { local = reset } else { server = reset }
            if chance(15) { local["resetAt"] = reset["resetAt"]; server["resetAt"] = reset["resetAt"] }
        }
        if chance(2) { overflow(&local, &server) }
        if chance(3) { mergedIntoOwn(&local, &server) }
        if chance(6) { undoneField(&local, &server) }
        if chance(5) { oppositeMerges(&local, &server) }
        if chance(5) { timedWeighIns(&local, &server) }
        if chance(6) { looseValues(&local, &server) }
        if chance(5) { oldRecords(&local, &server) }
        if chance(4) { rewrittenEntries(&local, &server) }
        return (local, server)
    }

    // MARK: Limits that chance alone does not reach

    /// A coach history over its size limit, or more removal records than are kept.
    private mutating func overflow(_ local: inout Object, _ server: inout Object) {
        if chance(50) {
            let long = { (f: inout SyncFuzz, id: Int) -> JSONValue in
                .object(["id": .string("\(id)"), "at": .number(Double(1000 + f.below(50))),
                         "text": .string(String(repeating: f.pick(["a", "\u{1F600}", "\"", "\n", "\u{1}"]), count: f.pick([100, 3000, 9000])))])
            }
            for (field, count) in [("chat", chance(50) ? 45 : 6), ("log", 30), ("snapshots", 5)] {
                var coach = local["coach"]?.object ?? [:]
                coach[field] = .array((0..<count).map { long(&self, $0) })
                local["coach"] = .object(coach)
            }
            if server["coach"] == nil { server["coach"] = .object([:]) }
        } else {
            let records = { (f: inout SyncFuzz, from: Int) -> JSONValue in
                var out: Object = [:]
                for i in from..<(from + 3200) { out["e\(i)"] = .number(Double(f.pick([-300, 100, 200, 300]))) }
                return .object(["favEx": .object(out)])
            }
            local["deleted"] = records(&self, 0)
            server["deleted"] = records(&self, 2500)
        }
    }

    /// An exercise merged into one of your own whose listed muscles name nothing drawable.
    private mutating func mergedIntoOwn(_ local: inout Object, _ server: inout Object) {
        let from = Self.catalogue[0]
        var own: Object = ["id": .string("c1"), "custom": .bool(true), "bp": .string(pick(Self.bodyParts))]
        if chance(70) {
            own["tg"] = .string("delts")
            own[pick(["muscles", "muscleGroups", "targetMuscles"])] = .array([.string("nonsense")])
        } else {
            own["muscleSnapshot"] = .object(["muscles": .array([muscle()]), "bp": .string(pick(Self.bodyParts))])
        }
        local["customEx"] = .array([.object(own)])
        local["exMerged"] = .object([from: .object(["into": .string("c1"), "_ts": .number(990)])])
        server["workouts"] = .array((server["workouts"]?.arrayValue ?? []) + [.object([
            "id": .string("merged"), "d": day(), "entries": .array([.object(["id": .string(from), "sets": .array([set()])])]),
        ])])
    }

    private func appending(_ doc: inout Object, _ field: String, _ items: [JSONValue]) {
        doc[field] = .array((doc[field]?.arrayValue ?? []) + items)
    }

    /// A field changed on one device, changed on the other and then undone there.
    private mutating func undoneField(_ local: inout Object, _ server: inout Object) {
        let mine = pick([250, 300, 450.0]), undone = pick([500, 600.0]), from = pick([100, 200, 350.0]), to = pick([400, 480, 700.0])
        for (field, id) in [("routines", "undo-r"), ("workouts", "undo-w")] {
            let changed: Object = ["id": .string(id), "d": day(), "name": word(), "note": word(), "_ts": .number(mine), "_f": .object(["name": .number(mine)])]
            var reverted = changed
            reverted["name"] = chance(80) ? word() : nil
            reverted["_ts"] = .number(undone)
            reverted["_f"] = .object(["name": .number(undone)])
            reverted["_u"] = .object(["name": .array([.number(from), .number(to), .number(undone)])])
            let first = chance(50)
            appending(&local, field, [.object(first ? changed : reverted)])
            appending(&server, field, [.object(first ? reverted : changed)])
        }
    }

    /// Each device merged one exercise into the other: the order they are listed in decides.
    private mutating func oppositeMerges(_ local: inout Object, _ server: inout Object) {
        let ids = ["3", "12", Self.catalogue[1], "c1", "c2", "10"]
        let a = pick(ids), b = pick(ids.filter { $0 != a }), c = pick(ids.filter { $0 != a && $0 != b })
        local["exMerged"] = .object([a: .object(["into": .string(b), "_ts": stamp()])])
        var theirs: Object = [b: .object(["into": .string(chance(70) ? a : c), "_ts": stamp()])]
        if chance(30) { theirs[c] = .object(["into": .string(a), "_ts": stamp()]) }
        server["exMerged"] = .object(theirs)
        let entries = [a, b, c].map { JSONValue.object(["id": .string($0), "n": .string($0), "sets": .array([set()])]) }
        appending(&server, "workouts", [.object(["id": .string("opposite"), "d": day(), "prs": .array([.string(a), .string(b)]), "entries": .array(entries)])])
        appending(&local, "routines", [.object(["id": .string("opposite-r"), "ex": .array([a, b].map { .object(["id": .string($0), "subs": .array([.string(c), .string(a)])]) })])])
    }

    /// Weigh-ins stamped with a real time on their own day, from before and after several a day.
    private mutating func timedWeighIns(_ local: inout Object, _ server: inout Object) {
        let ms = 1_767_000_000_000 + Double(below(1_000_000)) * 10_000
        let c = Calendar(identifier: .gregorian).dateComponents([.year, .month, .day], from: Date(timeIntervalSince1970: ms / 1000))
        let day = JSONValue.string(String(format: "%d-%02d-%02d", c.year!, c.month!, c.day!))
        appending(&local, "bodyweight", [.object(["d": day, "w": weight(), "t": .number(ms), "src": chance(30) ? .string("health") : .null])])
        let readings: JSONValue = .array([.object(["id": .string("a"), "w": weight(), "at": .string("08:00"), "t": .number(ms - pick([-60_000, 60_000.0]))])])
        var other: Object = ["d": day, "w": weight(), "t": .number(ms + pick([-1, 0, 1.0])), "ins": chance(75) ? readings : .array([])]
        if chance(25) { other["gone"] = .object(["0": .number(ms + 5), "a": .number(pick([0, ms]))]) }
        appending(&server, "bodyweight", [.object(other)])
    }

    /// Values of a type the app does not write but JavaScript still reads.
    private mutating func looseValues(_ local: inout Object, _ server: inout Object) {
        let odd: [JSONValue] = [.string("ab"), .array([.string("x"), .null]), .bool(true), .number(3), .null]
        for field in ["exNotes", "plates", "programmes", "modules", "dayNotes"] where chance(35) { local[field] = pick(odd) }
        for field in ["resetAt", "_ts"] where chance(8) { server[field] = pick([.bool(true), .array([]), .string("Infinity"), .string("0x1F4")]) }
        if chance(40) { appending(&local, "favEx", [.null, .number(3), .bool(true), .null]) }
        if chance(40) { server["exWeights"] = .object(["c1": .object(["w": pick(odd)]), "c2": pick(odd)]) }
        if chance(25) { local["resetAt"] = .number(300); local["resetIds"] = .array([.string("w1")]) }
    }

    /// Entries from before sets were logged one by one: only `topW`, some on assistance machines.
    private mutating func oldRecords(_ local: inout Object, _ server: inout Object) {
        let assisted = Self.catalogue.first { ExerciseCatalog.builtIn[$0]?.isAssisted == true } ?? "0017"
        var entries: [JSONValue] = []
        for id in [assisted, Self.catalogue[1], "c1"] {
            let rows: [JSONValue] = [.object(["done": .bool(true), "w": pick([.string("abc"), .number(0), .number(30)]), "r": .number(8)])]
            var e: Object = ["id": .string(id), "topW": weight(), "sets": .array(chance(60) ? rows : [])]
            if chance(30) { e["id"] = nil; e[pick(["assisted", "eq"])] = pick([.bool(true), .bool(false), .string("leverage machine")]); e["n"] = .string("Assisted pull") }
            if chance(20) { e["target"] = .object(["assisted": .bool(chance(50))]) }
            entries.append(.object(e))
        }
        let w = { (ts: Double, entries: [JSONValue]) -> JSONValue in
            .object(["id": .string("old"), "d": .string("2026-01-05"), "_ts": .number(ts), "entries": .array(entries)])
        }
        appending(&local, "workouts", [w(700, entries)])
        appending(&server, "workouts", [w(pick([650, 700, 800.0]), Array(entries.dropLast()))])
        local["exWeights"] = .object([assisted: .object(["w": weight()]), Self.catalogue[1]: .object(["w": weight()])])
    }

    /// A unit switch leaves per-side rows equal in value to the other device's but written in
    /// another key order, and that device's later Undo decides which copy's entries are kept.
    private mutating func rewrittenEntries(_ local: inout Object, _ server: inout Object) {
        let side: JSONValue = .object(["w": .number(20), "r": .number(8), "done": .bool(true), "rir": .number(2)])
        let rows: JSONValue = .array([.object(["sides": .object(["L": side, "R": side])])])
        let id = Self.catalogue[1]
        let old: Object = ["id": .string("rewritten"), "d": .string("2026-01-05"), "entries": .array([.object(["id": .string(id), "sets": rows])])]
        var switched = HexSyncEngine.inUnit(of: ["unit": .string("lb")], ["workouts": .array([.object(old)])])
        guard var new = switched["workouts"]?.arrayValue?.first?.object else { return }
        var kept = new
        // What the switched device holds after a round trip: the same values, keys sorted.
        kept["_ts"] = .number(pick([400, 800.0]))
        new["_ts"] = .number(600)
        new["entries"] = old["entries"]
        let at = pick([300, 500.0])
        if chance(70) { kept["_f"] = .object(["entries": .number(at)]) }
        if chance(70) {
            new["_f"] = .object(["entries": .number(500)])
            new["_u"] = .object(["entries": .array([.number(pick([100, 350])), .number(pick([450, 700])), .number(500)])])
        }
        switched["unit"] = .string("lb")
        local["unit"] = .string("lb")
        local["unitSet"] = .object(["at": .number(900)])
        server["unit"] = .string("kg")
        server["unitSet"] = nil
        local["workouts"] = .array((local["workouts"]?.arrayValue ?? []) + [.object(kept)])
        server["workouts"] = .array((server["workouts"]?.arrayValue ?? []) + [.object(new)])
        local["exWeights"] = .object([id: .object(["w": .number(pick([10, 200]))])])
        server["exWeights"] = .object([id: .object(["w": .number(pick([10, 90]))])])
    }
}
