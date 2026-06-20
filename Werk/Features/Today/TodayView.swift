import SwiftUI
import SwiftData

struct TodayView: View {
    let programme: Programme
    @Environment(\.modelContext) private var context
    @State private var session: WorkoutSession?
    @State private var reloadToken = 0
    @State private var showSkipConfirm = false
    @State private var showCancelConfirm = false

    var body: some View {
        NavigationStack {
            Group {
                if let session {
                    SessionScroll(session: session, programme: programme) {
                        WorkoutService.complete(session, programme: programme, context: context)
                        let finished = session
                        Task { await HealthKitManager.shared.save(session: finished) }
                        self.session = nil
                        reloadToken += 1
                    }
                } else {
                    ContentUnavailableView("Programme complete",
                                           systemImage: "checkmark.seal",
                                           description: Text("You've logged every session. Add or regenerate a programme in Settings."))
                }
            }
            .background(Theme.background)
            .navigationTitle("Today")
            .navigationBarTitleDisplayMode(.large)
            .toolbar {
                if session != nil {
                    ToolbarItem(placement: .topBarTrailing) {
                        Menu {
                            if session?.startedAt != nil {
                                Button(role: .destructive) { showCancelConfirm = true } label: {
                                    Label("Cancel workout", systemImage: "xmark.circle")
                                }
                            }
                            Button(role: .destructive) { showSkipConfirm = true } label: {
                                Label("Skip this workout", systemImage: "forward.end")
                            }
                        } label: {
                            Image(systemName: "ellipsis.circle")
                        }
                    }
                }
            }
        }
        .confirmationDialog("Skip this workout?",
                            isPresented: $showSkipConfirm, titleVisibility: .visible) {
            Button("Skip workout", role: .destructive) { resolve { WorkoutService.skip($0, context: context) } }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("It won't be logged and these lifts won't progress, but the programme moves on to the next session.")
        }
        .confirmationDialog("Cancel this workout?",
                            isPresented: $showCancelConfirm, titleVisibility: .visible) {
            Button("Cancel workout", role: .destructive) { resolve { WorkoutService.cancel($0, context: context) } }
            Button("Keep going", role: .cancel) {}
        } message: {
            Text("Discards the sets you've logged and resets the timer. This workout stays next in line and starts fresh — nothing is skipped or progressed.")
        }
        .task(id: reloadToken) { resolveSession() }
    }

    private func resolve(_ action: (WorkoutSession) -> Void) {
        if let s = session { action(s); session = nil; reloadToken += 1 }
    }

    private func resolveSession() {
        let next = WorkoutService.nextUp(for: programme, context: context)
        guard next.week <= programme.totalWeeks else { session = nil; return }
        session = WorkoutService.session(for: programme, week: next.week, dayIndex: next.dayIndex, context: context)
    }
}

// MARK: - Scrollable session content

private struct SessionScroll: View {
    @Bindable var session: WorkoutSession
    let programme: Programme
    let onComplete: () -> Void

    @Environment(\.modelContext) private var context
    @Query private var profiles: [TrainingProfile]
    @StateObject private var timer = RestTimer()
    @State private var swapTarget: ExercisePrescription?
    @State private var showAddExercise = false

