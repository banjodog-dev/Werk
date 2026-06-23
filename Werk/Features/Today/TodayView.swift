import SwiftUI
import SwiftData
#if canImport(UIKit)
import UIKit
#endif

struct TodayView: View {
    let programme: Programme
    @Environment(\.modelContext) private var context
    @Query private var profiles: [TrainingProfile]
    @AppStorage(displayUnitsDefaultsKey) private var displayOverrideRaw = DisplayUnitsPreference.follow.rawValue
    @State private var session: WorkoutSession?
    @State private var reloadToken = 0
    @State private var selectedDayIndex: Int?       // nil ⇒ follow the recommended next day
    @State private var showSkipConfirm = false
    @State private var showCancelConfirm = false
    @State private var generatingTravel = false
    @State private var summary: WorkoutService.SessionSummary?

    private var plan: WorkoutService.WeekPlan? { WorkoutService.weekPlan(for: programme, context: context) }

    var body: some View {
        NavigationStack {
            Group {
                if generatingTravel {
                    VStack(spacing: 14) {
                        ProgressView().tint(Theme.accent)
                        Text("Designing your travel session…")
                            .font(.subheadline).foregroundStyle(Theme.secondaryText)
                    }
                } else if let plan {
                    if let session {
                        SessionScroll(session: session, programme: programme, plan: plan,
                                      selectedDayIndex: selectedDayIndex ?? plan.recommendedDayIndex,
                                      onSelectDay: { idx in
                            // Picking a programmed day while a travel session is active discards the
                            // travel session and loads the real workout for that day.
                            if session.isTravel {
                                WorkoutService.cancel(session, context: context)
                                self.session = nil
                                selectedDayIndex = idx
                                reloadToken += 1
                                return
                            }
                            guard idx != (selectedDayIndex ?? plan.recommendedDayIndex) else { return }
                            selectedDayIndex = idx
                            reloadToken += 1
                        }, onComplete: {
                            let finished = session
                            let result = WorkoutService.complete(finished, programme: programme, context: context)
                            Task { await HealthKitManager.shared.save(session: finished) }
                            self.session = nil
                            self.selectedDayIndex = nil       // snap back to the new recommendation
                            summary = result
                            reloadToken += 1
                        }, onTravel: { focus, equipment, minutes in
                            let idx = selectedDayIndex ?? plan.recommendedDayIndex
                            let slots = WorkoutService.travelSlots(for: programme, dayIndex: idx, focus: focus)
                            let input = trainingInput
                            generatingTravel = true
                            Task {
                                // AI designs the session; nil falls back to deterministic substitution.
                                let aiPlan = await TravelDesigner().plan(
                                    slots: slots, equipment: equipment, minutes: minutes, input: input)
                                self.session = WorkoutService.makeTravelSession(
                                    programme: programme, week: plan.week, dayIndex: idx,
                                    equipment: equipment, focus: focus, minutes: minutes,
                                    input: input, context: context, plan: aiPlan)
                                generatingTravel = false
                                reloadToken += 1
                            }
                        })
                    } else {
                        ProgressView().tint(Theme.accent)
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
                if let session {
                    ToolbarItem(placement: .topBarTrailing) {
                        Menu {
                            unitToggle
                            Divider()
                            if session.isTravel {
                                // A travel session isn't a programmed slot to skip past — you just
                                // discard it and drop back to your real workout.
                                Button(role: .destructive) { showCancelConfirm = true } label: {
                                    Label("Cancel travel session", systemImage: "xmark.circle")
                                }
                            } else {
                                if session.startedAt != nil {
                                    Button(role: .destructive) { showCancelConfirm = true } label: {
                                        Label("Cancel workout", systemImage: "xmark.circle")
                                    }
                                }
                                Button(role: .destructive) { showSkipConfirm = true } label: {
                                    Label("Skip this workout", systemImage: "forward.end")
                                }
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
            Text(session?.isTravel == true
                 ? "Discards this travel session and drops you back to your programmed workout. Nothing is logged or progressed."
                 : "Discards the sets you've logged and resets the timer. This workout stays next in line and starts fresh — nothing is skipped or progressed.")
        }
        .sheet(item: $summary) { SessionSummaryView(summary: $0) }
        .task(id: reloadToken) { resolveSession() }
    }

    private func resolve(_ action: (WorkoutSession) -> Void) {
        if let s = session { action(s); session = nil; selectedDayIndex = nil; reloadToken += 1 }
    }

    private func resolveSession() {
        guard let plan else { session = nil; return }
        let dayIndex = selectedDayIndex ?? plan.recommendedDayIndex
        session = WorkoutService.session(for: programme, week: plan.week, dayIndex: dayIndex, context: context)
    }

    private var trainingInput: TrainingInput {
        profiles.first?.input ?? TrainingInput(
            goal: programme.goal, experience: .intermediate, daysPerWeek: programme.daysPerWeek,
            sessionMinutes: 60, units: programme.units, bodyweight: 80,
            equipment: Set(Equipment.allCases), injuries: "", likes: "", dislikes: "")
    }

    private var displayUnits: Units { resolvedDisplayUnits(programme.units, override: displayOverrideRaw) }

    /// Flips the displayed weights between the programme's own unit and the other one — for training
    /// against a foreign gym's plates (e.g. lb while travelling in the US) without converting any
    /// stored data. Plate-aware: shown loads snap to loadable plates in the chosen unit.
    @ViewBuilder private var unitToggle: some View {
        let alt: Units = programme.units == .kg ? .lb : .kg
        let showingAlt = displayUnits == alt
        Button {
            displayOverrideRaw = showingAlt ? DisplayUnitsPreference.follow.rawValue : alt.rawValue
        } label: {
            Label(showingAlt ? "Show weights in \(programme.units.display)"
                             : "Show weights in \(alt.display)",
                  systemImage: "scalemass")
        }
    }
}

// MARK: - Scrollable session content

private struct SessionScroll: View {
    @Bindable var session: WorkoutSession
    let programme: Programme
    let plan: WorkoutService.WeekPlan
    let selectedDayIndex: Int
    let onSelectDay: (Int) -> Void
    let onComplete: () -> Void
    let onTravel: (WorkoutService.TravelFocus, Set<Equipment>, Int) -> Void

    @Environment(\.modelContext) private var context
    @Environment(\.scenePhase) private var scenePhase
    @Query private var profiles: [TrainingProfile]
    @AppStorage(displayUnitsDefaultsKey) private var displayOverrideRaw = DisplayUnitsPreference.follow.rawValue
    @StateObject private var timer = RestTimer()
    @State private var swapTarget: ExercisePrescription?
    @State private var showAddExercise = false
    @State private var showCompleteConfirm = false
    @State private var showTravel = false
    @State private var keyboardUp = false
    @State private var daysExpanded = false
    @State private var showCoach = false
    @State private var continuationCue: String?      // "drop set" / "myo-reps" / "rest-pause" cue to show now

    /// Surface a "go straight into the next set" cue with an attention-grabbing haptic.
    private func showContinuationCue(_ cue: String) {
        timer.skip()                 // ensure no rest bar competes
        continuationCue = cue
        #if canImport(UIKit)
        UINotificationFeedbackGenerator().notificationOccurred(.warning)
        #endif
    }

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
    private var displayUnits: Units { resolvedDisplayUnits(programme.units, override: displayOverrideRaw) }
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

                if session.isTravel {
                    Label("Travel session — logged for credit, but it won't change your loads. Your programme resumes where it left off.",
                          systemImage: "airplane")
                        .font(.caption).foregroundStyle(Theme.rir)
                        .padding(.horizontal, 4)
                }

                if displayUnits != programme.units {
                    Label("Showing weights in \(displayUnits.display), rounded to the nearest plate. Your programme still tracks in \(programme.units.display).",
                          systemImage: "scalemass")
                        .font(.caption).foregroundStyle(Theme.accent)
                        .padding(.horizontal, 4)
                }

                ForEach(orders, id: \.self) { order in
                    if let p = prescriptionsByOrder[order] {
                        ExerciseCard(prescription: p,
                                     logs: session.sortedLogs.filter { $0.order == order },
                                     units: programme.units,
                                     displayUnits: displayUnits,
                                     isActive: session.startedAt != nil,
                                     onSwap: { swapTarget = p },
                                     onSetCompleted: { startsRest in
                                         NotificationManager.requestAuthorization()
                                         // Drop / myo / rest-pause sets continue with little or no
                                         // rest, so they don't kick off the full rest timer.
                                         if startsRest {
                                             continuationCue = nil   // a real rest replaces any cue
                                             timer.start(seconds: p.restSeconds, exerciseName: p.exerciseName)
                                         } else {
                                             timer.skip()
                                         }
                                     },
                                     onSetUncompleted: { timer.skip() },
                                     onContinuationNext: { cue in showContinuationCue(cue) })
                    }
                }

                Button { showAddExercise = true } label: {
                    Label("Add exercise", systemImage: "plus")
                        .font(.subheadline.weight(.medium))
                        .frame(maxWidth: .infinity).padding(.vertical, 13)
                        .foregroundStyle(Theme.accentGradient)
                        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Theme.cardStroke))
                }

                // Only offer completion once the workout is under way — prevents completing (and
                // progressing on) a freshly-loaded session that was never started.
                if session.startedAt != nil {
                    Button { showCompleteConfirm = true } label: {
                        Text("Complete session").font(.headline)
                            .frame(maxWidth: .infinity).padding(.vertical, 15)
                            .background(Theme.accentGradient, in: RoundedRectangle(cornerRadius: 14))
                            .foregroundStyle(Theme.background)
                    }
                    .disabled(!WorkoutService.canComplete(session))
                    .opacity(WorkoutService.canComplete(session) ? 1 : 0.5)
                    .padding(.top, 4)
                }
            }
            .padding(.horizontal, 20)
            .padding(.bottom, 30)
        }
        .scrollDismissesKeyboard(.immediately)   // swipe/scroll anywhere to dismiss the number pad
        .confirmationDialog("Complete this workout?", isPresented: $showCompleteConfirm, titleVisibility: .visible) {
            Button("Complete workout") { onComplete() }
            Button("Keep going", role: .cancel) {}
        } message: {
            Text("Your logged sets are saved and your lifts progress to next time. Unticked sets won't count.")
        }
        .safeAreaInset(edge: .bottom) {
            // Hide these while editing so they don't collide with the keyboard's Done bar.
            if !keyboardUp {
                if timer.isActive {
                    RestTimerBar(timer: timer)
                } else if let cue = continuationCue {
                    ContinuationCueBar(label: cue) { continuationCue = nil }
                        .task(id: cue) {
                            // Auto-dismiss after a few seconds so it doesn't linger into the next set.
                            try? await Task.sleep(for: .seconds(6))
                            if continuationCue == cue { continuationCue = nil }
                        }
                }
            }
        }
        #if canImport(UIKit)
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillShowNotification)) { _ in keyboardUp = true }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillHideNotification)) { _ in keyboardUp = false }
        #endif
        // Re-sync the timer when returning to the app — the user may have hit ±15s/Skip on the lock screen.
        .onChange(of: scenePhase) { _, phase in if phase == .active { timer.resync() } }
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
        .sheet(isPresented: $showTravel) {
            TravelSetupView(dayName: session.dayName,
                            defaultEquipment: equipment,
                            defaultMinutes: trainingInput.sessionMinutes,
                            onGenerate: onTravel)
        }
        .overlay(alignment: .bottomTrailing) { coachButton }
        .sheet(isPresented: $showCoach) {
            CoachChatView(programme: programme, profile: profiles.first, session: session)
        }
    }

    /// Persistent "ask your coach" button, floating over the workout. Lifts above the rest/cue bar
    /// when one is showing, and hides while the keyboard is up so it never covers the number pad.
    @ViewBuilder private var coachButton: some View {
        let barShowing = (timer.isActive || continuationCue != nil)
        if !keyboardUp {
            Button { showCoach = true } label: {
                Image(systemName: "sparkles")
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(Theme.background)
                    .frame(width: 52, height: 52)
                    .background(Theme.accentGradient, in: Circle())
                    .shadow(color: .black.opacity(0.35), radius: 8, y: 3)
            }
            .buttonStyle(.plain)
            .padding(.trailing, 20)
            .padding(.bottom, barShowing ? 104 : 28)
            .animation(.easeInOut(duration: 0.2), value: barShowing)
            .accessibilityLabel("Ask your coach")
        }
    }

    private var sessionCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                Image(systemName: session.isTravel ? "airplane" : "calendar")
                    .font(.subheadline.weight(.bold))
                    .foregroundStyle(Theme.background)
                    .frame(width: 30, height: 30)
                    .background(Theme.accentGradient, in: RoundedRectangle(cornerRadius: 8))
                Text(session.isTravel ? "Travel session" : "Week \(session.week) · Block \(session.blockNumber)")
                    .font(.title3.weight(.semibold)).foregroundStyle(.white)
                Spacer()
                if session.isTravel {
                    Text("TRAVEL").font(.caption2.bold()).foregroundStyle(Theme.rir)
                        .padding(.horizontal, 8).padding(.vertical, 3)
                        .background(Theme.rir.opacity(0.15), in: Capsule())
                } else if programme.designSource != .unknown {
                    let isAI = programme.designSource == .ai
                    Text(programme.designSource.badge)
                        .font(.caption2.bold())
                        .foregroundStyle(isAI ? Theme.accent : Theme.secondaryText)
                        .padding(.horizontal, 8).padding(.vertical, 3)
                        .background((isAI ? Theme.accent : Theme.secondaryText).opacity(0.15), in: Capsule())
                }
                if pos.isDeload {
                    Text("DELOAD").font(.caption.bold()).foregroundStyle(.orange)
                        .padding(.horizontal, 8).padding(.vertical, 3)
                        .background(.orange.opacity(0.18), in: Capsule())
                }
            }
            if session.startedAt == nil {
                // Tap the day to expand the week and pick a different workout to start.
                Button { withAnimation(.easeInOut(duration: 0.2)) { daysExpanded.toggle() } } label: {
                    HStack(alignment: .firstTextBaseline) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(session.dayName).font(.title3.weight(.semibold)).foregroundStyle(.white)
                            Text(session.isTravel ? "Maintenance · limited gym" : "target \(Format.rir(Periodization.targetRIR(at: pos)))")
                                .font(.caption).foregroundStyle(Theme.secondaryText)
                        }
                        Spacer()
                        Image(systemName: daysExpanded ? "chevron.up" : "chevron.down")
                            .font(.subheadline).foregroundStyle(Theme.secondaryText)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                if daysExpanded {
                    VStack(spacing: 0) {
                        ForEach(Array(plan.days.enumerated()), id: \.element.id) { index, day in
                            if index > 0 { Rectangle().fill(Theme.cardStroke).frame(height: 1) }
                            dayChoiceRow(day)
                        }
                        Rectangle().fill(Theme.cardStroke).frame(height: 1)
                        travelChoiceRow
                    }
                    .padding(.top, 4)
                }
            } else {
                Text(session.isTravel ? "\(session.dayName) · maintenance"
                                      : "\(session.dayName) · target \(Format.rir(Periodization.targetRIR(at: pos)))")
                    .font(.subheadline).foregroundStyle(Theme.secondaryText)
            }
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

    /// A selectable workout in the expanded week list: name, done-this-week ✓, last-completed, and
    /// a radio dot for the current selection. Picking one loads it (Start then begins that workout).
    private func dayChoiceRow(_ day: WorkoutService.DaySchedule) -> some View {
        // While a travel session is active, no programmed day is the selected one.
        let isSelected = !session.isTravel && day.dayIndex == selectedDayIndex
        return Button {
            onSelectDay(day.dayIndex)
            withAnimation(.easeInOut(duration: 0.2)) { daysExpanded = false }
        } label: {
            HStack(spacing: 12) {
                Image(systemName: isSelected ? "largecircle.fill.circle" : "circle")
                    .font(.body).foregroundStyle(isSelected ? AnyShapeStyle(Theme.accentGradient) : AnyShapeStyle(Theme.secondaryText))
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 5) {
                        Text(day.name).font(.subheadline.weight(.medium)).foregroundStyle(.white)
                        if day.resolvedThisWeek {
                            Image(systemName: day.resolvedByTravel ? "airplane.circle.fill" : "checkmark.circle.fill")
                                .font(.caption2)
                                .foregroundStyle(day.resolvedByTravel ? Theme.rir : Theme.accent)
                        }
                    }
                    Text(dayDetail(day)).font(.caption2).foregroundStyle(Theme.secondaryText)
                }
                Spacer()
            }
            .contentShape(Rectangle())
            .padding(.vertical, 8)
        }
        .buttonStyle(.plain)
    }

    /// A "limited gym" entry at the foot of the week list — opens the travel-session setup instead
    /// of a programmed day. Sits where you'd look to pick an alternative workout.
    private var travelChoiceRow: some View {
        Button {
            withAnimation(.easeInOut(duration: 0.2)) { daysExpanded = false }
            showTravel = true
        } label: {
            HStack(spacing: 12) {
                Image(systemName: session.isTravel ? "airplane.circle.fill" : "airplane.circle")
                    .font(.body)
                    .foregroundStyle(session.isTravel ? AnyShapeStyle(Theme.accentGradient) : AnyShapeStyle(Theme.rir))
                VStack(alignment: .leading, spacing: 2) {
                    Text("Travel / limited gym").font(.subheadline.weight(.medium)).foregroundStyle(.white)
                    Text("Maintenance session — won't change your loads")
                        .font(.caption2).foregroundStyle(Theme.secondaryText)
                }
                Spacer()
            }
            .contentShape(Rectangle())
            .padding(.vertical, 8)
        }
        .buttonStyle(.plain)
    }

    private func dayDetail(_ day: WorkoutService.DaySchedule) -> String {
        if day.dayIndex == plan.recommendedDayIndex && !day.resolvedThisWeek { return "Recommended" }
        if let last = day.lastCompleted { return "Last: \(Self.relativeDay(last))" }
        return "Not yet trained"
    }

    /// Calendar-day-accurate "today / yesterday / N days ago" relative to the real current date.
    /// `.relative(.named)` measures elapsed time, so a session done this morning could round to
    /// "yesterday" or show "5 hours ago" — this compares whole days so it always reads "today".
    static func relativeDay(_ date: Date) -> String {
        let cal = Calendar.current
        let days = cal.dateComponents([.day], from: cal.startOfDay(for: date), to: cal.startOfDay(for: .now)).day ?? 0
        switch days {
        case ..<0: return date.formatted(date: .abbreviated, time: .omitted)   // future (shouldn't happen)
        case 0:    return "today"
        case 1:    return "yesterday"
        case 2...6: return "\(days) days ago"
        default:   return date.formatted(date: .abbreviated, time: .omitted)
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
    let displayUnits: Units
    let isActive: Bool
    let onSwap: () -> Void
    let onSetCompleted: (Bool) -> Void
    let onSetUncompleted: () -> Void
    /// Fired when the set just completed is immediately followed by a no-rest continuation set
    /// (a weight-strip drop, myo-reps or rest-pause) — passes a short label for the cue.
    var onContinuationNext: (String) -> Void = { _ in }

    private var displayName: String {
        logs.first(where: { !$0.isWarmup })?.exerciseName ?? prescription.exerciseName
    }

    /// If the working set right after `log` is a no-rest continuation the lifter should move
    /// straight into, return its short label; otherwise nil.
    private func continuationAfter(_ log: SetLog) -> String? {
        let working = logs.filter { !$0.isWarmup }.sorted { $0.setIndex < $1.setIndex }
        guard let i = working.firstIndex(where: { $0.id == log.id }), i + 1 < working.count else { return nil }
        let next = working[i + 1]
        guard !next.completed else { return nil }
        switch next.specialSet {
        case .myoReps: return "myo-reps"
        case .restPause: return "rest-pause"
        case .dropSet where !next.countsForProgression: return "drop set"
        default: return nil
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(displayName).font(.serif(24, .regular)).foregroundStyle(.white)
                    Text("\(prescription.sets)×\(Format.reps(min: prescription.repMin, max: prescription.repMax))\(prescription.unilateral ? "/side" : "") · \(prescription.specialSet.display) · \(prescription.restSeconds)s rest")
                        .font(.caption).foregroundStyle(Theme.secondaryText)
                    if prescription.unitCount > 1 {
                        Text("Dumbbells · weight per hand")
                            .font(.caption2).foregroundStyle(Theme.accent)
                    }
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
                    SetRow(log: log, units: units, displayUnits: displayUnits,
                           loadIncrement: prescription.loadIncrement, isActive: isActive,
                           onCompletedWorkingSet: { startsRest in
                               onSetCompleted(startsRest)
                               if let cue = continuationAfter(log) { onContinuationNext(cue) }
                           },
                           onUncompleted: onSetUncompleted,
                           onLoadEdited: { propagateLoad(from: log) },
                           onRepsEdited: { propagateReps(from: log) })
                }
            }
            .padding(14)
            .werkCard()
            .opacity(isActive ? 1 : 0.55)
        }
    }

    // Editing a working set fills the change down to the not-yet-completed sets below it and
    // re-derives the drop ladder — logic lives in WorkoutService so it's unit-tested.
    private func propagateLoad(from edited: SetLog) {
        WorkoutService.cascadeLoad(in: logs, from: edited, increment: prescription.loadIncrement)
    }
    private func propagateReps(from edited: SetLog) {
        WorkoutService.cascadeReps(in: logs, from: edited)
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
            RIRHeaderLabel().frame(width: rirW, alignment: .center)
        }
        .font(.caption2).tracking(1.5).foregroundStyle(Theme.secondaryText)
        .padding(.bottom, 8)
    }
}

