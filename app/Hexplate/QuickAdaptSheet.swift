import HexplateCore
import SwiftUI

/// Offline sheet for quickly adapting today's planned routine or generating a fresh recovery-driven
/// workout without modifying saved routines, schedule, or progression.
struct QuickAdaptSheet: View {
    private enum Mode: String, CaseIterable, Identifiable {
        case adapt
        case generate
        var id: String { rawValue }
    }

    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss

    let initialRoutineIds: [String]

    @State private var mode: Mode = .adapt
    @State private var selectedRoutineId: String = ""
    @State private var targetMinutes: Int = 30
    @State private var equipment: SessionGenerator.EquipmentPreset = .currentGym
    @State private var focus: SessionGenerator.Focus = .auto

    private var activeRoutines: [AppModel.Routine] {
        model.routines
    }

    private var effectiveMode: Mode {
        activeRoutines.isEmpty ? .generate : mode
    }

    private var chosenIds: [String] {
        if !selectedRoutineId.isEmpty { return [selectedRoutineId] }
        if !initialRoutineIds.isEmpty { return initialRoutineIds }
        if let first = activeRoutines.first { return [first.id] }
        return []
    }

    private var plannedSession: SessionGenerator.AdaptedPlan? {
        switch effectiveMode {
        case .adapt:
            SessionGenerator.adapt(
                model.root,
                routineIds: chosenIds,
                targetMinutes: targetMinutes,
                equipment: equipment,
                catalog: model.catalog
            )
        case .generate:
            SessionGenerator.generate(
                model.root,
                targetMinutes: targetMinutes,
                equipment: equipment,
                focus: focus,
                now: model.now,
                today: model.today,
                catalog: model.catalog,
                title: localizedFocusTitle(focus)
            )
        }
    }

