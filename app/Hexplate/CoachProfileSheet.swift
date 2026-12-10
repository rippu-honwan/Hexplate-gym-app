import HexplateCore
import SwiftUI

// MARK: - Localized Coach Profile Presentation Helpers

extension CoachProfile.Personality {
    var titleKey: LocalizedStringKey {
        switch self {
        case .encouraging: "Encouraging"
        case .strict: "Strict"
        case .gentle: "Gentle"
        case .analytical: "Analytical"
        }
    }

    var localizedTitle: String {
        switch self {
        case .encouraging: String(localized: "Encouraging")
        case .strict: String(localized: "Strict")
        case .gentle: String(localized: "Gentle")
        case .analytical: String(localized: "Analytical")
        }
    }

    var subtitleKey: LocalizedStringKey {
        switch self {
        case .encouraging: "Warm, upbeat, celebrates consistency and keeps momentum high."
        case .strict: "Direct, disciplined, accountable — no excuses while keeping training safe."
        case .gentle: "Calm, empathetic, low-pressure — respects recovery and sustainable habits."
        case .analytical: "Objective and data-driven — focuses on volume, load ratio, and macro math."
        }
    }

    var sampleQuoteKey: LocalizedStringKey {
        switch self {
        case .encouraging: "“Four solid sessions already — let’s keep this streak rolling and dial in today’s sets!”"
        case .strict: "“You committed to four days this week. Stay sharp, hit your protein, and earn the rest day.”"
        case .gentle: "“Busy weeks happen. Let’s trim one set today so you finish feeling good and recover well.”"
        case .analytical: "“Upper-back fatigue is 64% (~18 h left). Shifting one pulling set balances your 4-week volume.”"
        }
    }

    var symbolName: String {
        switch self {
        case .encouraging: "hand.thumbsup.fill"
        case .strict: "flame.fill"
        case .gentle: "leaf.fill"
        case .analytical: "chart.line.uptrend.xyaxis"
        }
    }
}

extension CoachProfile.PrimaryGoal {
    var titleKey: LocalizedStringKey {
        switch self {
        case .hypertrophy: "Build muscle"
        case .fatLoss: "Lose fat"
        case .recomp: "Body recomposition"
        case .strength: "Build strength"
        case .generalFitness: "General fitness"
        }
    }

    var localizedTitle: String {
        switch self {
        case .hypertrophy: String(localized: "Build muscle")
        case .fatLoss: String(localized: "Lose fat")
        case .recomp: String(localized: "Body recomposition")
        case .strength: String(localized: "Build strength")
        case .generalFitness: String(localized: "General fitness")
        }
    }

    var subtitleKey: LocalizedStringKey {
        switch self {
        case .hypertrophy: "Grow lean mass with progressive hypertrophy volume and protein."
        case .fatLoss: "Create a steady calorie deficit while preserving strength and muscle."
        case .recomp: "Build muscle and trim fat around maintenance calories with high protein."
        case .strength: "Prioritize heavier compound lifts, recovery, and 1RM progression."
        case .generalFitness: "Stay strong, energetic, and consistent with a sustainable routine."
        }
    }

    var symbolName: String {
        switch self {
        case .hypertrophy: "figure.strengthtraining.traditional"
        case .fatLoss: "flame"
        case .recomp: "arrow.triangle.2.circlepath"
        case .strength: "dumbbell.fill"
        case .generalFitness: "heart.fill"
        }
    }
}

extension CoachProfile.Experience {
    var titleKey: LocalizedStringKey {
        switch self {
        case .beginner: "Beginner"
        case .intermediate: "Intermediate"
        case .advanced: "Advanced"
        }
    }

    var subtitleKey: LocalizedStringKey {
        switch self {
        case .beginner: "Under 1 year of consistent lifting"
        case .intermediate: "1–3 years of structured training"
        case .advanced: "3+ years with solid lift proficiency"
        }
    }
}

enum CoachProfileSummary {
    static func personalityLabel(_ personality: CoachProfile.Personality?) -> String {
        personality?.localizedTitle ?? String(localized: "Default")
    }

