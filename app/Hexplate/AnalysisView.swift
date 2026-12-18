import HexplateCore
import SwiftUI

/// The Analysis tab: AI Coach with persistent LIFO Undo banner, interactive Front/Back muscle
/// fatigue BodyMap with recovery detail sheet, and the existing StatsContent sections.
struct AnalysisView: View {
    private enum AnalysisSheet: Identifiable {
        case coach(draft: String)
        case coachProfile
        case muscle(String)
        case stats(StatsSheet)

        var id: String {
            switch self {
            case .coach: "coach"
            case .coachProfile: "coach-profile"
            case .muscle(let slug): "muscle-\(slug)"
            case .stats(let s): "stats-\(s.id)"
            }
        }
    }

    @Environment(AppModel.self) private var model
    @Environment(HealthService.self) private var health
    @Environment(\.dynamicTypeSize) private var typeSize

    private let ai = AIClient.shared

    @State private var sheet: AnalysisSheet?
    @State private var fatigueSide: BodyMap.Side = .front
    @State private var undoFeedback: String?
    @State private var undoError: String?

    private var isFemaleFigure: Bool {
        model.root["body"] == .string("female")
    }

    private func present(_ next: AnalysisSheet) {
        model.analysisSheetOpen = true
        sheet = next
    }

    private var statsSheetBinding: Binding<StatsSheet?> {
        Binding(
            get: {
                if case .stats(let s) = sheet { return s }
                return nil
            },
            set: { next in
                if let next {
                    present(.stats(next))
                } else if case .stats = sheet {
                    sheet = nil
                }
            }
        )
    }

