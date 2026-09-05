import SwiftUI
import SwiftData

/// Whether the questionnaire is creating the athlete's real programme (RootView entry) or running a
/// throwaway PREVIEW from Settings — the preview designs a split but never persists or activates it,
/// so it can never touch the live programme.
enum OnboardingMode { case create, preview }

/// First-run entry: the paged questionnaire in create mode. RootView presents this when no active
/// programme exists; committing a design flips the active-programme query and swaps in the main app.
struct OnboardingView: View {
    var body: some View { OnboardingQuestionnaire(mode: .create) }
}

/// A paged, card-based onboarding questionnaire in the Werk dark theme — one topic per screen with
/// progress dots — that produces a `TrainingInput` and hands it to `ProgrammeDesigner`. In `.create`
/// mode it commits (profile + active programme); in `.preview` mode it renders the designed blueprint
/// read-only and never persists.
struct OnboardingQuestionnaire: View {
    let mode: OnboardingMode
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    @Query(sort: \Programme.createdAt, order: .reverse) private var programmes: [Programme]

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
    @State private var exerciseRotation: ExerciseRotation = .refreshAccessories

    @State private var step = 0
    @State private var isGenerating = false
    @State private var statusMessage: String?
    @State private var previewBlueprint: ProgrammeBlueprint?
    @State private var previewSourceLabel = ""

    private enum Step: Int, CaseIterable { case goal, experience, schedule, equipment, about, preferences, design }
    private let stepCount = Step.allCases.count

    var body: some View {
        VStack(spacing: 0) {
            header
            TabView(selection: $step) {
                goalStep.tag(Step.goal.rawValue)
                experienceStep.tag(Step.experience.rawValue)
                scheduleStep.tag(Step.schedule.rawValue)
                equipmentStep.tag(Step.equipment.rawValue)
                aboutStep.tag(Step.about.rawValue)
                preferencesStep.tag(Step.preferences.rawValue)
                designStep.tag(Step.design.rawValue)
            }
            .tabViewStyle(.page(indexDisplayMode: .never))
            .animation(.easeInOut, value: step)
            navBar
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Theme.background.ignoresSafeArea())
        .preferredColorScheme(Theme.colorScheme)
        .presentationDetents([.large])   // full-height when shown as the Settings-preview sheet
        .onChange(of: step) { previewBlueprint = nil }   // don't show a preview that no longer matches edited answers
    }

    // MARK: Chrome

    private var header: some View {
        VStack(spacing: 14) {
            HStack {
                if mode == .preview {
                    Button { dismiss() } label: {
                        Image(systemName: "xmark").font(.subheadline.weight(.semibold)).foregroundStyle(Theme.secondaryText)
                    }
                    .buttonStyle(.plain)
                }
                Spacer()
                Text("WERK").font(.display(20, .semibold)).tracking(3).foregroundStyle(Theme.text)
                Spacer()
                // Balance the X button so WERK stays centred. MUST fix the height — a Color with only
                // its width set is greedy VERTICALLY and would stretch the whole header to fill the
                // screen (which pushed the questionnaire into the lower half in preview mode).
                if mode == .preview { Color.clear.frame(width: 18, height: 18) }
            }
            HStack(spacing: 6) {
                ForEach(0..<stepCount, id: \.self) { i in
                    Capsule()
                        .fill(i == step ? AnyShapeStyle(Theme.accent) : AnyShapeStyle(Theme.cardStroke))
                        .frame(width: i == step ? 22 : 6, height: 6)
                }
            }
            .animation(.easeInOut(duration: 0.2), value: step)
        }
        .padding(.horizontal, 20).padding(.top, 10).padding(.bottom, 6)
    }

    private var canAdvance: Bool { step != Step.equipment.rawValue || !equipment.isEmpty }

