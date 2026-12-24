import SwiftUI
import SwiftData
import AVFoundation
import Charts
#if canImport(UIKit)
import UIKit
#endif

/// What Today offers once every programme slot is resolved.
@MainActor
enum ProgrammeCompletion {
    /// Any programme but Rebuild offers an optional bonus workout (see `makeEssentialsBonus`).
    static func offersBonus(_ programme: Programme) -> Bool {
        !programme.isRebuild && !programme.sortedDays.isEmpty
    }

    /// Questionnaire answers for the next programme: the saved profile, else the finished
    /// programme's own goal, days, units and mode.
    static func nextProgrammeInput(profile: TrainingProfile?, finished programme: Programme) -> TrainingInput {
        if let profile { return profile.input }
        let days = programme.sortedDays.count
        return TrainingInput(
            goal: programme.goal, experience: .intermediate, daysPerWeek: days > 0 ? days : programme.daysPerWeek,
            sessionMinutes: programme.isEssentials && days == 4 ? 45 : 60, units: programme.units, bodyweight: 80,
            equipment: Set(Equipment.allCases), injuries: "", likes: "", dislikes: "",
            includeWarmups: programme.includeWarmups, essentials: programme.isEssentials)
    }
}

extension TrainingInput {
    /// Train and its Coach must use the same equipment and load inputs, even without a profile.
    @MainActor
    static func forWorkout(_ programme: Programme, profile: TrainingProfile?) -> TrainingInput {
        profile?.input ?? TrainingInput(
            goal: programme.goal, experience: .intermediate, daysPerWeek: programme.daysPerWeek,
            sessionMinutes: 60, units: programme.units, bodyweight: 80,
            equipment: Set(Equipment.allCases), injuries: "", likes: "", dislikes: "")
    }
}

struct TodayView: View {
    let programme: Programme
    @Environment(\.modelContext) private var context
    @Query private var profiles: [TrainingProfile]
    @AppStorage(displayUnitsDefaultsKey) private var displayOverrideRaw = DisplayUnitsPreference.follow.rawValue
    @State private var session: WorkoutSession?
    @State private var containerSize = CGSize.zero   // stays measured across workout changes
    @State private var reloadToken = 0
    @State private var selectedDayIndex: Int?       // nil ⇒ follow the recommended next day
    @State private var showSkipConfirm = false
    @State private var showCancelConfirm = false
    @State private var generatingTravel = false
    @State private var generatingBonus = false
    @State private var showBonusSetup = false
    @State private var bonusError: String?
    @State private var completion: CompletionResult?
    @State private var showRecoveryWrap = false
    @State private var finishAfterRecovery = false
    @State private var weekCarryover: WorkoutService.WeekCarryover?
    @State private var showWeekCarryover = false
    @State private var showTravelCompletionChoice = false
    @State private var showNextProgramme = false
    @AppStorage("werk.week-carryover-dismissed") private var dismissedWeekCarryoverID = ""

    init(programme: Programme) {
        self.programme = programme
        LifecycleLog.log("TodayView init")
    }

