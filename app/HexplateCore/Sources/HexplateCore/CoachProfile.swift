import Foundation

/// Synced AI Coach personality and fitness goal questionnaire stored at `root["coachProfile"]`.
///
/// Sync semantics:
/// - Stored as a single top-level JSON object outside `SyncStamps.ownMerge` and `SyncStamps.perKey`,
///   so `StateDocument.change` stamps `edited["coachProfile"]` and `HexSyncEngine` merges it via
///   whole-key LWW (identical to `nutritionGoals`).
/// - Resetting writes a concrete empty object `{}` rather than deleting the key so the cleared
///   state propagates across devices through whole-key LWW.
/// - ponytail: known cross-device whole-key LWW ceiling — concurrent offline edits on two devices
///   (e.g., an iPhone personality switch at t1 and a Web goals edit at t2) resolve by keeping the
///   newest whole object on sync. Acceptable for single-user profiles without a per-field CRDT.
public enum CoachProfile {
    public typealias Object = [String: JSONValue]

    public static let stateKey = "coachProfile"
    public static let maxFocusMuscles = 3
    public static let maxConstraintsScalars = 240
    public static let minWeeklyDays = 1
    public static let maxWeeklyDays = 7
    public static let minSessionMinutes = 15
    public static let maxSessionMinutes = 180
    public static let sessionMinuteOptions = [30, 45, 60, 75, 90]

    /// Canonical 10 main muscle slugs matching `Balance.defaultTargets` and `server/hexserver/stats.py`.
    public static let validFocusMuscles: [String] = [
        "chest",
        "upper-back",
        "deltoids",
        "biceps",
        "triceps",
        "quadriceps",
        "hamstring",
        "gluteal",
        "calves",
        "abs",
    ]

    private static let validFocusMuscleSet = Set(validFocusMuscles)
    private static let weekdayNames = ["Sun", "Mon", "Tue", "Wed", "Thu", "Fri", "Sat"]

    public enum Personality: String, CaseIterable, Codable, Identifiable, Sendable {
        case encouraging
        case strict
        case gentle
        case analytical

        public var id: String { rawValue }
    }

    public enum PrimaryGoal: String, CaseIterable, Codable, Identifiable, Sendable {
        case hypertrophy
        case fatLoss = "fat_loss"
        case recomp
        case strength
        case generalFitness = "general_fitness"

        public var id: String { rawValue }
    }

    public enum Experience: String, CaseIterable, Codable, Identifiable, Sendable {
        case beginner
        case intermediate
        case advanced

        public var id: String { rawValue }
    }

    /// Stored coach personality and fitness questionnaire preferences.
    public struct Profile: Codable, Equatable, Sendable {
        public var personality: Personality?
        public var primaryGoal: PrimaryGoal?
        public var experience: Experience?
        public var weeklyDays: Int?
        /// Unique sorted weekday indices (`0 = Sun ... 6 = Sat`), independent of `weeklyDays`.
        public var preferredWeekdays: [Int]
        public var sessionMinutes: Int?
        /// Up to 3 unique canonical muscle slugs (`validFocusMuscles`), order preserved.
        public var focusMuscles: [String]
        /// Optional athlete-reported injuries/limitations/notes (<= 240 Unicode scalars).
        public var constraints: String?

        public init(
            personality: Personality? = nil,
            primaryGoal: PrimaryGoal? = nil,
            experience: Experience? = nil,
            weeklyDays: Int? = nil,
            preferredWeekdays: [Int] = [],
            sessionMinutes: Int? = nil,
            focusMuscles: [String] = [],
            constraints: String? = nil
        ) {
            self.personality = personality
            self.primaryGoal = primaryGoal
            self.experience = experience
            self.weeklyDays = weeklyDays.flatMap { (minWeeklyDays...maxWeeklyDays).contains($0) ? $0 : nil }
            self.preferredWeekdays = CoachProfile.normalizeWeekdays(preferredWeekdays)
            self.sessionMinutes = sessionMinutes.flatMap { (minSessionMinutes...maxSessionMinutes).contains($0) ? $0 : nil }
            self.focusMuscles = CoachProfile.normalizeFocusMuscles(focusMuscles)
            self.constraints = CoachProfile.cleanConstraints(constraints)
        }

        public static let empty = Profile()