    private var prescriptionsByOrder: [Int: ExercisePrescription] {
        guard let day = programme.sortedDays.first(where: { $0.dayIndex == session.dayIndex }) else { return [:] }
        return Dictionary(uniqueKeysWithValues: day.sortedPrescriptions.map { ($0.order, $0) })
    }
    private var pos: BlockPosition { Periodization.position(week: session.week, accumulationWeeks: programme.accumulationWeeks) }
    private var orders: [Int] { Array(Set(session.sortedLogs.map(\.order))).sorted() }
    private var existingExercises: [(name: String, muscle: Muscle, role: ExerciseRole)] {
        orders.compactMap { prescriptionsByOrder[$0] }.map { ($0.exerciseName, $0.primaryMuscle, $0.role) }
    }
    private var equipment: Set<Equipment> { profiles.first?.equipment ?? Set(Equipment.allCases) }
    private var trainingInput: TrainingInput {
        profiles.first?.input ?? TrainingInput(
            goal: programme.goal, experience: .intermediate, daysPerWeek: programme.daysPerWeek,
            sessionMinutes: 60, units: programme.units, bodyweight: 80,
            equipment: equipment, injuries: "", likes: "", dislikes: "")
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                sessionCard
                    .padding(.top, 8)

                ForEach(orders, id: \.self) { order in
                    if let p = prescriptionsByOrder[order] {
                        ExerciseCard(prescription: p,
                                     logs: session.sortedLogs.filter { $0.order == order },
                                     units: programme.units,
                                     isActive: session.startedAt != nil,
                                     onSwap: { swapTarget = p },
                                     onSetCompleted: {
                                         NotificationManager.requestAuthorization()
                                         timer.start(seconds: p.restSeconds, exerciseName: p.exerciseName)
                                     },
                                     onSetUncompleted: { timer.skip() })
                    }
                }

                Button { showAddExercise = true } label: {
                    Label("Add exercise", systemImage: "plus")
                        .font(.subheadline.weight(.medium))
                        .frame(maxWidth: .infinity).padding(.vertical, 13)
                        .foregroundStyle(Theme.accentGradient)
                        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Theme.cardStroke))
                }

                Button(action: onComplete) {
                    Text("Complete session").font(.headline)
                        .frame(maxWidth: .infinity).padding(.vertical, 15)
                        .background(Theme.accentGradient, in: RoundedRectangle(cornerRadius: 14))
                        .foregroundStyle(Theme.background)
                }
                .padding(.top, 4)
            }
            .padding(.horizontal, 20)
            .padding(.bottom, 30)
        }
        .safeAreaInset(edge: .bottom) {
            if timer.isActive { RestTimerBar(timer: timer) }
        }
        #if DEBUG
        .onAppear {
            let day = programme.sortedDays.first { $0.dayIndex == session.dayIndex }
            guard let first = day?.sortedPrescriptions.first else { return }
            if DebugSeed.autoRest, !timer.isActive { timer.start(seconds: 95, exerciseName: first.exerciseName) }
            if DebugSeed.autoSwap, swapTarget == nil { swapTarget = first }
            if DebugSeed.autoRunning, session.startedAt == nil { session.startedAt = Date().addingTimeInterval(-754) }
            if DebugSeed.autoAdd { showAddExercise = true }
        }
        #endif
        .sheet(item: $swapTarget) { target in
            ExerciseSwapView(prescription: target, equipment: equipment, input: trainingInput) { def, scope in
                WorkoutService.swap(prescription: target, to: def, scope: scope, input: trainingInput,
                                    session: session, programme: programme, context: context)
            }
        }
        .sheet(isPresented: $showAddExercise) {
            AddExerciseView(dayName: session.dayName, existing: existingExercises, input: trainingInput) { def, role in
                WorkoutService.addOneOff(def, role: role, to: session, programme: programme, input: trainingInput, context: context)
            }
        }
    }

    private var sessionCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                Image(systemName: "calendar")
                    .font(.subheadline.weight(.bold))
                    .foregroundStyle(Theme.background)
                    .frame(width: 30, height: 30)
                    .background(Theme.accentGradient, in: RoundedRectangle(cornerRadius: 8))
                Text("Week \(session.week) · Block \(session.blockNumber)")
                    .font(.title3.weight(.semibold)).foregroundStyle(.white)
                Spacer()
                if pos.isDeload {
                    Text("DELOAD").font(.caption.bold()).foregroundStyle(.orange)
                        .padding(.horizontal, 8).padding(.vertical, 3)
                        .background(.orange.opacity(0.18), in: Capsule())
                } else {
                    Image(systemName: "chevron.right").foregroundStyle(Theme.secondaryText)
                }
            }
            Text("\(session.dayName) · target \(Format.rir(Periodization.targetRIR(at: pos)))")
                .font(.subheadline).foregroundStyle(Theme.secondaryText)
            if session.isReentry {
                Label("Back after \(session.reentryGapDays) days off — starting ~\(session.reentryPercent)% lighter.",
                      systemImage: "arrow.uturn.backward.circle")
                    .font(.caption).foregroundStyle(Theme.rir)
            }
            Rectangle().fill(Theme.cardStroke).frame(height: 1).padding(.vertical, 2)
            WorkoutTimerRow(session: session) { WorkoutService.start(session, context: context) }
        }
        .padding(18)
        .werkCard()
    }
}