    private var plan: WorkoutService.WeekPlan? {
        if let plan = WorkoutService.weekPlan(for: programme, context: context) { return plan }
        guard session?.isBonus == true else { return nil }
        return .init(week: programme.totalWeeks, recommendedDayIndex: 0, days: [])
    }
    private var offersBonus: Bool { ProgrammeCompletion.offersBonus(programme) }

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
            // The slot's last lift: a mid-session swap leaves the replaced lift's sets first.
            names[order] = session.sortedLogs.last { $0.order == order && !$0.isWarmup }?.exerciseName
        }
        let dayIndex = session.dayIndex
        // The week `complete()` has just staged into every prescription's `sets` — the same
        // expression it uses. A coach edit here must not overwrite a halved deload count.
        let nextIsDeload = programme.position(week: session.week + 1).isDeload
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

    private var isSplit: Bool {
        session != nil && WerkLayout.columnCount(forContainerWidth: containerSize.width) == 2
    }

    private var isLive: Bool { session?.startedAt != nil }

    private var navigationTitle: String {
        if Theme.isBento { return "" }
        return isLive ? DayNaming.sanitized(session?.dayName ?? "Werk") : "Werk"
    }

    var body: some View {
        NavigationStack {
            Group {
                if generatingTravel || generatingBonus {
                    VStack(spacing: 14) {
                        ProgressView().tint(Theme.accent)
                        Text(generatingBonus ? "Designing your bonus workout…" : "Designing your travel session…")
                            .font(.subheadline).foregroundStyle(Theme.secondaryText)
                    }
                    .werkReadableWidth()
                } else if let plan {
                    if let session {
                        SessionScroll(session: session, programme: programme, plan: plan, containerSize: containerSize,
                                      selectedDayIndex: selectedDayIndex ?? plan.recommendedDayIndex,
                                      onSelectDay: { idx in
                            guard session.isExtraSession || idx != session.dayIndex else { return }
                            if session.isExtraSession {
                                WorkoutService.cancel(session, context: context)
                                RestActivityController.end()
                                self.session = nil
                            }
                            // Resolve in this update so the selector and preview change together.
                            selectedDayIndex = idx
                            resolveSession()
                        }, onBonus: { requestBonus() }, onComplete: {
                            if session.isTravel {
                                showTravelCompletionChoice = true
                            } else if programme.isRebuild {
                                finishAfterRecovery = false
                                showRecoveryWrap = true
                            } else {
                                finish(session)
                            }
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
                        .modifier(OuterRestRailEnvironment())
                    } else {
                        ProgressView().tint(Theme.accent)
                    }
                } else {
                    VStack {
                        ContentUnavailableView("Programme complete", systemImage: "checkmark.seal",
                            description: Text("You've logged every session. Build your next programme from your current answers."))
                        VStack(spacing: 12) {
                            // Not archived first: `insert` deactivates this programme only once the
                            // new one is committed, so closing the sheet leaves everything as it is.
                            Button("Build next programme") { showNextProgramme = true }
                                .buttonStyle(.borderedProminent).tint(Theme.accent)
                            if offersBonus {
                                Button("Add bonus workout") { requestBonus() }
                                    .buttonStyle(.bordered).tint(Theme.accent)
                            }
                        }
                        .padding(.bottom, 24)
                    }
                    .werkReadableWidth()
                }
            }
            .modifier(ActiveSceneSize(size: $containerSize, label: "TodayView"))
            .background { ThemeCanvas() }
            .navigationTitle(navigationTitle)
            // In the wide split both panes scroll. A collapsing large title follows whichever pane
            // the bar tracks and resizes the top safe area for both, nudging the other pane. Inline
            // keeps the bar height fixed so each pane scrolls on its own.
            .navigationBarTitleDisplayMode(isSplit || isLive || Theme.isBento ? .inline : .large)
            .toolbarColorScheme(Theme.colorScheme, for: .navigationBar)
            .toolbarBackground(Theme.isBento ? .hidden : isSplit || isLive ? .visible : .automatic,
                               for: .navigationBar)
            .toolbarBackgroundVisibility(isSplit ? .visible : .automatic, for: .tabBar)
            .modifier(FixedNavigationBarBehavior(fixed: isSplit || isLive))
            .toolbar {
                if let session {
                    WerkOptionsMenu(itemID: isLive ? "train.active.actions" : "train.preview.actions",
                                    title: "Workout options") {
                        unitToggle
                        if session.startedAt != nil {
                            Button {
                                if session.isPaused { WorkoutService.resume(session, context: context) }
                                else { WorkoutService.pause(session, context: context) }
                            } label: {
                                Label(session.isPaused ? "Resume workout" : "Pause workout",
                                      systemImage: session.isPaused ? "play.fill" : "pause.fill")
                            }
                        }
                        Divider()
                        if session.isExtraSession {
                            // An extra session isn't a programmed slot to skip past — you just
                            // discard it and drop back to your real workout.
                            Button(role: .destructive) { showCancelConfirm = true } label: {
                                Label(session.isBonus ? "Cancel bonus workout" : "Cancel travel session", systemImage: "xmark.circle")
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
                    }
                }
            }
            .modifier(WerkChrome(programme: programme, coachID: "train.coach", session: session))
        }
        .onAppear { LifecycleLog.log("TodayView appear") }
        #if DEBUG
        .onAppear { if DebugSeed.autoBonusSetup, offersBonus { showBonusSetup = true } }
        #endif
        .onDisappear { LifecycleLog.log("TodayView disappear") }
        .alert("Bonus workout unavailable", isPresented: Binding(get: { bonusError != nil }, set: { if !$0 { bonusError = nil } })) {
            Button("OK", role: .cancel) { bonusError = nil }
        } message: { Text(bonusError ?? "") }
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
            Text(session?.isBonus == true
                 ? "Discards this optional workout. Your programme stays exactly where it is."
                 : session?.isTravel == true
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
        .confirmationDialog("How should this travel workout count?",
                            isPresented: $showTravelCompletionChoice,
                            titleVisibility: .visible) {
            if let session, session.isTravel {
                Button("Count as Week \(session.week) workout") {
                    finish(session, travelDisposition: .programmeSlot)
                }
                Button("Log as maintenance — keep Week \(session.week) open") {
                    finish(session, travelDisposition: .maintenanceOnly)
                }
                Button("Keep training", role: .cancel) {}
            }
        } message: {
            Text("Both choices save this workout to History, Health and your streak. Maintenance leaves the programmed workout available and does not advance the training week.")
        }
        .sheet(isPresented: $showRecoveryWrap, onDismiss: {
            if finishAfterRecovery, let session { finish(session) }
            finishAfterRecovery = false
        }) {
            if let session {
                RebuildPostSessionView(session: session, programme: programme) {
                    finishAfterRecovery = true
                    showRecoveryWrap = false
                }
            }
        }
        .sheet(item: $completion) {
            SessionSummaryView(summary: $0.summary, reflection: $0.reflection, programme: programme)
        }
        .sheet(isPresented: $showBonusSetup) {
            BonusSetupView(underTrained: WorkoutService.underTrainedMuscles(in: programme)) { generateBonus($0) }
        }
        .sheet(isPresented: $showNextProgramme) {
            OnboardingQuestionnaire(mode: .create, prefill: ProgrammeCompletion.nextProgrammeInput(
                profile: profiles.first, finished: programme))
        }
        .task(id: reloadToken) { resolveSession() }
        .onChange(of: programme.baselineResetAt) { _, _ in reloadToken += 1 }
    }

    private func resolve(_ action: (WorkoutSession) -> Void) {
        if let s = session {
            action(s)
            RestActivityController.end()   // skip/cancel ends the workout — clear its Live Activity (no-op if none)
            session = nil; selectedDayIndex = nil; reloadToken += 1
        }
    }

    private func finish(_ finished: WorkoutSession,
                        travelDisposition: WorkoutService.TravelCompletionDisposition = .programmeSlot) {
        RestActivityController.end()
        let result = WorkoutService.complete(finished, programme: programme, context: context,
                                             travelDisposition: travelDisposition)
        Task { await HealthKitManager.shared.save(session: finished) }
        // Build the review seed before clearing the session; completion retains its log rows.
        let reflection = programme.isRebuild || finished.isBonus ? nil : result.map { makeReflectionContext(for: finished, summary: $0) }
        session = nil
        selectedDayIndex = nil
        showTravelCompletionChoice = false
        if let result { completion = CompletionResult(summary: result, reflection: reflection) }
        reloadToken += 1
    }

    /// A bonus already under way resumes as-is; otherwise ask what it should work first.
    private func requestBonus() {
        if let started = WorkoutService.startedBonus(for: programme, context: context) {
            session = started
            selectedDayIndex = nil
        } else {
            showBonusSetup = true
        }
    }

    private func generateBonus(_ request: BonusRequest) {
        guard !request.isEmpty else { selectBonus(request); return }
        let input = trainingInput
        generatingBonus = true
        Task {
            // AI designs the focus; nil (or an invalid design) falls back to the deterministic builder.
            let aiPlan = await BonusDesigner().plan(request: request, input: input)
            selectBonus(request, plan: aiPlan)
            generatingBonus = false
        }
    }

    private func selectBonus(_ request: BonusRequest, plan: [(exerciseID: String, role: ExerciseRole)]? = nil) {
        guard let bonus = WorkoutService.makeEssentialsBonus(programme: programme, input: trainingInput, context: context,
                                                             request: request, plan: plan) else {
            bonusError = request.isEmpty
                ? "Finish or cancel your open workout first. Bonus Full Body also needs equipment for all six exercises."
                : "Finish or cancel your open workout first."
            return
        }
        session = bonus
        selectedDayIndex = nil
    }

    private func resolveSession() {
        defer {
            LifecycleLog.log("TodayView resolve reloadToken=\(reloadToken) → \(session.map { "\($0.stableSlotID) \($0.persistentModelID)" } ?? "nil")")
        }
        if let session, session.isBonus, !session.isComplete, !session.isSkipped { return }
        let currentWeek = plan?.week ?? programme.totalWeeks
        if selectedDayIndex == nil, session == nil,
           let sessions = try? context.fetch(FetchDescriptor<WorkoutSession>()),
           let active = WorkoutFlow.resumableSession(in: sessions, programmeID: programme.uuid,
               week: currentWeek, countdown: RestCountdownStore.current) {
            session = active
            selectedDayIndex = active.dayIndex
            if let plan { refreshWeekCarryover(for: plan) }
            return
        }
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
        .forWorkout(programme, profile: profiles.first)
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

private struct FixedNavigationBarBehavior: ViewModifier {
    let fixed: Bool

    @ViewBuilder func body(content: Content) -> some View {
        if #available(iOS 27.0, *) {
            content.toolbarMinimizationBehavior(fixed ? .never : .automatic, for: .navigationBar)
                .toolbarMinimizationSafeAreaAdjustment(fixed ? .disabled : .automatic, for: .navigationBar)
        } else {
            content
        }
    }
}

/// Maps the card's untransformed global frame into the toolbar pill.
private struct RestGenieModifier: ViewModifier, Animatable {
    nonisolated var progress: Double
    let pill: CGRect

    nonisolated var animatableData: Double {
        get { progress }
        set { progress = newValue }
    }

    func body(content: Content) -> some View {
        let progress = progress
        let pill = pill
        return content.visualEffect { content, geometry in
            let flight = WerkLayout.restRailGenie(
                card: geometry.frame(in: .global), pill: pill, progress: progress)
            return content
                .scaleEffect(x: flight.scale.width, y: flight.scale.height, anchor: .center)
                .offset(x: flight.offset.width, y: flight.offset.height)
                .opacity(flight.opacity)
        }
    }
}

/// The rest-rail toolbar button. This is the only place (besides RestRailRing / RestTimerBar) that
/// reads per-tick timer state for the rail, so ticks re-render just this view, never the list.
private struct RestRailButton: View {
    let timer: RestTimer
    @Binding var presented: Bool
    @Binding var contentsVisible: Bool
    @Binding var pillFrame: CGRect
    let collapse: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Button {
            if presented {
                collapse()
            } else {
                withAnimation(reduceMotion ? .easeInOut(duration: 0.2) : .spring(response: 0.38, dampingFraction: 0.86)) { presented = true }
                withAnimation(reduceMotion ? .easeInOut(duration: 0.2) : .easeOut(duration: 0.14).delay(0.06)) {
                    contentsVisible = true
                }
            }
        } label: {
            RestRailRing(timer: timer, expanded: presented)
        }
        .buttonStyle(.plain)
        .contentShape(Circle())
        // Keep the native item mounted so its global destination never moves.
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: {
            pillFrame = $0
        }
        .accessibilityLabel("Rest remaining, \(timer.label)")
        .accessibilityHint(presented ? "Minimise rest timer" : "Show rest timer controls")
    }
}

private struct RestRailRing: View {
    // The native rail allocates a 44pt button. Inset both strokes inside its glass.
    private static let diameter: CGFloat = 44
    private static let lineWidth: CGFloat = 2.5
    @Environment(\.displayScale) private var displayScale

    let timer: RestTimer
    let expanded: Bool

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30, paused: timer.isPaused)) { context in
            ZStack {
                Circle().inset(by: 3)
                    .stroke(Theme.hairline, lineWidth: 1 / displayScale)
                Circle().inset(by: 3)
                    .trim(from: 0, to: timer.remainingFraction(at: context.date))
                    .stroke(Theme.vermilion, style: StrokeStyle(lineWidth: Self.lineWidth, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                if expanded {
                    Image(systemName: "arrow.down.right.and.arrow.up.left")
                        .font(.system(size: 13, weight: .semibold))
                        .contentTransition(.symbolEffect(.replace))
                } else {
                    Text(timer.label)
                        .font(.system(size: 12, weight: .bold)).monospacedDigit()
                        .minimumScaleFactor(0.7)
                        .lineLimit(1)
                        .padding(.horizontal, 5)
                }
            }
            .frame(width: Self.diameter, height: Self.diameter)
            .glassEffect(.regular.interactive(), in: Circle())
            .contentShape(Circle())
        }
        .foregroundStyle(Theme.ink)
        .fixedSize()
        .accessibilityHidden(true)
    }
}

private struct SessionScroll: View {
    @Bindable var session: WorkoutSession
    let programme: Programme
    let plan: WorkoutService.WeekPlan
    let containerSize: CGSize
    private let horizontalPadding: CGFloat = 20
    let selectedDayIndex: Int
    let onSelectDay: (Int) -> Void
    let onBonus: () -> Void
    let onComplete: () -> Void
    let onTravel: (WorkoutService.TravelFocus, Set<Equipment>, Int) -> Void

    @Environment(\.modelContext) private var context
    @Environment(\.scenePhase) private var scenePhase
    @Query private var profiles: [TrainingProfile]
    @AppStorage(displayUnitsDefaultsKey) private var displayOverrideRaw = DisplayUnitsPreference.follow.rawValue
    @Environment(\.werkOuterRestRail) private var outerRestRail
    @Environment(\.accessibilityReduceMotion) private var reduceRestMotion
    @State private var restPresented = false
    @State private var restContentsVisible = false
    @State private var restPillFrame: CGRect = .zero
    @State private var timer = RestTimer.shared
    @State private var swapTarget: ExercisePrescription?
    @State private var showAddExercise = false
    @State private var showCompleteConfirm = false
    @State private var showTravel = false
    @Environment(\.displayScale) private var displayScale
    @State private var continuationCue: String?      // "drop set" / "myo-reps" / "rest-pause" cue to show now
    /// Per-exercise "last time" sets + best-ever e1RM, loaded ONCE per session (see `.task` below)
    /// and handed to each card — never fetched inside card/row bodies, which would wreck scrolling.
    @State private var history: [String: WorkoutService.ExerciseHistory] = [:]

    init(session: WorkoutSession, programme: Programme, plan: WorkoutService.WeekPlan,
         containerSize: CGSize, selectedDayIndex: Int,
         onSelectDay: @escaping (Int) -> Void, onBonus: @escaping () -> Void, onComplete: @escaping () -> Void,
         onTravel: @escaping (WorkoutService.TravelFocus, Set<Equipment>, Int) -> Void) {
        _session = Bindable(wrappedValue: session)
        self.programme = programme
        self.plan = plan
        self.containerSize = containerSize
        self.selectedDayIndex = selectedDayIndex
        self.onSelectDay = onSelectDay
        self.onBonus = onBonus
        self.onComplete = onComplete
        self.onTravel = onTravel
        LifecycleLog.log("SessionScroll init")
    }

    private var workoutCard: WorkoutFlow.Cue {
        WorkoutFlow.cue(in: session, programme: programme, displayUnits: displayUnits)
    }

    private func completedSet(_ log: SetLog, restSeconds: Int) {
        guard !session.isPaused else { return }
        rememberInteraction(log)
        if log.isWarmup {
            if timer.exerciseOrder != log.order { timer.skip() }
            updateWorkoutActivity()
            return
        }
        if session.isRebuild && session.recovery.stoppedOrders.contains(log.order) {
            timer.skip(); continuationCue = nil; updateWorkoutActivity(); return
        }
        let card = workoutCard
        let next = WorkoutFlow.nextSet(in: session)
        let cue = WorkoutFlow.restCue(after: log, next: next)
        continuationCue = nil
        switch cue {
        case .finished:
            timer.skip()
            continuationCue = nil
        case .full, .fixed:
            NotificationManager.requestAuthorization()
            let seconds: Int
            if case .fixed(let fixed) = cue { seconds = fixed } else { seconds = restSeconds }
            timer.start(seconds: seconds, exerciseName: log.exerciseName, order: log.order,
                        sourceSetIndex: log.setIndex, nextSet: card.preview,
                        nextExercise: card.exercise, nextSetLabel: card.setLabel)
        case .none:
            showContinuationCue(WorkoutFlow.continuationLabel(for: next) ?? "next set")
        }
        updateWorkoutActivity()
    }

    private func rememberInteraction(_ log: SetLog) {
        guard session.startedAt != nil, !session.isPaused else { return }
        session.focusedExerciseOrder = log.order
        session.focusedSetIndex = log.setIndex
        try? context.save()   // save before locking; autosave may not run before suspension
    }

    /// Ensure the workout Live Activity exists — idempotent, so it doubles as the reconcile that
    /// re-adopts the card after a relaunch/foreground (or recreates one a force-quit orphan sweep
    /// removed). No-op until the workout is actually started.
    private func syncWorkoutActivity() {
        timer.bind(to: workoutID)
        guard let started = session.startedAt, let workoutID else { return }
        let card = workoutCard
        RestActivityController.startIfNeeded(exercise: card.exercise, setLabel: card.setLabel,
                                             startedAt: started, dayName: session.dayName, workoutID: workoutID,
                                             elapsedStart: session.elapsedTimerStart, pausedAt: session.pausedAt)
        updateWorkoutActivity()
    }

    /// Refresh just the working-card fields as the lifter advances through sets (rest overlay preserved).
    private var workoutID: String? {
        WorkoutFlow.workoutID(for: session)
    }

    private var restSourceIsValid: Bool {
        guard timer.isActive, timer.belongs(to: workoutID), let order = timer.exerciseOrder,
              let index = timer.sourceSetIndex else { return true }
        return WorkoutFlow.hasRestSource(in: session, order: order, index: index, exercise: timer.exerciseName)
    }

    private func updateWorkoutActivity() {
        guard let workoutID else { return }
        if let start = session.elapsedTimerStart {
            RestActivityController.updateClock(workoutID: workoutID, elapsedStart: start, pausedAt: session.pausedAt)
        }
        if let order = timer.exerciseOrder,
           session.isRebuild && session.recovery.stoppedOrders.contains(order) {
            timer.skip()
        }
        let card = workoutCard
        RestActivityController.updateWorking(exercise: card.exercise, setLabel: card.setLabel,
                                             nextSet: card.preview, workoutID: workoutID)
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
        guard let day = programme.allDays.first(where: { $0.dayIndex == session.dayIndex }) else { return [:] }
        return Dictionary(uniqueKeysWithValues: day.sortedPrescriptions.map { ($0.order, $0) })
    }
    private var pos: BlockPosition { programme.position(week: session.week) }
    private var orders: [Int] { Array(Set(session.sortedLogs.map(\.order))).sorted() }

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
        .forWorkout(programme, profile: profiles.first)
    }

    private var arrangement: WerkLayout.SessionArrangement {
        WerkLayout.sessionArrangement(width: containerSize.width, height: containerSize.height,
                                      supportsArrangementView: supportsArrangementView)
    }

    var body: some View {
        // ScrollViewReader so tapping the rest bar can scroll the list back to the exercise being
        // rested for (each ExerciseCard carries an `.id(order)` anchor below).
        ScrollViewReader { proxy in
            let split = arrangement != .singleColumn
            Group {
                if #available(iOS 27.1, *), arrangement == .splitHorizontal {
                    // ArrangementView keeps the panes off the fold in book pose. It is a separate
                    // container, so entering or leaving it rebuilds the list at the top; the held scene
                    // size limits that to a real rotation or fold, never a trip to the app switcher.
                    ArrangementView {
                        primaryPane(proxy: proxy, barInCompanion: true)
                            .splitArrangementLayoutRatio(0.5)
                    } secondary: {
                        VStack(spacing: 0) {
                            workoutBar(proxy: proxy, inline: true)
                                .padding(.top, session.isPaused || timer.isActive || continuationCue != nil ? 8 : 0)
                                .transition(.opacity)
                            companionPane
                        }
                        .animation(.easeInOut(duration: 0.2), value: session.isPaused)
                        .animation(.easeInOut(duration: 0.2), value: timer.isActive)
                        .animation(.easeInOut(duration: 0.2), value: continuationCue)
                    }
                    .arrangementViewStyle(.split.axes(.horizontal))
                } else {
                    // One column and the stacked split share this container. The companion is added
                    // beside the list, so crossing 760pt never moves the list into another branch.
                    HStack(alignment: .top, spacing: 0) {
                        primaryPane(proxy: proxy)
                        if split { companionPane }
                    }
                }
            }
            // Fixed bars in the split: no per-pane scroll edge effect.
            .scrollEdgeEffectHidden(split)
            .scrollEdgeEffectHidden(split || Theme.isBento, for: .top)
            .frame(maxHeight: .infinity, alignment: .top)
            .werkReadableWidth(split ? WerkLayout.maxTwoColumnWidth : .infinity)
        }
        .toolbar {
            if #available(iOS 27.1, *), outerRestRail, timer.isActive,
               !session.isPaused {
                ToolbarItem(placement: .bottomBar) {
                    // Its own view: the per-second label/ring reads must not invalidate SessionScroll.
                    RestRailButton(timer: timer, presented: $restPresented,
                                   contentsVisible: $restContentsVisible, pillFrame: $restPillFrame,
                                   collapse: collapseRestCard)
                }
                .sharedBackgroundVisibility(.hidden)
                .axisBehavior(.verticalPreferred)
                .visibilityPriority(.high)
            }
        }
        .onChange(of: timer.restID) { _, _ in resetRestExpansion() }
        .onChange(of: outerRestRail) { _, rail in
            LifecycleLog.log("SessionScroll outerRestRail → \(rail) (\(scenePhase))")
            resetRestExpansion()
        }
        .onChange(of: arrangement) { old, new in
            LifecycleLog.log("SessionScroll arrangement \(old) → \(new) (\(scenePhase))")
        }
        .onAppear { LifecycleLog.log("SessionScroll appear \(session.stableSlotID)") }
        .onDisappear { LifecycleLog.log("SessionScroll disappear \(session.stableSlotID)") }
    }

    private var supportsArrangementView: Bool {
        if #available(iOS 27.1, *) { true } else { false }
    }

    private var restCardTransition: AnyTransition {
        guard outerRestRail else { return .opacity }
        guard !reduceRestMotion, !restPillFrame.isEmpty else { return .opacity }
        return .modifier(
            active: RestGenieModifier(progress: 0, pill: restPillFrame),
            identity: RestGenieModifier(progress: 1, pill: restPillFrame))
    }

    private func collapseRestCard() {
        withAnimation(reduceRestMotion ? .easeInOut(duration: 0.2) : .easeOut(duration: 0.1)) {
            restContentsVisible = false
        }
        withAnimation(reduceRestMotion ? .easeInOut(duration: 0.2) : .smooth(duration: 0.32)) {
            restPresented = false
        }
    }

    private func resetRestExpansion() {
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            restPresented = false
            restContentsVisible = false
        }
    }

    private func primaryPane(proxy: ScrollViewProxy, barInCompanion: Bool = false) -> some View {
        sessionContent(proxy: proxy, barInCompanion: barInCompanion)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    private var previewInCompanion: Bool {
        session.startedAt == nil && arrangement != .singleColumn
    }

    @ViewBuilder private var companionPane: some View {
        if previewInCompanion {
            ScrollView {
                exerciseList.padding(.horizontal, horizontalPadding).padding(.top, 16).padding(.bottom, 40)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        } else {
            ExerciseCompanionPanel(
                exercise: companionExercise, currentSession: session,
                units: programme.units, displayUnits: displayUnits)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        }
    }

    private var companionExercise: SetLog? {
        WorkoutFlow.nextSet(in: session)
            ?? session.sortedLogs.first { !$0.isWarmup && $0.order == session.focusedExerciseOrder }
            ?? session.sortedLogs.first { !$0.isWarmup }
    }

    private func sessionContent(proxy: ScrollViewProxy, barInCompanion: Bool = false) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Theme.isBento ? 14 : 24) {
                sessionHeader.id("workout-header")

                if session.isBonus {
                    Text("Keep three reps in reserve. Your programme and loads stay the same.")
                        .font(.subheadline).foregroundStyle(Theme.secondaryText).lineSpacing(6)
                } else if session.isTravel {
                    Text("Your loads stay the same. When you finish, choose whether to count this workout towards the week.")
                        .font(.subheadline).foregroundStyle(Theme.secondaryText).lineSpacing(6)
                }

                if displayUnits != programme.units {
                    Label("Showing \(displayUnits.display) rounded to the nearest plate. Loads saved in \(programme.units.display).",
                          systemImage: "scalemass")
                        .font(.footnote).foregroundStyle(Theme.accent).lineSpacing(6)
                }

                if !previewInCompanion { exerciseList }
                // Only offer completion once the workout is under way — prevents completing (and
                // progressing on) a freshly-loaded session that was never started.
                if !Theme.isBento && session.startedAt != nil {
                    Button { showCompleteConfirm = true } label: {
                        Text("Complete session").font(.headline)
                            .frame(maxWidth: .infinity).padding(.vertical, 15)
                            .modifier(WorkoutActionPill(primary: true))
                    }
                    .buttonStyle(WerkPressStyle())
                    .disabled(!WorkoutService.canComplete(session))
                    .padding(.top, 4)
                }
            }
            .padding(.horizontal, horizontalPadding)
            .padding(.top, Theme.isBento ? 6 : 16)
            .padding(.bottom, Theme.isBento ? 12 : 40)
            .werkReadableWidth()
        }
        // Report unexpected remounts on device.
        .onAppear { LifecycleLog.log("workout list appear (\(arrangement))") }
        .onDisappear { LifecycleLog.log("workout list disappear") }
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
            VStack(spacing: 0) {
                if !barInCompanion {
                    workoutBar(proxy: proxy)
                        .frame(maxWidth: .infinity, alignment: .trailing)
                }
                if Theme.isBento {
                    bottomActions
                }
            }
            .werkReadableWidth()
        }
        // Re-sync the timer when returning to the app — the user may have hit ±15s/Skip on the lock
        // screen — and reconcile the workout Live Activity (recreate it if a force-quit orphan was swept).
        // Save on the way out: autosave may not run before suspension.
        .onChange(of: scenePhase) { _, phase in
            if phase == .active {
                syncWorkoutActivity(); updateWorkoutActivity()
            } else {
                try? context.save()
            }
        }
        // Start the workout-scoped Live Activity the moment the workout begins…
        .onChange(of: session.startedAt) { _, started in
            if started != nil {
                syncWorkoutActivity()
                // Start is reachable even after scrolling to the final preview row.
                if Theme.isBento { proxy.scrollTo("workout-header", anchor: .top) }
            }
        }
        .onChange(of: session.pausedAt) { _, _ in
            continuationCue = nil
            #if canImport(UIKit)
            if session.isPaused {
                UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
            }
            #endif
            syncWorkoutActivity()
        }
        // …and keep its working card (current exercise / "Set N of M") in step as sets are ticked.
        .onChange(of: workoutCard) { _, _ in
            if session.startedAt != nil { updateWorkoutActivity() }
        }
        .onChange(of: session.recovery.stoppedOrders) { _, _ in updateWorkoutActivity() }
        .onChange(of: restSourceIsValid) { _, valid in if !valid { timer.skip() } }
        // One history fetch per session. Keyed to the session's identity so switching day, spinning
        // up a travel session, or completing (which loads the next session) all refresh it — while
        // set-ticking and scrolling never re-fetch. Only completed sessions feed it, so it can't go
        // stale mid-workout.
        .task(id: "\(workoutKey)-\(programme.baselineResetAt?.timeIntervalSince1970 ?? 0)") {
            syncWorkoutActivity()   // re-adopt the workout Live Activity if we relaunched mid-session
            let historyReader = ExerciseHistoryReader(modelContainer: context.container)
            history = [:]
            let fresh = await historyReader.read(programmeID: programme.uuid, dayIndex: session.dayIndex)
            guard !Task.isCancelled else { return }
            history = fresh
            // History arrives asynchronously. Re-stamp now so a badge cached by an older formula is
            // repaired on reopen, even before the athlete ticks or edits another set.
            WorkoutService.restampPersonalRecords(in: session, histories: history)

        }
        #if DEBUG
        .onAppear {
            let day = programme.sortedDays.first { $0.dayIndex == session.dayIndex }
            guard let first = day?.sortedPrescriptions.first else { return }
            if DebugSeed.autoRest, !timer.isActive {
                if session.startedAt == nil { session.startedAt = Date() }
                syncWorkoutActivity()
                timer.start(seconds: 95, exerciseName: first.exerciseName)
            }
            if DebugSeed.autoSwap, swapTarget == nil { swapTarget = first }
            if DebugSeed.autoRunning, session.startedAt == nil { session.startedAt = Date().addingTimeInterval(-754) }
            if DebugSeed.autoAdd { showAddExercise = true }
        }
        #endif
        .sheet(item: $swapTarget) { target in
            if programme.isRebuild {
                RebuildSubstitutionView(prescription: target, session: session, programme: programme, input: trainingInput)
            } else {
                // The sheet replaces the lift the slot's remaining sets are on, which is the card it
                // was opened from — not necessarily the programme's (a session-only swap leaves the
                // template on the original).
                let current = session.sortedLogs.last { $0.order == target.order && !$0.isWarmup }
                let currentID = current?.exerciseID ?? target.exerciseID
                ExerciseSwapView(prescription: target,
                                 currentName: current?.exerciseName ?? target.exerciseName,
                                 currentExerciseID: currentID,
                                 hasLoggedSets: session.sortedLogs.contains {
                                     $0.order == target.order && $0.completed && $0.exerciseID == currentID
                                 },
                                 equipment: equipment, input: trainingInput) { def, scope in
                    WorkoutService.swap(prescription: target, to: def, scope: scope, input: trainingInput,
                                        session: session, programme: programme, context: context)
                }
            }
        }
        .sheet(isPresented: $showAddExercise) {
            AddExerciseView(dayName: session.dayName, existing: existingExercises, input: trainingInput) { def, role in
                WorkoutService.addOneOff(def, role: role, to: session, programme: programme, input: trainingInput, context: context)
            }
        }
        .sheet(isPresented: $showTravel) {
            let day = plan.days.first { $0.dayIndex == selectedDayIndex }
            TravelSetupView(dayName: DayNaming.sanitized(day?.name ?? session.dayName),
                            defaultEquipment: equipment,
                            defaultMinutes: trainingInput.sessionMinutes,
                            onGenerate: onTravel)
        }
    }

    /// Keep the preview and its menus on the same session bindings in either pane.
    private var exerciseList: some View {
        let logsByOrder = Dictionary(grouping: session.sortedLogs, by: \.order)
        let sequence = logsByOrder.keys.sorted()
        let prescriptions = prescriptionsByOrder
        let currentSet = session.startedAt == nil ? nil : WorkoutFlow.nextSet(in: session)
        let nextOrder = currentSet.flatMap { current in
            sequence.first { order in
                order > current.order && logsByOrder[order]?.contains { !$0.isWarmup && !$0.completed } == true
            }
        }
        return VStack(alignment: .leading, spacing: 0) {
            if previewInCompanion {
                AtelierSectionHeader(title: "Exercises").padding(.vertical, 16)
            }
            ForEach(Array(sequence.enumerated()), id: \.element) { position, order in
                if let p = prescriptions[order], let logs = logsByOrder[order] {
                    // The slot's session note lives on its canonical (first working) row.
                    let noteLog = logs.first(where: { !$0.isWarmup })
                    // A mid-session swap keeps the replaced lift's logged sets ahead of the new
                    // lift's rows: each lift gets its own card, and only the last one is live.
                    let parts = Self.liftRuns(logs)
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(Array(parts.enumerated()), id: \.offset) { index, part in
                            let earlier = WorkoutService.primarySetCount(in: parts.prefix(index).flatMap { $0 })
                            if index < parts.count - 1 {
                                exerciseCard(p, order: order, logs: part, number: position + 1,
                                             currentSet: currentSet,
                                             replacedBy: parts[index + 1].first?.exerciseName ?? p.exerciseName,
                                             loggedEarlier: earlier)
                            } else {
                                exerciseCard(p, order: order, logs: part, number: position + 1,
                                             currentSet: currentSet, isNextLift: order == nextOrder, noteLog: noteLog,
                                             loggedEarlier: earlier)
                            }
                        }
                    }
                    .disabled(session.isPaused)
                    .id(order)   // scroll anchor for tap-the-rest-bar-to-return
                }
            }

            if !programme.isRebuild {
                Button { showAddExercise = true } label: {
                    Label("Add exercise", systemImage: "plus")
                        .font(.subheadline.weight(.medium))
                        .frame(maxWidth: .infinity).padding(.vertical, 13)
                        .modifier(WorkoutActionPill())
                }
                .buttonStyle(WerkPressStyle())
                .padding(.top, 12)
                .padding(.bottom, Theme.isBento && session.startedAt == nil ? 16 : 0)
            }
        }
        .padding(.horizontal, Theme.isBento && session.startedAt == nil ? 16 : 0)
        .bentoCard(enabled: session.startedAt == nil)
        // Reset row editors without remounting either scroll view. Travel shares its day's slot.
        .id(workoutKey)
    }

    /// Split one slot's rows into consecutive runs of the same lift. Normally that is a single run;
    /// a mid-session swap leaves the replaced lift's logged sets as an earlier run.
    private static func liftRuns(_ logs: [SetLog]) -> [[SetLog]] {
        var runs: [[SetLog]] = []
        for log in logs {
            if let last = runs.last?.last, last.exerciseID == log.exerciseID {
                runs[runs.count - 1].append(log)
            } else {
                runs.append([log])
            }
        }
        return runs
    }

    /// One card for a run of a slot's rows. History is keyed by the exercise actually performed —
    /// after a swap the logs' exerciseID can differ from the prescription's. `replacedBy` marks a
    /// replaced lift's logged sets (a read-only record of what was done); `loggedEarlier` is how many
    /// of the slot's sets sit on such cards above, so the live card's set-count control only covers
    /// its own sets.
    private func exerciseCard(_ p: ExercisePrescription, order: Int, logs: [SetLog], number: Int,
                              currentSet: SetLog?, isNextLift: Bool = false,
                              replacedBy: String? = nil, noteLog: SetLog? = nil,
                              loggedEarlier: Int = 0) -> some View {
        let exerciseID = logs.first(where: { !$0.isWarmup })?.exerciseID ?? logs.first?.exerciseID ?? p.exerciseID
        return ExerciseCard(prescription: p,
                            logs: logs,
                            sessionNote: Binding(get: { noteLog?.note ?? "" },
                                                 set: { noteLog?.note = $0 }),
                            history: history[exerciseID],
                            units: programme.units,
                            displayUnits: displayUnits,
                            isActive: session.startedAt != nil,
                            number: number, currentSet: currentSet, isNextLift: isNextLift,
                            loggedEarlier: loggedEarlier,
                            replacedBy: replacedBy,
                            onSwap: { swapTarget = p },
                            onSetCompleted: { log in completedSet(log, restSeconds: p.restSeconds) },
                            onSetUncompleted: { log in
                                rememberInteraction(log)
                                if timer.exerciseOrder == log.order && timer.sourceSetIndex == log.setIndex {
                                    timer.skip()
                                }
                                continuationCue = nil
                            },
                            onSetStarted: { log in
                                rememberInteraction(log)
                                timer.skip(); continuationCue = nil
                                updateWorkoutActivity()
                            },
                            onSetInteracted: { log in rememberInteraction(log) },
                            onConvertTechnique: { tech in
                                WorkoutService.convertTechnique(order: order, to: tech, in: session,
                                                                programme: programme, context: context)
                            },
                            canConvertTechnique: !pos.isDeload
                                && WorkoutService.canConvertTechnique(order: order, in: session),
                            onSetCountChange: { count in
                                _ = WorkoutService.setSetCount(order: order, to: count + loggedEarlier, in: session,
                                                               programme: programme, context: context)
                            },
                            workingSetCount: WorkoutService.workingSetCount(forOrder: order, in: session) - loggedEarlier,
                            minimumSetCount: max(1, WorkoutService.minimumSetCount(forOrder: order, in: session) - loggedEarlier))
    }

    /// Shared cue slot: inline above the companion content in book pose, inset otherwise.
    @ViewBuilder private func workoutBar(proxy: ScrollViewProxy, inline: Bool = false) -> some View {
        // Set completion dismisses the keyboard. A late keyboard notification must never hide a cue.
        if session.isPaused && !Theme.isBento {
            HStack {
                Label("Workout paused", systemImage: "pause.fill")
                    .font(.subheadline.weight(.medium))
                Spacer()
                Button { WorkoutService.resume(session, context: context) } label: {
                    Text("Resume").font(.subheadline.weight(.semibold))
                        .padding(.horizontal, 16)
                        .modifier(WorkoutActionPill())
                }
                .buttonStyle(WerkPressStyle())
                .accessibilityLabel("Resume workout")
            }
            .padding(.horizontal, 20).padding(.vertical, 12)
            .background(Theme.card, in: RoundedRectangle(cornerRadius: inline ? 16 : 0))
            .padding(.horizontal, inline ? 16 : 0)
        } else if timer.isActive && !session.isPaused {
            if !outerRestRail || restPresented {
                RestTimerBar(timer: timer, contentsVisible: !outerRestRail || restContentsVisible,
                             onCollapse: outerRestRail ? { collapseRestCard() } : nil) {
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
                .zIndex(outerRestRail ? 1 : 0)
                .transition(restCardTransition)
                .allowsHitTesting(!outerRestRail || restPresented)
                .accessibilityHidden(outerRestRail && !restPresented)
                .padding(.bottom, inline ? 0 : 6)
            }
        } else if let cue = continuationCue {
            ContinuationCueBar(label: cue) { continuationCue = nil }
                .padding(.bottom, inline ? 0 : 6)
                .transition(inline ? .opacity : .move(edge: .bottom).combined(with: .opacity))
                .task(id: cue) {
                    // Auto-dismiss after a few seconds so it doesn't linger into the next set.
                    try? await Task.sleep(for: .seconds(6))
                    if continuationCue == cue { continuationCue = nil }
                }
        }
    }

    private var startButton: some View {
        Button { WorkoutService.start(session, context: context) } label: {
            HStack {
                Text("Start Workout").font(.headline).tracking(-0.3)
                Image(systemName: "arrow.right").font(.title3.weight(.semibold))
            }
            .frame(maxWidth: .infinity, minHeight: 52)
            .modifier(WorkoutActionPill(primary: true))
        }
        .buttonStyle(WerkPressStyle())
        .disabled(!RebuildService.canStart(session))
    }

    // Use the same next-set decision as the highlighted row and Live Activity,
    // including out-of-order work, session-only substitutions and stopped lifts.
    private var activeSwapTarget: ExercisePrescription? {
        guard !session.isPaused, let next = WorkoutFlow.nextSet(in: session) else { return nil }
        if session.isRebuild && !session.isTravel &&
            session.sortedLogs.contains(where: { $0.order == next.order && $0.completed }) { return nil }
        return prescriptionsByOrder[next.order]
    }

    private var bottomActions: some View {
        let fadeHeight: CGFloat = 16
        return Group {
            if session.startedAt == nil {
                startButton
            } else {
                let target = activeSwapTarget
                let canFinish = WorkoutService.canComplete(session)
                HStack(spacing: 10) {
                    Button {
                        if session.isPaused { WorkoutService.resume(session, context: context) }
                        else { WorkoutService.pause(session, context: context) }
                    } label: {
                        Text(session.isPaused ? "Resume" : "Pause")
                            .frame(maxWidth: .infinity, minHeight: 48)
                            .modifier(WorkoutActionPill())
                    }
                    Button { swapTarget = target } label: {
                        Text("Swap").frame(maxWidth: .infinity, minHeight: 48)
                            .modifier(WorkoutActionPill())
                    }
                    .disabled(target == nil)
                    .accessibilityHint("Swap the current exercise")
                    Button { showCompleteConfirm = true } label: {
                        Text("Finish")
                            .foregroundStyle(canFinish ? Theme.inkForeground : Theme.secondaryText)
                            .frame(maxWidth: .infinity, minHeight: 48)
                            .modifier(WorkoutActionPill(primary: canFinish))
                    }
                    .buttonStyle(WerkPressStyle(dimsWhenDisabled: false))
                    .disabled(!canFinish)
                }
                .buttonStyle(WerkPressStyle())
                .font(.subheadline.weight(.semibold))
                .lineLimit(1).minimumScaleFactor(0.75)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.horizontal, horizontalPadding)
        .padding(.top, fadeHeight).padding(.bottom, 8)
        .background {
            // Finish the fade above the pills so even the gaps between them are opaque.
            VStack(spacing: 0) {
                LinearGradient(colors: [Theme.background.opacity(0), Theme.background.opacity(0.92), Theme.background],
                               startPoint: .top, endPoint: .bottom)
                    .frame(height: fadeHeight)
                Theme.background.ignoresSafeArea(edges: .bottom)
            }
            .allowsHitTesting(false)
        }
    }

    private var sessionHeader: some View {
        VStack(alignment: .leading, spacing: session.startedAt == nil ? (Theme.isBento ? 16 : 22) : 10) {
            if session.startedAt == nil {
                hero
                if !plan.days.isEmpty || !programme.isRebuild { daySwitcher }
                if programme.isRebuild && !session.isTravel { recoveryChecks }
                if Theme.isBento { previewSummary } else { startButton }
            } else {
                WorkoutTimerRow(session: session,
                                onPause: { WorkoutService.pause(session, context: context) },
                                onResume: { WorkoutService.resume(session, context: context) },
                                onFinish: { showCompleteConfirm = true })
                if programme.isRebuild && !session.isTravel {
                    recoveryChecks
                } else if session.isTravel || (pos.isDeload && !session.isBonus) {
                    Text(phase).font(.subheadline.weight(.medium)).foregroundStyle(Theme.secondaryText)
                }
            }
            if session.isReentry {
                Label("Back after \(session.reentryGapDays) days off — starting ~\(session.reentryPercent)% lighter.",
                      systemImage: "arrow.uturn.backward.circle")
                    .font(.footnote).foregroundStyle(Theme.rir).lineSpacing(6)
            }
        }
    }

    private var previewSummary: some View {
        let metrics = WorkoutPreviewMetrics(logs: session.sortedLogs, prescriptions: prescriptionsByOrder)
        return HStack(spacing: 10) {
            summaryTile("Target effort", value: metrics.effort,
                        detail: "Est. \(metrics.minutes)m", glow: Theme.steel, alignment: .topTrailing)
            summaryTile("Planned volume", value: "\(metrics.sets)", unit: metrics.sets == 1 ? "set" : "sets",
                        detail: metrics.lifts == 1 ? "1 lift" : "\(metrics.lifts) lifts",
                        glow: Theme.copper, alignment: .topLeading)
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private func summaryTile(_ title: LocalizedStringKey, value: String, unit: String? = nil,
                             detail: String, glow: Color, alignment: UnitPoint) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(title).microLabel().lineLimit(1).minimumScaleFactor(0.78)
            HStack(alignment: .firstTextBaseline, spacing: 7) {
                Text(value).font(Theme.heroNumberFont(size: 36)).tracking(-0.8)
                    .foregroundStyle(Theme.ink)
                if let unit {
                    Text(unit).font(.body).foregroundStyle(Theme.secondaryText)
                } else {
                    Circle().fill(Theme.steel).frame(width: 7, height: 7)
                        .offset(y: -9).accessibilityHidden(true)
                }
            }
            .lineLimit(1).minimumScaleFactor(0.72)
            Text(detail).font(.footnote.monospacedDigit()).foregroundStyle(Theme.secondaryText)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .padding(14)
        .bentoCard(glow: glow, alignment: alignment)
        .accessibilityElement(children: .combine)
    }

    private var recoveryChecks: some View {
        VStack(alignment: .leading, spacing: 24) {
            RebuildRecoveryQueue(programme: programme)
            RebuildReadinessCard(session: session, programme: programme)
                .id(session.stableSlotID)
        }
    }

    private var phase: String {
        if session.isTravel { return "Travel" }
        if programme.isRebuild { return "Rebuild" }
        if pos.isDeload && !session.isBonus { return "Deload" }
        return "Block \(pos.blockNumber)"
    }

    private var hero: some View {
        let block = TrainingBlock(programme: programme, week: session.week)
        return VStack(alignment: .leading, spacing: 8) {
            Text("\(phase) · Week \(block.week) of \(block.length)")
                .microLabel()
            // Measure the longest scheduled title too, so a wrap never moves the controls.
            ZStack(alignment: .topLeading) {
                ForEach(plan.days) { day in
                    Text(DayNaming.sanitized(day.name)).hidden()
                }
                Text(DayNaming.sanitized(session.dayName)).accessibilityAddTraits(.isHeader)
            }
            .font(Theme.displayFont(size: Theme.isBento ? 38 : 42)).tracking(Theme.isBento ? -0.6 : -1.5)
            .lineLimit(2).minimumScaleFactor(0.55)
            .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .foregroundStyle(Theme.ink)
    }

    private enum WorkoutChoice: Hashable {
        case day(Int), travel, bonus
    }

    private var workoutKey: String {
        "\(session.stableSlotID)-\(session.isTravel)"
    }

    private var selectedWorkout: WorkoutChoice {
        if session.isTravel { return .travel }
        if session.isBonus { return .bonus }
        return .day(selectedDayIndex)
    }

    private var daySwitcher: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 10) {
                    ForEach(plan.days) { day in
                        workoutPill(.day(day.dayIndex), action: { onSelectDay(day.dayIndex) }) {
                            Text(DayNaming.compactTitle(day.name))
                            if day.resolvedThisWeek {
                                Image(systemName: day.resolvedByTravel ? "airplane" : "checkmark")
                                    .font(.caption.bold())
                                    .foregroundStyle(Theme.isBento && !day.resolvedByTravel ? Theme.sage : Color.primary)
                                    .accessibilityLabel(day.resolvedByTravel ? "Counted travel session" : "Done")
                            } else if day.dayIndex == plan.recommendedDayIndex {
                                Circle().fill(Theme.vermilion).frame(width: 7, height: 7)
                                    .accessibilityLabel("Recommended next")
                            }
                        }
                    }
                    if !programme.isRebuild {
                        workoutPill(.travel, action: { showTravel = true }) {
                            Image(systemName: "airplane")
                            Text("Travel")
                        }
                        .disabled(plan.days.isEmpty) // A post-programme bonus has no scheduled day to mirror.
                        workoutPill(.bonus, action: onBonus) {
                            Image(systemName: "plus")
                            Text("Bonus")
                        }
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
            }
            // The viewport stays inside the safe area. Leave enough scrollable space
            // after Bonus to bring the entire chip clear of the Duo rail.
            .contentMargins(.trailing, outerRestRail ? 64 : 28, for: .scrollContent)
            .frame(maxWidth: .infinity)
            .mask {
                HStack(spacing: 0) {
                    LinearGradient(colors: [.clear, .black], startPoint: .leading, endPoint: .trailing)
                        .frame(width: 10)
                    Color.black
                    LinearGradient(colors: [.black, .clear], startPoint: .leading, endPoint: .trailing)
                        .frame(width: 10)
                }
            }
            .padding(.trailing, outerRestRail ? 44 : 0)
            .onChange(of: selectedWorkout, initial: true) { _, choice in
                proxy.scrollTo(choice, anchor: .center)
            }
        }
    }

    private func workoutPill<Label: View>(_ choice: WorkoutChoice, action: @escaping () -> Void,
                                          @ViewBuilder label: () -> Label) -> some View {
        let selected = choice == selectedWorkout
        let shape = RoundedRectangle(cornerRadius: Theme.isBento ? 24 : 12, style: .continuous)
        let fill = Theme.isBento ? (selected ? Theme.elevated.opacity(0.88) : Theme.card.opacity(0.62)) : (selected ? Theme.ink : .clear)
        let stroke = selected ? (Theme.isBento ? Color.white.opacity(0.36) : .clear) : Theme.hairline
        return Button(action: action) {
            HStack(spacing: 8) { label() }
                .font(.subheadline.weight(.semibold)).lineLimit(1)
                .padding(.horizontal, Theme.isBento ? 15 : 18).padding(.vertical, 12)
                .frame(minHeight: 46, maxHeight: .infinity)
                .foregroundStyle(selected && !Theme.isBento ? Theme.inkForeground : Theme.ink)
                .background(fill, in: shape)
                .overlay(shape.strokeBorder(stroke, lineWidth: Theme.isBento ? 1 : 1 / displayScale))
                .contentShape(shape)
        }
        .buttonStyle(WerkPressStyle())
        .accessibilityAddTraits(selected ? .isSelected : [])
        .id(choice)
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

private extension DayNaming {
    static func compactTitle(_ name: String) -> String {
        let title = sanitized(name)
        return title.components(separatedBy: " — ").first ?? title
    }
}

/// Flat actions shared by the workout and its companion pane.
struct WorkoutActionPill: ViewModifier {
    var primary = false
    @Environment(\.displayScale) private var displayScale

    func body(content: Content) -> some View {
        content
            .frame(minHeight: 44)
            .foregroundStyle(primary ? Theme.inkForeground : Theme.ink)
            .background(primary ? Theme.ink : Theme.actionFill, in: Capsule())
            .overlay {
                if !primary {
                    Capsule().strokeBorder(Theme.actionStroke, lineWidth: Theme.isBento ? 1 : 1 / displayScale)
                }
            }
            .contentShape(Capsule())
    }
}

/// Keep the clock's periodic updates local to the time label.
private struct ElapsedTimeText: View {
    let session: WorkoutSession

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            let elapsed = session.elapsedSeconds(at: context.date)
            Text(Format.duration(elapsed))
                .font(Theme.isBento ? Theme.microLabelFont.monospacedDigit()
                      : Theme.displayFont(size: elapsed >= 3600 ? 26 : 33).monospacedDigit())
                .tracking(Theme.isBento ? 0.6 : -0.6)
                .lineLimit(1).minimumScaleFactor(0.55)
                .transaction { $0.animation = nil }
        }
    }
}

private struct WorkoutTimerRow: View {
    let session: WorkoutSession
    let onPause: () -> Void
    let onResume: () -> Void
    let onFinish: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if Theme.isBento {
                HStack(spacing: 7) {
                    Text(DayNaming.compactTitle(session.dayName)).microLabel(Theme.ink)
                    clock.fixedSize()
                    Spacer(minLength: 0)
                    liftProgress.layoutPriority(1)
                }
                .lineLimit(1).minimumScaleFactor(0.78)
            } else {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 10) {
                        clock
                        Spacer(minLength: 0)
                        controls
                    }
                    VStack(alignment: .leading, spacing: 10) {
                        clock
                        controls
                    }
                }
            }
        }
        .buttonStyle(WerkPressStyle())
        .font(.subheadline.weight(.semibold)).foregroundStyle(Theme.ink)
        .padding(.vertical, 8)
    }

    private var liftProgress: some View {
        let orders = Set(session.sortedLogs.filter { !$0.isWarmup }.map(\.order)).sorted()
        let current = WorkoutFlow.nextSet(in: session).flatMap { orders.firstIndex(of: $0.order) }
        return Group {
            if let current {
                Text("\(current + 1) of \(orders.count) lifts")
            } else {
                Text("No lifts remaining")
            }
        }
        .microLabel()
    }

    private var clock: some View {
        HStack(spacing: 8) {
            Image(systemName: "circle.fill").font(.system(size: 9))
                .foregroundStyle(session.isPaused ? Theme.secondaryText : Theme.vermilion)
                .symbolEffect(.pulse, options: .repeating, isActive: !session.isPaused && !reduceMotion)
                .accessibilityHidden(true)
            if Theme.isBento {
                Text(session.isPaused ? "Paused" : "Live")
                    .microLabel(session.isPaused ? Theme.secondaryText : Theme.accent)
                Text("·").foregroundStyle(Theme.secondaryText)
            }
            ElapsedTimeText(session: session).layoutPriority(1)
        }
    }

    private var controls: some View {
        let canFinish = WorkoutService.canComplete(session)
        return HStack(spacing: 8) {
            Button(action: session.isPaused ? onResume : onPause) {
                HStack(spacing: 4) {
                    Image(systemName: session.isPaused ? "play.fill" : "pause.fill").font(.caption)
                    Text(session.isPaused ? "Resume" : "Pause")
                }
                .padding(.horizontal, 12)
                .modifier(WorkoutActionPill())
            }
            .accessibilityLabel(session.isPaused ? "Resume workout" : "Pause workout")
            Button(action: onFinish) {
                Text("Finish").padding(.horizontal, 13).modifier(WorkoutActionPill(primary: true))
            }
            .disabled(!canFinish)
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
    let number: Int
    let currentSet: SetLog?
    let isNextLift: Bool
    let loggedEarlier: Int
    /// Set on the card holding a replaced lift's logged sets after a mid-session swap: the name of
    /// the lift the remaining sets moved to. Such a card is a record of what was done, so it offers
    /// no slot-wide controls (swap, sets, rest, technique) — those belong to the live card below.
    var replacedBy: String? = nil
    let onSwap: () -> Void
    let onSetCompleted: (SetLog) -> Void
    let onSetUncompleted: (SetLog) -> Void
    var onSetStarted: (SetLog) -> Void = { _ in }
    var onSetInteracted: (SetLog) -> Void = { _ in }
    /// Change this exercise's intensity technique (straight / drop set / rest-pause / AMRAP) — per-exercise,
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

    private var isRebuild: Bool { logs.first?.session?.isRebuild == true && logs.first?.session?.isTravel != true }
    private var isStopped: Bool { isRebuild && (logs.first?.session?.recovery.stoppedOrders.contains(prescription.order) == true) }

    @Environment(\.displayScale) private var displayScale
    @State private var showNotes = false
    @State private var showHowTo = false
    @State private var showHistory = false
    @State private var expanded = false

    private var displayName: String {
        performedTarget?.exerciseName ?? logs.first?.exerciseName ?? prescription.exerciseName
    }

    /// The exercise actually being performed (its id survives a this-session swap, where the logs'
    /// exerciseID differs from the still-original prescription) — the key the history sheet queries by,
    /// matching the "Last" caption and the pre-fetched history map.
    private var performedExerciseID: String {
        performedTarget?.exerciseID ?? logs.first?.exerciseID ?? prescription.exerciseID
    }

    private var performedUnilateral: Bool {
        guard performedExerciseID != prescription.exerciseID else { return prescription.unilateral }
        return ExerciseCatalog.shared.exercise(id: performedExerciseID)?.unilateral ?? prescription.unilateral
    }

    private var performedMetric: SetMetric { performedTarget?.metric ?? prescription.metric }
    private var performedMode: LoadMode { performedTarget?.loadMode ?? prescription.loadMode }
    private var performedUnitCount: Int { performedTarget?.unitCount ?? prescription.unitCount }
    private var performedIncrement: Double {
        guard performedExerciseID != prescription.exerciseID,
              let def = ExerciseCatalog.shared.exercise(id: performedExerciseID) else { return prescription.loadIncrement }
        return ProgrammeFactory.loadIncrement(def: def, units: units)
    }
    private var holdRange: String {
        if performedMetric != prescription.metric, let target = performedTarget {
            return Format.hold(target.prescribedReps)
        }
        return "\(Format.hold(prescription.repMin))–\(Format.hold(prescription.repMax))"
    }

    /// The reusable template may contain a drop set/AMRAP while this concrete session deliberately
    /// suppresses it (notably on deloads). The card must describe the rows the athlete will perform,
    /// not advertise an intensity technique that is absent today.
    private var displayedSpecialSet: SpecialSet {
        let working = logs.filter { !$0.isWarmup }
        return working.contains { $0.specialSet != .none } ? prescription.specialSet : .none
    }

    private var scheme: String {
        // A replaced lift's card describes what was logged on it; the prescription (rep range,
        // rest) may already describe the lift that replaced it.
        if let replacedBy {
            let n = WorkoutService.primarySetCount(in: logs)
            let logged = n > 0 ? "\(n) \(n == 1 ? "set" : "sets") logged" : "Warm-up logged"
            return "\(logged) · swapped to \(replacedBy)"
        }
        // Set-count edits alter today's rows, not the reusable template; reflect those rows here so
        // the header immediately confirms what the coach/card control actually changed.
        let sets = max(1, workingSetCount)
        let side = performedUnilateral ? "/side" : ""
        if performedMetric == .duration {
            return "\(sets) × \(holdRange) hold\(side)"
        }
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
        return "\(sets) × \(reps)\(side)"
    }

    private var targetLoad: String {
        let load = performedTarget?.prescribedLoad ?? prescription.currentLoad
        return Format.load(load, units: units, display: displayUnits,
                           increment: performedIncrement, mode: performedMode)
    }

    private var isCurrentLift: Bool {
        guard let currentSet else { return false }
        return logs.contains { $0 === currentSet }
    }

    private var prescriptionLine: String {
        guard replacedBy == nil else { return scheme }
        let effort = performedTarget.map(WorkoutPreviewMetrics.targetEffort) ?? Format.rir(prescription.currentRIR)
        return "\(scheme) · \(targetLoad) · Target \(effort)"
    }

    private var prescriptionNotes: String {
        var details = [String]()
        if performedUnitCount > 1 { details.append("Weight per hand") }
        details.append("\(prescription.restSeconds)s rest")
        if displayedSpecialSet != .none { details.append(displayedSpecialSet.display) }
        return details.joined(separator: " · ")
    }

    /// Previous performance values, e.g. "80 kg × 8, 8, 8 · 3 days ago".
    /// Compact grammar: a single shared load is shown once with the rep list after it; mixed loads
    /// fall back to load×reps pairs. Capped at 4 sets ("…" marks the rest). Loads run through the
    /// same `Format.load` display-unit/plate-rounding path as the rows below, so a kg programme
    /// viewed in lb reads consistently (and per-hand dumbbell numbers stay per-hand).
    private var lastLine: String? {
        guard let history, !history.lastSets.isEmpty else { return nil }
        func fmt(_ load: Double) -> String {
            Format.load(load, units: units, display: displayUnits,
                        increment: performedIncrement, mode: performedMode)
        }
        let shown = history.lastSets.prefix(4)
        let more = history.lastSets.count > shown.count ? "…" : ""
        // A timed hold reads as a list of hold times ("30s, 30s"), with any added load prefixed once.
        if performedMetric == .duration {
            let holds = shown.map { Format.hold($0.reps) }.joined(separator: ", ") + more
            let load = history.lastSets[0].load > 0 ? "\(fmt(history.lastSets[0].load)) · " : ""
            return "\(load)\(holds) · \(SessionScroll.relativeDay(history.lastDate))"
        }
        let sameLoad = Set(history.lastSets.map(\.load)).count == 1
        let sets = sameLoad
            ? "\(fmt(history.lastSets[0].load)) × " + shown.map { "\($0.reps)" }.joined(separator: ", ") + more
            : shown.map { "\(fmt($0.load))×\($0.reps)" }.joined(separator: ", ") + more
        // Drop ladders are summarised, not spelled out — "+2 drops" instead of a line-busting
        // list of every descending load.
        let drops = history.lastDrops > 0
            ? " · +\(history.lastDrops) drop\(history.lastDrops == 1 ? "" : "s")" : ""
        var rir = ""
        if isRebuild, let last = history.lastSets.last, last.rirIsRecorded {
            rir = " · \(Format.rir(last.rir))"
        }
        return "\(sets)\(drops)\(rir) · \(SessionScroll.relativeDay(history.lastDate))"
    }

    /// The title remains the menu for technique, sets, rest, notes, history and demo.
    private var cardMenu: some View {
        Menu {
            // Informational, so it leads the menu — but only when a demo clip actually ships for this
            // movement (catalog lifts with imported media; never custom "type your own" exercises).
            if ExerciseMedia.hasClip(performedExerciseID) {
                Button { showHowTo = true } label: {
                    Label("How to perform", systemImage: "play.circle")
                }
            }
            // Informational: full past-performance + what it takes to PR.
            Button { showHistory = true } label: {
                Label("Exercise history", systemImage: "chart.xyaxis.line")
            }
            // Everything below changes the slot (its live lift, notes, set count, rest, technique).
            // A replaced lift's card is a finished record, so it keeps only the informational items.
            if replacedBy == nil {
                Button(action: onSwap) {
                    Label("Swap exercise", systemImage: "arrow.left.arrow.right")
                }.disabled(isRebuild && logs.contains(where: \.completed))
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
                        ForEach(setCountChoices, id: \.self) { Text("\($0) \($0 == 1 ? "set" : "sets")").tag($0) }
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
                // (strip the load, no rest), rest-pause (same load, short 15s bursts), or an AMRAP
                // finisher (last set to as many reps as possible). Changing it reshapes today's remaining
                // sets and retunes their rests, and carries into future weeks.
                Menu {
                    Picker("Technique", selection: techniqueBinding) {
                        Text(SpecialSet.none.display).tag(SpecialSet.none)
                        Text(SpecialSet.dropSet.display).tag(SpecialSet.dropSet)
                        Text(SpecialSet.restPause.display).tag(SpecialSet.restPause)
                        Text(SpecialSet.amrapFinisher.display).tag(SpecialSet.amrapFinisher)
                    }
                } label: {
                    Label("Technique: \(displayedSpecialSet.display)", systemImage: "bolt")
                }
                // Available while at least one full set remains. Completed sets are preserved and only
                // the unfinished tail is reshaped, so deciding on rest-pause after set two is safe.
                .disabled(!canConvertTechnique || isRebuild)
            }
        } label: {
            HStack(spacing: 5) {
                Text(displayName)
                    .font(isActive ? Theme.displayFont(size: isCurrentLift ? 27 : 22)
                          : Theme.isBento ? Theme.displayFont(size: 17) : .body.weight(.semibold))
                    .tracking(isActive ? -0.6 : -0.25)
                    .foregroundStyle(Theme.ink)
                    .lineLimit(nil)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                Image(systemName: "chevron.down")
                    .font(.system(size: 10, weight: .semibold)).foregroundStyle(Theme.secondaryText)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(WerkPressStyle())
        .sheet(isPresented: $showNotes) {
            ExerciseNotesSheet(exerciseName: displayName, prescription: prescription, sessionNote: sessionNote)
        }
        .sheet(isPresented: $showHowTo) { ExerciseHowToSheet(exerciseID: performedExerciseID, name: displayName) }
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

    /// Rebuild offers only its phase/recovery allowance. Already logged sets cannot be discarded.
    private var setCountChoices: [Int] {
        let floor = max(1, minimumSetCount)
        let limit: Int
        if isRebuild, let session = logs.first?.session {
            limit = RebuildService.workingSetCount(exerciseID: performedExerciseID, role: prescription.role,
                week: session.week, recoveryLimit: prescription.rebuildSetLimit, readiness: session.recovery.readiness)
        } else {
            limit = 8
        }
        return Array(Set(Array(floor...max(floor, limit)) + [workingSetCount])).sorted()
    }

    /// Re-stamp the whole card whenever completed work changes. The best qualifying set for each
    /// record type retains its badge, and unticking an overtaking set restores the earlier badge.
    private func restampPRs() {
        for candidate in logs where !candidate.isWarmup {
            let status = WorkoutService.recordStatus(
                candidate, among: logs,
                bestHistoricalE1RM: history?.bestE1RM ?? 0,
                bestHistoricalLoad: history?.bestLoad,
                historicalRecordSets: history?.recordSets ?? [])
            candidate.isPR = status.isStrengthPR
            candidate.isLoadMilestone = status.isLoadMilestone
        }
    }

    /// Read the session's target so a one-off swap doesn't show the template's load.
    private var performedTarget: SetLog? { logs.first(where: { !$0.isWarmup }) }

    /// Whether today asks for more than last time (harder, or same load for more reps) — drives the
    /// upward arrow on the preview.
    private var targetProgressed: Bool {
        let target = performedTarget?.prescribedLoad ?? prescription.currentLoad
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

    private var swapButton: some View {
        Button(action: onSwap) {
            HStack(spacing: 5) {
                Image(systemName: "arrow.left.arrow.right")
                Text("Swap")
            }
            .font(.footnote.weight(.semibold))
            .fixedSize().padding(.horizontal, 11)
            .modifier(WorkoutActionPill())
        }
        .buttonStyle(WerkPressStyle())
        .disabled(isRebuild && logs.contains(where: \.completed))
        .accessibilityLabel("Swap \(displayName)")
    }

    private var exerciseNumber: some View {
        Text(String(format: "%02d", number))
            .font(Theme.microLabelFont.monospacedDigit()).tracking(1.1)
            .foregroundStyle(isCurrentLift ? Theme.vermilion : Theme.secondaryText)
            .fixedSize()
    }

    @ViewBuilder private var targetText: some View {
        Text(prescriptionLine).foregroundStyle(Theme.ink)
            .fixedSize(horizontal: false, vertical: true)
        if !isActive && targetProgressed {
            Image(systemName: "arrow.up.right").foregroundStyle(Theme.vermilion)
                .accessibilityLabel("Increased target")
        }
    }

    private var targetLine: some View {
        HStack(alignment: .firstTextBaseline, spacing: 4) {
            targetText
            if performedUnitCount > 1 && replacedBy == nil {
                Spacer(minLength: 2)
                Text("Weight per hand").font(.caption2)
                    .foregroundStyle(Theme.secondaryText).fixedSize()
            }
        }
        .font(.system(size: isActive ? 14 : 13, weight: .medium))
        .tracking(-0.2)
    }

    // A tap brings an untouched lift into focus for out-of-order training.
    // Keep its ledger mounted afterwards, even while alternating exercises.
    private var upcomingLift: some View {
        Button {
            expanded = true
            if let performedTarget { onSetInteracted(performedTarget) }
        } label: {
            VStack(alignment: .leading, spacing: 5) {
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    let index = String(format: "%02d", number)
                    Text(isNextLift ? "Next · \(index)" : index).microLabel().fixedSize()
                    Text(displayName).font(.subheadline.bold()).foregroundStyle(Theme.ink)
                }
                targetLine
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .multilineTextAlignment(.leading)
            .padding(14)
            .bentoCard()
        }
        .buttonStyle(WerkPressStyle())
        .accessibilityHint("Show sets and switch to this lift")
        .padding(.bottom, 12)
    }

    private var exerciseHeader: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            if !isActive { exerciseNumber }
            VStack(alignment: .leading, spacing: 6) {
                if isActive {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        exerciseNumber
                        cardMenu
                        if !Theme.isBento && replacedBy == nil { swapButton }
                    }
                } else {
                    cardMenu
                }
                if Theme.isBento {
                    targetLine
                } else {
                    HStack(alignment: .firstTextBaseline, spacing: 5) {
                        targetText
                    }
                    .font(.subheadline.weight(.medium))
                    if replacedBy == nil {
                        Text(prescriptionNotes).font(.footnote).foregroundStyle(Theme.secondaryText)
                    }
                }
                if let lastLine {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text("Last").microLabel().fixedSize()
                        Text(lastLine).font(.footnote)
                    }
                    .foregroundStyle(Theme.secondaryText)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(Theme.isBento && isActive ? 10 : 0)
                    .background(Theme.isBento && isActive ? Color.black.opacity(0.28) : .clear,
                                in: RoundedRectangle(cornerRadius: 10))
                    .padding(.top, 5)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("Last: \(lastLine)")
                }
                if performedExerciseID == prescription.exerciseID && !prescription.setupNotes.isEmpty {
                    Label(prescription.setupNotes, systemImage: "wrench.and.screwdriver")
                        .font(.footnote).foregroundStyle(Theme.rir)
                }
                if logs.first?.session?.isExtraSession != true, logs.contains(where: \.excludesProgrammeProgression) {
                    Label("Temporary equipment adjustment", systemImage: "suitcase.rolling")
                        .font(.footnote).foregroundStyle(Theme.rir)
                }
                if !sessionNote.wrappedValue.isEmpty {
                    Label(sessionNote.wrappedValue, systemImage: "text.bubble")
                        .font(.footnote).foregroundStyle(Theme.secondaryText)
                }
            }
            .lineSpacing(Theme.isBento ? 1 : 3)
        }
        .monospacedDigit()
    }

    var body: some View {
        if Theme.isBento && isActive && !isRebuild && !isCurrentLift && !expanded
            && replacedBy == nil && !logs.contains(where: \.completed) {
            upcomingLift
        } else {
            fullCard
                .onChange(of: isCurrentLift, initial: true) {
                    if isCurrentLift { expanded = true }
                }
        }
    }

    private var fullCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            exerciseHeader

            if isRebuild, performedTarget != nil {
                HStack {
                    Text("Record actual RIR and pain for each set")
                        .font(.caption).foregroundStyle(Theme.rir)
                    if !isActive && replacedBy == nil { swapButton }
                }
                if logs.contains(where: \.completed) {
                    Text("Swap before logging sets so your completed work stays intact.")
                        .font(.caption).foregroundStyle(Theme.secondaryText)
                }
            }
            if isStopped {
                Label("Stop this exercise for today. Sharp pain or pain ≥4 takes priority over reps.", systemImage: "hand.raised.fill")
                    .font(.subheadline).foregroundStyle(.red)
                if !logs.contains(where: \.completed) {
                    Button(action: onSwap) {
                        Text("Choose a substitute").font(.subheadline.weight(.semibold))
                            .padding(.horizontal, 14)
                            .modifier(WorkoutActionPill())
                    }
                    .buttonStyle(WerkPressStyle())
                } else {
                    Text("Your logged sets are saved. Leave the remaining sets uncompleted and move on.")
                        .font(.caption).foregroundStyle(Theme.secondaryText)
                }
            }
            if isActive {
                setTable
            }
        }
        .padding(.vertical, 16)
        .padding(.horizontal, Theme.isBento && isActive ? 16 : 0)
        .bentoCard(glow: isCurrentLift ? Theme.copper : nil, alignment: .top, enabled: isActive)
        .overlay(alignment: .top) {
            if !Theme.isBento || (!isActive && number > 1) {
                Theme.hairline.frame(height: 1 / displayScale)
            }
        }
        .padding(.bottom, Theme.isBento && isActive ? 14 : 0)
    }

    private var setTable: some View {
        VStack(spacing: 0) {
            if !Theme.isBento { Theme.hairline.frame(height: 1 / displayScale) }
            SetColumns.header(timed: performedMetric == .duration, units: displayUnits)
            ForEach(Array(logs.enumerated()), id: \.element.id) { index, log in
                let joinsPrevious = index > 0 && log.continuesDropCluster(after: logs[index - 1])
                let joinsNext = index + 1 < logs.count && logs[index + 1].continuesDropCluster(after: log)
                if !joinsPrevious { Theme.hairline.frame(height: 1 / displayScale) }
                SetRow(log: log, units: units, displayUnits: displayUnits,
                       loadIncrement: performedIncrement, isActive: isActive && log.session?.isPaused != true
                           && (!isStopped || log.completed || log.sharpPain || (log.painScore ?? 0) >= 4),
                       isCurrent: log === currentSet && log.session?.isPaused != true,
                       workingNumber: loggedEarlier + WorkoutService.primarySetCount(in: Array(logs[...index])),
                       warmupNumber: logs[..<index].filter(\.isWarmup).count + 1,
                       onCompletedWorkingSet: {
                           restampPRs()   // before the row's haptic fires — PR replaces it
                           onSetCompleted(log)
                       },
                       onUncompleted: {
                           restampPRs()
                           onSetUncompleted(log)
                       },
                       onStarted: { onSetStarted(log) },
                       onInteracted: { onSetInteracted(log) },
                       onLoadEdited: { propagateLoad(from: log) },
                       onRepsEdited: { propagateReps(from: log) })
                    .overlay(alignment: .leading) {
                        if joinsPrevious || joinsNext {
                            GeometryReader { proxy in
                                let half = proxy.size.height / 2
                                Rectangle().fill(Theme.isBento ? Theme.copper.opacity(0.64) : Theme.secondaryText.opacity(0.45))
                                    .frame(width: 1.5, height: joinsPrevious && joinsNext ? 2 * half : half)
                                    .offset(y: joinsPrevious ? 0 : half)
                            }
                            .allowsHitTesting(false)
                        }
                    }
                if isRebuild && !log.isWarmup {
                    RebuildSetFeedback(log: log)
                        .onChange(of: log.rir) { restampIfCompleted(log) }
                }
            }
        }
    }

    // Editing a working set fills the change down to the not-yet-completed sets below it and
    // re-derives the drop ladder — logic lives in WorkoutService so it's unit-tested.
    private func propagateLoad(from edited: SetLog) {
        // Weight typed onto a pure-bodyweight lift turns it into an added-load lift (BW → +x).
        WorkoutService.adoptAddedLoad(in: logs, from: edited, prescription: prescription,
                                      fallbackIncrement: performedIncrement > 0 ? performedIncrement : units.smallIncrement)
        WorkoutService.cascadeLoad(in: logs, from: edited, increment: performedIncrement)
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
                          subtitle: "Shown every time you do this exercise.",
                          placeholder: "e.g. seat height 4, narrow grip",
                          text: $prescription.setupNotes, which: .setup, icon: "wrench.and.screwdriver")
                    field(title: "How this session went",
                          subtitle: "Shared with your coach for today’s review only.",
                          placeholder: "e.g. elbow twinged on the last 2 sets",
                          text: $sessionNote, which: .session, icon: "text.bubble")
                }
                .padding(20)
                .werkReadableWidth()
            }
            .background { ThemeCanvas() }
            .navigationTitle(exerciseName)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) { Button("Done") { dismiss() }.bold() }
            }
        }
        .presentationDetents([.medium, .large])
        .preferredColorScheme(Theme.colorScheme)
    }

    @ViewBuilder private func field(title: String, subtitle: String, placeholder: String,
                                    text: Binding<String>, which: Field, icon: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Label(title, systemImage: icon)
                .font(.subheadline.weight(.semibold)).foregroundStyle(Theme.text)
            TextField(placeholder, text: text, axis: .vertical)
                .lineLimit(3...8)
                .focused($focused, equals: which)
                .padding(12)
                .background(Theme.card, in: RoundedRectangle(cornerRadius: 12))
                .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Theme.cardStroke))
            Text(subtitle)
                .font(.footnote).foregroundStyle(Theme.secondaryText).lineSpacing(6)
        }
    }
}

