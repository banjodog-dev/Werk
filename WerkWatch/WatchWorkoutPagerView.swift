import SwiftUI

struct WatchWorkoutPagerView: View {
    @ObservedObject var bridge: WatchSessionBridge
    let snapshot: WatchWorkoutSnapshot
    @State private var page: Int
    @Environment(\.isLuminanceReduced) private var dimmed
    @ScaledMetric(relativeTo: .headline) private var titleScale: CGFloat = 1

    init(bridge: WatchSessionBridge, snapshot: WatchWorkoutSnapshot) {
        self.bridge = bridge
        self.snapshot = snapshot
        _page = State(initialValue: bridge.initialPage)
    }

    var body: some View {
        // Give both tabs the same finite proposal, even when the pager asks for an ideal size.
        GeometryReader { screen in
            pages(height: screen.size.height)
                .frame(width: screen.size.width, height: screen.size.height)
        }
    }

    private func pages(height: CGFloat) -> some View {
        TabView(selection: $page) {
            TimelineView(.periodic(from: .now, by: dimmed ? 60 : 1)) { tick in
                WatchPage { size in
                    VStack(spacing: size.spacing) {
                        exerciseHeader(size: size)
                        if snapshot.isPaused {
                            status(symbol: "pause.fill", actionTitle: "Resume", colour: Bento.sage,
                                   size: size, action: bridge.togglePause)
                        } else if snapshot.isResting(at: tick.date) {
                            rest(at: tick.date, size: size)
                        } else if snapshot.totalSets == 0 {
                            status(symbol: "checkmark.circle", actionTitle: "View controls", colour: Bento.accent,
                                   size: size) { page = 1 }
                        } else {
                            SetControls(bridge: bridge, snapshot: snapshot, size: size)
                                .id(snapshot.setKey ?? String(snapshot.currentSetIndex))
                        }
                        WatchMetrics(manager: bridge.manager,
                            elapsed: bridge.demo ? bridge.manager.elapsedSeconds : snapshot.elapsedSeconds(at: tick.date),
                            dimmed: dimmed, size: size)
                    }
                }
            }
            .frame(height: height, alignment: .top)
            .tag(0)
            WorkoutControls(bridge: bridge, manager: bridge.manager, snapshot: snapshot, page: $page)
                .frame(height: height, alignment: .top)
                .tag(1)
        }
        .tabViewStyle(.verticalPage)
        .opacity(dimmed ? 0.72 : 1)
    }