    var body: some View {
        let load = Recovery.loadSummary(model.root, now: model.now, catalog: model.catalog)
        let fatigued = load.muscles
            .filter { $0.value.fatigue >= 0.15 }
            .sorted { a, b in
                if abs(a.value.fatigue - b.value.fatigue) > 1e-6 { return a.value.fatigue > b.value.fatigue }
                return a.key < b.key
            }
        let recoveringCount = load.muscles.values.filter { $0.fatigue >= 0.5 }.count

        NavigationStack {
            List {
                // MARK: AI Coach & Persistent Undo Banner

                Section {
                    if let record = model.lastAIUndoRecord,
                       let status = model.aiUndoStatus,
                       status != .expired {
                        undoBanner(record: record, status: status)
                    }

                    if let feedback = undoFeedback {
                        HStack(alignment: .top, spacing: 8) {
                            Image(systemName: "info.circle")
                                .foregroundStyle(.tint)
                                .accessibilityHidden(true)
                            Text(feedback)
                                .font(.footnote)
                                .foregroundStyle(Theme.Ink.secondary)
                            Spacer(minLength: 4)
                            Button("Dismiss", systemImage: "xmark") {
                                undoFeedback = nil
                            }
                            .labelStyle(.iconOnly)
                            .buttonStyle(.borderless)
                            .foregroundStyle(Theme.Ink.secondary)
                        }
                    }

                    if let error = undoError {
                        Label(error, systemImage: "exclamationmark.triangle.fill")
                            .font(.footnote)
                            .foregroundStyle(.orange)
                    }

                    coachPromptBar
                    coachQuickPrompts

                    Button {
                        present(.coachProfile)
                    } label: {
                        let summaryText = CoachProfileSummary.shortSummary(for: model.coachProfile, includePersonality: true)
                            ?? String(localized: "Not set")
                        if typeSize.isAccessibilitySize {
                            VStack(alignment: .leading, spacing: 3) {
                                Label("Coach profile & goals", systemImage: "target")
                                Text(verbatim: summaryText)
                                    .font(.footnote)
                                    .foregroundStyle(Theme.Ink.secondary)
                            }
                        } else {
                            LabeledContent {
                                Text(verbatim: summaryText)
                                    .foregroundStyle(Theme.Ink.secondary)
                                    .lineLimit(1)
                            } label: {
                                Label("Coach profile & goals", systemImage: "target")
                            }
                        }
                    }
                    .foregroundStyle(Theme.Ink.primary)
                } header: {
                    Text("AI Coach").editorialHeader()
                } footer: {
                    if !ai.isAvailableForCoach {
                        Text("Connect to your server in Profile → Settings → Server to ask AI Coach.")
                    } else {
                        Text("Review recovery, ask training questions, and preview safe adjustments to your upcoming plan.")
                    }
                }
                .bentoRowSurface()

                // MARK: Muscle Fatigue BodyMap

                Section {
                    VStack(spacing: 12) {
                        fatigueMapView(levels: load.fatigueMap)

                        if typeSize.isAccessibilitySize {
                            VStack(alignment: .leading, spacing: 4) {
                                fatigueSummaryText(recoveringCount: recoveringCount)
                                fatigueLegend
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                        } else {
                            HStack {
                                fatigueSummaryText(recoveringCount: recoveringCount)
                                Spacer()
                                fatigueLegend
                            }
                        }
                    }
                    .padding(.vertical, 4)

                    ForEach(Array(fatigued.prefix(4)), id: \.key) { slug, detail in
                        Button {
                            present(.muscle(slug))
                        } label: {
                            muscleQuickRow(slug: slug, detail: detail)
                        }
                        .foregroundStyle(Theme.Ink.primary)
                    }
                } header: {
                    Text("Muscle fatigue").editorialHeader()
                } footer: {
                    Text("Tap any muscle to inspect fatigue, capacity impact, and estimated hours until recovered.")
                }
                .bentoRowSurface()

                // MARK: Personal Fatigue Model Status (Stage 2)

                Section {
                    fatigueModelCard(FatigueModel.resolveParams(model.root), fatigued: fatigued)
                } header: {
                    Text("Fatigue model").editorialHeader()
                } footer: {
                    Text("Starts from population priors and personalises as clean effort-tagged sessions accumulate. Load suggestions stay on defaults until walk-forward validation passes.")
                }
                .bentoRowSurface()

                // MARK: Load Balance — Muscular Load vs Cardio Strain (F12b)

                if Modules.isOn(model.root, "health") {
                    let healthEnabled = health.isEnabled(root: model.root)
                    let dual = Recovery.dualLoad(
                        model.root,
                        now: model.now,
                        today: model.today,
                        signals: healthEnabled ? health.readinessSignals : nil,
                        catalog: model.catalog
                    )
                    Section {
                        loadBalanceCard(dual)
                    } header: {
                        Text("Load balance").editorialHeader()
                    } footer: {
                        Text("Separates strength sets from cardio and heart-rate effort. Training load zones describe recent vs 4-week volume.")
                    }
                    .bentoRowSurface()
                }

                // MARK: Bio-Feedback & Nutrition Phase (F10b + F10d)

                if Modules.isOn(model.root, "effort") && model.root["autoRegSuggest"] != .bool(false) {
                    let guidance = AutoRegulation.weeklyVolumeGuidance(model.root, today: model.today, catalog: model.catalog)
                    let phase = AutoRegulation.nutritionPhase(model.root, today: model.today)
                    Section {
                        nutritionPhaseRow(phase)
                        if guidance.isEmpty {
                            Text("Log quick post-workout feel in Finish Summary to see per-muscle recovery cues.")
                                .font(.footnote)
                                .foregroundStyle(Theme.Ink.secondary)
                        } else {
                            ForEach(guidance) { item in
                                bioFeedbackRow(item)
                            }
                        }
                    } header: {
                        Text("Bio-feedback guidance").editorialHeader()
                    }
                    .bentoRowSurface()
                }

                // MARK: Personal Insights — Offline Correlations (F12a)

                if Modules.isOn(model.root, "health") && Modules.isOn(model.root, "insights") {
                    let report = Correlations.analyze(
                        state: model.root,
                        health: health.dailyHealthSeries,
                        externalNutrition: health.externalByDay ?? [:],
                        catalog: model.catalog
                    )
                    Section {
                        if report.insights.isEmpty && report.collecting.isEmpty {
                            Text("No clear links observed yet.")
                                .font(.footnote)
                                .foregroundStyle(Theme.Ink.secondary)
                        } else {
                            ForEach(report.insights) { insight in
                                insightRow(insight)
                            }
                            ForEach(report.collecting) { progress in
                                collectingRow(progress)
                            }
                        }
                    } header: {
                        Text("Personal insights").editorialHeader()
                    } footer: {
                        Text("Observed associations, not causation. Day-to-day data are not independent.")
                    }
                    .bentoRowSurface()
                }

                // MARK: More (Existing StatsContent)

                StatsContent(sheet: statsSheetBinding)
            }
            .bentoListCanvas()
            .navigationTitle("Analysis")
            .sheet(item: $sheet, onDismiss: {
                model.analysisSheetOpen = false
            }) { activeSheet in
                switch activeSheet {
                case .coach(let draft):
                    CoachSheet(initialDraft: draft)
                case .coachProfile:
                    CoachProfileSheet()
                case .muscle(let slug):
                    let detail = load.muscles[slug] ?? Recovery.MuscleDetail(fatigue: 0, lastSessionSets: 0, hoursToRecovered: 0)
                    MuscleFatigueDetailSheet(slug: slug, detail: detail)
                case .stats(let s):
                    switch s {
                    case .weight:
                        WeightEntry()
                    case .composition:
                        MeasurementEntry(title: "Body composition", fields: BodyData.compositionFields, withWeight: true)
                    case .tape:
                        MeasurementEntry(title: "Measurements", fields: BodyData.tapeFields, withWeight: false)
                    }
                }
            }
            .navigationDestination(for: LiftLink.self) { OneRepMaxView(id: $0.id) }
            .onChange(of: model.weighInRequested) {
                // CoachChatStore owns in-flight requests and pending proposals across dismissal.
                if model.weighInRequested, sheet != nil {
                    sheet = nil
                }
            }
            .task(id: "\(model.today)|\(Modules.isOn(model.root, "health"))|\(Modules.isOn(model.root, "insights"))") {
                await health.refreshDailyHealthSeriesIfNeeded(root: model.root, today: model.today)
            }
        }
    }

    // MARK: - Subviews

    @ViewBuilder
    private func loadBalanceCard(_ dual: Recovery.DualLoad) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Training load zone")
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(Theme.Ink.primary)
                Spacer()
                StatusPill(text: zoneLabel(dual.zone), color: zoneColor(dual.zone))
            }

            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text("Muscular load")
                        .font(.subheadline.weight(.medium))
                    Spacer()
                    Text(verbatim: "\(dual.muscularLoad) / 100")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(Theme.Ink.secondary)
                }
                ProgressView(value: Double(dual.muscularLoad), total: 100)
                    .tint(Theme.accent)
                Text(tr("{0} working sets this week", dual.weeklyWorkSets))
                    .font(.caption2)
                    .foregroundStyle(Theme.Ink.secondary)
            }

            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text("Cardio strain")
                        .font(.subheadline.weight(.medium))
                    Spacer()
                    Text(verbatim: "\(dual.cardioStrain) / 100")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(Theme.Ink.secondary)
                }
                ProgressView(value: Double(dual.cardioStrain), total: 100)
                    .tint(.cyan)
                Text(tr("{0} cardio min · vs 150 min/week reference", Format.number(dual.weeklyCardioMinutes, decimals: 0)))
                    .font(.caption2)
                    .foregroundStyle(Theme.Ink.secondary)
            }
        }
        .padding(.vertical, 4)
    }

    private func zoneLabel(_ zone: Recovery.TrainingZone) -> LocalizedStringKey {
        switch zone {
        case .unknown: "Calibrating"
        case .recovery: "Light / Recovery"
        case .optimal: "Steady"
        case .building: "Building"
        case .overreaching: "High load"
        }
    }

    private func zoneColor(_ zone: Recovery.TrainingZone) -> Color {
        switch zone {
        case .unknown: .secondary
        case .recovery: .cyan
        case .optimal: Theme.accent
        case .building: .blue
        case .overreaching: .orange
        }
    }

    @ViewBuilder
    private func nutritionPhaseRow(_ est: AutoRegulation.PhaseEstimate) -> some View {
        let label: LocalizedStringKey = switch est.phase {
        case .deficit: "Deficit"
        case .maintenance: "Maintenance"
        case .surplus: "Surplus"
        case .unknown: "Not enough weigh-ins"
        }
        let detail: String = if est.isManualOverride {
            String(localized: "Manual setting")
        } else if let slope = est.slopeKgPerWeek {
            tr("{0}{1} kg/wk", slope >= 0 ? "+" : "", Format.number(slope, decimals: 2))
        } else {
            tr("{0} / 8 weigh-in days", est.distinctDaysCount)
        }
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text("Nutrition phase")
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(Theme.Ink.primary)
                Text(verbatim: detail)
                    .font(.caption)
                    .foregroundStyle(Theme.Ink.secondary)
                    .monospacedDigit()
            }
            Spacer()
            StatusPill(text: label, color: est.phase == .deficit ? .orange : est.phase == .surplus ? Theme.accent : .secondary)
        }
    }

    @ViewBuilder
    private func insightRow(_ insight: Correlations.Insight) -> some View {
        let sign = insight.delta >= 0 ? "+" : ""
        let formatted = Format.number(insight.delta, decimals: 1)
        let summary: String = switch insight.pair {
        case .sleepToPerformance:
            tr("Sleep ≥ 7.5 h linked to {0}{1}% session performance", sign, formatted)
        case .proteinToHRV:
            tr("Hitting protein goal linked to {0}{1} ms next-day HRV", sign, formatted)
        case .proteinToPerformance:
            tr("Hitting protein goal linked to {0}{1}% next-day performance", sign, formatted)
        }
        VStack(alignment: .leading, spacing: 3) {
            Text(verbatim: summary)
                .font(.subheadline.weight(.medium))
                .foregroundStyle(Theme.Ink.primary)
            Text(tr("n = {0} vs {1} days", insight.nA, insight.nB))
                .font(.caption)
                .foregroundStyle(Theme.Ink.secondary)
                .monospacedDigit()
        }
        .padding(.vertical, 2)
    }

    @ViewBuilder
    private func collectingRow(_ p: Correlations.CollectingProgress) -> some View {
        let title: LocalizedStringKey = switch p.pair {
        case .sleepToPerformance: "Sleep → workout performance"
        case .proteinToHRV: "Protein goal → next-day HRV"
        case .proteinToPerformance: "Protein goal → next-day performance"
        }
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(title)
                    .font(.subheadline)
                    .foregroundStyle(Theme.Ink.primary)
                Spacer()
                if p.missingProteinGoal {
                    Text("No protein goal")
                        .font(.caption)
                        .foregroundStyle(Theme.Ink.secondary)
                } else {
                    Text(verbatim: "\(min(p.haveA, p.haveB)) / \(p.needed)")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(Theme.Ink.secondary)
                }
            }
            if p.missingProteinGoal {
                Text("Set a protein goal in Nutrition to track protein links.")
                    .font(.caption2)
                    .foregroundStyle(Theme.Ink.secondary)
            } else {
                ProgressView(value: Double(min(p.haveA, p.haveB)), total: Double(p.needed))
            }
        }
        .padding(.vertical, 2)
    }

    @ViewBuilder
    private func bioFeedbackRow(_ item: AutoRegulation.FeedbackGuidance) -> some View {
        let muscle = String(localized: String.LocalizationValue(model.catalog.muscleName(item.muscle)))
        let (icon, tint, message): (String, Color, String) = switch item.advice {
        case .swapOrReduce:
            ("exclamationmark.triangle.fill", .orange, tr("Repeated joint discomfort — consider swapping or easing exercises for {0}.", muscle))
        case .monitorJoint:
            ("exclamationmark.circle.fill", .orange, tr("Joint discomfort logged — watch comfort on {0} next session.", muscle))
        case .reduceSets:
            ("arrow.down.circle.fill", .yellow, tr("High soreness with low pump — consider trimming 1–2 sets for {0}.", muscle))
        case .roomForMore:
            ("arrow.up.circle.fill", Theme.accent, tr("Low soreness and comfortable joints — room to add 1 set for {0} if progressing.", muscle))
        case .onTrack:
            ("checkmark.circle.fill", Theme.accent, "")
        }
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: icon)
                .foregroundStyle(tint)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(LocalizedStringKey(model.catalog.muscleName(item.muscle)))
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Theme.Ink.primary)
                Text(verbatim: message)
                    .font(.footnote)
                    .foregroundStyle(Theme.Ink.secondary)
            }
            Spacer(minLength: 0)
        }
        .padding(.vertical, 2)
    }

    @ViewBuilder
    private func undoBanner(record: AIUndoRecord, status: AIUndo.Status) -> some View {
        let dayCount = record.touchedDates.count
        let touchedNutrition = record.touchedNutritionGoals
        let touchedSupplements = record.touchedSupplements
        let touchedWeek = record.touchedWeek
        let weekCount = record.touchedWeekdays.count
        let depth = model.aiUndoStack.count

        let bannerTitle: LocalizedStringKey = if touchedSupplements && dayCount == 0 && !touchedWeek && !touchedNutrition {
            "AI supplement adjustment active"
        } else if touchedNutrition && dayCount == 0 && !touchedWeek && !touchedSupplements {
            "AI nutrition adjustment active"
        } else {
            "AI plan adjustment active"
        }

        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Image(systemName: "arrow.uturn.backward.circle.fill")
                    .foregroundStyle(.tint)
                    .accessibilityHidden(true)
                Text(bannerTitle)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Theme.Ink.primary)
                if depth > 1 {
                    StatusPill(verbatim: "\(depth)")
                        .accessibilityLabel(String(localized: "\(depth) undoable AI changes"))
                }
            }

            switch status {
            case .available:
                Group {
                    if touchedWeek && dayCount > 0 {
                        Text(dayCount == 1
                            ? "Weekly schedule and 1 day override updated by AI Coach today."
                            : "Weekly schedule and \(dayCount) day overrides updated by AI Coach today.")
                    } else if touchedWeek {
                        Text(weekCount == 1
                            ? "Weekly schedule (1 weekday) updated by AI Coach today."
                            : "Weekly schedule (\(weekCount) weekdays) updated by AI Coach today.")
                    } else if touchedSupplements && dayCount == 0 && !touchedNutrition {
                        Text("Daily supplements updated by AI Coach today.")
                    } else if touchedNutrition && dayCount == 0 && !touchedSupplements {
                        Text("Daily nutrition goals updated by AI Coach today.")
                    } else if touchedSupplements {
                        Text("Plan and supplements updated by AI Coach today.")
                    } else if touchedNutrition && dayCount > 0 {
                        Text("Schedule and nutrition goals updated by AI Coach today.")
                    } else if dayCount == 1 {
                        Text("1 day updated by AI Coach today.")
                    } else {
                        Text("\(dayCount) days updated by AI Coach today.")
                    }
                }
                .font(.footnote)
                .foregroundStyle(Theme.Ink.secondary)

                Button {
                    performUndo()
                } label: {
                    Label("Undo AI change", systemImage: "arrow.uturn.backward")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .buttonBorderShape(.capsule)
                .controlSize(.small)

            case .blockedByActive:
                Text("Undo is locked while a workout is running on an adjusted day.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                Button("Dismiss", role: .destructive) {
                    model.dismissTopAIUndoBanner()
                }
                .font(.footnote)

            case .blockedByLoggedWorkout:
                Text("Undo is locked because a workout was already logged on an adjusted day.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                Button("Dismiss", role: .destructive) {
                    model.dismissTopAIUndoBanner()
                }
                .font(.footnote)

            case .expired:
                EmptyView()
            }
        }
        .padding(.vertical, 4)
    }

    private func performUndo() {
        undoFeedback = nil
        undoError = nil
        do {
            guard let outcome = try model.undoLastAICoachChange() else { return }
            let skippedDays = outcome.skippedDates.count
            let skippedWeekdays = outcome.skippedWeekdays.count
            let skippedClones = outcome.skippedCloneIds.count
            if skippedWeekdays > 0 {
                undoFeedback = skippedWeekdays == 1
                    ? String(localized: "1 weekday was kept because it changed after the AI edit.")
                    : String(localized: "\(skippedWeekdays) weekdays were kept because they changed after the AI edit.")
            } else if skippedDays > 0 {
                undoFeedback = skippedDays == 1
                    ? String(localized: "1 day was kept because it changed after the AI edit.")
                    : String(localized: "\(skippedDays) days were kept because they changed after the AI edit.")
            } else if outcome.skippedNutritionGoals {
                undoFeedback = String(localized: "Nutrition goals were kept because they changed after the AI edit.")
            } else if outcome.skippedSupplements {
                undoFeedback = String(localized: "Supplements were kept because they changed after the AI edit.")
            } else if skippedClones > 0 {
                undoFeedback = String(localized: "Restored your schedule; a modified AI workout copy was kept.")
            }
        } catch {
            undoError = String(localized: "Could not undo the AI change. Try again.")
        }
    }

    private func openCoach(draft: String = "") {
        undoFeedback = nil
        undoError = nil
        present(.coach(draft: draft))
    }

    private var promptShape: AnyShape {
        typeSize.isAccessibilitySize ? AnyShape(.rect(cornerRadius: 22, style: .continuous)) : AnyShape(.capsule)
    }

    private var coachPromptBar: some View {
        Button {
            openCoach()
        } label: {
            HStack(spacing: 10) {
                Image(systemName: "sparkles")
                    .foregroundStyle(.tint)
                    .accessibilityHidden(true)
                Text("Ask AI Coach")
                    .foregroundStyle(Theme.Ink.secondary)
                Spacer(minLength: 4)
                Image(systemName: "chevron.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(Theme.Ink.tertiary)
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, typeSize.isAccessibilitySize ? 10 : 0)
            .frame(minHeight: 48)
            // A capsule turns into a blob once the text wraps: a rounded rectangle at Accessibility sizes.
            .background(Theme.Surface.inset, in: promptShape)
            .contentShape(promptShape)
        }
        .buttonStyle(.borderless)
        .disabled(!ai.isAvailableForCoach)
        .opacity(ai.isAvailableForCoach ? 1 : 0.4)
        .listRowSeparator(.hidden)
    }

    /// The coach sheet's quick prompts; a chip fills the composer and sends nothing.
    /// One column at Accessibility text sizes, where a sideways row would cut the text off.
    private var coachQuickPrompts: some View {
        Group {
            if typeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: 8) { promptChips }
            } else {
                ScrollView(.horizontal) {
                    HStack(spacing: 8) { promptChips }
                }
                .scrollIndicators(.hidden)
            }
        }
        .disabled(!ai.isAvailableForCoach)
        .opacity(ai.isAvailableForCoach ? 1 : 0.4)
    }

    private var promptChips: some View {
        ForEach(CoachSheet.quickPrompts(model), id: \.self) { prompt in
            Button {
                openCoach(draft: prompt)
            } label: {
                Text(verbatim: prompt)
                    .font(.footnote)
                    .foregroundStyle(Theme.Ink.primary)
                    .multilineTextAlignment(.leading)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .frame(minHeight: 44)
                    .background(Theme.Surface.inset, in: .rect(cornerRadius: 22, style: .continuous))
                    .contentShape(.rect(cornerRadius: 22, style: .continuous))
            }
            .buttonStyle(.borderless)
        }
    }

    @ViewBuilder
    private func fatigueMapView(levels: [String: Double]) -> some View {
        if typeSize.isAccessibilitySize {
            VStack(spacing: 10) {
                QuietInlineTabs(
                    label: "Body side",
                    options: [
                        .init(value: .front, title: "Front"),
                        .init(value: .back, title: "Back"),
                    ],
                    selection: $fatigueSide
                )

                BodyMap(
                    side: fatigueSide,
                    levels: levels,
                    female: isFemaleFigure,
                    onTap: { present(.muscle($0)) }
                )
                .frame(height: 220)
            }
        } else {
            HStack(spacing: 16) {
                VStack(spacing: 4) {
                    BodyMap(
                        side: .front,
                        levels: levels,
                        female: isFemaleFigure,
                        onTap: { present(.muscle($0)) }
                    )
                    .frame(height: 205)
                    Text("Front")
                        .font(.caption)
                        .foregroundStyle(Theme.Ink.secondary)
                }
                .frame(maxWidth: .infinity)

                VStack(spacing: 4) {
                    BodyMap(
                        side: .back,
                        levels: levels,
                        female: isFemaleFigure,
                        onTap: { present(.muscle($0)) }
                    )
                    .frame(height: 205)
                    Text("Back")
                        .font(.caption)
                        .foregroundStyle(Theme.Ink.secondary)
                }
                .frame(maxWidth: .infinity)
            }
        }
    }

    private func fatigueSummaryText(recoveringCount: Int) -> some View {
        Text(recoveringCount == 0
            ? String(localized: "All muscles recovered")
            : recoveringCount == 1
                ? String(localized: "1 muscle recovering")
                : String(localized: "\(recoveringCount) muscles recovering"))
            .font(.footnote.weight(.medium))
            .foregroundStyle(recoveringCount > 0 ? Theme.Ink.primary : Theme.Ink.secondary)
    }

    private var fatigueLegend: some View {
        HStack(spacing: 10) {
            HStack(spacing: 4) {
                Circle().fill(Theme.accent).frame(width: 8, height: 8)
                Text("Recovering")
            }
            HStack(spacing: 4) {
                Circle()
                    .fill(Theme.Surface.inset)
                    .overlay(Circle().strokeBorder(Theme.Ink.cardBorder, lineWidth: 0.5))
                    .frame(width: 8, height: 8)
                Text("Fresh")
            }
        }
        .font(.caption2)
        .foregroundStyle(Theme.Ink.secondary)
    }

    @ViewBuilder
    private func fatigueModelCard(
        _ params: FatigueModel.StoredParams,
        fatigued: [(key: String, value: Recovery.MuscleDetail)]
    ) -> some View {
        let statusLabel: LocalizedStringKey = if params.validated {
            "Validated"
        } else if params.cleanSessions == 0 {
            "Prior"
        } else if params.hCalibrating {
            "Calibrating"
        } else {
            "Personalised"
        }
        let statusColor: Color = params.validated ? Theme.accent : Theme.Ink.secondary
        let halfLifeText: String = if params.hCalibrating {
            String(localized: "Calibrating")
        } else if params.noMeasurableMultiDay {
            String(localized: "No measurable multi-day fatigue")
        } else {
            String(localized: "~\(Int(params.hFit.rounded())) h")
        }

        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Model status")
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(Theme.Ink.primary)
                Spacer()
                StatusPill(text: statusLabel, color: statusColor)
            }

            HStack {
                Text("Clean sessions")
                    .font(.footnote)
                    .foregroundStyle(Theme.Ink.secondary)
                Spacer()
                Text(verbatim: params.hCalibrating ? "\(params.cleanSessions) / \(FatigueModel.minCleanSessionsForH)" : "\(params.cleanSessions)")
                    .font(.footnote.monospacedDigit())
                    .foregroundStyle(Theme.Ink.primary)
            }

            HStack {
                Text("Multi-day half-life")
                    .font(.footnote)
                    .foregroundStyle(Theme.Ink.secondary)
                Spacer()
                Text(halfLifeText)
                    .font(.footnote.monospacedDigit())
                    .foregroundStyle(Theme.Ink.primary)
            }

            if let top = fatigued.first, Int(top.value.capacityLossPct.rounded()) >= 1 {
                let lossPct = Int(top.value.capacityLossPct.rounded())
                let muscleName = Bundle.main.localizedString(forKey: model.catalog.muscleName(top.key), value: model.catalog.muscleName(top.key), table: nil)
                Text(String(localized: "\(muscleName): −\(lossPct)% capacity"))
                    .font(.caption)
                    .foregroundStyle(Theme.Ink.secondary)
            }
        }
        .padding(.vertical, 2)
    }

    @ViewBuilder
    private func muscleQuickRow(slug: String, detail: Recovery.MuscleDetail) -> some View {
        let pct = Int((detail.fatigue * 100).rounded())
        let lossPct = Int(detail.capacityLossPct.rounded())
        let recovering = detail.fatigue >= 0.5
        let hoursText = detail.hoursToRecovered <= 0.05
            ? String(localized: "Recovered")
            : String(localized: "~\(max(1, Int(detail.hoursToRecovered.rounded()))) h")

        if typeSize.isAccessibilitySize {
            VStack(alignment: .leading, spacing: 5) {
                Text(LocalizedStringKey(model.catalog.muscleName(slug)))
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(Theme.Ink.primary)
                HStack(spacing: 8) {
                    Text("\(pct)%")
                        .font(.system(.footnote, design: .rounded).weight(.semibold))
                        .monospacedDigit()
                        .foregroundStyle(recovering ? Theme.accent : Theme.Ink.primary)
                    if lossPct >= 1 {
                        Text(String(localized: "−\(lossPct)% cap."))
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(Theme.Ink.secondary)
                    }
                    StatusPill(verbatim: hoursText, color: recovering ? Theme.accent : Theme.Ink.secondary)
                }
            }
        } else {
            HStack(spacing: 8) {
                Text(LocalizedStringKey(model.catalog.muscleName(slug)))
                    .font(.subheadline)
                    .foregroundStyle(Theme.Ink.primary)
                Spacer(minLength: 6)
                if lossPct >= 1 {
                    Text(String(localized: "−\(lossPct)% cap."))
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(Theme.Ink.secondary)
                }
                Text("\(pct)%")
                    .font(.system(.subheadline, design: .rounded).weight(.semibold))
                    .monospacedDigit()
                    .foregroundStyle(recovering ? Theme.accent : Theme.Ink.primary)
                StatusPill(verbatim: hoursText, color: recovering ? Theme.accent : Theme.Ink.secondary)
            }
        }
    }
}