    static func personalitySymbol(_ personality: CoachProfile.Personality?) -> String {
        personality?.symbolName ?? "sparkles"
    }

    @MainActor
    static func shortWeekdaySymbol(_ weekday: Int) -> String {
        var cal = Calendar(identifier: .gregorian)
        cal.locale = Theme.locale
        let symbols = cal.shortWeekdaySymbols
        let idx = max(0, min(6, weekday))
        return symbols.indices.contains(idx) ? symbols[idx] : PlanContent.weekdayName(idx)
    }

    static func orderedWeekdays(weekStart: Int) -> [Int] {
        weekStart == 0 ? [0, 1, 2, 3, 4, 5, 6] : [1, 2, 3, 4, 5, 6, 0]
    }

    /// Compact single-line summary for buttons and rows (nil when no relevant fields are set).
    static func shortSummary(for profile: CoachProfile.Profile, includePersonality: Bool) -> String? {
        var parts: [String] = []
        if includePersonality, let p = profile.personality {
            parts.append(p.localizedTitle)
        }
        if let g = profile.primaryGoal {
            parts.append(g.localizedTitle)
        }
        if let days = profile.weeklyDays {
            parts.append(String(localized: "\(days) d/wk"))
        } else if !profile.preferredWeekdays.isEmpty {
            parts.append(String(localized: "\(profile.preferredWeekdays.count) d/wk"))
        }
        if let mins = profile.sessionMinutes {
            parts.append(String(localized: "\(mins) min"))
        }
        if parts.isEmpty && !profile.focusMuscles.isEmpty {
            parts.append(String(localized: "\(profile.focusMuscles.count) focus areas"))
        }
        if parts.isEmpty && profile.constraints != nil {
            parts.append(String(localized: "Custom notes"))
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }
}

// MARK: - Guided 4-Step Goal Questionnaire & Personality Sheet

struct CoachProfileSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var typeSize

    var initialStep: Int = 0
    /// True only when opened from CoachSheet with consent granted, AI available, and no request in flight.
    var canSaveAndAsk: Bool = false
    /// Invoked right after `model.setCoachProfile` has mutated `model.root` and the sheet dismisses (R6).
    var onSaveAndAsk: (() -> Void)? = nil

    @State private var step: Int = 0
    @State private var draft = CoachProfile.Profile.empty
    @State private var constraintsText = ""
    @State private var loaded = false
    @State private var confirmingReset = false

    @ScaledMetric(relativeTo: .subheadline) private var muscleChipMinWidth: CGFloat = 104
    @ScaledMetric(relativeTo: .subheadline) private var weekdayChipMinWidth: CGFloat = 44
    @ScaledMetric(relativeTo: .subheadline) private var numberChipMinWidth: CGFloat = 44

    private let totalSteps = 4

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    stepProgressHeader