        /// True when any fitness goal questionnaire field (beyond coaching personality) is populated.
        public var hasGoalQuestionnaire: Bool {
            primaryGoal != nil
                || experience != nil
                || weeklyDays != nil
                || !preferredWeekdays.isEmpty
                || sessionMinutes != nil
                || !focusMuscles.isEmpty
                || constraints != nil
        }

        /// True when neither personality nor any goal questionnaire field is set.
        public var isEmpty: Bool {
            personality == nil && !hasGoalQuestionnaire
        }
    }

    /// Compact wire snapshot included on `CoachContext.Snapshot` when the profile is non-empty.
    /// Omits empty arrays and nil optionals so wire JSON stays minimal and backward-compatible.
    public struct Snapshot: Codable, Equatable, Sendable {
        public let personality: String?
        public let primaryGoal: String?
        public let experience: String?
        public let weeklyDays: Int?
        public let preferredWeekdays: [Int]?
        public let preferredWeekdayNames: [String]?
        public let sessionMinutes: Int?
        public let focusMuscles: [String]?
        public let constraints: String?

        public init(
            personality: String? = nil,
            primaryGoal: String? = nil,
            experience: String? = nil,
            weeklyDays: Int? = nil,
            preferredWeekdays: [Int]? = nil,
            preferredWeekdayNames: [String]? = nil,
            sessionMinutes: Int? = nil,
            focusMuscles: [String]? = nil,
            constraints: String? = nil
        ) {
            self.personality = personality
            self.primaryGoal = primaryGoal
            self.experience = experience
            self.weeklyDays = weeklyDays
            self.preferredWeekdays = preferredWeekdays
            self.preferredWeekdayNames = preferredWeekdayNames
            self.sessionMinutes = sessionMinutes
            self.focusMuscles = focusMuscles
            self.constraints = constraints
        }
    }

    // MARK: - Cleaning & Normalization

    /// Collapses ASCII control-character runs (`0x00...0x1F`, `0x7F`) into a single space, trims
    /// whitespace/newlines, caps at `maxConstraintsScalars` Unicode scalars, and trims again.
    public nonisolated static func cleanConstraints(_ raw: String?) -> String? {
        guard let raw else { return nil }
        var out = String.UnicodeScalarView()
        var inControlRun = false
        for scalar in raw.unicodeScalars {
            let v = scalar.value
            if v <= 0x1F || v == 0x7F {
                if !inControlRun {
                    out.append(UnicodeScalar(0x20)!)
                    inControlRun = true
                }
            } else {
                out.append(scalar)
                inControlRun = false
            }
        }
        let trimmed = String(out).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let scalars = trimmed.unicodeScalars
        let capped = scalars.count <= maxConstraintsScalars
            ? trimmed
            : String(scalars.prefix(maxConstraintsScalars)).trimmingCharacters(in: .whitespacesAndNewlines)
        return capped.isEmpty ? nil : capped
    }

    public nonisolated static func normalizeWeekdays(_ raw: [Int]) -> [Int] {
        var seen = Set<Int>()
        var out: [Int] = []
        for wd in raw where (0...6).contains(wd) {
            if seen.insert(wd).inserted {
                out.append(wd)
            }
        }
        return out.sorted()
    }

    public nonisolated static func normalizeFocusMuscles(_ raw: [String]) -> [String] {
        var seen = Set<String>()
        var out: [String] = []
        for slug in raw {
            let trimmed = slug.trimmingCharacters(in: .whitespacesAndNewlines)
            guard validFocusMuscleSet.contains(trimmed) else { continue }
            if seen.insert(trimmed).inserted {
                out.append(trimmed)
                if out.count >= maxFocusMuscles { break }
            }
        }
        return out
    }

    private nonisolated static func exactInt(_ value: JSONValue?, in range: ClosedRange<Int>) -> Int? {
        guard case .number(let n) = value, let i = Int(exactly: n), range.contains(i) else { return nil }
        return i
    }

    // MARK: - Document Read / Write