/// Detail sheet opened when tapping any muscle on the Analysis fatigue BodyMap or quick-list.
private struct MuscleFatigueDetailSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss

    let slug: String
    let detail: Recovery.MuscleDetail

    private var fatiguePercent: Int {
        Int((min(1, max(0, detail.fatigue)) * 100).rounded())
    }

    private var isRecovering: Bool {
        detail.fatigue >= 0.5
    }

    private var hoursText: String {
        if detail.hoursToRecovered <= 0.05 {
            return String(localized: "Recovered")
        }
        return String(localized: "~\(max(1, Int(detail.hoursToRecovered.rounded()))) h")
    }

    private var capacityLossPercent: Int {
        Int(max(0, detail.capacityLossPct).rounded())
    }

    private var halfLifeText: String {
        let hl = max(1, Int(detail.modelHalfLifeHours.rounded()))
        if detail.calibrating {
            return String(localized: "Calibrating (~\(hl) h prior)")
        }
        if detail.noMeasurableMultiDay {
            return String(localized: "No measurable multi-day fatigue")
        }
        return String(localized: "~\(hl) h")
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    HStack {
                        Text("Status")
                        Spacer()
                        StatusPill(
                            text: isRecovering ? "Recovering" : "Fresh",
                            color: isRecovering ? Theme.accent : Theme.Ink.secondary
                        )
                    }

                    LabeledContent("Fatigue") {
                        Text("\(fatiguePercent)%").monospacedDigit()
                    }

                    LabeledContent("Capacity impact") {
                        Text(verbatim: capacityLossPercent >= 1 ? "−\(capacityLossPercent)%" : "0%").monospacedDigit()
                    }

                    LabeledContent("Last session sets") {
                        Text(Format.number(detail.lastSessionSets, decimals: 1)).monospacedDigit()
                    }

                    LabeledContent("Recovery half-life") {
                        Text(halfLifeText).monospacedDigit()
                    }

                    LabeledContent("Estimated recovery") {
                        Text(hoursText).monospacedDigit()
                    }
                } footer: {
                    Text("Fatigue above 50% counts as recovering. Capacity impact estimates temporary strength loss from recent mechanical load.")
                }
            }
            .navigationTitle(LocalizedStringKey(model.catalog.muscleName(slug)))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
        .presentationDetents([.medium, .large])
    }
}
