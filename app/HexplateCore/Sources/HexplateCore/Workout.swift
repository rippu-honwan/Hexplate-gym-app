import Foundation

// Read-only views of a logged workout. Field names follow the state document;
// only what Hexplate reads is here.
// Reading is lenient the way the JavaScript is: a field of the wrong type reads as absent rather
// than making the whole workout unreadable.

extension KeyedDecodingContainer {
    /// A number, or a numeric string (imports wrote those); anything else is absent.
    func number(_ key: Key) -> Double? {
        if let v = try? decode(Double.self, forKey: key) { return v }
        if let s = try? decode(String.self, forKey: key) { return Double(s.trimmingCharacters(in: .whitespaces)) }
        return nil
    }
    func string(_ key: Key) -> String? { try? decode(String.self, forKey: key) }
    func bool(_ key: Key) -> Bool? { try? decode(Bool.self, forKey: key) }
    /// JavaScript's `!= null`: the key is there with any value but null.
    func present(_ key: Key) -> Bool { contains(key) && (try? decodeNil(forKey: key)) == false }
}

public struct Workout: Decodable, Identifiable, Equatable, Sendable {
    public let id: String
    /// Local day of the session, `YYYY-MM-DD`.
    public let date: String
    /// Milliseconds since 1970.
    public let start: Double?
    public let end: Double?
    public let name: String?
    public let routineId: String?
    /// The body weight checked in for this session.
    public let bodyweight: Double?
    public let entries: [WorkoutEntry]
    /// False for a legacy record that only has its cached volume.
    public let hasEntries: Bool
    /// The volume cached when the workout was saved (`vol`).
    public let savedVolume: Double?
    /// How many personal records the session set.
    public let recordCount: Int

    enum CodingKeys: String, CodingKey {
        case id, date = "d", start, end, name, routineId, bodyweight = "bw", entries, vol, prs
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        date = try c.decode(String.self, forKey: .date)
        start = try? c.decode(Double.self, forKey: .start)
        end = try? c.decode(Double.self, forKey: .end)
        name = c.string(.name)
        routineId = c.string(.routineId)
        bodyweight = c.number(.bodyweight)
        let list = try? c.decode([WorkoutEntry].self, forKey: .entries)
        entries = list ?? []
        hasEntries = list != nil
        savedVolume = c.number(.vol)
        recordCount = (try? c.decode([JSONValue].self, forKey: .prs))?.count ?? 0
    }
}

/// One exercise within a workout.
public struct WorkoutEntry: Decodable, Equatable, Sendable {
    /// The exercise id (catalogue or custom), not unique within a workout.
    public let exerciseId: String
    /// The name saved with the entry, for an exercise that no longer exists.
    public let savedName: String?
    public let sets: [WorkoutSet]
    public let note: String?
    /// Entries sharing a group letter are done as a superset.
    public let supersetGroup: String?
    /// The plan the entry was logged against.
    public let target: Target?

    enum CodingKeys: String, CodingKey {
        case exerciseId = "id", savedName = "n", sets, note, supersetGroup = "sg", target
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        exerciseId = try c.decode(String.self, forKey: .exerciseId)
        savedName = c.string(.savedName)
        sets = (try? c.decode([WorkoutSet].self, forKey: .sets)) ?? []
        note = c.string(.note)
        supersetGroup = c.string(.supersetGroup)
        target = try? c.decode(Target.self, forKey: .target)
    }
}

/// What a routine planned for an exercise, as far as reading a logged set back needs it.
public struct Target: Decodable, Equatable, Sendable {
    public let id: String?
    public let mode: String?
    public let unit: String?
    public let bodyweight: Bool?
    public let side: Bool
    /// "each", "total" or "as": what a dumbbell weight was entered as.
    public let dbLoad: String?
    public let intensifier: String?
    public let assisted: Bool?
    let hasCardioFields: Bool
    let hasTimeFields: Bool
    let hasRepFields: Bool

