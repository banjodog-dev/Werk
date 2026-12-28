import Foundation
import SwiftData

/// Keep Watch controls live even when Today is off screen or the phone is woken by
/// WatchConnectivity. All mutations use the main context and the same rows as Today.
@MainActor
final class PhoneWorkoutSync {
    static let shared = PhoneWorkoutSync()

    private let bridge = PhoneWatchBridge.shared
    private let timer = RestTimer.shared
    private let activeKey = "werk.watch.activeSession"
    private var active: (session: WorkoutSession, programme: Programme, context: ModelContext)?
    private var latest: WatchWorkoutSnapshot?
    var onEnd: ((WorkoutSession, Bool) -> Bool)?

    func connect(context: ModelContext) {
        bridge.onAction = { [weak self] action in self?.handle(action) }
        bridge.onEffort = { Self.receiveEffort($0, context: context) }
        timer.onCountdownChange = { [weak self] in self?.refresh() }
        if let id = UserDefaults.standard.string(forKey: activeKey),
           let session = (try? context.fetch(FetchDescriptor<WorkoutSession>()))?.first(where: {
               $0.watchSessionID?.uuidString == id && !$0.isComplete && !$0.isSkipped && $0.startedAt != nil
           }),
           session.isPaused || Double(session.elapsedSeconds(at: Date())) < RestActivityAttributes.maxDuration,
           let programme = (try? context.fetch(FetchDescriptor<Programme>()))?.first(where: {
               $0.uuid == session.programmeID && $0.isActive
           }) {
            timer.bind(to: WorkoutFlow.workoutID(for: session))
            bind(session, programme: programme, context: context)
        } else {
            UserDefaults.standard.removeObject(forKey: activeKey)
            bridge.pushSnapshot(nil)
        }
        bridge.activate()
    }

    // The answer can precede endWorkout or follow the clear by hours.
    static func receiveEffort(_ effort: WatchEffort, context: ModelContext) {
        guard let id = UUID(uuidString: effort.sessionID) else { return }
        let query = FetchDescriptor<WorkoutSession>(predicate: #Predicate { $0.watchSessionID == id })
        guard let session = try? context.fetch(query).first, !session.isSkipped,
              let decision = session.effortDecision.receiving(effort, on: .phone, sessionID: id.uuidString)
        else { return }
        session.recordEffort(decision, context: context)
    }

    func bind(_ session: WorkoutSession, programme: Programme, context: ModelContext, launch: Bool = false) {
        guard session.startedAt != nil, !session.isComplete, !session.isSkipped,
              session.isPaused || Double(session.elapsedSeconds(at: Date())) < RestActivityAttributes.maxDuration else { return }
        if session.watchSessionID == nil {
            session.watchSessionID = UUID()  // resuming a workout started before the Watch update
            try? context.save()
        }
        active = (session, programme, context)
        UserDefaults.standard.set(session.watchSessionID?.uuidString, forKey: activeKey)
        refresh(launch: launch)
    }

    func finish(_ session: WorkoutSession, save: Bool) {
        guard session === active?.session else { return }
        active = nil
        latest = nil
        UserDefaults.standard.removeObject(forKey: activeKey)
        bridge.pushSnapshot(nil, save: save && HealthKitManager.shared.savesWorkouts)
    }

    func refresh(launch: Bool = false, force: Bool = false) {
        guard let (session, programme, _) = active, !session.isComplete, !session.isSkipped,
              let id = session.watchSessionID, let started = session.startedAt else { return }
        let row = WorkoutFlow.nextSet(in: session)
        let sequence = session.exerciseSequence
        let rows = row.map { session.workingSets(forOrder: $0.order) } ?? []
        let numbered = rows.filter { $0.countsForProgression || session.isExtraSession }
        let index = row.map { next in numbered.filter { $0.setIndex <= next.setIndex }.count } ?? 0
        let conversion = UnitConvert(stored: programme.units, display: .kg)
        let resting = timer.isActive && timer.belongs(to: WorkoutFlow.workoutID(for: session))
        var snapshot = WatchWorkoutSnapshot(
            sessionID: id.uuidString, workoutName: session.dayName.isEmpty ? "Strength Workout" : session.dayName,
            startedAt: started, isPaused: session.isPaused,
            accumulatedPausedSeconds: session.pauseIntervals.reduce(0) { $0 + $1.duration },
            pausedAt: session.pausedAt,
            exerciseIndex: row.flatMap { sequence.firstIndex(of: $0.order) } ?? 0,
            totalExercises: sequence.count, exerciseName: row?.exerciseName ?? "All sets logged",
            currentSetIndex: max(1, index), totalSets: row == nil ? 0 : max(1, numbered.count),
            targetWeightKg: row.map { conversion.toDisplay($0.actualLoad) },
            targetReps: row.flatMap { $0.actualReps > 0 ? $0.actualReps : nil },
            targetRIR: row.map { Int($0.prescribedRIR.rounded()) }, isTimedExercise: row?.metric == .duration,
            restEndDate: resting ? timer.endDate : nil, restTotalSeconds: resting ? timer.total : nil,
            updatedAt: latest?.updatedAt ?? Date(), setKey: row.map { Self.key($0) }, restID: resting ? timer.restID : nil)
        guard launch || force || snapshot != latest else { return }
        snapshot.updatedAt = Date()
        latest = snapshot
        if launch { bridge.startWatchWorkout(snapshot: snapshot) }
        else { bridge.pushSnapshot(snapshot) }
    }

    private static func key(_ row: SetLog) -> String {
        "\(row.order).\(row.setIndex).\(row.exerciseID)"
    }

    private func handle(_ action: WatchWorkoutAction) {
        if case .requestSync = action {
            if active == nil { bridge.resendCurrentState() }
            else { refresh(force: true) }
            return
        }
        guard let (session, programme, context) = active, session.watchSessionID?.uuidString == action.sessionID,
              !session.isComplete, !session.isSkipped else { return }
        switch action {
        case .pause:
            WorkoutService.pause(session, context: context)
        case .resume:
            WorkoutService.resume(session, context: context)
        case .addRest:
            if timer.belongs(to: WorkoutFlow.workoutID(for: session)) { timer.add(15) }
        case .skipRest:
            if timer.belongs(to: WorkoutFlow.workoutID(for: session)) { timer.skip() }
        case .selectExercise(_, let delta):
            guard delta == 1 || delta == -1, !session.isPaused,
                  let row = WorkoutFlow.nextSet(in: session) else { return }
            let orders = session.exerciseSequence
            guard let current = orders.firstIndex(of: row.order) else { return }
            for distance in 1..<orders.count {
                let order = orders[(current + delta * distance + orders.count) % orders.count]
                if session.isRebuild && session.recovery.stoppedOrders.contains(order) { continue }
                guard let next = session.workingSets(forOrder: order).first(where: { !$0.completed }) else { continue }
                session.focusedExerciseOrder = order
                session.focusedSetIndex = next.setIndex
                break
            }
        case .logSet(_, let weight, let reps):
            guard !session.isPaused, let row = WorkoutFlow.nextSet(in: session),
                  Self.key(row) == latest?.setKey else { refresh(force: true); return }
            let rest = WorkoutService.logWatchSet(row, weightKg: weight, reps: reps, in: session,
                                                  programme: programme, context: context)
            if let rest {
                let card = WorkoutFlow.cue(in: session, programme: programme, displayUnits: programme.units)
                _ = WorkoutFlow.startRest(after: row, in: session, card: card, seconds: rest, timer: timer)
            }
        case .endWorkout, .discardWorkout:
            timer.skip()
            let save: Bool
            if case .endWorkout = action { save = true } else { save = false }
            if save {
                // Travel and Rebuild can defer completion until a later visit to Today.
                session.finishedOnWatch = true
                try? context.save()
            }
            if save && !WorkoutService.canComplete(session) {
                // Never advance an untouched programme slot. Preserve any warm-ups or
                // partial entries so the athlete can review them on iPhone.
                WorkoutService.pause(session, context: context)
                finish(session, save: true)
                return
            }
            if onEnd?(session, save) == true { return }
            if save && (session.isTravel || programme.isRebuild) {
                // The travel disposition and recovery review require an iPhone choice.
                WorkoutService.pause(session, context: context)
                return
            }
            RestActivityController.end()
            if save {
                _ = WorkoutService.complete(session, programme: programme, context: context)
                Task { await HealthKitManager.shared.save(session: session) }
            } else {
                WorkoutService.cancel(session, context: context)
            }
            return
        case .watchRecordingStarted, .watchRecordingEnded, .requestSync, .liveMetrics:
            return
        }
        try? context.save()
        if let id = WorkoutFlow.workoutID(for: session) {
            let card = WorkoutFlow.cue(in: session, programme: programme, displayUnits: programme.units)
            RestActivityController.updateWorking(exercise: card.exercise, setLabel: card.setLabel,
                                                nextSet: card.preview, workoutID: id)
        }
        refresh(force: true)
    }
}

extension WorkoutSession {
    var effortDecision: EffortDecision {
        EffortDecision(finishedOn: finishedOnWatch ? .watch : .phone,
                       answered: effortAnswered, score: effortScore)
    }

