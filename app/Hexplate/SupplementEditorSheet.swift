import HexplateCore
import SwiftUI

extension Supplements.Kind {
    var localizedTitle: String {
        switch self {
        case .macro: String(localized: "Nutrition (counted)")
        case .performance: String(localized: "Performance")
        case .micronutrient: String(localized: "Vitamins & minerals")
        case .other: String(localized: "Other")
        }
    }
}

extension Supplements.Unit {
    var localizedTitle: String {
        switch self {
        case .g: "g"
        case .mg: "mg"
        case .mcg: "mcg"
        case .IU: "IU"
        case .ml: "ml"
        case .capsule: String(localized: "capsule")
        case .tablet: String(localized: "tablet")
        case .scoop: String(localized: "scoop")
        }
    }
}

/// Sheet for manually adding, editing, stopping, or deleting a daily supplement.
struct SupplementEditorSheet: View {
    private enum EntryMode: Hashable {
        case preset
        case custom
    }

    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss

    let existing: Supplements.Item?

    @State private var entryMode: EntryMode
    @State private var searchQuery = ""
    @State private var selectedPresetId: String?
    @State private var customName: String
    /// Optional names in the two languages other than the app's ("en" / "zh" / "ja").
    @State private var otherNames: [String: String]
    @State private var kind: Supplements.Kind
    @State private var doseText: String
    @State private var unit: Supplements.Unit
    @State private var kcalText: String
    @State private var proteinText: String
    @State private var carbsText: String
    @State private var fatText: String
    @State private var startedDate: Date
    @State private var noteText: String
    @State private var errorMessage: String?
    @State private var showDeleteConfirm = false
    @State private var autoFilledDoseText: String?
    @State private var autoFilledUnit: Supplements.Unit?

    private static let appLang = Supplements.lang(Theme.language)
    private static let otherLangs = ["en", "zh", "ja"].filter { $0 != appLang }

    private static func nameLabel(_ lang: String) -> LocalizedStringKey {
        switch lang {
        case "zh": "Chinese name (optional)"
        case "ja": "Japanese name (optional)"
        default: "English name (optional)"
        }
    }

    @ViewBuilder private var otherNameFields: some View {
        ForEach(Self.otherLangs, id: \.self) { lang in
            TextField(Self.nameLabel(lang), text: Binding(get: { otherNames[lang] ?? "" }, set: { otherNames[lang] = $0 }))
                .textInputAutocapitalization(.sentences)
        }
    }

    private var isEditing: Bool {
        existing != nil
    }

    private var lockedPreset: Supplements.Preset? {
        guard let existing, let pid = existing.effectivePresetId else { return nil }
        return Supplements.preset(for: pid)
    }

    private var selectedPreset: Supplements.Preset? {
        selectedPresetId.flatMap(Supplements.preset(for:))
    }

    private var activePresetIds: Set<String> {
        let items = Supplements.items(model.root)
        return Set(items.compactMap { item -> String? in
            guard item.stoppedOn == nil, item.id != existing?.id else { return nil }
            return item.effectivePresetId
        })
    }

    private var filteredPresets: [Supplements.Preset] {
        let q = Supplements.normalizeKey(searchQuery)
        guard !q.isEmpty else { return Supplements.catalog }
        return Supplements.catalog.filter { preset in
            let fields = [preset.id, preset.en, preset.zh] + preset.aliases
            return fields.contains { Supplements.normalizeKey($0).contains(q) }
        }
    }

    private var customAliasSuggestion: Supplements.Preset? {
        guard !isEditing, entryMode == .custom else { return nil }
        guard let matched = Supplements.matchPreset(for: customName) else { return nil }
        guard !activePresetIds.contains(matched.id) else { return nil }
        return matched
    }

    private var willSplitOnSave: Bool {
        guard let existing, existing.addedOn < model.today else { return false }
        let parsedDose = parsePositiveDouble(doseText)
        let effUnit: Supplements.Unit? = parsedDose != nil ? unit : nil
        let effKcal = kind == .macro ? parseNonNegativeDouble(kcalText) : nil
        let effProtein = kind == .macro ? parseNonNegativeDouble(proteinText) : nil
        let effCarbs = kind == .macro ? parseNonNegativeDouble(carbsText) : nil
        let effFat = kind == .macro ? parseNonNegativeDouble(fatText) : nil
        return existing.dose != parsedDose
            || existing.unit != effUnit
            || existing.kind != kind
            || existing.kcal != effKcal
            || existing.protein != effProtein
            || existing.carbs != effCarbs
            || existing.fat != effFat
    }

