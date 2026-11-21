import Foundation
import CoreGraphics

/// When the in-progress workout list may be moved programmatically. On a cold launch (first mount in
/// this process) it goes to the last-interacted exercise. On a later remount (background return,
/// rotation, 1↔2 columns) the user's last saved position is reapplied, so they keep their place. The
/// end of a rest, timer ticks and inactive blips never scroll the list: any programmatic scroll can
/// fight the user's finger. A restore that lands mid-gesture waits until the list is idle.
enum WorkoutScrollRestorePolicy {
    enum Event: Equatable {
        case appeared              // list mounted (cold start/relaunch, or a later remount)
        case returnedFromBackground
        case restEnded
    }

    enum ScrollState: Equatable { case idle, interacting, decelerating, animating }
    enum Decision: Equatable { case restore, skip, deferUntilIdle }

    enum Action: Equatable {
        case restoreActiveExercise   // cold launch: go to the last-interacted / next exercise
        case reapplySavedPosition    // remount in a live process: put the list back where the user left it
        case skip
    }

    /// - `hasSavedPosition`: this process already recorded a scroll position for the workout.
    /// - `firstMountInProcess`: the workout's list has never mounted in this process (= cold launch).
    /// - `positionIntact`: the mounted list still holds its own position (no remount happened).
    /// A rest ending never moves the list. A live process never jumps to the active exercise: it keeps
    /// the user's place (reapplying it only if a remount reset the list).
    static func action(for event: Event, hasSavedPosition: Bool, firstMountInProcess: Bool,
                       positionIntact: Bool) -> Action {
        guard event != .restEnded else { return .skip }
        if hasSavedPosition { return positionIntact ? .skip : .reapplySavedPosition }
        return firstMountInProcess && event == .appeared ? .restoreActiveExercise : .skip
    }

    /// Where a saved position can actually be applied: the saved order if it still exists, otherwise nil
    /// (the caller falls back to `.restoreActiveExercise`).
    static func resolvedSavedOrder(_ saved: Int?, availableOrders: [Int]) -> Int? {
        saved.flatMap { availableOrders.contains($0) ? $0 : nil }
    }

    /// True when the list jumped away from the saved position after a foreground return: not the saved
    /// order, and more than one exercise away from it.
    static func listJumped(current: Int?, saved: Int, userScrolling: Bool) -> Bool {
        guard !userScrolling, let current else { return false }
        return current != saved && abs(current - saved) > 1
    }

    /// Only the user's own scrolling may update the remembered position. A hard cut to the top (or any
    /// layout-driven idle) must never overwrite it.
    static func shouldRecordPosition(userScrolled: Bool, state: ScrollState) -> Bool {
        userScrolled && state == .idle
    }

    static let foregroundWindow: TimeInterval = 3
    static let maxForegroundCorrections = 3
    static let foregroundJumpDistance: CGFloat = 150

    /// True when the offset jumped up toward the top shortly after foregrounding with nobody touching
    /// the list: a cause-agnostic signal that the list was reset and should be put back.
    static func isForegroundJump(oldOffset: CGFloat, newOffset: CGFloat, secondsSinceForeground: TimeInterval,
                                 userInteracting: Bool, keyboardUp: Bool, correctionsSoFar: Int) -> Bool {
        guard secondsSinceForeground >= 0, secondsSinceForeground < foregroundWindow,
              !userInteracting, !keyboardUp, correctionsSoFar < maxForegroundCorrections else { return false }
        return oldOffset - newOffset > foregroundJumpDistance || (newOffset < 8 && oldOffset > foregroundJumpDistance)
    }

    static func decision(for scroll: ScrollState) -> Decision {
        scroll == .idle ? .restore : .deferUntilIdle
    }

    /// A restore leaves a `.top` request pinned in `ScrollPosition`. Release it exactly once, after the
    /// programmatic scroll has settled (idle); never before then, and never re-pin afterwards.
    static func shouldReleasePin(awaitingRelease: Bool, scroll: ScrollState) -> Bool {
        awaitingRelease && scroll == .idle
    }
}

/// The topmost visible exercise per workout, persisted so it survives iOS killing the suspended app.
/// Keyed by `WorkoutFlow.workoutID(for:)` (stable across launches).
struct PersistedScrollPositions {
    private struct Entry: Codable, Equatable { var order: Int; var savedAt: Date }

    static let defaultsKey = "workoutScrollPositions.v1"
    static let maxAge: TimeInterval = 36 * 3600
    static let maxEntries = 4

    private let defaults: UserDefaults
    init(defaults: UserDefaults = .standard) { self.defaults = defaults }

    func position(for workoutID: String, now: Date = Date()) -> Int? {
        guard let entry = load()[workoutID], now.timeIntervalSince(entry.savedAt) <= Self.maxAge else { return nil }
        return entry.order
    }

    func save(order: Int, for workoutID: String, now: Date = Date()) {
        var entries = load()
        entries[workoutID] = Entry(order: order, savedAt: now)
        store(Self.pruned(entries, now: now))
    }

    func clear(_ workoutID: String) {
        var entries = load()
        guard entries.removeValue(forKey: workoutID) != nil else { return }
        store(entries)
    }

    private static func pruned(_ entries: [String: Entry], now: Date) -> [String: Entry] {
        let fresh = entries.filter { now.timeIntervalSince($0.value.savedAt) <= maxAge }
        let newest = fresh.sorted { $0.value.savedAt > $1.value.savedAt }.prefix(maxEntries)
        return Dictionary(uniqueKeysWithValues: newest.map { ($0.key, $0.value) })
    }

