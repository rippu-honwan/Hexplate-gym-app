import Foundation

/// Parses the QR code a Yamato DF870 body composition analyzer shows after a scan.
/// Payload: `DF870&WT=69.40&BI=24.0&...&SY=2026&SM=11&SD=18&...&` (plain `key=value` pairs).
/// Key meanings were inferred from a sample and confirmed against the device printout.
public enum DF870QR {
    public struct Result: Equatable, Sendable {
        /// Scan day as `YYYY-MM-DD`, nil when the date keys are missing or invalid.
        public let day: String?
        /// Body weight in kg.
        public let weightKg: Double?
        /// Values keyed by `BodyData.compositionFields` ids.
        public let values: [String: Double]
    }

    /// QR key -> (composition field id, divisor applied to the raw value).
    static let fieldMap: [String: (id: String, divisor: Double)] = [
        "BP": ("bodyFat", 1),
        "FB": ("scale-fatMass", 1),
        "VF": ("scale-visceral", 10),
        "WX": ("scale-muscle", 1),
        "BV": ("scale-bone", 1),
        "WV": ("scale-water", 1),
        "SI": ("scale-smi", 1),
        "BI": ("scale-bmi", 1),
        "BL": ("scale-bmr", 1),
        "CP": ("scale-fatArmR", 1),
        "DP": ("scale-fatArmL", 1),
        "EP": ("scale-fatLegR", 1),
        "FP": ("scale-fatLegL", 1),
        "WK": ("scale-muscleArmR", 1),
        "WL": ("scale-muscleArmL", 1),
        "WM": ("scale-muscleLegR", 1),
        "WN": ("scale-muscleLegL", 1),
    ]

    /// Returns nil when the text is not a DF870 payload or carries no usable reading.
    public static func parse(_ text: String) -> Result? {
        let parts = text.trimmingCharacters(in: .whitespacesAndNewlines).split(separator: "&", omittingEmptySubsequences: true)
        guard parts.first.map(String.init) == "DF870" else { return nil }

        var raw: [String: Double] = [:]
        for part in parts.dropFirst() {
            let kv = part.split(separator: "=", maxSplits: 1)
            guard kv.count == 2, let v = Double(kv[1]), v.isFinite else { continue }
            raw[String(kv[0])] = v
        }

        var values: [String: Double] = [:]
        for (key, target) in fieldMap {
            if let v = raw[key], v >= 0 { values[target.id] = v / target.divisor }
        }
        let weight = raw["WT"].flatMap { $0 > 0 ? $0 : nil }
        guard weight != nil || !values.isEmpty else { return nil }

        var day: String?
        if let y = raw["SY"], let m = raw["SM"], let d = raw["SD"] {
            let candidate = String(format: "%04d-%02d-%02d", Int(y), Int(m), Int(d))
            day = Report.valid(candidate) != nil ? candidate : nil
        }
        return Result(day: day, weightKg: weight, values: values)
    }
}