    private var startedDateRange: ClosedRange<Date> {
        let todayDate = Self.date(from: model.today) ?? Date()
        let minIso = Day.adding(-Supplements.maxStartedBackdateDays, to: model.today) ?? model.today
        let minDate = Self.date(from: minIso) ?? todayDate
        return minDate...todayDate
    }

    init(existing: Supplements.Item?) {
        self.existing = existing
        if let existing {
            let effPid = existing.effectivePresetId
            _entryMode = State(initialValue: effPid != nil ? .preset : .custom)
            _selectedPresetId = State(initialValue: effPid)
            _customName = State(initialValue: existing.displayName(language: Theme.language))
            _otherNames = State(initialValue: ["en": existing.nameEn ?? "", "zh": existing.nameZh ?? "", "ja": existing.nameJa ?? ""])
            _kind = State(initialValue: existing.kind)
            _doseText = State(initialValue: existing.dose.map(Self.formatDecimal) ?? "")
            _unit = State(initialValue: existing.unit ?? .g)
            _kcalText = State(initialValue: existing.kcal.map(Self.formatDecimal) ?? "")
            _proteinText = State(initialValue: existing.protein.map(Self.formatDecimal) ?? "")
            _carbsText = State(initialValue: existing.carbs.map(Self.formatDecimal) ?? "")
            _fatText = State(initialValue: existing.fat.map(Self.formatDecimal) ?? "")
            _startedDate = State(initialValue: Self.date(from: existing.startedOn) ?? Date())
            _noteText = State(initialValue: existing.note ?? "")
        } else {
            _entryMode = State(initialValue: .preset)
            _selectedPresetId = State(initialValue: nil)
            _customName = State(initialValue: "")
            _otherNames = State(initialValue: [:])
            _kind = State(initialValue: .performance)
            _doseText = State(initialValue: "")
            _unit = State(initialValue: .g)
            _kcalText = State(initialValue: "")
            _proteinText = State(initialValue: "")
            _carbsText = State(initialValue: "")
            _fatText = State(initialValue: "")
            _startedDate = State(initialValue: Self.date(from: Day.today()) ?? Date())
            _noteText = State(initialValue: "")
        }
    }