    @MainActor
    func recordEffort(_ decision: EffortDecision, context: ModelContext) {
        guard !effortAnswered, decision.answered else { return }
        effortAnswered = true
        finishedOnWatch = decision.finishedOn == .watch
        effortScore = decision.score.map(EffortScale.clamp)
        try? context.save()
        HealthKitManager.shared.applyEffort(for: self)
    }
}

extension WorkoutService {
    static func logWatchSet(_ row: SetLog, weightKg: Double?, reps: Int?, in session: WorkoutSession,
                            programme: Programme, context: ModelContext) -> Int? {
        guard !row.completed, !row.isWarmup, !session.isPaused, (reps ?? row.actualReps) > 0 else { return nil }
        let prescription = prescription(forOrder: row.order, dayIndex: session.dayIndex, in: programme)
        let rows = session.workingSets(forOrder: row.order).filter { $0.exerciseID == row.exerciseID }
        let increment = loadIncrement(forOrder: row.order, in: session, programme: programme)
        let conversion = UnitConvert(stored: programme.units, display: .kg)
        if let weightKg, weightKg.isFinite, weightKg >= 0, weightKg != conversion.toDisplay(row.actualLoad) {
            row.actualLoad = conversion.toStored(weightKg)
            adoptAddedLoad(in: rows, from: row, prescription: prescription, fallbackIncrement: increment)
            cascadeLoad(in: rows, from: row, increment: increment)
        }
        if let reps, reps != row.actualReps {
            row.actualReps = reps
            cascadeReps(in: rows, from: row)
        }
        guard row.toggleCompletion() else { return nil }
        session.focusedExerciseOrder = row.order
        session.focusedSetIndex = row.setIndex
        restampPersonalRecords(in: session, histories: exerciseHistories(for: programme, context: context))
        try? context.save()
        return prescription?.restSeconds ?? 90
    }
}
