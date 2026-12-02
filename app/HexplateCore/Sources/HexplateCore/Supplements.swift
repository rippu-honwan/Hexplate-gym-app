import CryptoKit
import Foundation

/// Daily supplement regimen stored under top-level `supplements: { items: [...] }`.
///
/// Managed conversationally by Hexplate AI Coach (`set_supplement` / `stop_supplement`) and kept
/// with start/stop history so body-composition trends can be correlated against regimen changes.
///
/// Sync note — ponytail: `supplements` is not isolated in `HexMerge`; like `nutritionGoals` and
/// `coachProfile`, it syncs through bundled `sync.js` as a whole-key LWW value via
/// `edited["supplements"]`. Concurrent edits on two devices before syncing resolve whole-key to
/// the newer `edited` timestamp, which is acceptable for low-frequency AI-only updates.
public enum Supplements {
    public typealias Object = [String: JSONValue]

    public static let maxItems = 30
    public static let pruneStoppedAfterDays = 180
    public static let recentStoppedContextDays = 90
    public static let maxNameLength = 60
    public static let maxNoteLength = 160
    public static let maxStartedBackdateDays = 365
    public static let maxDose: Double = 10_000
    public static let maxKcal: Double = 2_000
    public static let maxMacroGrams: Double = 300
    public static let capExceededMessage = "Supplement list cannot exceed 30 items."

    public enum Kind: String, CaseIterable, Codable, Equatable, Sendable {
        case macro
        case performance
        case micronutrient
        case other
    }

    public enum Unit: String, CaseIterable, Codable, Equatable, Sendable {
        case g
        case mg
        case mcg
        case IU
        case ml
        case capsule
        case tablet
        case scoop
    }

    public struct Item: Identifiable, Codable, Equatable, Sendable {
        public var id: String
        public var name: String
        public var dose: Double?
        public var unit: Unit?
        public var kind: Kind
        public var kcal: Double?
        public var protein: Double?
        public var carbs: Double?
        public var fat: Double?
        public var startedOn: String
        public var addedOn: String
        public var stoppedOn: String?
        public var note: String?

        public init(
            id: String,
            name: String,
            dose: Double? = nil,
            unit: Unit? = nil,
            kind: Kind,
            kcal: Double? = nil,
            protein: Double? = nil,
            carbs: Double? = nil,
            fat: Double? = nil,
            startedOn: String,
            addedOn: String? = nil,
            stoppedOn: String? = nil,
            note: String? = nil
        ) {
            self.id = id
            self.name = name
            self.dose = dose
            self.unit = unit
            self.kind = kind
            self.kcal = kcal
            self.protein = protein
            self.carbs = carbs
            self.fat = fat
            self.startedOn = startedOn
            self.addedOn = addedOn ?? startedOn
            self.stoppedOn = stoppedOn
            self.note = note
        }

        /// Earliest day on which macro-kind supplements contribute to nutrition totals.
        /// Backdating `startedOn` supports body-composition correlation without rewriting past macros.
        public var effectiveMacroStart: String {
            max(startedOn, addedOn)
        }

        public var isCurrentlyActive: Bool {
            stoppedOn == nil
        }

        public func isActive(on day: String) -> Bool {
            guard startedOn <= day else { return false }
            if let stoppedOn { return day < stoppedOn }
            return true
        }

        public func countsMacros(on day: String) -> Bool {
            guard kind == .macro, effectiveMacroStart <= day else { return false }
            if let stoppedOn { return day < stoppedOn }
            return true
        }

        public var dailyMacros: Nutrition.Macros {
            guard kind == .macro else { return .zero }
            return Nutrition.Macros(
                kcal: Nutrition.positive(kcal) ?? 0,
                protein: Nutrition.positive(protein) ?? 0,
                carbs: Nutrition.positive(carbs) ?? 0,
                fat: Nutrition.positive(fat) ?? 0
            )
        }

        public var jsonValue: JSONValue {
            var obj: Object = [
                "id": .string(id),
                "name": .string(name),
                "kind": .string(kind.rawValue),
                "startedOn": .string(startedOn),
                "addedOn": .string(addedOn),
            ]
            if let dose, let unit {
                obj["dose"] = .number(dose)
                obj["unit"] = .string(unit.rawValue)
            }
            if kind == .macro {
                if let kcal { obj["kcal"] = .number(kcal) }
                if let protein { obj["protein"] = .number(protein) }
                if let carbs { obj["carbs"] = .number(carbs) }
                if let fat { obj["fat"] = .number(fat) }
            }
            if let stoppedOn { obj["stoppedOn"] = .string(stoppedOn) }
            if let note { obj["note"] = .string(note) }
            return .object(obj)
        }

