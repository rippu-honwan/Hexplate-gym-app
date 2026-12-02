import HexplateCore
import SwiftUI

/// The Profile tab: Settings, motivation cards, body weight, latest workout, training calendar,
/// 1RM progress, and last week's muscle targets.
struct ProfileView: View {
    private enum ProfileRoute: Hashable { case history }

    private struct DayWorkouts: Identifiable {
        let id: String
        let workoutIds: [String]
    }

    @Environment(AppModel.self) private var model
    @State private var path = NavigationPath()
    @State private var settings = false
    @State private var importing = false
    @State private var logging = false
    @State private var pickingDay: DayWorkouts?
    @State private var pendingWorkoutId: String?

    private var weekStart: Int { model.root["weekStart"] == .number(0) ? 0 : 1 }

    var body: some View {
        @Bindable var model = model
        let bodyOn = Modules.isOn(model.root, "body")
        let motivationOn = Modules.isOn(model.root, "motivation")
        let strengthOn = Modules.isOn(model.root, "strength")
        let lastWeight = bodyOn ? BodyData.weights(model.root).last : nil
        let weekAvg = bodyOn ? BodyData.weekAverage(model.root, today: model.today) : nil
        let rmRows = strengthOn ? Stats.groupRMProgress(model.root, today: model.today, catalog: model.catalog) : []

        NavigationStack(path: $path) {
            List {
                // MARK: Profile Bento Hero Summary

                Section {
                    profileHeroGrid(
                        bodyOn: bodyOn,
                        motivationOn: motivationOn,
                        strengthOn: strengthOn,
                        lastWeight: lastWeight,
                        weekAvg: weekAvg,
                        rmRows: rmRows
                    )
                    .bentoFlushSection()
                }

                if motivationOn {
                    WrappedHomeSection()
                        .bentoRowSurface()
                    StreakPartySection()
                        .bentoRowSurface()
                    ChallengesSection()
                        .bentoRowSurface()
                }

                // Look & Home -> Body weight (S.showWeightCard, Body module): latest weigh-in, weekly avg, and one-tap logging.
                if bodyOn, model.root["showWeightCard"] != .bool(false) {
                    Section {
                        LabeledContent("Body weight") {
                            Text(lastWeight.map { "\(Format.number($0.weight, decimals: model.settings.weightDecimals)) \(model.settings.unit)" } ?? "–")
                                .font(.system(.body, design: .rounded).weight(.medium))
                                .monospacedDigit()
                        }
                        if let week = weekAvg {
                            LabeledContent("This week avg") {
                                HStack(spacing: 6) {
                                    Text("\(Format.number(week.avg, decimals: model.settings.weightDecimals)) \(model.settings.unit)")
                                    if let d = week.delta {
                                        Text("(\(signedDelta(d, decimals: model.settings.weightDecimals)))")
                                            .foregroundStyle(Theme.Ink.secondary)
                                    }
                                }
                                .monospacedDigit()
                            }
                        }
                        Button(lastWeight?.day == model.today ? "Change today’s weight" : "Log weight", systemImage: "scalemass") {
                            model.presentWeightSheet = true
                        }
                    }
                    .bentoRowSurface()
                }

                if let latest = model.months.first?.items.first {
                    Section("Latest workout") {
                        NavigationLink(value: WorkoutLink(id: latest.id)) { WorkoutRow(item: latest) }
                    }
                    .bentoRowSurface()
                }

                Section("Training calendar") {
                    TrainingCalendarView(
                        byDay: Stats.workoutsByDay(model.root),
                        today: model.today,
                        weekStart: weekStart
                    ) { iso, ids in
                        let validIds = ids.filter { model.workout(id: $0) != nil }
                        guard !validIds.isEmpty else { return }
                        if validIds.count == 1 {
                            path.append(WorkoutLink(id: validIds[0]))
                        } else {
                            pickingDay = DayWorkouts(id: iso, workoutIds: validIds)
                        }
                    }

                    if model.months.isEmpty {
                        Label {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("No workouts yet")
                                    .font(.headline)
                                    .foregroundStyle(Theme.Ink.primary)
                                Text("Import your backup to see your history here.")
                                    .font(.subheadline)
                                    .foregroundStyle(Theme.Ink.secondary)
                            }
                        } icon: {
                            Image(systemName: "dumbbell")
                                .foregroundStyle(.tint)
                                .accessibilityHidden(true)
                        }
                        Button("Import data", systemImage: "square.and.arrow.down") { importing = true }
                    } else {
                        NavigationLink(value: ProfileRoute.history) {
                            LabeledContent("All workouts", value: "\(model.history?.workouts.count ?? 0)")
                        }
                    }
                }
                .bentoRowSurface()

                if strengthOn {
                    RMProgressSection(rows: rmRows)
                }

                LastWeekTargetsSection()
            }
            .bentoListCanvas()
            .navigationTitle("Profile")
            .workoutDestination()
            .navigationDestination(for: LiftLink.self) { OneRepMaxView(id: $0.id) }
            .navigationDestination(for: ProfileRoute.self) { route in
                switch route {
                case .history:
                    HistoryListView(importing: $importing, logging: $logging)
                }
            }
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Settings", systemImage: "gearshape") { settings = true }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Menu("More", systemImage: "ellipsis") {
                        Button("Log a past workout", systemImage: "calendar.badge.plus") { logging = true }
                            .disabled(model.active != nil)
                        Button("Import data", systemImage: "square.and.arrow.down") { importing = true }
                    }
                }
            }
            .sheet(isPresented: $settings, onDismiss: drainWeighInRequest) { SettingsView() }
            .sheet(isPresented: $model.presentWeightSheet) { WeightEntry() }
            .sheet(isPresented: $importing, onDismiss: drainWeighInRequest) { ImportView() }
            .sheet(isPresented: $logging, onDismiss: {
                if model.isBackfill {
                    model.showWorkout = true
                } else {
                    drainWeighInRequest()
                }
            }) { LogPastWorkoutSheet() }
            .sheet(item: $pickingDay, onDismiss: {
                if let id = pendingWorkoutId {
                    pendingWorkoutId = nil
                    path.append(WorkoutLink(id: id))
                } else {
                    drainWeighInRequest()
                }
            }) { day in
                DayWorkoutPickerSheet(iso: day.id, workoutIds: day.workoutIds) { chosenId in
                    pendingWorkoutId = chosenId
                    pickingDay = nil
                }
            }
            .onAppear(perform: drainWeighInRequest)
            .onChange(of: model.weighInRequested) { drainWeighInRequest() }
            .onChange(of: model.nutritionSheetOpen) {
                if !model.nutritionSheetOpen { drainWeighInRequest() }
            }
            .onChange(of: model.homeSheetOpen) {
                if !model.homeSheetOpen { drainWeighInRequest() }
            }
            .onChange(of: model.analysisSheetOpen) {
                if !model.analysisSheetOpen { drainWeighInRequest() }
            }
        }
    }

    private func profileHeroGrid(
        bodyOn: Bool,
        motivationOn: Bool,
        strengthOn: Bool,
        lastWeight: BodyData.Reading?,
        weekAvg: BodyData.WeekAverage?,
        rmRows: [Stats.GroupRMProgress]
    ) -> some View {
        let unit = model.settings.unit
        let decimals = model.settings.weightDecimals
        let totalWorkouts = model.history?.workouts.count ?? 0
        let streak = motivationOn ? WidgetData.streak(model.root, today: model.today) : nil
        let overall = rmRows.first { $0.id == "Overall" }

        let weightValue = lastWeight.map { "\(Format.number($0.weight, decimals: decimals)) \(unit)" } ?? "–"
        let weightDetail: String = if let d = weekAvg?.delta {
            "\(signedDelta(d, decimals: decimals)) \(unit)"
        } else {
            String(localized: "Log weight")
        }

        let (rmValue, rmDetail): (String, String) = {
            if let d = overall?.change4w {
                let primary = d.pct.map { "\(signedDelta($0))%" } ?? "\(signedDelta(d.delta)) \(unit)"
                return (primary, "\(Format.number(d.current)) \(unit)")
            }
            if let current = overall?.current {
                return ("\(Format.number(current)) \(unit)", String(localized: "4 weeks"))
            }
            return ("–", String(localized: "4 weeks"))
        }()

        return KPIGrid {
            if bodyOn {
                KPISheenTile(
                    title: "Body weight",
                    value: weightValue,
                    detail: weightDetail,
                    systemImage: "scalemass.fill",
                    style: .accent
                ) {
                    model.presentWeightSheet = true
                }
            }

            KPISheenTile(
                title: "Workouts",
                value: "\(totalWorkouts)",
                detail: String(localized: "All time"),
                systemImage: "figure.strengthtraining.traditional",
                style: bodyOn ? .neutral : .accent,
                action: model.months.isEmpty ? nil : { path.append(ProfileRoute.history) }
            )

            if let streak {
                KPISheenTile(
                    title: "Week streak",
                    value: "\(streak.current)",
                    detail: tr("Best: {0}", streak.best),
                    systemImage: "flame.fill",
                    style: .neutral
                )
            }

            if strengthOn {
                KPISheenTile(
                    title: "1RM (4w)",
                    value: rmValue,
                    detail: rmDetail,
                    systemImage: "bolt.fill",
                    style: .accent
                )
            }
        }
    }

    private func drainWeighInRequest() {
        guard model.weighInRequested, !model.showWorkout, model.wrappedYear == nil, !model.nutritionSheetOpen, !model.homeSheetOpen, !model.analysisSheetOpen else { return }
        if model.presentWeightSheet {
            model.weighInRequested = false
            return
        }
        if settings || importing || logging || pickingDay != nil {
            settings = false
            importing = false
            logging = false
            pickingDay = nil
            return
        }
        model.weighInRequested = false
        model.presentWeightSheet = true
    }
}

