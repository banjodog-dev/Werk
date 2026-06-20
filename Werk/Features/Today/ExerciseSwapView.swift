import SwiftUI

/// Lists equipment-matched alternatives that train the same primary muscle, for swapping a
/// prescribed movement — or lets you type a movement that isn't listed, which Claude classifies
/// and the engine fits a scheme to. The scope control decides whether the swap is just for today
/// or for the rest of the programme.
struct ExerciseSwapView: View {
    let prescription: ExercisePrescription
    let equipment: Set<Equipment>
    let input: TrainingInput
    let onSelect: (ExerciseDef, WorkoutService.SwapScope) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var scope: WorkoutService.SwapScope = .futureWeeks
    @State private var customName = ""
    @State private var isClassifying = false

    private let recommender = ExerciseRecommender()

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

                Section("Type your own") {
                    TextField("e.g. Spoto press", text: $customName)
                    Button {
                        useCustom()
                    } label: {
                        HStack(spacing: 8) {
                            if isClassifying { ProgressView() }
                            Text("Use this exercise")
                        }
                    }
                    .disabled(customName.trimmingCharacters(in: .whitespaces).isEmpty || isClassifying)
                    Text("Claude will classify it and fit a rep/load scheme to your programme.")
                        .font(.caption).foregroundStyle(.secondary)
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

    private func useCustom() {
        let name = customName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return }
        isClassifying = true
        let chosenScope = scope
        Task {
            let def = await recommender.classifyCustom(name: name, input: input)
            isClassifying = false
            if let def { onSelect(def, chosenScope); dismiss() }
        }
    }
}
