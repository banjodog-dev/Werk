import SwiftUI
import SwiftData
import AVFoundation
import Charts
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
    @State private var completion: CompletionResult?
    @State private var weekCarryover: WorkoutService.WeekCarryover?
    @State private var showWeekCarryover = false
    @AppStorage("werk.week-carryover-dismissed") private var dismissedWeekCarryoverID = ""

    private var plan: WorkoutService.WeekPlan? { WorkoutService.weekPlan(for: programme, context: context) }

    /// Assemble the post-session review seed. Built on EVERY completed session now (not just when
    /// notes exist), so the recap always closes with a short "bookend" assessing progress + quality.
    /// Everything crossing to the async reflector is a Sendable string; the apply closure runs on
    /// @MainActor with the live environment. The deterministic bookend is rendered here from the
    /// summary so History always shows something — even with no API key, or if the AI call fails.
    private func makeReflectionContext(for session: WorkoutSession,
                                       summary: WorkoutService.SessionSummary) -> ReflectionContext {
        let displayUnits = resolvedDisplayUnits(programme.units, override: displayOverrideRaw)
        let grounding = CoachContext.describe(programme: programme, profile: profiles.first, currentSession: session)
            + "\n\n" + CoachContext.liveState(session, units: programme.units)
        let exclude = Set(session.sortedLogs.map(\.exerciseID))
        let menu = CoachContext.swapMenu(input: trainingInput, exclude: exclude)
        var names: [Int: String] = [:]
        for order in Set(session.sortedLogs.map(\.order)) {
            names[order] = session.sortedLogs.first { $0.order == order && !$0.isWarmup }?.exerciseName
        }
        let dayIndex = session.dayIndex
        // The week `complete()` has just staged into every prescription's `sets` — the same
        // expression it uses. A coach edit here must not overwrite a halved deload count.
        let nextIsDeload = Periodization.position(week: session.week + 1,
                                                  accumulationWeeks: programme.accumulationWeeks).isDeload
        return ReflectionContext(grounding: grounding, swapMenu: menu, namesByOrder: names,
                                 units: programme.units,
                                 // Grounding matches CoachContext.liveState above (stored units) so the
                                 // AI prompt is single-unit; the user-facing bookend uses display units.
                                 sessionResult: SessionBookend.grounding(summary, display: programme.units),
                                 deterministicBookend: SessionBookend.deterministic(summary, display: displayUnits),
                                 apply: { action in
            CoachActionDispatch.applyProgramme(action, dayIndex: dayIndex, programme: programme,
                                               profile: profiles.first, input: trainingInput,
                                               nextIsDeload: nextIsDeload, context: context)
        }, onReflection: { text in
            // Capture the finished session (not self.session, which is cleared on completion) and
            // persist the review so the expanded history row can show it later. The session is owned
            // by the ModelContext, so a strong capture just keeps it reachable — no retain cycle.
            session.coachReview = text
            try? context.save()
        })
    }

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
                                RestActivityController.end()   // discarding the session ends its Live Activity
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
                            RestActivityController.end()   // workout over — tear down the Live Activity
                            let result = WorkoutService.complete(finished, programme: programme, context: context)
                            Task { await HealthKitManager.shared.save(session: finished) }
                            // Build the review seed BEFORE clearing the session (complete() keeps the
                            // logs, so notes stay readable here). Needs the summary for the progress
                            // bookend, so it's built only when there's a result to show.
                            let reflection = result.map { makeReflectionContext(for: finished, summary: $0) }
                            self.session = nil
                            self.selectedDayIndex = nil       // snap back to the new recommendation
                            if let result { completion = CompletionResult(summary: result, reflection: reflection) }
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
            Button("Skip workout", role: .destructive) {
                resolve { WorkoutService.skip($0, programme: programme, context: context) }
            }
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
        .confirmationDialog(weekCarryover.map { "Week \($0.week) is still open" } ?? "Training week still open",
                            isPresented: $showWeekCarryover, titleVisibility: .visible) {
            if let carryover = weekCarryover {
                Button(carryover.isDeload
                       ? "Finish deload and start Week \(carryover.nextWeek)"
                       : "Skip remaining and start Week \(carryover.nextWeek)",
                       role: .destructive) {
                    finishCarriedWeek(carryover)
                }
                Button("Continue Week \(carryover.week)", role: .cancel) {
                    dismissWeekCarryover(carryover)
                }
            }
        } message: {
            if let carryover = weekCarryover {
                let count = carryover.remainingDayIndices.count
                let names = carryover.remainingNames.joined(separator: ", ")
                Text(carryover.isDeload
                     ? "A new Monday has arrived with \(count) deload \(count == 1 ? "workout" : "workouts") left (\(names)). The time off has already provided recovery, so you can continue them or close the deload explicitly."
                     : "A new Monday has arrived with \(count) Week \(carryover.week) \(count == 1 ? "workout" : "workouts") left (\(names)). Continue the training week, or explicitly skip the remainder—nothing will be skipped automatically.")
            }
        }
        .sheet(item: $completion) {
            SessionSummaryView(summary: $0.summary, reflection: $0.reflection, programme: programme)
        }
        .task(id: reloadToken) { resolveSession() }
    }

    private func resolve(_ action: (WorkoutSession) -> Void) {
        if let s = session {
            action(s)
            RestActivityController.end()   // skip/cancel ends the workout — clear its Live Activity (no-op if none)
            session = nil; selectedDayIndex = nil; reloadToken += 1
        }
    }

    private func resolveSession() {
        guard let plan else { session = nil; return }
        let dayIndex = selectedDayIndex ?? plan.recommendedDayIndex
        session = WorkoutService.session(for: programme, week: plan.week, dayIndex: dayIndex, context: context)
        refreshWeekCarryover(for: plan)
    }

    private func refreshWeekCarryover(for plan: WorkoutService.WeekPlan) {
        guard session?.startedAt == nil,
              let carryover = WorkoutService.calendarCarryover(
                for: programme, plan: plan, context: context),
              carryover.id != dismissedWeekCarryoverID else {
            weekCarryover = nil
            showWeekCarryover = false
            return
        }
        weekCarryover = carryover
        showWeekCarryover = true
    }

    private func dismissWeekCarryover(_ carryover: WorkoutService.WeekCarryover) {
        dismissedWeekCarryoverID = carryover.id
        showWeekCarryover = false
        weekCarryover = nil
    }

    private func finishCarriedWeek(_ carryover: WorkoutService.WeekCarryover) {
        dismissedWeekCarryoverID = carryover.id
        RestActivityController.end()
        _ = WorkoutService.skipRemainingWeek(programme: programme, week: carryover.week, context: context)
        session = nil
        selectedDayIndex = nil
        showWeekCarryover = false
        weekCarryover = nil
        reloadToken += 1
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
    @State private var timer = RestTimer()
    @State private var swapTarget: ExercisePrescription?
    @State private var showAddExercise = false
    @State private var showCompleteConfirm = false
    @State private var showTravel = false
    @State private var keyboardUp = false
    @State private var daysExpanded = false
    @State private var showCoach = false
    @State private var continuationCue: String?      // "drop set" / "myo-reps" / "rest-pause" cue to show now
    /// Per-exercise "last time" sets + best-ever e1RM, loaded ONCE per session (see `.task` below)
    /// and handed to each card — never fetched inside card/row bodies, which would wreck scrolling.
    @State private var history: [String: WorkoutService.ExerciseHistory] = [:]
    // Pre-start AI "what's on deck" line, owned by the parent so it fetches once per session AFTER
    // history loads (so the grounding can cite last loads / PRs) and survives tab-switch task restarts.
    @State private var onDeckLine: String?
    @State private var onDeckLoading = false
    @State private var onDeckFetchedFor: PersistentIdentifier?

    /// What the lifter moves to after this rest, formatted for the lock-screen Live Activity
    /// ("82.5 kg × 8", prefixed with the exercise name when the rest crosses into a new movement).
    /// Called at rest-start, when the just-ticked set is already marked complete — so the first
    /// not-yet-completed working set in session order IS the next one up. Warm-ups are skipped:
    /// the working target is the number worth previewing. Nil (nothing left) shows no preview.
    private func nextSetPreview(afterExercise current: String) -> String? {
        guard let next = session.sortedLogs.first(where: { !$0.isWarmup && !$0.completed }) else { return nil }
        let reps = next.actualReps > 0 ? next.actualReps : next.prescribedReps
        let load = next.prescribedLoad > 0
            ? Format.load(next.actualLoad, units: programme.units, display: displayUnits,
                          increment: prescriptionsByOrder[next.order]?.loadIncrement ?? 0, mode: next.loadMode)
            : String(localized: "BW")
        let core = next.metric == .duration ? "\(load) · \(Format.hold(reps))" : "\(load) × \(reps)"
        return next.exerciseName == current ? core : "\(next.exerciseName) · \(core)"
    }

    /// The workout Live Activity's "working" card — the exercise and set position the lifter is on
    /// now. Same source of truth as `nextSetPreview`: the first not-completed working set in session
    /// order. Empty when every working set is done (wrapping up). Equatable so a `.onChange` only
    /// pushes an ActivityKit update when the exercise/position actually moves, not on every re-render.
    private struct WorkoutCard: Equatable { var exercise: String; var setLabel: String? }
    private var workoutCard: WorkoutCard {
        guard let next = session.sortedLogs.first(where: { !$0.isWarmup && !$0.completed }) else {
            return WorkoutCard(exercise: "", setLabel: nil)
        }
        // Count only NUMBERED working sets. Reduced drop-set / rest-pause continuation bursts carry
        // countsForProgression == false and the app labels them Drop / R-P (not "Set"), so counting
        // them would inflate M and number the bursts; travel sets don't progress but ARE the working
        // sets. (Matches the `countsForProgression || isTravel` counting used across WorkoutService.)
        let working = session.workingSets(forOrder: next.order).filter { $0.countsForProgression || session.isTravel }
        guard !working.isEmpty else { return WorkoutCard(exercise: next.exerciseName, setLabel: nil) }
        let position = working.firstIndex { $0 === next }.map { $0 + 1 } ?? working.count
        return WorkoutCard(exercise: next.exerciseName,
                           setLabel: "Set \(min(position, working.count)) of \(working.count)")
    }

    /// Ensure the workout Live Activity exists — idempotent, so it doubles as the reconcile that
    /// re-adopts the card after a relaunch/foreground (or recreates one a force-quit orphan sweep
    /// removed). No-op until the workout is actually started.
    private func syncWorkoutActivity() {
        guard let started = session.startedAt else { return }
        let card = workoutCard
        RestActivityController.startIfNeeded(exercise: card.exercise, setLabel: card.setLabel,
                                             startedAt: started, dayName: session.dayName)
    }

    /// Refresh just the working-card fields as the lifter advances through sets (rest overlay preserved).
    private func updateWorkoutActivity() {
        let card = workoutCard
        RestActivityController.updateWorking(exercise: card.exercise, setLabel: card.setLabel)
    }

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

    /// Athlete bodyweight in the programme's stored unit (matches the loads/e1RM math).
    private var previewBodyweight: Double { profiles.first?.bodyweight ?? 80 }

    /// The exercise actually performed in a slot — a this-session swap rewrites the logs but leaves the
    /// prescription on the old movement, so history/target keys must follow the log (as the live path does).
    private func performedExerciseID(order: Int) -> String {
        session.sortedLogs.first { $0.order == order && !$0.isWarmup }?.exerciseID
            ?? prescriptionsByOrder[order]?.exerciseID ?? ""
    }

    /// Rules-based pre-workout preview: block phase, what's moving up, a PR in reach, and the session's
    /// shape (sets / volume / time / muscles). Computed from data already in memory; pre-start only.
    private var preview: SessionPreview {
        let ps = orders.compactMap { prescriptionsByOrder[$0] }.filter { !$0.oneOff }
        let bw = previewBodyweight
        var movingUp: [String] = []
        var totalSets = 0
        var volume = 0.0
        var muscles: [Muscle] = []
        var bestPR: (name: String, text: String, gap: Double)?
        for p in ps {
            totalSets += p.sets
            // Effective load uses the COMBINED implement load (per-hand × unitCount), matching
            // SetLog.effectiveLoad / e1RM — otherwise two-dumbbell lifts read half-scale, halving the
            // volume stat and pushing the PR gate permanently out of reach.
            let combined = p.currentLoad * Double(max(1, p.unitCount))
            if p.metric == .reps {
                let mid = Double(p.repMin + p.repMax) / 2
                let eff = p.loadMode.effectiveLoad(displayed: combined, bodyweight: bw, factor: p.bodyweightFactor)
                volume += Double(p.sets) * mid * eff
            }
            if !muscles.contains(p.primaryMuscle) { muscles.append(p.primaryMuscle) }
            // Keyed by the PERFORMED exercise id (a this-session swap rewrites the logs, not the
            // prescription) so the stats match the cards.
            let h = history[performedExerciseID(order: p.order)]
            let previousLoads = h?.lastSets.map(\.load) ?? []
            let lastTop = p.loadMode == .assisted ? previousLoads.min() : previousLoads.max()
            if let lastTop {
                let lastReps = h?.lastSets.map(\.reps).max() ?? 0
                let harder = WorkoutService.isHarderLoad(p.currentLoad, than: lastTop, mode: p.loadMode)
                let sameLoadMoreReps = abs(p.currentLoad - lastTop) < 0.01 && p.currentRepTarget > lastReps
                if harder || sameLoadMoreReps { movingUp.append(p.exerciseName) }   // same rule as the card arrow
            }
            if let loadBest = h?.bestLoad, p.metric == .reps,
               WorkoutService.isHarderLoad(p.currentLoad, than: loadBest, mode: p.loadMode) {
                let text = "\(Format.load(p.currentLoad, units: programme.units, display: displayUnits, increment: p.loadIncrement, mode: p.loadMode)) × \(p.currentRepTarget) · load PB"
                if bestPR == nil || bestPR!.gap < 2 { bestPR = (p.exerciseName, text, 2) }
            } else if let best = h?.bestE1RM, best > 0, p.metric == .reps {
                let eff = p.loadMode.effectiveLoad(displayed: combined, bodyweight: bw, factor: p.bodyweightFactor)
                let gap = Estimators.e1RM(load: eff, reps: p.currentRepTarget, rir: 0) / best
                if gap >= 0.98,
                   let toBeat = WorkoutService.loadToBeat(e1RM: best, reps: p.currentRepTarget, prescription: p, bodyweight: bw) {
                    let text = "\(Format.load(toBeat, units: programme.units, display: displayUnits, increment: p.loadIncrement, mode: p.loadMode)) × \(p.currentRepTarget)"
                    if bestPR == nil || gap > bestPR!.gap { bestPR = (p.exerciseName, text, gap) }
                }
            }
        }
        let rir = Format.rir(Periodization.targetRIR(at: pos))
        let phase = pos.isDeload
            ? "Deload week — lighter loads, bank some recovery"
            : "Build week \(pos.accumulationWeek ?? 1) of \(pos.accumulationWeeksInBlock) · target \(rir)"
        let volDisp = UnitConvert(stored: programme.units, display: displayUnits).toDisplay(volume)
        let volText = volDisp >= 1000 ? String(format: "%.1fk", volDisp / 1000) : String(format: "%.0f", volDisp)
        let estMin = ps.reduce(0) { $0 + $1.sets * ($1.restSeconds + 40) } / 60
        return SessionPreview(phaseLine: phase, isDeload: pos.isDeload, movingUp: movingUp,
                              prInReach: bestPR.map { "\($0.name): \($0.text)" },
                              totalSets: totalSets, volumeText: volText,
                              volumeUnit: displayUnits.display.lowercased(),
                              estMinutes: max(1, estMin), muscles: muscles.map(\.display))
    }

    /// Compact grounding for the AI "what's on deck" line — today's day, phase, and each lift's
    /// last→today. Kept small so the call is cheap.
    private var previewGrounding: String {
        let p = preview
        var lines = ["TODAY: \(session.dayName). \(p.phaseLine)."]
        for pr in orders.compactMap({ prescriptionsByOrder[$0] }).filter({ !$0.oneOff }).prefix(8) {
            let target = Format.load(pr.currentLoad, units: programme.units, display: displayUnits,
                                     increment: pr.loadIncrement, mode: pr.loadMode)
            let last = history[performedExerciseID(order: pr.order)]?.lastSets.map(\.load).max()
                .map { "last \(Format.load($0, units: programme.units, display: displayUnits, increment: pr.loadIncrement, mode: pr.loadMode))" } ?? "no history"
            lines.append("- \(pr.exerciseName): today \(target) × \(pr.currentRepTarget), \(last)")
        }
        if let pr = p.prInReach { lines.append("PR in reach — \(pr).") }
        return lines.joined(separator: "\n")
    }
    /// Working sets (warm-ups excluded) the lifter hasn't ticked — drives the "finish anyway?" warning.
    private var unfinishedWorkingSets: Int {
        session.sortedLogs.filter { !$0.isWarmup && !$0.completed }.count
    }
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
        // ScrollViewReader so tapping the rest bar can scroll the list back to the exercise being
        // rested for (each ExerciseCard carries an `.id(order)` anchor below).
        ScrollViewReader { proxy in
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

                // Pre-start: an enticing commentary + stat preview above the (tick-mark-free) cards.
                if session.startedAt == nil {
                    SessionPreviewCard(preview: preview, aiLine: onDeckLine, aiLoading: onDeckLoading)
                }

                ForEach(orders, id: \.self) { order in
                    if let p = prescriptionsByOrder[order] {
                        // History is keyed by the exercise actually being performed — after a
                        // this-session swap the logs' exerciseID differs from the prescription's.
                        let logs = session.sortedLogs.filter { $0.order == order }
                        let noteLog = logs.first(where: { !$0.isWarmup })
                        let exerciseID = noteLog?.exerciseID ?? p.exerciseID
                        // The exercise actually being performed. A this-session swap rebuilds the
                        // logs but leaves the prescription describing the OLD movement, so the rest
                        // timer / Live Activity / notification must take their name from the log,
                        // not `p.exerciseName`, or they show the pre-swap exercise.
                        let performedName = noteLog?.exerciseName ?? p.exerciseName
                        ExerciseCard(prescription: p,
                                     logs: logs,
                                     sessionNote: Binding(get: { noteLog?.note ?? "" },
                                                          set: { noteLog?.note = $0 }),
                                     history: history[exerciseID],
                                     units: programme.units,
                                     displayUnits: displayUnits,
                                     isActive: session.startedAt != nil,
                                     onSwap: { swapTarget = p },
                                     onSetCompleted: { cue in
                                         NotificationManager.requestAuthorization()
                                         // The completed row has already toggled, so this is the exact
                                         // next working card. Install it atomically with the rest
                                         // overlay; a locked phone cannot then reveal the old lift.
                                         let nextCard = workoutCard
                                         switch cue {
                                         case .full:
                                             continuationCue = nil   // a real rest replaces any cue
                                             timer.start(seconds: p.restSeconds, exerciseName: performedName,
                                                         order: order,
                                                         nextSet: nextSetPreview(afterExercise: performedName),
                                                         nextExercise: nextCard.exercise,
                                                         nextSetLabel: nextCard.setLabel)
                                         case .fixed(let seconds):
                                             // Rest-pause bursts: a short fixed rest (15s), not the full
                                             // between-sets timer and not a no-rest continuation.
                                             continuationCue = nil
                                             timer.start(seconds: seconds, exerciseName: performedName,
                                                         order: order,
                                                         nextSet: nextSetPreview(afterExercise: performedName),
                                                         nextExercise: nextCard.exercise,
                                                         nextSetLabel: nextCard.setLabel)
                                         case .none:
                                             // Drop / myo sets continue with no rest.
                                             timer.skip()
                                         }
                                     },
                                     onSetUncompleted: { timer.skip() },
                                     onContinuationNext: { cue in showContinuationCue(cue) },
                                     onConvertTechnique: { tech in
                                         WorkoutService.convertTechnique(order: order, to: tech, in: session,
                                                                         programme: programme, context: context)
                                     },
                                     canConvertTechnique: !pos.isDeload
                                         && WorkoutService.canConvertTechnique(order: order, in: session),
                                     onSetCountChange: { count in
                                         _ = WorkoutService.setSetCount(order: order, to: count, in: session,
                                                                        programme: programme, context: context)
                                     },
                                     workingSetCount: WorkoutService.workingSetCount(forOrder: order, in: session),
                                     minimumSetCount: WorkoutService.minimumSetCount(forOrder: order, in: session))
                        .id(order)   // scroll anchor for tap-the-rest-bar-to-return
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
        .confirmationDialog(unfinishedWorkingSets > 0 ? "Finish with unfinished sets?" : "Complete this workout?",
                            isPresented: $showCompleteConfirm, titleVisibility: .visible) {
            Button(unfinishedWorkingSets > 0 ? "Complete anyway" : "Complete workout",
                   role: unfinishedWorkingSets > 0 ? .destructive : nil) {
                timer.skip()   // finishing the workout ends any rest still running (no chime, clears the Live Activity)
                onComplete()
            }
            Button("Keep going", role: .cancel) {}
        } message: {
            if unfinishedWorkingSets > 0 {
                Text("You've still got \(unfinishedWorkingSets) unticked \(unfinishedWorkingSets == 1 ? "set" : "sets"). They won't be logged or count toward progression. Complete the workout anyway?")
            } else {
                Text("Your logged sets are saved and your lifts progress to next time.")
            }
        }
        .safeAreaInset(edge: .bottom) {
            // The rest timer / continuation cue only appear on set completion, which already dismisses
            // the keyboard (toggle() resigns the first responder). Both used to be gated on !keyboardUp,
            // but a dropped or late keyboardWillHide could leave `keyboardUp` stuck true, hiding a cue
            // while the timer was genuinely running — the confirmed report was "the in-app rest bar
            // didn't appear, but the completion notification still fired". So neither depends on the
            // keyboard flag now; each only shows in response to a set the user just ticked.
            if timer.isActive {
                RestTimerBar(timer: timer) {
                    // Tap the bar to jump the list back to the exercise you're resting for. An
                    // ANIMATED scrollTo is ignored while the list is still decelerating from a flick;
                    // an un-animated one interrupts the momentum and lands immediately. Fire it now to
                    // stop the glide, then animate on the next runloop so an at-rest tap still eases.
                    guard let order = timer.exerciseOrder else { return }
                    proxy.scrollTo(order, anchor: .top)
                    DispatchQueue.main.async {
                        withAnimation(.easeInOut(duration: 0.3)) { proxy.scrollTo(order, anchor: .top) }
                    }
                }
            } else if let cue = continuationCue {
                ContinuationCueBar(label: cue) { continuationCue = nil }
                    .task(id: cue) {
                        // Auto-dismiss after a few seconds so it doesn't linger into the next set.
                        try? await Task.sleep(for: .seconds(6))
                        if continuationCue == cue { continuationCue = nil }
                    }
            }
        }
        #if canImport(UIKit)
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillShowNotification)) { _ in keyboardUp = true }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillHideNotification)) { _ in keyboardUp = false }
        #endif
        // Re-sync the timer when returning to the app — the user may have hit ±15s/Skip on the lock
        // screen — and reconcile the workout Live Activity (recreate it if a force-quit orphan was swept).
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { timer.resync(); syncWorkoutActivity() }
        }
        // Start the workout-scoped Live Activity the moment the workout begins…
        .onChange(of: session.startedAt) { _, started in
            if started != nil { syncWorkoutActivity() }
        }
        // …and keep its working card (current exercise / "Set N of M") in step as sets are ticked.
        .onChange(of: workoutCard) { _, _ in
            if session.startedAt != nil { updateWorkoutActivity() }
        }
        // One history fetch per session. Keyed to the session's identity so switching day, spinning
        // up a travel session, or completing (which loads the next session) all refresh it — while
        // set-ticking and scrolling never re-fetch. Only completed sessions feed it, so it can't go
        // stale mid-workout.
        .task(id: session.persistentModelID) {
            syncWorkoutActivity()   // re-adopt the workout Live Activity if we relaunched mid-session
            let historyReader = ExerciseHistoryReader(modelContainer: context.container)
            history = await historyReader.read(programmeID: programme.uuid)
            // History arrives asynchronously. Re-stamp now so a badge cached by an older formula is
            // repaired on reopen, even before the athlete ticks or edits another set.
            WorkoutService.restampPersonalRecords(in: session, histories: history)
            // Pre-start "what's on deck" hype line. Generated ONCE for the upcoming session and cached
            // on the session (session.onDeckPreview), so reopening the app re-presents the saved line
            // instead of paying for a fresh Sonnet call each launch. The in-lifetime fetchedFor guard
            // still stops a tab switch from re-issuing while the first call is in flight.
            if session.startedAt == nil {
                if !session.onDeckPreview.isEmpty {
                    onDeckLine = session.onDeckPreview                 // saved on an earlier open — reuse verbatim
                } else if onDeckFetchedFor != session.persistentModelID {
                    onDeckFetchedFor = session.persistentModelID
                    onDeckLoading = true
                    let line = await SessionPreviewCoach.onDeck(grounding: previewGrounding)
                    onDeckLoading = false
                    onDeckLine = line
                    if let line { session.onDeckPreview = line; try? context.save() }   // persist for future opens
                }
            }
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
        .sheet(isPresented: $showTravel) {
            TravelSetupView(dayName: session.dayName,
                            defaultEquipment: equipment,
                            defaultMinutes: trainingInput.sessionMinutes,
                            onGenerate: onTravel)
        }
        .overlay(alignment: .bottomTrailing) { coachButton }
        .sheet(isPresented: $showCoach) {
            CoachChatView(programme: programme, profile: profiles.first, session: session,
                          input: trainingInput) { action in
                CoachActionDispatch.applyLive(action, session: session, programme: programme,
                                              profile: profiles.first, input: trainingInput, context: context)
            }
        }
        }   // ScrollViewReader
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
    /// Per-exercise "how did it go" note for this session (bound to the slot's canonical row).
    let sessionNote: Binding<String>
    /// Past performance for this exercise (nil when it's never been done) — pre-fetched once by
    /// SessionScroll, so rendering the card touches no storage.
    let history: WorkoutService.ExerciseHistory?
    let units: Units
    let displayUnits: Units
    let isActive: Bool
    let onSwap: () -> Void
    let onSetCompleted: (RestCue) -> Void
    let onSetUncompleted: () -> Void
    /// Fired when the set just completed is immediately followed by a no-rest continuation set
    /// (a weight-strip drop or myo-reps) — passes a short label for the cue.
    var onContinuationNext: (String) -> Void = { _ in }
    /// Change this exercise's intensity technique (straight / drop set / rest-pause) — per-exercise,
    /// applied to the prescription and today's not-yet-worked rows.
    var onConvertTechnique: (SpecialSet) -> Void = { _ in }
    /// Remains true while at least one full working set is unperformed. Completed full sets survive
    /// a conversion; completed drop/R-P continuation work locks it.
    var canConvertTechnique: Bool = true
    /// Add or remove working sets on this exercise, for today only.
    var onSetCountChange: (Int) -> Void = { _ in }
    /// This slot's current working-set count, and the floor it can't go below (already-logged sets).
    var workingSetCount: Int = 0
    var minimumSetCount: Int = 1

    @State private var showNotes = false
    @State private var showHowTo = false
    @State private var showHistory = false

    private var displayName: String {
        logs.first(where: { !$0.isWarmup })?.exerciseName ?? prescription.exerciseName
    }

    /// The exercise actually being performed (its id survives a this-session swap, where the logs'
    /// exerciseID differs from the still-original prescription) — the key the history sheet queries by,
    /// matching the "Last:" caption and the pre-fetched history map.
    private var performedExerciseID: String {
        logs.first(where: { !$0.isWarmup })?.exerciseID ?? prescription.exerciseID
    }

    /// The reusable template may contain a drop set/AMRAP while this concrete session deliberately
    /// suppresses it (notably on deloads). The card must describe the rows the athlete will perform,
    /// not advertise an intensity technique that is absent today.
    private var displayedSpecialSet: SpecialSet {
        let working = logs.filter { !$0.isWarmup }
        return working.contains { $0.specialSet != .none } ? prescription.specialSet : .none
    }

    /// The prescription summary line under the exercise name — sets × reps (or a hold-time range for
    /// a timed exercise), the technique, and the rest length.
    private var schemeLine: String {
        let rest = "\(prescription.restSeconds)s rest"
        // Set-count edits alter today's rows, not the reusable template; reflect those rows here so
        // the header immediately confirms what the coach/card control actually changed.
        let sets = isActive ? max(1, workingSetCount) : prescription.sets
        if prescription.metric == .duration {
            return "\(sets) × \(Format.hold(prescription.repMin))–\(Format.hold(prescription.repMax)) hold · \(rest)"
        }
        let side = prescription.unilateral ? "/side" : ""
        // A live coach rep edit rewrites each primary row's prescribed target. Show that concrete
        // target when it differs from the programme's ordinary current target; otherwise retain the
        // useful designed range. Continuation bursts/drops keep their specialised rep counts.
        let primary = logs.filter {
            !$0.isWarmup && !(($0.specialSet == .dropSet || $0.specialSet == .restPause)
                              && !$0.countsForProgression)
        }
        let targets = Set(primary.map(\.prescribedReps))
        let reps: String
        if targets.count == 1, let target = targets.first, target != prescription.currentRepTarget {
            reps = "\(target)"
        } else {
            reps = Format.reps(min: prescription.repMin, max: prescription.repMax)
        }
        return "\(sets)×\(reps)\(side) · \(displayedSpecialSet.display) · \(rest)"
    }

    /// One-line recap of the previous performance, e.g. "Last: 80 kg × 8, 8, 8 · RIR 2 · 3 days ago".
    /// Compact grammar: a single shared load is shown once with the rep list after it; mixed loads
    /// fall back to load×reps pairs. Capped at 4 sets ("…" marks the rest). Loads run through the
    /// same `Format.load` display-unit/plate-rounding path as the rows below, so a kg programme
    /// viewed in lb reads consistently (and per-hand dumbbell numbers stay per-hand).
    private var lastLine: String? {
        guard let history, !history.lastSets.isEmpty else { return nil }
        func fmt(_ load: Double) -> String {
            Format.load(load, units: units, display: displayUnits,
                        increment: prescription.loadIncrement, mode: prescription.loadMode)
        }
        let shown = history.lastSets.prefix(4)
        let more = history.lastSets.count > shown.count ? "…" : ""
        // A timed hold reads as a list of hold times ("30s, 30s"), with any added load prefixed once.
        if prescription.metric == .duration {
            let holds = shown.map { Format.hold($0.reps) }.joined(separator: ", ") + more
            let load = history.lastSets[0].load > 0 ? "\(fmt(history.lastSets[0].load)) · " : ""
            return "Last: \(load)\(holds) · \(SessionScroll.relativeDay(history.lastDate))"
        }
        let sameLoad = Set(history.lastSets.map(\.load)).count == 1
        let sets = sameLoad
            ? "\(fmt(history.lastSets[0].load)) × " + shown.map { "\($0.reps)" }.joined(separator: ", ") + more
            : shown.map { "\(fmt($0.load))×\($0.reps)" }.joined(separator: ", ") + more
        // Drop ladders are summarised, not spelled out — "+2 drops" instead of a line-busting
        // list of every descending load.
        let drops = history.lastDrops > 0
            ? " · +\(history.lastDrops) drop\(history.lastDrops == 1 ? "" : "s")" : ""
        let rir = history.lastSets.last.map { " · \(Format.rir($0.rir))" } ?? ""
        return "Last: \(sets)\(drops)\(rir) · \(SessionScroll.relativeDay(history.lastDate))"
    }

    /// Per-exercise controls, anchored on the exercise NAME itself — the card's biggest, most
    /// natural tap target (and the same tap-the-title-with-a-chevron pattern the session card's
    /// day picker uses). No extra icon: a per-card "…" read as a small twin of the toolbar's.
    /// Glanceable context (last time, notes) stays on the card face; this menu holds the actions
    /// that CHANGE things: swap, notes editing, rest length.
    private var cardMenu: some View {
        Menu {
            // Informational, so it leads the menu — but only when a demo clip actually ships for this
            // movement (catalog lifts with imported media; never custom "type your own" exercises).
            if ExerciseMedia.hasClip(prescription.exerciseID) {
                Button { showHowTo = true } label: {
                    Label("How to perform", systemImage: "play.circle")
                }
            }
            // Informational: full past-performance + what it takes to PR.
            Button { showHistory = true } label: {
                Label("Exercise history", systemImage: "chart.xyaxis.line")
            }
            Button(action: onSwap) {
                Label("Swap exercise", systemImage: "arrow.left.arrow.right")
            }
            // One "Notes" entry holding BOTH the persistent setup reminder and the this-session
            // "how did it go" note — one clearly-titled sheet instead of two near-identical menu
            // items that users kept confusing.
            Button { showNotes = true } label: {
                Label("Notes", systemImage: "note.text")
            }
            // Add or drop sets on the day. Applies to TODAY only (the template keeps its own set
            // count) — an extra set because you feel good shouldn't silently re-prescribe the lift.
            // Works for a typed-in custom exercise exactly like any other, since it operates on the
            // session's rows rather than on catalog data.
            Menu {
                Picker("Sets", selection: setCountBinding) {
                    ForEach(setCountChoices, id: \.self) { Text("\($0) sets").tag($0) }
                }
            } label: {
                Label("Sets: \(workingSetCount)", systemImage: "square.stack.3d.up")
            }
            Menu {
                Picker("Rest between sets", selection: restBinding) {
                    ForEach(restChoices, id: \.self) { Text("\($0) s").tag($0) }
                }
            } label: {
                Label("Rest: \(prescription.restSeconds) s", systemImage: "timer")
            }
            // Per-exercise intensity technique on the final working set: straight sets, a drop set
            // (strip the load, no rest), or rest-pause (same load, short 15s bursts). Changing it
            // reshapes today's remaining sets and retunes their rests, and carries into future weeks.
            Menu {
                Picker("Technique", selection: techniqueBinding) {
                    Text(SpecialSet.none.display).tag(SpecialSet.none)
                    Text(SpecialSet.dropSet.display).tag(SpecialSet.dropSet)
                    Text(SpecialSet.restPause.display).tag(SpecialSet.restPause)
                }
            } label: {
                Label("Technique: \(displayedSpecialSet.display)", systemImage: "bolt")
            }
            // Available while at least one full set remains. Completed sets are preserved and only
            // the unfinished tail is reshaped, so deciding on rest-pause after set two is safe.
            .disabled(!canConvertTechnique)
        } label: {
            // Centre-aligned (not baseline): a caption-sized icon on a 24pt serif baseline sat
            // visually low — centring puts the chevron at the title's optical middle.
            HStack(alignment: .center, spacing: 7) {
                Text(displayName).font(.serif(24, .regular)).foregroundStyle(.white)
                    .multilineTextAlignment(.leading)
                Image(systemName: "chevron.right")
                    .font(.subheadline.weight(.semibold)).foregroundStyle(Theme.accentGradient)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .sheet(isPresented: $showNotes) {
            ExerciseNotesSheet(exerciseName: displayName, prescription: prescription, sessionNote: sessionNote)
        }
        .sheet(isPresented: $showHowTo) { ExerciseHowToSheet(exerciseID: prescription.exerciseID, name: displayName) }
        .sheet(isPresented: $showHistory) {
            ExerciseHistorySheet(exerciseID: performedExerciseID, name: displayName,
                                 prescription: prescription, units: units, displayUnits: displayUnits)
        }
    }

    /// Writes straight onto the prescription (the reusable template), so an adjusted rest carries
    /// into every future session of this lift — the timer reads `restSeconds` at each set tick.
    private var restBinding: Binding<Int> {
        Binding(get: { prescription.restSeconds }, set: { prescription.restSeconds = $0 })
    }

    /// Selecting a technique routes through `onConvertTechnique` (which rewrites both the prescription
    /// and today's rows); the getter reflects the current prescription so the Picker shows a check.
    private var techniqueBinding: Binding<SpecialSet> {
        Binding(get: { prescription.specialSet }, set: { onConvertTechnique($0) })
    }

    /// Common gym rest lengths, plus the current value when the designer picked something odd —
    /// the Picker needs the selection present or it shows nothing checked.
    private var restChoices: [Int] {
        Array(Set([45, 60, 90, 120, 150, 180, 240] + [prescription.restSeconds])).sorted()
    }

    /// Selecting a count routes through `onSetCountChange`, which adds or removes today's rows.
    private var setCountBinding: Binding<Int> {
        Binding(get: { workingSetCount }, set: { onSetCountChange($0) })
    }

    /// Offer 1–8 sets, floored at the number already logged (those rows can't be discarded) and
    /// always including the current value so the Picker has something to check.
    private var setCountChoices: [Int] {
        Array(Set(Array(max(1, minimumSetCount)...8) + [workingSetCount])).sorted()
    }

    /// Re-stamp the whole card whenever completed work changes. The best qualifying set for each
    /// record type retains its badge, and unticking an overtaking set restores the earlier badge.
    private func restampPRs() {
        for candidate in logs where !candidate.isWarmup {
            candidate.isPR = WorkoutService.isPersonalRecord(
                candidate, among: logs,
                bestHistoricalE1RM: history?.bestE1RM ?? 0,
                bestHistoricalLoad: history?.bestLoad,
                historicalRecordSets: history?.recordSets ?? [])
        }
    }

    /// If the working set right after `log` is a NO-rest continuation the lifter should move straight
    /// into, return its short label; otherwise nil. Rest-pause is deliberately absent — its bursts
    /// take a short (15s) rest, surfaced by the rest timer, not a "move straight in" cue.
    private func continuationAfter(_ log: SetLog) -> String? {
        let working = logs.filter { !$0.isWarmup }.sorted { $0.setIndex < $1.setIndex }
        guard let i = working.firstIndex(where: { $0.id == log.id }), i + 1 < working.count else { return nil }
        let next = working[i + 1]
        guard !next.completed else { return nil }
        switch next.specialSet {
        case .myoReps: return "myo-reps"
        case .dropSet where !next.countsForProgression: return "drop set"
        default: return nil
        }
    }

    /// How long to rest after completing `log`, decided by what comes NEXT: a no-rest continuation
    /// (a reduced drop or myo set) skips the timer; a rest-pause burst gets a short fixed rest; the
    /// last set of the exercise, or any normal working set, gets the full between-sets rest.
    private func restCue(after log: SetLog) -> RestCue {
        let working = logs.filter { !$0.isWarmup }.sorted { $0.setIndex < $1.setIndex }
        guard let i = working.firstIndex(where: { $0.id == log.id }), i + 1 < working.count else { return .full }
        let next = working[i + 1]
        guard !next.completed else { return .full }
        switch next.specialSet {
        case .dropSet where !next.countsForProgression: return .none      // strip weight, no rest
        case .myoReps: return .none                                       // continuous mini-sets
        case .restPause where !next.countsForProgression:
            return .fixed(WorkoutService.restPauseIntraRestSeconds)       // 15s between bursts
        default: return .full
        }
    }

    /// Today's prescribed target for the pre-start preview — load × rep-range · N sets (or a hold-time
    /// range for a timed exercise). No warm-ups, no tick marks; the "Last:" line above supplies the
    /// before, this supplies the after.
    /// The performed working set this session — reads the log (which a this-session swap rewrites), so a
    /// swapped card's preview target matches its log-derived title rather than the stale prescription.
    private var performedTarget: SetLog? { logs.first(where: { !$0.isWarmup }) }

    /// A no-rest continuation sub-set (reduced drop / rest-pause burst / myo set) — grouped flush with
    /// its working set: no divider above it, and it keeps its Drop/R-P/Myo label rather than "Set".
    private func isClusterSub(_ log: SetLog) -> Bool {
        !log.isWarmup && !log.countsForProgression
            && (log.specialSet == .dropSet || log.specialSet == .restPause || log.specialSet == .myoReps)
    }

    private var targetText: String {
        let load0 = performedTarget?.actualLoad ?? prescription.currentLoad
        let mode = performedTarget?.loadMode ?? prescription.loadMode
        let metric = performedTarget?.metric ?? prescription.metric
        let load = Format.load(load0, units: units, display: displayUnits,
                               increment: prescription.loadIncrement, mode: mode)
        if metric == .duration {
            let range = "\(Format.hold(prescription.repMin))–\(Format.hold(prescription.repMax))"
            let l = load0 > 0 && mode != .bodyweight ? "\(load) · " : ""
            return "\(l)\(range) hold · \(prescription.sets) sets"
        }
        let reps = prescription.repMin == prescription.repMax
            ? "\(prescription.repMin)" : "\(prescription.repMin)–\(prescription.repMax)"
        let loadStr = mode == .bodyweight ? "BW" : load
        return "\(loadStr) × \(reps) · \(prescription.sets) sets"
    }

    /// Whether today asks for more than last time (harder, or same load for more reps) — drives the
    /// green "moving up" arrow on the preview.
    private var targetProgressed: Bool {
        let target = performedTarget?.actualLoad ?? prescription.currentLoad
        guard let history else { return false }
        let pastLoads = history.lastSets.map(\.load)
        let lastTop = prescription.loadMode == .assisted ? pastLoads.min() : pastLoads.max()
        guard let lastTop else { return false }
        if WorkoutService.isHarderLoad(target, than: lastTop, mode: prescription.loadMode) { return true }
        if abs(target - lastTop) < 0.01, let lastReps = history.lastSets.map(\.reps).max() {
            return prescription.currentRepTarget > lastReps
        }
        return false
    }

    private var previewBody: some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 5) {
                    Text("Today").font(.caption2.bold()).tracking(1.5).foregroundStyle(Theme.secondaryText)
                    if targetProgressed {
                        Image(systemName: "arrow.up.right").font(.caption2.weight(.bold)).foregroundStyle(Theme.accent)
                    }
                }
                Text(targetText)
                    .font(.title3.weight(.semibold).monospacedDigit())
                    .foregroundStyle(targetProgressed ? AnyShapeStyle(Theme.accentGradient) : AnyShapeStyle(.white))
            }
            Spacer()
            Text(prescription.primaryMuscle.display)
                .font(.caption2).foregroundStyle(Theme.secondaryText)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .werkCard()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 3) {
                    cardMenu
                    Text(schemeLine)
                        .font(.caption).foregroundStyle(Theme.secondaryText)
                    // What they actually did last time — the #1 mid-set question, and it shows the
                    // prescribed numbers aren't arbitrary. Omitted entirely when there's no history.
                    if let lastLine {
                        Text(lastLine)
                            .font(.caption2).foregroundStyle(Theme.secondaryText)
                            .lineLimit(1)
                    }
                    if prescription.unitCount > 1 {
                        Text("Dumbbells · weight per hand")
                            .font(.caption2).foregroundStyle(Theme.accent)
                    }
                    // The lifter's own setup memo (seat height, grip…) — the whole point is seeing
                    // it at the machine, so it lives on the card, not buried in the menu.
                    if !prescription.setupNotes.isEmpty {
                        Label(prescription.setupNotes, systemImage: "wrench.and.screwdriver")
                            .font(.caption2).foregroundStyle(Theme.rir)
                            .lineLimit(2)
                    }
                    if logs.contains(where: \.excludesProgrammeProgression) {
                        Label("Temporary equipment adjustment · normal programme preserved",
                              systemImage: "suitcase.rolling")
                            .font(.caption2).foregroundStyle(Theme.rir)
                            .lineLimit(2)
                    }
                    // The session "how did it go" memo — distinct icon/colour from the blue setup
                    // note; fed to the post-workout coach review.
                    if !sessionNote.wrappedValue.isEmpty {
                        Label(sessionNote.wrappedValue, systemImage: "text.bubble")
                            .font(.caption2).foregroundStyle(Theme.secondaryText)
                            .lineLimit(2)
                    }
                }
                Spacer()
            }

            if isActive {
                // Live workout: the tickable set table.
                VStack(spacing: 0) {
                    SetColumns.header(timed: prescription.metric == .duration)
                    Keyline().padding(.bottom, 2)
                    ForEach(Array(logs.enumerated()), id: \.element.id) { index, log in
                        // No divider above a no-rest continuation (reduced drop / rest-pause burst /
                        // myo set) — it renders flush with the working set it belongs to, so a cluster
                        // reads as one grouped row rather than separate lines.
                        if index > 0 && !isClusterSub(log) { Rectangle().fill(Theme.cardStroke).frame(height: 1) }
                        SetRow(log: log, units: units, displayUnits: displayUnits,
                               loadIncrement: prescription.loadIncrement, isActive: isActive,
                               onCompletedWorkingSet: {
                                   restampPRs()   // before the row's haptic fires — PR replaces it
                                   onSetCompleted(restCue(after: log))
                                   if let cue = continuationAfter(log) { onContinuationNext(cue) }
                               },
                               onUncompleted: {
                                   restampPRs()
                                   onSetUncompleted()
                               },
                               onLoadEdited: { propagateLoad(from: log) },
                               onRepsEdited: { propagateReps(from: log) },
                               onRIREdited: { restampIfCompleted(log) })
                    }
                }
                .padding(14)
                .werkCard()
            } else {
                // Pre-start: an enticing preview of today's target — no tick marks, no fields.
                previewBody
            }
        }
    }

    // Editing a working set fills the change down to the not-yet-completed sets below it and
    // re-derives the drop ladder — logic lives in WorkoutService so it's unit-tested.
    private func propagateLoad(from edited: SetLog) {
        WorkoutService.cascadeLoad(in: logs, from: edited, increment: prescription.loadIncrement)
        restampIfCompleted(edited)
    }
    private func propagateReps(from edited: SetLog) {
        WorkoutService.cascadeReps(in: logs, from: edited)
        restampIfCompleted(edited)
    }

    /// Correcting a set's numbers AFTER ticking it records the new values (the engine reads
    /// actualLoad/actualReps at completion), so re-check whether it's now a PR — otherwise the
    /// badge would keep the stale tick-time verdict and the athlete has to untick/retick to fix it.
    private func restampIfCompleted(_ edited: SetLog) {
        guard edited.completed, !edited.isWarmup else { return }
        restampPRs()
    }
}

