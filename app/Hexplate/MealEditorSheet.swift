import HexplateCore
import SwiftUI

extension Nutrition.MealType {
    var localizedTitle: String {
        switch self {
        case .breakfast: String(localized: "Breakfast")
        case .lunch: String(localized: "Lunch")
        case .afternoonTea: String(localized: "Afternoon tea")
        case .dinner: String(localized: "Dinner")
        case .lateNight: String(localized: "Late night")
        }
    }

    var symbolName: String {
        switch self {
        case .breakfast: "sunrise"
        case .lunch: "sun.max"
        case .afternoonTea: "cup.and.saucer"
        case .dinner: "sunset"
        case .lateNight: "moon.stars"
        }
    }
}

/// Reusable AX5-safe meal-slot button grid (Breakfast / Lunch / Afternoon tea / Dinner / Late night).
/// Selected state combines filled tint, thicker border, checkmark icon, bold weight, and `.isSelected`
/// so selection is never color-only and stays legible across all user-chosen accent colors.
struct MealTypePicker: View {
    @Environment(\.colorScheme) private var colorScheme
    @ScaledMetric(relativeTo: .subheadline) private var chipMinWidth: CGFloat = 104

    @Binding var selection: Nutrition.MealType?

    var body: some View {
        let columns = [GridItem(.adaptive(minimum: chipMinWidth), spacing: 8)]
        LazyVGrid(columns: columns, spacing: 8) {
            ForEach(Nutrition.MealType.allCases) { type in
                let isSelected = (selection == type)
                Button {
                    selection = isSelected ? nil : type
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: isSelected ? "checkmark.circle.fill" : type.symbolName)
                            .font(.subheadline)
                            .foregroundStyle(isSelected ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
                            .accessibilityHidden(true)
                        Text(type.localizedTitle)
                            .font(.subheadline.weight(isSelected ? .semibold : .regular))
                            .foregroundStyle(.primary)
                            .lineLimit(2)
                            .multilineTextAlignment(.leading)
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 8)
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    .background(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .fill(
                                isSelected
                                    ? Theme.accent.opacity(colorScheme == .dark ? 0.24 : 0.14)
                                    : Color(.tertiarySystemFill)
                            )
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .strokeBorder(
                                isSelected ? AnyShapeStyle(.tint) : AnyShapeStyle(Color.secondary.opacity(0.25)),
                                lineWidth: isSelected ? 1.5 : 1
                            )
                    )
                    .contentShape(.rect(cornerRadius: 10))
                }
                .buttonStyle(.plain)
                .accessibilityLabel(type.localizedTitle)
                .accessibilityAddTraits(isSelected ? [.isSelected] : [])
            }
        }
        .padding(.vertical, 2)
    }
}

/// Sheet for adding or editing a manual (or photo-backed / AI-estimated / reused) meal entry.
struct MealEditorSheet: View {
    struct AIDraft: Equatable {
        let estimate: AIWire.MealEstimate
        let jpegData: Data?
        let mealType: Nutrition.MealType?
        let note: String?
        let captured: MealImageProcessor.CaptureTimestamp?

        init(
            estimate: AIWire.MealEstimate,
            jpegData: Data?,
            mealType: Nutrition.MealType? = nil,
            note: String? = nil,
            captured: MealImageProcessor.CaptureTimestamp? = nil
        ) {
            self.estimate = estimate
            self.jpegData = jpegData
            self.mealType = mealType
            self.note = note
            self.captured = captured
        }
    }

    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss

    let existing: Nutrition.Meal?
    let reuseTemplate: Nutrition.Meal?
    let defaultDate: String
    let aiDraft: AIDraft?
    let pendingPhotoData: Data?
    let initialMealType: Nutrition.MealType?
    let hasExplicitMealType: Bool
    let initialNote: String?
    let captured: MealImageProcessor.CaptureTimestamp?
    let onReestimate: ((Nutrition.MealType?) -> Void)?

