import SwiftUI

/// Lists equipment-matched alternatives that train the same primary muscle, for swapping a
/// prescribed movement. Selecting one calls `onSelect`; the caller performs the swap.
struct ExerciseSwapView: View {
    let prescription: ExercisePrescription
    let equipment: Set<Equipment>
    let onSelect: (ExerciseDef) -> Void
    @Environment(\.dismiss) private var dismiss

    private var candidates: [ExerciseDef] {
        ExerciseCatalog.shared
            .candidates(for: prescription.primaryMuscle, equipment: equipment)
            .filter { $0.id != prescription.exerciseID }
            .sorted { $0.name < $1.name }
    }

    var body: some View {
        NavigationStack {
            List {
                Section("Currently") {
                    Label(prescription.exerciseName, systemImage: "checkmark.circle.fill")
                        .foregroundStyle(.secondary)
                }
                Section("Alternatives for \(prescription.primaryMuscle.display)") {
                    if candidates.isEmpty {
                        Text("No other \(prescription.primaryMuscle.display.lowercased()) movements for your equipment.")
                            .foregroundStyle(.secondary)
                    }
                    ForEach(candidates) { def in
                        Button {
                            onSelect(def)
                            dismiss()
                        } label: {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(def.name).foregroundStyle(.primary)
                                Text(def.equipment.map(\.display).joined(separator: ", "))
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            }
            .navigationTitle("Swap exercise")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
            }
        }
    }
}
