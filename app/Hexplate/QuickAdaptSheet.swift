import HexplateCore
import SwiftUI

/// Offline sheet for quickly adapting today's planned routine (or any active routine) to a shorter
/// time budget or different equipment without modifying the saved plan.
struct QuickAdaptSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss

    let initialRoutineIds: [String]

    @State private var selectedRoutineId: String = ""
    @State private var targetMinutes: Int = 30
    @State private var equipment: SessionGenerator.EquipmentPreset = .currentGym

    private var activeRoutines: [AppModel.Routine] {
        model.routines
    }

    private var chosenIds: [String] {
        if !selectedRoutineId.isEmpty { return [selectedRoutineId] }
        if !initialRoutineIds.isEmpty { return initialRoutineIds }
        if let first = activeRoutines.first { return [first.id] }
        return []
    }

    private var adaptedPlan: SessionGenerator.AdaptedPlan? {
        SessionGenerator.adapt(
            model.root,
            routineIds: chosenIds,
            targetMinutes: targetMinutes,
            equipment: equipment,
            catalog: model.catalog
        )
    }

    var body: some View {
        let plan = adaptedPlan
        NavigationStack {
            List {
                if activeRoutines.count > 1 {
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
                } header: {
                    Text("Constraints").editorialHeader()
                } footer: {
                    Text("Adapts the session offline for today only. Your saved routines and progression stay untouched.")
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
                        Label("Start adapted workout", systemImage: "play.fill")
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
            .navigationTitle("Adapt today")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
            }
            .onAppear {
                if selectedRoutineId.isEmpty {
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

    private func summaryText(_ plan: SessionGenerator.AdaptedPlan) -> String {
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