/// One sheet for BOTH per-exercise notes, clearly separated so they stop being confused for each
/// other. Two titled fields:
///  • "Setup reminder" — a persistent memo (seat height, grip) that shows on the card every session.
///  • "How this session went" — a one-off note for TODAY that the post-workout coach review reads.
/// Previously these were two near-identical menu items ("exercise notes" vs "how did it go?"), each
/// opening an indistinguishable single-field sheet.
private struct ExerciseNotesSheet: View {
    let exerciseName: String
    @Bindable var prescription: ExercisePrescription
    @Binding var sessionNote: String
    @Environment(\.dismiss) private var dismiss
    @FocusState private var focused: Field?
    private enum Field { case setup, session }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 24) {
                    field(title: "Setup reminder",
                          subtitle: "Saved for this exercise — machine settings, grip, anything you'd otherwise forget. Shows on the card every session.",
                          placeholder: "e.g. seat height 4, narrow grip",
                          text: $prescription.setupNotes, which: .setup, icon: "wrench.and.screwdriver")
                    field(title: "How this session went",
                          subtitle: "A note for today only — shared with your coach for the post-workout review.",
                          placeholder: "e.g. elbow twinged on the last 2 sets",
                          text: $sessionNote, which: .session, icon: "text.bubble")
                }
                .padding(20)
            }
            .background(Theme.background)
            .navigationTitle(exerciseName)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) { Button("Done") { dismiss() }.bold() }
            }
        }
        .presentationDetents([.medium, .large])
        .preferredColorScheme(.dark)
    }

    @ViewBuilder private func field(title: String, subtitle: String, placeholder: String,
                                    text: Binding<String>, which: Field, icon: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Label(title, systemImage: icon)
                .font(.subheadline.weight(.semibold)).foregroundStyle(.white)
            TextField(placeholder, text: text, axis: .vertical)
                .lineLimit(3...8)
                .focused($focused, equals: which)
                .padding(12)
                .background(Theme.card, in: RoundedRectangle(cornerRadius: 12))
                .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Theme.cardStroke))
            Text(subtitle)
                .font(.caption).foregroundStyle(Theme.secondaryText)
        }
    }
}