    private var navBar: some View {
        HStack {
            if step > 0 {
                Button { withAnimation { step -= 1 } } label: {
                    Label("Back", systemImage: "chevron.left")
                        .font(.subheadline.weight(.medium)).foregroundStyle(Theme.secondaryText)
                }
                .buttonStyle(.plain)
            }
            Spacer()
            if step < stepCount - 1 {
                Button { withAnimation { step += 1 } } label: {
                    HStack(spacing: 4) { Text("Next"); Image(systemName: "chevron.right") }
                        .font(.subheadline.weight(.semibold)).foregroundStyle(Theme.background)
                        .padding(.horizontal, 20).padding(.vertical, 11)
                        .background(Theme.accentFill, in: Capsule())
                }
                .buttonStyle(.plain)
                .disabled(!canAdvance)
                .opacity(canAdvance ? 1 : 0.5)
            }
        }
        .padding(.horizontal, 20).padding(.vertical, 12)
    }

    private func stepScaffold<Content: View>(_ title: String, _ subtitle: String? = nil,
                                             @ViewBuilder content: () -> Content) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                VStack(alignment: .leading, spacing: 6) {
                    Text(title).font(.display(28, .regular)).foregroundStyle(Theme.text)
                        .fixedSize(horizontal: false, vertical: true)
                    if let subtitle {
                        Text(subtitle).font(.subheadline).foregroundStyle(Theme.secondaryText)
                    }
                }
                .padding(.top, 6)
                content()
            }
            .padding(.horizontal, 20).padding(.bottom, 24)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .scrollDismissesKeyboard(.interactively)
    }

    // MARK: Steps

    private var goalStep: some View {
        stepScaffold("What's your goal?", "This shapes rep ranges, rest, and which techniques show up.") {
            VStack(spacing: 10) {
                ForEach(Goal.allCases) { g in
                    ChoiceCard(icon: goalIcon(g), title: g.display, subtitle: g.definition,
                               selected: goal == g) { goal = g }
                }
            }
        }
    }

    private var experienceStep: some View {
        stepScaffold("How experienced are you?", "Sets your starting loads and how aggressively they climb.") {
            VStack(spacing: 10) {
                ForEach(Experience.allCases) { e in
                    ChoiceCard(icon: experienceIcon(e), title: e.display, subtitle: experienceBlurb(e),
                               selected: experience == e) { experience = e }
                }
            }
        }
    }

    private var scheduleStep: some View {
        stepScaffold("How often can you train?", "The split and weekly volume adapt to your schedule.") {
            VStack(alignment: .leading, spacing: 20) {
                VStack(alignment: .leading, spacing: 8) {
                    fieldLabel("Days per week")
                    HStack(spacing: 8) {
                        ForEach(2...6, id: \.self) { d in
                            NumberPill(label: "\(d)", selected: daysPerWeek == d) { daysPerWeek = d }
                        }
                    }
                }
                VStack(alignment: .leading, spacing: 8) {
                    fieldLabel("Session length")
                    LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible()), GridItem(.flexible())], spacing: 8) {
                        ForEach([30, 45, 60, 75, 90, 120], id: \.self) { m in
                            NumberPill(label: "\(m) min", selected: sessionMinutes == m) { sessionMinutes = m }
                        }
                    }
                }
                Toggle(isOn: $includeWarmups) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Include warm-up sets").font(.subheadline.weight(.medium)).foregroundStyle(Theme.text)
                        Text("Ramp-up sets before your working sets.").font(.caption).foregroundStyle(Theme.secondaryText)
                    }
                }
                .tint(Theme.accent)
                .padding(14).background(Theme.card, in: RoundedRectangle(cornerRadius: 14))
                .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(Theme.cardStroke))
            }
        }
    }

    private var equipmentStep: some View {
        stepScaffold("What can you train with?", equipment.isEmpty ? "Pick at least one to continue." : "Pick everything you have access to.") {
            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 10) {
                ForEach(Equipment.allCases) { item in
                    EquipmentTile(title: item.display, selected: equipment.contains(item)) {
                        if equipment.contains(item) { equipment.remove(item) } else { equipment.insert(item) }
                    }
                }
            }
        }
    }

    private var aboutStep: some View {
        stepScaffold("A bit about you", "Used to seed your first loads sensibly.") {
            VStack(alignment: .leading, spacing: 20) {
                VStack(alignment: .leading, spacing: 8) {
                    fieldLabel("Units")
                    Picker("Units", selection: $units) {
                        ForEach(Units.allCases) { Text($0.display).tag($0) }
                    }.pickerStyle(.segmented)
                }
                VStack(alignment: .leading, spacing: 8) {
                    fieldLabel("Sex")
                    Picker("Sex", selection: $sex) {
                        ForEach(BiologicalSex.allCases) { Text($0.display).tag($0) }
                    }.pickerStyle(.segmented)
                    Text("Only used to pick the right strength-standard baseline.")
                        .font(.caption2).foregroundStyle(Theme.secondaryText)
                }
                VStack(alignment: .leading, spacing: 8) {
                    fieldLabel("Bodyweight")
                    HStack {
                        TextField("Bodyweight", value: $bodyweight, format: .number)
                            .keyboardType(.decimalPad).multilineTextAlignment(.leading)
                            .font(.title3.weight(.medium)).foregroundStyle(Theme.text)
                        Text(units.display.lowercased()).foregroundStyle(Theme.secondaryText)
                    }
                    .padding(14).background(Theme.card, in: RoundedRectangle(cornerRadius: 14))
                    .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(Theme.cardStroke))
                    if HealthKitManager.shared.isAvailable {
                        Button {
                            Task {
                                guard await HealthKitManager.shared.requestAuthorization(),
                                      let kg = await HealthKitManager.shared.latestBodyweightKg() else { return }
                                bodyweight = (units == .lb ? kg * 2.20462 : kg).rounded()
                            }
                        } label: {
                            Label("Use Apple Health weight", systemImage: "heart.fill")
                                .font(.subheadline).foregroundStyle(Theme.accent)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
    }

    private var preferencesStep: some View {
        stepScaffold("Anything else?", "All optional — leave blank to skip.") {
            VStack(alignment: .leading, spacing: 18) {
                VStack(alignment: .leading, spacing: 10) {
                    fieldLabel("Exercise rotation")
                    ForEach(ExerciseRotation.allCases) { option in
                        ChoiceCard(icon: rotationIcon(option), title: option.display,
                                   subtitle: option.definition, selected: exerciseRotation == option) {
                            exerciseRotation = option
                        }
                    }
                }
                textArea("Injuries or limitations", "e.g. cranky left shoulder, no deadlifts", $injuries)
                textArea("Exercises you like", "e.g. love hack squats and cables", $likes)
                textArea("Exercises to avoid", "e.g. no barbell back squat", $dislikes)
            }
        }
    }

    private var designStep: some View {
        stepScaffold(mode == .create ? "Ready to build" : "Preview a design",
                     mode == .create ? "We'll design a 12-week split from your answers."
                                     : "Designs a split without touching your real programme.") {
            VStack(alignment: .leading, spacing: 16) {
                if let previewBlueprint {
                    BlueprintPreview(blueprint: previewBlueprint, sourceLabel: previewSourceLabel)
                    Button { self.previewBlueprint = nil } label: {
                        Label("Start over", systemImage: "arrow.counterclockwise")
                            .font(.subheadline).foregroundStyle(Theme.secondaryText)
                    }
                    .buttonStyle(.plain)
                } else {
                    summaryCard
                    Button(action: design) {
                        Group {
                            if isGenerating {
                                HStack(spacing: 8) { ProgressView().tint(Theme.background); Text("Designing…") }
                            } else {
                                Text(mode == .create ? "Design my programme" : "Preview a design")
                            }
                        }
                        .font(.headline).foregroundStyle(Theme.background)
                        .frame(maxWidth: .infinity).padding(.vertical, 15)
                        .background(Theme.accentFill, in: RoundedRectangle(cornerRadius: 14))
                    }
                    .buttonStyle(.plain)
                    .disabled(isGenerating || equipment.isEmpty)
                    if let statusMessage {
                        Text(statusMessage).font(.footnote).foregroundStyle(Theme.accent)
                    }
                    if !APIKeyProvider.hasEndpoint {
                        Text("AI design isn't configured — it'll use the built-in best-practice template. Add your own key in Settings for AI-designed splits.")
                            .font(.footnote).foregroundStyle(Theme.secondaryText)
                    }
                }
            }
        }
    }

    private var summaryCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            summaryRow("Goal", goal.display)
            summaryRow("Experience", experience.display)
            summaryRow("Schedule", "\(daysPerWeek) days · \(sessionMinutes) min")
            summaryRow("Exercise rotation", exerciseRotation.display)
            summaryRow("Equipment", "\(equipment.count) selected")
        }
        .padding(16).frame(maxWidth: .infinity, alignment: .leading).werkCard()
    }

    private func summaryRow(_ label: String, _ value: String) -> some View {
        HStack {
            Text(label).font(.subheadline).foregroundStyle(Theme.secondaryText)
            Spacer()
            Text(value).font(.subheadline.weight(.medium)).foregroundStyle(Theme.text)
        }
    }

    private func fieldLabel(_ text: String) -> some View {
        Text(text).textCase(.uppercase).font(.caption).tracking(1.5).foregroundStyle(Theme.secondaryText)
    }

    private func textArea(_ title: String, _ placeholder: String, _ text: Binding<String>) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            fieldLabel(title)
            TextField(placeholder, text: text, axis: .vertical)
                .lineLimit(2...5).foregroundStyle(Theme.text)
                .padding(12).background(Theme.card, in: RoundedRectangle(cornerRadius: 12))
                .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Theme.cardStroke))
        }
    }

    // MARK: Icons / copy

    private func goalIcon(_ g: Goal) -> String {
        switch g {
        case .strength: return "figure.strengthtraining.traditional"
        case .hypertrophy: return "figure.arms.open"
        case .powerbuilding: return "bolt.fill"
        case .fatLossRecomp: return "flame.fill"
        case .endurance: return "figure.run"
        }
    }
    private func experienceIcon(_ e: Experience) -> String {
        switch e {
        case .beginner: return "leaf.fill"
        case .intermediate: return "flame.fill"
        case .advanced: return "bolt.fill"
        }
    }
    private func rotationIcon(_ option: ExerciseRotation) -> String {
        switch option {
        case .keepFamiliar: return "arrow.trianglehead.2.clockwise.rotate.90"
        case .refreshAccessories: return "arrow.left.arrow.right"
        case .maximumVariety: return "shuffle"
        }
    }
    private func experienceBlurb(_ e: Experience) -> String {
        switch e {
        case .beginner: return "New to structured lifting, or returning after a long break."
        case .intermediate: return "Comfortable with the main lifts and a year or so of steady training."
        case .advanced: return "Years of consistent training; progress comes slowly and deliberately."
        }
    }

    // MARK: Actions

    private func design() {
        isGenerating = true
        statusMessage = nil
        let reference = programmes.first(where: \Programme.isActive) ?? programmes.first
        let previousExerciseIDs = Set(reference?.sortedDays.flatMap { day in
            day.sortedPrescriptions.filter { !$0.oneOff }.map(\.exerciseID)
        } ?? [])
        let snapshot = TrainingInput(
            goal: goal, experience: experience, daysPerWeek: daysPerWeek, sessionMinutes: sessionMinutes,
            units: units, bodyweight: bodyweight, equipment: equipment,
            injuries: injuries, likes: likes, dislikes: dislikes, includeWarmups: includeWarmups, sex: sex,
            exerciseRotation: exerciseRotation, previousExerciseIDs: previousExerciseIDs)
        Task {
            let (blueprint, source) = await ProgrammeDesigner().design(input: snapshot)
            await MainActor.run {
                let label: String = { if case .fallback(let reason) = source { return reason } ; return "Designed by Claude." }()
                switch mode {
                case .create:
                    WorkoutService.upsertTrainingProfile(snapshot, context: context)
                    let programme = WorkoutService.insert(blueprint, into: context)
                    WorkoutService.seedNewProgrammeLoadsFromHistory(programme, context: context)
                    programme.applyDesign(source)
                    statusMessage = label
                    // RootView's active-programme query fires and swaps in the main app.
                case .preview:
                    // Never persists — render the blueprint read-only, real programme untouched.
                    previewSourceLabel = label
                    previewBlueprint = blueprint
                }
                isGenerating = false
            }
        }
    }
}

