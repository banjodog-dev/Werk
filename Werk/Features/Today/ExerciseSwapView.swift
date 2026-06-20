import SwiftUI

/// Lists equipment-matched alternatives that train the same primary muscle, for swapping a
/// prescribed movement. The scope control decides whether the swap is just for today or for the
/// rest of the programme. Selecting an exercise calls `onSelect` with the chosen scope.
struct ExerciseSwapView: View {
    let prescription: ExercisePrescription
    let equipment: Set<Equipment>
    let onSelect: (ExerciseDef, WorkoutService.SwapScope) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var scope: WorkoutService.SwapScope = .futureWeeks

    private var candidates: [ExerciseDef] {
        ExerciseCatalog.shared
            .candidates(for: prescription.primaryMuscle, equipment: equipment)
            .filter { $0.id != prescription.exerciseID }
            .sorted { $0.name < $1.name }
    }

    var body: some View {
        NavigationStack {
            List {
                Section("Apply to") {
                    Picker("Scope", selection: $scope) {
                        Text("This session").tag(WorkoutService.SwapScope.thisSession)
                        Text("Future weeks").tag(WorkoutService.SwapScope.futureWeeks)
                    }
                    .pickerStyle(.segmented)
                    Text(scope == .thisSession
                         ? "Swaps just today's workout. Your programme keeps the original exercise."
                         : "Replaces it in the programme — progression continues on the new lift.")
                        .font(.caption).foregroundStyle(.secondary)
                }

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
                            onSelect(def, scope)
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