    init(
        existing: Nutrition.Meal? = nil,
        reuseTemplate: Nutrition.Meal? = nil,
        defaultDate: String,
        aiDraft: AIDraft? = nil,
        pendingPhotoData: Data? = nil,
        initialMealType: Nutrition.MealType? = nil,
        hasExplicitMealType: Bool = false,
        initialNote: String? = nil,
        captured: MealImageProcessor.CaptureTimestamp? = nil,
        onReestimate: ((Nutrition.MealType?) -> Void)? = nil
    ) {
        self.existing = existing
        self.reuseTemplate = reuseTemplate
        self.defaultDate = defaultDate
        self.aiDraft = aiDraft
        self.pendingPhotoData = pendingPhotoData
        self.initialMealType = initialMealType
        self.hasExplicitMealType = hasExplicitMealType
        self.initialNote = initialNote
        self.captured = captured
        self.onReestimate = onReestimate
    }

    @State private var name = ""
    @State private var mealType: Nutrition.MealType?
    @State private var date = Date.now
    @State private var includeTime = true
    @State private var time = Date.now
    @State private var kcal = ""
    @State private var protein = ""
    @State private var carbs = ""
    @State private var fat = ""
    @State private var note = ""
    @State private var starred = false
    @State private var previewImage: UIImage?
    @State private var itemQuantities: [Double] = []
    @State private var totalsManuallyEdited = false
    @State private var confirmDelete = false
    @State private var loaded = false

    private var canSave: Bool {
        let hasName = !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let hasMacro = [kcal, protein, carbs, fat].contains { (parseNumber($0) ?? 0) > 0 }
        return hasName || hasMacro
    }

    private var confidenceLabel: LocalizedStringKey {
        switch aiDraft?.estimate.confidence {
        case "high": "High"
        case "low": "Low"
        default: "Medium"
        }
    }

