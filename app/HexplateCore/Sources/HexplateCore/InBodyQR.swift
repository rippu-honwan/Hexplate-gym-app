import Foundation

/// One body composition reading decoded from an analyzer's result QR code.
public struct BodyScanReading: Equatable, Sendable {
    /// Scan day as `YYYY-MM-DD`, nil when the date is missing or invalid.
    public let day: String?
    /// Body weight in kg.
    public let weightKg: Double?
    /// Values keyed by `BodyData.compositionFields` ids.
    public let values: [String: Double]

    /// Reads any supported analyzer QR code; nil when the text belongs to none of them.
    public static func parse(_ text: String) -> BodyScanReading? {
        DF870QR.parse(text) ?? InBodyQR.parse(text)
    }
}

/// Parses the QR code an InBody 270S shows after a scan.
/// Payload: `https://qrcode.inbody.com?IBData=270S-...`, a fixed-width record without field names.
/// No public spec was found. Offsets were inferred from one scan and match InBody's own CSV export
/// of it, so `parse` rejects any record whose readings do not agree with each other.
///
/// Bone mass is left out on purpose: the record only has total mineral.
public enum InBodyQR {
    struct Slice {
        let id: String
        let offset: Int
        let length: Int
        let divisor: Double
    }

    static let slices: [Slice] = [
        Slice(id: "scale-protein", offset: 73, length: 4, divisor: 10),
        Slice(id: "scale-mineral", offset: 85, length: 4, divisor: 100),
        Slice(id: "scale-fatMass", offset: 97, length: 4, divisor: 10),
        Slice(id: "scale-water", offset: 109, length: 4, divisor: 10),
        Slice(id: "scale-fatFree", offset: 121, length: 4, divisor: 10),
        Slice(id: "scale-muscle", offset: 141, length: 4, divisor: 10),
        Slice(id: "scale-bmi", offset: 154, length: 4, divisor: 10),
        Slice(id: "bodyFat", offset: 158, length: 4, divisor: 10),
        Slice(id: "scale-score", offset: 162, length: 3, divisor: 1),
        Slice(id: "scale-bmr", offset: 184, length: 4, divisor: 1),
        Slice(id: "scale-whr", offset: 188, length: 4, divisor: 100),
        Slice(id: "scale-visceral", offset: 200, length: 2, divisor: 1),
        Slice(id: "scale-muscleMass", offset: 323, length: 4, divisor: 10),
        Slice(id: "scale-muscleArmR", offset: 347, length: 4, divisor: 100),
        Slice(id: "scale-muscleArmL", offset: 351, length: 4, divisor: 100),
        Slice(id: "scale-muscleTrunk", offset: 355, length: 4, divisor: 10),
        Slice(id: "scale-muscleLegR", offset: 359, length: 4, divisor: 100),
        Slice(id: "scale-muscleLegL", offset: 363, length: 4, divisor: 100),
        Slice(id: "scale-fatMassArmR", offset: 367, length: 4, divisor: 10),
        Slice(id: "scale-fatMassArmL", offset: 371, length: 4, divisor: 10),
        Slice(id: "scale-fatMassTrunk", offset: 375, length: 4, divisor: 10),
        Slice(id: "scale-fatMassLegR", offset: 379, length: 4, divisor: 10),
        Slice(id: "scale-fatMassLegL", offset: 383, length: 4, divisor: 10),
        Slice(id: "scale-waist", offset: 395, length: 4, divisor: 10),
        Slice(id: "scale-smi", offset: 399, length: 4, divisor: 10),
        Slice(id: "scale-phaseAngle", offset: 412, length: 4, divisor: 10),
    ]

    /// Returns nil when the text is not an InBody 270S payload or its readings are inconsistent.
    public static func parse(_ text: String) -> BodyScanReading? {
        guard let url = URLComponents(string: text.trimmingCharacters(in: .whitespacesAndNewlines)),
              url.host?.lowercased() == "qrcode.inbody.com",
              let data = url.queryItems?.first(where: { $0.name == "IBData" })?.value,
              data.hasPrefix("270S-") else { return nil }
        let record = Array(data.utf8)

        func digits(_ offset: Int, _ length: Int) -> String? {
            guard offset + length <= record.count else { return nil }
            let part = record[offset..<offset + length]
            guard part.allSatisfy({ (48...57).contains($0) }) else { return nil }
            return String(decoding: part, as: UTF8.self)
        }
        func number(_ offset: Int, _ length: Int, _ divisor: Double) -> Double? {
            digits(offset, length).flatMap(Double.init).map { $0 / divisor }
        }

        var values: [String: Double] = [:]
        for s in slices {
            // Zero or non-digits mean the machine did not measure it. The cross-checks below still need theirs.
            guard let v = number(s.offset, s.length, s.divisor), v > 0 else { continue }
            values[s.id] = v
        }
        guard let heightCm = number(50, 4, 10), heightCm > 0,
              let weight = number(125, 4, 10), weight > 0,
              let fatFree = values["scale-fatFree"], let fatMass = values["scale-fatMass"], let bmi = values["scale-bmi"], let smi = values["scale-smi"] else { return nil }

        // Cross-checks cover the front and the tail of the record, so a shifted layout cannot slip through.
        let squaredHeight = heightCm * heightCm / 10_000
        let limbs = ["scale-muscleArmR", "scale-muscleArmL", "scale-muscleLegR", "scale-muscleLegL"].compactMap { values[$0] }.reduce(0, +)
        guard abs(fatFree + fatMass - weight) < 0.15,
              abs(weight / squaredHeight - bmi) < 0.1,
              abs(limbs / squaredHeight - smi) < 0.1 else { return nil }

        var day: String?
        if let y = digits(59, 4), let m = digits(63, 2), let d = digits(65, 2) {
            let candidate = "\(y)-\(m)-\(d)"
            day = Report.valid(candidate) != nil ? candidate : nil
        }
        return BodyScanReading(day: day, weightKg: weight, values: values)
    }
}