/// Shared column widths so the header lines up with the rows.
private enum SetColumns {
    static let setW: CGFloat = 96
    static let weightW: CGFloat = 96
    static let repsW: CGFloat = 64
    static let rirW: CGFloat = 46

    @ViewBuilder static func header(timed: Bool) -> some View {
        HStack(spacing: 8) {
            Text("SET").frame(width: setW, alignment: .leading)
            Spacer(minLength: 0)
            Text("WEIGHT").frame(width: weightW, alignment: .center)
            if timed {
                Text("HOLD").frame(width: repsW + rirW, alignment: .trailing)
            } else {
                Text("REPS").frame(width: repsW, alignment: .center)
                RIRHeaderLabel().frame(width: rirW, alignment: .center)
            }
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

/// How long to rest after a completed working set, chosen by the exercise card from the NEXT set.
enum RestCue: Equatable {
    case full            // the exercise's normal between-sets rest (prescription.restSeconds)
    case fixed(Int)      // a short fixed rest — rest-pause bursts (15s)
    case none            // no rest — a drop / myo continuation
}

private struct SetRow: View {
    @Bindable var log: SetLog
    let units: Units
    let displayUnits: Units
    let loadIncrement: Double
    let isActive: Bool
    let onCompletedWorkingSet: () -> Void
    let onUncompleted: () -> Void
    var onLoadEdited: () -> Void = {}
    var onRepsEdited: () -> Void = {}
    var onRIREdited: () -> Void = {}

    // Completion micro-animation state — all local to the row, so celebrating one set never
    // re-renders its siblings (each row already observes only its own log).
    @State private var completionPulse = 0    // bumped ONLY on tick, so untick stays silent
    @State private var iconPop = false        // brief scale-up of the checkmark
    @State private var rowFlash = false       // one-shot accent wash over the row

    // Timed-hold state (duration metric only). `holding` gates the countdown loop; `holdRemaining`
    // is the live seconds left. @State storage is shared, so the async loop mutates it safely.
    @State private var holding = false
    @State private var holdRemaining = 0

    private var conv: UnitConvert { UnitConvert(stored: units, display: displayUnits) }

    /// The editable weight, shown in the display unit (plate-rounded) but stored in the programme's
    /// own unit — so logging in lb while travelling never rewrites the underlying kg data.
    private var loadField: Binding<Double> {
        Binding(get: { conv.displayLoad(log.actualLoad, increment: loadIncrement) },
                set: { log.actualLoad = conv.storeLoad($0, increment: loadIncrement) })
    }

    /// The editable weight number. A `UITextField` bridge that selects its whole contents on focus,
    /// so tapping the weight and typing replaces it outright. Falls back to a plain SwiftUI field on
    /// any platform without UIKit.
    @ViewBuilder private var weightEntry: some View {
        #if canImport(UIKit)
        SelectAllNumberField(value: loadField).frame(width: 52)
        #else
        TextField("", value: loadField, format: .number)
            .keyboardType(.decimalPad).multilineTextAlignment(.trailing)
            .font(.title3.weight(.medium)).foregroundStyle(.white).frame(width: 52)
        #endif
    }

    private var repsField: Binding<Double> {
        Binding(get: { Double(log.actualReps) }, set: { log.actualReps = Int($0.rounded()) })
    }

    /// Editable hold-target seconds (stored in `actualReps`, which carries seconds for a timed hold).
    private var secondsField: Binding<Double> {
        Binding(get: { Double(max(0, log.actualReps)) }, set: { log.actualReps = max(1, Int($0.rounded())) })
    }

    /// The timed-hold control: an editable seconds target with a play button when idle, a live
    /// countdown with a stop button while holding, and the logged hold once complete. Reaching zero
    /// auto-logs the set and hands off to the normal rest timer (Jordan's "countdown → auto-rest").
    @ViewBuilder private var durationControl: some View {
        HStack(spacing: 8) {
            if holding {
                Text(Format.duration(holdRemaining))
                    .font(.title3.weight(.semibold).monospacedDigit()).foregroundStyle(Theme.accent)
                Button { stopHold() } label: {
                    Image(systemName: "stop.circle.fill").font(.title2)
                }
                .buttonStyle(.plain).foregroundStyle(Theme.secondaryText)
            } else if log.completed {
                Text(Format.hold(log.actualReps))
                    .font(.title3.weight(.medium).monospacedDigit()).foregroundStyle(Theme.accent)
            } else {
                HStack(spacing: 1) {
                    #if canImport(UIKit)
                    SelectAllNumberField(value: secondsField, decimal: false, alignment: .right,
                                         textColor: UIColor(Theme.accent)).frame(width: 34)
                    #else
                    TextField("", value: secondsField, format: .number)
                        .keyboardType(.numberPad).multilineTextAlignment(.trailing)
                        .font(.title3.weight(.medium)).foregroundStyle(Theme.accent).frame(width: 34)
                    #endif
                    Text("s").font(.caption).foregroundStyle(Theme.secondaryText)
                }
                Button { startHold() } label: {
                    Image(systemName: "play.circle.fill").font(.title2)
                }
                .buttonStyle(.plain)
                .foregroundStyle(isActive ? AnyShapeStyle(Theme.accentGradient) : AnyShapeStyle(Theme.secondaryText))
                .disabled(!isActive)
            }
        }
    }

    /// Start the hold countdown from the target seconds. Decrements once a second; at zero it logs the
    /// full hold and completes the set (which starts the rest). @State is shared storage, so the async
    /// loop reads/writes it live; `holding` is the cancel flag (cleared on stop / row disappear).
    private func startHold() {
        guard isActive, !holding, !log.completed else { return }
        let target = max(1, log.actualReps)
        holdRemaining = target
        holding = true
        Task { @MainActor in
            while holding && holdRemaining > 0 {
                try? await Task.sleep(for: .seconds(1))
                guard holding else { return }   // stopped / left the screen
                holdRemaining -= 1
            }
            if holding { finishHold(logSeconds: target) }   // ran to zero → full hold
        }
    }

    /// Stop a hold early, logging the elapsed seconds.
    private func stopHold() {
        guard holding else { return }
        let elapsed = max(1, log.actualReps - holdRemaining)
        finishHold(logSeconds: elapsed)
    }

    private func finishHold(logSeconds: Int) {
        holding = false
        holdRemaining = 0
        log.actualReps = logSeconds
        guard !log.completed else { return }
        #if canImport(UIKit)
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
        #endif
        log.completed = true
        onCompletedWorkingSet()   // starts the rest timer, same as a ticked set
        celebrate()
    }

    /// The editable reps number — same select-all-on-focus bridge as the weight. Solid accent (the
    /// colour pulled from the middle of `accentGradient`) rather than the gradient, since UITextField
    /// text can't take a SwiftUI gradient fill.
    @ViewBuilder private var repsEntry: some View {
        #if canImport(UIKit)
        SelectAllNumberField(value: repsField, decimal: false, alignment: .left,
                             textColor: UIColor(Theme.accent)).frame(width: 34)
        #else
        TextField("", value: $log.actualReps, format: .number)
            .keyboardType(.numberPad).multilineTextAlignment(.leading)
            .font(.title3.weight(.medium)).foregroundStyle(Theme.accentGradient).frame(width: 34)
        #endif
    }

    var body: some View {
        HStack(spacing: 8) {
            HStack(spacing: 10) {
                Button { toggle() } label: {
                    Image(systemName: log.completed ? "checkmark.circle.fill" : "circle")
                        .font(.title3).foregroundStyle(log.completed ? AnyShapeStyle(Theme.accentGradient) : AnyShapeStyle(Theme.secondaryText))
                        .symbolEffect(.bounce, value: completionPulse)
                        .scaleEffect(iconPop ? 1.25 : 1)
                }
                .buttonStyle(.plain)
                .disabled(!isActive)
                Text(label).font(.subheadline)
                    .foregroundStyle(log.isWarmup ? Theme.secondaryText : .white)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)   // "AMRAP" + PR badge overflows the fixed SET column; shrink, never wrap
                if log.isPR {
                    PRBadge().transition(.scale.combined(with: .opacity))
                }
            }
            .frame(width: SetColumns.setW, alignment: .leading)
            .animation(.spring(response: 0.35, dampingFraction: 0.6), value: log.isPR)

            Spacer(minLength: 0)

            // WEIGHT — shown for loaded sets, and for a timed hold that can take added weight (so a
            // weighted plank/carry has somewhere to enter the load); a pure-bodyweight hold shows BW.
            VStack(spacing: 1) {
                HStack(spacing: 4) {
                    if log.prescribedLoad > 0 || (log.metric == .duration && log.loadMode != .bodyweight) {
                        if let sign = loadSign {
                            Text(sign).font(.title3.weight(.medium)).foregroundStyle(Theme.secondaryText)
                        }
                        weightEntry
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

            if log.metric == .duration {
                // A timed hold: no reps/RIR — a countdown timer that logs the hold and starts rest.
                durationControl
                    .frame(width: SetColumns.repsW + SetColumns.rirW, alignment: .trailing)
            } else {

            // REPS
            HStack(spacing: 3) {
                Text("×").foregroundStyle(Theme.secondaryText)
                repsEntry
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
            }   // end reps/RIR (non-timed) branch
        }
        .padding(.vertical, 10)
        .background(Theme.accent.opacity(rowFlash ? 0.13 : 0), in: RoundedRectangle(cornerRadius: 6))
        .onChange(of: log.actualLoad) { _, _ in onLoadEdited() }
        .onChange(of: log.actualReps) { _, _ in onRepsEdited() }
        .onChange(of: log.rir) { _, _ in onRIREdited() }
        .onDisappear { holding = false }   // stop any running hold if the row leaves the screen
    }

    private func toggle() {
        guard isActive else { return }   // can't log sets until the workout is started
        if holding { stopHold(); return }   // tapping the check mid-hold logs the elapsed time
        #if canImport(UIKit)
        // Ticking a set means you're done typing its numbers — drop the number pad so it stops
        // covering the rest-timer/drop-set bar that slides in underneath. The weight/reps fields are
        // UIKit-backed (no @FocusState to clear), so resign the first responder app-wide.
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
        #endif
        log.completed.toggle()
        guard log.completed else {
            // Untick: nothing celebratory — revoke any PR stamp and stop the rest timer.
            log.isPR = false
            if !log.isWarmup { onUncompleted() }
            return
        }
        if !log.isWarmup { onCompletedWorkingSet() }   // ExerciseCard stamps isPR + decides the rest
        celebrate()
    }

    /// The set-completion moment: checkmark bounce + spring pop, a fading accent wash over the row,
    /// and a haptic — notification-success for a PR, light impact otherwise (the PR haptic REPLACES
    /// the normal one; they never stack). Pop/flash are switched on un-animated so they render with
    /// the very tick, then eased back a runloop later — doing both writes in one update would let
    /// SwiftUI coalesce them into no visible change at all.
    private func celebrate() {
        completionPulse += 1
        #if canImport(UIKit)
        if log.isPR {
            UINotificationFeedbackGenerator().notificationOccurred(.success)
        } else {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
        }
        #endif
        iconPop = true
        rowFlash = true
        Task { @MainActor in
            withAnimation(.spring(response: 0.3, dampingFraction: 0.55)) { iconPop = false }
            withAnimation(.easeOut(duration: 0.5)) { rowFlash = false }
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
        // below it (countsForProgression == false) are true drops. Rest-pause mirrors this: the
        // anchor is the real working set ("Set"); only the short bursts below it are "R-P".
        case .dropSet: return log.countsForProgression ? "Set" : "Drop"
        case .myoReps: return log.countsForProgression ? "Set" : "Myo"
        case .restPause: return log.countsForProgression ? "Set" : "R-P"
        case .amrapFinisher: return "AMRAP"
        case .none: return "Set"
        }
    }
}

/// The little "PR" capsule — shown on a record-setting set row the moment it's ticked, and again
/// next to flagged lifts in the completion recap. Deliberately small: the rest-timer bar slides in
/// at the same moment mid-workout, so anything louder would fight it.
private struct PRBadge: View {
    var body: some View {
        Text("PR")
            .font(.caption2.bold())
            .foregroundStyle(Theme.background)
            .fixedSize()   // never let a tight row wrap it into a vertical P-over-R
            .padding(.horizontal, 6).padding(.vertical, 2)
            .background(Theme.prGradient, in: Capsule())
    }
}

/// "How to perform" — a looping, muted demo clip for the exercise, opened from the exercise-name
/// menu. Only offered when a clip is bundled for this id (the menu item hides otherwise), so the URL
/// is normally present; the missing-file branch just keeps it safe.
private struct ExerciseHowToSheet: View {
    let exerciseID: String
    let name: String
    @Environment(\.dismiss) private var dismiss

    /// Form cue bundled with the catalog entry (empty for custom exercises, which never reach here).
    private var howTo: String { ExerciseCatalog.shared.exercise(id: exerciseID)?.howTo ?? "" }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    if let url = ExerciseMedia.clipURL(for: exerciseID) {
                        LoopingVideoView(url: url)
                            .frame(maxWidth: .infinity, minHeight: 300, maxHeight: 420)
                            .background(Color.black.opacity(0.25))
                            .clipShape(RoundedRectangle(cornerRadius: 16))
                            .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(Theme.cardStroke))
                    } else {
                        ContentUnavailableView("No demo yet", systemImage: "play.slash")
                            .frame(maxWidth: .infinity, minHeight: 200)
                    }
                    if !howTo.isEmpty {
                        Text(howTo)
                            .font(.callout)
                            .foregroundStyle(.white.opacity(0.85))
                            .lineSpacing(3)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(14)
                            .background(Theme.card, in: RoundedRectangle(cornerRadius: 12))
                    }
                }
                .padding(20)
            }
            .background(Theme.background)
            .navigationTitle(name)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) { Button("Done") { dismiss() }.bold() }
            }
        }
        .presentationDetents([.medium, .large])
        .preferredColorScheme(.dark)
    }
}

