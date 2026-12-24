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

    @Environment(\.displayScale) private var displayScale
    @AppStorage(displayUnitsDefaultsKey) private var displayOverrideRaw = DisplayUnitsPreference.follow.rawValue

    private var candidates: [ExerciseDef] {
        let catalog = ExerciseCatalog.shared
        let current = catalog.exercise(id: currentExerciseID) ?? catalog.exercise(id: prescription.exerciseID)
        let scheduled = Set(prescription.day?.sortedPrescriptions.map(\.exerciseID) ?? [])
        // Prefer a new movement with the same pattern and set metric. Keep every eligible choice.
        func rank(_ def: ExerciseDef) -> (Int, Int, Int, String) {
            (scheduled.contains(def.id) ? 1 : 0, def.metric == prescription.metric ? 0 : 1,
             def.pattern == current?.pattern ? 0 : 1, def.name)
        }
        return catalog.candidates(for: prescription.primaryMuscle, equipment: equipment)
            .filter { $0.id != prescription.exerciseID && $0.id != currentExerciseID }
            .sorted { rank($0) < rank($1) }
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    Text(currentName).font(.title2.bold()).tracking(-0.8)
                        .accessibilityAddTraits(.isHeader)
                    VStack(alignment: .leading, spacing: 8) {
                        Picker("Scope", selection: $scope) {
                            Text("Today only").tag(WorkoutService.SwapScope.thisSession)
                            Text("Rest of programme").tag(WorkoutService.SwapScope.futureWeeks)
                        }
                        .pickerStyle(.segmented).controlSize(.large)
                        Text(scope == .thisSession
                             ? "Swaps just today's workout. Your programme keeps the original exercise."
                             : "Replaces it from today and in your programme — progression continues on the new lift.")
                            .font(.footnote).foregroundStyle(Theme.secondaryText)
                    }
                    if hasLoggedSets { splitNotice }
                    alternatives
                }
                .padding(.top, 12).padding(.horizontal, 20)
                .werkReadableWidth()
            }
            .scrollDismissesKeyboard(.interactively)
            .safeAreaInset(edge: .bottom) { customExercise }
            .foregroundStyle(Theme.text)
            .navigationTitle("Swap exercise")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button { dismiss() } label: {
                        Text("Cancel").font(.subheadline.weight(.medium))
                            .padding(.horizontal, 14).frame(minHeight: 38)
                            .werkGlassPill(interactive: true)
                    }
                    .buttonStyle(.plain)
                }
                .sharedBackgroundVisibility(.hidden)
            }
            .sheet(item: $pendingDraft) { draft in
                MusclePickerSheet(exerciseName: draft.name) { muscle in
                    onSelect(recommender.applying(primaryMuscle: muscle, to: draft), scope)
                    dismiss()
                }
            }
        }
        .tint(Theme.ink)
        .presentationBackground { Theme.background.opacity(0.9).background(.thinMaterial) }
        .presentationDragIndicator(.visible)
        .presentationDetents([.height(640), .large])
    }

    private var splitNotice: some View {
        VStack(spacing: 0) {
            Theme.hairline.frame(height: 1 / displayScale)
            HStack(spacing: 13) {
                VStack(spacing: 3) {
                    HStack(spacing: 3) {
                        RoundedRectangle(cornerRadius: 2)
                        RoundedRectangle(cornerRadius: 2)
                    }
                    HStack(spacing: 3) {
                        RoundedRectangle(cornerRadius: 2).strokeBorder()
                        RoundedRectangle(cornerRadius: 2).strokeBorder()
                    }
                }
                .frame(width: 29, height: 29).accessibilityHidden(true)
                Text("Sets you've already logged stay on \(currentName). Only the remaining sets switch.")
                    .font(.subheadline)
            }
            .frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 12)
            Theme.hairline.frame(height: 1 / displayScale)
        }
    }

    private var alternatives: some View {
        let choices = candidates
        return VStack(alignment: .leading, spacing: 0) {
            HStack {
                AtelierSectionHeader(title: "Alternatives for \(prescription.primaryMuscle.display)")
                Spacer()
                AtelierSectionHeader(title: "Starting load").multilineTextAlignment(.trailing)
            }
            .padding(.bottom, 9)
            Theme.ink.frame(height: 1)
            if choices.isEmpty {
                Text("No other \(prescription.primaryMuscle.display.lowercased()) movements for your equipment.")
                    .font(.subheadline).foregroundStyle(Theme.secondaryText).padding(.vertical, 12)
            }
            ForEach(choices) { def in
                alternative(def, recommended: def.id == choices.first?.id)
                Theme.hairline.frame(height: 1 / displayScale)
            }
            if !choices.isEmpty {
                Text("Starting loads are estimates. Your training history may adjust them.")
                    .font(.caption).foregroundStyle(Theme.secondaryText).padding(.vertical, 8)
            }
        }
    }

    private func alternative(_ def: ExerciseDef, recommended: Bool) -> some View {
        Button {
            onSelect(def, scope)
            dismiss()
        } label: {
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 9) {
                        Text(def.name).font(.body.weight(.semibold)).tracking(-0.3)
                        if recommended {
                            Text("Recommended").textCase(.uppercase)
                                .font(.caption2.monospaced().weight(.semibold)).underline()
                                .fixedSize(horizontal: true, vertical: false)
                        }
                    }
                    HStack(alignment: .firstTextBaseline) {
                        Text(def.equipment.map(\.display).joined(separator: ", "))
                            .foregroundStyle(Theme.secondaryText)
                        Spacer(minLength: 4)
                        Text(startingLoad(def)).fontWeight(.semibold).monospacedDigit()
                    }
                    .font(.footnote)
                }
                Image(systemName: "chevron.right").font(.caption.bold()).foregroundStyle(Theme.secondaryText)
            }
            .multilineTextAlignment(.leading)
            .padding(.vertical, 10).frame(minHeight: 56)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(isClassifying)
    }

    private func startingLoad(_ def: ExerciseDef) -> String {
        let plan = ProgrammeFactory.makePrescription(def: def, role: prescription.role, input: input)
        let display = resolvedDisplayUnits(input.units, override: displayOverrideRaw)
        let load = Format.load(plan.initialLoad, units: input.units, display: display,
                               increment: plan.loadIncrement, mode: plan.loadMode)
        return plan.unitCount > 1 && plan.initialLoad > 0 ? "\(load) each" : load
    }

    private var customExercise: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 8) {
                Image(systemName: "plus").accessibilityHidden(true)
                TextField("Type your own, e.g. Spoto press", text: $customName)
                    .textFieldStyle(.plain).submitLabel(.go).onSubmit { useCustom() }
                    .disabled(isClassifying)
                if isClassifying {
                    ProgressView()
                } else if !customName.isEmpty {
                    Button("Use this exercise", systemImage: "arrow.right.circle.fill") { useCustom() }
                        .labelStyle(.iconOnly).font(.title2)
                        .frame(minWidth: 44, minHeight: 44)
                        .disabled(customName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
            .padding(.leading, 12).padding(.trailing, 6).frame(minHeight: 50)
            .overlay(RoundedRectangle(cornerRadius: 10)
                .strokeBorder(Theme.hairline, lineWidth: 1 / displayScale))
            Text("We'll classify it and fit a rep/load scheme to your programme.")
                .font(.caption).foregroundStyle(Theme.secondaryText)
        }
        .padding(.horizontal, 20).padding(.vertical, 10)
        .werkReadableWidth()
        .background(Theme.background)
    }

    private func useCustom() {
        let name = customName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !isClassifying, !name.isEmpty else { return }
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
