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
                    Text("Tap any muscle to inspect fatigue, last session sets, and estimated hours until recovered.")
                }
                .bentoRowSurface()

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
        }
    }

    // MARK: - Subviews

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
    private func muscleQuickRow(slug: String, detail: Recovery.MuscleDetail) -> some View {
        let pct = Int((detail.fatigue * 100).rounded())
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
                    StatusPill(verbatim: hoursText, color: recovering ? Theme.accent : Theme.Ink.secondary)
                }
            }
        } else {
            HStack(spacing: 8) {
                Text(LocalizedStringKey(model.catalog.muscleName(slug)))
                    .font(.subheadline)
                    .foregroundStyle(Theme.Ink.primary)
                Spacer(minLength: 6)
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

                    LabeledContent("Last session sets") {
                        Text(Format.number(detail.lastSessionSets, decimals: 1)).monospacedDigit()
                    }

                    LabeledContent("Estimated recovery") {
                        Text(hoursText).monospacedDigit()
                    }
                } footer: {
                    Text("Fatigue above 50% counts as recovering. Recovery time estimates hours until fatigue drops below 50%.")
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