/// "RIR" column header. Tinted (not grey like the others) to hint it's tappable; tapping shows a
/// short popover explaining reps-in-reserve.
private struct RIRHeaderLabel: View {
    @State private var showInfo = false
    var body: some View {
        Button { showInfo = true } label: {
            Text("RIR").foregroundStyle(Theme.accent)   // subtle tint = "tap me"
        }
        .buttonStyle(.plain)
        .popover(isPresented: $showInfo) {
            Text("RIR — reps in reserve: how many more reps you could have done before failure. Lower is harder; 0 means all-out.")
                .font(.footnote)
                .foregroundStyle(.primary)
                .multilineTextAlignment(.leading)
                .frame(width: 240, alignment: .leading)        // constrain width first…
                .fixedSize(horizontal: false, vertical: true)  // …then let it grow to fit every line
                .padding()
                .presentationCompactAdaptation(.popover)
        }
    }
}

private struct SetRow: View {
    @Bindable var log: SetLog
    let units: Units
    let displayUnits: Units
    let loadIncrement: Double
    let isActive: Bool
    let onCompletedWorkingSet: (Bool) -> Void
    let onUncompleted: () -> Void
    var onLoadEdited: () -> Void = {}
    var onRepsEdited: () -> Void = {}

    private var conv: UnitConvert { UnitConvert(stored: units, display: displayUnits) }