    var body: some View {
        NavigationStack {
            Form {
                if let image = previewImage {
                    Section {
                        Image(uiImage: image)
                            .resizable()
                            .scaledToFill()
                            .frame(maxWidth: .infinity, maxHeight: 180)
                            .clipShape(.rect(cornerRadius: 10))
                            .listRowInsets(EdgeInsets(top: 8, leading: 12, bottom: 8, trailing: 12))
                    }
                }

                if let estimate = aiDraft?.estimate,
                   estimate.plausibilityWarning || !estimate.warnings.isEmpty {
                    let codes = estimate.warnings.isEmpty ? ["plausibility"] : estimate.warnings
                    Section {
                        ForEach(codes, id: \.self) { code in
                            Label {
                                Text(AIClient.warningMessage(for: code))
                                    .font(.subheadline)
                            } icon: {
                                Image(systemName: "exclamationmark.triangle.fill")
                                    .foregroundStyle(.orange)
                            }
                        }
                    } header: {
                        Text("Check estimate")
                    }
                }

                Section("Meal type") {
                    MealTypePicker(selection: $mealType)
                }

                Section {
                    TextField("Meal name", text: $name)
                    DatePicker("Date", selection: $date, in: ...Date.now, displayedComponents: .date)
                    Toggle("Include time", isOn: $includeTime)
                    if includeTime {
                        DatePicker("Time", selection: $time, displayedComponents: .hourAndMinute)
                    }
                }

                Section {
                    numberRow("Calories", unit: "kcal", text: manualMacroBinding($kcal))
                    numberRow("Protein", unit: "g", text: manualMacroBinding($protein))
                    numberRow("Carbs", unit: "g", text: manualMacroBinding($carbs))
                    numberRow("Fat", unit: "g", text: manualMacroBinding($fat))
                    if totalsManuallyEdited, let estimate = aiDraft?.estimate, !estimate.items.isEmpty {
                        Button("Recalculate from items", systemImage: "arrow.clockwise") {
                            totalsManuallyEdited = false
                            recalculateFromItemQuantities(estimate)
                        }
                    }
                } header: {
                    Text("Macros")
                } footer: {
                    if totalsManuallyEdited, let estimate = aiDraft?.estimate, !estimate.items.isEmpty {
                        Text("Totals were edited manually. Tap Recalculate from items to re-sum from item quantities.")
                    }
                }

                if let estimate = aiDraft?.estimate, !estimate.items.isEmpty {
                    Section {
                        ForEach(Array(estimate.items.enumerated()), id: \.offset) { idx, item in
                            let baseQty = item.baseQuantity
                            let step = item.quantityStep
                            let qty = idx < itemQuantities.count ? itemQuantities[idx] : baseQty
                            let isIncluded = qty > 0
                            let scaled = item.scaledMacros(for: qty)
                            let qtyBinding = Binding<Double>(
                                get: { idx < itemQuantities.count ? itemQuantities[idx] : baseQty },
                                set: { rawValue in
                                    guard idx < itemQuantities.count else { return }
                                    let snapped = rawValue < 0.05 ? 0.0 : min(AIWire.MealItemEstimate.maxQuantity, (rawValue * 100).rounded() / 100)
                                    itemQuantities[idx] = snapped
                                    if !totalsManuallyEdited {
                                        recalculateFromItemQuantities(estimate)
                                    }
                                }
                            )
                            VStack(alignment: .leading, spacing: 6) {
                                HStack(alignment: .firstTextBaseline) {
                                    Text(item.name)
                                        .font(.subheadline)
                                        .strikethrough(!isIncluded)
                                        .foregroundStyle(isIncluded ? .primary : .secondary)
                                    Spacer(minLength: 8)
                                    Text(verbatim: "\(Format.number(scaled.kcal, decimals: 0)) kcal")
                                        .font(.subheadline)
                                        .monospacedDigit()
                                        .foregroundStyle(.secondary)
                                }
                                if let portion = item.portion, !portion.isEmpty {
                                    Text(portion)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                                Text("P \(Format.number(scaled.protein, decimals: 1)) g · C \(Format.number(scaled.carbs, decimals: 1)) g · F \(Format.number(scaled.fat, decimals: 1)) g")
                                    .font(.caption)
                                    .monospacedDigit()
                                    .foregroundStyle(.secondary)
                                Stepper(
                                    value: qtyBinding,
                                    in: 0...AIWire.MealItemEstimate.maxQuantity,
                                    step: step
                                ) {
                                    Text(verbatim: quantityLabel(qty, unit: item.unit))
                                        .font(.subheadline.weight(.medium))
                                        .monospacedDigit()
                                        .foregroundStyle(isIncluded ? .primary : .secondary)
                                }
                            }
                            .padding(.vertical, 2)
                            .opacity(isIncluded ? 1.0 : 0.6)
                        }
                    } header: {
                        Text("Detected items")
                    } footer: {
                        VStack(alignment: .leading, spacing: 4) {
                            HStack(spacing: 4) {
                                Text("Confidence:")
                                Text(confidenceLabel)
                            }
                            if let assumptions = estimate.assumptions, !assumptions.isEmpty {
                                Text(assumptions)
                            }
                            Text("Adjust item quantities to recalculate totals. Set to 0 to exclude an item.")
                        }
                    }
                }

                Section {
                    TextField("Optional note", text: $note, axis: .vertical)
                        .lineLimit(2...4)
                        .onChange(of: note) { _, value in
                            if value.count > Nutrition.maxNoteCharacters {
                                note = String(value.prefix(Nutrition.maxNoteCharacters))
                            }
                        }
                } header: {
                    Text("Note")
                } footer: {
                    if starred {
                        Text("Starred for quick reuse. Stars live on this logged meal, so deleting it removes the star.")
                    }
                }

                if let onReestimate {
                    Section {
                        Button("Re-estimate with note", systemImage: "arrow.triangle.2.circlepath") {
                            onReestimate(mealType)
                        }
                    }
                }

                if existing != nil {
                    Section {
                        Button("Delete meal", role: .destructive) {
                            confirmDelete = true
                        }
                    }
                }
            }
            .keyboardDismissal()
            .navigationTitle(existing == nil ? "Log meal" : "Edit meal")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        starred.toggle()
                    } label: {
                        Image(systemName: starred ? "star.fill" : "star")
                            .foregroundStyle(starred ? .yellow : .secondary)
                    }
                    .accessibilityLabel(starred ? "Remove star" : "Star meal")
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { save() }
                        .disabled(!canSave)
                }
            }
            .confirmationDialog("Delete this meal?", isPresented: $confirmDelete, titleVisibility: .visible) {
                Button("Delete", role: .destructive) {
                    if let existing { model.deleteMeal(id: existing.id) }
                    dismiss()
                }
            } message: {
                if existing?.photoId != nil {
                    Text("This meal will be removed from your log. The photo is removed from this device later.")
                } else {
                    Text("This meal will be removed from your log.")
                }
            }
            .onAppear(perform: loadInitial)
        }
    }

    private func manualMacroBinding(_ state: Binding<String>) -> Binding<String> {
        Binding(
            get: { state.wrappedValue },
            set: { newValue in
                if state.wrappedValue != newValue {
                    state.wrappedValue = newValue
                    if aiDraft != nil {
                        totalsManuallyEdited = true
                    }
                }
            }
        )
    }

    private func quantityLabel(_ qty: Double, unit: String?) -> String {
        if qty <= 0 {
            return String(localized: "0 (Excluded)")
        }
        let num = Format.number(qty, decimals: 2)
        if let unit, !unit.isEmpty {
            return "\(num) \(unit)"
        }
        return "× \(num)"
    }

    private func numberRow(_ title: LocalizedStringKey, unit: String, text: Binding<String>) -> some View {
        LabeledContent {
            HStack(spacing: 4) {
                TextField("–", text: text)
                    .keyboardType(.decimalPad)
                    .multilineTextAlignment(.trailing)
                    .monospacedDigit()
                Text(unit).foregroundStyle(.secondary)
            }
        } label: {
            Text(title)
        }
    }

    private func parseNumber(_ s: String) -> Double? {
        let trimmed = s.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: ",", with: ".")
        guard let v = Double(trimmed), v.isFinite, v > 0 else { return nil }
        return v
    }

    private func recalculateFromItemQuantities(_ estimate: AIWire.MealEstimate) {
        let totals = AIWire.MealItemEstimate.scaledTotals(items: estimate.items, quantities: itemQuantities)
        guard totals.isNonZero else {
            kcal = ""
            protein = ""
            carbs = ""
            fat = ""
            return
        }
        kcal = totals.kcal > 0 ? Format.number(totals.kcal, decimals: 0) : ""
        protein = totals.protein > 0 ? Format.number(totals.protein, decimals: 1) : ""
        carbs = totals.carbs > 0 ? Format.number(totals.carbs, decimals: 1) : ""
        fat = totals.fat > 0 ? Format.number(totals.fat, decimals: 1) : ""
    }

    private func loadInitial() {
        guard !loaded else { return }
        loaded = true

        // Decode preview photo once so steppers and text edits never re-decode JPEG bytes (R18).
        if let raw = pendingPhotoData ?? aiDraft?.jpegData {
            previewImage = UIImage(data: raw)
        } else if let photoId = existing?.photoId ?? reuseTemplate?.photoId {
            previewImage = MealPhotos.image(for: photoId)
        }

        if let existing {
            name = existing.name
            // Preserve existing mealType verbatim (including nil) so editing never churns legacy rows.
            mealType = existing.mealType
            date = Day.date(existing.date) ?? .now
            if let t = existing.time {
                includeTime = true
                if let parsed = dateFromTimeString(t) {
                    time = parsed
                }
            } else {
                includeTime = false
            }
            kcal = existing.kcal.map { Format.number($0) } ?? ""
            protein = existing.protein.map { Format.number($0) } ?? ""
            carbs = existing.carbs.map { Format.number($0) } ?? ""
            fat = existing.fat.map { Format.number($0) } ?? ""
            starred = existing.starred
            note = existing.note ?? ""
        } else if let template = reuseTemplate {
            name = template.name
            mealType = template.mealType
            date = Day.date(defaultDate) ?? .now
            if defaultDate == model.today {
                includeTime = true
                time = .now
            } else if let t = template.time, let parsed = dateFromTimeString(t) {
                includeTime = true
                time = parsed
            } else {
                includeTime = false
            }
            kcal = template.kcal.map { Format.number($0) } ?? ""
            protein = template.protein.map { Format.number($0) } ?? ""
            carbs = template.carbs.map { Format.number($0) } ?? ""
            fat = template.fat.map { Format.number($0) } ?? ""
            starred = false
            note = template.note ?? ""
        } else {
            date = Day.date(defaultDate) ?? .now
            let effectiveCaptured = aiDraft?.captured ?? captured
            if let cap = effectiveCaptured, cap.day == defaultDate, let capDate = dateFromTimeString(cap.time) {
                includeTime = true
                time = capDate
            } else {
                includeTime = (defaultDate == model.today)
                time = .now
            }

            if let draft = aiDraft {
                // Meal type carried from `.confirm` is treated as explicit (even when cleared to nil).
                mealType = draft.mealType
                // Display server totals verbatim without re-summing individually rounded items.
                let estimate = draft.estimate
                name = estimate.name
                kcal = estimate.kcal > 0 ? Format.number(estimate.kcal, decimals: 0) : ""
                protein = estimate.protein > 0 ? Format.number(estimate.protein, decimals: 1) : ""
                carbs = estimate.carbs > 0 ? Format.number(estimate.carbs, decimals: 1) : ""
                fat = estimate.fat > 0 ? Format.number(estimate.fat, decimals: 1) : ""
                itemQuantities = estimate.items.map(\.baseQuantity)
                totalsManuallyEdited = false
                note = draft.note ?? ""
            } else if hasExplicitMealType {
                mealType = initialMealType
                note = initialNote ?? ""
            } else if defaultDate == model.today {
                let hour = Calendar.current.component(.hour, from: Date.now)
                mealType = Nutrition.MealType.suggested(forHour: hour)
                note = initialNote ?? ""
            } else {
                mealType = nil
                note = initialNote ?? ""
            }
        }
    }

    private func dateFromTimeString(_ raw: String) -> Date? {
        let parts = raw.split(separator: ":").compactMap { Int($0) }
        guard parts.count == 2 else { return nil }
        return Calendar.current.date(from: DateComponents(hour: parts[0], minute: parts[1]))
    }

    private func save() {
        let day = Day.iso(date)
        let timeStr: String?
        if includeTime {
            let comps = Calendar.current.dateComponents([.hour, .minute], from: time)
            timeStr = String(format: "%02d:%02d", comps.hour ?? 12, comps.minute ?? 0)
        } else {
            timeStr = nil
        }

        // Persist the EXIF-stripped JPEG only on Save (never on Cancel). Reused meals share `photoId`.
        var savedPhotoId = existing?.photoId ?? reuseTemplate?.photoId
        if existing == nil, reuseTemplate == nil, let jpegData = pendingPhotoData ?? aiDraft?.jpegData {
            let candidateId = UUID().uuidString.lowercased()
            if (try? MealPhotos.save(jpegData, photoId: candidateId)) != nil {
                savedPhotoId = candidateId
            }
        }

        let mealSource: Nutrition.Source = existing?.source
            ?? reuseTemplate?.source
            ?? ((aiDraft != nil || savedPhotoId != nil) ? .photo : .manual)
        let meal = Nutrition.Meal(
            id: existing?.id ?? RoutineOps.newId(now: model.now),
            date: day,
            time: timeStr,
            mealType: mealType,
            name: name.trimmingCharacters(in: .whitespacesAndNewlines),
            kcal: parseNumber(kcal),
            protein: parseNumber(protein),
            carbs: parseNumber(carbs),
            fat: parseNumber(fat),
            source: mealSource,
            photoId: savedPhotoId,
            starred: starred,
            note: Nutrition.cleanNote(note),
            ts: existing?.ts ?? 0
        )
        model.upsertMeal(meal)
        dismiss()
    }
}

