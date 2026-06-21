import SwiftUI
import SwiftData

/// Captures the training profile and generates the first programme (AI design + rules fallback).
struct OnboardingView: View {
    @Environment(\.modelContext) private var context

    @State private var goal: Goal = .hypertrophy
    @State private var experience: Experience = .intermediate
    @State private var daysPerWeek = 4
    @State private var sessionMinutes = 60
    @State private var units: Units = .regionalDefault
    @State private var bodyweight = 80.0
    @State private var sex: BiologicalSex = .male
    @State private var equipment: Set<Equipment> = [.barbell, .dumbbell, .machine, .cable, .pullupBar]
    @State private var injuries = ""
    @State private var likes = ""
    @State private var dislikes = ""
    @State private var includeWarmups = true

    @State private var isGenerating = false
    @State private var statusMessage: String?
    @State private var showGoalInfo = false

    var body: some View {
        NavigationStack {
            Form {
                Section("Goal") {
                    HStack {
                        Text("Objective")
                        Button {
                            showGoalInfo = true
                        } label: {
                            Image(systemName: "info.circle")
                        }
                        .buttonStyle(.borderless)
                        .accessibilityLabel("What do the objectives mean?")
                        Spacer()
                        Picker("Objective", selection: $goal) {
                            ForEach(Goal.allCases) { Text($0.display).tag($0) }
                        }
                        .labelsHidden()
                    }
                    Picker("Experience", selection: $experience) {
                        ForEach(Experience.allCases) { Text($0.display).tag($0) }
                    }
                }

                Section("Schedule") {
                    Stepper("Days per week: \(daysPerWeek)", value: $daysPerWeek, in: 2...6)
                    Stepper("Session: \(sessionMinutes) min", value: $sessionMinutes, in: 30...120, step: 15)
                    Toggle("Include warm-up sets", isOn: $includeWarmups)
                }

                Section("You") {
                    Picker("Units", selection: $units) {
                        ForEach(Units.allCases) { Text($0.display).tag($0) }
                    }.pickerStyle(.segmented)
                    Picker("Sex", selection: $sex) {
                        ForEach(BiologicalSex.allCases) { Text($0.display).tag($0) }
                    }.pickerStyle(.segmented)
                    HStack {
                        Text("Bodyweight")
                        Spacer()
                        TextField("Bodyweight", value: $bodyweight, format: .number)
                            .keyboardType(.decimalPad).multilineTextAlignment(.trailing)
                        Text(units.display.lowercased()).foregroundStyle(.secondary)
                    }
                    if HealthKitManager.shared.isAvailable {
                        Button {
                            Task {
                                guard await HealthKitManager.shared.requestAuthorization(),
                                      let kg = await HealthKitManager.shared.latestBodyweightKg() else { return }
                                bodyweight = (units == .lb ? kg * 2.20462 : kg).rounded()
                            }
                        } label: {
                            Label("Use Apple Health weight", systemImage: "heart.fill")
                        }
                    }
                }

                Section("Equipment") {
                    ForEach(Equipment.allCases) { item in
                        Toggle(item.display, isOn: Binding(
                            get: { equipment.contains(item) },
                            set: { on in if on { equipment.insert(item) } else { equipment.remove(item) } }
                        ))
                    }
                }

                Section("Preferences (optional)") {
                    TextField("Injuries / limitations", text: $injuries, axis: .vertical)
                    TextField("Exercises you like", text: $likes, axis: .vertical)
                    TextField("Exercises to avoid", text: $dislikes, axis: .vertical)
                }

                Section {
                    Button(action: generate) {
                        if isGenerating {
                            HStack { ProgressView(); Text("Designing your programme…") }
                        } else {
                            Text("Generate 12-week programme").bold()
                        }
                    }
                    .disabled(isGenerating || equipment.isEmpty)
                    if let statusMessage {
                        Text(statusMessage).font(.footnote).foregroundStyle(.secondary)
                    }
                    if !APIKeyProvider.hasEndpoint {
                        Text("AI design isn't configured — will use the built-in best-practice template. Add your own key in Settings for AI-designed splits.")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                }
            }
            .navigationTitle("Werk")
            .sheet(isPresented: $showGoalInfo) { GoalInfoView() }
        }
    }

    private func generate() {
        isGenerating = true
        statusMessage = nil

        // Sendable snapshot for the async designer; the @Model is persisted separately on the main actor.
        let snapshot = TrainingInput(
            goal: goal, experience: experience, daysPerWeek: daysPerWeek, sessionMinutes: sessionMinutes,
            units: units, bodyweight: bodyweight, equipment: equipment,
            injuries: injuries, likes: likes, dislikes: dislikes, includeWarmups: includeWarmups, sex: sex
        )

        Task {
            let designer = ProgrammeDesigner()
            let (blueprint, source) = await designer.design(input: snapshot)
            await MainActor.run {
                let profile = TrainingProfile()
                profile.goal = goal
                profile.experience = experience
                profile.daysPerWeek = daysPerWeek
                profile.sessionMinutes = sessionMinutes
                profile.units = units
                profile.bodyweight = bodyweight
                profile.sex = sex
                profile.equipment = equipment
                profile.injuries = injuries
                profile.likes = likes
                profile.dislikes = dislikes
                profile.includeWarmups = includeWarmups
                context.insert(profile)

                let programme = WorkoutService.insert(blueprint, into: context)
                programme.applyDesign(source)
                switch source {
                case .ai: statusMessage = "Designed by Claude."
                case .fallback(let reason): statusMessage = reason
                }
                isGenerating = false
            }
        }
    }
}

/// Definitions of each training objective, shown from the onboarding info button.
struct GoalInfoView: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List(Goal.allCases) { goal in
                VStack(alignment: .leading, spacing: 4) {
                    Text(goal.display).font(.headline)
                    Text(goal.definition).font(.subheadline).foregroundStyle(.secondary)
                }
                .padding(.vertical, 2)
            }
            .navigationTitle("Objectives")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
        }
    }
}
