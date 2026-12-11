import Foundation

/// Reference to a local form-check video attached to a single set (`set["video"]`).
/// Video bytes stay strictly on-device in `Application Support/Hexplate/form-videos/`;
/// only this compact metadata ref is stored in `state.json`.
public struct FormVideoRef: Codable, Equatable, Sendable {
    public let id: String
    public let durationSec: Double
    public let thumb: String

    public init(id: String, durationSec: Double, thumb: String) {
        self.id = id
        self.durationSec = durationSec
        self.thumb = thumb
    }
}

/// Pure validation, set helpers, per-exercise timeline index, and orphan-GC reference collector
/// for F9 Form Videos.
public enum FormVideos {
    public typealias Object = [String: JSONValue]

    public static let maxDurationSec: Double = 600
    public static let minDurationSec: Double = 0.1

    /// Validates a `FormVideoRef` JSON value, rejecting path traversal or out-of-range durations.
    public static func normalize(_ v: JSONValue?) -> FormVideoRef? {
        guard let o = v?.object,
              let id = o["id"]?.stringValue,
              isValidId(id),
              case .number(let dur)? = o["durationSec"],
              dur.isFinite, dur >= minDurationSec, dur <= maxDurationSec,
              let thumb = o["thumb"]?.stringValue,
              thumb == "\(id).jpg" else { return nil }
        return FormVideoRef(id: id, durationSec: (dur * 10).rounded() / 10, thumb: thumb)
    }

    public static func isValidId(_ id: String) -> Bool {
        guard id.count >= 8 && id.count <= 64 else { return false }
        return id.unicodeScalars.allSatisfy { s in
            (s.value >= 0x30 && s.value <= 0x39)
                || (s.value >= 0x41 && s.value <= 0x5A)
                || (s.value >= 0x61 && s.value <= 0x7A)
                || s == "_" || s == "-"
        }
    }

    public static func ofSet(_ set: JSONValue?) -> FormVideoRef? {
        normalize(set?.object?["video"])
    }

    public static func jsonValue(_ ref: FormVideoRef) -> JSONValue {
        .object([
            "id": .string(ref.id),
            "durationSec": .number(ref.durationSec),
            "thumb": .string(ref.thumb),
        ])
    }

    public static func setVideo(_ set: inout Object, _ ref: FormVideoRef?) {
        set["video"] = ref.map(jsonValue)
    }

    /// Collects every valid `FormVideoRef.id` referenced across saved `workouts` and `active`.
    /// Passed into `FormVideoStore.sweep(referenced:)` so unreferenced local files older than 24 h
    /// can be reclaimed without deleting active or saved clips.
    public static func referencedIds(in root: Object) -> Set<String> {
        var ids = Set<String>()
        func scanEntries(_ raw: [JSONValue]?) {
            for entry in raw ?? [] {
                for set in entry.object?["sets"]?.arrayValue ?? [] {
                    if let ref = ofSet(set) { ids.insert(ref.id) }
                }
            }
        }
        if let active = root["active"]?.object {
            scanEntries(active["entries"]?.arrayValue)
        }
        for w in root["workouts"]?.arrayValue ?? [] {
            scanEntries(w.object?["entries"]?.arrayValue)
        }
        return ids
    }

    public struct ExerciseClip: Identifiable, Equatable, Sendable {
        public let id: String
        public let workoutId: String
        public let date: String
        public let setLabel: String
        public let rir: Double?
        public let rpe: Double?
        public let velocityLoss: Double?
        public let repSpeeds: [Double]
        public let ref: FormVideoRef

        public init(
            id: String,
            workoutId: String,
            date: String,
            setLabel: String,
            rir: Double?,
            rpe: Double?,
            velocityLoss: Double?,
            repSpeeds: [Double] = [],
            ref: FormVideoRef
        ) {
            self.id = id
            self.workoutId = workoutId
            self.date = date
            self.setLabel = setLabel
            self.rir = rir
            self.rpe = rpe
            self.velocityLoss = velocityLoss
            self.repSpeeds = repSpeeds
            self.ref = ref
        }
    }

    /// All form clips recorded for `exerciseId` across saved `workouts`, newest workout first.
    public static func clips(
        in root: Object,
        exerciseId: String,
        catalog: ExerciseCatalog,
        settings: ProfileSettings
    ) -> [ExerciseClip] {
        let workouts = (root["workouts"]?.arrayValue ?? []).compactMap(\.object).enumerated()
            .compactMap { i, w -> (String, Int, Object)? in
                guard let d = w["d"]?.stringValue, d.count == 10 else { return nil }
                return (d, i, w)
            }
            .sorted { $0.0 != $1.0 ? $0.0 > $1.0 : $0.1 > $1.1 }

        var out: [ExerciseClip] = []
        for (date, _, w) in workouts {
            let wid = w["id"]?.stringValue ?? ""
            for e in (w["entries"]?.arrayValue ?? []).compactMap(\.object) where e["id"]?.stringValue == exerciseId {
                let target = e["target"].flatMap { try? $0.decoded(as: Target.self) }
                for (si, rawSet) in (e["sets"]?.arrayValue ?? []).enumerated() {
                    guard let ref = ofSet(rawSet),
                          let decoded = try? rawSet.decoded(as: WorkoutSet.self) else { continue }
                    let label = SetLabel.text(
                        exerciseId: exerciseId,
                        set: decoded,
                        target: target,
                        catalog: catalog,
                        settings: settings
                    )
                    out.append(ExerciseClip(
                        id: "\(wid)-\(si)-\(ref.id)",
                        workoutId: wid,
                        date: date,
                        setLabel: label,
                        rir: decoded.rir,
                        rpe: decoded.rpe,
                        velocityLoss: decoded.isWarmup ? nil : decoded.velocity?.loss,
                        repSpeeds: decoded.isWarmup ? [] : (decoded.velocity?.reps ?? []),
                        ref: ref
                    ))
                }
            }
        }
        return out
    }
}
