import CryptoKit
import Foundation

/// Daily supplement regimen stored under top-level `supplements: { items: [...] }`.
///
/// Supports both manual management on iPhone and conversational management via Hexplate AI Coach
/// (`set_supplement` / `stop_supplement`), keeping start/stop history so body-composition trends
/// can be correlated against regimen changes.
///
/// Sync notes — ponytail:
/// 1. `supplements` is not isolated in `HexMerge`; like `nutritionGoals` and `coachProfile`, it
///    syncs through `HexSyncEngine` as a whole-key LWW value via `edited["supplements"]`.
///    Concurrent edits on two devices before syncing resolve whole-key to the newer `edited`
///    timestamp, which is acceptable for low-frequency regimen edits.
/// 2. Unknown per-item keys are preserved via `extraFields` on this build and newer, but older
///    clients predating this change still re-encode only legacy keys on write; deploy the server
///    and phones together.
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

    private static let knownItemKeys: Set<String> = [
        "id", "presetId", "name", "nameEn", "nameZh", "nameJa",
        "dose", "unit", "kind", "kcal", "protein", "carbs", "fat",
        "startedOn", "addedOn", "stoppedOn", "note",
    ]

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

    public struct Preset: Identifiable, Codable, Equatable, Sendable {
        public let id: String
        public let kind: Kind
        public let en: String
        public let zh: String
        public let ja: String
        public let defaultUnit: Unit?
        public let defaultDose: Double?
        public let aliases: [String]

        public func name(for language: String) -> String {
            switch Supplements.lang(language) {
            case "zh": zh
            case "ja": ja
            default: en
            }
        }
    }

    /// Single-source trilingual catalog loaded from bundled `supplements-catalog.json`.
    public static let catalog: [Preset] = {
        guard let url = Bundle.module.url(forResource: "supplements-catalog", withExtension: "json"),
              let data = try? Data(contentsOf: url),
              let decoded = try? JSONDecoder().decode([Preset].self, from: data) else {
            return []
        }
        return decoded
    }()

    private static let presetById: [String: Preset] = Dictionary(
        uniqueKeysWithValues: catalog.map { ($0.id, $0) }
    )

    private static let presetByNormalizedKey: [String: Preset] = {
        var map: [String: Preset] = [:]
        for preset in catalog {
            let keys = [preset.id, preset.en, preset.zh, preset.ja] + preset.aliases
            for key in keys {
                let norm = normalizeKey(key)
                if !norm.isEmpty, map[norm] == nil {
                    map[norm] = preset
                }
            }
        }
        return map
    }()

    /// The app language as "en", "zh" or "ja" ("zh-Hant" and "ja-JP" included).
    public static func lang(_ language: String) -> String {
        let l = language.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return l.hasPrefix("zh") ? "zh" : l.hasPrefix("ja") ? "ja" : "en"
    }


    public static func preset(for id: String) -> Preset? {
        presetById[id]
    }

    /// NFKC -> sanitize -> lowercase normalization (mirrors Python `ai.normalize_supplement_key`).
    public static func normalizeKey(_ raw: String) -> String {
        sanitizeText(raw.precomposedStringWithCompatibilityMapping).lowercased()
    }

    /// Exact normalized match against catalog `id`, `en`, `zh`, `ja`, and `aliases` (no fuzzy substrings).
    public static func matchPreset(for raw: String) -> Preset? {
        let key = normalizeKey(raw)
        guard !key.isEmpty else { return nil }
        return presetByNormalizedKey[key]
    }

    public struct Item: Identifiable, Codable, Equatable, Sendable {
        public var id: String
        public var presetId: String?
        public var name: String
        public var nameEn: String?
        public var nameZh: String?
        public var nameJa: String?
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
        /// Unrecognized JSON keys preserved across round-trip writes (excluded from canonical digest).
        public var extraFields: [String: JSONValue]

        public init(
            id: String,
            presetId: String? = nil,
            name: String,
            nameEn: String? = nil,
            nameZh: String? = nil,
            nameJa: String? = nil,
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
            note: String? = nil,
            extraFields: [String: JSONValue] = [:]
        ) {
            self.id = id
            self.presetId = presetId
            self.name = name
            self.nameEn = nameEn
            self.nameZh = nameZh
            self.nameJa = nameJa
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
            self.extraFields = extraFields
        }

        private enum CodingKeys: String, CodingKey {
            case id, presetId, name, nameEn, nameZh, nameJa
            case dose, unit, kind, kcal, protein, carbs, fat
            case startedOn, addedOn, stoppedOn, note
        }

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            self.id = try c.decode(String.self, forKey: .id)
            self.presetId = try c.decodeIfPresent(String.self, forKey: .presetId)
            self.name = try c.decode(String.self, forKey: .name)
            self.nameEn = try c.decodeIfPresent(String.self, forKey: .nameEn)
            self.nameZh = try c.decodeIfPresent(String.self, forKey: .nameZh)
            self.nameJa = try c.decodeIfPresent(String.self, forKey: .nameJa)
            self.dose = try c.decodeIfPresent(Double.self, forKey: .dose)
            self.unit = try c.decodeIfPresent(Unit.self, forKey: .unit)
            self.kind = try c.decode(Kind.self, forKey: .kind)
            self.kcal = try c.decodeIfPresent(Double.self, forKey: .kcal)
            self.protein = try c.decodeIfPresent(Double.self, forKey: .protein)
            self.carbs = try c.decodeIfPresent(Double.self, forKey: .carbs)
            self.fat = try c.decodeIfPresent(Double.self, forKey: .fat)
            self.startedOn = try c.decode(String.self, forKey: .startedOn)
            self.addedOn = try c.decodeIfPresent(String.self, forKey: .addedOn) ?? self.startedOn
            self.stoppedOn = try c.decodeIfPresent(String.self, forKey: .stoppedOn)
            self.note = try c.decodeIfPresent(String.self, forKey: .note)
            self.extraFields = [:]
        }

        public func encode(to encoder: Encoder) throws {
            var c = encoder.container(keyedBy: CodingKeys.self)
            try c.encode(id, forKey: .id)
            try c.encodeIfPresent(presetId, forKey: .presetId)
            try c.encode(name, forKey: .name)
            try c.encodeIfPresent(nameEn, forKey: .nameEn)
            try c.encodeIfPresent(nameZh, forKey: .nameZh)
            try c.encodeIfPresent(nameJa, forKey: .nameJa)
            try c.encodeIfPresent(dose, forKey: .dose)
            try c.encodeIfPresent(unit, forKey: .unit)
            try c.encode(kind, forKey: .kind)
            try c.encodeIfPresent(kcal, forKey: .kcal)
            try c.encodeIfPresent(protein, forKey: .protein)
            try c.encodeIfPresent(carbs, forKey: .carbs)
            try c.encodeIfPresent(fat, forKey: .fat)
            try c.encode(startedOn, forKey: .startedOn)
            try c.encode(addedOn, forKey: .addedOn)
            try c.encodeIfPresent(stoppedOn, forKey: .stoppedOn)
            try c.encodeIfPresent(note, forKey: .note)
        }

        /// Earliest day on which macro-kind supplements contribute to nutrition totals.
        /// Backdating `startedOn` supports body-composition correlation without rewriting past macros.
        public var effectiveMacroStart: String {
            max(startedOn, addedOn)
        }

        public var isCurrentlyActive: Bool {
            stoppedOn == nil
        }

        /// Explicit `presetId`, or alias-matched preset id strictly for legacy items lacking bilingual fields.
        public var effectivePresetId: String? {
            if let presetId, Supplements.preset(for: presetId) != nil {
                return presetId
            }
            if presetId == nil && nameEn == nil && nameZh == nil && nameJa == nil {
                return Supplements.matchPreset(for: name)?.id
            }
            return nil
        }

        /// 4-step localized display name resolution:
        /// 1. Explicit `nameEn`/`nameZh`/`nameJa` for the current language.
        /// 2. Linked catalog `presetId` localized name.
        /// 3. Legacy-only exact-alias auto-match on `name` (when no `presetId` and no localized name).
        /// 4. Fallback `name`.
        public func displayName(language: String) -> String {
            let own: String?
            switch Supplements.lang(language) {
            case "zh": own = nameZh
            case "ja": own = nameJa
            default: own = nameEn
            }
            if let own, !own.isEmpty {
                return own
            }
            if let presetId, let preset = Supplements.preset(for: presetId) {
                return preset.name(for: language)
            }
            if presetId == nil && nameEn == nil && nameZh == nil && nameJa == nil,
               let matched = Supplements.matchPreset(for: name) {
                return matched.name(for: language)
            }
            return name
        }

        public func normalizedIdentityKeys() -> Set<String> {
            Supplements.identityKeys(presetId: effectivePresetId, name: name, nameEn: nameEn, nameZh: nameZh, nameJa: nameJa)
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
            var obj: Object = extraFields
            for key in Supplements.knownItemKeys {
                obj.removeValue(forKey: key)
            }
            obj["id"] = .string(id)
            if let presetId { obj["presetId"] = .string(presetId) }
            obj["name"] = .string(name)
            if let nameEn { obj["nameEn"] = .string(nameEn) }
            if let nameZh { obj["nameZh"] = .string(nameZh) }
            if let nameJa { obj["nameJa"] = .string(nameJa) }
            obj["kind"] = .string(kind.rawValue)
            obj["startedOn"] = .string(startedOn)
            obj["addedOn"] = .string(addedOn)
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

        /// Canonical digest payload with fixed known keys and explicit nulls, matching Python `coach_web`.
        /// Excludes `extraFields` so unknown forward-compat keys do not destabilize digests.
        /// `nameJa` is present only when set, so items without it digest as before.
        func canonicalDigestValue() -> JSONValue {
            var obj: Object = [
                "addedOn": .string(addedOn),
                "carbs": (kind == .macro ? carbs : nil).map(JSONValue.number) ?? .null,
                "dose": (dose != nil && unit != nil ? dose : nil).map(JSONValue.number) ?? .null,
                "fat": (kind == .macro ? fat : nil).map(JSONValue.number) ?? .null,
                "id": .string(id),
                "kcal": (kind == .macro ? kcal : nil).map(JSONValue.number) ?? .null,
                "kind": .string(kind.rawValue),
                "name": .string(name),
                "nameEn": nameEn.map(JSONValue.string) ?? .null,
                "nameZh": nameZh.map(JSONValue.string) ?? .null,
                "note": note.map(JSONValue.string) ?? .null,
                "presetId": presetId.map(JSONValue.string) ?? .null,
                "protein": (kind == .macro ? protein : nil).map(JSONValue.number) ?? .null,
                "startedOn": .string(startedOn),
                "stoppedOn": stoppedOn.map(JSONValue.string) ?? .null,
                "unit": (dose != nil && unit != nil ? unit : nil).map { .string($0.rawValue) } ?? .null,
            ]
            if let nameJa { obj["nameJa"] = .string(nameJa) }
            return .object(obj)
        }
    }

    // MARK: - Sanitization, Identity & IDs

    /// Strips Unicode control (`Cc`) and format (`Cf`) characters (including ZWJ / zero-width marks),
    /// converts CR/LF/TAB and remaining whitespace to ASCII spaces, collapses runs, and trims.
    /// Mirrors `ai.sanitize_supplement_text` identically (Unicode code-point parity).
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

    public static func identityKeys(
        presetId: String?,
        name: String,
        nameEn: String?,
        nameZh: String?,
        nameJa: String? = nil
    ) -> Set<String> {
        var keys = Set<String>()
        for candidate in [name, nameEn, nameZh, nameJa].compactMap({ $0 }) {
            let norm = normalizeKey(candidate)
            if !norm.isEmpty { keys.insert(norm) }
        }
        if let presetId, let preset = preset(for: presetId) {
            keys.insert(normalizeKey(preset.en))
            keys.insert(normalizeKey(preset.zh))
            keys.insert(normalizeKey(preset.ja))
        }
        return keys
    }

    /// Cross-language active deduplication: checks shared effective `presetId` or any intersecting
    /// NFKC-normalized value across `{name, nameEn, nameZh, nameJa}` (and linked preset names).
    public static func conflictsWithActive(
        _ items: [Item],
        excludingId: String?,
        presetId: String?,
        name: String,
        nameEn: String?,
        nameZh: String?,
        nameJa: String? = nil
    ) -> Bool {
        let candidateKeys = identityKeys(presetId: presetId, name: name, nameEn: nameEn, nameZh: nameZh, nameJa: nameJa)
        for existing in items where existing.stoppedOn == nil && existing.id != excludingId {
            if let presetId, let existingPreset = existing.effectivePresetId, existingPreset == presetId {
                return true
            }
            if !candidateKeys.isDisjoint(with: existing.normalizedIdentityKeys()) {
                return true
            }
        }
        return false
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

    // MARK: - Manual CRUD (iPhone Editor)

    public enum ManualError: Error, Equatable, Sendable {
        case invalidName
        case invalidPreset(String)
        case cannotChangePreset
        case unpairedDoseUnit
        case invalidDose
        case invalidMacros
        case macrosRequired
        case macrosNotAllowed
        case invalidDate
        case invalidNote
        case duplicateActive
        case notFound
        case alreadyStopped
        case capExceeded
    }

    public enum ManualEditOutcome: Equatable, Sendable {
        case added(Item)
        case updated(Item)
        case split(stopped: Item, added: Item)
        case unchanged
    }

    /// Adds or edits a supplement manually inside `root["supplements"]`, enforcing the same
    /// invariants as AI Coach (sanitization, paired dose/unit, macro rules, immutable preset on
    /// edit, auto-split when dose/macros change on `addedOn < today`, 180d prune, 30-item cap).
    @discardableResult
    public static func upsertManual(
        _ root: inout Object,
        existingId: String? = nil,
        presetId: String? = nil,
        name: String,
        nameEn: String? = nil,
        nameZh: String? = nil,
        nameJa: String? = nil,
        dose: Double? = nil,
        unit: Unit? = nil,
        kind: Kind,
        kcal: Double? = nil,
        protein: Double? = nil,
        carbs: Double? = nil,
        fat: Double? = nil,
        startedOn: String,
        note: String? = nil,
        today: String,
        language: String = "en",
        makeId: () -> String = makeId
    ) throws -> ManualEditOutcome {
        guard Report.valid(today) != nil,
              Report.valid(startedOn) != nil,
              let minStarted = Day.adding(-maxStartedBackdateDays, to: today),
              startedOn <= today,
              startedOn >= minStarted else {
            throw ManualError.invalidDate
        }

        if let presetId, preset(for: presetId) == nil {
            throw ManualError.invalidPreset(presetId)
        }

        func cleanOptionalName(_ raw: String?) throws -> String? {
            guard let raw, !sanitizeText(raw).isEmpty else { return nil }
            guard let valid = sanitizeName(raw) else { throw ManualError.invalidName }
            return valid
        }
        let cleanNameEn = try cleanOptionalName(nameEn)
        let cleanNameZh = try cleanOptionalName(nameZh)
        let cleanNameJa = try cleanOptionalName(nameJa)

        let cleanNote: String?
        if let note {
            let cleaned = sanitizeText(note)
            guard cleaned.unicodeScalars.count <= maxNoteLength else { throw ManualError.invalidNote }
            cleanNote = cleaned.isEmpty ? nil : cleaned
        } else {
            cleanNote = nil
        }

        guard (dose != nil) == (unit != nil) else { throw ManualError.unpairedDoseUnit }
        if let dose, (!dose.isFinite || dose <= 0 || dose > maxDose) {
            throw ManualError.invalidDose
        }

        let hasAnyMacro = kcal != nil || protein != nil || carbs != nil || fat != nil
        let cleanKcal: Double?
        let cleanProtein: Double?
        let cleanCarbs: Double?
        let cleanFat: Double?
        if kind == .macro {
            for (v, hi) in [(kcal, maxKcal), (protein, maxMacroGrams), (carbs, maxMacroGrams), (fat, maxMacroGrams)] {
                if let v, (!v.isFinite || v < 0 || v > hi) { throw ManualError.invalidMacros }
            }
            let positive = (kcal ?? 0) > 0 || (protein ?? 0) > 0 || (carbs ?? 0) > 0 || (fat ?? 0) > 0
            guard positive else { throw ManualError.macrosRequired }
            cleanKcal = kcal
            cleanProtein = protein
            cleanCarbs = carbs
            cleanFat = fat
        } else if hasAnyMacro {
            throw ManualError.macrosNotAllowed
        } else {
            cleanKcal = nil
            cleanProtein = nil
            cleanCarbs = nil
            cleanFat = nil
        }

        let initial = items(root)
        var working = pruneStopped(initial, relativeTo: today)
        var usedIds = Set(initial.map(\.id))
        func nextId() -> String {
            for _ in 0..<128 {
                let candidate = makeId()
                if !candidate.isEmpty && usedIds.insert(candidate).inserted { return candidate }
            }
            let fallback = Supplements.makeId()
            usedIds.insert(fallback)
            return fallback
        }

        if let existingId {
            guard let idx = working.firstIndex(where: { $0.id == existingId }) else {
                throw ManualError.notFound
            }
            let existing = working[idx]
            guard existing.stoppedOn == nil else {
                throw ManualError.alreadyStopped
            }
            if let existingPreset = existing.presetId {
                guard presetId == existingPreset else { throw ManualError.cannotChangePreset }
            } else if let presetId {
                // Allow upgrading a legacy item only if the preset matches its existing identity.
                guard existing.effectivePresetId == presetId else { throw ManualError.cannotChangePreset }
            }

            let resolvedName: String
            var finalEn = cleanNameEn
            var finalZh = cleanNameZh
            var finalJa = cleanNameJa
            if let presetId, let preset = preset(for: presetId) {
                resolvedName = preset.en
            } else {
                guard let valid = sanitizeName(name) else { throw ManualError.invalidName }
                resolvedName = valid
                fillLanguageField(language, valid, en: &finalEn, zh: &finalZh, ja: &finalJa)
            }

            if conflictsWithActive(
                working,
                excludingId: existing.id,
                presetId: presetId,
                name: resolvedName,
                nameEn: finalEn,
                nameZh: finalZh,
                nameJa: finalJa
            ) {
                throw ManualError.duplicateActive
            }

            let doseOrMacroChanged = existing.dose != dose
                || existing.unit != unit
                || existing.kind != kind
                || existing.kcal != cleanKcal
                || existing.protein != cleanProtein
                || existing.carbs != cleanCarbs
                || existing.fat != cleanFat

            if doseOrMacroChanged && existing.addedOn < today {
                guard working.count < maxItems else { throw ManualError.capExceeded }
                working[idx].stoppedOn = today
                let stopped = working[idx]
                let newItem = Item(
                    id: nextId(),
                    presetId: presetId,
                    name: resolvedName,
                    nameEn: finalEn,
                    nameZh: finalZh,
                    nameJa: finalJa,
                    dose: dose,
                    unit: unit,
                    kind: kind,
                    kcal: cleanKcal,
                    protein: cleanProtein,
                    carbs: cleanCarbs,
                    fat: cleanFat,
                    startedOn: today,
                    addedOn: today,
                    stoppedOn: nil,
                    note: cleanNote,
                    extraFields: existing.extraFields
                )
                working.append(newItem)
                root["supplements"] = encoded(pruneStopped(working, relativeTo: today))
                return .split(stopped: stopped, added: newItem)
            } else {
                let updated = Item(
                    id: existing.id,
                    presetId: presetId,
                    name: resolvedName,
                    nameEn: finalEn,
                    nameZh: finalZh,
                    nameJa: finalJa,
                    dose: dose,
                    unit: unit,
                    kind: kind,
                    kcal: cleanKcal,
                    protein: cleanProtein,
                    carbs: cleanCarbs,
                    fat: cleanFat,
                    startedOn: startedOn,
                    addedOn: existing.addedOn,
                    stoppedOn: nil,
                    note: cleanNote,
                    extraFields: existing.extraFields
                )
                guard updated != existing else { return .unchanged }
                working[idx] = updated
                root["supplements"] = encoded(pruneStopped(working, relativeTo: today))
                return .updated(updated)
            }
        } else {
            let resolvedName: String
            var finalEn = cleanNameEn
            var finalZh = cleanNameZh
            var finalJa = cleanNameJa
            if let presetId, let preset = preset(for: presetId) {
                resolvedName = preset.en
            } else {
                guard let valid = sanitizeName(name) else { throw ManualError.invalidName }
                resolvedName = valid
                fillLanguageField(language, valid, en: &finalEn, zh: &finalZh, ja: &finalJa)
            }

            if conflictsWithActive(
                working,
                excludingId: nil,
                presetId: presetId,
                name: resolvedName,
                nameEn: finalEn,
                nameZh: finalZh,
                nameJa: finalJa
            ) {
                throw ManualError.duplicateActive
            }
            guard working.count < maxItems else { throw ManualError.capExceeded }
            let newItem = Item(
                id: nextId(),
                presetId: presetId,
                name: resolvedName,
                nameEn: finalEn,
                nameZh: finalZh,
                nameJa: finalJa,
                dose: dose,
                unit: unit,
                kind: kind,
                kcal: cleanKcal,
                protein: cleanProtein,
                carbs: cleanCarbs,
                fat: cleanFat,
                startedOn: startedOn,
                addedOn: today,
                stoppedOn: nil,
                note: cleanNote
            )
            working.append(newItem)
            root["supplements"] = encoded(pruneStopped(working, relativeTo: today))
            return .added(newItem)
        }
    }

    /// Stores typed custom text in the current language's field so later legacy alias guesses
    /// never override an intentional Custom entry (R3).
    private static func fillLanguageField(
        _ language: String, _ name: String, en: inout String?, zh: inout String?, ja: inout String?
    ) {
        switch lang(language) {
        case "zh": if zh == nil { zh = name }
        case "ja": if ja == nil { ja = name }
        default: if en == nil { en = name }
        }
    }

    /// Marks an active supplement stopped on `stoppedOn` (defaults to `today`), keeping history.
    @discardableResult
    public static func stopManual(
        _ root: inout Object,
        id: String,
        stoppedOn: String? = nil,
        today: String
    ) throws -> Item {
        let stopDate = stoppedOn ?? today
        guard Report.valid(today) != nil, Report.valid(stopDate) != nil else {
            throw ManualError.invalidDate
        }
        var working = pruneStopped(items(root), relativeTo: today)
        guard let idx = working.firstIndex(where: { $0.id == id }) else {
            throw ManualError.notFound
        }
        guard working[idx].stoppedOn == nil else {
            throw ManualError.alreadyStopped
        }
        guard stopDate <= today && stopDate >= working[idx].startedOn else {
            throw ManualError.invalidDate
        }
        working[idx].stoppedOn = stopDate
        let stopped = working[idx]
        root["supplements"] = encoded(pruneStopped(working, relativeTo: today))
        return stopped
    }

    /// Hard-deletes a supplement entry by `id` (for removing typos; writes concrete `{"items": [...]}`).
    @discardableResult
    public static func deleteManual(_ root: inout Object, id: String) -> Bool {
        var working = items(root)
        let before = working.count
        working.removeAll { $0.id == id }
        guard working.count != before else { return false }
        root["supplements"] = encoded(working)
        return true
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

        let presetId: String?
        if let rawPreset = obj["presetId"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines),
           preset(for: rawPreset) != nil {
            presetId = rawPreset
        } else {
            presetId = nil
        }

        let nameEn = obj["nameEn"]?.stringValue.flatMap(sanitizeName)
        let nameZh = obj["nameZh"]?.stringValue.flatMap(sanitizeName)
        let nameJa = obj["nameJa"]?.stringValue.flatMap(sanitizeName)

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

        var extra: [String: JSONValue] = [:]
        for (k, v) in obj where !knownItemKeys.contains(k) {
            extra[k] = v
        }

        return Item(
            id: rawId,
            presetId: presetId,
            name: name,
            nameEn: nameEn,
            nameZh: nameZh,
            nameJa: nameJa,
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
            note: note,
            extraFields: extra
        )
    }
}
