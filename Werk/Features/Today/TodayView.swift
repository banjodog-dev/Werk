import SwiftUI
import SwiftData

struct TodayView: View {
    let programme: Programme
    @Environment(\.modelContext) private var context
    @State private var session: WorkoutSession?
    @State private var reloadToken = 0
    @State private var showSkipConfirm = false

    var body: some View {
        NavigationStack {
            Group {
                if let session {
                    SessionView(session: session, programme: programme) {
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
            .navigationTitle("Today")
            .toolbar {
                if session != nil {
                    Menu {
                        Button(role: .destructive) { showSkipConfirm = true } label: {
                            Label("Skip this workout", systemImage: "forward.end")
                        }
                    } label: { Image(systemName: "ellipsis.circle") }
                }
            }
            .confirmationDialog("Skip this workout?",
                                isPresented: $showSkipConfirm, titleVisibility: .visible) {
                Button("Skip workout", role: .destructive) {
                    if let s = session {
                        WorkoutService.skip(s, context: context)
                        session = nil
                        reloadToken += 1
                    }
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("It won't be logged and these lifts won't progress, but the programme moves on to the next session.")
            }
            .task(id: reloadToken) { resolveSession() }
        }
    }

    private func resolveSession() {
        let next = WorkoutService.nextUp(for: programme, context: context)
        guard next.week <= programme.totalWeeks else { session = nil; return }
        session = WorkoutService.session(for: programme, week: next.week, dayIndex: next.dayIndex, context: context)
    }
}

private struct SessionView: View {
    @Bindable var session: WorkoutSession
    let programme: Programme
    let onComplete: () -> Void

    @Environment(\.modelContext) private var context
    @Query private var profiles: [TrainingProfile]
    @StateObject private var timer = RestTimer()
    @State private var swapTarget: ExercisePrescription?

    private var prescriptionsByOrder: [Int: ExercisePrescription] {
        guard let day = programme.sortedDays.first(where: { $0.dayIndex == session.dayIndex }) else { return [:] }
        return Dictionary(uniqueKeysWithValues: day.sortedPrescriptions.map { ($0.order, $0) })
    }

    private var pos: BlockPosition {
        Periodization.position(week: session.week, accumulationWeeks: programme.accumulationWeeks)
    }

    private var orders: [Int] { Array(Set(session.sortedLogs.map(\.order))).sorted() }

    private var equipment: Set<Equipment> {
        profiles.first?.equipment ?? Set(Equipment.allCases)
    }

    private var trainingInput: TrainingInput {
        profiles.first?.input ?? TrainingInput(
            goal: programme.goal, experience: .intermediate, daysPerWeek: programme.daysPerWeek,
            sessionMinutes: 60, units: programme.units, bodyweight: 80,
            equipment: equipment, injuries: "", likes: "", dislikes: ""
        )
    }

    var body: some View {
        List {
            Section {
                HStack {
                    Label("Week \(session.week) · Block \(session.blockNumber)", systemImage: "calendar")
                    Spacer()
                    if pos.isDeload {
                        Text("DELOAD").font(.caption.bold()).padding(.horizontal, 8).padding(.vertical, 2)
                            .background(.orange.opacity(0.2)).clipShape(Capsule())
                    }
                }
                Text("\(session.dayName) · target \(Format.rir(Periodization.targetRIR(at: pos)))")
                    .font(.subheadline).foregroundStyle(.secondary)
                if session.isReentry {
                    Label("Back after \(session.reentryGapDays) days off — starting ~\(session.reentryPercent)% lighter to re-acclimate.",
                          systemImage: "arrow.uturn.backward.circle")
                        .font(.caption).foregroundStyle(.blue)
                }
                WorkoutTimerRow(session: session) { WorkoutService.start(session, context: context) }
            }

            ForEach(orders, id: \.self) { order in
                if let p = prescriptionsByOrder[order] {
                    ExerciseLogCard(prescription: p,
                                    logs: session.sortedLogs.filter { $0.order == order },
                                    units: programme.units,
                                    onSwap: { swapTarget = p },
                                    onSetCompleted: {
                                        // Ask for notification permission contextually, the first
                                        // time a rest actually starts — not on tab load.
                                        NotificationManager.requestAuthorization()
                                        timer.start(seconds: p.restSeconds, exerciseName: p.exerciseName)
                                    })
                }
            }

            Section {
                Button(action: onComplete) {
                    Text("Complete session & progress").bold().frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
            }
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
            if DebugSeed.autoRunning, session.startedAt == nil {
                session.startedAt = Date().addingTimeInterval(-754) // 12:34 elapsed
            }
        }
        #endif
        .sheet(item: $swapTarget) { target in
            ExerciseSwapView(prescription: target, equipment: equipment) { def, scope in
                WorkoutService.swap(prescription: target, to: def, scope: scope, input: trainingInput,
                                    session: session, programme: programme, context: context)
            }
        }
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
                    Label("Workout time", systemImage: "stopwatch").foregroundStyle(.secondary)
                    Spacer()
                    Text(Format.duration(elapsed)).font(.title3.monospacedDigit().bold())
                        .contentTransition(.numericText())
                }
            }
        } else {
            Button(action: onStart) {
                Label("Start workout", systemImage: "play.circle.fill")
                    .font(.headline).frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .padding(.top, 2)
        }
    }
}

private struct ExerciseLogCard: View {
    let prescription: ExercisePrescription
    let logs: [SetLog]
    let units: Units
    let onSwap: () -> Void
    let onSetCompleted: () -> Void

    // The logged exercise name (reflects a this-session-only swap); the prescription supplies the
    // role/goal-derived metadata, which is identical for any same-role alternative.
    private var displayName: String {
        logs.first(where: { !$0.isWarmup })?.exerciseName ?? prescription.exerciseName
    }

    var body: some View {
        Section {
            ForEach(logs) { log in
                SetRow(log: log, units: units, onCompletedWorkingSet: onSetCompleted)
            }
        } header: {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(displayName).font(.headline).textCase(nil)
                    HStack(spacing: 8) {
                        Text("\(prescription.sets)×\(Format.reps(min: prescription.repMin, max: prescription.repMax))")
                        Text("·"); Text(prescription.specialSet.display)
                        Text("·"); Text("\(prescription.restSeconds)s rest")
                    }
                    .font(.caption).foregroundStyle(.secondary).textCase(nil)
                }
                Spacer()
                Button(action: onSwap) {
                    Image(systemName: "arrow.left.arrow.right").font(.subheadline)
                }
                .buttonStyle(.borderless)
            }
        }
    }
}

private struct SetRow: View {
    @Bindable var log: SetLog
    let units: Units
    let onCompletedWorkingSet: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: log.completed ? "checkmark.circle.fill" : "circle")
                .foregroundStyle(log.completed ? .green : .secondary)
                .onTapGesture { toggle() }