    /// The editable weight, shown in the display unit (plate-rounded) but stored in the programme's
    /// own unit — so logging in lb while travelling never rewrites the underlying kg data.
    private var loadField: Binding<Double> {
        Binding(get: { conv.displayLoad(log.actualLoad, increment: loadIncrement) },
                set: { log.actualLoad = conv.storeLoad($0, increment: loadIncrement) })
    }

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
            VStack(spacing: 1) {
                HStack(spacing: 4) {
                    if log.prescribedLoad > 0 {
                        if let sign = loadSign {
                            Text(sign).font(.title3.weight(.medium)).foregroundStyle(Theme.secondaryText)
                        }
                        TextField("", value: loadField, format: .number)
                            .keyboardType(.decimalPad).multilineTextAlignment(.trailing)
                            .font(.title3.weight(.medium)).foregroundStyle(.white).frame(width: 52)
                        Text(log.unitCount > 1 ? "ea" : displayUnits.display.lowercased())
                            .font(.caption).foregroundStyle(Theme.secondaryText)
                    } else {
                        Text("BW").font(.subheadline).foregroundStyle(Theme.secondaryText)
                    }
                }
                if log.unitCount > 1 && log.actualLoad > 0 {
                    Text("\(Format.load(log.actualLoad * Double(log.unitCount), units: units, display: displayUnits, increment: loadIncrement)) total")
                        .font(.caption2).foregroundStyle(Theme.secondaryText)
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
        .onChange(of: log.actualLoad) { _, _ in onLoadEdited() }
        .onChange(of: log.actualReps) { _, _ in onRepsEdited() }
    }

    private func toggle() {
        guard isActive else { return }   // can't log sets until the workout is started
        log.completed.toggle()
        guard !log.isWarmup else { return }
        if log.completed { onCompletedWorkingSet(startsRest) } else { onUncompleted() }   // untick stops the rest timer
    }

    /// Drop / myo-rep / rest-pause sets are high-density techniques performed with little or no
    /// rest, so completing them shouldn't start the full between-sets rest timer.
    private var startsRest: Bool {
        switch log.specialSet {
        case .dropSet, .myoReps, .restPause: return false
        case .none, .topSetBackoff, .backoff, .amrapFinisher: return true
        }
    }

    /// Prefix shown before the editable weight for weighted/assisted bodyweight movements
    /// ("+" added on top of bodyweight, "−" assistance removed); nil for plain total loads.
    private var loadSign: String? {
        switch log.loadMode {
        case .added: return "+"
        case .assisted: return "−"
        case .total, .bodyweight: return nil
        }
    }

    private var label: String {
        if log.isWarmup { return "W\(log.setIndex + 1)" }
        switch log.specialSet {
        case .topSetBackoff: return "Top"
        case .backoff: return "Back"
        // The top of a drop cluster is performed at full working load — it's really the last
        // working set (you strip weight off it), so label it "Set". Only the reduced-load rows
        // below it (countsForProgression == false) are true drops.
        case .dropSet: return log.countsForProgression ? "Set" : "Drop"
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

/// Bottom banner that appears instead of the rest timer when the next set is a no-rest continuation
/// (drop / myo-reps / rest-pause) — a loud visual reminder to keep going rather than wait for a timer.
private struct ContinuationCueBar: View {
    let label: String          // "drop set" / "myo-reps" / "rest-pause"
    let onDismiss: () -> Void

    private var headline: String {
        switch label {
        case "drop set":   return "Drop set next — strip weight & go!"
        case "myo-reps":   return "Myo-reps next — short breaths, keep going!"
        case "rest-pause": return "Rest-pause next — brief pause, then go!"
        default:           return "Keep going — no rest!"
        }
    }

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "arrow.down.circle.fill")
                .font(.title2).foregroundStyle(.orange)
                .symbolEffect(.bounce, options: .repeat(2))
            VStack(alignment: .leading, spacing: 1) {
                Text("NO REST").font(.caption2.bold()).tracking(1.5).foregroundStyle(.orange)
                Text(headline).font(.subheadline.weight(.semibold)).foregroundStyle(.white)
            }
            Spacer()
            Button { onDismiss() } label: {
                Image(systemName: "xmark.circle.fill").font(.title3).foregroundStyle(Theme.secondaryText)
            }
            .buttonStyle(.plain)
        }
        .padding(14)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 16))
        .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(.orange.opacity(0.6), lineWidth: 1.5))
        .padding(.horizontal, 16)
        .padding(.bottom, 6)
        .transition(.move(edge: .bottom).combined(with: .opacity))
    }
}