                    switch step {
                    case 0:
                        personalityStep
                    case 1:
                        goalAndExperienceStep
                    case 2:
                        scheduleStep
                    default:
                        focusAndNotesStep
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 14)
            }
            .scrollDismissesKeyboard(.interactively)
            .background(Theme.Surface.canvas)
            .safeAreaInset(edge: .bottom, spacing: 0) {
                bottomBar
            }
            .navigationTitle("Coach profile & goals")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { saveOnly() }
                        .fontWeight(.semibold)
                }
            }
            .confirmationDialog(
                "Reset coach profile?",
                isPresented: $confirmingReset,
                titleVisibility: .visible
            ) {
                Button("Reset", role: .destructive) {
                    model.setCoachProfile(.empty)
                    dismiss()
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("This clears your selected coach personality and goal questionnaire answers across synced devices.")
            }
            .onAppear {
                guard !loaded else { return }
                loaded = true
                step = max(0, min(totalSteps - 1, initialStep))
                let existing = model.coachProfile
                draft = existing
                constraintsText = existing.constraints ?? ""
            }
        }
    }

    // MARK: - Step Progress Header

    private var stepTitle: LocalizedStringKey {
        switch step {
        case 0: "Choose your coach’s personality"
        case 1: "What is your main fitness goal?"
        case 2: "Weekly schedule & session time"
        default: "Focus muscles & personal notes"
        }
    }

    private var stepSubtitle: LocalizedStringKey {
        switch step {
        case 0: "Pick the coaching tone you enjoy most. You can switch anytime."
        case 1: "AI Coach uses your primary goal and experience as the premise for all training and nutrition advice."
        case 2: "Tell AI Coach how often you want to train, your preferred weekdays, and how long each session usually takes."
        default: "Optionally highlight up to 3 priority muscle groups and any injuries or limitations to keep in mind."
        }
    }

    private var stepProgressHeader: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                ForEach(0..<totalSteps, id: \.self) { idx in
                    Capsule()
                        .fill(idx <= step ? AnyShapeStyle(Theme.accent) : AnyShapeStyle(.fill.tertiary))
                        .frame(height: 4)
                }
            }
            .accessibilityHidden(true)

            Text(String(localized: "Step \(step + 1) of \(totalSteps)"))
                .font(.caption.weight(.semibold))
                .foregroundStyle(.tint)
                .textCase(.uppercase)

            Text(stepTitle)
                .font(.title3.weight(.bold))

            Text(stepSubtitle)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    // MARK: - Step 1: Coach Personality (R4 includes Default = nil)

    private var personalityStep: some View {
        VStack(spacing: 10) {
            selectableCard(
                isSelected: draft.personality == nil,
                symbol: "sparkles",
                title: "Default",
                subtitle: "Balanced, clear coaching tone without a specific persona.",
                quote: nil
            ) {
                draft.personality = nil
            }

            ForEach(CoachProfile.Personality.allCases) { option in
                selectableCard(
                    isSelected: draft.personality == option,
                    symbol: option.symbolName,
                    title: option.titleKey,
                    subtitle: option.subtitleKey,
                    quote: option.sampleQuoteKey
                ) {
                    draft.personality = option
                }
            }
        }
    }

    // MARK: - Step 2: Primary Goal & Experience

    private var goalAndExperienceStep: some View {
        VStack(alignment: .leading, spacing: 18) {
            VStack(alignment: .leading, spacing: 10) {
                sectionHeading("Primary goal")
                ForEach(CoachProfile.PrimaryGoal.allCases) { goal in
                    selectableCard(
                        isSelected: draft.primaryGoal == goal,
                        symbol: goal.symbolName,
                        title: goal.titleKey,
                        subtitle: goal.subtitleKey,
                        quote: nil
                    ) {
                        draft.primaryGoal = (draft.primaryGoal == goal) ? nil : goal
                    }
                }
            }

            VStack(alignment: .leading, spacing: 10) {
                sectionHeading("Training experience")
                ForEach(CoachProfile.Experience.allCases) { exp in
                    selectableCard(
                        isSelected: draft.experience == exp,
                        symbol: nil,
                        title: exp.titleKey,
                        subtitle: exp.subtitleKey,
                        quote: nil
                    ) {
                        draft.experience = (draft.experience == exp) ? nil : exp
                    }
                }
            }
        }
    }

    // MARK: - Step 3: Weekly Schedule & Session Length

    private var scheduleStep: some View {
        let weekStart = (model.root["weekStart"]?.numberValue == 0) ? 0 : 1
        let orderedDays = CoachProfileSummary.orderedWeekdays(weekStart: weekStart)

        return VStack(alignment: .leading, spacing: 20) {
            VStack(alignment: .leading, spacing: 10) {
                sectionHeading("Training days per week")
                let cols = [GridItem(.adaptive(minimum: max(44, numberChipMinWidth)), spacing: 8)]
                LazyVGrid(columns: cols, spacing: 8) {
                    ForEach(CoachProfile.minWeeklyDays...CoachProfile.maxWeeklyDays, id: \.self) { count in
                        let selected = draft.weeklyDays == count
                        chipButton(
                            label: "\(count)",
                            selected: selected,
                            disabled: false
                        ) {
                            draft.weeklyDays = selected ? nil : count
                        }
                    }
                }
                .id(numberChipMinWidth)

                if let days = draft.weeklyDays {
                    Text(days == 1 ? "Target: 1 workout per week" : "Target: \(days) workouts per week")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                } else {
                    Text("Optional — tap a number to set a weekly frequency target.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }

            VStack(alignment: .leading, spacing: 10) {
                sectionHeading("Preferred training days (optional)")
                let wdCols = [GridItem(.adaptive(minimum: max(44, weekdayChipMinWidth)), spacing: 8)]
                LazyVGrid(columns: wdCols, spacing: 8) {
                    ForEach(orderedDays, id: \.self) { wd in
                        let selected = draft.preferredWeekdays.contains(wd)
                        chipButton(
                            label: CoachProfileSummary.shortWeekdaySymbol(wd),
                            selected: selected,
                            disabled: false
                        ) {
                            var set = Set(draft.preferredWeekdays)
                            if selected {
                                set.remove(wd)
                            } else {
                                set.insert(wd)
                            }
                            draft.preferredWeekdays = CoachProfile.normalizeWeekdays(Array(set))
                        }
                    }
                }
                .id(weekdayChipMinWidth)

                if draft.preferredWeekdays.isEmpty {
                    Text("Flexible — no fixed weekdays selected.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                } else {
                    let names = orderedDays
                        .filter { draft.preferredWeekdays.contains($0) }
                        .map { CoachProfileSummary.shortWeekdaySymbol($0) }
                        .formatted(.list(type: .and).locale(Theme.locale))
                    Text("Preferred: \(names)")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    if let target = draft.weeklyDays, draft.preferredWeekdays.count != target {
                        Text("You selected \(draft.preferredWeekdays.count) preferred days with a target of \(target) per week — AI Coach will treat these as your available days.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }

            VStack(alignment: .leading, spacing: 10) {
                sectionHeading("Typical session length")
                let minCols = [GridItem(.adaptive(minimum: max(72, numberChipMinWidth * 1.6)), spacing: 8)]
                LazyVGrid(columns: minCols, spacing: 8) {
                    ForEach(CoachProfile.sessionMinuteOptions, id: \.self) { mins in
                        let selected = draft.sessionMinutes == mins
                        chipButton(
                            label: String(localized: "\(mins) min"),
                            selected: selected,
                            disabled: false
                        ) {
                            draft.sessionMinutes = selected ? nil : mins
                        }
                    }
                }
                .id(numberChipMinWidth)
            }
        }
    }

    // MARK: - Step 4: Focus Muscles & Optional Notes

    private var focusAndNotesStep: some View {
        let selectedCount = draft.focusMuscles.count
        let atLimit = selectedCount >= CoachProfile.maxFocusMuscles
        let scalarCount = constraintsText.unicodeScalars.count

        return VStack(alignment: .leading, spacing: 20) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .firstTextBaseline) {
                    sectionHeading("Priority focus muscles (up to 3)")
                    Spacer()
                    Text(selectedCount == 0
                        ? String(localized: "Balanced")
                        : String(localized: "\(selectedCount) / \(CoachProfile.maxFocusMuscles)"))
                        .font(.caption.weight(.semibold))
                        .monospacedDigit()
                        .foregroundStyle(selectedCount > 0 ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
                }

                let cols = [GridItem(.adaptive(minimum: max(96, muscleChipMinWidth)), spacing: 8)]
                LazyVGrid(columns: cols, spacing: 8) {
                    ForEach(CoachProfile.validFocusMuscles, id: \.self) { slug in
                        let selected = draft.focusMuscles.contains(slug)
                        let label = String(localized: String.LocalizationValue(model.catalog.muscleName(slug)))
                        chipButton(
                            label: label,
                            selected: selected,
                            disabled: !selected && atLimit
                        ) {
                            if selected {
                                draft.focusMuscles.removeAll { $0 == slug }
                            } else if !atLimit {
                                draft.focusMuscles = CoachProfile.normalizeFocusMuscles(draft.focusMuscles + [slug])
                            }
                        }
                    }
                }
                .id(muscleChipMinWidth)

                Text("Leave unselected for balanced full-body recommendations.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }

            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .firstTextBaseline) {
                    sectionHeading("Injuries, limitations, or notes (optional)")
                    Spacer()
                    Text("\(scalarCount) / \(CoachProfile.maxConstraintsScalars)")
                        .font(.caption)
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }

                TextField(
                    "e.g. Right shoulder sensitive on overhead press, prefer dumbbells, dairy-free",
                    text: $constraintsText,
                    axis: .vertical
                )
                .lineLimit(3...6)
                .padding(12)
                .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .strokeBorder(Color.secondary.opacity(0.22), lineWidth: 1)
                }
                .onChange(of: constraintsText) { _, newValue in
                    let scalars = newValue.unicodeScalars
                    if scalars.count > CoachProfile.maxConstraintsScalars {
                        constraintsText = String(scalars.prefix(CoachProfile.maxConstraintsScalars))
                    }
                }

                Text("Shared with AI Coach as background context so advice stays safe and practical.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            if !model.coachProfile.isEmpty {
                Button(role: .destructive) {
                    confirmingReset = true
                } label: {
                    Label("Reset coach profile", systemImage: "trash")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .padding(.top, 4)
            }
        }
    }

    // MARK: - Bottom Navigation & Save Bar

    private var bottomBar: some View {
        VStack(spacing: 8) {
            VStack(spacing: 8) {
                if step == totalSteps - 1 {
                    if canSaveAndAsk && onSaveAndAsk != nil {
                        Button {
                            saveAndAsk()
                        } label: {
                            Label("Save & ask Coach to review my plan", systemImage: "sparkles")
                                .fontWeight(.semibold)
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.borderedProminent)
                        .foregroundStyle(Theme.ink)
                        .controlSize(typeSize.isAccessibilitySize ? .regular : .large)
                    }

                    if typeSize.isAccessibilitySize && canSaveAndAsk && onSaveAndAsk != nil {
                        // N-b: Keep AX5 bottom bar compact (toolbar already provides Save); keep Previous step reachable.
                        Button {
                            withAnimation(.easeInOut(duration: 0.18)) { step = max(0, step - 1) }
                        } label: {
                            Text("Previous step")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.regular)
                    } else {
                        let rowLayout = typeSize.isAccessibilitySize
                            ? AnyLayout(VStackLayout(spacing: 8))
                            : AnyLayout(HStackLayout(spacing: 10))
                        rowLayout {
                            Button {
                                withAnimation(.easeInOut(duration: 0.18)) { step = max(0, step - 1) }
                            } label: {
                                Text("Previous step")
                                    .frame(maxWidth: .infinity)
                            }
                            .buttonStyle(.bordered)
                            .controlSize(canSaveAndAsk && onSaveAndAsk != nil ? .regular : .large)

                            if canSaveAndAsk && onSaveAndAsk != nil {
                                Button {
                                    saveOnly()
                                } label: {
                                    Text("Save only")
                                        .frame(maxWidth: .infinity)
                                }
                                .buttonStyle(.bordered)
                            } else {
                                Button {
                                    saveOnly()
                                } label: {
                                    Text("Save")
                                        .fontWeight(.semibold)
                                        .frame(maxWidth: .infinity)
                                }
                                .buttonStyle(.borderedProminent)
                                .foregroundStyle(Theme.ink)
                                .controlSize(.large)
                            }
                        }
                    }
                } else {
                    let rowLayout = typeSize.isAccessibilitySize
                        ? AnyLayout(VStackLayout(spacing: 8))
                        : AnyLayout(HStackLayout(spacing: 10))
                    rowLayout {
                        if step > 0 {
                            Button {
                                withAnimation(.easeInOut(duration: 0.18)) { step = max(0, step - 1) }
                            } label: {
                                Text("Previous step")
                                    .frame(maxWidth: .infinity)
                            }
                            .buttonStyle(.bordered)
                            .controlSize(typeSize.isAccessibilitySize ? .regular : .large)
                        }

                        Button {
                            withAnimation(.easeInOut(duration: 0.18)) { step = min(totalSteps - 1, step + 1) }
                        } label: {
                            Text("Next")
                                .fontWeight(.semibold)
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.borderedProminent)
                        .foregroundStyle(Theme.ink)
                        .controlSize(typeSize.isAccessibilitySize ? .regular : .large)
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 10)
        }
        .padding(.top, 10)
        // A floating panel of glass over the chat, not a full-width bar.
        .glassEffect(.regular, in: .rect(cornerRadius: DesignTokens.panelRadius))
        .padding(.horizontal, 10)
        .padding(.bottom, 4)
    }

    // MARK: - Reusable Controls

    private func sectionHeading(_ title: LocalizedStringKey) -> some View {
        Text(title)
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(.primary)
    }

    private func selectableCard(
        isSelected: Bool,
        symbol: String?,
        title: LocalizedStringKey,
        subtitle: LocalizedStringKey,
        quote: LocalizedStringKey?,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(alignment: .top, spacing: 12) {
                if let symbol {
                    Image(systemName: symbol)
                        .font(.body.weight(.semibold))
                        .foregroundStyle(isSelected ? AnyShapeStyle(Theme.accent) : AnyShapeStyle(.secondary))
                        .frame(width: 24, alignment: .center)
                        .padding(.top, 2)
                        .accessibilityHidden(true)
                }

                VStack(alignment: .leading, spacing: 4) {
                    Text(title)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.primary)
                    Text(subtitle)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    if let quote {
                        Text(quote)
                            .font(.caption)
                            .italic()
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(.top, 2)
                    }
                }
                .multilineTextAlignment(.leading)

                Spacer(minLength: 6)

                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                    .font(.title3)
                    .foregroundStyle(isSelected ? AnyShapeStyle(Theme.accent) : AnyShapeStyle(.tertiary))
                    .accessibilityHidden(true)
            }
            .padding(14)
            .frame(maxWidth: .infinity, minHeight: 52, alignment: .leading)
            .background(
                isSelected ? AnyShapeStyle(Theme.accent.opacity(0.10)) : AnyShapeStyle(Color(.secondarySystemGroupedBackground)),
                in: RoundedRectangle(cornerRadius: 16, style: .continuous)
            )
            .overlay {
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .strokeBorder(
                        isSelected ? Theme.accent : Color.secondary.opacity(0.18),
                        lineWidth: isSelected ? 1.5 : 1
                    )
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? [.isSelected] : [])
    }

    private func chipButton(
        label: String,
        selected: Bool,
        disabled: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 4) {
                if selected {
                    Image(systemName: "checkmark")
                        .font(.caption.weight(.bold))
                        .accessibilityHidden(true)
                }
                Text(verbatim: label)
                    .font(.subheadline.weight(selected ? .semibold : .medium))
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
            }
            .foregroundStyle(selected ? AnyShapeStyle(Theme.accent) : AnyShapeStyle(.primary))
            .padding(.horizontal, 10)
            .frame(maxWidth: .infinity, minHeight: 44)
            .background(
                selected ? AnyShapeStyle(Theme.accent.opacity(0.14)) : AnyShapeStyle(Color(.secondarySystemGroupedBackground)),
                in: RoundedRectangle(cornerRadius: 12, style: .continuous)
            )
            .overlay {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(
                        selected ? Theme.accent : Color.secondary.opacity(0.22),
                        lineWidth: selected ? 1.5 : 1
                    )
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .disabled(disabled)
        .opacity(disabled ? 0.42 : 1)
        .accessibilityAddTraits(selected ? [.isSelected] : [])
    }

    // MARK: - Save Helpers (R6)

    private func finalizedProfile() -> CoachProfile.Profile {
        var result = draft
        result.constraints = CoachProfile.cleanConstraints(constraintsText)
        return CoachProfile.Profile(
            personality: result.personality,
            primaryGoal: result.primaryGoal,
            experience: result.experience,
            weeklyDays: result.weeklyDays,
            preferredWeekdays: result.preferredWeekdays,
            sessionMinutes: result.sessionMinutes,
            focusMuscles: result.focusMuscles,
            constraints: result.constraints
        )
    }

    private func saveOnly() {
        model.setCoachProfile(finalizedProfile())
        dismiss()
    }

    private func saveAndAsk() {
        // R6: Mutate model.root synchronously BEFORE dismissing and triggering CoachChatStore.send.
        model.setCoachProfile(finalizedProfile())
        dismiss()
        onSaveAndAsk?()
    }
}