/// All-time history for one exercise, opened from the card menu. Shows the lifetime PR baseline and
/// what it takes to beat it (backed out through the load mode at the current rep target), an est-1RM
/// trend, and every past session's sets. All loads run through the same display-unit / plate-rounding
/// path as the card rows. Loaded once when the sheet opens — off the workout scroll path.
private struct ExerciseHistorySheet: View {
    let exerciseID: String
    let name: String
    let prescription: ExercisePrescription
    let units: Units
    let displayUnits: Units
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    @State private var history: WorkoutService.ExerciseFullHistory?
    @State private var bodyweight: Double = 80

    /// A logged load, formatted like the card rows (per-hand for dumbbells, plate-rounded).
    private func fmt(_ load: Double) -> String {
        Format.load(load, units: units, display: displayUnits,
                    increment: prescription.loadIncrement, mode: prescription.loadMode)
    }
    /// An estimated 1RM — a derived figure, so formatted WITHOUT plate rounding.
    private func fmtE1RM(_ load: Double) -> String {
        Format.load(load, units: units, display: displayUnits)
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    if let history {
                        if history.isEmpty {
                            ContentUnavailableView("No history yet", systemImage: "chart.xyaxis.line")
                                .frame(maxWidth: .infinity, minHeight: 220)
                        } else {
                            prBanner(history)
                            if !history.isDuration { trendChart(history) }
                            pastSessions(history)
                        }
                    } else {
                        ProgressView().tint(Theme.accent).frame(maxWidth: .infinity, minHeight: 220)
                    }
                }
                .padding(20)
            }
            .background(Theme.background)
            .navigationTitle(name)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) { Button("Done") { dismiss() }.bold() }
            }
        }
        .presentationDetents([.medium, .large])
        .preferredColorScheme(.dark)
        .task {
            bodyweight = (try? context.fetch(FetchDescriptor<TrainingProfile>()))?.first?.bodyweight ?? 80
            history = WorkoutService.exerciseFullHistory(exerciseID: exerciseID, targetUnit: units, context: context)
        }
    }

    @ViewBuilder private func prBanner(_ h: WorkoutService.ExerciseFullHistory) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Label("Personal best", systemImage: "trophy.fill")
                .font(.subheadline.weight(.semibold)).foregroundStyle(Theme.accentGradient)
            if h.isDuration {
                if h.bestHoldSeconds > 0 {
                    Text("Longest hold: \(Format.hold(h.bestHoldSeconds))\(h.bestHoldLoad > 0 ? " · \(fmt(h.bestHoldLoad))" : "")")
                        .font(.title3.weight(.semibold)).foregroundStyle(.white)
                } else {
                    Text("No completed holds yet.").font(.callout).foregroundStyle(Theme.secondaryText)
                }
            } else if h.bestE1RM > 0 {
                Text("Est. 1RM \(fmtE1RM(h.bestE1RM))")
                    .font(.title3.weight(.semibold)).foregroundStyle(.white)
                if h.recordReps > 0 {
                    Text("from \(fmt(h.recordLoad)) × \(h.recordReps)\(h.recordDate.map { " · \(SessionScroll.relativeDay($0))" } ?? "")")
                        .font(.caption).foregroundStyle(Theme.secondaryText)
                }
                if let target = WorkoutService.nextLoadPersonalBest(bestHistoricalLoad: h.bestLoad,
                                                                    prescription: prescription) {
                    Label("Next load PB: \(fmt(target)) × \(prescription.currentRepTarget)",
                          systemImage: "scalemass.fill")
                        .font(.subheadline.weight(.medium)).foregroundStyle(Theme.accent)
                        .padding(.top, 4)
                }
                if let target = WorkoutService.loadToBeat(e1RM: h.bestE1RM, reps: prescription.currentRepTarget,
                                                          prescription: prescription, bodyweight: bodyweight) {
                    Label("To beat est. 1RM (at RIR 0): \(fmt(target)) × \(prescription.currentRepTarget)",
                          systemImage: "target")
                        .font(.subheadline.weight(.medium)).foregroundStyle(Theme.accent)
                        .padding(.top, 4)
                }
            } else {
                Text("Log a few sets to set a baseline.").font(.callout).foregroundStyle(Theme.secondaryText)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        .werkCard()
    }

    @ViewBuilder private func trendChart(_ h: WorkoutService.ExerciseFullHistory) -> some View {
        let conv = UnitConvert(stored: units, display: displayUnits)
        let points = h.sessions.filter { $0.bestE1RM > 0 }
            .map { (date: $0.date, e1rm: conv.toDisplay($0.bestE1RM)) }
            .sorted { $0.date < $1.date }
        if points.count >= 2 {
            VStack(alignment: .leading, spacing: 8) {
                Text("Est. 1RM over time").font(.caption).tracking(1.5).foregroundStyle(Theme.secondaryText)
                Chart(points, id: \.date) { p in
                    LineMark(x: .value("Date", p.date), y: .value("e1RM", p.e1rm))
                        .foregroundStyle(Theme.accentGradient)
                    PointMark(x: .value("Date", p.date), y: .value("e1RM", p.e1rm))
                        .foregroundStyle(Theme.accentGradient)
                }
                .frame(height: 150)
                .chartYAxisLabel("est. 1RM (\(displayUnits.display.lowercased()))")
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(16)
            .werkCard()
        }
    }

    @ViewBuilder private func pastSessions(_ h: WorkoutService.ExerciseFullHistory) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("History · \(h.sessions.count) session\(h.sessions.count == 1 ? "" : "s")")
                .font(.caption).tracking(1.5).foregroundStyle(Theme.secondaryText)
            ForEach(Array(h.sessions.enumerated()), id: \.offset) { index, s in
                if index > 0 { Rectangle().fill(Theme.cardStroke).frame(height: 1) }
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(SessionScroll.relativeDay(s.date))
                            .font(.subheadline.weight(.medium)).foregroundStyle(.white)
                        if s.holdsPR { PRBadge() }
                        if s.isTravel {
                            Label("Travel", systemImage: "airplane").font(.caption2).foregroundStyle(Theme.rir)
                                .labelStyle(.titleAndIcon)
                        }
                        Spacer()
                        if s.bestE1RM > 0 {
                            Text("e1RM \(fmtE1RM(s.bestE1RM))")
                                .font(.caption2.monospaced()).foregroundStyle(Theme.secondaryText)
                        }
                    }
                    Text(setsLine(s)).font(.caption.monospaced()).foregroundStyle(.white)
                }
                .padding(.vertical, 2)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        .werkCard()
    }

    private func setsLine(_ s: WorkoutService.ExerciseFullHistory.Session) -> String {
        guard !s.sets.isEmpty else { return "—" }
        let drops = s.drops > 0 ? " · +\(s.drops) drop\(s.drops == 1 ? "" : "s")" : ""
        if s.isHold {   // key off THIS session's metric, not the current prescription's
            let holds = s.sets.map { Format.hold($0.reps) }.joined(separator: ", ")
            let load = s.sets[0].load > 0 ? "\(fmt(s.sets[0].load)) · " : ""
            return "\(load)\(holds)\(drops)"
        }
        let sameLoad = Set(s.sets.map(\.load)).count == 1
        let body = sameLoad
            ? "\(fmt(s.sets[0].load)) × " + s.sets.map { "\($0.reps)" }.joined(separator: ", ")
            : s.sets.map { "\(fmt($0.load))×\($0.reps)" }.joined(separator: ", ")
        return "\(body)\(drops)"
    }
}

