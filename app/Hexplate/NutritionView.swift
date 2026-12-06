import HexplateCore
import SwiftUI

/// The Nutrition tab: daily macro progress, gap-aware trends, selected-day meals (Hexplate + live
/// external Apple Health entries), nutrition goals, and segmental body scanner overview.
struct NutritionView: View {
    private enum NutritionRoute: Hashable {
        case bodyScans
    }

    private enum NutritionSheet: Identifiable {
        case scanMeal(date: String)
        case reuseMeal(date: String)
        case addMeal(date: String)
        case editMeal(Nutrition.Meal)
        case goals
        case addScan(day: String?)
        case healthSources
        case coach
        case addSupplement
        case editSupplement(Supplements.Item)

        var id: String {
            switch self {
            case .scanMeal(let date): "scanMeal-\(date)"
            case .reuseMeal(let date): "reuseMeal-\(date)"
            case .addMeal(let date): "addMeal-\(date)"
            case .editMeal(let meal): "editMeal-\(meal.id)"
            case .goals: "goals"
            case .addScan(let day): "addScan-\(day ?? "new")"
            case .healthSources: "healthSources"
            case .coach: "coach"
            case .addSupplement: "addSupplement"
            case .editSupplement(let item): "editSupplement-\(item.id)"
            }
        }
    }

    @Environment(AppModel.self) private var model
    @Environment(HealthService.self) private var health
    @Environment(\.dynamicTypeSize) private var typeSize
    @AppStorage("health") private var healthEnabledStorage = false

    @State private var selectedDay: String = Day.today()
    @State private var period: Nutrition.Period = .week
    @State private var trendMetric: Nutrition.Metric = .kcal
    @State private var bodyMetric: BodyData.SegmentMetric = .muscle
    @State private var sheet: NutritionSheet?
    @State private var deferWeighIn = false
    @State private var initializedDay = false
    @State private var supplementsExpanded = false
    @State private var pendingDeleteSupplement: Supplements.Item?

    private var healthEnabled: Bool {
        _ = healthEnabledStorage
        return health.isEnabled(root: model.root)
    }

    private var refreshKey: String {
        let excluded = health.excludedSourceIds.sorted().joined(separator: ",")
        return "\(model.today)|\(selectedDay)|\(period.rawValue)|\(healthEnabled)|\(excluded)"
    }

    private func present(_ next: NutritionSheet) {
        model.nutritionSheetOpen = true
        sheet = next
    }

