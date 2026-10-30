import SwiftUI

/// Sheet for adding an extra exercise to today's session: Claude recommends a complementary
/// movement (with a reason), or you type your own and Claude fits it a scheme.
struct AddExerciseView: View {
    let dayName: String
    let existing: [(name: String, muscle: Muscle, role: ExerciseRole)]
    let input: TrainingInput
    let onAdd: (ExerciseDef, ExerciseRole) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var recommendation: ExerciseRecommender.Recommendation?
    @State private var isLoading = true
    @State private var excluded: Set<String> = []
    @State private var customName = ""
    @State private var isClassifying = false
    /// Set when a typed name couldn't be classified — drives the "which muscle?" prompt.
    @State private var pendingDraft: ExerciseDef?

    private let recommender = ExerciseRecommender()

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    CardSection(title: "Recommended") {
                        if isLoading {
                            HStack(spacing: 10) {
                                ProgressView().tint(Theme.accent)
                                Text("Finding a good addition…").foregroundStyle(Theme.secondaryText)
                            }
                        } else if let rec = recommendation {
                            Text(rec.def.name).font(.display(22)).foregroundStyle(Theme.text)
                            Text("\(rec.def.primaryMuscle.display) · \(rec.role.rawValue.capitalized)")
                                .font(.caption).foregroundStyle(Theme.secondaryText)
                            Text(rec.rationale).font(.subheadline).foregroundStyle(Theme.secondaryText)
                            HStack(spacing: 12) {
                                Button("Add to today") { onAdd(rec.def, rec.role); dismiss() }
                                    .buttonStyle(.borderedProminent).tint(Theme.accent)
                                Button("Suggest another") { excluded.insert(rec.def.id); Task { await load() } }
                                    .buttonStyle(.bordered).tint(Theme.accent)
                            }
                            .padding(.top, 4)
                        } else {
                            Text("No suggestion available — type your own below.").foregroundStyle(Theme.secondaryText)
                        }
                    }

                    CardSection(title: "Or add your own") {
                        // White, not black: the app is dark-only, so a `.roundedBorder` field draws a
                        // DARK background and black text was invisible as you typed it.
                        TextField("Exercise name", text: $customName)
                            .textFieldStyle(.roundedBorder)
                            .foregroundStyle(Theme.text)
                            .tint(Theme.accent)
                            .autocorrectionDisabled()
                            .textInputAutocapitalization(.words)
                        Button {
                            addCustom()
                        } label: {
                            HStack(spacing: 8) {
                                if isClassifying { ProgressView() }
                                Text(customName.trimmingCharacters(in: .whitespaces).isEmpty
                                     ? "Add your exercise" : "Add ‘\(customName)’")
                            }
                        }
                        .buttonStyle(.bordered).tint(Theme.accent)
                        .disabled(customName.trimmingCharacters(in: .whitespaces).isEmpty || isClassifying)
                        Text("Claude fits it a rep/load scheme that matches your programme.")
                            .font(.footnote).foregroundStyle(Theme.secondaryText)
                    }
                }
                .padding(20)
                .werkReadableWidth()
            }
            .background { ThemeCanvas() }
            .navigationTitle("Add exercise")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
            .task { await load() }
            .sheet(item: $pendingDraft) { draft in
                MusclePickerSheet(exerciseName: draft.name) { muscle in
                    onAdd(recommender.applying(primaryMuscle: muscle, to: draft), .accessory)
                    dismiss()
                }
            }
        }
    }

    private func load() async {
        isLoading = true
        recommendation = await recommender.recommendAddition(
            input: input, dayName: dayName, existing: existing, exclude: excluded)
        isLoading = false
    }

    private func addCustom() {
        let name = customName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return }
        isClassifying = true
        Task {
            let result = await recommender.classifyCustom(name: name, input: input)
            isClassifying = false
            switch result {
            case .classified(let def):
                onAdd(def, .accessory)
                dismiss()
            case .needsMuscle(let draft):
                // Nothing recognised it. Ask rather than guess — the answer is snapshotted onto
                // every set and drawn on the muscle map.
                pendingDraft = draft
            case nil:
                break
            }
        }
    }
}

/// Asks which muscle a typed-in movement works, when nothing could classify it.
///
/// Only appears offline (or when the AI call fails) for a name that matches no bundled movement and
/// no known hold. It exists because the answer is now *durable*: it is snapshotted onto every set
/// the exercise generates and painted onto the muscle map, so a silent `.chest` guess would show
/// the athlete a confidently wrong body.
struct MusclePickerSheet: View {
    let exerciseName: String
    let onPick: (Muscle) -> Void

    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Text("We don't recognise ‘\(exerciseName)’, so we can't tell what it works. Pick the main muscle and it'll count towards your muscle map.")
                        .font(.subheadline).foregroundStyle(Theme.secondaryText)
                }
                ForEach(MuscleGroup.allCases, id: \.self) { group in
                    Section(group.rawValue.capitalized) {
                        ForEach(Muscle.allCases.filter { $0.group == group }) { muscle in
                            Button {
                                onPick(muscle)
                                dismiss()
                            } label: {
                                Text(muscle.display).foregroundStyle(.primary)
                            }
                        }
                    }
                }
            }
            .navigationTitle("Which muscle?")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
        }
    }
}