/// Keep headings and inputs aligned even for holds and warm-ups.
private struct SetColumns: Layout {
    private func widths(_ width: CGFloat) -> [CGFloat] {
        let edge = max(44, width * 0.15)
        let available = max(0, width - edge * 2)
        return [edge, available * 0.52, available * 0.48, edge]
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width.flatMap { $0.isFinite ? $0 : nil } ?? 300
        let columns = widths(width)
        let heights = zip(subviews, columns).map { view, column in
            view.sizeThatFits(ProposedViewSize(width: column, height: nil)).height
        }
        return CGSize(width: width, height: heights.max() ?? 0)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX
        for (view, width) in zip(subviews, widths(bounds.width)) {
            view.place(at: CGPoint(x: x + width / 2, y: bounds.midY), anchor: .center,
                       proposal: ProposedViewSize(width: width, height: bounds.height))
            x += width
        }
    }

    @MainActor static func header(timed: Bool, units: Units) -> some View {
        SetColumns {
            Text("Set #")
            Text("Weight (\(units.display.lowercased()))")
            Text(timed ? "Hold" : "Reps")
            Image(systemName: "checkmark").opacity(Theme.isBento ? 0 : 1).accessibilityLabel("Completed")
        }
        .font(.caption.weight(.medium))
        .lineLimit(1).minimumScaleFactor(0.7)
        .foregroundStyle(Theme.secondaryText)
        .frame(minHeight: 38)
    }
}