private func signedDelta(_ value: Double, decimals: Int = 1) -> String {
    let text = Format.number(abs(value), decimals: decimals)
    if text == "0" { return "0" }
    return (value > 0 ? "+" : "-") + text
}

/// Disambiguation picker when a calendar day contains more than one logged workout.
private struct DayWorkoutPickerSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let iso: String
    let workoutIds: [String]
    let onPick: (String) -> Void

    private var itemsById: [String: AppModel.Item] {
        var map: [String: AppModel.Item] = [:]
        for month in model.months {
            for item in month.items { map[item.id] = item }
        }
        return map
    }

    var body: some View {
        let lookup = itemsById
        let title = Day.date(iso)?.formatted(.dateTime.day().month(.wide).year().locale(Theme.locale)) ?? iso
        NavigationStack {
            List {
                ForEach(workoutIds, id: \.self) { id in
                    Button {
                        onPick(id)
                    } label: {
                        if let item = lookup[id] {
                            WorkoutRow(item: item)
                        } else if let workout = model.workout(id: id) {
                            Text(workout.name ?? "Workout").font(.headline)
                        }
                    }
                    .buttonStyle(.plain)
                }
            }
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
            }
        }
        .presentationDetents([.medium, .large])
    }
}

/// Estimated 1RM progress across Chest, Back, Shoulders, Legs, and Overall (4 weeks vs first record).
private struct RMProgressSection: View {
    private enum Comparison: String, CaseIterable, Identifiable {
        case fourWeeks = "4 weeks"
        case firstRecord = "First record"
        var id: String { rawValue }
    }

