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
                            Text(rec.def.name).font(.serif(22)).foregroundStyle(.white)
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
                        TextField("Exercise name", text: $customName)
                            .textFieldStyle(.roundedBorder).foregroundStyle(.black)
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
            }
            .background(Theme.background)
            .navigationTitle("Add exercise")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
            .task { await load() }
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
            let def = await recommender.classifyCustom(name: name, input: input)
            isClassifying = false
            if let def { onAdd(def, .accessory); dismiss() }
        }
    }
}