// MARK: - Completion summary

/// Post-workout recap: what you logged, and what each lift will do next time.
private struct SessionSummaryView: View {
    let summary: WorkoutService.SessionSummary
    @AppStorage(displayUnitsDefaultsKey) private var displayOverrideRaw = DisplayUnitsPreference.follow.rawValue
    @Environment(\.dismiss) private var dismiss

    private var displayUnits: Units { resolvedDisplayUnits(summary.units, override: displayOverrideRaw) }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    HStack(spacing: 18) {
                        stat("\(summary.setsCompleted)/\(summary.totalSets)", "sets")
                        stat(Format.duration(summary.durationSeconds), "time")
                        stat(volumeText, displayUnits.display.lowercased())
                    }
                    .padding(.top, 6)

                    VStack(alignment: .leading, spacing: 12) {
                        Text("Per exercise").font(.caption).tracking(1.5).foregroundStyle(Theme.secondaryText)
                        ForEach(summary.lifts) { lift in
                            VStack(alignment: .leading, spacing: 4) {
                                Text(lift.name).font(.subheadline.weight(.medium)).foregroundStyle(.white)
                                HStack(spacing: 8) {
                                    // What you actually logged this session.
                                    Text("You: \(lift.bestReps > 0 ? "\(Format.load(lift.bestLoad, units: summary.units, display: displayUnits, mode: lift.loadMode)) × \(lift.bestReps)" : "—")")
                                        .font(.caption.monospaced()).foregroundStyle(.white)
                                    Spacer(minLength: 8)
                                    // What's programmed for next time (green if it went up).
                                    if lift.progressed {
                                        Image(systemName: "arrow.up.right").font(.caption2).foregroundStyle(Theme.accent)
                                    }
                                    Text("Next: \(Format.load(lift.nextLoad, units: summary.units, display: displayUnits, mode: lift.loadMode)) × \(lift.nextRepTarget)")
                                        .font(.caption.monospaced())
                                        .foregroundStyle(lift.progressed ? AnyShapeStyle(Theme.accentGradient) : AnyShapeStyle(Theme.secondaryText))
                                }
                            }
                            Rectangle().fill(Theme.cardStroke).frame(height: 1)
                        }
                        Text("“You” is your best set this session. “Next” is the target we've set for next time — green means it went up.")
                            .font(.caption2).foregroundStyle(Theme.secondaryText)
                    }
                    .padding(16)
                    .werkCard()
                }
                .padding(.horizontal, 20)
                .padding(.bottom, 30)
            }
            .background(Theme.background)
            .navigationTitle("\(summary.dayName) · Week \(summary.week)")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) { Button("Done") { dismiss() }.bold() }
            }
        }
        .preferredColorScheme(.dark)
    }

    private var volumeText: String {
        let v = UnitConvert(stored: summary.units, display: displayUnits).toDisplay(summary.totalVolume)
        return v >= 1000 ? String(format: "%.1fk", v / 1000) : String(format: "%.0f", v)
    }

    private func stat(_ value: String, _ label: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(value).font(.title2.weight(.semibold).monospacedDigit()).foregroundStyle(.white)
            Text(label).font(.caption).foregroundStyle(Theme.secondaryText)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