    var body: some View {
        let goals = Nutrition.effectiveGoals(model.root)
        let externalForDay: Nutrition.Macros? = health.externalByDay.map { $0[selectedDay] ?? .zero }
        let dayTotals = Nutrition.dailyTotals(model.root, day: selectedDay, external: externalForDay)
        let dayMeals = Nutrition.meals(model.root, on: selectedDay)
        let activeSupplements = Supplements.active(model.root, on: selectedDay)
        let countedMacroSupplements = Supplements.countedMacroItems(model.root, on: selectedDay)
        let externalMeals = health.externalItemsByDay[selectedDay] ?? []
        let series = Nutrition.dailySeries(model.root, period: period, today: model.today, externalByDay: health.externalByDay)
        let scans = BodyData.scanHistory(model.root)

        NavigationStack {
            List {
                if healthEnabled && health.authStatus == .shouldRequest {
                    Section {
                        Button("Enable new Health data", systemImage: "heart.badge.plus") {
                            Task {
                                _ = await health.authorise()
                                await health.refreshExternalNutrition(
                                    root: model.root,
                                    period: period,
                                    today: model.today,
                                    selectedDay: selectedDay
                                )
                            }
                        }
                    } footer: {
                        Text("Allow Apple Health nutrition permissions to read third-party meals and write your Hexplate meals.")
                    }
                    .bentoRowSurface()
                }

                // MARK: Summary & Day Selector

                Section {
                    daySwitcherRow
                        .listRowSeparator(.hidden)
                    MacroRatioBar(macros: dayTotals.total)
                }
                .bentoRowSurface()

                Section {
                    TelemetryStrip {
                        macroCell("Calories", unit: "", value: dayTotals.total.kcal, goal: goals.kcal)
                        macroCell(
                            "Protein",
                            unit: " g",
                            value: dayTotals.total.protein,
                            goal: goals.protein,
                            note: goals.proteinIsDerived ? "\(Format.number(goals.proteinPerKg)) g/kg" : nil
                        )
                        macroCell("Carbs", unit: " g", value: dayTotals.total.carbs, goal: goals.carbs)
                        macroCell("Fat", unit: " g", value: dayTotals.total.fat, goal: goals.fat)
                    }
                } footer: {
                    if dayTotals.supplements.isNonZero && !countedMacroSupplements.isEmpty {
                        let names = countedMacroSupplements
                            .map { $0.displayName(language: Theme.language) }
                            .joined(separator: ", ")
                        Text("Includes \(names).")
                    }
                    if healthEnabled && health.externalUnavailable {
                        Text("Health data unavailable. Showing Hexplate meals only.")
                    } else if let ext = dayTotals.external, ext.isNonZero {
                        Text("Includes \(Format.number(ext.kcal, decimals: 0)) kcal from Apple Health.")
                    }
                }
                .bentoFlushSection()

                // MARK: Supplements (Low-Emphasis, Manual + Coach)

                Section {
                    if activeSupplements.isEmpty {
                        Button {
                            present(.addSupplement)
                        } label: {
                            HStack(spacing: 8) {
                                Image(systemName: "plus.circle")
                                    .font(.footnote)
                                    .foregroundStyle(Theme.Ink.secondary)
                                    .accessibilityHidden(true)
                                Text("Add supplement")
                                    .font(.footnote)
                                    .foregroundStyle(Theme.Ink.secondary)
                                Spacer(minLength: 4)
                                Image(systemName: "chevron.right")
                                    .font(.caption2.weight(.semibold))
                                    .foregroundStyle(Theme.Ink.tertiary)
                                    .accessibilityHidden(true)
                            }
                        }
                        .buttonStyle(.plain)
                    } else {
                        DisclosureGroup(isExpanded: $supplementsExpanded) {
                            ForEach(activeSupplements) { item in
                                Button {
                                    present(.editSupplement(item))
                                } label: {
                                    supplementRow(item, counted: item.countsMacros(on: selectedDay) && item.dailyMacros.isNonZero)
                                }
                                .buttonStyle(.plain)
                                .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                                    Button("Stop") {
                                        try? model.stopSupplement(id: item.id)
                                    }
                                    .tint(.orange)
                                    Button("Delete", role: .destructive) {
                                        pendingDeleteSupplement = item
                                    }
                                    .tint(.red)
                                }
                            }
                            Button {
                                present(.addSupplement)
                            } label: {
                                Label("Add supplement", systemImage: "plus")
                                    .font(.footnote)
                                    .foregroundStyle(Theme.Ink.secondary)
                            }
                            Button {
                                present(.coach)
                            } label: {
                                Label("Ask Coach", systemImage: "sparkles")
                                    .font(.footnote)
                                    .foregroundStyle(Theme.Ink.secondary)
                            }
                        } label: {
                            HStack(alignment: .firstTextBaseline, spacing: 6) {
                                Text("Supplements")
                                    .font(.subheadline)
                                    .foregroundStyle(Theme.Ink.secondary)
                                Spacer(minLength: 8)
                                Text("\(activeSupplements.count)")
                                    .font(.footnote)
                                    .foregroundStyle(Theme.Ink.tertiary)
                                    .monospacedDigit()
                            }
                        }
                    }
                }
                .bentoRowSurface()

                // MARK: Meals for Selected Day (grouped by slot)

                ForEach(Nutrition.MealType.allCases) { slot in
                    let meals = dayMeals.filter { $0.mealType == slot }
                    if !meals.isEmpty {
                        Section {
                            ForEach(meals) { mealButton($0) }
                        } header: {
                            Text(verbatim: slot.localizedTitle).editorialHeader()
                        }
                        .bentoRowSurface()
                    }
                }

                let untyped = dayMeals.filter { $0.mealType == nil }
                if !untyped.isEmpty || !externalMeals.isEmpty {
                    Section {
                        ForEach(untyped) { mealButton($0) }
                        ForEach(externalMeals) { ext in
                            externalMealRow(ext)
                        }
                    } header: {
                        Text("Other").editorialHeader()
                    }
                    .bentoRowSurface()
                }

                Section {
                    if dayMeals.isEmpty && externalMeals.isEmpty {
                        Text("No meals logged.")
                            .font(.subheadline)
                            .foregroundStyle(Theme.Ink.secondary)
                    }

                    Button("Scan meal", systemImage: "camera.viewfinder") {
                        present(.scanMeal(date: selectedDay))
                    }

                    Button("Reuse meal", systemImage: "star.square.on.square") {
                        present(.reuseMeal(date: selectedDay))
                    }

                    Button("Log meal", systemImage: "plus") {
                        present(.addMeal(date: selectedDay))
                    }
                } header: {
                    if dayMeals.isEmpty && externalMeals.isEmpty {
                        Text("Meals").editorialHeader()
                    }
                }
                .bentoRowSurface()

                // MARK: Daily Trends

                Section {
                    QuietInlineTabs(
                        label: "Period",
                        options: Nutrition.Period.allCases.map {
                            QuietInlineTabs.Option(value: $0, title: LocalizedStringKey($0.rawValue))
                        },
                        selection: $period
                    )
                    .padding(.vertical, -4)

                    QuietInlineTabs(
                        label: "Metric",
                        options: [
                            .init(value: .kcal, title: "Calories"),
                            .init(value: .protein, title: "Protein"),
                            .init(value: .carbs, title: "Carbs"),
                            .init(value: .fat, title: "Fat"),
                        ],
                        selection: $trendMetric
                    )
                    .padding(.vertical, -4)

                    if series.isEmpty {
                        Text("No nutrition data in this period.")
                            .font(.subheadline)
                            .foregroundStyle(Theme.Ink.secondary)
                    } else {
                        let unit = metricUnit(trendMetric)
                        let splineData: [QuietSplineDatum] = series.compactMap { point in
                            guard let d = Day.date(point.day) else { return nil }
                            let y = point.total.value(for: trendMetric)
                            let spoken = d.formatted(.dateTime.day().month(.abbreviated).locale(Theme.locale))
                            return QuietSplineDatum(
                                id: point.day,
                                date: d,
                                value: y,
                                series: point.run,
                                valueText: "\(Format.number(y, decimals: 0)) \(unit)",
                                spokenLabel: spoken
                            )
                        }
                        QuietSplineChart(
                            data: splineData,
                            yAxisTitle: unit,
                            accessibilityTitle: trendAccessibilityLabel,
                            goalLine: goals.value(for: trendMetric),
                            xDomain: trendXDomain,
                            includesZeroY: true,
                            height: 176
                        )
                        .padding(.vertical, 4)
                    }
                } header: {
                    Text("Daily trends").editorialHeader()
                }
                .bentoRowSurface()

                // MARK: Body Composition

                if Modules.isOn(model.root, "body") {
                    Section {
                        if let latest = scans.last {
                            if latest.hasSegmentalMuscle || latest.hasSegmentalFat {
                                SegmentalBodyCard(
                                    scan: latest,
                                    female: model.root["body"] == .string("female"),
                                    metric: $bodyMetric
                                )
                            }

                            let previous = scans.dropLast().last
                            if let bf = latest.bodyFat {
                                scanRow("Body fat", value: bf, previous: previous?.bodyFat, unit: "%")
                            }
                            if let mm = latest.muscleMass {
                                scanRow("Muscle mass", value: mm, previous: previous?.muscleMass, unit: "kg")
                            }

                            NavigationLink(value: NutritionRoute.bodyScans) {
                                LabeledContent("Body scans", value: "\(scans.count)")
                            }
                        } else {
                            Text("No body scans yet.")
                                .font(.subheadline)
                                .foregroundStyle(Theme.Ink.secondary)
                        }

                        Button("Add scan", systemImage: "figure.arms.open") {
                            present(.addScan(day: nil))
                        }
                    } header: {
                        Text("Body composition").editorialHeader()
                    } footer: {
                        if scans.count >= 2 {
                            Text("Change since the previous scan.")
                        }
                    }
                    .bentoRowSurface()
                }
            }
            .bentoListCanvas()
            .navigationTitle("Nutrition")
            .navigationDestination(for: NutritionRoute.self) { route in
                switch route {
                case .bodyScans:
                    BodyScanView { day in
                        present(.addScan(day: day))
                    }
                }
            }
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Log meal", systemImage: "plus") {
                        present(.addMeal(date: selectedDay))
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Menu("More", systemImage: "ellipsis") {
                        Button("Nutrition goals", systemImage: "target") {
                            present(.goals)
                        }
                        if Modules.isOn(model.root, "body") {
                            Button("Add scan", systemImage: "figure.arms.open") {
                                present(.addScan(day: nil))
                            }
                        }
                        if healthEnabled {
                            Button("Nutrition sources", systemImage: "heart.text.square") {
                                present(.healthSources)
                            }
                        }
                    }
                }
            }
            // Clear `nutritionSheetOpen` ONLY in `onDismiss` so ProfileView waits until dismissal finishes.
            .sheet(item: $sheet, onDismiss: {
                deferWeighIn = false
                model.nutritionSheetOpen = false
            }) { active in
                switch active {
                case .scanMeal(let date):
                    AIMealCaptureSheet(defaultDate: date, deferWeighIn: $deferWeighIn)
                case .reuseMeal(let date):
                    MealReuseSheet(defaultDate: date)
                case .addMeal(let date):
                    MealEditorSheet(existing: nil, defaultDate: date)
                case .editMeal(let meal):
                    MealEditorSheet(existing: meal, defaultDate: meal.date)
                case .goals:
                    NutritionGoalsSheet()
                case .addScan(let day):
                    BodyScanSheet(initialDay: day)
                case .healthSources:
                    NavigationStack {
                        HealthNutritionSourcesPage()
                            .toolbar {
                                ToolbarItem(placement: .confirmationAction) {
                                    Button("Done") { sheet = nil }
                                }
                            }
                    }
                case .coach:
                    CoachSheet()
                case .addSupplement:
                    SupplementEditorSheet(existing: nil)
                case .editSupplement(let item):
                    SupplementEditorSheet(existing: item)
                }
            }
            .confirmationDialog(
                "Delete supplement?",
                isPresented: Binding(
                    get: { pendingDeleteSupplement != nil },
                    set: { if !$0 { pendingDeleteSupplement = nil } }
                ),
                titleVisibility: .visible,
                presenting: pendingDeleteSupplement
            ) { item in
                Button("Delete", role: .destructive) {
                    model.deleteSupplement(id: item.id)
                    pendingDeleteSupplement = nil
                }
                Button("Stop taking instead") {
                    try? model.stopSupplement(id: item.id)
                    pendingDeleteSupplement = nil
                }
                Button("Cancel", role: .cancel) {
                    pendingDeleteSupplement = nil
                }
            } message: { _ in
                Text("Removes it from past nutrition totals too. Use Stop if you took it.")
            }
            .onAppear {
                if !initializedDay {
                    initializedDay = true
                    selectedDay = model.today
                }
            }
            .onChange(of: model.today) { oldToday, newToday in
                if selectedDay == oldToday {
                    selectedDay = newToday
                }
            }
            .onChange(of: model.weighInRequested) {
                if model.weighInRequested && sheet != nil && !deferWeighIn {
                    sheet = nil
                }
            }
            .task(id: refreshKey) {
                await health.refreshAuthStatus()
                await health.refreshExternalNutrition(
                    root: model.root,
                    period: period,
                    today: model.today,
                    selectedDay: selectedDay
                )
            }
        }
    }

    // MARK: - Subviews

    private var daySwitcherRow: some View {
        HStack {
            Button {
                if let prev = Day.adding(-1, to: selectedDay) { selectedDay = prev }
            } label: {
                Image(systemName: "chevron.left")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Theme.Ink.primary)
                    .frame(width: 34, height: 34)
                    .background(Theme.Surface.inset, in: Circle())
                    .frame(width: 44, height: 44)
                    .contentShape(.rect)
            }
            .buttonStyle(.borderless)
            .accessibilityLabel("Previous day")

            Spacer(minLength: 0)

            Text(dayHeading(selectedDay))
                .font(.headline)
                .foregroundStyle(Theme.Ink.primary)
                .lineLimit(1)
                .minimumScaleFactor(0.8)

            Spacer(minLength: 0)

            Button {
                if let next = Day.adding(1, to: selectedDay), next <= model.today {
                    selectedDay = next
                }
            } label: {
                Image(systemName: "chevron.right")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(selectedDay >= model.today ? Theme.Ink.tertiary : Theme.Ink.primary)
                    .frame(width: 34, height: 34)
                    .background(Theme.Surface.inset, in: Circle())
                    .frame(width: 44, height: 44)
                    .contentShape(.rect)
            }
            .buttonStyle(.borderless)
            .disabled(selectedDay >= model.today)
            .accessibilityLabel("Next day")
        }
        .listRowInsets(EdgeInsets(top: 4, leading: 8, bottom: 4, trailing: 8))
    }

    private func dayHeading(_ iso: String) -> String {
        if iso == model.today { return String(localized: "Today") }
        return Day.date(iso)?.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated).locale(Theme.locale)) ?? iso
    }

    private func macroCell(_ title: LocalizedStringKey, unit: String, value: Double, goal: Double?, note: String? = nil) -> LedgerMetricCell {
        let goal = goal.flatMap { $0 > 0 ? $0 : nil }
        return LedgerMetricCell(
            title: title,
            value: Format.number(value, decimals: 0) + unit,
            delta: goal.map { String(localized: "of \(Format.number($0, decimals: 0))") },
            progress: goal.map { value / $0 },
            note: note
        )
    }

    private func scanRow(_ title: LocalizedStringKey, value: Double, previous: Double?, unit: String) -> some View {
        LabeledContent(title) {
            HStack(spacing: 8) {
                if let previous {
                    StatusPill(verbatim: signedDelta(value - previous), color: Theme.Ink.secondary)
                }
                Text(verbatim: "\(Format.number(value)) \(unit)")
            }
        }
        .monospacedDigit()
    }

    private func mealButton(_ meal: Nutrition.Meal) -> some View {
        Button {
            present(.editMeal(meal))
        } label: {
            mealRow(meal)
        }
        .buttonStyle(.plain)
        .swipeActions(edge: .leading, allowsFullSwipe: true) {
            Button {
                model.toggleMealStar(id: meal.id)
            } label: {
                Label(meal.starred ? "Unstar" : "Star", systemImage: meal.starred ? "star.slash" : "star.fill")
            }
            .tint(.orange)
        }
        .swipeActions(edge: .trailing, allowsFullSwipe: true) {
            Button("Delete", role: .destructive) {
                model.deleteMeal(id: meal.id)
            }
        }
    }

    private func supplementRow(_ item: Supplements.Item, counted: Bool) -> some View {
        let doseText = Supplements.formatDose(dose: item.dose, unit: item.unit)
        let title = item.displayName(language: Theme.language)
        return HStack(alignment: .firstTextBaseline, spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(verbatim: title)
                        .font(.subheadline)
                        .foregroundStyle(counted ? Theme.Ink.primary : Theme.Ink.secondary)
                    if let doseText {
                        Text(verbatim: "· \(doseText)")
                            .font(.footnote)
                            .foregroundStyle(Theme.Ink.secondary)
                            .monospacedDigit()
                            .accessibilityLabel(doseText)
                    }
                }
                if counted {
                    let m = item.dailyMacros
                    let parts = [
                        m.kcal > 0 ? "\(Format.number(m.kcal, decimals: 0)) kcal" : nil,
                        m.protein > 0 ? "\(Format.number(m.protein, decimals: 0)) g P" : nil,
                        m.carbs > 0 ? "\(Format.number(m.carbs, decimals: 0)) g C" : nil,
                        m.fat > 0 ? "\(Format.number(m.fat, decimals: 0)) g F" : nil,
                    ].compactMap { $0 }
                    if !parts.isEmpty {
                        Text(verbatim: parts.joined(separator: " · "))
                            .font(.caption)
                            .foregroundStyle(Theme.Ink.tertiary)
                            .monospacedDigit()
                    }
                }
                if let note = item.note, !note.isEmpty {
                    Text(verbatim: note)
                        .font(.caption)
                        .foregroundStyle(Theme.Ink.tertiary)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 6)
            if counted {
                StatusPill(text: "Counted", color: Theme.Ink.secondary)
            }
        }
        .padding(.vertical, 1)
    }

    private func mealRow(_ meal: Nutrition.Meal) -> some View {
        let title = !meal.name.isEmpty ? meal.name : (meal.mealType?.localizedTitle ?? String(localized: "Meal"))
        let details = macroDetailLine(kcal: meal.kcal, protein: meal.protein, carbs: meal.carbs, fat: meal.fat)
        let rowLayout = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 2))
            : AnyLayout(HStackLayout(alignment: .center, spacing: 10))
        return rowLayout {
            VStack(alignment: .leading, spacing: 3) {
                HStack(alignment: .firstTextBaseline, spacing: 5) {
                    if meal.starred {
                        Image(systemName: "star.fill")
                            .font(.caption)
                            .foregroundStyle(.yellow)
                            .accessibilityLabel("Starred")
                    }
                    Text(title)
                        .font(.body)
                        .foregroundStyle(Theme.Ink.primary)
                }
                if !details.isEmpty {
                    Text(verbatim: details)
                        .font(.caption)
                        .monospacedDigit()
                        .foregroundStyle(Theme.Ink.secondary)
                }
                if let note = meal.note, !note.isEmpty {
                    Text(note)
                        .font(.caption2)
                        .foregroundStyle(Theme.Ink.tertiary)
                        .lineLimit(1)
                }
            }
            if !typeSize.isAccessibilitySize {
                Spacer(minLength: 0)
            }
            if let time = meal.time {
                Text(verbatim: time)
                    .font(.caption)
                    .monospacedDigit()
                    .foregroundStyle(Theme.Ink.secondary)
            }
        }
        .contentShape(.rect)
        .accessibilityElement(children: .combine)
    }

    private func externalMealRow(_ ext: ExternalMealSummary) -> some View {
        let details = macroDetailLine(
            kcal: Nutrition.positive(ext.macros.kcal),
            protein: Nutrition.positive(ext.macros.protein),
            carbs: Nutrition.positive(ext.macros.carbs),
            fat: Nutrition.positive(ext.macros.fat)
        )
        let rowLayout = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 2))
            : AnyLayout(HStackLayout(alignment: .center, spacing: 10))
        return rowLayout {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 5) {
                    Image(systemName: "heart.fill")
                        .font(.caption2)
                        .foregroundStyle(Theme.Ink.secondary)
                        .accessibilityHidden(true)
                    Text(ext.name)
                        .font(.body)
                        .foregroundStyle(Theme.Ink.primary)
                }
                Text(verbatim: details.isEmpty ? ext.sourceName : "\(ext.sourceName) · \(details)")
                    .font(.caption)
                    .monospacedDigit()
                    .foregroundStyle(Theme.Ink.secondary)
            }
            if !typeSize.isAccessibilitySize {
                Spacer(minLength: 0)
            }
            if let time = ext.time {
                Text(verbatim: time)
                    .font(.caption)
                    .monospacedDigit()
                    .foregroundStyle(Theme.Ink.secondary)
            }
        }
        .accessibilityElement(children: .combine)
    }

    private var trendXDomain: ClosedRange<Date>? {
        guard let range = Nutrition.periodRange(period, today: model.today),
              let start = Day.date(range.from),
              let end = Day.date(range.to),
              start <= end else { return nil }
        return start...end
    }

    private func macroDetailLine(kcal: Double?, protein: Double?, carbs: Double?, fat: Double?) -> String {
        var parts: [String] = []
        if let kcal { parts.append("\(Format.number(kcal, decimals: 0)) kcal") }
        if let protein { parts.append("P \(Format.number(protein, decimals: 0))g") }
        if let carbs { parts.append("C \(Format.number(carbs, decimals: 0))g") }
        if let fat { parts.append("F \(Format.number(fat, decimals: 0))g") }
        return parts.joined(separator: " · ")
    }

    private func metricUnit(_ m: Nutrition.Metric) -> String {
        m == .kcal ? "kcal" : "g"
    }

    private var trendAccessibilityLabel: LocalizedStringKey {
        switch trendMetric {
        case .kcal: "Daily calories over time"
        case .protein: "Daily protein over time"
        case .carbs: "Daily carbs over time"
        case .fat: "Daily fat over time"
        }
    }
}

