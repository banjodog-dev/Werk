import SwiftUI

struct WatchWorkoutPagerView: View {
    @ObservedObject var bridge: WatchSessionBridge
    let snapshot: WatchWorkoutSnapshot
    @State private var page: Int
    @Environment(\.isLuminanceReduced) private var dimmed

    init(bridge: WatchSessionBridge, snapshot: WatchWorkoutSnapshot) {
        self.bridge = bridge
        self.snapshot = snapshot
        _page = State(initialValue: bridge.initialPage)
    }

    var body: some View {
        TabView(selection: $page) {
            TimelineView(.periodic(from: .now, by: dimmed ? 60 : 1)) { tick in
                WatchPage {
                    VStack(spacing: 6) {
                        exerciseHeader
                        if snapshot.isPaused {
                            Button("Resume", action: bridge.togglePause)
                                .buttonStyle(WatchButtonStyle(colour: Bento.sage))
                        } else if snapshot.isResting(at: tick.date) {
                            rest(at: tick.date)
                        } else if snapshot.totalSets == 0 {
                            Button("View controls") { page = 1 }
                                .buttonStyle(WatchButtonStyle(colour: Bento.accent))
                        } else {
                            SetControls(bridge: bridge, snapshot: snapshot)
                                .id(snapshot.setKey ?? String(snapshot.currentSetIndex))
                        }
                        WatchMetrics(manager: bridge.manager,
                            elapsed: bridge.demo ? bridge.manager.elapsedSeconds : snapshot.elapsedSeconds(at: tick.date),
                            dimmed: dimmed)
                    }
                }
            }
            .tag(0)
            WorkoutControls(bridge: bridge, manager: bridge.manager, snapshot: snapshot, page: $page)
                .tag(1)
        }
        .tabViewStyle(.verticalPage)
        .opacity(dimmed ? 0.72 : 1)
    }

    private var exerciseHeader: some View {
        HStack(spacing: 4) {
            Text(snapshot.exerciseName)
                .font(.system(size: snapshot.exerciseName.count > 28 ? 13 : 16, weight: .bold, design: .rounded))
                .lineLimit(2).minimumScaleFactor(0.6)
                .allowsTightening(true)
                .frame(maxWidth: .infinity, alignment: .leading)
            if snapshot.totalSets > 0 {
                VStack(spacing: 2) {
                    Text(bridge.pairedWorkout ? "Set \(snapshot.currentSetIndex) of \(snapshot.totalSets)"
                                              : "Set \(snapshot.currentSetIndex)")
                        .font(.system(size: 10, weight: .bold))
                        .padding(.horizontal, 6).padding(.vertical, 4)
                        .background(Bento.accent.opacity(0.23), in: Capsule())
                    if let rir = snapshot.targetRIR {
                        Text("RIR \(rir)").font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(Bento.amber)
                    }
                }
                .fixedSize()
            }
        }
        .padding(.trailing, 10)
    }

    private func rest(at now: Date) -> some View {
        let seconds = snapshot.remainingRestSeconds(at: now)
        let fraction = min(1, Double(seconds) / Double(max(1, snapshot.restTotalSeconds ?? seconds)))
        return VStack(spacing: 4) {
            VStack(spacing: 1) {
                HStack {
                    Text("Rest Timer").font(.system(size: 12, weight: .semibold)).foregroundStyle(Bento.sage)
                    Spacer(minLength: 3)
                    Text(clockLabel(seconds))
                        .font(.system(size: 24, weight: .bold, design: .rounded))
                        .monospacedDigit()
                }
                .lineLimit(1).minimumScaleFactor(0.75)
                ProgressView(value: fraction).progressViewStyle(.linear).tint(Bento.sage)
            }
            .padding(.horizontal, 9).padding(.vertical, 4)
            .background(Bento.card, in: RoundedRectangle(cornerRadius: 13))
            HStack(spacing: 5) {
                Button("+15s") { bridge.changeRest(skip: false) }
                    .buttonStyle(WatchButtonStyle(height: 36))
                Button("Skip") { bridge.changeRest(skip: true) }
                    .buttonStyle(WatchButtonStyle(colour: Bento.accent, height: 36))
            }
        }
    }
}

private struct SetControls: View {
    @ObservedObject var bridge: WatchSessionBridge
    let snapshot: WatchWorkoutSnapshot
    @State private var weight: Double?
    @State private var reps: Int?
    @State private var edit: Field?

    private enum Field: String, Identifiable {
        case weight, reps
        var id: String { rawValue }
    }

    private var kg: Double { weight ?? snapshot.targetWeightKg ?? 0 }
    private var count: Int { reps ?? snapshot.targetReps ?? 0 }
    private var weightText: String {
        kg == 0 ? "BW" : kg.formatted(.number.precision(.fractionLength(0...2))) + " kg"
    }
    private var repsText: String {
        (count == 0 ? "–" : String(count)) + (snapshot.isTimedExercise ? " sec" : " reps")
    }