/// "Start workout" button before the session begins; a live elapsed clock once started.
private struct WorkoutTimerRow: View {
    @Bindable var session: WorkoutSession
    let onStart: () -> Void

    var body: some View {
        if let start = session.startedAt {
            TimelineView(.periodic(from: .now, by: 1)) { context in
                let elapsed = max(0, Int(context.date.timeIntervalSince(start)))
                HStack {
                    Label("Workout time", systemImage: "stopwatch").font(.subheadline).foregroundStyle(Theme.secondaryText)
                    Spacer()
                    Text(Format.duration(elapsed)).font(.title3.monospacedDigit().weight(.semibold))
                        .foregroundStyle(.white).contentTransition(.numericText())
                }
            }
        } else {
            Button(action: onStart) {
                Label("Start workout", systemImage: "play.fill")
                    .font(.headline).frame(maxWidth: .infinity).padding(.vertical, 10)
                    .background(Theme.accentGradient, in: RoundedRectangle(cornerRadius: 11))
                    .foregroundStyle(Theme.background)
            }
        }
    }
}

// MARK: - Exercise card

private struct ExerciseCard: View {
    let prescription: ExercisePrescription
    let logs: [SetLog]
    let units: Units
    let isActive: Bool
    let onSwap: () -> Void
    let onSetCompleted: () -> Void
    let onSetUncompleted: () -> Void

    private var displayName: String {
        logs.first(where: { !$0.isWarmup })?.exerciseName ?? prescription.exerciseName
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(displayName).font(.serif(24, .regular)).foregroundStyle(.white)
                    Text("\(prescription.sets)×\(Format.reps(min: prescription.repMin, max: prescription.repMax)) · \(prescription.specialSet.display) · \(prescription.restSeconds)s rest")
                        .font(.caption).foregroundStyle(Theme.secondaryText)
                }
                Spacer()
                Button(action: onSwap) {
                    Image(systemName: "arrow.left.arrow.right").font(.headline).foregroundStyle(Theme.accentGradient)
                }
                .buttonStyle(.plain)
            }

            VStack(spacing: 0) {
                SetColumns.header
                Keyline().padding(.bottom, 2)
                ForEach(Array(logs.enumerated()), id: \.element.id) { index, log in
                    if index > 0 { Rectangle().fill(Theme.cardStroke).frame(height: 1) }
                    SetRow(log: log, units: units, isActive: isActive,
                           onCompletedWorkingSet: onSetCompleted, onUncompleted: onSetUncompleted)
                }
            }
            .padding(14)
            .werkCard()
            .opacity(isActive ? 1 : 0.55)
        }
    }
}

/// Shared column widths so the header lines up with the rows.
private enum SetColumns {
    static let setW: CGFloat = 96
    static let weightW: CGFloat = 96
    static let repsW: CGFloat = 64
    static let rirW: CGFloat = 46

    static var header: some View {
        HStack(spacing: 8) {
            Text("SET").frame(width: setW, alignment: .leading)
            Spacer(minLength: 0)
            Text("WEIGHT").frame(width: weightW, alignment: .center)
            Text("REPS").frame(width: repsW, alignment: .center)
            Color.clear.frame(width: rirW)
        }
        .font(.caption2).tracking(1.5).foregroundStyle(Theme.secondaryText)
        .padding(.bottom, 8)
    }
}