private struct SetRow: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Bindable var log: SetLog
    let units: Units
    let displayUnits: Units
    let loadIncrement: Double
    let isActive: Bool
    let isCurrent: Bool
    let workingNumber: Int
    /// This warm-up's position among its card's warm-ups. A swapped-in lift's warm-ups follow the
    /// replaced lift's logged sets in the slot, so `setIndex` alone would number them from W2.
    var warmupNumber: Int? = nil
    let onCompletedWorkingSet: () -> Void
    let onUncompleted: () -> Void
    var onStarted: () -> Void = {}
    var onInteracted: () -> Void = {}
    var onLoadEdited: () -> Void = {}
    var onRepsEdited: () -> Void = {}

    // Completion micro-animation state — all local to the row, so celebrating one set never
    // re-renders its siblings (each row already observes only its own log).
    @State private var completionPulse = 0    // bumped ONLY on tick, so untick stays silent
    @State private var rowFlash = false       // one-shot accent wash over the row

    // Timed-hold state (duration metric only). `holding` gates the countdown loop; `holdRemaining`
    // is the live seconds left. @State storage is shared, so the async loop mutates it safely.
    @State private var holding = false
    @State private var holdRemaining = 0
    /// Set when "BW" is tapped, so the weight field appears (focused) to add load to a bodyweight set.
    @State private var addingLoad = false

    @State private var repsFocusRequest = 0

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
        SelectAllNumberField(value: loadField, alignment: .center, textColor: UIColor(rowColour),
                             ledgerSize: digitSize, fieldLabel: "\(log.exerciseName), \(label), weight in \(displayUnits.display)",
                             onBeginEditing: onInteracted, focusOnAppear: addingLoad,
                             onEndEditing: { addingLoad = false })
            .frame(minWidth: 0, maxWidth: .infinity, minHeight: 38)
        #else
        TextField("", value: loadField, format: .number)
            .keyboardType(.decimalPad).multilineTextAlignment(.center)
        #endif
    }

    private var repsField: Binding<Double> {
        Binding(get: { Double(log.actualReps) }, set: { log.enteredReps = Int($0.rounded()) })
    }

    /// Editable hold-target seconds (stored in `actualReps`, which carries seconds for a timed hold).
    private var secondsField: Binding<Double> {
        Binding(get: { Double(max(0, log.actualReps)) },
                set: { log.enteredReps = max(log.isDropContinuation ? 0 : 1, Int($0.rounded())) })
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
                .buttonStyle(WerkPressStyle()).foregroundStyle(Theme.secondaryText)
            } else if log.completed {
                Text(Format.hold(log.actualReps))
                    .font(.title3.weight(.medium).monospacedDigit()).foregroundStyle(Theme.accent)
            } else {
                HStack(spacing: 1) {
                    #if canImport(UIKit)
                    SelectAllNumberField(value: secondsField, decimal: false, blankWhenZero: log.isDropContinuation,
                                         focusRequest: repsFocusRequest, alignment: .right,
                                         textColor: UIColor(Theme.accent), fieldLabel: "\(log.exerciseName), hold duration in seconds",
                                         onBeginEditing: onInteracted).frame(width: 34)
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
                .buttonStyle(WerkPressStyle())
                .foregroundStyle(isActive ? AnyShapeStyle(Theme.accent) : AnyShapeStyle(Theme.secondaryText))
                .disabled(!isActive)
            }
        }
    }

    /// Start the hold countdown from the target seconds. Decrements once a second; at zero it logs the
    /// full hold and completes the set (which starts the rest). @State is shared storage, so the async
    /// loop reads/writes it live; `holding` is the cancel flag (cleared on stop / row disappear).
    private func startHold() {
        guard isActive, !holding, !log.completed else { return }
        if log.needsDropReps { repsFocusRequest += 1; return }
        let target = max(1, log.actualReps)
        holdRemaining = target
        holding = true
        onStarted()
        Task { @MainActor in
            while holding && holdRemaining > 0 {
                try? await Task.sleep(for: .seconds(1))
                guard holding else { return }   // stopped / left the screen
                if log.session?.isPaused == true { continue }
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

    /// The editable reps number uses the same select-all-on-focus bridge as the weight.
    @ViewBuilder private var repsEntry: some View {
        #if canImport(UIKit)
        SelectAllNumberField(value: repsField, decimal: false, blankWhenZero: log.isDropContinuation,
                             focusRequest: repsFocusRequest, alignment: .center,
                             textColor: UIColor(rowColour), ledgerSize: digitSize,
                             fieldLabel: "\(log.exerciseName), \(label), repetitions", onBeginEditing: onInteracted)
            .frame(minWidth: 0, maxWidth: .infinity, minHeight: 38)
        #else
        TextField("", value: $log.enteredReps, format: .number)
            .keyboardType(.numberPad).multilineTextAlignment(.center)
        #endif
    }

    private var digitSize: CGFloat { log.isWarmup ? 15 : isCurrent ? 21 : 18 }
    private var rowColour: Color {
        log.isWarmup || (!isCurrent && !log.completed) ? Theme.secondaryText : Theme.ink
    }

    private var setLabel: some View {
        let continuation = !log.countsForProgression &&
            (log.specialSet == .dropSet || log.specialSet == .restPause || log.specialSet == .myoReps)
        return VStack(spacing: 6) {
            if log.isWarmup || !continuation { Text(log.isWarmup ? label : "\(workingNumber)") }
            if !log.isWarmup && label != "Set" {
                Text(label).font(.system(size: 10, weight: .semibold))
                    .lineLimit(1).minimumScaleFactor(0.75)
                    .foregroundStyle(Theme.secondaryText)
            }
            if log.isPR {
                PRBadge().transition(.scale.combined(with: .opacity))
            } else if log.isLoadMilestone {
                LoadMilestoneBadge().transition(.scale.combined(with: .opacity))
            }
        }
        .animation(reduceMotion ? nil : .spring(response: 0.3, dampingFraction: 0.85),
                   value: log.isPR || log.isLoadMilestone)
    }

    @ViewBuilder private var loadEntry: some View {
        if addingLoad || !WorkoutService.showsBodyweightLabel(log) {
            HStack(spacing: 1) {
                if let sign = loadSign {
                    Text(sign).font(.subheadline.weight(.medium)).fixedSize()
                }
                weightEntry
            }
            .frame(maxWidth: loadSign == nil ? .infinity : 76)
        } else {
            Button { addingLoad = true } label: {
                Text("BW").font(.subheadline.weight(.medium))
                    .frame(minWidth: 44, minHeight: 38).contentShape(Rectangle())
            }
            .buttonStyle(WerkPressStyle())
            .accessibilityLabel("\(log.exerciseName), \(label), bodyweight")
            .accessibilityHint("Double-tap to add weight")
        }
    }

    private func ledgerField<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        let outlined = Theme.isBento && !log.completed && !log.isWarmup
        let shape = RoundedRectangle(cornerRadius: 11, style: .continuous)
        let fill = isCurrent ? Color(red: 0.14, green: 0.11, blue: 0.10).opacity(0.75) : Color.white.opacity(0.04)
        let border = isCurrent ? Theme.accent.opacity(0.55) : Color.white.opacity(0.11)
        return content()
            .frame(maxWidth: .infinity, minHeight: 40)
            .background { if outlined { shape.fill(fill) } }
            .overlay { if outlined { shape.strokeBorder(border, lineWidth: 1).allowsHitTesting(false) } }
            .padding(.horizontal, Theme.isBento ? 7 : 4)
    }

    private var completionButton: some View {
        Button { toggle() } label: {
            Image(systemName: log.completed ? "checkmark.circle.fill" : "circle")
                .font(.system(size: isCurrent ? (Theme.isBento ? 25 : 31) : log.isWarmup ? 19 : 24,
                              weight: log.completed || isCurrent ? .semibold : .light))
                .foregroundStyle(log.completed && Theme.isBento ? Theme.sage : isCurrent ? Theme.vermilion : rowColour)
                .symbolEffect(.bounce, options: .speed(1.5), value: reduceMotion ? 0 : completionPulse)
                .frame(width: 44, height: 44).contentShape(Rectangle())
        }
        .buttonStyle(WerkPressStyle())
        .disabled(!isActive)
        .accessibilityLabel("\(log.exerciseName), \(label) \(log.isWarmup ? "" : String(workingNumber))")
        .accessibilityValue(log.completed ? "Completed" : isCurrent ? "Current set, not completed" : "Upcoming set")
        .accessibilityHint(log.needsDropReps ? "Enter reps before completing this drop" :
            log.completed ? "Mark as incomplete" : "Mark as complete")
    }

    var body: some View {
        SetColumns {
            setLabel
            ledgerField { loadEntry }
            ledgerField {
                if log.metric == .duration {
                    durationControl
                } else {
                    repsEntry
                        .overlay(alignment: .bottom) {
                            if log.needsDropReps && !Theme.isBento {
                                Theme.secondaryText.frame(width: 28, height: 1).padding(.bottom, 5)
                                    .allowsHitTesting(false)
                            }
                        }
                }
            }
            completionButton
        }
        .font(.system(size: digitSize, weight: isCurrent ? .bold : .medium)).monospacedDigit()
        .foregroundStyle(rowColour)
        .frame(minHeight: isCurrent ? 60 : Theme.isBento && log.isWarmup ? 44 : 52)
        .background {
            RoundedRectangle(cornerRadius: Theme.isBento ? 12 : 0)
                .fill(Theme.accent.opacity(rowFlash ? 0.13 : isCurrent ? 0.06 : 0))
                .padding(.vertical, Theme.isBento ? 4 : 0)
        }
        .overlay(alignment: .leading) {
            if isCurrent && !Theme.isBento { Theme.vermilion.frame(width: 2.5).allowsHitTesting(false) }
        }
        .simultaneousGesture(TapGesture().onEnded { if isActive { onInteracted() } })
        .onChange(of: log.actualLoad) { _, _ in onLoadEdited() }
        .onChange(of: log.actualReps) { _, _ in onRepsEdited() }
        .onDisappear { holding = false }   // stop any running hold if the row leaves the screen
    }

    private func toggle() {
        guard isActive else { return }   // can't log sets until the workout is started
        if log.needsDropReps && !log.completed {
            repsFocusRequest += 1
            return
        }
        if holding { stopHold(); return }   // tapping the check mid-hold logs the elapsed time
        #if canImport(UIKit)
        // Ticking a set means you're done typing its numbers — drop the number pad so it stops
        // covering the rest-timer/drop-set bar that slides in underneath. The weight/reps fields are
        // UIKit-backed (no @FocusState to clear), so resign the first responder app-wide.
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
        #endif
        guard log.toggleCompletion() else { return }
        guard log.completed else {
            // Untick: nothing celebratory — revoke any PR stamp and stop the rest timer.
            onUncompleted()
            return
        }
        onCompletedWorkingSet()   // Warm-ups update focus without starting a rest
        celebrate()
    }

    /// The set-completion moment: a quick checkmark bounce, a fading accent wash over the row,
    /// and a haptic — notification-success for a PR, light impact otherwise (the PR haptic REPLACES
    /// the normal one; they never stack). The highlight is switched on without animation with
    /// the tick, then eased back a runloop later — doing both writes in one update would let
    /// SwiftUI coalesce them into no visible change at all.
    private func celebrate() {
        completionPulse += 1
        #if canImport(UIKit)
        if log.isPR {
            UINotificationFeedbackGenerator().notificationOccurred(.success)
        } else if log.isLoadMilestone {
            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        } else {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
        }
        #endif
        guard !reduceMotion else { return }
        rowFlash = true
        Task { @MainActor in
            withAnimation(.easeOut(duration: 0.5)) { rowFlash = false }
        }
    }

    /// Prefix shown before the editable weight for weighted/assisted bodyweight movements
    /// ("+" added on top of bodyweight, "−" assistance removed); nil for plain total loads. A
    /// `.bodyweight` row only shows the field when weight is being added (it becomes `.added`).
    private var loadSign: String? {
        switch log.loadMode {
        case .added, .bodyweight: return "+"
        case .assisted: return "−"
        case .total: return nil
        }
    }

    private var label: String {
        if log.isWarmup { return "W\(warmupNumber ?? log.setIndex + 1)" }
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
            .background(Theme.record, in: Capsule())
    }
}

/// A new hardest external load is useful context, but it is not automatically a strength PR.
private struct LoadMilestoneBadge: View {
    var body: some View {
        Text("LOAD")
            .font(.system(size: 8, weight: .bold))
            .foregroundStyle(Theme.background)
            .fixedSize()
            .padding(.horizontal, 5).padding(.vertical, 2)
            .background(Theme.rir, in: Capsule())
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
                            .foregroundStyle(Theme.text.opacity(0.85))
                            .lineSpacing(6)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(14)
                            .background(Theme.card, in: RoundedRectangle(cornerRadius: 12))
                    }
                }
                .padding(20)
                .werkReadableWidth()
            }
            .background { ThemeCanvas() }
            .navigationTitle(name)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) { Button("Done") { dismiss() }.bold() }
            }
        }
        .presentationDetents([.medium, .large])
        .preferredColorScheme(Theme.colorScheme)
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
    @Environment(\.displayScale) private var displayScale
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
                VStack(alignment: .leading, spacing: 26) {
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
                .werkReadableWidth()
            }
            .background { ThemeCanvas() }
            .navigationTitle(name)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) { Button("Done") { dismiss() }.bold() }
            }
        }
        .presentationDetents([.medium, .large])
        .preferredColorScheme(Theme.colorScheme)
        .task {
            bodyweight = (try? context.fetch(FetchDescriptor<TrainingProfile>()))?.first?.bodyweight ?? 80
            history = WorkoutService.exerciseFullHistory(exerciseID: exerciseID, targetUnit: units, context: context)
        }
    }

    @ViewBuilder private func prBanner(_ h: WorkoutService.ExerciseFullHistory) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Label(h.resetAt == nil ? "Personal best" : "Personal best since reset", systemImage: "trophy.fill")
                .font(.subheadline.weight(.semibold)).foregroundStyle(Theme.isBento ? Theme.record : Theme.accent)
            if let reset = h.resetAt {
                Text("Since \(reset.formatted(date: .abbreviated, time: .omitted)) · earlier workouts remain below")
                    .font(.caption).foregroundStyle(Theme.secondaryText)
            }
            if h.isDuration {
                if h.bestHoldSeconds > 0 {
                    Text("Longest hold: \(Format.hold(h.bestHoldSeconds))\(h.bestHoldLoad > 0 ? " · \(fmt(h.bestHoldLoad))" : "")")
                        .font(.title3.weight(.semibold)).foregroundStyle(Theme.text)
                } else {
                    Text("No completed holds yet.").font(.callout).foregroundStyle(Theme.secondaryText)
                }
            } else if h.bestE1RM > 0 {
                Text("Est. 1RM \(fmtE1RM(h.bestE1RM))")
                    .font(.title3.weight(.semibold)).foregroundStyle(Theme.text)
                if h.recordReps > 0 {
                    Text("from \(fmt(h.recordLoad)) × \(h.recordReps)\(h.recordDate.map { " · \(SessionScroll.relativeDay($0))" } ?? "")")
                        .font(.caption).foregroundStyle(Theme.secondaryText)
                }
                if prescription.day?.programme?.isRebuild != true,
                   let target = WorkoutService.nextLoadMilestone(bestHistoricalLoad: h.bestLoad,
                                                                 prescription: prescription) {
                    Label("Next load milestone: \(fmt(target)) × \(prescription.currentRepTarget)",
                          systemImage: "scalemass.fill")
                        .font(.subheadline.weight(.medium)).foregroundStyle(Theme.accent)
                        .padding(.top, 4)
                }
                if prescription.day?.programme?.isRebuild != true,
                   let target = WorkoutService.loadToBeat(e1RM: h.bestE1RM, reps: prescription.currentRepTarget,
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
                Text("Est. 1RM over time").font(.subheadline.weight(.semibold)).foregroundStyle(Theme.text)
                Chart(points, id: \.date) { p in
                    LineMark(x: .value("Date", p.date), y: .value("e1RM", p.e1rm))
                        .foregroundStyle(Theme.isBento ? Theme.steel : Theme.accent)
                    PointMark(x: .value("Date", p.date), y: .value("e1RM", p.e1rm))
                        .foregroundStyle(Theme.isBento ? Theme.steel : Theme.accent)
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
            Text("\(h.sessions.count) session\(h.sessions.count == 1 ? "" : "s")")
                .font(.subheadline.weight(.semibold)).foregroundStyle(Theme.text)
            ForEach(Array(h.sessions.enumerated()), id: \.offset) { index, s in
                if index > 0 { Theme.hairline.frame(height: 1 / displayScale) }
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 6) {
                        Text(SessionScroll.relativeDay(s.date))
                            .font(.subheadline.weight(.medium)).foregroundStyle(Theme.text)
                        if s.holdsPR { PRBadge() }
                        else if s.holdsLoadMilestone { LoadMilestoneBadge() }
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
                    Text(setsLine(s)).font(.caption.monospaced()).foregroundStyle(Theme.text).lineSpacing(6)
                }
                .padding(.vertical, 6)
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

/// Bottom rest-timer bar with progress, ±15s and skip. Tapping the header (not the buttons) scrolls
/// the exercise list back to the lift being rested for.
private struct RestTimerBar: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var adjustmentCount = 0

    private func adjust(_ seconds: Int) {
        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.22)) {
            timer.add(seconds)
            adjustmentCount += 1
        }
    }

    let timer: RestTimer
    var contentsVisible = true
    var onCollapse: (() -> Void)? = nil
    @Environment(\.displayScale) private var displayScale
    /// Fired when the header row is tapped — scrolls the list back to this rest's exercise.
    var onTap: () -> Void = {}

    var body: some View {
        VStack(spacing: 8) {
            HStack(spacing: 0) {
                Button(action: onTap) {
                    HStack(spacing: 6) {
                        Image(systemName: "timer").foregroundStyle(Theme.vermilion)
                        Text("Rest after \(timer.exerciseName)")
                            .font(.footnote.weight(.semibold))
                            .multilineTextAlignment(.leading).lineLimit(2)
                        Spacer(minLength: 0)
                        Text(timer.label)
                            .font(Theme.isBento ? Theme.heroNumberFont(size: 26) : .display(26, .bold)).monospacedDigit().tracking(-0.8)
                            .foregroundStyle(Theme.vermilion).fixedSize()
                            .contentTransition(reduceMotion ? .identity : .numericText())
                    }
                    .frame(minHeight: 38).contentShape(Rectangle())
                }
                .accessibilityHint("Return to this exercise")
                if let onCollapse {
                    Button(action: onCollapse) {
                        Image(systemName: "chevron.right")
                            .font(.footnote.weight(.semibold)).foregroundStyle(Theme.secondaryText)
                            .frame(width: 36, height: 40).contentShape(Rectangle())
                    }
                    .accessibilityLabel("Collapse to rail")
                }
            }
            if let next = timer.nextPreview {
                Text("Next: \(next)").font(.caption).monospacedDigit()
                    .foregroundStyle(Theme.secondaryText).lineLimit(2)
                    .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                Text("All available sets finished").font(.caption).foregroundStyle(Theme.secondaryText)
            }
            GeometryReader { proxy in
                ZStack(alignment: .leading) {
                    Theme.hairline.frame(height: 1 / displayScale)
                    Theme.vermilion.frame(width: proxy.size.width * timer.remainingFraction, height: 2)
                }
            }
            .frame(height: 2).padding(.top, 3)
            .accessibilityHidden(true)
            HStack(spacing: 0) {
                Button { adjust(-15) } label: { control("−15s") }
                Theme.hairline.frame(width: 1 / displayScale, height: 18)
                Button { adjust(15) } label: { control("+15s") }
                Theme.hairline.frame(width: 1 / displayScale, height: 18)
                Button { timer.skip() } label: { control("Skip").bold() }
            }
            .font(.subheadline.weight(.semibold)).monospacedDigit()
            .sensoryFeedback(.selection, trigger: adjustmentCount)
        }
        .buttonStyle(WerkPressStyle())
        .foregroundStyle(Theme.ink)
        .opacity(contentsVisible ? 1 : 0)
        .padding(.horizontal, 14).padding(.top, 7).padding(.bottom, 3)
        .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 22))
        .padding(.horizontal, 12)
    }

    private func control(_ title: LocalizedStringKey) -> some View {
        Text(title).frame(maxWidth: .infinity, minHeight: 44).contentShape(Rectangle())
    }
}