    var body: some View {
        let plan = plannedSession
        NavigationStack {
            List {
                if !activeRoutines.isEmpty {
                    Section {
                        Picker("Mode", selection: $mode) {
                            Text("Adapt routine").tag(Mode.adapt)
                            Text("Generate fresh").tag(Mode.generate)
                        }
                        .pickerStyle(.segmented)
                    }
                    .listRowBackground(Color.clear)
                    .listRowInsets(EdgeInsets(top: 4, leading: 16, bottom: 4, trailing: 16))
                }

                if effectiveMode == .adapt && activeRoutines.count > 1 {
                    Section {
                        Picker("Routine", selection: $selectedRoutineId) {
                            ForEach(activeRoutines) { routine in
                                Text(routine.name.isEmpty ? String(localized: "Untitled") : routine.name)
                                    .tag(routine.id)
                            }
                        }
                    }
                    .bentoRowSurface()
                }

                Section {
                    QuietInlineTabs(
                        label: "Available time",
                        options: SessionGenerator.timePresets.map { mins in
                            .init(value: mins, title: LocalizedStringKey("\(mins)m"))
                        },
                        selection: $targetMinutes
                    )
                    .padding(.vertical, -2)

                    QuietInlineTabs(
                        label: "Equipment",
                        options: SessionGenerator.EquipmentPreset.allCases.map { preset in
                            .init(value: preset, title: presetLabel(preset))
                        },
                        selection: $equipment
                    )
                    .padding(.vertical, -2)

                    if effectiveMode == .generate {
                        QuietInlineTabs(
                            label: "Focus",
                            options: SessionGenerator.Focus.allCases.map { item in
                                .init(value: item, title: focusLabel(item))
                            },
                            selection: $focus
                        )
                        .padding(.vertical, -2)
                    }
                } header: {
                    Text("Constraints").editorialHeader()
                } footer: {
                    if effectiveMode == .adapt {
                        Text("Adapts the session offline for today only. Your saved routines and progression stay untouched.")
                    } else {
                        Text("Generates an offline session from fresh muscles and your equipment. Your saved routines and progression stay untouched.")
                    }
                }
                .bentoRowSurface()

                if let plan {
                    Section {
                        HStack {
                            Label(tr("~{0} min", plan.estimatedMinutes), systemImage: "clock")
                                .font(.subheadline.weight(.semibold))
                                .monospacedDigit()
                            Spacer()
                            Text(summaryText(plan))
                                .font(.caption)
                                .foregroundStyle(Theme.Ink.secondary)
                                .multilineTextAlignment(.trailing)
                        }

                        ForEach(Array(plan.slots.enumerated()), id: \.offset) { _, slot in
                            let exId = slot["id"]?.stringValue ?? ""
                            let swapped = plan.swaps.contains { $0.toId == exId }
                            let isSuperset = slot["sg"]?.stringValue.map { !$0.isEmpty } ?? false
                            HStack(spacing: 10) {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(model.catalog[exId]?.displayName ?? exId)
                                        .font(.body.weight(.medium))
                                        .foregroundStyle(Theme.Ink.primary)
                                    Text(previewLine(for: slot))
                                        .font(.caption)
                                        .foregroundStyle(Theme.Ink.secondary)
                                        .monospacedDigit()
                                }
                                Spacer()
                                if isSuperset {
                                    StatusPill(text: "Superset", color: Theme.superset)
                                }
                                if swapped {
                                    StatusPill(text: "Swapped", color: Theme.accent)
                                }
                            }
                            .padding(.vertical, 2)
                        }
                    } header: {
                        Text("Preview").editorialHeader()
                    }
                    .bentoRowSurface()
                } else {
                    Section {
                        Text("No compatible exercises found for this routine and equipment.")
                            .foregroundStyle(Theme.Ink.secondary)
                    }
                    .bentoRowSurface()
                }
            }
            .bentoListCanvas()
            .safeAreaInset(edge: .bottom, spacing: 0) {
                VStack(spacing: 0) {
                    Divider()
                    Button {
                        if let plan {
                            model.startAdaptedWorkout(plan: plan)
                            model.showWorkout = true
                            dismiss()
                        }
                    } label: {
                        Label(
                            effectiveMode == .adapt ? "Start adapted workout" : "Start generated workout",
                            systemImage: "play.fill"
                        )
                        .font(.headline)
                        .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .foregroundStyle(Theme.ink)
                    .controlSize(.large)
                    .disabled(plan == nil || model.active != nil)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 12)
                }
                .background(.bar)
            }
            .navigationTitle(effectiveMode == .adapt ? "Adapt today" : "Generate workout")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
            }
            .onAppear {
                if activeRoutines.isEmpty {
                    mode = .generate
                } else if selectedRoutineId.isEmpty {
                    let initialCanonical = initialRoutineIds.first.map { Schedule.canonical(model.root, $0) }
                    if let initialCanonical, activeRoutines.contains(where: { $0.id == initialCanonical }) {
                        selectedRoutineId = initialCanonical
                    } else if let first = activeRoutines.first {
                        selectedRoutineId = first.id
                    }
                }
            }
        }
    }

    private func previewLine(for slot: [String: JSONValue]) -> String {
        var displaySlot = slot
        displaySlot["weight"] = nil
        return RoutineOps.line(displaySlot, catalog: model.catalog, settings: model.settings)
    }

    private func presetLabel(_ preset: SessionGenerator.EquipmentPreset) -> LocalizedStringKey {
        switch preset {
        case .currentGym: "My gym"
        case .dumbbellsOnly: "Dumbbells"
        case .hotelGym: "Hotel"
        case .bodyweightOnly: "Bodyweight"
        }
    }

    private func focusLabel(_ focus: SessionGenerator.Focus) -> LocalizedStringKey {
        switch focus {
        case .auto: "Auto"
        case .push: "Push"
        case .pull: "Pull"
        case .legs: "Legs"
        case .upper: "Upper"
        case .fullBody: "Full body"
        }
    }

    private func localizedFocusTitle(_ focus: SessionGenerator.Focus) -> String {
        switch focus {
        case .auto: String(localized: "Quick workout")
        case .push: String(localized: "Push")
        case .pull: String(localized: "Pull")
        case .legs: String(localized: "Legs")
        case .upper: String(localized: "Upper body")
        case .fullBody: String(localized: "Full body")
        }
    }

    private func summaryText(_ plan: SessionGenerator.AdaptedPlan) -> String {
        if effectiveMode == .generate {
            let superset = plan.slots.contains { $0["sg"]?.stringValue.map { !$0.isEmpty } ?? false }
            let exCount = tr("{0} exercises", plan.slots.count)
            return superset ? "\(exCount) · \(String(localized: "Superset"))" : exCount
        }
        var parts: [String] = []
        if !plan.swaps.isEmpty {
            parts.append(tr(plan.swaps.count == 1 ? "{0} swapped" : "{0} swapped", plan.swaps.count))
        }
        if plan.trimmedSets > 0 {
            parts.append(tr(plan.trimmedSets == 1 ? "−{0} set" : "−{0} sets", plan.trimmedSets))
        }
        if plan.removedExercises > 0 {
            parts.append(tr(plan.removedExercises == 1 ? "−{0} exercise" : "−{0} exercises", plan.removedExercises))
        }
        return parts.isEmpty ? String(localized: "Matches your plan") : parts.joined(separator: " · ")
    }
}