#if canImport(UIKit)
/// A muted, seamlessly-looping video view backed by `AVPlayerLooper` (no gap/flash at the loop
/// boundary). The imported clips carry no audio track at all (`-an` in import-exercise-media.sh) and
/// the player is muted — but that alone does NOT stop it interrupting the user's music: iOS still
/// activates the app's audio session when an AVPlayer plays, and the default .soloAmbient category
/// silences other apps. `WerkApp` sets the session to the mixable .ambient category at launch so
/// this never ducks the user's gym music. Playback tears down when the sheet goes away.
private struct LoopingVideoView: UIViewRepresentable {
    let url: URL
    func makeUIView(context: Context) -> LoopingPlayerView { LoopingPlayerView(url: url) }
    func updateUIView(_ view: LoopingPlayerView, context: Context) {}
    static func dismantleUIView(_ view: LoopingPlayerView, coordinator: ()) { view.teardown() }
}

private final class LoopingPlayerView: UIView {
    override class var layerClass: AnyClass { AVPlayerLayer.self }
    private var playerLayer: AVPlayerLayer { layer as! AVPlayerLayer }
    private let player = AVQueuePlayer()
    private var looper: AVPlayerLooper?

    init(url: URL) {
        super.init(frame: .zero)
        player.isMuted = true
        looper = AVPlayerLooper(player: player, templateItem: AVPlayerItem(url: url))
        playerLayer.player = player
        playerLayer.videoGravity = .resizeAspect
        player.play()
    }
    required init?(coder: NSCoder) { nil }