// MARK: - Blueprint preview (Settings, non-destructive)

/// Read-only render of a designed `ProgrammeBlueprint` — the "what would I get" result of the Settings
/// preview. Purely value data; nothing here is persisted or activated.
private struct BlueprintPreview: View {
    let blueprint: ProgrammeBlueprint
    let sourceLabel: String

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Label("Preview only — your programme is unchanged.", systemImage: "eye")
                .font(.caption).foregroundStyle(Theme.rir)
            VStack(alignment: .leading, spacing: 4) {
                Text(blueprint.title).font(.display(22, .regular)).foregroundStyle(Theme.text)
                Text("\(blueprint.split.display) · \(blueprint.daysPerWeek) days · \(blueprint.totalWeeks) weeks · \(sourceLabel)")
                    .font(.caption).foregroundStyle(Theme.secondaryText)
            }
            ForEach(Array(blueprint.days.enumerated()), id: \.offset) { _, day in
                VStack(alignment: .leading, spacing: 6) {
                    Text(day.name).font(.subheadline.weight(.semibold)).foregroundStyle(Theme.accent)
                    ForEach(Array(day.exercises.enumerated()), id: \.offset) { _, ex in
                        HStack(spacing: 8) {
                            Text(ex.exerciseName).font(.caption).foregroundStyle(Theme.text)
                            Spacer(minLength: 8)
                            Text(scheme(ex)).font(.caption2.monospaced()).foregroundStyle(Theme.secondaryText)
                        }
                    }
                }
                .padding(14).frame(maxWidth: .infinity, alignment: .leading).werkCard()
            }
        }
    }

    private func scheme(_ ex: PrescriptionBlueprint) -> String {
        if ex.metric == .duration {
            return "\(ex.sets) × \(Format.hold(ex.repMin))–\(Format.hold(ex.repMax))"
        }
        let side = ex.unilateral ? "/side" : ""
        return "\(ex.sets) × \(ex.repMin)–\(ex.repMax)\(side)"
    }
}