/// Sheet for 1-tap reuse of starred or recent logged meals without calling AI again.
struct MealReuseSheet: View {
    private enum Scope: String, CaseIterable, Identifiable {
        case starred
        case recent
        var id: String { rawValue }
    }

    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss

    let defaultDate: String

    @State private var scope: Scope = .starred
    @State private var query = ""
    @State private var initializedScope = false
    @State private var editingTemplate: Nutrition.Meal?

    var body: some View {
        ZStack {
            if let template = editingTemplate {
                MealEditorSheet(reuseTemplate: template, defaultDate: defaultDate)
            } else {
                reuseNavigation
            }
        }
        .onAppear {
            if !initializedScope {
                initializedScope = true
                scope = Nutrition.starredMeals(model.root).isEmpty ? .recent : .starred
            }
        }
    }

    private var filteredMeals: [Nutrition.Meal] {
        let base = scope == .starred
            ? Nutrition.starredMeals(model.root)
            : Nutrition.recentUniqueMeals(model.root, limit: 20)
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return base }
        return base.filter { meal in
            meal.name.lowercased().contains(q)
                || (meal.note?.lowercased().contains(q) ?? false)
                || (meal.mealType?.localizedTitle.lowercased().contains(q) ?? false)
        }
    }

    private var reuseNavigation: some View {
        let meals = filteredMeals
        return NavigationStack {
            List {
                Section {
                    Picker("Filter", selection: $scope) {
                        Text("Starred").tag(Scope.starred)
                        Text("Recent").tag(Scope.recent)
                    }
                    .pickerStyle(.segmented)
                }

                Section {
                    if meals.isEmpty {
                        if !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                            ContentUnavailableView.search(text: query)
                        } else if scope == .starred {
                            ContentUnavailableView(
                                "No starred meals",
                                systemImage: "star",
                                description: Text("Star any logged meal to reuse it in one tap without AI.")
                            )
                        } else {
                            ContentUnavailableView(
                                "No recent meals",
                                systemImage: "fork.knife",
                                description: Text("Meals you log will appear here for quick reuse.")
                            )
                        }
                    } else {
                        ForEach(meals) { meal in
                            HStack(spacing: 10) {
                                Button {
                                    quickReuse(meal)
                                } label: {
                                    reuseRow(meal)
                                }
                                .buttonStyle(.plain)

                                Button {
                                    editingTemplate = meal
                                } label: {
                                    Image(systemName: "square.and.pencil")
                                        .font(.body)
                                        .foregroundStyle(.secondary)
                                        .frame(width: 36, height: 36)
                                        .contentShape(.rect)
                                }
                                .buttonStyle(.borderless)
                                .accessibilityLabel("Edit before saving")
                            }
                            .swipeActions(edge: .leading, allowsFullSwipe: true) {
                                Button {
                                    model.toggleMealStar(id: meal.id)
                                } label: {
                                    Label(meal.starred ? "Unstar" : "Star", systemImage: meal.starred ? "star.slash" : "star.fill")
                                }
                                .tint(.orange)
                            }
                        }
                    }
                } footer: {
                    Text("Tap a meal to log it again without calling AI. Stars live on the logged meal.")
                }
            }
            .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "Search meals")
            .navigationTitle("Reuse meal")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
            }
        }
    }

    private func reuseRow(_ meal: Nutrition.Meal) -> some View {
        let hasName = !meal.name.isEmpty
        let title = hasName ? meal.name : (meal.mealType?.localizedTitle ?? String(localized: "Meal"))
        let details = macroDetailLine(meal)
        return HStack(spacing: 10) {
            if let photoId = meal.photoId, let thumb = MealPhotos.image(for: photoId) {
                Image(uiImage: thumb)
                    .resizable()
                    .scaledToFill()
                    .frame(width: 44, height: 44)
                    .clipShape(.rect(cornerRadius: 8))
            }
            VStack(alignment: .leading, spacing: 2) {
                HStack(alignment: .firstTextBaseline, spacing: 5) {
                    if meal.starred {
                        Image(systemName: "star.fill")
                            .font(.caption)
                            .foregroundStyle(.yellow)
                    }
                    Text(title)
                        .font(.body)
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    if hasName, let badge = meal.mealType?.localizedTitle {
                        Text(verbatim: badge)
                            .font(.caption2.weight(.medium))
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Color(.tertiarySystemFill), in: Capsule())
                    }
                }
                if !details.isEmpty {
                    Text(verbatim: details)
                        .font(.caption)
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                if let note = meal.note, !note.isEmpty {
                    Text(note)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 0)
        }
        .contentShape(.rect)
    }

    private func quickReuse(_ template: Nutrition.Meal) {
        let timeStr: String?
        if defaultDate == model.today {
            let comps = Calendar.current.dateComponents([.hour, .minute], from: Date.now)
            timeStr = String(format: "%02d:%02d", comps.hour ?? 12, comps.minute ?? 0)
        } else {
            timeStr = template.time
        }
        let copy = Nutrition.reusedMeal(
            from: template,
            newId: RoutineOps.newId(now: model.now),
            date: defaultDate,
            time: timeStr
        )
        model.upsertMeal(copy)
        dismiss()
    }

    private func macroDetailLine(_ meal: Nutrition.Meal) -> String {
        var parts: [String] = []
        if let kcal = meal.kcal { parts.append("\(Format.number(kcal, decimals: 0)) kcal") }
        if let protein = meal.protein { parts.append("P \(Format.number(protein, decimals: 0))g") }
        if let carbs = meal.carbs { parts.append("C \(Format.number(carbs, decimals: 0))g") }
        if let fat = meal.fat { parts.append("F \(Format.number(fat, decimals: 0))g") }
        return parts.joined(separator: " · ")
    }
}