    func teardown() { player.pause(); playerLayer.player = nil; looper = nil }
}
#else
private struct LoopingVideoView: View {
    let url: URL
    var body: some View { Color.black }   // non-UIKit fallback (unused on iOS)
}
#endif

// MARK: - Pre-start preview

/// Rules-based pre-workout preview model (computed in SessionScroll from in-memory data).
private struct SessionPreview {
    let phaseLine: String
    let isDeload: Bool
    let movingUp: [String]
    let prInReach: String?
    let totalSets: Int
    let volumeText: String
    let volumeUnit: String
    let estMinutes: Int
    let muscles: [String]
}

/// The enticing pre-start commentary shown above the (tick-mark-free) preview cards: block phase,
/// what's moving up, a PR in reach, an AI "what's on deck" line, and a stat strip.
private struct SessionPreviewCard: View {
    let preview: SessionPreview
    /// The AI "what's on deck" line + its loading state, owned and fetched once by the parent.
    let aiLine: String?
    let aiLoading: Bool
    @State private var glow = false

    /// A green→teal→blue sweep for the "this is the AI/commentary module" border — cohesive with the
    /// accent but distinct from the plain hairline cards below.
    private static let aiBorder = LinearGradient(
        colors: [Color(red: 0.55, green: 0.95, blue: 0.60),
                 Color(red: 0.30, green: 0.85, blue: 0.82),
                 Color(red: 0.42, green: 0.70, blue: 1.00)],
        startPoint: .topLeading, endPoint: .bottomTrailing)

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 8) {
                Label(preview.phaseLine, systemImage: preview.isDeload ? "leaf" : "flame")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(preview.isDeload ? AnyShapeStyle(Theme.rir) : AnyShapeStyle(Theme.accentGradient))
                if !preview.movingUp.isEmpty {
                    Label(movingUpText, systemImage: "arrow.up.right")
                        .font(.caption).foregroundStyle(Theme.accent)
                }
                if let pr = preview.prInReach {
                    Label("PR in reach — \(pr)", systemImage: "trophy")
                        .font(.caption.weight(.medium)).foregroundStyle(Theme.accentGradient)
                }
            }

            if aiLoading {
                HStack(spacing: 8) {
                    ProgressView().tint(Theme.accent)
                    Text("Sizing up today…").font(.caption).foregroundStyle(Theme.secondaryText)
                }
            } else if let aiLine {
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: "sparkles").font(.caption).foregroundStyle(Theme.accentGradient)
                    Text(aiLine).font(.callout).foregroundStyle(.white)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .transition(.opacity)
            }

            Rectangle().fill(Theme.cardStroke).frame(height: 1)

            HStack(spacing: 14) {
                stat("\(preview.totalSets)", "sets")
                stat(preview.volumeText, preview.volumeUnit)
                stat("~\(preview.estMinutes)", "min")
                stat("\(preview.muscles.count)", preview.muscles.count == 1 ? "muscle" : "muscles")
            }
            if !preview.muscles.isEmpty {
                Text(preview.muscles.prefix(4).joined(separator: " · ") + (preview.muscles.count > 4 ? " · …" : ""))
                    .font(.caption2).foregroundStyle(Theme.secondaryText)
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: 16))
        .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(Self.aiBorder, lineWidth: 1.5))
        // A slow breathing glow so the AI/commentary module reads as "alive" and separates itself
        // from the plain-hairline exercise cards below.
        .shadow(color: Color(red: 0.35, green: 0.85, blue: 0.72).opacity(glow ? 0.5 : 0.18),
                radius: glow ? 16 : 8)
        .animation(.easeInOut(duration: 2.4).repeatForever(autoreverses: true), value: glow)
        .animation(.easeInOut(duration: 0.3), value: aiLine)
        .onAppear { glow = true }
    }

    private var movingUpText: String {
        preview.movingUp.count <= 2
            ? "\(preview.movingUp.joined(separator: " & ")) moving up today"
            : "\(preview.movingUp.count) lifts moving up today"
    }

    private func stat(_ value: String, _ label: String) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(value).font(.title3.weight(.semibold).monospacedDigit()).foregroundStyle(.white)
            Text(label).font(.caption2).foregroundStyle(Theme.secondaryText)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Bottom rest-timer bar with progress, ±15s and skip. Tapping the header (not the buttons) scrolls
