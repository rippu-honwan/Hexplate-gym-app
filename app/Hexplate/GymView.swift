import HexplateCore
import SwiftUI

/// The Gym tab: Plan, Programmes, and Exercises under one navigation stack, switched by a rail that stays
/// at the top.
struct GymView: View {
    @Environment(AppModel.self) private var model
    @State private var path = NavigationPath()
    @State private var editMode: EditMode = .inactive
    @State private var period: Stats.SummaryPeriod = .month
    @State private var filter = ExerciseFilter()
    @State private var favouritesOnly = false
    @State private var customOnly = false
    @State private var mineOnly = true
    @State private var creating = false

    private var activeEquipmentProfile: [String: JSONValue]? { ExerciseCatalog.activeProfile(model.root) }
    private var isExercisesFiltered: Bool { favouritesOnly || customOnly }

    private let segments: [QuietInlineTabs<AppModel.GymSegment>.Option] = [
        .init(value: .plan, title: "Plan"),
        .init(value: .programmes, title: "Programmes"),
        .init(value: .exercises, title: "Exercises"),
    ]

    var body: some View {
        @Bindable var model = model
        NavigationStack(path: $path) {
            Group {
                switch model.gymSegment {
                case .plan:
                    PlanContent(path: $path, period: $period)
                case .programmes:
                    ProgrammesContent(period: $period)
                case .exercises:
                    LibraryContent(
                        period: $period,
                        filter: $filter,
                        favouritesOnly: $favouritesOnly,
                        customOnly: $customOnly,
                        mineOnly: $mineOnly
                    )
                }
            }
            .safeAreaBar(edge: .top) {
                SectionTabRail(label: "Gym", options: segments, selection: $model.gymSegment)
                    .padding(.horizontal, 4)
                    // A bar, like the system's own: it stops growing before it takes over the screen.
                    .dynamicTypeSize(...DynamicTypeSize.accessibility1)
            }
            .navigationTitle("Gym")
            .toolbar {
                if model.gymSegment == .plan && model.routines.count > 1 {
                    ToolbarItem(placement: .topBarTrailing) {
                        EditButton()
                    }
                }
                if model.gymSegment == .exercises {
                    ToolbarItem(placement: .topBarTrailing) {
                        Menu("Filter", systemImage: isExercisesFiltered ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease") {
                            Toggle("Favourites", systemImage: "star", isOn: $favouritesOnly)
                            Toggle("My exercises", systemImage: "person", isOn: $customOnly)
                            if activeEquipmentProfile != nil {
                                Toggle("My equipment only", systemImage: "dumbbell", isOn: $mineOnly)
                            }
                            if isExercisesFiltered || filter.isOn {
                                Button("Clear", systemImage: "xmark") {
                                    filter = ExerciseFilter()
                                    favouritesOnly = false
                                    customOnly = false
                                }
                            }
                        }
                    }
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("New exercise", systemImage: "plus") { creating = true }
                    }
                }
            }
            // Applied outside .toolbar so EditButton toggles GymView's owned editMode binding.
            .environment(\.editMode, $editMode)
            .sheet(isPresented: $creating) { CustomExerciseEditor() }
            .navigationDestination(for: RoutineLink.self) { RoutineEditorView(routineId: $0.id) }
            .navigationDestination(for: ProgrammeLink.self) { ProgrammeEditor(id: $0.id) }
            .exerciseDestination()
            .workoutDestination()
        }
        .onChange(of: model.gymSegment) {
            editMode = .inactive
            path = NavigationPath()
        }
        .onChange(of: model.gymResetToken) {
            editMode = .inactive
            path = NavigationPath()
        }
    }
}

/// The training summary above Plan, Programmes, and Exercises, scrolling with each list. Compact, so
/// the list under it starts on the first screen; the balance radar opens on request.
struct GymHeader: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dynamicTypeSize) private var typeSize
    // Scene storage: the choice holds across the three segments, each of which builds its own header.
    @SceneStorage("gymBalanceOpen") private var balanceOpen = false
    @Binding var period: Stats.SummaryPeriod

    private var periodOptions: [QuietInlineTabs<Stats.SummaryPeriod>.Option] {
        Stats.SummaryPeriod.allCases.map {
            QuietInlineTabs.Option(value: $0, title: LocalizedStringKey($0.rawValue))
        }
    }

    var body: some View {
        // ponytail: decodes up to 1Y of workouts when root or period changes; cache keyed by (root._ts, period) if 1Y ever lags.
        let summary = Stats.dailyVolumeSummary(model.root, period: period, today: model.today, catalog: model.catalog)

        Section {
            VStack(alignment: .leading, spacing: 4) {
                QuietInlineTabs(
                    label: "Summary period",
                    options: periodOptions,
                    selection: $period
                )
                .padding(.horizontal, 12)

                TelemetryStrip {
                    LedgerMetricCell(
                        title: "Daily avg volume",
                        value: "\(Format.number(summary.avgDailyVolume, decimals: model.settings.weightDecimals)) \(model.settings.unit)"
                    )
                    LedgerMetricCell(title: "Daily avg sets", value: Format.number(summary.avgDailySets, decimals: 1))
                    balanceToggle
                }
            }
            .bentoFlushSection()
        }

        if balanceOpen {
            Section {
                EditorialPanel(title: "4-week balance") {
                    RadarChart(axes: Stats.trainingBalanceRadar(model.root, today: model.today, catalog: model.catalog))
                }
                .bentoFlushSection()
            }
        }
    }

    private var balanceToggle: some View {
        Button { balanceOpen.toggle() } label: {
            VStack(alignment: .leading, spacing: 4) {
                Text("4-week balance")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(Theme.Ink.secondary)
                Image(systemName: balanceOpen ? "chevron.up" : "chevron.down")
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(.tint)
                    .accessibilityHidden(true)
            }
            .lineLimit(typeSize.isAccessibilitySize ? nil : 1)
            .minimumScaleFactor(0.7)
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .contentShape(.rect)
        }
        .buttonStyle(.borderless)
        .accessibilityAddTraits(balanceOpen ? .isSelected : [])
    }
}