private struct SetRow: View {
    @Bindable var log: SetLog
    let units: Units
    let isActive: Bool
    let onCompletedWorkingSet: () -> Void
    let onUncompleted: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            HStack(spacing: 10) {
                Button { toggle() } label: {
                    Image(systemName: log.completed ? "checkmark.circle.fill" : "circle")
                        .font(.title3).foregroundStyle(log.completed ? AnyShapeStyle(Theme.accentGradient) : AnyShapeStyle(Theme.secondaryText))
                }
                .buttonStyle(.plain)
                .disabled(!isActive)
                Text(label).font(.subheadline)
                    .foregroundStyle(log.isWarmup ? Theme.secondaryText : .white)
            }
            .frame(width: SetColumns.setW, alignment: .leading)

            Spacer(minLength: 0)

            // WEIGHT
            HStack(spacing: 4) {
                if log.prescribedLoad > 0 {
                    TextField("", value: $log.actualLoad, format: .number)
                        .keyboardType(.decimalPad).multilineTextAlignment(.trailing)
                        .font(.title3.weight(.medium)).foregroundStyle(.white).frame(width: 56)
                    Text(units.display.lowercased()).font(.caption).foregroundStyle(Theme.secondaryText)
                } else {
                    Text("BW").font(.subheadline).foregroundStyle(Theme.secondaryText)
                }
            }
            .frame(width: SetColumns.weightW, alignment: .center)

            // REPS
            HStack(spacing: 3) {
                Text("×").foregroundStyle(Theme.secondaryText)
                TextField("", value: $log.actualReps, format: .number)
                    .keyboardType(.numberPad).multilineTextAlignment(.leading)
                    .font(.title3.weight(.medium)).foregroundStyle(Theme.accentGradient).frame(width: 34)
            }
            .frame(width: SetColumns.repsW, alignment: .center)

            // RIR
            if log.isWarmup {
                Color.clear.frame(width: SetColumns.rirW, height: 1)
            } else {
                Menu {
                    Picker("RIR", selection: $log.rir) {
                        ForEach([0.0, 1, 2, 3, 4, 5], id: \.self) { Text("\(Int($0))").tag($0) }
                    }
                } label: {
                    HStack(spacing: 3) {
                        Text("\(Int(log.rir))").font(.body.weight(.medium))
                        Image(systemName: "chevron.up.chevron.down").font(.caption2)
                    }
                    .foregroundStyle(Theme.rir)
                    .frame(width: SetColumns.rirW, alignment: .trailing)
                }
            }
        }
        .padding(.vertical, 10)
    }

    private func toggle() {
        guard isActive else { return }   // can't log sets until the workout is started
        log.completed.toggle()
        guard !log.isWarmup else { return }
        if log.completed { onCompletedWorkingSet() } else { onUncompleted() }   // untick stops the rest timer
    }

    private var label: String {
        if log.isWarmup { return "W\(log.setIndex + 1)" }
        switch log.specialSet {
        case .topSetBackoff: return "Top"
        case .backoff: return "Back"
        case .dropSet: return "Drop"
        case .myoReps: return "Myo"
        case .restPause: return "R-P"
        case .amrapFinisher: return "AMRAP"
        case .none: return "Set"
        }
    }
}

/// Bottom rest-timer bar with progress, ±15s and skip.
private struct RestTimerBar: View {
    @ObservedObject var timer: RestTimer

    var body: some View {
        VStack(spacing: 8) {
            HStack {
                Image(systemName: "timer").foregroundStyle(Theme.accentGradient)
                Text("Rest · \(timer.exerciseName)").font(.subheadline).lineLimit(1).foregroundStyle(.white)
                Spacer()
                Text(timer.label).font(.title3.monospacedDigit().bold()).foregroundStyle(Theme.accentGradient)
            }
            ProgressView(value: timer.progress).tint(Theme.accent)
            HStack {
                Button("−15s") { timer.add(-15) }
                Spacer()
                Button("+15s") { timer.add(15) }
                Spacer()
                Button("Skip") { timer.skip() }.bold()
            }
            .font(.subheadline).buttonStyle(.bordered).tint(Theme.accent)
        }
        .padding(14)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 16))
        .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(Theme.cardStroke))
        .padding(.horizontal, 16)
        .padding(.bottom, 6)
    }
}