    private func load() -> [String: Entry] {
        guard let data = defaults.data(forKey: Self.defaultsKey),
              let entries = try? JSONDecoder().decode([String: Entry].self, from: data) else { return [:] }
        return entries
    }

    private func store(_ entries: [String: Entry]) {
        defaults.set(try? JSONEncoder().encode(entries), forKey: Self.defaultsKey)
    }
}

/// One next-set decision for the workout screen, rest notification and every Live Activity surface.
@MainActor
enum WorkoutFlow {
    struct Cue: Equatable {
        var exercise = ""
        var order: Int?
        var setLabel: String?
        var preview: String?
    }

    static func workoutID(for session: WorkoutSession) -> String? {
        session.startedAt.map { "\(session.programmeID).\(session.week).\(session.dayIndex).\($0.timeIntervalSince1970)" }
    }

    /// Restore the last interaction, including a completed final set, rather than advancing to the
    /// next lift when rest expires. Anchor the whole card so its heading and set table stay together.
    static func scrollExerciseOrder(in session: WorkoutSession, availableOrders: [Int]) -> Int? {
        guard session.startedAt != nil, !session.isComplete, !session.isSkipped else { return nil }
        if let order = session.focusedExerciseOrder, availableOrders.contains(order) { return order }
        if let next = nextSet(in: session), availableOrders.contains(next.order) { return next.order }
        return availableOrders.first
    }

    static func resumableSession(in sessions: [WorkoutSession], programmeID: String, week: Int,
                                 countdown: RestCountdown?, now: Date = Date()) -> WorkoutSession? {
        let open = sessions.filter {
            $0.programmeID == programmeID && ($0.week == week || $0.isBonus) && !$0.isComplete && !$0.isSkipped
                && $0.recoveryActivity.isEmpty && $0.startedAt != nil
        }
        if let countdown, countdown.state.restEnd.map({ $0 > (countdown.state.pausedAt ?? now) }) == true,
           let match = open.first(where: { workoutID(for: $0) == countdown.workoutID }) { return match }
        return open.filter { $0.isPaused || Double($0.elapsedSeconds(at: now)) < RestActivityAttributes.maxDuration }
            .max { $0.startedAt! < $1.startedAt! }
    }

    static func hasRestSource(in session: WorkoutSession, order: Int, index: Int, exercise: String) -> Bool {
        !session.isComplete && !session.isSkipped
            && !(session.isRebuild && session.recovery.stoppedOrders.contains(order))
            && session.workingSets(forOrder: order).contains {
                $0.setIndex == index && $0.completed && $0.exerciseName == exercise
            }
    }

    static func nextSet(in session: WorkoutSession) -> SetLog? {
        guard !session.isComplete, !session.isSkipped else { return nil }
        let stopped = session.isRebuild ? Set(session.recovery.stoppedOrders) : []
        let remaining = session.sortedLogs.filter { !$0.isWarmup && !$0.completed && !stopped.contains($0.order) }
        guard let focus = session.focusedExerciseOrder else { return remaining.first }
        // Stay with the lift actually being performed. When finished, move forward from that lift,
        // wrapping back to any earlier unfinished work. Alternating lifts changes focus on each set.
        return remaining.first { $0.order == focus && $0.setIndex >= (session.focusedSetIndex ?? 0) }
            ?? remaining.first { $0.order == focus }
            ?? remaining.first { $0.order > focus }
            ?? remaining.first
    }

    static func cue(in session: WorkoutSession, programme: Programme, displayUnits: Units) -> Cue {
        guard let next = nextSet(in: session) else { return Cue() }
        let working = session.workingSets(forOrder: next.order)
        let numbered = working.filter { $0.countsForProgression || session.isExtraSession }
        let label: String?
        if !next.countsForProgression && !session.isExtraSession {
            switch next.specialSet {
            case .dropSet: label = "Drop set"
            case .restPause: label = "Rest-pause"
            case .myoReps: label = "Myo-reps"
            default: label = nil
            }
        } else if let index = numbered.firstIndex(where: { $0 === next }) {
            label = "Set \(index + 1) of \(numbered.count)"
        } else { label = nil }
        let increment = WorkoutService.loadIncrement(forOrder: next.order, in: session, programme: programme)
        let load = Format.load(next.actualLoad, units: programme.units, display: displayUnits,
                               increment: increment, mode: next.loadMode)
        let reps = next.actualReps > 0 ? next.actualReps : next.prescribedReps
        let amount = next.metric == .duration ? "\(load) · \(Format.hold(reps))" : "\(load) × \(reps)"
        let convention = next.loadMode == .total && next.unitCount > 1 ? " per hand" : ""
        return Cue(exercise: next.exerciseName, order: next.order, setLabel: label,
                   preview: "\(next.exerciseName) · \(amount)\(convention)")
    }

    static func restCue(after completed: SetLog, next: SetLog?) -> RestCue {
        // No remaining working sets means the workout needs no rest.
        guard let next else { return .finished }
        guard next.order == completed.order, next.setIndex > completed.setIndex else { return .full }
        switch next.specialSet {
        case .dropSet where !next.countsForProgression, .myoReps: return .none
        case .restPause where !next.countsForProgression: return .fixed(WorkoutService.restPauseIntraRestSeconds)
        default: return .full
        }
    }

    static func continuationLabel(for next: SetLog?) -> String? {
        guard let next else { return nil }
        switch next.specialSet {
        case .dropSet where !next.countsForProgression: return "drop set"
        case .myoReps: return "myo-reps"
        default: return nil
        }
    }
}

enum RestCue: Equatable {
    case finished
    case full
    case fixed(Int)
    case none
}