/// Bottom banner that appears instead of the rest timer when the next set is a no-rest continuation
/// (drop / myo-reps / rest-pause) — a loud visual reminder to keep going rather than wait for a timer.
private struct ContinuationCueBar: View {
    let label: String          // "drop set" / "myo-reps" / "rest-pause"
    let onDismiss: () -> Void

    private var headline: String {
        switch label {
        case "drop set":   return "Drop set next — no rest"
        case "myo-reps":   return "Myo-reps next — no rest"
        case "rest-pause": return "Rest-pause next"
        default:           return "Next set — no rest"
        }
    }

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "arrow.down.circle.fill")
                .font(.title2).foregroundStyle(.orange)
            Text(headline).font(.subheadline.weight(.semibold)).foregroundStyle(Theme.text)
            Spacer()
            Button { onDismiss() } label: {
                Image(systemName: "xmark.circle.fill").font(.title3).foregroundStyle(Theme.secondaryText)
            }
            .buttonStyle(WerkPressStyle())
        }
        .padding(14)
        .werkCard()
        .padding(.horizontal, 16)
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
    @Environment(\.displayScale) private var displayScale
    @State private var celebrate = false
    /// Offers the athlete has answered. Accepted rows stay visible as a receipt; declined ones go.
    /// The summary is transient, so an unanswered offer simply expires with it rather than nagging.
    @State private var accepted: Set<String> = []
    @State private var declined: Set<String> = []

    private var displayUnits: Units { resolvedDisplayUnits(summary.units, override: displayOverrideRaw) }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 26) {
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
                            .foregroundStyle(Theme.isBento ? Theme.record : Theme.accent)
                    }
                    if summary.loadMilestoneCount > 0 {
                        Label(summary.loadMilestoneCount == 1 ? "1 load milestone"
                                                             : "\(summary.loadMilestoneCount) load milestones",
                              systemImage: "scalemass.fill")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(Theme.rir)
                    }

                    VStack(alignment: .leading, spacing: 16) {
                        ForEach(summary.lifts) { lift in
                            if lift.id != summary.lifts.first?.id { Theme.hairline.frame(height: 1 / displayScale) }
                            VStack(alignment: .leading, spacing: 8) {
                                HStack(spacing: 6) {
                                    Text(lift.name).font(.subheadline.weight(.medium)).foregroundStyle(Theme.text)
                                    if lift.isPR { PRBadge() }
                                    else if lift.isLoadMilestone { LoadMilestoneBadge() }
                                }
                                HStack(spacing: 8) {
                                    // What you actually logged this session.
                                    Text("Best: \(bestSetText(lift))")
                                        .font(.caption.monospaced()).foregroundStyle(Theme.text)
                                    Spacer(minLength: 8)
                                    // The arrow marks a higher target.
                                    if lift.progressed {
                                        Image(systemName: "arrow.up.right").font(.caption2).foregroundStyle(Theme.accent)
                                    }
                                    Text(lift.isSessionOnly ? "Today only" : "Next: \(nextText(lift))")
                                        .font(.caption.monospaced())
                                        .foregroundStyle(lift.progressed ? AnyShapeStyle(Theme.accent) : AnyShapeStyle(Theme.secondaryText))
                                }
                            }
                        }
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
                .werkReadableWidth()
            }
            .background { ThemeCanvas() }
            .navigationTitle("\(summary.dayName) · Week \(summary.week)")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) { Button("Done") { dismiss() }.bold() }
            }
        }
        .overlay { if celebrate { ConfettiView() } }
        .preferredColorScheme(Theme.colorScheme)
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
            AtelierSectionHeader(title: "Keep these changes?")
            ForEach(pendingAdjustments) { adjustment in
                VStack(alignment: .leading, spacing: 8) {
                    adjustmentText(adjustment)
                        .font(.subheadline).foregroundStyle(Theme.text)
                        .fixedSize(horizontal: false, vertical: true)
                    if accepted.contains(adjustment.id) {
                        // A receipt, not a disappearing row: accepting and declining used to look
                        // identical, and `apply` can legitimately no-op (already in the template).
                        Label("Updated your plan", systemImage: "checkmark.circle.fill")
                            .font(.caption.weight(.medium)).foregroundStyle(Theme.accent)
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
            Text("Changes apply from your next workout.")
                .font(.footnote).foregroundStyle(Theme.secondaryText)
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

    /// "Best:" value — best logged set this session, shown as load × reps, or a hold time (with any
    /// added load) for a timed exercise.
    private func bestSetText(_ lift: WorkoutService.SessionSummary.Lift) -> String {
        guard lift.bestReps > 0 else { return "—" }
        return metricText(load: lift.bestLoad, value: lift.bestReps, mode: lift.loadMode, metric: lift.metric)
    }

    /// "Next:" value — the target prescribed for next time, formatted like `bestSetText`.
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
        VStack(alignment: .leading, spacing: 8) {
            Text(value).font(.title2.weight(.semibold).monospacedDigit()).foregroundStyle(Theme.text)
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
            Label("Session review", systemImage: "text.bubble")
                .font(.subheadline.weight(.semibold)).foregroundStyle(Theme.accent)
            if reflector.thinking {
                HStack(spacing: 8) {
                    ProgressView().tint(Theme.accent)
                    Text("Reviewing your session…").font(.caption).foregroundStyle(Theme.secondaryText)
                }
            }
            if let text = reflector.reflectionText {
                MarkdownText(markdown: text).font(.callout).lineSpacing(6)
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
        let palette: [Color] = Theme.isBento
            ? [Theme.accent, Theme.steel, Theme.amber, Theme.ink]
            : [Theme.accent, .orange, .pink, .yellow, .mint, .purple, .cyan, .green]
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
    var blankWhenZero = false
    var focusRequest = 0
    var alignment: NSTextAlignment = .right
    var textColor: UIColor = UIColor(Theme.text)
    var ledgerSize: CGFloat? = nil
    var fieldLabel: String = ""
    var onBeginEditing: () -> Void = {}
    /// Take focus as soon as the field appears (it replaced a tapped "BW" label).
    var focusOnAppear: Bool = false
    var onEndEditing: () -> Void = {}

    func makeUIView(context: Context) -> UITextField {
        let field = UITextField()
        field.delegate = context.coordinator
        field.accessibilityLabel = fieldLabel
        field.keyboardType = decimal ? .decimalPad : .numberPad
        field.textAlignment = alignment
        field.textColor = textColor
        field.tintColor = UIColor(Theme.accent)
        field.adjustsFontForContentSizeCategory = true
        let base = UIFont.preferredFont(forTextStyle: .title3)
        field.font = UIFont.monospacedDigitSystemFont(ofSize: base.pointSize, weight: .medium)
        if ledgerSize != nil {
            field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            field.adjustsFontSizeToFitWidth = true
            field.minimumFontSize = 11
        }
        field.setContentHuggingPriority(.required, for: .vertical)
        field.addTarget(context.coordinator, action: #selector(Coordinator.editingChanged(_:)), for: .editingChanged)
        field.text = context.coordinator.string(from: value)
        if focusOnAppear { DispatchQueue.main.async { field.becomeFirstResponder() } }
        return field
    }

    func updateUIView(_ field: UITextField, context: Context) {
        if let ledgerSize {
            let font = UIFont.monospacedDigitSystemFont(ofSize: ledgerSize, weight: ledgerSize > 18 ? .bold : .medium)
            let scaled = UIFontMetrics(forTextStyle: .body).scaledFont(for: font)
            if field.font != scaled { field.font = scaled }
        }
        context.coordinator.value = $value
        context.coordinator.blankWhenZero = blankWhenZero
        field.placeholder = blankWhenZero && Theme.isBento ? "—" : nil
        if context.coordinator.focusRequest != focusRequest {
            context.coordinator.focusRequest = focusRequest
            DispatchQueue.main.async { field.becomeFirstResponder() }
        }
        context.coordinator.onBeginEditing = onBeginEditing
        context.coordinator.onEndEditing = onEndEditing
        field.textColor = textColor
        field.tintColor = UIColor(Theme.accent)
        field.accessibilityLabel = fieldLabel
        // Never overwrite what the user is mid-way through typing — only resync when unfocused, so
        // the value can't jump under the caret (and the plate-rounded display lands on commit).
        if !field.isFirstResponder {
            field.text = context.coordinator.string(from: value)
        }
    }

    func makeCoordinator() -> Coordinator {
        let coordinator = Coordinator(value: $value, fractionDigits: decimal ? 2 : 0,
                                      onBeginEditing: onBeginEditing, onEndEditing: onEndEditing)
        coordinator.blankWhenZero = blankWhenZero
        coordinator.focusRequest = focusRequest
        return coordinator
    }

    final class Coordinator: NSObject, UITextFieldDelegate {
        var value: Binding<Double>
        var blankWhenZero = false
        var focusRequest = 0
        var onBeginEditing: () -> Void
        var onEndEditing: () -> Void
        private let formatter: NumberFormatter

        init(value: Binding<Double>, fractionDigits: Int, onBeginEditing: @escaping () -> Void,
             onEndEditing: @escaping () -> Void) {
            self.value = value
            self.onBeginEditing = onBeginEditing
            self.onEndEditing = onEndEditing
            let f = NumberFormatter()
            f.numberStyle = .decimal
            f.usesGroupingSeparator = false
            f.minimumFractionDigits = 0
            f.maximumFractionDigits = fractionDigits
            formatter = f
            super.init()
        }

        func string(from v: Double) -> String {
            if blankWhenZero && v <= 0 { return "" }
            return formatter.string(from: v as NSNumber) ?? ""
        }

        func textFieldDidBeginEditing(_ field: UITextField) {
            onBeginEditing()
            // Defer to the next runloop so selection sticks after the field finishes focusing.
            DispatchQueue.main.async { field.selectAll(nil) }
        }

        func textFieldDidEndEditing(_ field: UITextField) {
            if blankWhenZero { field.text = string(from: value.wrappedValue) }
            onEndEditing()
        }

        @objc func editingChanged(_ field: UITextField) {
            value.wrappedValue = formatter.number(from: field.text ?? "")?.doubleValue ?? 0
        }
    }
}
#endif