    enum CodingKeys: String, CodingKey {
        case id, mode, unit, bodyweight, side, dbLoad, intensifier, assisted
        case min, speed, sec, seconds, durationSec, r, reps, actualReps
    }
    enum ModeKey: String, CodingKey { case mode, type }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = c.string(.id)
        mode = c.string(.mode)
        unit = c.string(.unit)
        bodyweight = c.bool(.bodyweight)
        side = c.bool(.side) == true
        // A plain string, or a stamped map { mode, _ts }.
        let load = c.string(.dbLoad)
            ?? (try? c.nestedContainer(keyedBy: ModeKey.self, forKey: .dbLoad))?.string(.mode)
        dbLoad = load.flatMap { ["each", "total", "as"].contains($0) ? $0 : nil }
        intensifier = (try? c.nestedContainer(keyedBy: ModeKey.self, forKey: .intensifier))?.string(.type)
        assisted = c.bool(.assisted)
        hasCardioFields = c.present(.min) || c.present(.speed)
        hasTimeFields = c.present(.sec) || c.present(.seconds) || c.present(.durationSec)
        hasRepFields = c.present(.r) || c.present(.reps) || c.present(.actualReps)
    }
}

/// One logged row. A unilateral set carries a full row per side in `sides`.
public struct WorkoutSet: Decodable, Equatable, Sendable {
    public enum Kind: String, Sendable { case straight, dropset, restpause, myorep }