            Text(label).font(.caption.monospaced()).frame(width: 52, alignment: .leading)
                .foregroundStyle(log.isWarmup ? .secondary : .primary)

            if log.prescribedLoad > 0 {
                TextField("load", value: $log.actualLoad, format: .number)
                    .keyboardType(.decimalPad).frame(width: 56)
                Text(units.display.lowercased()).font(.caption).foregroundStyle(.secondary)
            } else {
                Text("BW").font(.caption).foregroundStyle(.secondary).frame(width: 56 + 28, alignment: .leading)
            }

            Text("×").foregroundStyle(.secondary)
            TextField("reps", value: $log.actualReps, format: .number)
                .keyboardType(.numberPad).frame(width: 38)

            Spacer()
            if !log.isWarmup {
                Picker("RIR", selection: $log.rir) {
                    ForEach([0.0, 1, 2, 3, 4, 5], id: \.self) { Text("\(Int($0))").tag($0) }
                }
                .pickerStyle(.menu).labelsHidden().frame(width: 56)
            }
        }
        .textFieldStyle(.roundedBorder)
    }

    private func toggle() {
        log.completed.toggle()
        if log.completed && !log.isWarmup { onCompletedWorkingSet() }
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
        VStack(spacing: 6) {
            HStack {
                Image(systemName: "timer")
                Text("Rest · \(timer.exerciseName)").font(.subheadline).lineLimit(1)
                Spacer()
                Text(timer.label).font(.title3.monospacedDigit().bold())
            }
            ProgressView(value: timer.progress)
            HStack {
                Button("−15s") { timer.add(-15) }
                Spacer()
                Button("+15s") { timer.add(15) }
                Spacer()
                Button("Skip") { timer.skip() }.bold()
            }
            .font(.subheadline)
            .buttonStyle(.bordered)
        }
        .padding(12)
        .background(.regularMaterial)
        .clipShape(RoundedRectangle(cornerRadius: 14))
        .padding(.horizontal)
        .padding(.bottom, 6)
    }
}
