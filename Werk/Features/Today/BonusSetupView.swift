import SwiftUI

/// Choose what an optional bonus workout should work before it's generated. Nothing picked and no
/// note ⇒ the standard shorter full-body bonus (see `WorkoutService.makeEssentialsBonus`).
struct BonusSetupView: View {
    /// Muscles the scheduled days never train as a primary mover — flagged quietly.
    let underTrained: Set<Muscle>
    let onGenerate: (BonusRequest) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var request = BonusRequest()

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 100), spacing: 8)], spacing: 8) {
                        ForEach(Muscle.allCases) { muscle in
                            MuscleChip(label: muscle.display, selected: request.muscles.contains(muscle),
                                       flagged: underTrained.contains(muscle)) {
                                if request.muscles.contains(muscle) { request.muscles.remove(muscle) }
                                else { request.muscles.insert(muscle) }
                            }
                        }
                    }
                    .padding(.vertical, 4)
                } header: {
                    Text("What do you want to work?")
                } footer: {
                    if !underTrained.isEmpty {
                        HStack(spacing: 6) {
                            Image(systemName: "circle.fill").font(.system(size: 6)).foregroundStyle(Theme.accent)
                            Text("Low in your programme — never a main focus on your training days.")
                        }
                    }
                }

                Section {
                    TextField("e.g. calf raises and some glute work", text: $request.prompt, axis: .vertical)
                        .lineLimit(2...4)
                } header: {
                    Text("Anything else? (optional)")
                }

                Section {
                    Button {
                        onGenerate(request)
                        dismiss()
                    } label: {
                        Text("Generate").bold().frame(maxWidth: .infinity)
                    }
                    Text(request.isEmpty
                         ? "Nothing picked? You'll get the usual shorter full-body session."
                         : "A short session for what you picked. Your three-day plan stays the same.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }
            .navigationTitle("Bonus workout")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
            }
        }
    }
}

/// Capsule toggle matching onboarding's pills: accent fill when selected.
private struct MuscleChip: View {
    let label: String
    let selected: Bool
    let flagged: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                if flagged {
                    Image(systemName: "circle.fill").font(.system(size: 6))
                        .foregroundStyle(selected ? AnyShapeStyle(Theme.background) : AnyShapeStyle(Theme.accent))
                        .accessibilityLabel("Low in your programme")
                }
                Text(label).font(.subheadline.weight(.semibold)).lineLimit(1).minimumScaleFactor(0.8)
            }
            .foregroundStyle(selected ? AnyShapeStyle(Theme.background) : AnyShapeStyle(Theme.text))
            .frame(maxWidth: .infinity).padding(.vertical, 10)
            .background(selected ? AnyShapeStyle(Theme.accent) : AnyShapeStyle(Theme.card), in: Capsule())
            .overlay(Capsule().strokeBorder(selected ? Color.clear : Theme.cardStroke))
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}