/// the exercise list back to the lift being rested for.
private struct RestTimerBar: View {
    let timer: RestTimer
    /// Fired when the header row is tapped — scrolls the list back to this rest's exercise.
    var onTap: () -> Void = {}

    var body: some View {
        VStack(spacing: 8) {
            // Header is its own tap target (a plain Button) so the ±15s/Skip buttons below keep their
            // own actions; the chevron hints the row jumps you back to the exercise.
            Button(action: onTap) {
                HStack(spacing: 6) {
                    Image(systemName: "timer").foregroundStyle(Theme.accentGradient)
                    Text("Rest · \(timer.exerciseName)").font(.subheadline).lineLimit(1).foregroundStyle(.white)
                    Image(systemName: "chevron.right").font(.caption2.weight(.semibold)).foregroundStyle(Theme.secondaryText)
                    Spacer()
                    Text(timer.label).font(.title3.monospacedDigit().bold()).foregroundStyle(Theme.accentGradient)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            ProgressView(value: timer.remainingFraction).tint(Theme.accent)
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
/// Wraps the completion recap with an optional coach-review seed, so the `.sheet(item:)` presents
/// both in lockstep (never the summary before the reflection is ready).
private struct CompletionResult: Identifiable {
    let id = UUID()
    let summary: WorkoutService.SessionSummary
    let reflection: ReflectionContext?
}

/// The Sendable-string seed + @MainActor apply closure for the post-session reflection. Built on the
/// main actor at completion; the strings cross to the async reflector, the closure applies changes.
struct ReflectionContext {
    let grounding: String
    let swapMenu: String
    let namesByOrder: [Int: String]
    let units: Units
    /// Rendered progress block appended to the AI grounding so the review can assess real progress.
    let sessionResult: String
    /// Offline / fallback bookend rendered deterministically from the summary — persisted immediately
    /// and shown verbatim when the AI is unavailable or the call errors.
    let deterministicBookend: String
    let apply: @MainActor (ProposedAction) -> String
    /// Persist the finished review text onto the session so history can show it. Runs on the main
    /// actor the moment the reflection resolves — before the recap sheet can be dismissed.
    let onReflection: @MainActor (String) -> Void
}

private struct SessionSummaryView: View {
    let summary: WorkoutService.SessionSummary
    var reflection: ReflectionContext? = nil
    /// The programme to write an accepted adjustment onto. Nil disables the offers entirely.
    var programme: Programme? = nil
    @AppStorage(displayUnitsDefaultsKey) private var displayOverrideRaw = DisplayUnitsPreference.follow.rawValue
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var context
    @State private var celebrate = false
    /// Offers the athlete has answered. Accepted rows stay visible as a receipt; declined ones go.
    /// The summary is transient, so an unanswered offer simply expires with it rather than nagging.
    @State private var accepted: Set<String> = []
    @State private var declined: Set<String> = []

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

                    if summary.prCount > 0 {
                        Label(summary.prCount == 1 ? "1 personal record"
                                                   : "\(summary.prCount) personal records",
                              systemImage: "trophy.fill")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(Theme.accentGradient)
                    }

                    VStack(alignment: .leading, spacing: 12) {
                        Text("Per exercise").font(.caption).tracking(1.5).foregroundStyle(Theme.secondaryText)
                        ForEach(summary.lifts) { lift in
                            VStack(alignment: .leading, spacing: 4) {
                                HStack(spacing: 6) {
                                    Text(lift.name).font(.subheadline.weight(.medium)).foregroundStyle(.white)
                                    if lift.isPR { PRBadge() }
                                }
                                HStack(spacing: 8) {
                                    // What you actually logged this session.
                                    Text("You: \(youText(lift))")
                                        .font(.caption.monospaced()).foregroundStyle(.white)
                                    Spacer(minLength: 8)
                                    // What's programmed for next time (green if it went up).
                                    if lift.progressed {
                                        Image(systemName: "arrow.up.right").font(.caption2).foregroundStyle(Theme.accent)
                                    }
                                    Text("Next: \(nextText(lift))")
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

                    if !pendingAdjustments.isEmpty {
                        adjustmentsCard
                    }

                    if let reflection {
                        PostSessionReflectionCard(reflection: reflection)
                    }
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
        .overlay { if celebrate { ConfettiView() } }
        .preferredColorScheme(.dark)
        .task {
            #if canImport(UIKit)
            UINotificationFeedbackGenerator().notificationOccurred(.success)
            #endif
            celebrate = true
            // Let the burst play, then tear it down so no invisible pieces linger over the recap.
            try? await Task.sleep(for: .seconds(3))
            celebrate = false
        }
    }

    /// Offers still awaiting an answer. Empty (and the card hidden) when the session matched plan.
    private var pendingAdjustments: [WorkoutService.SessionSummary.Adjustment] {
        guard programme != nil else { return [] }
        return summary.adjustments.filter { !declined.contains($0.id) }
    }

    /// "You did this differently — keep it?" Deliberately a set of dismissible rows rather than a
    /// dialog: completing a workout shouldn't sprout a new gate before the confetti, and declining
    /// should cost nothing. Anything ignored just expires with the summary.
    private var adjustmentsCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Keep this?").font(.caption).tracking(1.5).foregroundStyle(Theme.secondaryText)
            ForEach(pendingAdjustments) { adjustment in
                VStack(alignment: .leading, spacing: 8) {
                    adjustmentText(adjustment)
                        .font(.subheadline).foregroundStyle(.white)
                        .fixedSize(horizontal: false, vertical: true)
                    if accepted.contains(adjustment.id) {
                        // A receipt, not a disappearing row: accepting and declining used to look
                        // identical, and `apply` can legitimately no-op (already in the template).
                        Label("Updated your plan", systemImage: "checkmark.circle.fill")
                            .font(.caption.weight(.medium)).foregroundStyle(Theme.accentGradient)
                    } else {
                        HStack(spacing: 10) {
                            Button {
                                guard let programme else { return }
                                // Honour the result: `apply` refuses if the slot has moved on since
                                // the session ended, and a silent failure must not show a receipt.
                                if WorkoutService.apply(adjustment, programme: programme, context: context) {
                                    accepted.insert(adjustment.id)
                                } else {
                                    declined.insert(adjustment.id)
                                }
                            } label: {
                                adjustmentAccept(adjustment).font(.caption.weight(.semibold))
                            }
                            .buttonStyle(.borderedProminent).tint(Theme.accent)

                            Button { declined.insert(adjustment.id) } label: {
                                Text("No thanks").font(.caption)
                            }
                            .buttonStyle(.bordered).tint(Theme.accent)
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            Text("Changes what's planned from next time. Today's workout is already saved either way.")
                .font(.caption2).foregroundStyle(Theme.secondaryText)
        }
        .padding(16)
        .werkCard()
    }

    /// Built as inline `Text` interpolation on purpose. Returning a `String` here would bind to
    /// `Text(_: String)` — the VERBATIM initializer — so the copy would never reach the String
    /// Catalog and UK spellings like "programme" would ship to US devices. Interpolating inside
    /// `Text` produces a localizable format key instead. `^[…](inflect: true)` handles "1 set" vs
    /// "2 sets" rather than hand-rolled pluralisation.
    @ViewBuilder
    private func adjustmentText(_ a: WorkoutService.SessionSummary.Adjustment) -> some View {
        switch a {
        case .setCount(_, _, let name, let planned, let performed, _):
            Text("\(name): you did ^[\(performed) set](inflect: true) instead of \(planned). Keep \(performed) from now on?")
        case .promoteOneOff(_, _, let dayName, let bp, let performedSets):
            Text("You added \(bp.exerciseName) today — it isn't in your \(dayName) workout. Add it every week at ^[\(performedSets) set](inflect: true)?")
        }
    }

    @ViewBuilder
    private func adjustmentAccept(_ a: WorkoutService.SessionSummary.Adjustment) -> some View {
        switch a {
        case .setCount(_, _, _, _, let performed, _):
            Text("Make it ^[\(performed) set](inflect: true)")
        case .promoteOneOff:
            Text("Add it every week")
        }
    }

    private var volumeText: String {
        let v = UnitConvert(stored: summary.units, display: displayUnits).toDisplay(summary.totalVolume)
        return v >= 1000 ? String(format: "%.1fk", v / 1000) : String(format: "%.0f", v)
    }

    /// "You:" value — best logged set this session, shown as load × reps, or a hold time (with any
    /// added load) for a timed exercise.
    private func youText(_ lift: WorkoutService.SessionSummary.Lift) -> String {
        guard lift.bestReps > 0 else { return "—" }
        return metricText(load: lift.bestLoad, value: lift.bestReps, mode: lift.loadMode, metric: lift.metric)
    }

    /// "Next:" value — the target prescribed for next time, formatted like `youText`.
    private func nextText(_ lift: WorkoutService.SessionSummary.Lift) -> String {
        metricText(load: lift.nextLoad, value: lift.nextRepTarget, mode: lift.loadMode, metric: lift.metric)
    }

    private func metricText(load: Double, value: Int, mode: LoadMode, metric: SetMetric) -> String {
        let loadStr = Format.load(load, units: summary.units, display: displayUnits, mode: mode)
        if metric == .duration {
            return load > 0 && mode != .bodyweight ? "\(loadStr) · \(Format.hold(value))" : Format.hold(value)
        }
        return "\(loadStr) × \(value)"
    }

    private func stat(_ value: String, _ label: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(value).font(.title2.weight(.semibold).monospacedDigit()).foregroundStyle(.white)
            Text(label).font(.caption).foregroundStyle(Theme.secondaryText)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// The post-workout coach review, shown in the completion recap when the athlete left notes. Runs the
/// reflection once on appear and renders any proposed programme/injury changes as the shared confirm
/// cards.
private struct PostSessionReflectionCard: View {
    @StateObject private var reflector: PostSessionReflector

    init(reflection: ReflectionContext) {
        _reflector = StateObject(wrappedValue: PostSessionReflector(
            grounding: reflection.grounding, swapMenu: reflection.swapMenu,
            namesByOrder: reflection.namesByOrder, units: reflection.units,
            sessionResult: reflection.sessionResult, deterministicBookend: reflection.deterministicBookend,
            apply: reflection.apply, onReflection: reflection.onReflection))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("Session review", systemImage: "sparkles")
                .font(.subheadline.weight(.semibold)).foregroundStyle(Theme.accentGradient)
            if reflector.thinking {
                HStack(spacing: 8) {
                    ProgressView().tint(Theme.accent)
                    Text("Reviewing your session…").font(.caption).foregroundStyle(Theme.secondaryText)
                }
            }
            if let text = reflector.reflectionText {
                MarkdownText(markdown: text).font(.callout)
            }
            ForEach(reflector.proposals) { action in
                ProposedActionCard(action: action,
                                   state: reflector.actionStates[action.id] ?? .pending,
                                   onApply: { reflector.apply(action) },
                                   onDismiss: { reflector.dismiss(action) })
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .werkCard()
        .task { await reflector.reflect() }
    }
}

// MARK: - Confetti

/// A one-shot confetti burst for the completion screen — a spray of coloured pieces that fall, spin
/// and fade. Purely decorative and non-interactive. Each piece's attributes are randomised once at
/// init so redraws don't reshuffle them; flipping `falling` on appear drives every piece down the
/// screen with its own delay/duration for a staggered cascade.
private struct ConfettiView: View {
    private struct Piece: Identifiable {
        let id: Int
        let x: CGFloat          // horizontal start, as a fraction of width
        let color: Color
        let width: CGFloat
        let height: CGFloat
        let delay: Double
        let drift: CGFloat      // sideways travel across the fall
        let spin: Double        // total rotation in degrees
        let duration: Double
    }

    private let pieces: [Piece]
    @State private var falling = false

    init(count: Int = 80) {
        let palette: [Color] = [Theme.accent, .orange, .pink, .yellow, .mint, .purple, .cyan, .green]
        pieces = (0..<count).map { i in
            Piece(id: i,
                  x: .random(in: 0.02...0.98),
                  color: palette.randomElement() ?? Theme.accent,
                  width: .random(in: 6...10),
                  height: .random(in: 9...15),
                  delay: .random(in: 0...0.4),
                  drift: .random(in: -50...50),
                  spin: .random(in: -720...720),
                  duration: .random(in: 1.8...2.8))
        }
    }

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .top) {
                ForEach(pieces) { p in
                    RoundedRectangle(cornerRadius: 2)
                        .fill(p.color)
                        .frame(width: p.width, height: p.height)
                        .position(x: p.x * geo.size.width + (falling ? p.drift : 0),
                                  y: falling ? geo.size.height + 60 : -60)
                        .rotationEffect(.degrees(falling ? p.spin : 0))
                        .opacity(falling ? 0 : 1)
                        .animation(.easeIn(duration: p.duration).delay(p.delay), value: falling)
                }
            }
        }
        .ignoresSafeArea()
        .allowsHitTesting(false)
        .onAppear { falling = true }
    }
}

// MARK: - Select-all numeric field

#if canImport(UIKit)
/// A `UITextField`-backed numeric entry that selects its entire contents the instant it gains focus,
/// so a single tap and typing replaces the whole value — no fiddling a caret into the middle of a
/// number. SwiftUI's `TextField` exposes no select-all-on-focus hook, which is why this drops to
/// UIKit. Styled (title3 medium) to match the set-row weight/reps fields; `decimal` picks the pad
/// and whether fractions are allowed.
struct SelectAllNumberField: UIViewRepresentable {
    @Binding var value: Double
    var decimal: Bool = true
    var alignment: NSTextAlignment = .right
    var textColor: UIColor = .white

    func makeUIView(context: Context) -> UITextField {
        let field = UITextField()
        field.delegate = context.coordinator
        field.keyboardType = decimal ? .decimalPad : .numberPad
        field.textAlignment = alignment
        field.textColor = textColor
        field.tintColor = UIColor(Theme.accent)
        field.adjustsFontForContentSizeCategory = true
        let base = UIFont.preferredFont(forTextStyle: .title3)
        field.font = UIFont.systemFont(ofSize: base.pointSize, weight: .medium)
        field.setContentHuggingPriority(.required, for: .vertical)
        field.addTarget(context.coordinator, action: #selector(Coordinator.editingChanged(_:)), for: .editingChanged)
        field.text = context.coordinator.string(from: value)
        return field
    }

    func updateUIView(_ field: UITextField, context: Context) {
        context.coordinator.value = $value
        // Never overwrite what the user is mid-way through typing — only resync when unfocused, so
        // the value can't jump under the caret (and the plate-rounded display lands on commit).
        if !field.isFirstResponder {
            field.text = context.coordinator.string(from: value)
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(value: $value, fractionDigits: decimal ? 2 : 0) }

    final class Coordinator: NSObject, UITextFieldDelegate {
        var value: Binding<Double>
        private let formatter: NumberFormatter

        init(value: Binding<Double>, fractionDigits: Int) {
            self.value = value
            let f = NumberFormatter()
            f.numberStyle = .decimal
            f.usesGroupingSeparator = false
            f.minimumFractionDigits = 0
            f.maximumFractionDigits = fractionDigits
            formatter = f
            super.init()
        }

        func string(from v: Double) -> String { formatter.string(from: v as NSNumber) ?? "" }

        func textFieldDidBeginEditing(_ field: UITextField) {
            // Defer to the next runloop so selection sticks after the field finishes focusing.
            DispatchQueue.main.async { field.selectAll(nil) }
        }

        @objc func editingChanged(_ field: UITextField) {
            value.wrappedValue = formatter.number(from: field.text ?? "")?.doubleValue ?? 0
        }
    }
}
#endif