/// Where the day's energy came from (4 kcal per gram of protein and carbs, 9 per gram of fat).
/// Hidden on a day with no macros.
private struct MacroRatioBar: View {
    let macros: Nutrition.Macros

    private struct Part: Identifiable {
        let id: String
        let name: String
        let kcal: Double
        let color: Color
    }

    private var parts: [Part] {
        [
            Part(id: "p", name: String(localized: "Protein"), kcal: macros.protein * 4, color: Theme.accent),
            Part(id: "c", name: String(localized: "Carbs"), kcal: macros.carbs * 4, color: Theme.accent.opacity(0.55)),
            Part(id: "f", name: String(localized: "Fat"), kcal: macros.fat * 9, color: Theme.accent.opacity(0.25)),
        ]
    }

    var body: some View {
        let parts = parts
        let total = parts.reduce(0) { $0 + $1.kcal }
        if total > 0 {
            let labels = parts.map { "\($0.name) \(Int(($0.kcal / total * 100).rounded()))%" }
            VStack(alignment: .leading, spacing: 8) {
                GeometryReader { proxy in
                    HStack(spacing: 0) {
                        ForEach(parts) { part in
                            part.color.frame(width: proxy.size.width * part.kcal / total)
                        }
                    }
                }
                .frame(height: 10)
                .clipShape(.capsule)

                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 14) { legend(parts, labels) }
                    VStack(alignment: .leading, spacing: 4) { legend(parts, labels) }
                }
            }
            .padding(.vertical, 4)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Macro energy split")
            .accessibilityValue(labels.joined(separator: ", "))
        }
    }

    private func legend(_ parts: [Part], _ labels: [String]) -> some View {
        ForEach(Array(zip(parts, labels)), id: \.0.id) { part, label in
            HStack(spacing: 5) {
                Circle().fill(part.color).frame(width: 8, height: 8)
                Text(verbatim: label)
                    .font(.caption)
                    .monospacedDigit()
                    .foregroundStyle(Theme.Ink.secondary)
                    .lineLimit(1)
            }
        }
    }
}