    var body: some View {
        HStack(spacing: 5) {
            fieldButton(weightText, field: .weight)
            fieldButton(repsText, field: .reps)
        }
        .sheet(item: $edit) { field in
            VStack(spacing: 10) {
                Text(field == .weight ? weightText : repsText)
                    .font(.title2.bold()).monospacedDigit()
                HStack {
                    Button { adjust(field, by: -1) } label: { Image(systemName: "minus") }
                        .accessibilityLabel("Decrease")
                    Button { adjust(field, by: 1) } label: { Image(systemName: "plus") }
                        .accessibilityLabel("Increase")
                }
                .buttonStyle(WatchButtonStyle(height: 44))
                Button("Done") { edit = nil }
                    .buttonStyle(WatchButtonStyle(colour: Bento.accent))
            }
        }
        Button {
            if count == 0 { edit = .reps }
            else { bridge.logSet(weight: kg, reps: count) }
        } label: {
            HStack(spacing: 6) {
                Image(systemName: bridge.waitingForSet ? "clock" : "checkmark")
                Text(bridge.waitingForSet ? "Awaiting iPhone" : count == 0 ? "Enter reps" : "Log Set")
            }
        }
        .buttonStyle(WatchButtonStyle(colour: Bento.accent, height: 41))
        .disabled(bridge.waitingForSet)
    }

    private func fieldButton(_ value: String, field: Field) -> some View {
        Button { edit = field } label: {
            Text(value)
                .font(.system(size: 18, weight: .bold, design: .rounded))
                .monospacedDigit().minimumScaleFactor(0.6).lineLimit(1)
                .frame(maxWidth: .infinity, minHeight: 40)
                .background(Bento.card, in: RoundedRectangle(cornerRadius: 13))
        }
        .buttonStyle(.plain)
        .accessibilityHint(field == .weight ? "Adjust weight" : "Adjust repetitions or seconds")
    }

    private func adjust(_ field: Field, by delta: Int) {
        switch field {
        case .weight: weight = max(0, kg + Double(delta) * 0.5)
        case .reps: reps = max(1, count + delta)
        }
    }
}

private struct WatchMetrics: View {
    @ObservedObject var manager: WatchWorkoutManager
    let elapsed: TimeInterval
    let dimmed: Bool

    var body: some View {
        HStack(spacing: 3) {
            Text(clockLabel(Int(elapsed)))
            Spacer(minLength: 0)
            HStack(spacing: 2) {
                Image(systemName: "heart.fill").foregroundStyle(Bento.accent)
                Text(manager.heartRateBPM.map { String(Int($0.rounded())) } ?? "–")
            }
            Spacer(minLength: 0)
            if manager.errorMessage != nil {
                Label("Health", systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(Bento.amber)
            } else {
                Text("\(Int(manager.activeCaloriesKcal.rounded())) kcal")
                    .foregroundStyle(dimmed ? Bento.ink : Bento.secondary)
            }
        }
        .font(.system(size: 12, weight: .semibold, design: .rounded))
        .monospacedDigit().lineLimit(1).minimumScaleFactor(0.75)
        .padding(.horizontal, 3)
    }
}

private func clockLabel(_ seconds: Int) -> String {
    String(format: "%02d:%02d", seconds / 60, seconds % 60)
}

private struct WorkoutControls: View {
    @ObservedObject var bridge: WatchSessionBridge
    @ObservedObject var manager: WatchWorkoutManager
    let snapshot: WatchWorkoutSnapshot
    @Binding var page: Int
    @State private var confirming = false

    var body: some View {
        WatchPage {
            VStack(spacing: 6) {
                Button(action: bridge.togglePause) {
                    Label(snapshot.isPaused ? "Resume" : "Pause",
                          systemImage: snapshot.isPaused ? "play.fill" : "pause.fill")
                }
                .buttonStyle(WatchButtonStyle(colour: snapshot.isPaused ? Bento.sage : Bento.elevated))
                Button { confirming = true } label: {
                    Label("End Workout", systemImage: "stop.fill")
                }
                .buttonStyle(WatchButtonStyle(colour: Bento.accent))
                if bridge.pairedWorkout || snapshot.totalExercises > 1 {
                    HStack(spacing: 5) {
                        Button { move(-1) } label: { Label("Prev", systemImage: "chevron.left") }
                        Button { move(1) } label: {
                            HStack(spacing: 4) { Text("Next"); Image(systemName: "chevron.right") }
                        }
                    }
                    .buttonStyle(WatchButtonStyle(height: 36))
                    .disabled(snapshot.isPaused || snapshot.totalExercises < 2 || snapshot.totalSets == 0)
                }
                ConnectionPill(connected: bridge.pairedWorkout && bridge.reachable)
                if let error = manager.errorMessage {
                    Text(error).font(.caption2).foregroundStyle(Bento.amber)
                }
            }
        }
        .alert("End workout?", isPresented: $confirming) {
            Button("Save to Health") { bridge.end(save: true) }
            Button("Discard", role: .destructive) { bridge.end(save: false) }
            Button("Cancel", role: .cancel) {}
        } message: {
            if bridge.pairedWorkout { Text("Discard also removes the workout and its sets on iPhone.") }
        }
    }

    private func move(_ delta: Int) {
        bridge.selectExercise(delta)
        page = 0
    }
}