// MARK: - Reusable option controls

private struct ChoiceCard: View {
    let icon: String
    let title: String
    let subtitle: String
    let selected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 14) {
                Image(systemName: icon)
                    .font(.title3)
                    .foregroundStyle(selected ? AnyShapeStyle(Theme.background) : AnyShapeStyle(Theme.accent))
                    .frame(width: 42, height: 42)
                    .background(selected ? AnyShapeStyle(Theme.accent) : AnyShapeStyle(Theme.card),
                                in: RoundedRectangle(cornerRadius: 11))
                VStack(alignment: .leading, spacing: 3) {
                    Text(title).font(.headline).foregroundStyle(Theme.text)
                    Text(subtitle).font(.caption).foregroundStyle(Theme.secondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 4)
                Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                    .foregroundStyle(selected ? AnyShapeStyle(Theme.accent) : AnyShapeStyle(Theme.secondaryText))
            }
            .padding(14).frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.card, in: RoundedRectangle(cornerRadius: 14))
            .overlay(RoundedRectangle(cornerRadius: 14)
                .strokeBorder(selected ? Theme.accent : Theme.cardStroke, lineWidth: selected ? 1.5 : 1))
        }
        .buttonStyle(.plain)
    }
}

private struct EquipmentTile: View {
    let title: String
    let selected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                    .foregroundStyle(selected ? AnyShapeStyle(Theme.accent) : AnyShapeStyle(Theme.secondaryText))
                Text(title).font(.subheadline.weight(.medium)).foregroundStyle(Theme.text)
                    .lineLimit(1).minimumScaleFactor(0.8)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 12).padding(.vertical, 13)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.card, in: RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12)
                .strokeBorder(selected ? Theme.accent : Theme.cardStroke, lineWidth: selected ? 1.5 : 1))
        }
        .buttonStyle(.plain)
    }
}

private struct NumberPill: View {
    let label: String
    let selected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(label).font(.subheadline.weight(.semibold))
                .foregroundStyle(selected ? AnyShapeStyle(Theme.background) : AnyShapeStyle(Theme.text))
                .frame(maxWidth: .infinity).padding(.vertical, 11)
                .background(selected ? AnyShapeStyle(Theme.accent) : AnyShapeStyle(Theme.card), in: Capsule())
                .overlay(Capsule().strokeBorder(selected ? Color.clear : Theme.cardStroke))
        }
        .buttonStyle(.plain)
    }
}