    var body: some View {
        NavigationStack {
            Form {
                if let errorMessage {
                    Section {
                        Label(errorMessage, systemImage: "exclamationmark.triangle.fill")
                            .font(.footnote)
                            .foregroundStyle(.red)
                    }
                }

                identitySection
                categoryAndDoseSection

                if kind == .macro {
                    macrosSection
                }

                detailsSection

                if let existing {
                    lifecycleSection(existing)
                }
            }
            .navigationTitle(isEditing ? "Edit supplement" : "Add supplement")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { save() }
                        .fontWeight(.semibold)
                        .disabled(!canAttemptSave)
                }
            }
            .confirmationDialog(
                "Delete supplement?",
                isPresented: $showDeleteConfirm,
                titleVisibility: .visible
            ) {
                if let existing {
                    Button("Delete", role: .destructive) {
                        model.deleteSupplement(id: existing.id)
                        dismiss()
                    }
                    Button("Stop taking instead") {
                        stopAndDismiss(existing)
                    }
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("Removes it from past nutrition totals too. Use Stop if you took it.")
            }
        }
    }

    // MARK: - Sections

    @ViewBuilder
    private var identitySection: some View {
        if isEditing {
            if let preset = lockedPreset {
                Section {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(verbatim: preset.name(for: Theme.language))
                            .font(.headline)
                        Label("Translates when you switch language", systemImage: "globe")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 2)
                } header: {
                    Text("Supplement")
                } footer: {
                    Text("To switch products, stop this supplement and add a new one.")
                }
            } else {
                Section {
                    TextField("Supplement name", text: $customName)
                        .textInputAutocapitalization(.sentences)
                    otherNameFields
                } header: {
                    Text("Supplement")
                } footer: {
                    Text("Add names in the other languages if you want them to translate automatically when switching app language.")
                }
            }
        } else {
            Section {
                Picker("Entry mode", selection: $entryMode) {
                    Text("Common").tag(EntryMode.preset)
                    Text("Custom").tag(EntryMode.custom)
                }
                .pickerStyle(.segmented)
                .listRowBackground(Color.clear)
                .listRowInsets(EdgeInsets(top: 4, leading: 0, bottom: 4, trailing: 0))
            }

            if entryMode == .preset {
                Section {
                    HStack(spacing: 8) {
                        Image(systemName: "magnifyingglass")
                            .foregroundStyle(.secondary)
                        TextField("Search supplements", text: $searchQuery)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                        if !searchQuery.isEmpty {
                            Button {
                                searchQuery = ""
                            } label: {
                                Image(systemName: "xmark.circle.fill")
                                    .foregroundStyle(.secondary)
                            }
                            .buttonStyle(.plain)
                        }
                    }

                    if let preset = selectedPreset {
                        HStack(spacing: 8) {
                            Image(systemName: "checkmark.circle.fill")
                                .foregroundStyle(Theme.accent)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(verbatim: preset.name(for: Theme.language))
                                    .font(.subheadline.weight(.semibold))
                                Label("Translates when you switch language", systemImage: "globe")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            Button("Change") {
                                selectedPresetId = nil
                                errorMessage = nil
                            }
                            .font(.footnote)
                        }
                        .padding(.vertical, 2)
                    } else {
                        presetPickerList
                    }
                } header: {
                    Text("Supplement")
                }
            } else {
                Section {
                    TextField("Supplement name", text: $customName)
                        .textInputAutocapitalization(.sentences)
                    if let suggestion = customAliasSuggestion {
                        Button {
                            selectPreset(suggestion)
                            entryMode = .preset
                        } label: {
                            HStack(spacing: 8) {
                                Image(systemName: "globe")
                                    .foregroundStyle(Theme.accent)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("Use preset: \(suggestion.name(for: Theme.language))")
                                        .font(.subheadline.weight(.medium))
                                        .foregroundStyle(.primary)
                                    Text("Translates when you switch language")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                                Image(systemName: "chevron.right")
                                    .font(.caption2.weight(.semibold))
                                    .foregroundStyle(.tertiary)
                            }
                        }
                        .buttonStyle(.plain)
                    }
                    otherNameFields
                } header: {
                    Text("Supplement")
                } footer: {
                    Text("Add names in the other languages if you want them to translate automatically when switching app language.")
                }
            }
        }
    }

    @ViewBuilder
    private var presetPickerList: some View {
        let activeIds = activePresetIds
        let presets = filteredPresets
        if presets.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                Text("No matching presets.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                Button("Add as custom supplement") {
                    customName = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
                    entryMode = .custom
                }
                .font(.footnote.weight(.medium))
            }
            .padding(.vertical, 4)
        } else {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(presets) { preset in
                        let alreadyActive = activeIds.contains(preset.id)
                        Button {
                            selectPreset(preset)
                        } label: {
                            HStack(spacing: 8) {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(verbatim: preset.name(for: Theme.language))
                                        .font(.subheadline)
                                        .foregroundStyle(alreadyActive ? .secondary : .primary)
                                    Text(preset.kind.localizedTitle)
                                        .font(.caption)
                                        .foregroundStyle(.tertiary)
                                }
                                Spacer(minLength: 8)
                                if alreadyActive {
                                    Text("Active")
                                        .font(.caption2.weight(.medium))
                                        .foregroundStyle(.secondary)
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 2)
                                        .background(Color.secondary.opacity(0.14), in: Capsule())
                                } else if let d = preset.defaultDose, let u = preset.defaultUnit,
                                          let doseLabel = Supplements.formatDose(dose: d, unit: u) {
                                    Text(verbatim: doseLabel)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                        .monospacedDigit()
                                }
                            }
                            .padding(.vertical, 8)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .disabled(alreadyActive)

                        if preset.id != presets.last?.id {
                            Divider()
                        }
                    }
                }
            }
            .frame(maxHeight: 220)
        }
    }

    private var categoryAndDoseSection: some View {
        Section("Category & daily dose") {
            Picker("Category", selection: $kind) {
                ForEach(Supplements.Kind.allCases, id: \.self) { k in
                    Text(k.localizedTitle).tag(k)
                }
            }

            HStack {
                Text("Daily dose")
                Spacer()
                TextField("Optional", text: $doseText)
                    .keyboardType(.decimalPad)
                    .multilineTextAlignment(.trailing)
                    .monospacedDigit()
                    .frame(maxWidth: 96)
                Picker("Unit", selection: $unit) {
                    ForEach(Supplements.Unit.allCases, id: \.self) { u in
                        Text(u.localizedTitle).tag(u)
                    }
                }
                .labelsHidden()
                .pickerStyle(.menu)
            }
        }
    }

    private var macrosSection: some View {
        Section {
            macroFieldRow("Calories", unit: "kcal", text: $kcalText)
            macroFieldRow("Protein", unit: "g", text: $proteinText)
            macroFieldRow("Carbs", unit: "g", text: $carbsText)
            macroFieldRow("Fat", unit: "g", text: $fatText)
        } header: {
            Text("Daily macros")
        } footer: {
            Text("Counted in your daily nutrition totals. Avoid also logging this shake as a meal.")
        }
    }

    private var detailsSection: some View {
        Section {
            DatePicker(
                "Started on",
                selection: $startedDate,
                in: startedDateRange,
                displayedComponents: .date
            )
            TextField("Brand or timing (optional)", text: $noteText)
                .textInputAutocapitalization(.sentences)
        } header: {
            Text("Details")
        } footer: {
            if willSplitOnSave {
                Text("Dose or macro changes apply from today so past logs stay unchanged.")
            }
        }
    }

    private func lifecycleSection(_ item: Supplements.Item) -> some View {
        Section {
            Button {
                stopAndDismiss(item)
            } label: {
                Label("Stop taking", systemImage: "pause.circle")
                    .foregroundStyle(.orange)
            }

            Button(role: .destructive) {
                showDeleteConfirm = true
            } label: {
                Label("Delete supplement", systemImage: "trash")
            }
        } footer: {
            Text("Stopping keeps your past nutrition and body-composition history.")
        }
    }

    private func macroFieldRow(_ title: LocalizedStringKey, unit: String, text: Binding<String>) -> some View {
        HStack {
            Text(title)
            Spacer()
            TextField("0", text: text)
                .keyboardType(.decimalPad)
                .multilineTextAlignment(.trailing)
                .monospacedDigit()
                .frame(maxWidth: 96)
            Text(verbatim: unit)
                .font(.footnote)
                .foregroundStyle(.secondary)
                .frame(minWidth: 28, alignment: .leading)
        }
    }

    // MARK: - Actions & Helpers

    private var canAttemptSave: Bool {
        if isEditing {
            if lockedPreset != nil { return true }
            return !Supplements.sanitizeText(customName).isEmpty
        }
        if entryMode == .preset {
            return selectedPreset != nil
        }
        return !Supplements.sanitizeText(customName).isEmpty
    }

    private func selectPreset(_ preset: Supplements.Preset) {
        selectedPresetId = preset.id
        kind = preset.kind

        let trimmedDose = doseText.trimmingCharacters(in: .whitespacesAndNewlines)
        let doseIsAutoOrEmpty = trimmedDose.isEmpty || (autoFilledDoseText != nil && trimmedDose == autoFilledDoseText)
        let unitIsAutoOrFresh = autoFilledUnit == nil || unit == autoFilledUnit

        if doseIsAutoOrEmpty {
            if let defaultDose = preset.defaultDose {
                let formatted = Self.formatDecimal(defaultDose)
                doseText = formatted
                autoFilledDoseText = formatted
            } else {
                doseText = ""
                autoFilledDoseText = nil
            }
            if unitIsAutoOrFresh, let defaultUnit = preset.defaultUnit {
                unit = defaultUnit
                autoFilledUnit = defaultUnit
            } else if preset.defaultDose == nil {
                autoFilledUnit = nil
            }
        }

        errorMessage = nil
    }

    private func stopAndDismiss(_ item: Supplements.Item) {
        do {
            try model.stopSupplement(id: item.id)
            dismiss()
        } catch let err as Supplements.ManualError {
            errorMessage = localizedMessage(for: err)
        } catch {
            errorMessage = String(localized: "Could not save supplement.")
        }
    }

    private func save() {
        errorMessage = nil

        let trimmedDose = doseText.trimmingCharacters(in: .whitespacesAndNewlines)
        let parsedDose: Double?
        let resolvedUnit: Supplements.Unit?
        if trimmedDose.isEmpty {
            parsedDose = nil
            resolvedUnit = nil
        } else {
            guard let v = parsePositiveDouble(trimmedDose) else {
                errorMessage = String(localized: "Enter a valid positive dose.")
                return
            }
            parsedDose = v
            resolvedUnit = unit
        }

        let kcalVal: Double?
        let proteinVal: Double?
        let carbsVal: Double?
        let fatVal: Double?
        if kind == .macro {
            guard let k = parseOptionalNonNegative(kcalText),
                  let p = parseOptionalNonNegative(proteinText),
                  let c = parseOptionalNonNegative(carbsText),
                  let f = parseOptionalNonNegative(fatText) else {
                errorMessage = String(localized: "Enter valid non-negative macro numbers.")
                return
            }
            kcalVal = k
            proteinVal = p
            carbsVal = c
            fatVal = f
        } else {
            kcalVal = nil
            proteinVal = nil
            carbsVal = nil
            fatVal = nil
        }

        let effectivePresetId: String?
        let submitName: String
        let submitNameEn: String?
        let submitNameZh: String?
        let submitNameJa: String?

        if let preset = lockedPreset {
            effectivePresetId = preset.id
            submitName = preset.en
            submitNameEn = existing?.nameEn
            submitNameZh = existing?.nameZh
            submitNameJa = existing?.nameJa
        } else if !isEditing, entryMode == .preset, let preset = selectedPreset {
            effectivePresetId = preset.id
            submitName = preset.en
            submitNameEn = nil
            submitNameZh = nil
            submitNameJa = nil
        } else {
            effectivePresetId = nil
            let cleanPrimary = Supplements.sanitizeText(customName)
            submitName = cleanPrimary
            // The app language's field is the primary name; the others come from their own fields.
            func clean(_ lang: String) -> String? {
                let c = lang == Self.appLang ? cleanPrimary : Supplements.sanitizeText(otherNames[lang] ?? "")
                return c.isEmpty ? nil : c
            }
            submitNameEn = clean("en")
            submitNameZh = clean("zh")
            submitNameJa = clean("ja")
        }

        let startedIso = Self.isoString(from: startedDate)
        let cleanNote = Supplements.sanitizeText(noteText)

        do {
            try model.upsertSupplement(
                existingId: existing?.id,
                presetId: effectivePresetId,
                name: submitName,
                nameEn: submitNameEn,
                nameZh: submitNameZh,
                nameJa: submitNameJa,
                dose: parsedDose,
                unit: resolvedUnit,
                kind: kind,
                kcal: kcalVal,
                protein: proteinVal,
                carbs: carbsVal,
                fat: fatVal,
                startedOn: startedIso,
                note: cleanNote.isEmpty ? nil : cleanNote
            )
            dismiss()
        } catch let err as Supplements.ManualError {
            errorMessage = localizedMessage(for: err)
        } catch {
            errorMessage = String(localized: "Could not save supplement.")
        }
    }

    private func localizedMessage(for error: Supplements.ManualError) -> String {
        switch error {
        case .invalidName:
            String(localized: "Enter a supplement name (up to 60 characters).")
        case .invalidPreset:
            String(localized: "Select a valid supplement preset.")
        case .cannotChangePreset:
            String(localized: "To switch products, stop this supplement and add a new one.")
        case .unpairedDoseUnit, .invalidDose:
            String(localized: "Enter a valid positive dose.")
        case .invalidMacros:
            String(localized: "Macro values are out of range.")
        case .macrosRequired:
            String(localized: "Enter at least one macro value for nutrition supplements.")
        case .macrosNotAllowed:
            String(localized: "Only nutrition supplements can include macros.")
        case .invalidDate:
            String(localized: "Start date must be within the last 365 days and not in the future.")
        case .invalidNote:
            String(localized: "Note must be 160 characters or fewer.")
        case .duplicateActive:
            String(localized: "You already have an active supplement with this name.")
        case .notFound, .alreadyStopped:
            String(localized: "This supplement is no longer active.")
        case .capExceeded:
            String(localized: "Supplement list cannot exceed 30 items.")
        }
    }

    private func parsePositiveDouble(_ raw: String) -> Double? {
        let cleaned = raw.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: ",", with: ".")
        guard let v = Double(cleaned), v.isFinite, v > 0 else { return nil }
        return v
    }

    private func parseNonNegativeDouble(_ raw: String) -> Double? {
        let cleaned = raw.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: ",", with: ".")
        guard let v = Double(cleaned), v.isFinite, v >= 0 else { return nil }
        return v
    }

    /// Returns `nil` when blank, `.some(nil)` when invalid, `.some(value)` when valid.
    private func parseOptionalNonNegative(_ raw: String) -> Double?? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return .some(nil) }
        guard let v = parseNonNegativeDouble(trimmed) else { return nil }
        return .some(v)
    }

    private static func formatDecimal(_ value: Double) -> String {
        if value.rounded() == value && abs(value) < 1e9 {
            return String(Int(value))
        }
        let rounded = (value * 100).rounded() / 100
        return String(format: "%g", rounded)
    }

    private static let isoFormatter: DateFormatter = {
        let f = DateFormatter()
        f.calendar = Calendar(identifier: .gregorian)
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd"
        return f
    }()

    private static func date(from iso: String) -> Date? {
        isoFormatter.date(from: iso)
    }

    private static func isoString(from date: Date) -> String {
        isoFormatter.string(from: date)
    }
}