    public struct Drop: Decodable, Equatable, Sendable {
        public let weight: Double?
        public let reps: Double?
        enum CodingKeys: String, CodingKey { case w, r }
        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            weight = c.number(.w)
            reps = c.number(.r)
        }
    }
    public struct Cluster: Decodable, Equatable, Sendable {
        public let reps: Double?
        public let restSec: Double?
        enum CodingKeys: String, CodingKey { case r, restSec }
        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            reps = c.number(.r)
            restSec = c.number(.restSec)
        }
    }
    public struct HeartRate: Decodable, Equatable, Sendable {
        public let avg: Double?
        public let max: Double?
        enum CodingKeys: String, CodingKey { case avg, max }
        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            avg = c.number(.avg)
            max = c.number(.max)
        }
    }
    /// Relative wrist velocity summary recorded by Apple Watch (`SetSpeed.summary`).
    public struct Velocity: Decodable, Equatable, Sendable {
        public static let maxRepSeries = 30
        public let best: Double
        public let last: Double
        public let loss: Double
        /// Optional per-rep relative speeds normalized against `best` (`0...1`, tail capped at 30).
        public let reps: [Double]

        enum CodingKeys: String, CodingKey { case best, last, loss, reps }
        public init(best: Double, last: Double, loss: Double, reps: [Double] = []) {
            self.best = best
            self.last = last
            self.loss = loss
            self.reps = reps
        }
        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            guard let b = c.number(.best), b > 0, b <= 50,
                  let l = c.number(.last), l >= 0, l <= 50,
                  let ls = c.number(.loss), ls >= 0, ls <= 1 else {
                throw DecodingError.dataCorrupted(.init(codingPath: c.codingPath, debugDescription: "Invalid velocity summary"))
            }
            best = b
            last = l
            loss = ls
            if let rawReps = try? c.decode([Double].self, forKey: .reps),
               rawReps.count >= 4, rawReps.count <= Self.maxRepSeries,
               rawReps.allSatisfy({ $0.isFinite && $0 >= 0 && $0 <= 1 }) {
                reps = rawReps
            } else {
                reps = []
            }
        }

        /// Display-only experimental RIR hint derived strictly from `reps` (requires `>= 5` reps).
        /// Never persisted or written to `rir`/`rpe`/`effort`.
        public var experimentalRIRHint: Int? {
            Self.experimentalRIRHint(normalizedReps: reps)
        }

        public static func experimentalRIRHint(normalizedReps reps: [Double]) -> Int? {
            guard reps.count >= 5 else { return nil }
            let lastTwo = (reps[reps.count - 1] + reps[reps.count - 2]) / 2
            guard lastTwo.isFinite else { return nil }
            let computedLoss = max(0, 1 - lastTwo)
            if computedLoss < 0.15 { return 4 }
            if computedLoss < 0.25 { return 3 }
            if computedLoss < 0.35 { return 2 }
            if computedLoss < 0.45 { return 1 }
            return 0
        }
    }

    public let weight: Double?
    /// For a rest-pause set this is the total over all clusters.
    public let reps: Double?
    /// Timed exercises log seconds instead of reps.
    public let seconds: Double?
    /// Cardio logs minutes and a speed in km/h.
    public let minutes: Double?
    public let speed: Double?
    public let incline: Double?
    public let done: Bool
    public let isWarmup: Bool
    public let kind: Kind
    /// Extra work on top of the main set (drop set only).
    public let drops: [Drop]
    /// The breakdown of `reps` (rest-pause only), never extra volume.
    public let clusters: [Cluster]
    /// Per-side rows of a unilateral set, keyed "L" and "R".
    public let sides: [String: WorkoutSet]
    public let rir: Double?
    public let rpe: Double?
    /// Observable end-of-set effort tag (`"easy" | "slowed" | "limit" | "pain"`). Never set on a warm-up.
    public let stop: String?
    /// Taken to failure. Never true for a warm-up.
    public let failure: Bool
    public let heartRate: HeartRate?
    /// Relative wrist velocity summary from Apple Watch (`vel`).
    public let velocity: Velocity?
    /// Local form-check video reference (`video`).
    public let video: FormVideoRef?
    /// Milliseconds since 1970.
    public let completedAt: Double?
    let mode: String?
    let unit: String?
    let hasCardioFields: Bool
    let hasTimeFields: Bool
    let hasRepFields: Bool

    enum CodingKeys: String, CodingKey {
        case w, r, sec, min, speed, incline, done, phase, warmup, type, drops, clusters, sides
        case rir, rpe, stop, failure, hr, vel, video, at, mode, unit, seconds, durationSec, reps, actualReps
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        weight = c.number(.w)
        reps = c.number(.r)
        seconds = c.number(.sec)
        minutes = c.number(.min)
        speed = c.number(.speed)
        incline = c.number(.incline)
        done = c.bool(.done) == true
        // An explicit phase wins over the legacy warmup boolean.
        if c.present(.phase), c.string(.phase) != "" {
            let token = c.string(.phase)?.trimmingCharacters(in: .whitespaces).lowercased()
            isWarmup = ["warmup", "warm-up", "warm_up"].contains(token)
        } else {
            isWarmup = c.bool(.warmup) == true
        }
        // The extras only count on a row of their own type (dropsOf / clustersOf).
        kind = c.string(.type).flatMap(Kind.init) ?? .straight
        drops = kind == .dropset ? (try? c.decode([Drop].self, forKey: .drops)) ?? [] : []
        clusters = (kind == .restpause || kind == .myorep) ? (try? c.decode([Cluster].self, forKey: .clusters)) ?? [] : []
        sides = (try? c.decode([String: WorkoutSet].self, forKey: .sides)) ?? [:]
        rir = c.number(.rir)
        rpe = c.number(.rpe)
        stop = isWarmup ? nil : c.string(.stop).flatMap { EffortStop(rawValue: $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased())?.rawValue }
        failure = c.bool(.failure) == true && !isWarmup
        heartRate = try? c.decode(HeartRate.self, forKey: .hr)
        velocity = try? c.decode(Velocity.self, forKey: .vel)
        video = (try? c.decode(JSONValue.self, forKey: .video)).flatMap(FormVideos.normalize)
        completedAt = c.number(.at)
        mode = c.string(.mode)
        unit = c.string(.unit)
        hasCardioFields = c.present(.min) || c.present(.speed)
        hasTimeFields = c.present(.sec) || c.present(.seconds) || c.present(.durationSec)
        hasRepFields = c.present(.r) || c.present(.reps) || c.present(.actualReps)
    }

    /// Logged per side: both sides are there.
    public var perSide: (left: WorkoutSet, right: WorkoutSet)? {
        guard let l = sides["L"], let r = sides["R"] else { return nil }
        return (l, r)
    }

    /// Includes a completed side even when its partner is still unchecked.
    public var hasCompletedWork: Bool {
        if let (l, r) = perSide { return l.done || r.done }
        return done
    }
}