    @Environment(AppModel.self) private var model
    @Environment(\.dynamicTypeSize) private var typeSize
    let rows: [Stats.GroupRMProgress]
    @State private var comparison: Comparison = .fourWeeks

    private let comparisonOptions: [QuietInlineTabs<Comparison>.Option] = [
        .init(value: .fourWeeks, title: "4 weeks"),
        .init(value: .firstRecord, title: "First record"),
    ]

    var body: some View {
        let activeGroups = rows.filter { $0.id != "Overall" && $0.current != nil }.count

        Section("Estimated 1RM progress") {
            if activeGroups == 0 {
                Text("No 1RM data yet.")
                    .font(.subheadline)
                    .foregroundStyle(Theme.Ink.secondary)
            } else {
                QuietInlineTabs(
                    label: "Compare against",
                    options: comparisonOptions,
                    selection: $comparison
                )
                .padding(.vertical, -4)

                ForEach(rows) { row in
                    if let exId = row.exerciseId {
                        NavigationLink(value: LiftLink(id: exId)) {
                            rowContent(row, activeGroups: activeGroups)
                        }
                    } else {
                        rowContent(row, activeGroups: activeGroups)
                    }
                }
            }
        }
        .bentoRowSurface()
    }

    @ViewBuilder
    private func rowContent(_ row: Stats.GroupRMProgress, activeGroups: Int) -> some View {
        let delta = comparison == .fourWeeks ? row.change4w : row.changeFromFirst
        let headlineValue: Double? = row.id == "Overall" ? (delta?.current ?? row.current) : row.current
        let layout = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 5))
            : AnyLayout(HStackLayout(alignment: .center, spacing: 12))

        layout {
            VStack(alignment: .leading, spacing: 2) {
                Text(LocalizedStringKey(row.id))
                    .font(row.id == "Overall" ? .headline : .body)
                    .foregroundStyle(Theme.Ink.primary)
                if let exId = row.exerciseId, let name = model.catalog[exId]?.displayName {
                    Text(name)
                        .font(.caption)
                        .foregroundStyle(Theme.Ink.secondary)
                        .lineLimit(1)
                } else if row.id == "Overall", let delta, delta.groupCount < activeGroups {
                    Text(String(localized: "\(delta.groupCount) of \(activeGroups) groups"))
                        .font(.caption)
                        .foregroundStyle(Theme.Ink.secondary)
                }
            }

            if !typeSize.isAccessibilitySize {
                Spacer(minLength: 0)
            }

            VStack(alignment: typeSize.isAccessibilitySize ? .leading : .trailing, spacing: 4) {
                if let value = headlineValue {
                    Text("\(Format.number(value)) \(model.settings.unit)")
                        .font(.system(.subheadline, design: .rounded).weight(.semibold))
                        .foregroundStyle(Theme.Ink.primary)
                        .monospacedDigit()
                        .lineLimit(1)
                        .minimumScaleFactor(0.65)
                } else {
                    Text("–")
                        .font(.subheadline)
                        .foregroundStyle(Theme.Ink.secondary)
                }

                if let delta {
                    let unitText = "\(signedDelta(delta.delta)) \(model.settings.unit)"
                    let pctText = delta.pct.map { " (\(signedDelta($0))%)" } ?? ""
                    StatusPill(
                        verbatim: unitText + pctText,
                        color: delta.delta > 0 ? Theme.accent : Theme.Ink.secondary
                    )
                } else if headlineValue != nil {
                    Text("–")
                        .font(.caption)
                        .foregroundStyle(Theme.Ink.secondary)
                }
            }
        }
        .accessibilityElement(children: .combine)
    }
}

/// Previous profile week's effective sets per muscle rendered with native linearCapacity gauges.
private struct LastWeekTargetsSection: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let rows = Stats.lastWeekMuscleSets(model.root, today: model.today, catalog: model.catalog)
        Section {
            ForEach(rows, id: \.slug) { row in
                MuscleTargetRow(row: row)
            }
        } header: {
            Text("Last week’s targets")
        } footer: {
            Text("Ticked-off work sets, shared out by how much each exercise works a muscle.")
        }
        .bentoRowSurface()
    }
}
