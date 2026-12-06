import HexplateCore
import SwiftUI
import UniformTypeIdentifiers

/// Shows what is stored and imports a Hexplate JSON backup. A sheet from History's menu for now;
/// it moves into Settings when that exists.
struct ImportView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss

    @State private var pending = false
    @State private var pickingFile = false

    var body: some View {
        NavigationStack {
            List {
                Section("Your data") {
                    if let summary = model.document?.summary {
                        LabeledContent("Workouts", value: summary.workoutCount.formatted())
                        LabeledContent("Routines", value: summary.routineCount.formatted())
                        if let first = summary.firstDate, let last = summary.lastDate {
                            LabeledContent("From", value: first)
                            LabeledContent("To", value: last)
                        }
                        if summary.unreadableWorkouts > 0 {
                            LabeledContent("Unreadable workouts", value: summary.unreadableWorkouts.formatted())
                                .foregroundStyle(.red)
                        }
                    } else {
                        Text("Nothing imported yet.")
                            .foregroundStyle(.secondary)
                    }
                }

                Section {
                    Button("Import backup file", systemImage: "square.and.arrow.down") { start() }
                } footer: {
                    Text("Importing replaces everything in Hexplate. A copy of the current data is kept first.")
                }
            }
            .navigationTitle("Import")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
        }
        .confirmationDialog("Replace the data in Hexplate?", isPresented: $pending, titleVisibility: .visible) {
            Button("Replace", role: .destructive) { pending = false; pickingFile = true }
        } message: {
            Text("A copy of the current data is kept in the app's backups folder.")
        }
        .fileImporter(isPresented: $pickingFile, allowedContentTypes: [.json]) { result in
            switch result {
            case .success(let url): model.importFile(url)
            case .failure(let error): model.errorMessage = error.localizedDescription
            }
        }
    }

    /// Asks first only when there is something to replace.
    private func start() {
        if model.document == nil { pickingFile = true } else { pending = true }
    }
}