/// Sheet for configuring user overrides under `nutritionGoals`.
struct NutritionGoalsSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss

    @State private var kcal = ""
    @State private var protein = ""
    @State private var carbs = ""
    @State private var fat = ""
    @State private var proteinPerKg: Double = Nutrition.defaultProteinPerKg
    @State private var loaded = false

    private var weightKg: Double? {
        Nutrition.effectiveGoals(model.root).weightKgUsed
    }

    var body: some View {
        let stored = Nutrition.goals(model.root)
        let derivedPlaceholder: String = {
            guard let weightKg else { return "–" }
            let auto = Int((weightKg * proteinPerKg).rounded())
            return String(localized: "Auto (\(auto))")
        }()

        NavigationStack {
            Form {
                Section("Daily goals") {
                    goalRow("Calories", unit: "kcal", placeholder: "–", text: $kcal)
                    goalRow("Protein", unit: "g", placeholder: derivedPlaceholder, text: $protein)
                    goalRow("Carbs", unit: "g", placeholder: "–", text: $carbs)
                    goalRow("Fat", unit: "g", placeholder: "–", text: $fat)
                }

                Section {
                    Stepper(value: $proteinPerKg, in: 0.5...4.0, step: 0.1) {
                        LabeledContent("Protein per kg", value: "\(Format.number(proteinPerKg)) g/kg")
                            .monospacedDigit()
                    }
                } header: {
                    Text("Automatic protein goal")
                } footer: {
                    if let weightKg {
                        let auto = Int((weightKg * proteinPerKg).rounded())
                        Text("Used when no custom protein goal is set (\(Format.number(proteinPerKg)) g/kg × \(Format.number(weightKg)) kg = \(auto) g).")
                    } else {
                        Text("Used when no custom protein goal is set. Log your body weight to calculate automatically.")
                    }
                }

                if !stored.isEmpty {
                    Section {
                        Button("Reset to defaults", systemImage: "arrow.counterclockwise") {
                            model.setNutritionGoals(Nutrition.Goals())
                            dismiss()
                        }
                    }
                }
            }
            .keyboardDismissal()
            .navigationTitle("Nutrition goals")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { save() }
                }
            }
            .onAppear(perform: loadInitial)
        }
    }

    private func goalRow(_ title: LocalizedStringKey, unit: String, placeholder: String, text: Binding<String>) -> some View {
        LabeledContent {
            HStack(spacing: 4) {
                TextField(placeholder, text: text)
                    .keyboardType(.decimalPad)
                    .multilineTextAlignment(.trailing)
                    .monospacedDigit()
                Text(unit).foregroundStyle(.secondary)
            }
        } label: {
            Text(title)
        }
    }

    private func parse(_ s: String) -> Double? {
        let trimmed = s.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: ",", with: ".")
        guard let v = Double(trimmed), v.isFinite, v > 0 else { return nil }
        return v
    }

    private func loadInitial() {
        guard !loaded else { return }
        loaded = true
        let g = Nutrition.goals(model.root)
        kcal = g.kcal.map { Format.number($0) } ?? ""
        protein = g.protein.map { Format.number($0) } ?? ""
        carbs = g.carbs.map { Format.number($0) } ?? ""
        fat = g.fat.map { Format.number($0) } ?? ""
        proteinPerKg = g.proteinPerKg ?? Nutrition.defaultProteinPerKg
    }

    private func save() {
        let perKgRounded = (proteinPerKg * 10).rounded() / 10
        let perKgOverride: Double? = abs(perKgRounded - Nutrition.defaultProteinPerKg) < 0.001 ? nil : perKgRounded
        model.setNutritionGoals(Nutrition.Goals(
            kcal: parse(kcal),
            protein: parse(protein),
            carbs: parse(carbs),
            fat: parse(fat),
            proteinPerKg: perKgOverride
        ))
        dismiss()
    }
}
