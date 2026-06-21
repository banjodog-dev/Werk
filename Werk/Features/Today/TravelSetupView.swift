import SwiftUI

/// Configure a limited-gym "travel" session: what to focus on, what equipment is on hand, and how
/// long you've got. Generating it builds a maintenance session that's logged for credit but never
/// progresses your lifts (see `WorkoutService.makeTravelSession`).
struct TravelSetupView: View {
    let dayName: String
    let defaultEquipment: Set<Equipment>
    let defaultMinutes: Int
    let onGenerate: (WorkoutService.TravelFocus, Set<Equipment>, Int) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var focus: WorkoutService.TravelFocus = .mirrorDay
    @State private var equipment: Set<Equipment>
    @State private var minutes: Int

    init(dayName: String, defaultEquipment: Set<Equipment>, defaultMinutes: Int,
         onGenerate: @escaping (WorkoutService.TravelFocus, Set<Equipment>, Int) -> Void) {
        self.dayName = dayName
        self.defaultEquipment = defaultEquipment
        self.defaultMinutes = defaultMinutes
        self.onGenerate = onGenerate
        _equipment = State(initialValue: defaultEquipment)
        _minutes = State(initialValue: defaultMinutes)
    }

    /// Common limited-gym setups. Bodyweight is included everywhere — there's always the floor.
    private static let presets: [(name: String, items: Set<Equipment>)] = [
        ("Bodyweight", [.bodyweight]),
        ("Dumbbells", [.dumbbell, .bodyweight]),
        ("Hotel gym", [.dumbbell, .machine, .cable, .bodyweight]),
        ("Bands", [.bands, .bodyweight])
    ]

    var body: some View {
        NavigationStack {
            Form {
                Section("Focus") {
                    Picker("Focus", selection: $focus) {
                        Text("Mirror \(dayName)").tag(WorkoutService.TravelFocus.mirrorDay)
                        Text("Full body").tag(WorkoutService.TravelFocus.fullBody)
                    }
                    .pickerStyle(.segmented)
                    Text(focus == .mirrorDay
                         ? "Substitutes for today's session using what you've got."
                         : "One efficient full-body session — handy when a trip only allows a workout or two.")
                        .font(.footnote).foregroundStyle(.secondary)
                }

                Section("Quick presets") {
                    ForEach(Self.presets, id: \.name) { preset in
                        Button {
                            equipment = preset.items
                        } label: {
                            HStack {
                                Text(preset.name)
                                Spacer()
                                if equipment == preset.items {
                                    Image(systemName: "checkmark").foregroundStyle(.tint)
                                }
                            }
                        }
                    }
                }

                Section("Available equipment") {
                    ForEach(Equipment.allCases) { item in
                        Toggle(item.display, isOn: Binding(
                            get: { equipment.contains(item) },
                            set: { on in if on { equipment.insert(item) } else { equipment.remove(item) } }
                        ))
                    }
                }

                Section("Time") {
                    Stepper("Session: \(minutes) min", value: $minutes, in: 15...90, step: 5)
                }

                Section {
                    Button {
                        onGenerate(focus, equipment, minutes)
                        dismiss()
                    } label: {
                        Text("Generate travel session").bold().frame(maxWidth: .infinity)
                    }
                    .disabled(equipment.isEmpty)
                    Text("Logged for credit and covers today, but it won't change your programmed loads.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }
            .navigationTitle("Limited gym")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
            }
        }
    }
}
