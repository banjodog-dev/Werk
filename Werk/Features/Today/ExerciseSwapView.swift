import SwiftUI

/// Lists equipment-matched alternatives that train the same primary muscle, for swapping a
/// prescribed movement — or lets you type a movement that isn't listed, which is classified and
/// the engine fits a scheme to. The scope control decides whether the swap is just for today
/// or for the rest of the programme.
struct ExerciseSwapView: View {
    let prescription: ExercisePrescription
    /// The lift the card's remaining sets are on — what this sheet replaces. After a session-only
    /// swap that differs from `prescription`, which still names the programme's original lift.
    let currentName: String
    let currentExerciseID: String
    /// Whether sets of the current lift are already logged today. They stay on it; only the
    /// remaining sets switch.
    let hasLoggedSets: Bool
    let equipment: Set<Equipment>
    let input: TrainingInput
    let onSelect: (ExerciseDef, WorkoutService.SwapScope) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var scope: WorkoutService.SwapScope = .futureWeeks
    @State private var customName = ""
    @State private var isClassifying = false
    /// Set when a typed name couldn't be classified — drives the "which muscle?" prompt.
    @State private var pendingDraft: ExerciseDef?

    private let recommender = ExerciseRecommender()

    private var candidates: [ExerciseDef] {
        ExerciseCatalog.shared
            .candidates(for: prescription.primaryMuscle, equipment: equipment)
            .filter { $0.id != prescription.exerciseID && $0.id != currentExerciseID }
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
                         : "Replaces it from today and in your programme — progression continues on the new lift.")
                        .font(.caption).foregroundStyle(.secondary)
                }

                Section {
                    Label(currentName, systemImage: "checkmark.circle.fill")
                        .foregroundStyle(.secondary)
                } header: {
                    Text("Currently")
                } footer: {
                    if hasLoggedSets {
                        Text("Sets you've already logged stay on \(currentName). Only the remaining sets switch.")
                    }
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
                    Text("We'll classify it and fit a rep/load scheme to your programme.")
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
            .sheet(item: $pendingDraft) { draft in
                MusclePickerSheet(exerciseName: draft.name) { muscle in
                    onSelect(recommender.applying(primaryMuscle: muscle, to: draft), scope)
                    dismiss()
                }
            }
        }
    }

    private func useCustom() {
        let name = customName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return }
        isClassifying = true
        Task {
            let result = await recommender.classifyCustom(name: name, input: input)
            isClassifying = false
            switch result {
            case .classified(let def):
                onSelect(def, scope)
                dismiss()
            case .needsMuscle(let draft):
                // Ask rather than guess: the answer is snapshotted onto every set the swap
                // generates, and drawn on the muscle map.
                pendingDraft = draft
            case nil:
                break
            }
        }
    }
}
