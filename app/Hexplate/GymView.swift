import HexplateCore
import SwiftUI

/// The Gym tab: summary card + radar chart above Plan, Programmes, and Exercises under one navigation stack.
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

    var body: some View {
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

/// Scrollable top sections shared by Plan, Programmes, and Exercises: summary card + segment picker.
struct GymHeader: View {
    @Binding var period: Stats.SummaryPeriod

    var body: some View {
        GymSummarySection(period: $period)
        GymSegmentSection()
    }
}

private struct GymSummarySection: View {
    @Environment(AppModel.self) private var model
    @Binding var period: Stats.SummaryPeriod

    private var periodOptions: [QuietInlineTabs<Stats.SummaryPeriod>.Option] {
        Stats.SummaryPeriod.allCases.map {
            QuietInlineTabs.Option(value: $0, title: LocalizedStringKey($0.rawValue))
        }
    }

    var body: some View {
        // ponytail: decodes up to 1Y of workouts when root or period changes; cache keyed by (root._ts, period) if 1Y ever lags.
        let summary = Stats.dailyVolumeSummary(model.root, period: period, today: model.today, catalog: model.catalog)
        let radar = Stats.trainingBalanceRadar(model.root, today: model.today, catalog: model.catalog)
        let periodLabel = tr(period.rawValue)

        Section {
            BentoCard {
                QuietInlineTabs(
                    label: "Summary period",
                    options: periodOptions,
                    selection: $period
                )

                KPIGrid {
                    KPISheenTile(
                        title: "Daily avg volume",
                        value: "\(Format.number(summary.avgDailyVolume, decimals: model.settings.weightDecimals)) \(model.settings.unit)",
                        detail: periodLabel,
                        systemImage: "scalemass.fill",
                        style: .accent
                    )
                    KPISheenTile(
                        title: "Daily avg sets",
                        value: Format.number(summary.avgDailySets, decimals: 1),
                        detail: periodLabel,
                        systemImage: "square.stack.3d.up.fill",
                        style: .neutral
                    )
                }

                Rectangle()
                    .fill(Theme.Ink.hairline)
                    .frame(height: 1)

                Text("4-week balance")
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(Theme.Ink.secondary)

                RadarChart(axes: radar)
            }
            .bentoFlushSection()
        }
    }
}

private struct GymSegmentSection: View {
    @Environment(AppModel.self) private var model
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast

    private let options: [QuietInlineTabs<AppModel.GymSegment>.Option] = [
        .init(value: .plan, title: "Plan"),
        .init(value: .programmes, title: "Programmes"),
        .init(value: .exercises, title: "Exercises"),
    ]

    var body: some View {
        @Bindable var model = model
        let shape = RoundedRectangle(cornerRadius: DesignTokens.cardRadius, style: .continuous)
        let strokeColor = contrast == .increased ? Theme.Ink.cardBorderHighContrast : Theme.Ink.cardBorder
        let strokeWidth: CGFloat = contrast == .increased ? 1 : (scheme == .dark ? 0.5 : 0)

        Section {
            QuietInlineTabs(
                label: "Gym",
                options: options,
                selection: $model.gymSegment
            )
            .padding(.horizontal, DesignTokens.cardPadding)
            .padding(.vertical, 2)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.Surface.card, in: shape)
            .overlay(shape.strokeBorder(strokeColor, lineWidth: strokeWidth))
            .shadow(
                color: scheme == .light ? Color.black.opacity(0.05) : .clear,
                radius: 1,
                x: 0,
                y: 0.5
            )
            .bentoFlushSection()
        }
    }
}