        /// Canonical digest payload with fixed keys and explicit nulls, matching Python `coach_web`.
        func canonicalDigestValue() -> JSONValue {
            .object([
                "addedOn": .string(addedOn),
                "carbs": (kind == .macro ? carbs : nil).map(JSONValue.number) ?? .null,
                "dose": (dose != nil && unit != nil ? dose : nil).map(JSONValue.number) ?? .null,
                "fat": (kind == .macro ? fat : nil).map(JSONValue.number) ?? .null,
                "id": .string(id),
                "kcal": (kind == .macro ? kcal : nil).map(JSONValue.number) ?? .null,
                "kind": .string(kind.rawValue),
                "name": .string(name),
                "note": note.map(JSONValue.string) ?? .null,
                "protein": (kind == .macro ? protein : nil).map(JSONValue.number) ?? .null,
                "startedOn": .string(startedOn),
                "stoppedOn": stoppedOn.map(JSONValue.string) ?? .null,
                "unit": (dose != nil && unit != nil ? unit : nil).map { .string($0.rawValue) } ?? .null,
            ])
        }
    }

    // MARK: - Sanitization & IDs

    /// Strips Unicode control (`Cc`) and format (`Cf`) characters (including ZWJ / zero-width marks),
    /// converts whitespace/line-breaks to ASCII spaces, collapses runs, and trims.
    /// Mirrors `coach_web.sanitize_supplement_text` identically (Unicode code-point parity).
    public static func sanitizeText(_ raw: String) -> String {
        var scalars = String.UnicodeScalarView()
        scalars.reserveCapacity(raw.unicodeScalars.count)
        let space = Unicode.Scalar(0x20)!
        var lastWasSpace = true
        for scalar in raw.unicodeScalars {
            if scalar == "\r" || scalar == "\n" || scalar == "\t" {
                if !lastWasSpace {
                    scalars.append(space)
                    lastWasSpace = true
                }
                continue
            }
            let cat = scalar.properties.generalCategory
            if cat == .control || cat == .format {
                continue
            }
            if scalar.properties.isWhitespace {
                if !lastWasSpace {
                    scalars.append(space)
                    lastWasSpace = true
                }
                continue
            }
            scalars.append(scalar)
            lastWasSpace = false
        }
        while scalars.last == space {
            scalars.removeLast()
        }
        return String(scalars)
    }

    public static func sanitizeName(_ raw: String) -> String? {
        let cleaned = sanitizeText(raw)
        let count = cleaned.unicodeScalars.count
        guard count >= 1, count <= maxNameLength else { return nil }
        return cleaned
    }

    public static func sanitizeNote(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let cleaned = sanitizeText(raw)
        guard !cleaned.isEmpty else { return nil }
        return cleaned
    }

    public static func makeId() -> String {
        let v = UInt32.random(in: UInt32.min...UInt32.max)
        return String(format: "sup-%08x", v)
    }

    // MARK: - Reading & Aggregation

    /// Reads and normalizes all valid supplement entries from `root["supplements"]["items"]`.
    public static func items(_ root: Object) -> [Item] {
        guard let rawItems = root["supplements"]?.object?["items"]?.arrayValue else { return [] }
        var out: [Item] = []
        var seenIds = Set<String>()
        for raw in rawItems {
            guard let item = parseItem(raw), !seenIds.contains(item.id) else { continue }
            seenIds.insert(item.id)
            out.append(item)
        }
        return out
    }

    /// Active supplements on `day` (`startedOn <= day && (stoppedOn == nil || day < stoppedOn)`).
    public static func active(_ root: Object, on day: String) -> [Item] {
        items(root).filter { $0.isActive(on: day) }
    }

    /// Active macro-bearing supplements whose macros count on `day` (`day >= max(startedOn, addedOn)`).
    public static func countedMacroItems(_ root: Object, on day: String) -> [Item] {
        items(root).filter { $0.countsMacros(on: day) && $0.dailyMacros.isNonZero }
    }

    /// Sum of daily macros contributed by active macro supplements on `day`.
    public static func macros(_ root: Object, on day: String) -> Nutrition.Macros {
        items(root).reduce(.zero) { acc, item in
            guard item.countsMacros(on: day) else { return acc }
            return acc + item.dailyMacros
        }
    }

    /// Encodes `items` into the top-level `supplements` document object.
    public static func encoded(_ items: [Item]) -> JSONValue {
        .object(["items": .array(items.map(\.jsonValue))])
    }