    /// Lenient reader for `root["coachProfile"]`: drops unknown or invalid fields and never throws.
    public nonisolated static func read(_ root: Object) -> Profile {
        guard let obj = root[stateKey]?.object else { return .empty }
        let personality = obj["personality"]?.stringValue.flatMap(Personality.init(rawValue:))
        let primaryGoal = obj["primaryGoal"]?.stringValue.flatMap(PrimaryGoal.init(rawValue:))
        let experience = obj["experience"]?.stringValue.flatMap(Experience.init(rawValue:))
        let weeklyDays = exactInt(obj["weeklyDays"], in: minWeeklyDays...maxWeeklyDays)
        let preferredWeekdays: [Int] = {
            guard let arr = obj["preferredWeekdays"]?.arrayValue else { return [] }
            let ints = arr.compactMap { exactInt($0, in: 0...6) }
            return normalizeWeekdays(ints)
        }()
        let sessionMinutes = exactInt(obj["sessionMinutes"], in: minSessionMinutes...maxSessionMinutes)
        let focusMuscles: [String] = {
            guard let arr = obj["focusMuscles"]?.arrayValue else { return [] }
            return normalizeFocusMuscles(arr.compactMap(\.stringValue))
        }()
        let constraints = cleanConstraints(obj["constraints"]?.stringValue)

        return Profile(
            personality: personality,
            primaryGoal: primaryGoal,
            experience: experience,
            weeklyDays: weeklyDays,
            preferredWeekdays: preferredWeekdays,
            sessionMinutes: sessionMinutes,
            focusMuscles: focusMuscles,
            constraints: constraints
        )
    }

    /// Writes `profile` to `root["coachProfile"]` as a concrete JSON object (writing `{}` when empty
    /// so `edited["coachProfile"]` propagates resets cleanly through whole-key LWW in `HexSyncEngine`).
    public nonisolated static func write(_ root: inout Object, _ profile: Profile) {
        var obj: Object = [:]
        if let personality = profile.personality {
            obj["personality"] = .string(personality.rawValue)
        }
        if let primaryGoal = profile.primaryGoal {
            obj["primaryGoal"] = .string(primaryGoal.rawValue)
        }
        if let experience = profile.experience {
            obj["experience"] = .string(experience.rawValue)
        }
        if let days = profile.weeklyDays, (minWeeklyDays...maxWeeklyDays).contains(days) {
            obj["weeklyDays"] = .number(Double(days))
        }
        let weekdays = normalizeWeekdays(profile.preferredWeekdays)
        if !weekdays.isEmpty {
            obj["preferredWeekdays"] = .array(weekdays.map { .number(Double($0)) })
        }
        if let mins = profile.sessionMinutes, (minSessionMinutes...maxSessionMinutes).contains(mins) {
            obj["sessionMinutes"] = .number(Double(mins))
        }
        let muscles = normalizeFocusMuscles(profile.focusMuscles)
        if !muscles.isEmpty {
            obj["focusMuscles"] = .array(muscles.map(JSONValue.string))
        }
        if let note = cleanConstraints(profile.constraints) {
            obj["constraints"] = .string(note)
        }
        root[stateKey] = .object(obj)
    }

    /// Builds a wire `Snapshot` from `profile`, or `nil` when `profile` is completely empty.
    public nonisolated static func snapshot(from profile: Profile) -> Snapshot? {
        let normalized = Profile(
            personality: profile.personality,
            primaryGoal: profile.primaryGoal,
            experience: profile.experience,
            weeklyDays: profile.weeklyDays,
            preferredWeekdays: profile.preferredWeekdays,
            sessionMinutes: profile.sessionMinutes,
            focusMuscles: profile.focusMuscles,
            constraints: profile.constraints
        )
        guard !normalized.isEmpty else { return nil }
        let weekdays = normalized.preferredWeekdays
        let weekdayNamesList: [String]? = weekdays.isEmpty ? nil : weekdays.map { weekdayNames[$0] }
        return Snapshot(
            personality: normalized.personality?.rawValue,
            primaryGoal: normalized.primaryGoal?.rawValue,
            experience: normalized.experience?.rawValue,
            weeklyDays: normalized.weeklyDays,
            preferredWeekdays: weekdays.isEmpty ? nil : weekdays,
            preferredWeekdayNames: weekdayNamesList,
            sessionMinutes: normalized.sessionMinutes,
            focusMuscles: normalized.focusMuscles.isEmpty ? nil : normalized.focusMuscles,
            constraints: normalized.constraints
        )
    }
}