    private func exerciseHeader(size: WatchPageSize) -> some View {
        let titleSize = snapshot.exerciseName.count > 28 ? 13 : size.scaled(14, 16)
        return HStack(alignment: .top, spacing: 4) {
            Text(snapshot.exerciseName)
                .font(.system(size: titleSize * titleScale, weight: .bold, design: .rounded))
                .lineLimit(2).minimumScaleFactor(0.6)
                .allowsTightening(true)
                .frame(maxWidth: .infinity, alignment: .leading)
            if snapshot.totalSets > 0 {
                VStack(spacing: 2) {
                    Text(bridge.pairedWorkout ? "Set \(snapshot.currentSetIndex) of \(snapshot.totalSets)"
                                              : "Set \(snapshot.currentSetIndex)")
                        .font(.system(size: 10, weight: .bold))
                        .padding(.horizontal, 6).padding(.vertical, 3)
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

    private func status(symbol: String, actionTitle: String, colour: Color,
                        size: WatchPageSize, action: @escaping () -> Void) -> some View {
        VStack(spacing: size.spacing) {
            Image(systemName: symbol)
                .font(.system(size: size.scaled(28, 42), weight: .semibold))
                .foregroundStyle(colour)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .accessibilityHidden(true)
            Button(actionTitle, action: action)
                .buttonStyle(WatchButtonStyle(colour: colour, height: size.actionHeight))
        }
    }

    private func rest(at now: Date, size: WatchPageSize) -> some View {
        let seconds = snapshot.remainingRestSeconds(at: now)
        let fraction = min(1, Double(seconds) / Double(max(1, snapshot.restTotalSeconds ?? seconds)))
        let buttonHeight = size.scaled(42, 44)
        let minimumTimerHeight = size.scaled(32, 48)
        return VStack(spacing: size.spacing) {
            VStack(spacing: 0) {
                Text("Rest Timer")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(Bento.sage)
                GeometryReader { space in
                    Text(clockLabel(seconds))
                        .font(.system(size: min(66, space.size.height * 0.94), weight: .bold, design: .rounded))
                        .monospacedDigit()
                        .lineLimit(1).minimumScaleFactor(0.6)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(width: space.size.width, height: space.size.height)
                }
                .frame(minHeight: minimumTimerHeight, idealHeight: minimumTimerHeight, maxHeight: .infinity)
                ProgressView(value: fraction)
                    .progressViewStyle(.linear)
                    .tint(Bento.sage)
                    .frame(maxWidth: .infinity, minHeight: 4, maxHeight: 4)
                    .clipShape(Capsule())
            }
            HStack(spacing: 5) {
                Button("+15s") { bridge.changeRest(skip: false) }
                    .buttonStyle(WatchButtonStyle(height: buttonHeight))
                Button("Skip") { bridge.changeRest(skip: true) }
                    .buttonStyle(WatchButtonStyle(colour: Bento.accent, height: buttonHeight))
            }
        }
    }
}

private struct SetControls: View {
    @ObservedObject var bridge: WatchSessionBridge
    let snapshot: WatchWorkoutSnapshot
    let size: WatchPageSize
    @State private var weight: Double?
    @State private var reps: Int?
    @State private var edit: Field?

    private enum Field: String, Identifiable {
        case weight, reps
        var id: String { rawValue }
    }

    private var kg: Double { weight ?? snapshot.targetWeightKg ?? 0 }
    private var count: Int { reps ?? snapshot.targetReps ?? 0 }
    private var weightValue: String {
        kg == 0 ? "BW" : kg.formatted(.number.precision(.fractionLength(0...2)))
    }
    private var repsValue: String { count == 0 ? "–" : String(count) }
    private var repsUnit: String { snapshot.isTimedExercise ? "sec" : "reps" }
    private var weightText: String { kg == 0 ? weightValue : "\(weightValue) kg" }
    private var repsText: String { "\(repsValue) \(repsUnit)" }

    var body: some View {
        VStack(spacing: size.spacing) {
            HStack(spacing: 5) {
                fieldButton(weightValue, unit: kg == 0 ? nil : "kg", field: .weight)
                fieldButton(repsValue, unit: repsUnit, field: .reps)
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
            .buttonStyle(WatchButtonStyle(colour: Bento.accent, height: size.actionHeight))
            .disabled(bridge.waitingForSet)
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
    }

    private func fieldButton(_ value: String, unit: String?, field: Field) -> some View {
        Button { edit = field } label: {
            VStack(spacing: 1) {
                Text(value)
                    .font(.system(size: size.scaled(26, 32), weight: .bold, design: .rounded))
                    .foregroundStyle(Bento.ink)
                    .monospacedDigit().minimumScaleFactor(0.5).lineLimit(1)
                if let unit {
                    Text(unit)
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(Bento.secondary)
                }
            }
            .padding(.horizontal, 3)
            .frame(maxWidth: .infinity, minHeight: 46, maxHeight: .infinity)
            .background(Bento.card, in: RoundedRectangle(cornerRadius: 13))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(field == .weight ? weightText : repsText))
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
    let size: WatchPageSize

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
        .font(.system(size: size.scaled(13, 14), weight: .semibold, design: .rounded))
        .monospacedDigit().lineLimit(1).minimumScaleFactor(0.75)
        .padding(.horizontal, size.scaled(17, 21))
    }
}

private func clockLabel(_ seconds: Int) -> String {
    String(format: "%02d:%02d", seconds / 60, seconds % 60)
}

struct WatchEffortView: View {
    let answer: (Int?) -> Void
    @State private var score = 5

    var body: some View {
        WatchPage { size in
            VStack(spacing: size.spacing) {
                Text("Workout effort")
                    .font(.headline).foregroundStyle(Bento.secondary)
                HStack(spacing: 4) {
                    adjust(-1)
                    Text("\(score)")
                        .font(.system(size: size.scaled(36, 48), weight: .bold, design: .rounded))
                        .monospacedDigit().lineLimit(1).minimumScaleFactor(0.65)
                        .frame(maxWidth: .infinity)
                        .accessibilityLabel("\(score) out of 10")
                    adjust(1)
                }
                .frame(maxHeight: .infinity)
                Text(EffortScale.label(for: score))
                    .font(.headline).foregroundStyle(Bento.accent)
                HStack(spacing: 5) {
                    Button("Skip") { answer(nil) }
                        .buttonStyle(WatchButtonStyle(height: size.actionHeight))
                    Button("Save") { answer(score) }
                        .buttonStyle(WatchButtonStyle(colour: Bento.accent, height: size.actionHeight))
                }
            }
        }
    }

    private func adjust(_ delta: Int) -> some View {
        let next = EffortScale.clamp(score + delta)
        return Button { score = next } label: {
            Image(systemName: delta < 0 ? "minus" : "plus")
        }
        .buttonStyle(WatchButtonStyle(height: 44))
        .frame(width: 44)
        .accessibilityLabel(delta < 0 ? "Decrease effort" : "Increase effort")
        .disabled(score == next)
        .opacity(score == next ? 0.4 : 1)
    }
}

private struct WorkoutControls: View {
    @ObservedObject var bridge: WatchSessionBridge
    @ObservedObject var manager: WatchWorkoutManager
    let snapshot: WatchWorkoutSnapshot
    @Binding var page: Int
    @State private var confirming = false

    var body: some View {
        WatchPage { size in
            let minimumHeight = size.scaled(40, 46)
            VStack(spacing: size.spacing) {
                Button(action: bridge.togglePause) {
                    Label(snapshot.isPaused ? "Resume" : "Pause",
                          systemImage: snapshot.isPaused ? "play.fill" : "pause.fill")
                }
                .buttonStyle(WatchButtonStyle(colour: snapshot.isPaused ? Bento.sage : Bento.elevated,
                                              height: minimumHeight, expands: true))
                Button { confirming = true } label: {
                    Label("End Workout", systemImage: "stop.fill")
                }
                .buttonStyle(WatchButtonStyle(colour: Bento.accent, height: minimumHeight, expands: true))
                if bridge.pairedWorkout || snapshot.totalExercises > 1 {
                    HStack(spacing: 5) {
                        Button { move(-1) } label: { Label("Prev", systemImage: "chevron.left") }
                        Button { move(1) } label: {
                            HStack(spacing: 4) { Text("Next"); Image(systemName: "chevron.right") }
                        }
                    }
                    .buttonStyle(WatchButtonStyle(height: minimumHeight, expands: true))
                    .disabled(snapshot.isPaused || snapshot.totalExercises < 2 || snapshot.totalSets == 0)
                }
                ConnectionPill(connected: bridge.pairedWorkout && bridge.reachable)
                if !bridge.demo, manager.expectsRecording, !manager.isRecording {
                    Text("Not recording to Health — Werk may not stay on screen")
                        .font(.caption2).foregroundStyle(Bento.amber)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 12)
                }
                if let error = manager.errorMessage {
                    Text(error).font(.caption2).foregroundStyle(Bento.amber)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 20)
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