    /// Removes items stopped strictly more than `pruneStoppedAfterDays` (180) days before `today`.
    public static func pruneStopped(_ items: [Item], relativeTo today: String) -> [Item] {
        guard let cutoff = Day.adding(-pruneStoppedAfterDays, to: today) else { return items }
        return items.filter { item in
            guard let stoppedOn = item.stoppedOn else { return true }
            return stoppedOn >= cutoff
        }
    }

    /// Deterministic 16-hex-char SHA-256 digest of normalized `supplements.items` sorted by `id`.
    public static func digest(_ root: Object) -> String {
        digest(items: items(root))
    }

    public static func digest(items: [Item]) -> String {
        let sorted = items.sorted { $0.id < $1.id }
        let payload = JSONValue.array(sorted.map { $0.canonicalDigestValue() })
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let bytes = (try? encoder.encode(payload)) ?? Data()
        let hash = SHA256.hash(data: bytes)
        return hash.prefix(8).map { String(format: "%02x", $0) }.joined()
    }

    /// Formats a compact dose string like `"5 g"` or `"2.5 scoop"`, or `nil` if dose/unit absent.
    public static func formatDose(dose: Double?, unit: Unit?) -> String? {
        guard let dose, let unit, dose.isFinite, dose > 0 else { return nil }
        let formatted: String
        if dose.rounded() == dose && abs(dose) < 1e9 {
            formatted = String(Int(dose))
        } else {
            let rounded = (dose * 100).rounded() / 100
            formatted = String(format: "%g", rounded)
        }
        return "\(formatted) \(unit.rawValue)"
    }

    // MARK: - Private Parsing

    private static func cleanMacro(_ v: Double?, max: Double) -> Double? {
        guard let v, v.isFinite, v >= 0, v <= max else { return nil }
        return v
    }

    private static func parseItem(_ raw: JSONValue) -> Item? {
        guard let obj = raw.object else { return nil }
        guard let rawId = obj["id"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines),
              !rawId.isEmpty, rawId.count <= 64 else { return nil }
        guard let rawName = obj["name"]?.stringValue,
              let name = sanitizeName(rawName) else { return nil }
        guard let kindRaw = obj["kind"]?.stringValue,
              let kind = Kind(rawValue: kindRaw) else { return nil }
        guard let startedOn = obj["startedOn"]?.stringValue,
              Report.valid(startedOn) != nil else { return nil }

        let addedOn: String
        if let rawAdded = obj["addedOn"]?.stringValue, Report.valid(rawAdded) != nil {
            addedOn = rawAdded
        } else {
            addedOn = startedOn
        }

        let stoppedOn: String?
        if let rawStopped = obj["stoppedOn"]?.stringValue, Report.valid(rawStopped) != nil {
            stoppedOn = rawStopped
        } else {
            stoppedOn = nil
        }

        let dose: Double?
        let unit: Unit?
        if let rawDose = obj["dose"]?.numberValue, rawDose.isFinite, rawDose > 0, rawDose <= maxDose,
           let rawUnit = obj["unit"]?.stringValue, let parsedUnit = Unit(rawValue: rawUnit) {
            dose = rawDose
            unit = parsedUnit
        } else {
            dose = nil
            unit = nil
        }

        let kcal: Double?
        let protein: Double?
        let carbs: Double?
        let fat: Double?
        if kind == .macro {
            kcal = cleanMacro(obj["kcal"]?.numberValue, max: maxKcal)
            protein = cleanMacro(obj["protein"]?.numberValue, max: maxMacroGrams)
            carbs = cleanMacro(obj["carbs"]?.numberValue, max: maxMacroGrams)
            fat = cleanMacro(obj["fat"]?.numberValue, max: maxMacroGrams)
        } else {
            kcal = nil
            protein = nil
            carbs = nil
            fat = nil
        }

        let note: String?
        if let cleaned = sanitizeNote(obj["note"]?.stringValue) {
            let capped = cleaned.unicodeScalars.prefix(maxNoteLength)
            let trimmed = String(capped).trimmingCharacters(in: .whitespacesAndNewlines)
            note = trimmed.isEmpty ? nil : trimmed
        } else {
            note = nil
        }

        return Item(
            id: rawId,
            name: name,
            dose: dose,
            unit: unit,
            kind: kind,
            kcal: kcal,
            protein: protein,
            carbs: carbs,
            fat: fat,
            startedOn: startedOn,
            addedOn: addedOn,
            stoppedOn: stoppedOn,
            note: note
        )
    }
}
