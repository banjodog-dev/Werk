import Foundation
import SwiftData

/// One target slot for a travel session — a muscle + role, plus the lift normally trained here (so
/// the designer can keep it when the gym allows). Sendable so it can cross into the async designer.
struct TravelSlot: Sendable {
    let muscle: Muscle
    let role: ExerciseRole
    let preferred: String?
}

/// App-side glue between the pure engine and SwiftData: materialises blueprints, builds each
/// session from current prescription state, and runs auto-progression on completion.
@MainActor
enum WorkoutService {

    /// How a completed travel workout participates in the training calendar. Both choices retain
    /// history, Health and streak credit; only `programmeSlot` closes the scheduled day.
    enum TravelCompletionDisposition: Sendable, Equatable {
        case programmeSlot
        case maintenanceOnly
    }

    // MARK: - Programme creation

    @discardableResult
    static func insert(_ blueprint: ProgrammeBlueprint, into context: ModelContext) -> Programme {
        // Deactivate any existing active programmes.
        let existing = (try? context.fetch(FetchDescriptor<Programme>())) ?? []
        for p in existing { p.isActive = false }

        let programme = draft(blueprint)
        programme.baselineResetAt = BaselineService.resetDate(context: context)
        context.insert(programme)
        try? context.save()
        return programme
    }

    /// A detached graph for reviewing a new programme. No active programme, profile or log changes.
    static func draft(_ blueprint: ProgrammeBlueprint) -> Programme {
        let programme = Programme()
        programme.trainingModeRaw = blueprint.essentials ? "essentials" : "standard"
        programme.title = blueprint.title
        programme.goalRaw = blueprint.goal.rawValue
        programme.splitTypeRaw = blueprint.split.rawValue
        programme.totalWeeks = blueprint.totalWeeks
        programme.accumulationWeeks = blueprint.accumulationWeeks
        programme.daysPerWeek = blueprint.daysPerWeek
        programme.unitsRaw = blueprint.units.rawValue
        programme.includeWarmups = blueprint.includeWarmups
        programme.startDate = Date()
        programme.isActive = true
        programme.loadModelMigrated = true   // built with the current load model; no migration needed

        var days: [TrainingDay] = []
        let dayNames = DayNaming.sanitized(blueprint.days.map(\.name))
        for (i, dayBP) in blueprint.days.enumerated() {
            let day = TrainingDay()
            day.dayIndex = i
            day.name = dayNames[i]
            day.targetMusclesRaw = dayBP.targetMuscles.map(\.rawValue)
            day.programme = programme
            var prescriptions: [ExercisePrescription] = []
            for (j, ex) in dayBP.exercises.enumerated() {
                let p = ExercisePrescription()
                p.order = j
                p.exerciseID = ex.exerciseID
                p.exerciseName = ex.exerciseName
                p.primaryMuscleRaw = ex.primaryMuscle.rawValue
                p.secondaryMusclesRaw = Muscle.encodeList(ex.secondaryMuscles)
                p.roleRaw = ex.role.rawValue
                p.sets = ex.sets
                p.baseSets = ex.sets
                p.repMin = ex.repMin
                p.repMax = ex.repMax
                p.targetRIR = ex.targetRIR
                p.restSeconds = ex.restSeconds
                p.specialSetRaw = ex.specialSet.rawValue
                p.progressionRuleRaw = ex.progressionRule.rawValue
                p.loadIncrement = ex.loadIncrement
                p.loadModeRaw = ex.loadMode.rawValue
                p.bodyweightFactor = ex.bodyweightFactor
                p.loadEstimated = ex.loadEstimated
                p.loadSource = ex.loadSource
                p.unitCount = ex.unitCount
                p.unilateral = ex.unilateral
                p.metricRaw = ex.metric.rawValue
                p.currentLoad = ex.initialLoad
                p.currentRepTarget = ex.repMin
                p.currentRIR = ex.targetRIR
                p.blockStartLoad = ex.initialLoad
                p.day = day
                prescriptions.append(p)
            }
            day.prescriptions = prescriptions
            days.append(day)
        }
        programme.days = days
        return programme
    }

    /// Save the questionnaire as the one authoritative athlete profile. Older builds appended a
    /// second profile on every restart and later screens read an arbitrary `profiles.first`, so a
    /// newly selected goal or equipment list could silently lose to stale data.
    @discardableResult
    static func upsertTrainingProfile(_ input: TrainingInput,
                                      context: ModelContext, save: Bool = true) -> TrainingProfile {
        let profiles = (try? context.fetch(FetchDescriptor<TrainingProfile>())) ?? []
        let profile = profiles.max(by: { $0.createdAt < $1.createdAt }) ?? TrainingProfile()
        if profiles.isEmpty { context.insert(profile) }

        profile.baselineResetAt = profiles.compactMap(\.baselineResetAt).max()
        profile.essentials = input.essentials
        profile.goal = input.goal
        profile.experienceRaw = input.experience.rawValue
        profile.daysPerWeek = input.daysPerWeek
        profile.sessionMinutes = input.sessionMinutes
        profile.units = input.units
        profile.bodyweight = input.bodyweight
        profile.sex = input.sex
        profile.equipment = input.equipment
        profile.injuries = input.injuries
        profile.likes = input.likes
        profile.dislikes = input.dislikes
        profile.includeWarmups = input.includeWarmups
        profile.exerciseRotation = input.exerciseRotation
        profile.createdAt = Date()   // also serves as the last-authoritative questionnaire timestamp

        for duplicate in profiles where duplicate !== profile { context.delete(duplicate) }
        if save { try? context.save() }
        return profile
    }

    /// Collapse profiles left by the former append-on-restart flow before any view asks for
    /// `profiles.first`. The newest profile is the questionnaire the athlete completed most recently.
    static func deduplicateTrainingProfiles(context: ModelContext) {
        let profiles = (try? context.fetch(FetchDescriptor<TrainingProfile>())) ?? []
        guard profiles.count > 1,
              let keeper = profiles.max(by: { $0.createdAt < $1.createdAt }) else { return }
        keeper.baselineResetAt = profiles.compactMap(\.baselineResetAt).max()
        for profile in profiles where profile !== keeper { context.delete(profile) }
        try? context.save()
    }

    /// Seed a newly activated programme from recent exact-exercise history without pretending the
    /// athlete completed another progression step. The weakest qualifying set is converted to the
    /// new rep floor at Week-1 RIR, then capped at the most recent demonstrated displayed load. This
    /// keeps a goal/rep-range change honest and ensures a new block starts no harder than familiar
    /// work the athlete has actually performed.
    @discardableResult
    static func seedNewProgrammeLoadsFromHistory(_ programme: Programme,
                                                 context: ModelContext) -> Int {
        var descriptor = FetchDescriptor<WorkoutSession>(
            predicate: #Predicate { $0.isComplete && !$0.isTravel && !$0.isBonus },
            sortBy: [SortDescriptor(\WorkoutSession.date, order: .reverse)]
        )
        descriptor.relationshipKeyPathsForPrefetching = [\WorkoutSession.setLogs]
        let cutoff = BaselineService.resetDate(context: context) ?? .distantPast
        let sessions = ((try? context.fetch(descriptor)) ?? []).filter { $0.date >= cutoff }
        let programmes = (try? context.fetch(FetchDescriptor<Programme>())) ?? []
        var programmeByID: [String: Programme] = [:]
        for source in programmes { programmeByID[source.uuid] = source }
        let targetBodyweight = currentBodyweight(context: context)
        let weekOne = programme.position(week: 1)
        let targetRIR = Periodization.targetRIR(at: weekOne)
        var seeded = 0

        for day in programme.sortedDays {
            for p in day.sortedPrescriptions where !p.oneOff
                && p.loadSource == .coldStartEstimate && p.metric == .reps {
                for session in sessions where session.programmeID != programme.uuid {
                    // Unit metadata belongs to the archived source programme. Unknown/deleted source
                    // metadata is deliberately skipped rather than guessing kg vs lb.
                    guard let sourceProgramme = programmeByID[session.programmeID] else { continue }
                    let sourcePosition = sourceProgramme.position(week: session.week)
                    guard !sourcePosition.isDeload else { continue }

                    let rows = session.sortedLogs.filter {
                        $0.exerciseID == p.exerciseID && !$0.isWarmup && $0.completed
                            && $0.actualReps > 0 && $0.countsForProgression
                            && !$0.excludesProgrammeProgression && $0.metric == .reps
                    }
                    guard !rows.isEmpty, let recent = representativeLoad(rows) else { continue }

                    let conversion = UnitConvert(stored: sourceProgramme.units, display: programme.units)
                    let targetCapacityReps = max(1, p.repMin + Int(ceil(targetRIR)))
                    let safeLoads = rows.compactMap { log -> Double? in
                        let e1RM = conversion.toDisplay(log.e1RM)
                        guard e1RM > 0 else { return nil }
                        let effective = Estimators.loadFor(e1RM: e1RM, reps: targetCapacityReps)
                        let combined = p.loadMode.displayed(
                            forEffective: effective, bodyweight: targetBodyweight,
                            factor: p.bodyweightFactor)
                        return max(0, combined / Double(max(1, p.unitCount)))
                    }
                    guard !safeLoads.isEmpty else { continue }

                    let increment = p.loadIncrement > 0 ? p.loadIncrement : programme.units.smallIncrement
                    let recentInTargetUnits = conversion.toDisplay(recent)
                    let raw: Double
                    let rounded: Double
                    switch p.loadMode {
                    case .total, .added:
                        // Smaller external load is easier.
                        raw = min(recentInTargetUnits, safeLoads.min() ?? recentInTargetUnits)
                        rounded = (raw / increment).rounded(.down) * increment
                    case .assisted:
                        // More assistance is easier.
                        raw = max(recentInTargetUnits, safeLoads.max() ?? recentInTargetUnits)
                        rounded = (raw / increment).rounded(.up) * increment
                    case .bodyweight:
                        continue
                    }

                    let seed: Double
                    switch p.loadMode {
                    case .total: seed = raw > 0 ? max(increment, rounded) : 0
                    case .added: seed = rounded < increment ? 0 : rounded
                    case .assisted: seed = max(0, rounded)
                    case .bodyweight: seed = 0
                    }
                    p.currentLoad = seed
                    p.blockStartLoad = seed
                    p.currentRepTarget = p.repMin
                    p.currentRIR = targetRIR
                    p.loadEstimated = false
                    p.loadSource = .historySeed
                    seeded += 1
                    break
                }
            }
        }
        if seeded > 0 { try? context.save() }
        BaselineService.seedEstimates(programme: programme, context: context)
        return seeded
    }

    // MARK: - Scheduling

    /// A single day's standing within the current training week — drives the day picker.
    struct DaySchedule: Identifiable, Sendable {
        var id: Int { dayIndex }
        let dayIndex: Int
        let name: String
        let resolvedThisWeek: Bool   // already completed or skipped this week
        let resolvedByTravel: Bool   // resolved this week only by a travel session counted to the slot
        let lastCompleted: Date?     // most recent real completion of this day, any week
    }

    /// The training week the user is on plus every day's status, so they can train the recommended
    /// next session or jump to any other day in the week.
    struct WeekPlan: Sendable {
        let week: Int
        let recommendedDayIndex: Int
        let days: [DaySchedule]
    }

    /// A training week that was already under way before the current Monday and still has open
    /// slots. The UI uses the stable id to remember "continue this week" for one calendar week,
    /// then may ask again after the next Monday if it is still unfinished.
    struct WeekCarryover: Identifiable, Sendable {
        let id: String
        let week: Int
        let nextWeek: Int
        let remainingDayIndices: [Int]
        let remainingNames: [String]
        let isDeload: Bool
    }

    /// Build the current-week plan. Returns nil once the programme is finished.
    static func weekPlan(for programme: Programme, context: ModelContext) -> WeekPlan? {
        let next = nextUp(for: programme, context: context)
        guard next.week <= programme.totalWeeks else { return nil }

        let id = programme.uuid
        let sessions = (try? context.fetch(FetchDescriptor<WorkoutSession>(
            predicate: #Predicate { $0.programmeID == id }))) ?? []

        let days = programme.sortedDays.map { day -> DaySchedule in
            let resolvers = sessions.filter {
                $0.dayIndex == day.dayIndex && $0.week == next.week && resolvesProgrammeSlot($0)
            }
            let resolved = !resolvers.isEmpty
            // Only a ✈︎ if every session that resolved this day was a travel session — a real
            // session for the same day still earns the normal ✓.
            let byTravel = resolved && resolvers.allSatisfy(\.isTravel)
            let lastDone = sessions
                .filter { $0.dayIndex == day.dayIndex && $0.isComplete && !$0.isTravel && !$0.isBonus }
                .map(\.date).max()
            return DaySchedule(dayIndex: day.dayIndex, name: day.name,
                               resolvedThisWeek: resolved, resolvedByTravel: byTravel, lastCompleted: lastDone)
        }
        // Recommend the lowest day not yet done this week (robust to training out of order); fall
        // back to the count-based next day if somehow all are resolved.
        let recommended = days.first { !$0.resolvedThisWeek }?.dayIndex ?? next.dayIndex
        return WeekPlan(week: next.week, recommendedDayIndex: recommended, days: days)
    }

    /// Detect an unfinished training week crossing a Monday boundary. Programme weeks remain
    /// completion-driven; this only powers an explicit choice to continue or close the carryover.
    /// A week with no materialised/resolved session has not actually begun and is never called late.
    static func calendarCarryover(for programme: Programme, plan: WeekPlan, context: ModelContext,
                                  now: Date = Date(), calendar sourceCalendar: Calendar = .current)
        -> WeekCarryover? {
        guard !programme.isEssentials else { return nil }
        let remaining = plan.days.filter { !$0.resolvedThisWeek }
        guard !remaining.isEmpty else { return nil }

        var calendar = sourceCalendar
        calendar.firstWeekday = 2             // Monday
        calendar.minimumDaysInFirstWeek = 4   // ISO-style week boundary
        guard let currentWeekStart = calendar.dateInterval(of: .weekOfYear, for: now)?.start else {
            return nil
        }

        let id = programme.uuid
        let trainingWeek = plan.week
        let validDays = Set(programme.sortedDays.map(\.dayIndex))
        let sessions = ((try? context.fetch(FetchDescriptor<WorkoutSession>(
            predicate: #Predicate { $0.programmeID == id && $0.week == trainingWeek }))) ?? [])
            .filter { validDays.contains($0.dayIndex) }
        guard let beganAt = sessions.map(\.date).min(), beganAt < currentWeekStart else { return nil }

        let calendarYear = calendar.component(.yearForWeekOfYear, from: currentWeekStart)
        let calendarWeek = calendar.component(.weekOfYear, from: currentWeekStart)
        return WeekCarryover(
            id: "\(programme.uuid)-training-\(plan.week)-calendar-\(calendarYear)-\(calendarWeek)",
            week: plan.week, nextWeek: plan.week + 1,
            remainingDayIndices: remaining.map(\.dayIndex),
            remainingNames: remaining.map(\.name),
            isDeload: programme.position(week: plan.week).isDeload)
    }

    /// The next (week, dayIndex) to train, derived from *resolved* (completed OR skipped) session
    /// count. Schedule follows training order, not the calendar — missed days never drop a
    /// session, they just shift everything later, and an explicit skip advances past one.
    static func nextUp(for programme: Programme, context: ModelContext) -> (week: Int, dayIndex: Int) {
        let id = programme.uuid
        let descriptor = FetchDescriptor<WorkoutSession>(
            predicate: #Predicate { $0.programmeID == id && ($0.isComplete || $0.isSkipped) }
        )
        let resolved = ((try? context.fetch(descriptor)) ?? []).filter(resolvesProgrammeSlot)
        // Next up = the first (week, day) slot with NO resolved session, scanned in training order.
        // Keying off the SET of resolved slots (not a raw count) makes the schedule robust: a
        // duplicate completion, an extra travel session, or training out of order can't shift the
        // rotation — only whether a slot is done matters, not how many times. (The old count-based
        // `count % daysPerWeek` silently jumped a day forward for every stray resolved session.)
        let doneSlots = Set(resolved.map { slotKey(week: $0.week, dayIndex: $0.dayIndex) })
        let dayCount = max(1, programme.sortedDays.count)
        let maxWeek = max(1, programme.totalWeeks)
        for week in 1...maxWeek {
            for day in 0..<dayCount where !doneSlots.contains(slotKey(week: week, dayIndex: day)) {
                return (week: week, dayIndex: day)
            }
        }
        return (week: maxWeek + 1, dayIndex: 0)   // every slot resolved → programme complete
    }

    /// Stable key for a (week, dayIndex) training slot. `dayIndex` is small (< 1000), so this packs
    /// both into one Int without collisions.
    private static func slotKey(week: Int, dayIndex: Int) -> Int { week * 1000 + dayIndex }

    /// One source of truth for schedule resolution. Maintenance-only travel sessions remain real,
    /// completed history, but deliberately leave their programme slot open.
    nonisolated static func resolvesProgrammeSlot(_ session: WorkoutSession) -> Bool {
        !session.isBonus && (session.isSkipped || (session.isComplete && session.countsTowardProgrammeWeek))
    }

    /// Collapse duplicate Programme records that share a `uuid`. SwiftData + CloudKit can materialise
    /// the same logical programme as TWO @Model objects — e.g. after a reinstall, a restore, or a sync
    /// race — both flagged active. Left alone they drift: progression and swaps land on one copy while
    /// the UI's `activePrograms.first` nondeterministically returns the other, which surfaced as a day
    /// "reverting" to a pre-swap exercise at frozen cold-start seeds with a stale RIR (the Legs B bug).
    /// Keeps the most-trained copy per uuid (fewest cold-start estimates, then highest cumulative load)
    /// and deletes the rest; sessions link by the shared uuid STRING, so they stay valid against the
    /// survivor (deleting a copy only cascades its own duplicate days/prescriptions). Also collapses
    /// exact-duplicate sessions. Idempotent and self-healing — safe to run on every launch.
    static func deduplicateProgrammes(context: ModelContext) {
        let all = (try? context.fetch(FetchDescriptor<Programme>())) ?? []
        let groups = Dictionary(grouping: all, by: \.uuid)
        var deleted: [String] = []
        for (_, dups) in groups where dups.count > 1 {
            let keep = preferredProgramme(in: dups) ?? dups[0]
            for p in dups where p !== keep { deleted.append("\(p.persistentModelID)"); context.delete(p) }
        }
        if !deleted.isEmpty { try? context.save() }
        LifecycleLog.log("dedup programmes: \(all.count) fetched, \(groups.count) uuids, deleted \(deleted.count)\(deleted.isEmpty ? "" : ": " + deleted.joined(separator: ", "))")
        deduplicateSessions(context: context)   // CloudKit can duplicate sessions independently
    }

    /// How "trained" a programme copy is, for picking the survivor among duplicates: the count of
    /// prescriptions past their cold-start estimate (calibrated after real work), then cumulative load.
    /// Template revision wins first: a future-weeks swap may land on an uncalibrated lift, which must
    /// not lose to a stale copy that still holds the old, trained one.
    static func survivorRank(_ p: Programme) -> (Int, Int, Double) {
        let (trained, load) = trainedRank(p)
        return (p.templateRevision, trained, load)
    }

    /// The copy the UI should hold and `deduplicateProgrammes` keeps: highest `survivorRank`, with a
    /// deterministic tie-break (smallest persistentModelID string) so the held copy is never the one deleted.
    static func preferredProgramme(in programmes: [Programme]) -> Programme? {
        let ranked = programmes.map { (programme: $0, rank: survivorRank($0), id: String(describing: $0.persistentModelID)) }
        return ranked.max { a, b in
            if a.rank != b.rank { return a.rank < b.rank }
            return a.id > b.id
        }?.programme
    }

    private static func trainedRank(_ p: Programme) -> (Int, Double) {
        var trained = 0
        var load = 0.0
        for day in p.sortedDays {
            for rx in day.sortedPrescriptions {
                if !rx.loadEstimated { trained += 1 }
                load += rx.currentLoad
            }
        }
        return (trained, load)
    }

    /// Remove exact-duplicate sessions (same programme slot + timestamp + logged-set count) left by a
    /// sync race, keeping the copy with the most completed sets. Conservative: two sessions for the
    /// same slot with a DIFFERENT date or set count are distinct work (a legit re-do), never merged.
    static func deduplicateSessions(context: ModelContext) {
        let all = (try? context.fetch(FetchDescriptor<WorkoutSession>())) ?? []
        var deleted: [String] = []

        // First group only on scalar columns. The old implementation touched `setLogs` for every
        // historical session on every launch merely to construct a key; with CloudKit-backed faults
        // that could stall the first screen for many seconds. Relationships are now materialised only
        // for the rare timestamp/slot collision that could actually be a duplicate.
        let candidates = Dictionary(grouping: all.filter { $0.recoveryActivity.isEmpty }) { session in
            "\(session.programmeID)|\(session.week)|\(session.dayIndex)|\(Int(session.date.timeIntervalSince1970))|\(session.isComplete)"
        }
        for group in candidates.values where group.count > 1 {
            var seenBySetCount: [Int: WorkoutSession] = [:]
            // Stable order so ties keep the same copy on every run and device.
            let ordered = group.sorted { String(describing: $0.persistentModelID) < String(describing: $1.persistentModelID) }
            for session in ordered {
                let setCount = (session.setLogs ?? []).count
                if let kept = seenBySetCount[setCount] {
                    let keptDone = (kept.setLogs ?? []).filter(\.completed).count
                    let sessionDone = (session.setLogs ?? []).filter(\.completed).count
                    if sessionDone > keptDone {
                        deleted.append("\(kept.persistentModelID)")
                        context.delete(kept)
                        seenBySetCount[setCount] = session
                    } else {
                        deleted.append("\(session.persistentModelID)")
                        context.delete(session)
                    }
                } else {
                    seenBySetCount[setCount] = session
                }
            }
        }
        if !deleted.isEmpty { try? context.save() }
        LifecycleLog.log("dedup sessions: \(all.count) fetched, \(candidates.values.filter { $0.count > 1 }.count) colliding, deleted \(deleted.count)\(deleted.isEmpty ? "" : ": " + deleted.joined(separator: ", "))")
    }

    /// Backfill: an older AI-designed programme may have stored the *requested* days/week while
    /// Claude actually produced a different number of days, leaving `daysPerWeek` out of step with
    /// the real schedule. The scheduler now keys off the day count directly, so this only realigns
    /// the displayed "days/week". Idempotent; safe to run on every load.
    static func normalizeDayCount(_ programme: Programme, context: ModelContext) {
        let actual = programme.sortedDays.count
        guard actual > 0, programme.daysPerWeek != actual else { return }
        programme.daysPerWeek = actual
        try? context.save()
    }

    /// Backfill: AI-designed programmes could store a template key ("fullBodyA") as the day title,
    /// which every session built from that day then copied. Rewrites those days and sessions to the
    /// display title; a session takes its day's repaired name (same programme + dayIndex, same kind)
    /// so "upper" on the second upper day becomes "Upper B". Template structure is unchanged, so
    /// `templateRevision` is left alone. Idempotent; saves only when something changed.
    static func repairDayNames(context: ModelContext) {
        var changed = 0
        var dayNames: [String: String] = [:]   // "programmeID|dayIndex" → repaired day title
        for programme in (try? context.fetch(FetchDescriptor<Programme>())) ?? [] {
            let days = programme.allDays
            let names = DayNaming.sanitized(days.map(\.name))
            for (day, name) in zip(days, names) {
                if day.name != name { day.name = name; changed += 1 }
                dayNames["\(programme.uuid)|\(day.dayIndex)"] = name
            }
        }
        for session in (try? context.fetch(FetchDescriptor<WorkoutSession>())) ?? []
        where DayNaming.isRawKey(session.dayName) {
            let dayName = dayNames["\(session.programmeID)|\(session.dayIndex)"]
            session.dayName = dayName.flatMap { DayNaming.kindTitle($0) == DayNaming.kindTitle(session.dayName) ? $0 : nil }
                ?? DayNaming.sanitized(session.dayName)
            changed += 1
        }
        guard changed > 0 else { return }
        try? context.save()
        LifecycleLog.log("repaired \(changed) raw day names")
    }

    /// Delete orphaned in-progress sessions: ones for a (week, day) slot that is ALREADY resolved by
    /// a completed/skipped session, AND with nothing logged. These are leftovers from opening Today
    /// on a day that got completed elsewhere, or from the old count-based scheduler churning ahead —
    /// pure cruft that holds no training data. Never touches resolved sessions or a session with any
    /// completed set. Idempotent; safe on every load.
    static func pruneOrphanedSessions(_ programme: Programme, context: ModelContext) {
        let id = programme.uuid
        let all = (try? context.fetch(FetchDescriptor<WorkoutSession>(
            predicate: #Predicate { $0.programmeID == id }))) ?? []
        let resolvedSlots = Set(all.filter(resolvesProgrammeSlot)
            .map { slotKey(week: $0.week, dayIndex: $0.dayIndex) })
        var removed = 0
        for s in all where !s.isComplete && !s.isSkipped {
            guard resolvedSlots.contains(slotKey(week: s.week, dayIndex: s.dayIndex)),
                  !(s.setLogs ?? []).contains(where: { $0.completed }) else { continue }
            context.delete(s)
            removed += 1
        }
        if removed > 0 { try? context.save() }
    }

    /// Find or create the session for a (week, dayIndex). Reuses an in-progress one if present.
    /// When a fresh session is built after a layoff, applies a gap-aware re-entry first.
    static func session(for programme: Programme, week: Int, dayIndex: Int, context: ModelContext) -> WorkoutSession? {
        guard let day = programme.sortedDays.first(where: { $0.dayIndex == dayIndex }) else { return nil }
        let id = programme.uuid
        let descriptor = FetchDescriptor<WorkoutSession>(
            predicate: #Predicate { $0.programmeID == id && $0.week == week && $0.dayIndex == dayIndex && !$0.isComplete && !$0.isSkipped }
        )
        if let existing = try? context.fetch(descriptor).first {
            RebuildService.refreshPlanIfNeeded(existing, programme: programme, context: context)
            return existing
        }

        let reentry = applyReentryIfNeeded(programme: programme, context: context)
        let session = build(day: day, programme: programme, week: week, context: context)
        if reentry.applied {
            session.isReentry = true
            session.reentryGapDays = reentry.gapDays
            session.reentryPercent = reentry.percent
            try? context.save()
        }
        return session
    }

    /// Start the overall workout timer for a session (no-op if already started).
    static func start(_ session: WorkoutSession, context: ModelContext) {
        guard session.startedAt == nil, !session.isComplete, !session.isSkipped,
              RebuildService.canStart(session) else { return }
        let now = Date()
        // Earlier versions prefilled drops on already staged workouts. Before the first
        // start the ledger was never editable. Leave resumed sessions and history intact.
        for row in session.sortedLogs where row.isDropContinuation && !row.completed && row.prescribedReps > 0 {
            if row.actualReps == row.prescribedReps { row.actualReps = 0 }
            row.prescribedReps = 0
        }
        session.watchSessionID = UUID()
        session.startedAt = now
        // Stamp the actual training day. `date` defaults to when the session row was first built
        // (which can be days earlier, when you first opened Today), so History/"last done" would
        // otherwise show the wrong day. Set it when the workout actually starts.
        session.date = now
        try? context.save()
    }

    static func pause(_ session: WorkoutSession, context: ModelContext, now: Date = Date()) {
        guard let start = session.startedAt, !session.isComplete, !session.isSkipped,
              session.pausedAt == nil else { return }
        session.pausedAt = max(start, now)
        try? context.save()
        syncClock(session, now: now)
    }

    static func resume(_ session: WorkoutSession, context: ModelContext, now: Date = Date()) {
        guard session.startedAt != nil, session.isPaused else { return }
        session.endPause(at: now)
        try? context.save()
        syncClock(session, now: now)
    }

    private static func syncClock(_ session: WorkoutSession, now: Date) {
        guard let workoutID = WorkoutFlow.workoutID(for: session), let start = session.elapsedTimerStart else { return }
        RestActivityController.updateClock(workoutID: workoutID, elapsedStart: start,
                                           pausedAt: session.pausedAt, now: now)
        PhoneWorkoutSync.shared.refresh()
    }

    /// Skip the current session: advance the sequence without logging or progressing any lifts.
    static func skip(_ session: WorkoutSession, programme: Programme, context: ModelContext) {
        PhoneWorkoutSync.shared.finish(session, save: false)
        advanceWithoutPerformanceIfCurrent(session, programme: programme, context: context)
        clearOneOffs(programmeID: session.programmeID, dayIndex: session.dayIndex, context: context)
        session.countsTowardProgrammeWeek = !session.isBonus
        session.isSkipped = true
        try? context.save()
    }

    /// Resolve every still-open slot in one training week after the athlete explicitly chooses to
    /// move on. Existing in-progress rows are retained on the skipped record; untouched slots get a
    /// lightweight session marker. Each day's standing prescription advances structurally (RIR,
    /// deload/new-block transition) without earning any performance progression.
    @discardableResult
    static func skipRemainingWeek(programme: Programme, week: Int, context: ModelContext) -> Int {
        let id = programme.uuid
        let all = (try? context.fetch(FetchDescriptor<WorkoutSession>(
            predicate: #Predicate { $0.programmeID == id && $0.week == week }))) ?? []
        let resolvedDays = Set(all.filter(resolvesProgrammeSlot).map(\.dayIndex))
        var skipped = 0

        for day in programme.sortedDays where !resolvedDays.contains(day.dayIndex) {
            let open = all.filter {
                $0.dayIndex == day.dayIndex && !$0.isComplete && !$0.isSkipped
            }
            let session: WorkoutSession
            if let existing = open.first(where: { $0.startedAt != nil || $0.sortedLogs.contains(where: \.completed) })
                ?? open.first {
                session = existing
            } else {
                let pos = programme.position(week: week)
                let marker = WorkoutSession()
                marker.date = Date()
                marker.week = week
                marker.blockNumber = pos.blockNumber
                marker.dayIndex = day.dayIndex
                marker.dayName = day.name
                marker.programmeID = programme.uuid
                context.insert(marker)
                session = marker
            }
            PhoneWorkoutSync.shared.finish(session, save: false)
            advanceWithoutPerformanceIfCurrent(session, programme: programme, context: context)
            clearOneOffs(programmeID: programme.uuid, dayIndex: day.dayIndex, context: context)
            session.isSkipped = true
            skipped += 1
        }
        try? context.save()
        pruneOrphanedSessions(programme, context: context)
        return skipped
    }

    /// Cancel an in-progress session: discard it (and its set logs) entirely without advancing
    /// the sequence. The same workout comes back fresh next time — nothing logged or progressed.
    static func cancel(_ session: WorkoutSession, context: ModelContext) {
        PhoneWorkoutSync.shared.finish(session, save: false)
        clearOneOffs(programmeID: session.programmeID, dayIndex: session.dayIndex, context: context)
        context.delete(session)
        try? context.save()
    }

    /// Permanently erase a past (resolved) session from history — for cleaning up a mistaken
    /// "complete". Removes it and its set logs (cascade). Because scheduling counts resolved
    /// sessions, the sequence shifts back by one; already-applied progression is NOT reverted.
    static func delete(_ session: WorkoutSession, context: ModelContext) {
        context.delete(session)
        try? context.save()
    }

    // MARK: - Load-model migration (one-time, for programmes built before the rework)

    /// Backfill load-model metadata (LoadMode, bodyweight factor, per-hand count, unilateral) onto a
    /// pre-rework programme's prescriptions and logged sets from the catalog, and recover each lift's
    /// real working load from its most recent completed session — so the numbers reflect what the user
    /// actually lifted, dips read as bodyweight/+added, and dumbbells show per-hand. Runs once.
    static func migrateLoadModel(_ programme: Programme, context: ModelContext,
                                 catalog: ExerciseCatalog = .shared) {
        guard !programme.loadModelMigrated else { return }
        let id = programme.uuid
        var descriptor = FetchDescriptor<WorkoutSession>(
            predicate: #Predicate { $0.programmeID == id && $0.isComplete }
        )
        descriptor.relationshipKeyPathsForPrefetching = [\WorkoutSession.setLogs]
        let sessions = (try? context.fetch(descriptor)) ?? []
        let input = (try? context.fetch(FetchDescriptor<TrainingProfile>()))?.first?.input
        let bw = currentBodyweight(context: context)

        for day in programme.sortedDays {
            for p in day.sortedPrescriptions {
                guard let def = catalog.exercise(id: p.exerciseID) else { continue }
                let oldUnit = p.unitCount
                p.loadModeRaw = def.loadMode.rawValue
                p.bodyweightFactor = def.bodyweightFactor
                p.unilateral = def.unilateral
                p.unitCount = def.unitCount

                if let lifted = lastLoggedLoad(exerciseID: p.exerciseID, sessions: sessions) {
                    // Recover what they actually worked at; the logged number already matches the new
                    // convention (per-hand for dumbbells, +added/BW for weighted bodyweight moves).
                    p.currentLoad = lifted
                    p.blockStartLoad = lifted
                    p.loadEstimated = false
                    p.loadSource = .demonstrated
                } else if def.loadMode != .total {
                    // No history and the old "total" load is meaningless under added/assisted/bodyweight
                    // — re-estimate so dips stop reading as +35 kg.
                    if let input {
                        let seed = StrengthStandards.coldStartLoad(def: def, repRange: (p.repMin, p.repMax), input: input)
                        p.currentLoad = seed; p.blockStartLoad = seed; p.loadEstimated = seed > 0
                        p.loadSource = seed > 0 ? .coldStartEstimate : .bodyweight
                    }
                } else if def.unitCount == 2 && oldUnit == 1 && p.currentLoad > 0 {
                    // Old dumbbell load was a combined number; halve it to per-hand (effective unchanged).
                    p.currentLoad = Estimators.round(p.currentLoad / 2, to: p.loadIncrement)
                    p.blockStartLoad = Estimators.round(p.blockStartLoad / 2, to: p.loadIncrement)
                }
            }
        }

        // Backfill metadata on historical sets so e1RM / effective load stay consistent.
        for s in sessions {
            for log in (s.setLogs ?? []) {
                guard let def = catalog.exercise(id: log.exerciseID) else { continue }
                log.loadModeRaw = def.loadMode.rawValue
                log.bodyweightFactor = def.bodyweightFactor
                log.unitCount = def.unitCount
                if log.bodyweightAtTime == 0 { log.bodyweightAtTime = bw }
            }
        }

        programme.loadModelMigrated = true
        try? context.save()
    }

    /// Keep displayed load semantics aligned with the catalog's primary implement. Older builds
    /// treated any exercise that mentioned dumbbells as a two-implement movement, so an EZ/barbell
    /// exercise with dumbbells as an alternative was labelled and stored as weight per hand.
    /// Re-express the number while changing the count (`15 × 2` becomes one `30`) so effective load,
    /// e1RM and volume do not jump. Custom exercises whose names explicitly say EZ bar are repaired
    /// too. Cheap and idempotent; the count mismatch itself is the migration marker.
    static func normalizeImplementCounts(_ programme: Programme, context: ModelContext,
                                         catalog: ExerciseCatalog = .shared) {
        func targetCount(exerciseID: String, name: String) -> Int? {
            if let def = catalog.exercise(id: exerciseID) { return def.unitCount }
            return ExerciseCatalog.nameKey(name).contains("ezbar") ? 1 : nil
        }

        func reexpress(_ load: Double, from oldCount: Int, to newCount: Int) -> Double {
            load * Double(max(1, oldCount)) / Double(max(1, newCount))
        }

        var changed = false
        for day in programme.sortedDays {
            for p in day.sortedPrescriptions {
                guard let target = targetCount(exerciseID: p.exerciseID, name: p.exerciseName),
                      p.unitCount != target else { continue }
                let old = p.unitCount
                p.currentLoad = reexpress(p.currentLoad, from: old, to: target)
                p.blockStartLoad = reexpress(p.blockStartLoad, from: old, to: target)
                p.unitCount = target
                changed = true
            }
        }

        // Set rows snapshot the display convention, so update both pending work and history. Scaling
        // the displayed values preserves the effective resistance represented by every old row.
        let id = programme.uuid
        var descriptor = FetchDescriptor<WorkoutSession>(
            predicate: #Predicate { $0.programmeID == id }
        )
        descriptor.relationshipKeyPathsForPrefetching = [\WorkoutSession.setLogs]
        let sessions = (try? context.fetch(descriptor)) ?? []
        for session in sessions {
            for log in (session.setLogs ?? []) {
                guard let target = targetCount(exerciseID: log.exerciseID, name: log.exerciseName),
                      log.unitCount != target else { continue }
                let old = log.unitCount
                log.prescribedLoad = reexpress(log.prescribedLoad, from: old, to: target)
                log.actualLoad = reexpress(log.actualLoad, from: old, to: target)
                log.unitCount = target
                changed = true
            }
        }

        if changed { try? context.save() }
    }

    /// Snap every prescription to its hardware's real weight step — cable stacks move in 2.5 kg
    /// pins and dumbbell racks in 2 kg pairs, but catalog data predating that rule left several
    /// cable/dumbbell movements on 1.25 kg micro-steps, and programmes copied those in at creation.
    /// Re-rounds working loads (and any in-flight session's set loads) to the corrected step.
    /// Cheap and idempotent, so it runs on every launch and also repairs future data drift.
    static func normalizeIncrements(_ programme: Programme, context: ModelContext,
                                    catalog: ExerciseCatalog = .shared) {
        var changed = false
        for day in programme.sortedDays {
            for p in day.sortedPrescriptions {
                guard let def = catalog.exercise(id: p.exerciseID), def.loadIncrementKg > 0 else { continue }
                let inc = ProgrammeFactory.loadIncrement(def: def, units: programme.units)
                guard p.loadIncrement != inc else { continue }
                p.loadIncrement = inc
                p.currentLoad = Estimators.round(p.currentLoad, to: inc)
                p.blockStartLoad = Estimators.round(p.blockStartLoad, to: inc)
                changed = true
            }
        }
        guard changed else { return }

        // A pending session's set loads were seeded from the old increments — re-snap them too so
        // today's sheet shows weights the machines can actually load. History stays untouched.
        let id = programme.uuid
        let pending = (try? context.fetch(FetchDescriptor<WorkoutSession>(
            predicate: #Predicate { $0.programmeID == id && !$0.isComplete }))) ?? []
        for s in pending {
            for log in (s.setLogs ?? []) {
                guard let def = catalog.exercise(id: log.exerciseID), def.loadIncrementKg > 0 else { continue }
                let inc = ProgrammeFactory.loadIncrement(def: def, units: programme.units)
                log.prescribedLoad = Estimators.round(log.prescribedLoad, to: inc)
                log.actualLoad = Estimators.round(log.actualLoad, to: inc)
            }
        }
        try? context.save()
    }

    /// Most recent completed session's representative working load for an exercise, or nil.
    private static func lastLoggedLoad(exerciseID: String, sessions: [WorkoutSession]) -> Double? {
        for s in sessions.sorted(by: { $0.date > $1.date }) {
            let working = (s.setLogs ?? []).filter {
                $0.exerciseID == exerciseID && !$0.isWarmup && $0.countsForProgression
                    && !$0.excludesProgrammeProgression && $0.completed
            }
            if let rep = representativeLoad(working) { return rep }
        }
        return nil
    }

    private struct ExerciseResumeState {
        let load: Double
        let repTarget: Int
        let blockStartLoad: Double
    }

    /// Reconstruct the prescription state that was lost when an exercise was swapped out. Uses the
    /// latest completed, non-travel, non-deload session for the exact exercise and runs its results
    /// through the same within-block progression engine as normal completion. This recovers both
    /// sides of double progression: load stays put while reps climb, or increases after every set
    /// clears the ceiling. Historical loads are converted into the active programme's unit first.
    private static func exerciseResumeState(exerciseID: String, blueprint bp: PrescriptionBlueprint,
                                            targetUnit: Units,
                                            sessionsNewestFirst: [WorkoutSession],
                                            programmes: [Programme]) -> ExerciseResumeState? {
        for session in sessionsNewestFirst {
            let sourceProgramme = programmes.first { $0.uuid == session.programmeID }
            let sourcePosition = sourceProgramme?.position(week: session.week)
                ?? Periodization.position(week: session.week, accumulationWeeks: 5)
            guard !sourcePosition.isDeload else { continue }

            let rows = session.sortedLogs.filter {
                $0.exerciseID == exerciseID && !$0.isWarmup && $0.countsForProgression
                    && !$0.excludesProgrammeProgression
            }
            guard rows.contains(where: { $0.completed && $0.actualReps > 0 }),
                  let loggedLoad = representativeLoad(rows) else { continue }

            let conv = UnitConvert(stored: sourceProgramme?.units ?? targetUnit, display: targetUnit)
            let inc = bp.loadIncrement > 0 ? bp.loadIncrement : targetUnit.smallIncrement
            let currentLoad = Estimators.round(conv.toDisplay(loggedLoad), to: inc)
            let gating = rows.filter { $0.specialSet != .topSetBackoff }
            let prescribed = (gating.isEmpty ? rows : gating).map(\.prescribedReps).max() ?? bp.repMin
            let currentTarget = min(bp.repMax, max(bp.repMin, prescribed))
            let results = rows.map {
                WorkingSetResult(prescribedReps: $0.prescribedReps,
                                 actualReps: $0.actualReps,
                                 load: conv.toDisplay($0.actualLoad),
                                 rir: $0.completed ? $0.rir : nil,
                                 completed: $0.completed,
                                 gatesProgression: $0.specialSet != .topSetBackoff)
            }
            let input = ExerciseProgressInput(
                repMin: bp.repMin, repMax: bp.repMax, prescribedSets: bp.sets,
                currentLoad: currentLoad, currentRepTarget: currentTarget,
                loadIncrement: inc, rule: bp.progressionRule, results: results,
                blockStartLoad: currentLoad,
                repStep: bp.metric == .duration ? bp.metric.durationStepSeconds : 1,
                // Recreate the source week's effort target; `rir` on each row is the reported result.
                targetRIR: Periodization.targetRIR(at: sourcePosition),
                loadMode: bp.loadMode)
            // Neutral adjacent accumulation weeks deliberately avoid applying a scheduled deload or
            // new-block transition a second time; only the logged performance earns the resume step.
            let completed = Periodization.position(week: 2, accumulationWeeks: 5)
            let next = Periodization.position(week: 3, accumulationWeeks: 5)
            let update = ProgressionEngine.advance(input, completedWeek: completed, nextWeek: next)
            return ExerciseResumeState(load: update.newLoad, repTarget: update.newRepTarget,
                                       blockStartLoad: currentLoad)
        }
        return nil
    }

    /// On-demand variant used by an explicit swap. Launch repair batches these fetches once in
    /// `resumeEstimatedLoadsFromHistory`; a user-initiated single swap only needs one lookup.
    private static func exerciseResumeState(exerciseID: String, blueprint bp: PrescriptionBlueprint,
                                            targetUnit: Units,
                                            context: ModelContext) -> ExerciseResumeState? {
        var descriptor = FetchDescriptor<WorkoutSession>(
            predicate: #Predicate { $0.isComplete && !$0.isTravel && !$0.isBonus },
            sortBy: [SortDescriptor(\WorkoutSession.date, order: .reverse)]
        )
        descriptor.relationshipKeyPathsForPrefetching = [\WorkoutSession.setLogs]
        let resetAt = BaselineService.resetDate(context: context) ?? .distantPast
        return exerciseResumeState(
            exerciseID: exerciseID,
            blueprint: bp,
            targetUnit: targetUnit,
            sessionsNewestFirst: ((try? context.fetch(descriptor)) ?? []).filter { $0.date >= resetAt },
            programmes: (try? context.fetch(FetchDescriptor<Programme>())) ?? []
        )
    }

    /// Repair prescriptions created by the old swap path, which marked a known exercise as a fresh
    /// cold-start estimate. Idempotent: once exact history restores the state, `loadEstimated` is
    /// cleared. Any materialised session slot with no completed work is rebuilt too—even if the
    /// overall workout timer has started—because no real set is discarded.
    @discardableResult
    static func resumeEstimatedLoadsFromHistory(_ programme: Programme,
                                                context: ModelContext) -> Int {
        let candidates = programme.sortedDays.flatMap { day in
            day.sortedPrescriptions.filter {
                !$0.oneOff && $0.loadEstimated && $0.loadSource == .legacyUnknown
            }
        }
        guard !candidates.isEmpty else { return 0 }

        var descriptor = FetchDescriptor<WorkoutSession>(
            predicate: #Predicate { $0.isComplete && !$0.isTravel && !$0.isBonus },
            sortBy: [SortDescriptor(\WorkoutSession.date, order: .reverse)]
        )
        descriptor.relationshipKeyPathsForPrefetching = [\WorkoutSession.setLogs]
        let cutoff = BaselineService.resetDate(context: context) ?? .distantPast
        let sessions = ((try? context.fetch(descriptor)) ?? []).filter { $0.date >= cutoff }
        let programmes = (try? context.fetch(FetchDescriptor<Programme>())) ?? []

        var repaired = 0
        for day in programme.sortedDays {
            for p in day.sortedPrescriptions where !p.oneOff && p.loadEstimated
                && p.loadSource == .legacyUnknown {
                let bp = blueprint(from: p, sets: p.baseSets, load: nil)
                guard let state = exerciseResumeState(exerciseID: p.exerciseID, blueprint: bp,
                                                      targetUnit: programme.units,
                                                      sessionsNewestFirst: sessions,
                                                      programmes: programmes)
                else { continue }
                p.currentLoad = state.load
                p.currentRepTarget = state.repTarget
                p.blockStartLoad = state.blockStartLoad
                p.loadEstimated = false
                p.loadSource = .historySeed
                propagateSwapToFutureSessions(order: p.order, spec: spec(from: p), fromWeek: 1,
                                              dayIndex: day.dayIndex, programme: programme,
                                              context: context)
                repaired += 1
            }
        }
        if repaired > 0 { try? context.save() }
        return repaired
    }

    // MARK: - Add an extra exercise for one session

    /// Append an AI-recommended (or custom) exercise to an in-progress session only. It is added
    /// to the day as a one-off prescription (excluded from future sessions and the programme view)
    /// and its set rows are appended without disturbing already-logged work.
    @discardableResult
    static func addOneOff(_ def: ExerciseDef, role: ExerciseRole, to session: WorkoutSession,
                          programme: Programme, input: TrainingInput, context: ModelContext) -> Bool {
        guard let day = programme.allDays.first(where: { $0.dayIndex == session.dayIndex }) else { return false }
        let bp = ProgrammeFactory.makePrescription(def: def, role: role, input: input)
        let p = ExercisePrescription()
        p.order = (day.sortedPrescriptions.map(\.order).max() ?? -1) + 1
        p.oneOff = true
        p.exerciseID = bp.exerciseID
        p.exerciseName = bp.exerciseName
        p.primaryMuscleRaw = bp.primaryMuscle.rawValue
        p.secondaryMusclesRaw = Muscle.encodeList(bp.secondaryMuscles)
        p.roleRaw = bp.role.rawValue
        p.sets = bp.sets
        p.baseSets = bp.sets
        p.repMin = bp.repMin
        p.repMax = bp.repMax
        p.targetRIR = bp.targetRIR
        p.restSeconds = bp.restSeconds
        p.specialSetRaw = bp.specialSet.rawValue
        p.progressionRuleRaw = bp.progressionRule.rawValue
        p.loadIncrement = bp.loadIncrement
        p.loadModeRaw = bp.loadMode.rawValue
        p.bodyweightFactor = bp.bodyweightFactor
        p.loadEstimated = bp.loadEstimated
        p.loadSource = bp.loadSource
        p.unitCount = bp.unitCount
        p.unilateral = bp.unilateral
        p.metricRaw = bp.metric.rawValue
        p.currentLoad = bp.initialLoad
        p.currentRepTarget = bp.repMin
        p.currentRIR = bp.targetRIR
        p.blockStartLoad = bp.initialLoad
        p.day = day
        context.insert(p)

        let pos = programme.position(week: session.week)
        p.currentRIR = session.isBonus ? 3 : Periodization.targetRIR(at: pos)   // match the week, not the blueprint's week-1 RIR
        _ = makeSets(spec(from: p), isDeload: pos.isDeload, includeWarmups: programme.includeWarmups,
                     bodyweight: input.bodyweight, session: session, context: context)
        try? context.save()
        return true
    }

    // MARK: - Muscle-attribution backfill

    /// One-time backfill of `SetLog.primaryMuscleRaw`/`secondaryMusclesRaw` for rows logged before
    /// the attribution snapshot existed, so the muscle heat map reflects the whole history rather
    /// than only sets logged from now on. Idempotent (skips rows that already have a primary) and
    /// cheap enough to run every launch alongside the other normalizers.
    ///
    /// Resolution order mirrors the heat map's: the bundled catalog by id, then by de-slugged NAME
    /// (a `custom:plank` row predates the catalog-name lookup in `classifyCustom`, but "plank" is a
    /// real library movement, so its history IS recoverable), then any surviving prescription for
    /// the same `exerciseID`. A typed-in movement that matches nothing and whose one-off
    /// prescription was already deleted on completion is genuinely unrecoverable — nothing records
    /// what it worked — so those rows stay empty and keep being skipped. That is the honest
    /// outcome; from now on they are attributed at the moment they are logged.
    static func backfillMuscleAttribution(_ programme: Programme, context: ModelContext,
                                          catalog: ExerciseCatalog = .shared) {
        let id = programme.uuid
        // Query the exceptional rows directly. Walking every session and faulting every set-log
        // relationship on each launch made an already-migrated history pay the migration cost again.
        let logs = (try? context.fetch(FetchDescriptor<SetLog>(
            predicate: #Predicate {
                $0.primaryMuscleRaw == "" && $0.session?.programmeID == id
            }))) ?? []
        guard !logs.isEmpty else { return }

        // Every prescription still on the programme, keyed by exercise (one-offs included).
        var byExercise: [String: ExercisePrescription] = [:]
        for day in programme.sortedDays {
            for p in day.sortedPrescriptions where byExercise[p.exerciseID] == nil {
                byExercise[p.exerciseID] = p
            }
        }

        /// "custom:side_plank" → "side plank"; a non-custom id is returned unchanged.
        func deslug(_ exerciseID: String) -> String {
            guard exerciseID.hasPrefix("custom:") else { return exerciseID }
            return exerciseID.dropFirst("custom:".count).replacingOccurrences(of: "_", with: " ")
        }

        var changed = false
        for log in logs {
            // By id, then by de-slugged name (recovers `custom:plank` → the real "Plank" entry,
            // which is how the reporting user's existing rows come back), then by prescription.
            let byName = catalog.named(deslug(log.exerciseID)) ?? catalog.named(log.exerciseName)
            if let def = catalog.exercise(id: log.exerciseID) ?? byName {
                log.primaryMuscleRaw = def.primaryMuscle.rawValue
                log.secondaryMusclesRaw = Muscle.encodeList(def.secondaryMuscles)
                changed = true
            } else if let p = byExercise[log.exerciseID] {
                log.primaryMuscleRaw = p.primaryMuscle.rawValue
                log.secondaryMusclesRaw = Muscle.encodeList(p.secondaryMuscles)
                changed = true
            }
        }
        if changed { try? context.save() }
    }

    /// Remove any one-off prescriptions from a day (cleanup on resolve).
    private static func clearOneOffs(programmeID: String, dayIndex: Int, context: ModelContext) {
        let descriptor = FetchDescriptor<Programme>(predicate: #Predicate { $0.uuid == programmeID })
        guard let programme = try? context.fetch(descriptor).first,
              let day = programme.allDays.first(where: { $0.dayIndex == dayIndex }) else { return }
        for p in day.sortedPrescriptions where p.oneOff { context.delete(p) }
    }

    // MARK: - Travel / limited-gym session

    private static func isUnderway(_ session: WorkoutSession) -> Bool {
        session.startedAt != nil || session.sortedLogs.contains(where: \.completed)
    }

    /// An open bonus the athlete has already started — resumed as-is, never replaced.
    static func startedBonus(for programme: Programme, context: ModelContext) -> WorkoutSession? {
        let id = programme.uuid
        return ((try? context.fetch(FetchDescriptor<WorkoutSession>(
            predicate: #Predicate { $0.programmeID == id && $0.isBonus && !$0.isComplete && !$0.isSkipped }))) ?? [])
            .first(where: isUnderway)
    }

    /// Muscles never trained as a primary mover on the scheduled days. The bonus sheet
    /// flags these quietly as candidates for extra work.
    static func underTrainedMuscles(in programme: Programme) -> Set<Muscle> {
        let primaries = programme.sortedDays.flatMap(\.sortedPrescriptions).filter { !$0.oneOff }.map(\.primaryMuscle)
        return Set(Muscle.allCases).subtracting(primaries)
    }

    /// Where the bonus day lives: one past the highest scheduled day, so it can never share a
    /// `dayIndex` (and so a session lookup or slot) with a programmed day. Three-day plans keep 3.
    static func bonusDayIndex(for programme: Programme) -> Int {
        (programme.sortedDays.map(\.dayIndex).max() ?? -1) + 1
    }

    /// Optional work lives outside the scheduled days. Creating or completing it cannot close a
    /// programme slot. Offered on any non-Rebuild programme (Essentials or standard, any length).
    /// An empty `request` builds (or returns) the standard Bonus Full Body; a focused request
    /// rebuilds the bonus day around it, replacing any unstarted open bonus. `plan` is an optional
    /// AI design (see `BonusDesigner`), validated before use.
    static func makeEssentialsBonus(programme: Programme, input: TrainingInput, context: ModelContext,
                                    request: BonusRequest = BonusRequest(),
                                    plan: [(exerciseID: String, role: ExerciseRole)]? = nil) -> WorkoutSession? {
        guard programme.isActive, !programme.isRebuild, !programme.sortedDays.isEmpty else { return nil }
        let id = programme.uuid
        let open = ((try? context.fetch(FetchDescriptor<WorkoutSession>(
            predicate: #Predicate { $0.programmeID == id && !$0.isComplete && !$0.isSkipped }))) ?? [])
        guard !open.contains(where: { !$0.isBonus && isUnderway($0) }) else { return nil }
        if let started = open.first(where: { $0.isBonus && isUnderway($0) }) { return started }
        if request.isEmpty, let existing = open.first(where: {
            $0.isBonus && !$0.dayName.hasPrefix(EssentialsProgramme.focusedBonusPrefix)
        }) { return existing }
        for stale in open where stale.isBonus { context.delete(stale) }

        var input = input
        input.bodyweight = UnitConvert(stored: input.units, display: programme.units).toDisplay(input.bodyweight)
        input.units = programme.units; input.essentials = true
        let focused = request.isEmpty ? nil : EssentialsProgramme.focusedBonus(request, input: input, plan: plan)
        let blueprint = focused ?? EssentialsProgramme.bonus(input: input)
        guard focused != nil || blueprint.exercises.count == 6 else { return nil }
        let day = programme.allDays.first(where: \.isBonus) ?? TrainingDay()
        if day.programme == nil {
            day.dayIndex = bonusDayIndex(for: programme); day.isBonus = true; day.programme = programme
            context.insert(day)
        } else if programme.sortedDays.contains(where: { $0.dayIndex == day.dayIndex }) {
            day.dayIndex = bonusDayIndex(for: programme)   // never share a scheduled day's index
        }
        // The standard bonus keeps its own swaps and learned loads; a new focus (or leaving one)
        // starts the day afresh rather than inheriting leftover movements.
        let previous = day.sortedPrescriptions
        let reuse = focused == nil && !day.name.hasPrefix(EssentialsProgramme.focusedBonusPrefix)
        if !reuse {
            day.prescriptions = []
            for p in previous { context.delete(p) }
        }
        let existing = reuse ? previous.filter { !$0.oneOff } : []
        let exercises = existing.isEmpty ? blueprint.exercises : existing.map {
            Self.blueprint(from: $0, sets: $0.baseSets, load: $0.currentLoad)
        }
        day.name = blueprint.name; day.targetMusclesRaw = blueprint.targetMuscles.map(\.rawValue)
        let standing = programme.sortedDays.flatMap(\.sortedPrescriptions).filter { !$0.oneOff }
        let pastBonus = ((try? context.fetch(FetchDescriptor<WorkoutSession>(
            predicate: #Predicate { $0.programmeID == id && $0.isBonus && $0.isComplete },
            sortBy: [SortDescriptor(\WorkoutSession.date, order: .reverse)]))) ?? [])
            .filter { $0.date >= (programme.baselineResetAt ?? .distantPast) }
        var prescriptions: [ExercisePrescription] = []
        for (order, bp) in exercises.enumerated() {
            var load = BaselineService.resetLoad(for: bp, programme: programme, input: input, context: context)
            let candidates = standing.filter { $0.exerciseID == bp.exerciseID && $0.loadMode == bp.loadMode && $0.unitCount == bp.unitCount }
            if let source = candidates.min(by: {
                bp.loadMode == .assisted ? $0.currentLoad > $1.currentLoad : $0.currentLoad < $1.currentLoad
            }) {
                let effective = bp.loadMode.effectiveLoad(displayed: source.currentLoad * Double(bp.unitCount),
                    bodyweight: input.bodyweight, factor: bp.bodyweightFactor)
                let capacity = effective * (1 + Double(source.currentRepTarget + 2) / 30)
                let target = Estimators.loadFor(e1RM: capacity, reps: bp.repMin + 3)
                let raw = max(0, bp.loadMode.displayed(forEffective: target, bodyweight: input.bodyweight,
                    factor: bp.bodyweightFactor) / Double(max(1, bp.unitCount)))
                let step = max(bp.loadIncrement, 0.5)
                load = (raw / step).rounded(bp.loadMode == .assisted ? .up : .down) * step
                if bp.loadMode == .total && source.currentLoad > 0 { load = max(step, min(source.currentLoad, load)) }
                if bp.loadMode == .added { load = min(source.currentLoad, load) }
                if bp.loadMode == .assisted { load = max(source.currentLoad, load) }
            }
            // Retain a sensible load actually used in the latest bonus, without earning a load
            // increase or importing it into A/B/C. A reset excludes these older bonus logs too.
            for past in pastBonus {
                let rows = past.sortedLogs.filter { $0.exerciseID == bp.exerciseID && $0.completed && !$0.isWarmup
                    && $0.loadMode == bp.loadMode && $0.unitCount == bp.unitCount }
                guard !rows.isEmpty else { continue }
                let used = Estimators.round(BaselineService.median(rows.map(\.actualLoad)), to: bp.loadIncrement)
                load = candidates.isEmpty ? used : bp.loadMode == .assisted ? max(load, used) : min(load, used)
                break
            }
            let p = existing.first(where: { $0.order == order }) ?? ExercisePrescription()
            p.order = order; p.exerciseID = bp.exerciseID; p.exerciseName = bp.exerciseName
            p.primaryMuscleRaw = bp.primaryMuscle.rawValue; p.secondaryMusclesRaw = Muscle.encodeList(bp.secondaryMuscles)
            p.roleRaw = bp.role.rawValue; p.sets = bp.sets; p.baseSets = bp.sets
            p.repMin = bp.repMin; p.repMax = bp.repMax; p.currentRepTarget = bp.repMin
            p.targetRIR = 3; p.currentRIR = 3; p.restSeconds = bp.restSeconds
            p.specialSetRaw = SpecialSet.none.rawValue; p.progressionRuleRaw = bp.progressionRule.rawValue
            p.loadIncrement = bp.loadIncrement; p.loadModeRaw = bp.loadMode.rawValue
            p.bodyweightFactor = bp.bodyweightFactor; p.unitCount = bp.unitCount
            p.unilateral = bp.unilateral; p.metricRaw = bp.metric.rawValue
            p.currentLoad = load; p.blockStartLoad = load; p.loadEstimated = false
            p.loadSource = candidates.first?.loadSource ?? (programme.baselineResetAt == nil ? .coldStartEstimate : .resetEstimate)
            if p.day == nil { p.day = day; context.insert(p) }
            prescriptions.append(p)
        }
        day.prescriptions = prescriptions
        let session = WorkoutSession()
        session.programmeID = id; session.dayIndex = day.dayIndex; session.dayName = day.name
        session.week = min(programme.totalWeeks, nextUp(for: programme, context: context).week)
        session.isBonus = true; session.countsTowardProgrammeWeek = false
        context.insert(session)
        session.setLogs = prescriptions.flatMap {
            makeSets(spec(from: $0), isDeload: false, includeWarmups: programme.includeWarmups,
                     bodyweight: input.bodyweight, session: session, context: context, forceNoProgression: true)
        }
        for log in session.sortedLogs { log.excludesProgrammeProgression = true }
        try? context.save()
        return session
    }

    /// What a travel session should target.
    enum TravelFocus: Sendable { case mirrorDay, fullBody }

    /// The target slots for a travel session: mirror the scheduled day, or a full-body template.
    static func travelSlots(for programme: Programme, dayIndex: Int, focus: TravelFocus) -> [TravelSlot] {
        guard let day = programme.sortedDays.first(where: { $0.dayIndex == dayIndex }) else { return [] }
        switch focus {
        case .mirrorDay:
            return day.sortedPrescriptions.filter { !$0.oneOff }
                .map { TravelSlot(muscle: $0.primaryMuscle, role: $0.role, preferred: $0.exerciseID) }
        case .fullBody:
            return SplitLibrary.slots(for: .fullBodyA).map { TravelSlot(muscle: $0.muscle, role: $0.role, preferred: nil) }
        }
    }

    /// Build a one-off maintenance session for a limited gym: lighter volume taken closer to failure
    /// (loads are capped on the road). It is logged for history, Health and streak credit, but it
    /// NEVER progresses a lift and is ignored by the re-entry clock. At completion the athlete
    /// chooses whether it covers the scheduled day or remains maintenance-only. The substitutes
    /// live as one-off prescriptions, so the programme template is untouched.
    ///
    /// `plan` is an AI-designed list of (exerciseID, role); when nil or unusable, the session is
    /// built deterministically by substituting each slot from the catalog (offline-safe fallback).
    /// Returns nil if nothing is doable with the given equipment.
    static func makeTravelSession(programme: Programme, week: Int, dayIndex: Int,
                                  equipment: Set<Equipment>, focus: TravelFocus, minutes: Int,
                                  input: TrainingInput, context: ModelContext,
                                  catalog: ExerciseCatalog = .shared,
                                  plan: [(exerciseID: String, role: ExerciseRole)]? = nil) -> WorkoutSession? {
        guard let day = programme.sortedDays.first(where: { $0.dayIndex == dayIndex }) else { return nil }
        let id = programme.uuid

        // Replace any unstarted in-progress session for this slot, and clear leftover one-offs.
        let inProgress = (try? context.fetch(FetchDescriptor<WorkoutSession>(
            predicate: #Predicate { $0.programmeID == id && $0.week == week && $0.dayIndex == dayIndex && !$0.isComplete && !$0.isSkipped }))) ?? []
        for s in inProgress { context.delete(s) }
        clearOneOffs(programmeID: id, dayIndex: dayIndex, context: context)

        let budget = ProgrammeFactory.exerciseBudget(minutes: minutes)

        // Prefer the AI plan; validate ids against the catalog + equipment, dedup, cap to budget.
        var chosen: [(def: ExerciseDef, role: ExerciseRole)] = []
        if let plan {
            var seen = Set<String>()
            for item in plan where chosen.count < budget {
                guard let def = catalog.exercise(id: item.exerciseID),
                      def.equipment.contains(where: { equipment.contains($0) }),
                      !seen.contains(def.id) else { continue }
                seen.insert(def.id)
                chosen.append((def, item.role))
            }
        }
        // Deterministic fallback (no/empty AI plan): substitute each slot from the catalog.
        if chosen.isEmpty {
            var used = Set<String>()
            for slot in travelSlots(for: programme, dayIndex: dayIndex, focus: focus) where chosen.count < budget {
                guard let def = pickTravel(muscle: slot.muscle, role: slot.role, preferred: slot.preferred,
                                           equipment: equipment, used: used, catalog: catalog) else { continue }
                used.insert(def.id)
                chosen.append((def, slot.role))
            }
        }
        guard !chosen.isEmpty else { return nil }

        let pos = programme.position(week: week)
        let session = WorkoutSession()
        session.date = Date()
        session.week = week
        session.blockNumber = pos.blockNumber
        session.dayIndex = dayIndex
        session.dayName = day.name
        session.isRebuild = programme.isRebuild
        session.programmeID = id
        session.isTravel = true
        context.insert(session)

        let bw = currentBodyweight(context: context)
        // Real working history (travel sets are excluded — they're `countsForProgression == false`) so
        // a maintenance load can be anchored to what the athlete actually lifts, not a generic standard.
        let history = ((try? context.fetch(FetchDescriptor<WorkoutSession>(
            predicate: #Predicate { $0.programmeID == id && $0.isComplete }))) ?? [])
            .filter { $0.date >= (programme.baselineResetAt ?? .distantPast) }
        var order = (day.sortedPrescriptions.map(\.order).max() ?? -1) + 1   // after the template
        var logs: [SetLog] = []
        for (def, role) in chosen {
            let p = makeTravelPrescription(def: def, role: role, order: order, day: day, input: input,
                                           history: history, catalog: catalog, context: context)
            logs.append(contentsOf: makeSets(spec(from: p), isDeload: false, includeWarmups: false,
                                             bodyweight: bw, session: session, context: context,
                                             forceNoProgression: true))
            order += 1
        }
        session.setLogs = logs
        try? context.save()
        return session
    }

    /// Pick a substitute for a slot, constrained to the travel equipment. Keeps the lift you'd
    /// normally do here if the gym supports it, else matches the slot's compound-ness.
    private static func pickTravel(muscle: Muscle, role: ExerciseRole, preferred: String?,
                                   equipment: Set<Equipment>, used: Set<String>,
                                   catalog: ExerciseCatalog) -> ExerciseDef? {
        let candidates = catalog.candidates(for: muscle, equipment: equipment).filter { !used.contains($0.id) }
        guard !candidates.isEmpty else { return nil }
        if let preferred, let keep = candidates.first(where: { $0.id == preferred }) { return keep }
        let wantsCompound = role == .primary || role == .secondary
        return candidates.first { ($0.pattern != .isolation) == wantsCompound } ?? candidates.first
    }

    /// A one-off prescription on a maintenance scheme: low volume, higher reps, closer to failure.
    @discardableResult
    private static func makeTravelPrescription(def: ExerciseDef, role: ExerciseRole, order: Int,
                                               day: TrainingDay, input: TrainingInput,
                                               history: [WorkoutSession], catalog: ExerciseCatalog,
                                               context: ModelContext) -> ExercisePrescription {
        let bp = ProgrammeFactory.makePrescription(def: def, role: role, input: input)
        let p = ExercisePrescription()
        p.order = order
        p.oneOff = true
        p.exerciseID = bp.exerciseID
        p.exerciseName = bp.exerciseName
        p.primaryMuscleRaw = bp.primaryMuscle.rawValue
        p.secondaryMusclesRaw = Muscle.encodeList(bp.secondaryMuscles)
        p.roleRaw = bp.role.rawValue
        // Maintenance scheme: with light, capped loads the stimulus comes from reps and effort, not
        // weight — so higher reps (12–20) taken close to failure (RIR 1), at a modest 3 sets.
        p.sets = 3
        p.baseSets = 3
        p.metricRaw = bp.metric.rawValue
        // A timed hold's "reps" are seconds — use a maintenance hold range rather than 12–20 reps.
        p.repMin = bp.metric == .duration ? 20 : 12
        p.repMax = bp.metric == .duration ? 45 : 20
        p.targetRIR = 1
        // Rest scales with the lift's role (compounds need more than isolation), same as the real
        // programme — not a flat 60s for everything.
        p.restSeconds = VolumeLandmarks.restSeconds(role: role, goal: input.goal)
        p.specialSetRaw = SpecialSet.none.rawValue
        p.progressionRuleRaw = bp.progressionRule.rawValue
        p.loadIncrement = bp.loadIncrement
        p.loadModeRaw = bp.loadMode.rawValue
        p.bodyweightFactor = bp.bodyweightFactor
        p.loadEstimated = false
        p.unitCount = bp.unitCount
        p.unilateral = bp.unilateral
        let load = travelLoad(def: def, role: role, targetReps: p.repMin, input: input,
                              history: history, day: day, catalog: catalog)
        p.loadSource = load > 0 ? .historySeed : .bodyweight
        p.currentLoad = def.metric == .duration ? 0 : load   // a hold seeds at bodyweight; add weight by hand
        p.currentRepTarget = p.repMin
        p.currentRIR = 1
        p.blockStartLoad = load
        p.day = day
        context.insert(p)
        return p
    }

    /// Maintenance load for a travel substitute. Exact-lift history is authoritative: it is already
    /// the athlete's demonstrated, loadable working weight and is a much better maintenance anchor
    /// than a population cold-start estimate (especially for machine/isolation lifts whose stack
    /// readings vary wildly). Keeping that load also prevents a hotel session from being prescribed
    /// as a new load PR. A genuinely new substitute is scaled from the closest programmed lift for
    /// the same muscle, translating its demonstrated load through reps, RIR, movement strength and
    /// implement count. Only when neither exact history nor a usable programme analogue exists do we
    /// fall back to the population cold-start estimate.
    private static func travelLoad(def: ExerciseDef, role: ExerciseRole, targetReps: Int,
                                   input: TrainingInput, history: [WorkoutSession], day: TrainingDay,
                                   catalog: ExerciseCatalog) -> Double {
        if let logged = lastLoggedLoad(exerciseID: def.id, sessions: history), logged > 0 {
            return logged
        }
        if let analogue = travelAnalogueLoad(def: def, role: role, targetReps: targetReps,
                                             input: input, day: day, catalog: catalog) {
            return analogue
        }
        return StrengthStandards.coldStartLoad(def: def,
                                               repRange: (targetReps, max(targetReps, 20)),
                                               input: input)
    }

    /// Translate the closest standing prescription into a one-off substitute load. This keeps the
    /// athlete-specific signal without pretending unlike displays are directly interchangeable:
    /// a 30 kg cable extension can sensibly seed two 15 kg skullcrusher dumbbells, while barbell →
    /// dumbbell compounds are softened by the catalog's movement-variant strength scales.
    private static func travelAnalogueLoad(def: ExerciseDef, role: ExerciseRole, targetReps: Int,
                                           input: TrainingInput, day: TrainingDay,
                                           catalog: ExerciseCatalog) -> Double? {
        guard def.metric == .reps else { return nil }
        let candidates = day.sortedPrescriptions.filter {
            !$0.oneOff && $0.metric == .reps && $0.primaryMuscle == def.primaryMuscle
                && $0.currentLoad > 0 && catalog.exercise(id: $0.exerciseID) != nil
        }
        guard let source = candidates.min(by: { lhs, rhs in
            let leftDef = catalog.exercise(id: lhs.exerciseID)
            let rightDef = catalog.exercise(id: rhs.exerciseID)
            let left = (lhs.exerciseID == def.id ? 0 : 1,
                        lhs.role == role ? 0 : 1,
                        leftDef?.pattern == def.pattern ? 0 : 1,
                        lhs.order)
            let right = (rhs.exerciseID == def.id ? 0 : 1,
                         rhs.role == role ? 0 : 1,
                         rightDef?.pattern == def.pattern ? 0 : 1,
                         rhs.order)
            return left < right
        }), let sourceDef = catalog.exercise(id: source.exerciseID) else { return nil }

        let sourceCombined = source.currentLoad * Double(max(1, source.unitCount))
        let sourceEffective = source.loadMode.effectiveLoad(
            displayed: sourceCombined, bodyweight: input.bodyweight, factor: source.bodyweightFactor)
        let sourceE1RM = Estimators.e1RM(load: sourceEffective,
                                         reps: max(1, source.currentRepTarget),
                                         rir: source.currentRIR)
        guard sourceE1RM > 0 else { return nil }

        let sourceStrength = StrengthStandards.oneRMMultiple(
            StrengthStandards.lift(for: sourceDef), sex: input.sex, experience: input.experience)
            * StrengthStandards.variantScale(for: sourceDef)
        let targetStrength = StrengthStandards.oneRMMultiple(
            StrengthStandards.lift(for: def), sex: input.sex, experience: input.experience)
            * StrengthStandards.variantScale(for: def)
        guard sourceStrength > 0, targetStrength > 0 else { return nil }

        let targetE1RM = sourceE1RM * targetStrength / sourceStrength
        let targetEffective = Estimators.loadFor(e1RM: targetE1RM, reps: max(1, targetReps + 1))
        let targetCombined = def.loadMode.displayed(forEffective: targetEffective,
                                                    bodyweight: input.bodyweight,
                                                    factor: def.bodyweightFactor)
        let increment = ProgrammeFactory.loadIncrement(def: def, units: input.units)
        var displayed = targetCombined / Double(max(1, def.unitCount))
        switch def.loadMode {
        case .added:
            if displayed < increment { return 0 }
        case .assisted:
            displayed = max(0, displayed)
        case .total:
            displayed = max(displayed, increment)
        case .bodyweight:
            return 0
        }
        return Estimators.round(displayed, to: increment)
    }

    // MARK: - Gap-aware re-entry

    /// If enough days have passed since the last *completed* session, reduce every lift's working
    /// load (tiered by gap length) and reset rep targets so you re-acclimate and climb back. Runs
    /// at most once per gap — a later skip won't re-trigger it.
    private static func applyReentryIfNeeded(programme: Programme, context: ModelContext) -> (applied: Bool, gapDays: Int, percent: Int) {
        guard !programme.isRebuild else { return (false, 0, 0) }
        let id = programme.uuid
        // Measure the gap from the last *real* session. Travel/maintenance sessions keep the streak
        // but don't count here, so a long trip on light weights still earns a lighter return.
        var d = FetchDescriptor<WorkoutSession>(predicate: #Predicate { $0.programmeID == id && $0.isComplete && !$0.isTravel && !$0.isBonus })
        d.sortBy = [SortDescriptor(\.date, order: .reverse)]
        d.fetchLimit = 1
        guard let lastDone = (try? context.fetch(d))?.first?.date else { return (false, 0, 0) }

        let gapDays = Calendar.current.dateComponents([.day], from: lastDone, to: Date()).day ?? 0
        guard gapDays >= programme.reentryGapDays else { return (false, 0, 0) }
        if let ref = programme.lastReentryReferenceDate, ref == lastDone { return (false, 0, 0) }

        let mult = reentryMultiplier(gapDays: gapDays)
        for day in programme.sortedDays {
            for p in day.sortedPrescriptions where p.currentLoad > 0 {
                p.currentLoad = Estimators.round(p.currentLoad * mult, to: p.loadIncrement)
                p.blockStartLoad = Estimators.round(p.blockStartLoad * mult, to: p.loadIncrement)
                p.currentRepTarget = p.repMin
            }
        }
        programme.lastReentryReferenceDate = lastDone
        try? context.save()
        return (true, gapDays, Int(((1 - mult) * 100).rounded()))
    }

    /// Longer layoffs warrant a bigger back-off.
    private static func reentryMultiplier(gapDays: Int) -> Double {
        switch gapDays {
        case 35...: return 0.80
        case 21...: return 0.85
        default:    return 0.90
        }
    }

    /// Build a fresh session from current prescription state, applying the week's block position.
    static func build(day: TrainingDay, programme: Programme, week: Int, context: ModelContext) -> WorkoutSession {
        let pos = programme.position(week: week)
        let preparesLiveState = canPrepareProgrammeState(programmeID: programme.uuid,
                                                         dayIndex: day.dayIndex,
                                                         forWeek: week, context: context)
        let session = WorkoutSession()
        session.date = Date()
        session.week = week
        session.blockNumber = pos.blockNumber
        session.dayIndex = day.dayIndex
        session.dayName = day.name
        session.isRebuild = programme.isRebuild
        session.programmeID = programme.uuid
        context.insert(session)

        let bw = currentBodyweight(context: context)
        // A prescription is mutable "next workout" state, so it can be stale when the preceding
        // slot was skipped/travel-resolved or sessions were completed out of order. A deload must
        // be recoverable from history at materialisation time rather than trusting that state was
        // staged perfectly by the immediately preceding completion.
        let preDeloadLoads = pos.isDeload
            ? latestAccumulationLoads(programme: programme, dayIndex: day.dayIndex,
                                      beforeWeek: week, context: context)
            : [:]
        var logs: [SetLog] = []
        for p in day.sortedPrescriptions where !p.oneOff {
            let rowSpec = materializedSpec(from: p, at: pos,
                                           preDeloadLoad: preDeloadLoads[p.order])
            if preparesLiveState { syncWeekRIR(p, at: pos) }
            logs.append(contentsOf: makeSets(rowSpec, isDeload: pos.isDeload,
                                             includeWarmups: programme.includeWarmups, bodyweight: bw,
                                             session: session, context: context))
        }
        session.setLogs = logs
        RebuildService.stampPlanVersion(on: session)
        try? context.save()
        return session
    }

    /// Session rows can be backfilled for an older/duplicate slot. They should reflect their own
    /// week, but they must not push the standing prescription's display state behind a slot that is
    /// already resolved.
    private static func canPrepareProgrammeState(programmeID: String, dayIndex: Int, forWeek week: Int,
                                                 context: ModelContext) -> Bool {
        let resolved = ((try? context.fetch(FetchDescriptor<WorkoutSession>(
            predicate: #Predicate { $0.programmeID == programmeID && $0.dayIndex == dayIndex
                && ($0.isComplete || $0.isSkipped) }))) ?? []).filter(resolvesProgrammeSlot)
        return !resolved.contains { $0.week >= week }
    }

    /// Keep a prescription's *displayed* per-set RIR in step with the block position before its rows
    /// are built. `currentRIR` is a display-only target — the engine recomputes next week's RIR from
    /// scratch on every completion — but the block-intro header reads `Periodization.targetRIR(at:)`
    /// live from the session's week, so a session materialised after a skip, a future-weeks swap
    /// (which reseeds currentRIR to the blueprint's week-1 value), or any other reseed would show a
    /// stale block-start RIR on its sets while the header shows the true week value. Resyncing here
    /// keeps the sets, the header, ProgrammeView and the coach context all on the same number.
    private static func syncWeekRIR(_ p: ExercisePrescription, at pos: BlockPosition) {
        let rir = p.day?.isBonus == true ? 3 : p.day?.programme?.isRebuild == true ? RebuildPhase.at(week: pos.week).rir : Periodization.targetRIR(at: pos)
        if p.currentRIR != rir { p.currentRIR = rir }
    }

    /// Current athlete bodyweight in the user's display units (the unit loads are entered in), so
    /// effective-load math stays consistent with the logged numbers. Defaults to 80 if no profile.
    private static func currentBodyweight(context: ModelContext) -> Double {
        (try? context.fetch(FetchDescriptor<TrainingProfile>()))?.first?.bodyweight ?? 80
    }

    /// Pull the latest bodyweight from Apple Health into the training profile, converting kg → the
    /// profile's display units. Best-effort: an unauthorised read, no recorded sample, or no profile
    /// all leave the stored weight untouched (`latestBodyweightKg` returns nil when Health can't give
    /// us a value). Writes only when the weight actually moved — rounded to 0.1 units, matching manual
    /// entry — so running this on every foreground never churns SwiftData/CloudKit. Future sessions
    /// snapshot the fresh weight via `currentBodyweight`; already-logged sets keep the historical
    /// `bodyweightAtTime` they were built with, so past e1RM/volume never shift retroactively.
    /// Returns true when it changed the stored weight.
    @discardableResult
    static func syncBodyweightFromHealth(context: ModelContext) async -> Bool {
        guard let kg = await HealthKitManager.shared.latestBodyweightKg(),
              let profile = (try? context.fetch(FetchDescriptor<TrainingProfile>()))?.first else { return false }
        let display = UnitConvert(stored: .kg, display: profile.units).toDisplay(kg)
        let rounded = (display * 10).rounded() / 10
        guard rounded > 0, abs(rounded - profile.bodyweight) > 0.05 else { return false }
        profile.bodyweight = rounded
        try? context.save()
        return true
    }

    /// Regenerate ALL set rows of a not-yet-started session from current prescription state. Used
    /// after a load reseed so corrected numbers show immediately. Caller must ensure the session
    /// hasn't been started (otherwise this would discard logged work).
    static func rebuildAllRows(session: WorkoutSession, programme: Programme, context: ModelContext) {
        guard session.startedAt == nil,
              let day = programme.allDays.first(where: { $0.dayIndex == session.dayIndex }) else { return }
        for log in (session.setLogs ?? []) { context.delete(log) }
        let pos = programme.position(week: session.week)
        let preparesLiveState = canPrepareProgrammeState(programmeID: programme.uuid,
                                                         dayIndex: day.dayIndex,
                                                         forWeek: session.week, context: context)
        let bw = currentBodyweight(context: context)
        let preDeloadLoads = pos.isDeload
            ? latestAccumulationLoads(programme: programme, dayIndex: day.dayIndex,
                                      beforeWeek: session.week, context: context)
            : [:]
        var logs: [SetLog] = []
        for p in day.sortedPrescriptions where !p.oneOff {
            let rowSpec = materializedSpec(from: p, at: pos,
                                           preDeloadLoad: preDeloadLoads[p.order])
            if preparesLiveState { syncWeekRIR(p, at: pos) }
            logs.append(contentsOf: makeSets(rowSpec, isDeload: pos.isDeload,
                                             includeWarmups: programme.includeWarmups, bodyweight: bw,
                                             session: session, context: context))
        }
        session.setLogs = logs
        RebuildService.stampPlanVersion(on: session)
    }

    /// Minimal description of an exercise slot, enough to generate its set-log rows. Lets us
    /// build rows from either a stored prescription or a freshly computed blueprint (session swap).
    private struct SetSpec {
        let order: Int
        let exerciseID: String
        let exerciseName: String
        let primaryMuscle: Muscle
        let secondaryMuscles: [Muscle]
        let role: ExerciseRole
        var currentLoad: Double
        var currentRepTarget: Int
        let repMin: Int
        var currentRIR: Double
        var sets: Int
        let loadIncrement: Double
        var specialSet: SpecialSet
        let loadMode: LoadMode
        let bodyweightFactor: Double
        let unitCount: Int
        let metric: SetMetric
    }

    /// Muscle attribution for a prescription. Its own snapshot wins; when it has none (a template
    /// row written before secondary muscles were stored) fall back to the catalog, so existing
    /// programmes carry indirect volume without needing a migration of their own.
    private static func muscles(for p: ExercisePrescription) -> (primary: Muscle, secondary: [Muscle]) {
        let secondary = p.secondaryMuscles
        if !secondary.isEmpty { return (p.primaryMuscle, secondary) }
        return (p.primaryMuscle, ExerciseCatalog.shared.exercise(id: p.exerciseID)?.secondaryMuscles ?? [])
    }

    private static func spec(from p: ExercisePrescription) -> SetSpec {
        let m = muscles(for: p)
        return SetSpec(order: p.order, exerciseID: p.exerciseID, exerciseName: p.exerciseName,
                       primaryMuscle: m.primary, secondaryMuscles: m.secondary, role: p.role,
                       currentLoad: p.currentLoad, currentRepTarget: p.currentRepTarget, repMin: p.repMin,
                       currentRIR: p.currentRIR, sets: p.sets, loadIncrement: p.loadIncrement,
                       specialSet: p.specialSet, loadMode: p.loadMode, bodyweightFactor: p.bodyweightFactor,
                       unitCount: p.unitCount, metric: p.metric)
    }

    /// Resolve the concrete rows for a week. Most weeks use the live prescription verbatim; a
    /// deload is deliberately re-derived from the latest real accumulation performance so stale
    /// mutable state cannot turn a recovery session into a normal progression. `baseSets` is the
    /// full-volume source of truth, avoiding both a missed reduction and a second halving.
    private static func materializedSpec(from p: ExercisePrescription, at pos: BlockPosition,
                                         preDeloadLoad: Double?) -> SetSpec {
        var result = spec(from: p)
        if p.day?.programme?.isRebuild == true {
            let phase = RebuildPhase.at(week: pos.week)
            result.sets = RebuildService.workingSetCount(exerciseID: p.exerciseID, role: p.role,
                week: pos.week, recoveryLimit: p.rebuildSetLimit)
            result.currentRIR = phase.rir
            result.specialSet = .none
            return result
        }
        let targetRIR = Periodization.targetRIR(at: pos)
        result.currentRIR = targetRIR
        guard pos.isDeload else { return result }

        let reducedSets = max(1, Int((Double(p.baseSets) * Periodization.volumeMultiplier(at: pos)).rounded()))
        // With no usable history, a skip may already have staged the recovery prescription. Do not
        // apply the load reduction twice; the RIR/sets/reps trio is the durable phase signature.
        let alreadyStaged = preDeloadLoad == nil
            && p.sets == reducedSets && p.currentRepTarget == p.repMin
            && abs(p.currentRIR - targetRIR) < 0.001
        if !alreadyStaged {
            result.currentLoad = ProgressionEngine.deloadLoad(
                currentLoad: preDeloadLoad ?? p.currentLoad,
                loadIncrement: p.loadIncrement,
                loadMode: p.loadMode)
        }
        result.currentRepTarget = p.repMin
        result.sets = reducedSets
        return result
    }

    /// Latest usable load for each prescription slot before a deload. Week order wins over wall
    /// clock order because a backfilled workout may be performed later in real time; deload week N
    /// must only look at accumulation weeks < N. Travel and temporarily excluded work intentionally
    /// cannot teach the standing programme a load.
    private static func latestAccumulationLoads(programme: Programme, dayIndex: Int, beforeWeek: Int,
                                                context: ModelContext) -> [Int: Double] {
        let id = programme.uuid
        let all = (try? context.fetch(FetchDescriptor<WorkoutSession>(
            predicate: #Predicate { $0.programmeID == id && $0.dayIndex == dayIndex && $0.isComplete
                && !$0.isTravel }))) ?? []
        let candidates = all.filter { $0.date >= (programme.baselineResetAt ?? .distantPast) }
            .filter {
                $0.week < beforeWeek
                    && !programme.position(week: $0.week).isDeload
            }
            .sorted { ($0.week, $0.date) > ($1.week, $1.date) }

        var loads: [Int: Double] = [:]
        for session in candidates {
            for p in programme.sortedDays.first(where: { $0.dayIndex == dayIndex })?.sortedPrescriptions ?? []
                where loads[p.order] == nil {
                let rows = session.sortedLogs.filter {
                    $0.order == p.order && $0.exerciseID == p.exerciseID && !$0.isWarmup
                        && $0.countsForProgression && !$0.excludesProgrammeProgression && $0.completed
                }
                if let load = representativeLoad(rows) { loads[p.order] = load }
            }
        }
        return loads
    }

    /// Seed a new block from the prior block's second accumulation week — the point the programme
    /// promises to resemble — and cap that load by what the athlete could repeat at the new block's
    /// high-RIR target. The worst qualifying set in the reference session wins, then the result is
    /// rounded in the easier direction. Travel, deload and temporary-equipment work never teach it.
    private static func newBlockSeedLoad(for p: ExercisePrescription, programme: Programme,
                                         dayIndex: Int, completedWeek: BlockPosition,
                                         context: ModelContext) -> Double? {
        guard completedWeek.isDeload, p.loadMode != .bodyweight else {
            return p.loadMode == .bodyweight ? 0 : nil
        }
        let id = programme.uuid
        let sessions = (try? context.fetch(FetchDescriptor<WorkoutSession>(
            predicate: #Predicate { $0.programmeID == id && $0.dayIndex == dayIndex
                && $0.isComplete && !$0.isTravel && !$0.isBonus }))) ?? []
        let blockLength = programme.accumulationWeeks + 1
        let blockStartWeek = (completedWeek.blockNumber - 1) * blockLength + 1
        let referenceWeek = blockStartWeek + min(1, max(0, programme.accumulationWeeks - 1))
        let candidates = sessions.filter { session in
            guard session.date >= (programme.baselineResetAt ?? .distantPast) else { return false }
            let pos = programme.position(week: session.week)
            return pos.blockNumber == completedWeek.blockNumber && !pos.isDeload
        }.sorted { left, right in
            let leftDistance = abs(left.week - referenceWeek)
            let rightDistance = abs(right.week - referenceWeek)
            if leftDistance != rightDistance { return leftDistance < rightDistance }
            if left.week != right.week { return left.week < right.week }
            return left.date > right.date
        }

        for session in candidates {
            let rows = session.sortedLogs.filter {
                $0.order == p.order && $0.exerciseID == p.exerciseID && !$0.isWarmup
                    && $0.countsForProgression && !$0.excludesProgrammeProgression && $0.completed
            }
            guard let reference = representativeLoad(rows) else { continue }

            var seed = reference
            if p.metric == .reps {
                let targetRIR = Periodization.targetRIR(at: programme.position(week: completedWeek.week + 1))
                let capacityReps = p.repMin + Int(ceil(targetRIR))
                let safeLoads = rows.compactMap { log -> Double? in
                    guard log.e1RM > 0 else { return nil }
                    let effective = Estimators.loadFor(e1RM: log.e1RM, reps: capacityReps)
                    let bodyweight = log.bodyweightAtTime > 0
                        ? log.bodyweightAtTime : currentBodyweight(context: context)
                    let combined = p.loadMode.displayed(forEffective: effective,
                                                        bodyweight: bodyweight,
                                                        factor: p.bodyweightFactor)
                    return max(0, combined / Double(max(1, p.unitCount)))
                }
                switch p.loadMode {
                case .total, .added:
                    if let cap = safeLoads.min() { seed = min(seed, cap) }
                case .assisted:
                    if let cap = safeLoads.max() { seed = max(seed, cap) }
                case .bodyweight:
                    seed = 0
                }
            }

            let increment = p.loadIncrement > 0 ? p.loadIncrement : programme.units.smallIncrement
            let steps = seed / increment
            let rounded: Double
            switch p.loadMode {
            case .total, .added:
                rounded = steps.rounded(.down) * increment
            case .assisted:
                rounded = steps.rounded(.up) * increment
            case .bodyweight:
                rounded = 0
            }
            return p.loadMode == .total && reference > 0 ? max(increment, rounded) : max(0, rounded)
        }
        return nil
    }

    /// One-time repair for programmes whose first week of Block 2+ was already staged by the old
    /// unconditional `blockStart × 1.04` rule before this build was installed. Only still-open days
    /// in that first week are eligible. Completed days and any in-progress workout with a logged set
    /// are left untouched; an unstarted/empty materialised session is safely rebuilt so Today changes
    /// immediately. The per-block marker prevents a later manual edit from being mistaken for legacy
    /// state on a subsequent launch.
    @discardableResult
    static func repairOpenLegacyNewBlockSeedIfNeeded(
        _ programme: Programme,
        context: ModelContext,
        defaults: UserDefaults = .standard
    ) -> Int {
        guard programme.baselineResetAt == nil else { return 0 }
        let next = nextUp(for: programme, context: context)
        guard next.week <= programme.totalWeeks else { return 0 }
        let position = programme.position(week: next.week)
        guard position.blockNumber > 1, position.accumulationWeek == 1, !position.isDeload else {
            return 0
        }

        let key = "werk.new-block-seed-repair-v1.\(programme.uuid).block-\(position.blockNumber)"
        guard !defaults.bool(forKey: key) else { return 0 }
        // Mark this applicable block now: even if history is unavailable, a later launch must not
        // reinterpret an athlete's manual correction as legacy state.
        defaults.set(true, forKey: key)

        let id = programme.uuid
        let nextWeek = next.week
        let sessions = (try? context.fetch(FetchDescriptor<WorkoutSession>(
            predicate: #Predicate { $0.programmeID == id && $0.week == nextWeek }))) ?? []
        let resolvedDays = Set(sessions.filter(resolvesProgrammeSlot).map(\.dayIndex))
        let previous = programme.position(week: next.week - 1)
        guard previous.isDeload else { return 0 }

        var repaired = 0
        var rebuilt: [WorkoutSession] = []
        for day in programme.sortedDays where !resolvedDays.contains(day.dayIndex) {
            let pendingProgrammeSessions = sessions.filter {
                $0.dayIndex == day.dayIndex && !$0.isComplete && !$0.isSkipped && !$0.isTravel
            }
            // Preserve any workout where real logging has begun. Completion will sync the standing
            // prescription from those actual sets, which is safer than rewriting underneath it.
            guard !pendingProgrammeSessions.contains(where: {
                $0.sortedLogs.contains { !$0.isWarmup && $0.completed }
            }) else { continue }

            var repairedDay = false
            for p in day.sortedPrescriptions where !p.oneOff {
                guard let seed = newBlockSeedLoad(for: p, programme: programme,
                                                  dayIndex: day.dayIndex,
                                                  completedWeek: previous, context: context)
                else { continue }
                p.currentLoad = seed
                p.blockStartLoad = seed
                p.currentRepTarget = p.repMin
                p.currentRIR = Periodization.targetRIR(at: position)
                p.sets = p.baseSets
                repaired += 1
                repairedDay = true
            }
            if repairedDay { rebuilt.append(contentsOf: pendingProgrammeSessions) }
        }

        for session in rebuilt {
            rebuildAllRows(session: session, programme: programme, context: context)
        }
        if repaired > 0 { try? context.save() }
        return repaired
    }

    private static func spec(from bp: PrescriptionBlueprint, order: Int,
                             load: Double? = nil, repTarget: Int? = nil) -> SetSpec {
        SetSpec(order: order, exerciseID: bp.exerciseID, exerciseName: bp.exerciseName,
                primaryMuscle: bp.primaryMuscle, secondaryMuscles: bp.secondaryMuscles, role: bp.role,
                currentLoad: load ?? bp.initialLoad, currentRepTarget: repTarget ?? bp.repMin, repMin: bp.repMin,
                currentRIR: bp.targetRIR, sets: bp.sets, loadIncrement: bp.loadIncrement,
                specialSet: bp.specialSet, loadMode: bp.loadMode, bodyweightFactor: bp.bodyweightFactor,
                unitCount: bp.unitCount, metric: bp.metric)
    }

    // Drop-set shape: after the top set, strip ~20% and rep out again, twice, with no rest between.
    // Editable here rather than scattered as magic numbers.
    private static let dropSetDropCount = 2
    static let dropSetReduction = 0.20

    // Rest-pause shape: a top set taken near failure at the working load, then the SAME load racked
    // and squeezed for a couple of short bursts with only a brief rest between (the UI starts a 15s
    // timer). Only the top counts for progression; the bursts are bonus stimulus, like drop sub-sets.
    private static let restPauseBurstCount = 2
    static let restPauseIntraRestSeconds = 15

    /// The next drop-set load below `load`, rounded to a loadable step. Shared by the set-builder and
    /// the in-session editor so a manual top-set change re-derives drops the same way they were built.
    static func nextDropLoad(_ load: Double, increment: Double) -> Double {
        Estimators.round(load * (1 - dropSetReduction), to: increment > 0 ? increment : Units.kg.smallIncrement)
    }

    // MARK: - In-session edit cascade (edit a set → fill the sets below it)

    /// A non-counting continuation sub-set of an intensity cluster — a reduced drop OR a rest-pause
    /// burst. These aren't "sets" the athlete counts, aren't valid clone templates, and keep their
    /// own rep inputs (reps never cascade into them). Load cascade is handled separately:
    /// drops re-derive a descending ladder (`recomputeDropLoads`), rest-pause bursts sit at the
    /// anchor's load and simply follow a load edit like a straight set.
    private static func isContinuation(_ log: SetLog) -> Bool {
        !log.countsForProgression && (log.specialSet == .dropSet || log.specialSet == .restPause)
    }

    /// `sets` = all set logs of ONE exercise. Editing `edited`'s load fills it down to the
    /// not-yet-completed working sets below (warm-ups and already-logged sets are left alone), then
    /// re-derives the drop ladder from the top load. No-op when editing a warm-up or a reduced drop.
    static func cascadeLoad(in sets: [SetLog], from edited: SetLog, increment: Double) {
        guard !edited.isWarmup, !edited.isDropContinuation else { return }
        let working = sets.filter { !$0.isWarmup }.sorted { $0.setIndex < $1.setIndex }
        guard let idx = working.firstIndex(where: { $0 === edited }) else { return }
        let load = edited.actualLoad
        for set in working[(idx + 1)...] where !set.completed && !set.isDropContinuation {
            if set.actualLoad != load { set.actualLoad = load }
        }
        recomputeDropLoads(in: sets, increment: increment)
    }

    /// Whether a set row shows the plain "BW" label at rest rather than the weight field. A zero-load
    /// bodyweight / added-load row reads as "BW", but it stays tappable so the athlete can put weight
    /// on it — the row swaps to the normal weight entry the moment it's tapped or holds a load.
    static func showsBodyweightLabel(_ log: SetLog) -> Bool {
        guard log.actualLoad <= 0, log.prescribedLoad <= 0 else { return false }
        if log.loadMode == .bodyweight { return true }
        return log.session?.isRebuild != true && log.metric != .duration
    }

    /// A pure-bodyweight movement the athlete has just loaded (a belt, a dumbbell). `.bodyweight`
    /// always renders and progresses as "BW", so the edited row and the not-yet-performed rows switch
    /// to `.added` ("+x kg"), and so does the prescription when these rows are its movement — so
    /// `complete` carries the added load into history, e1RM and next week. Completed bodyweight rows
    /// keep their mode (they really were bodyweight). Doesn't touch `templateRevision`.
    static func adoptAddedLoad(in sets: [SetLog], from edited: SetLog,
                               prescription p: ExercisePrescription?, fallbackIncrement: Double) {
        guard edited.loadMode == .bodyweight, edited.actualLoad > 0 else { return }
        for set in sets where set.loadMode == .bodyweight && (!set.completed || set === edited) {
            set.loadModeRaw = LoadMode.added.rawValue
        }
        guard let p, p.exerciseID == edited.exerciseID, p.loadMode == .bodyweight else { return }
        p.loadModeRaw = LoadMode.added.rawValue
        if p.loadIncrement <= 0 { p.loadIncrement = fallbackIncrement }
    }

    /// Reps counterpart of `cascadeLoad`. Cluster sub-sets (reduced drops, rest-pause bursts) keep
    /// their own rep inputs, so reps never cascade into (or out of) them.
    static func cascadeReps(in sets: [SetLog], from edited: SetLog) {
        guard !edited.isWarmup, !isContinuation(edited) else { return }
        let working = sets.filter { !$0.isWarmup }.sorted { $0.setIndex < $1.setIndex }
        guard let idx = working.firstIndex(where: { $0 === edited }) else { return }
        let reps = edited.actualReps
        for set in working[(idx + 1)...] where !set.completed && !isContinuation(set) {
            if set.actualReps != reps { set.actualReps = reps }
        }
    }

    /// Re-derive each reduced drop's load from the current drop-top load.
    static func recomputeDropLoads(in sets: [SetLog], increment: Double) {
        let working = sets.filter { !$0.isWarmup }.sorted { $0.setIndex < $1.setIndex }
        guard let topIdx = working.firstIndex(where: { $0.specialSet == .dropSet && $0.countsForProgression }) else { return }
        var load = working[topIdx].actualLoad
        for set in working[(topIdx + 1)...] where set.isDropContinuation {
            load = nextDropLoad(load, increment: increment)
            if !set.completed && set.actualLoad != load { set.actualLoad = load }
        }
    }

    /// Generate warm-up + working set placeholders for one slot. `forceNoProgression` marks every
    /// row as non-progressing (used by travel sessions, which must never feed the load decision).
    private static func makeSets(_ s: SetSpec, isDeload: Bool, includeWarmups: Bool, bodyweight: Double,
                                 session: WorkoutSession, context: ModelContext,
                                 forceNoProgression: Bool = false) -> [SetLog] {
        let isDeload = isDeload && !session.isRebuild
        var s = s
        var rebuildRIR: ClosedRange<Double>?
        if session.isRebuild && !session.isTravel {
            let phase = RebuildPhase.at(week: session.week)
            let readiness = session.recovery.readiness
            let affected = RebuildService.needsLighterSession(readiness: readiness)
            s.sets = RebuildService.workingSetCount(exerciseID: s.exerciseID, role: s.role,
                week: session.week, recoveryLimit: s.sets, readiness: readiness)
            rebuildRIR = phase.rirRange(lighter: affected)
            s.currentRIR = phase.rirRange(lighter: affected).upperBound
            s.specialSet = .none
        }
        var result: [SetLog] = []
        var index = 0
        let isBonus = session.isBonus

        func make(load: Double, reps: Int, warmup: Bool, special: SpecialSet,
                  countsForProgression: Bool = true) -> SetLog {
            let log = SetLog()
            log.order = s.order
            log.exerciseID = s.exerciseID
            log.exerciseName = s.exerciseName
            // Durable muscle attribution — the heat map reads this rather than re-deriving from the
            // catalog/prescription, both of which can be gone by the time it looks (see SetLog).
            log.primaryMuscleRaw = s.primaryMuscle.rawValue
            log.secondaryMusclesRaw = Muscle.encodeList(s.secondaryMuscles)
            log.setIndex = index
            log.isWarmup = warmup
            log.specialSetRaw = special.rawValue
            log.prescribedReps = reps
            log.prescribedLoad = load
            log.actualReps = reps
            log.actualLoad = load
            let defaultRIR = warmup ? 5 : isBonus ? 3 : s.currentRIR
            log.rir = defaultRIR
            log.prescribedRIR = warmup ? defaultRIR : rebuildRIR?.lowerBound ?? defaultRIR
            log.prescribedRIRUpperBound = warmup ? nil : rebuildRIR?.upperBound
            log.completed = false
            log.loadModeRaw = s.loadMode.rawValue
            log.bodyweightAtTime = bodyweight
            log.bodyweightFactor = s.bodyweightFactor
            log.unitCount = s.unitCount
            log.metricRaw = s.metric.rawValue
            let progresses = countsForProgression && !forceNoProgression && !isBonus
            log.countsForProgression = progresses
            log.excludesProgrammeProgression = isBonus
            log.session = session
            context.insert(log)
            index += 1
            return log
        }

        // The drop-set cluster: a top set at the working load, then descending-load drops to failure,
        // all with no rest between (the rows are tagged .dropSet, which the UI treats as continuous).
        // Only the top set counts for progression — the lighter drops are added stimulus, not a miss.
        func appendDropCluster() {
            result.append(make(load: s.currentLoad, reps: s.currentRepTarget, warmup: false, special: .dropSet))
            var dropLoad = s.currentLoad
            for _ in 0..<dropSetDropCount {
                dropLoad = nextDropLoad(dropLoad, increment: s.loadIncrement)
                guard dropLoad >= s.loadIncrement, dropLoad < s.currentLoad else { break }
                result.append(make(load: dropLoad, reps: 0, warmup: false,
                                   special: .dropSet, countsForProgression: false))
            }
        }

        // The rest-pause cluster: an anchor at the working load (this is the counting set), then the
        // SAME load re-racked for a couple of short bursts. Only the anchor drives progression; the
        // bursts are extra reps at a lower prescribed count. The 15s intra-rest is applied by the UI.
        func appendRestPauseCluster() {
            result.append(make(load: s.currentLoad, reps: s.currentRepTarget, warmup: false, special: .restPause))
            let burstReps = max(3, s.repMin / 2)
            for _ in 0..<restPauseBurstCount {
                result.append(make(load: s.currentLoad, reps: burstReps, warmup: false,
                                   special: .restPause, countsForProgression: false))
            }
        }

        // A timed hold is always straight sets (no warm-up ramp, no intensity clusters) — you just
        // hold for the target seconds; progression climbs the time then adds any load.
        if s.metric == .duration {
            for _ in 0..<max(1, s.sets) {
                result.append(make(load: s.currentLoad, reps: s.currentRepTarget, warmup: false, special: .none))
            }
            return result
        }

        // Warm-ups for heavier compound work only (when enabled for the programme).
        if includeWarmups && s.currentLoad > 0 && (s.role == .primary || s.role == .secondary) && !isDeload {
            result.append(make(load: Estimators.round(s.currentLoad * 0.5, to: s.loadIncrement), reps: 8, warmup: true, special: .none))
            result.append(make(load: Estimators.round(s.currentLoad * 0.75, to: s.loadIncrement), reps: 4, warmup: true, special: .none))
        }

        // Working sets.
        let workingCount = max(1, s.sets)
        if s.specialSet == .topSetBackoff && !isDeload {
            // One top set at the working load, then lighter backoff sets.
            result.append(make(load: s.currentLoad, reps: s.repMin, warmup: false, special: .topSetBackoff))
            let backoff = Estimators.round(s.currentLoad * 0.9, to: s.loadIncrement)
            for _ in 1..<workingCount {
                result.append(make(load: backoff, reps: s.currentRepTarget, warmup: false, special: .backoff))
            }
        } else if s.specialSet == .dropSet && !isDeload && s.currentLoad > 0 {
            // Straight working sets, then a real drop set on the final set (top + descending drops).
            for _ in 0..<max(0, workingCount - 1) {
                result.append(make(load: s.currentLoad, reps: s.currentRepTarget, warmup: false, special: .none))
            }
            appendDropCluster()
        } else if s.specialSet == .restPause && !isDeload && s.currentLoad > 0 {
            // Straight working sets, then a rest-pause cluster on the final set (anchor + short bursts).
            for _ in 0..<max(0, workingCount - 1) {
                result.append(make(load: s.currentLoad, reps: s.currentRepTarget, warmup: false, special: .none))
            }
            appendRestPauseCluster()
        } else {
            for i in 0..<workingCount {
                // Tag the final set with any intensity technique.
                let isLast = i == workingCount - 1
                let special: SpecialSet = (isLast && !isDeload) ? s.specialSet : .none
                result.append(make(load: s.currentLoad, reps: s.currentRepTarget, warmup: false,
                                   special: special == .topSetBackoff ? .none : special))
            }
        }
        return result
    }

    // MARK: - Exercise swap

    enum SwapScope { case thisSession, futureWeeks }

    /// Replace the movement in a slot with a different one (same role).
    /// `.futureWeeks` rewrites the prescription template so progression continues on the new lift,
    /// starting with today's remaining sets; `.thisSession` only changes the current session's rows
    /// and leaves the programme untouched. Either way, sets already logged today stay on the lift
    /// they were performed on — only the unlogged work moves to the new movement.
    static func swap(prescription p: ExercisePrescription, to def: ExerciseDef, scope: SwapScope,
                     input: TrainingInput, session: WorkoutSession?,
                     programme: Programme, context: ModelContext) {
        if programme.isRebuild, let session,
           session.workingSets(forOrder: p.order).contains(where: \.completed) { return }
        var input = input
        input.essentials = programme.isEssentials
        var bp = ProgrammeFactory.makePrescription(def: def, role: p.role, input: input)
        if programme.isEssentials {
            bp.sets = p.baseSets
            bp.specialSet = .none
            bp.targetRIR = p.day?.isBonus == true ? 3 : 2
        }
        if programme.isRebuild {
            bp.sets = p.rebuildSetLimit ?? 2
            // Reps and hold seconds are different units. A timed substitute keeps its own range.
            if bp.metric == p.metric { bp.repMin = p.repMin; bp.repMax = p.repMax }
            bp.targetRIR = 5
            bp.specialSet = .none
            bp.initialLoad = bp.loadIncrement > 0 ? (bp.initialLoad * 0.55 / bp.loadIncrement).rounded(.down) * bp.loadIncrement : 0
            bp.loadEstimated = false
            if let session {
                var recovery = session.recovery
                recovery.stoppedOrders.removeAll { $0 == p.order }
                recovery.adjustmentNotes.append("Trying \(def.name) with a light starting load. Stop if symptoms rise.")
                session.recovery = recovery
            }
        }
        // A swap is often a return to a lift already trained in this programme. Reconstruct the
        // next earned double-progression step from that lift's latest real session instead of
        // throwing away its history and falling back to a generic cold-start estimate.
        let resume = programme.isRebuild ? nil : exerciseResumeState(exerciseID: def.id, blueprint: bp,
                                         targetUnit: programme.units, context: context)
        if resume == nil, programme.baselineResetAt != nil, !programme.isRebuild {
            bp.initialLoad = BaselineService.resetLoad(for: bp, programme: programme, input: input, context: context)
            bp.loadEstimated = false
            bp.loadSource = .resetEstimate
        }
        let resumedLoad = resume?.load ?? bp.initialLoad
        let resumedRepTarget = resume?.repTarget ?? bp.repMin
        switch scope {
        case .futureWeeks:
            programme.templateRevision += 1
            p.exerciseID = bp.exerciseID
            p.exerciseName = bp.exerciseName
            p.primaryMuscleRaw = bp.primaryMuscle.rawValue
            p.secondaryMusclesRaw = Muscle.encodeList(bp.secondaryMuscles)
            p.sets = bp.sets
            p.baseSets = bp.sets
            p.repMin = bp.repMin
            p.repMax = bp.repMax
            p.targetRIR = bp.targetRIR
            p.restSeconds = bp.restSeconds
            p.specialSetRaw = bp.specialSet.rawValue
            p.progressionRuleRaw = bp.progressionRule.rawValue
            p.loadIncrement = bp.loadIncrement
            p.loadModeRaw = bp.loadMode.rawValue
            p.bodyweightFactor = bp.bodyweightFactor
            p.loadEstimated = resume == nil && bp.loadEstimated
            p.loadSource = resume == nil ? bp.loadSource : .historySeed
            p.unitCount = bp.unitCount
            p.unilateral = bp.unilateral
            p.metricRaw = bp.metric.rawValue
            p.currentLoad = resumedLoad
            p.currentRepTarget = resumedRepTarget
            p.currentRIR = bp.targetRIR
            p.blockStartLoad = resume?.blockStartLoad ?? bp.initialLoad
            // The blueprint's RIR is a week-1 value (3); resync the prescription to the session's week
            // so ProgrammeView and the coach grounding match the rows (which rebuildLogs already fixes).
            if let session {
                syncWeekRIR(p, at: programme.position(week: session.week))
            }
            // Rebuild the swapped slot in EVERY already-materialised open session for this day, from
            // week 1 up (not just the swap's week onward): an earlier open slot, e.g. a skipped week
            // that nextUp can still offer, would otherwise resurface the old lift. A slot that already
            // holds logged work (the session being trained) keeps those rows on the old lift and only
            // its unlogged tail moves. Today renders session ROWS, so a pre-built session left on the
            // old movement looks exactly like the swap not sticking. The day index comes from the
            // session first: `p.day` can be nil/detached, which silently skipped this before.
            let dayIndex = session?.dayIndex ?? p.day?.dayIndex
                ?? programme.allDays.first { $0.prescriptions?.contains { $0 === p } == true }?.dayIndex ?? -1
            propagateSwapToFutureSessions(order: p.order, spec: spec(from: p),
                                          fromWeek: 1, dayIndex: dayIndex, preservingLoggedWork: true,
                                          programme: programme, context: context)
        case .thisSession:
            if let session {
                rebuildUnloggedLogs(spec(from: bp, order: p.order, load: resumedLoad,
                                         repTarget: resumedRepTarget),
                                    in: session, programme: programme, context: context)
            }
        }
        try? context.save()
    }

    // MARK: - Special-set technique (straight ↔ drop set ↔ rest-pause ↔ AMRAP finisher)

    /// Change a slot's intensity technique on its final full working set. Completed full sets are
    /// preserved; only the still-unperformed tail is reshaped. This lets someone finish set two,
    /// decide they do not want to strip plates, and turn the final drop cluster into rest-pause
    /// without losing either logged work or edits to the working load.
    ///
    /// The full-load anchor remains a progression-bearing row (and is therefore labelled "Set").
    /// Only the lighter drops / short rest-pause bursts are continuation rows labelled Drop / R-P.
    /// The prescription is updated too, so the choice carries into future weeks.
    static func canConvertTechnique(order: Int, in session: WorkoutSession) -> Bool {
        guard !session.isExtraSession, !session.isRebuild else { return false }
        let slot = session.sortedLogs.filter { $0.order == order && !$0.isWarmup }
        // Once any continuation has been performed, changing the cluster would rewrite real work.
        guard !slot.contains(where: { isContinuation($0) && $0.completed }) else { return false }
        // Stay editable until the final full set is ticked, not merely until set one is ticked.
        return slot.last(where: { !isContinuation($0) })?.completed == false
    }

    static func convertTechnique(order: Int, to special: SpecialSet, in session: WorkoutSession,
                                 programme: Programme, context: ModelContext) {
        guard !programme.isRebuild else { return }
        guard let p = prescription(forOrder: order, dayIndex: session.dayIndex, in: programme),
              p.specialSet != special,
              special == .none || special == .dropSet || special == .restPause || special == .amrapFinisher,
              canConvertTechnique(order: order, in: session) else { return }
        p.specialSetRaw = special.rawValue

        let slot = session.sortedLogs.filter { $0.order == order }
        let continuations = slot.filter { !$0.isWarmup && isContinuation($0) }
        // The guard above guarantees completed continuation work is absent, so these are safe to
        // replace. Completed full sets and warm-ups remain the same model objects.
        for row in continuations { context.delete(row) }

        let primary = slot.filter { !$0.isWarmup && !isContinuation($0) }
        guard let anchor = primary.last, !anchor.completed else { return }
        for row in primary where !row.completed {
            row.specialSetRaw = SpecialSet.none.rawValue
            row.countsForProgression = true
        }

        let pos = programme.position(week: session.week)
        // AMRAP only retags the last set (no continuation rows), so it works at bodyweight too.
        if !pos.isDeload, special != .none, special == .amrapFinisher || anchor.actualLoad > 0 {
            // The anchor carries the technique structurally but remains a normal full set for
            // labelling and progression. Only rows cloned beneath it are continuation work.
            anchor.specialSetRaw = special.rawValue
            anchor.countsForProgression = true
            appendTechniqueContinuations(after: anchor, special: special, prescription: p,
                                         session: session, context: context)
        }
        try? context.save()
    }

    /// Append the non-counting tail of a drop/rest-pause cluster beneath its full-load anchor.
    /// Kept separate from `makeSets` because an in-session conversion must preserve completed rows
    /// instead of deleting and regenerating the whole exercise.
    private static func appendTechniqueContinuations(after anchor: SetLog, special: SpecialSet,
                                                     prescription p: ExercisePrescription,
                                                     session: WorkoutSession, context: ModelContext) {
        switch special {
        case .dropSet:
            var load = anchor.actualLoad
            for offset in 1...dropSetDropCount {
                load = nextDropLoad(load, increment: p.loadIncrement)
                guard load >= p.loadIncrement, load < anchor.actualLoad else { break }
                let row = cloneStraightSet(from: anchor, session: session, context: context)
                row.setIndex = anchor.setIndex + offset
                row.specialSetRaw = SpecialSet.dropSet.rawValue
                row.countsForProgression = false
                row.prescribedLoad = load
                row.actualLoad = load
                row.prescribedReps = 0
                row.actualReps = 0
            }
        case .restPause:
            let burstReps = max(3, p.repMin / 2)
            for offset in 1...restPauseBurstCount {
                let row = cloneStraightSet(from: anchor, session: session, context: context)
                row.setIndex = anchor.setIndex + offset
                row.specialSetRaw = SpecialSet.restPause.rawValue
                row.countsForProgression = false
                row.prescribedReps = burstReps
                row.actualReps = burstReps
            }
        case .none, .topSetBackoff, .backoff, .myoReps, .amrapFinisher:
            break
        }
    }

    // MARK: - Coach live-session mutations (skip / set count / load)

    /// The prescription driving a slot, if any (used to resolve the load increment and future-weeks
    /// edits). Matched by the session's own `dayIndex`.
    static func prescription(forOrder order: Int, dayIndex: Int, in programme: Programme) -> ExercisePrescription? {
        programme.allDays.first { $0.dayIndex == dayIndex }?
            .sortedPrescriptions.first { $0.order == order }
    }

    /// Use the performed lift's equipment after a session-only swap. The template may still be
    /// a machine while today's rows are dumbbells with a different load increment.
    static func loadIncrement(forOrder order: Int, in session: WorkoutSession,
                                      programme: Programme) -> Double {
        let p = prescription(forOrder: order, dayIndex: session.dayIndex, in: programme)
        let inc: Double
        // The unlogged rows are the ones being edited; after a mid-session swap the slot's first
        // rows are the replaced lift's logged sets.
        let working = session.workingSets(forOrder: order)
        if let row = working.first(where: { !$0.completed }) ?? working.last, row.exerciseID != p?.exerciseID,
           let def = ExerciseCatalog.shared.exercise(id: row.exerciseID) {
            inc = ProgrammeFactory.loadIncrement(def: def, units: programme.units)
        } else {
            inc = p?.loadIncrement ?? 0
        }
        return inc > 0 ? inc : programme.units.smallIncrement
    }

    /// The sets an athlete counts as "sets": non-warmup, non-reduced-drop rows (straight sets, a top
    /// set, backoff sets, and a drop-cluster top — but not the lighter drop sub-sets).
    private static func primaryWorkingSets(forOrder order: Int, in session: WorkoutSession) -> [SetLog] {
        session.sortedLogs.filter { $0.order == order && !$0.isWarmup && !isContinuation($0) }
    }

    /// How many sets the athlete counts on a slot right now — what the card's set-count control
    /// displays, and the same definition `setSetCount` targets.
    static func workingSetCount(forOrder order: Int, in session: WorkoutSession) -> Int {
        primaryWorkingSets(forOrder: order, in: session).count
    }

    /// The same "sets" count over an arbitrary run of one slot's rows — one card's share of a slot
    /// after a mid-session swap split it between two lifts.
    static func primarySetCount(in rows: [SetLog]) -> Int {
        rows.filter { !$0.isWarmup && !isContinuation($0) }.count
    }

    /// The fewest sets a slot can be reduced to: already-logged work is never discarded, so the
    /// floor is however many working sets are already ticked (minimum 1).
    static func minimumSetCount(forOrder order: Int, in session: WorkoutSession) -> Int {
        max(1, primaryWorkingSets(forOrder: order, in: session).filter(\.completed).count)
    }

    /// Reassign contiguous `setIndex` (0,1,2,…) over one slot's rows in their current sorted order.
    /// `setIndex` is slot-local and safe to renumber; `order` is the join key to the prescription and
    /// must NEVER be renumbered.
    private static func renumberSetIndices(forOrder order: Int, in session: WorkoutSession) {
        for (i, row) in session.sortedLogs.filter({ $0.order == order }).enumerated() where row.setIndex != i {
            row.setIndex = i
        }
    }

    private static func cloneStraightSet(from template: SetLog, session: WorkoutSession,
                                         context: ModelContext) -> SetLog {
        let log = SetLog()
        log.order = template.order
        log.exerciseID = template.exerciseID
        log.exerciseName = template.exerciseName
        log.isWarmup = false
        // Clone the template's technique so a backoff set clones as a backoff set (not a plain set at
        // the top-set load), and a plain set clones as plain.
        log.specialSetRaw = template.specialSetRaw
        log.prescribedReps = template.prescribedReps
        log.prescribedLoad = template.prescribedLoad
        log.actualReps = template.actualReps
        log.actualLoad = template.actualLoad
        log.rir = template.rir
        log.prescribedRIR = template.prescribedRIR
        log.prescribedRIRUpperBound = template.prescribedRIRUpperBound
        log.completed = false
        // Snapshots must be copied from a sibling ROW, not the prescription: after a this-session swap
        // the prescription still describes the old movement.
        log.loadModeRaw = template.loadModeRaw
        log.bodyweightAtTime = template.bodyweightAtTime
        log.bodyweightFactor = template.bodyweightFactor
        log.unitCount = template.unitCount
        log.countsForProgression = template.countsForProgression
        log.excludesProgrammeProgression = template.excludesProgrammeProgression
        // `metricRaw` was previously missed here, which silently turned an added plank row into a
        // reps set — and with it produced a bogus e1RM (SetLog.e1RM is gated on `.reps`).
        log.metricRaw = template.metricRaw
        log.primaryMuscleRaw = template.primaryMuscleRaw
        log.secondaryMusclesRaw = template.secondaryMusclesRaw
        log.session = session
        context.insert(log)
        return log
    }

    /// Drop the NOT-yet-completed rows (warm-ups + working) of one slot from today's session. Any
    /// already-completed set stays (real logged work is never discarded); the prescription is left
    /// untouched. If nothing was completed, the slot has no working sets left, so `complete()`'s
    /// empty-guard simply skips it — the lift doesn't progress this week, exactly the "skip it today"
    /// behaviour. `order` is never renumbered.
    /// Append one more working set to a slot — used when editing a past session to log sets that
    /// weren't completed at the time. Clones a plain working set from the slot (so load-model
    /// snapshots, exercise id and technique carry over) as an incomplete straight set at the end.
    @discardableResult
    static func addSet(toOrder order: Int, in session: WorkoutSession, context: ModelContext) -> SetLog? {
        let slot = session.sortedLogs.filter { $0.order == order }
        // Prefer a plain/backoff working set as the template; fall back to any working row, then any row.
        let template = slot.last { !$0.isWarmup && !isContinuation($0) && ($0.specialSet == .none || $0.specialSet == .backoff) }
            ?? slot.last { !$0.isWarmup && !isContinuation($0) }
            ?? slot.last
        guard let template else { return nil }
        let new = cloneStraightSet(from: template, session: session, context: context)
        new.specialSetRaw = SpecialSet.none.rawValue   // a hand-added set is a plain working set
        new.countsForProgression = true
        new.setIndex = (slot.map(\.setIndex).max() ?? -1) + 1
        renumberSetIndices(forOrder: order, in: session)
        try? context.save()
        return new
    }

    /// Remove a single logged set (used from the past-session editor). Renumbers the slot so
    /// `setIndex` stays contiguous.
    static func deleteSet(_ log: SetLog, context: ModelContext) {
        let order = log.order
        let session = log.session
        context.delete(log)
        if let session { renumberSetIndices(forOrder: order, in: session) }
        try? context.save()
    }

    static func removeExercise(order: Int, from session: WorkoutSession, context: ModelContext) {
        for log in (session.setLogs ?? []) where log.order == order && !log.completed {
            context.delete(log)
        }
        renumberSetIndices(forOrder: order, in: session)
        try? context.save()
    }

    /// Change the number of working sets for one slot this session, clamped so completed sets are
    /// never removed. Returns the resulting primary-set count (so the coach receipt reports what
    /// actually happened, not just what was asked). The *adjustable* pool is the repeatable working
    /// sets — plain straight sets and top-set-scheme backoff sets — added or trimmed while any terminal
    /// singleton technique (a top set, a drop-cluster top, an AMRAP/myo/rest-pause finisher) and the
    /// reduced drops are preserved intact.
    @discardableResult
    static func setSetCount(order: Int, to count: Int, in session: WorkoutSession,
                            programme: Programme, context: ModelContext) -> Int {
        let rows = session.sortedLogs.filter { $0.order == order }
        let working = rows.filter { !$0.isWarmup && !isContinuation($0) }
        let adjustable = working
            .filter { $0.specialSet == .none || $0.specialSet == .backoff }
            .sorted { $0.setIndex < $1.setIndex }
        let terminalCount = working.count - adjustable.count      // top set / drop top / finisher
        let completedPrimary = working.filter(\.completed).count

        var requested = count
        if programme.isRebuild {
            let p = prescription(forOrder: order, dayIndex: session.dayIndex, in: programme)
            let limit = RebuildService.workingSetCount(exerciseID: working.first?.exerciseID ?? p?.exerciseID ?? "",
                role: p?.role ?? .accessory, week: session.week,
                recoveryLimit: p?.rebuildSetLimit, readiness: session.recovery.readiness)
            requested = min(count, limit)
        }
        let n = max(requested, completedPrimary)                      // never below already-logged work
        let desiredAdjustable = max(0, n - terminalCount)
        let completedAdjustable = adjustable.filter(\.completed).count
        let target = max(desiredAdjustable, completedAdjustable)
        guard target != adjustable.count else { return working.count }

        if target > adjustable.count {
            // Grow: clone the last incomplete adjustable set (else the last one) and splice the new
            // rows in right after it, bumping any trailing terminal set up so it stays last.
            guard let template = adjustable.last(where: { !$0.completed }) ?? adjustable.last else { return working.count }
            let extra = target - adjustable.count
            let insertAfter = template.setIndex
            for row in rows where row.setIndex > insertAfter { row.setIndex += extra }
            for k in 0..<extra { cloneStraightSet(from: template, session: session, context: context).setIndex = insertAfter + 1 + k }
        } else {
            // Shrink: delete trailing INCOMPLETE adjustable sets, highest setIndex first.
            var removable = adjustable.filter { !$0.completed }.sorted { $0.setIndex > $1.setIndex }
            var toRemove = adjustable.count - target
            while toRemove > 0, let row = removable.first {
                context.delete(row); removable.removeFirst(); toRemove -= 1
            }
        }
        renumberSetIndices(forOrder: order, in: session)
        try? context.save()
        return primaryWorkingSets(forOrder: order, in: session).count
    }

    /// Re-prescribe the load on a slot's REMAINING (incomplete) working sets to an absolute displayed
    /// value, plate-rounded, then re-derive any drop ladder. Completed sets, warm-ups, and reduced
    /// drops are left alone; bodyweight movements are a no-op (their displayed load is inert). The
    /// template prescription is NOT touched — `complete()` re-syncs `currentLoad` from the heaviest
    /// completed set, so a change carries into future weeks only if the athlete actually completes it.
    static func adjustLoad(order: Int, to load: Double, in session: WorkoutSession,
                           programme: Programme, context: ModelContext) {
        let inc = loadIncrement(forOrder: order, in: session, programme: programme)
        let slot = session.sortedLogs.filter { $0.order == order }
        let newLoad = Estimators.round(load, to: inc)
        // In a top-set/backoff scheme the new load is the TOP-set load; backoff sets keep their
        // lighter ratio (mirrors makeSets' 0.9×) rather than being flattened up to the top weight.
        let hasTopSet = slot.contains { $0.specialSet == .topSetBackoff }
        let backoffLoad = Estimators.round(newLoad * 0.9, to: inc)
        for row in slot where !row.isWarmup && !row.completed && !row.isDropContinuation && row.loadMode != .bodyweight {
            let value = (hasTopSet && row.specialSet == .backoff) ? backoffLoad : newLoad
            row.actualLoad = value
            row.prescribedLoad = value
        }
        recomputeDropLoads(in: slot, increment: inc)
        try? context.save()
    }

    /// Change the target reps on the remaining primary sets of one exercise for this session.
    /// Completed work, warm-ups and continuation bursts keep their recorded/specialised targets.
    @discardableResult
    static func adjustReps(order: Int, to reps: Int, in session: WorkoutSession,
                           context: ModelContext) -> Int {
        let target = min(max(1, reps), 100)
        for row in session.sortedLogs where row.order == order && !row.isWarmup && !row.completed
            && !isContinuation(row) {
            row.prescribedReps = target
            row.actualReps = target
        }
        try? context.save()
        return target
    }

    /// Keep a coach-planned one-session adaptation from teaching the normal programme the hotel's
    /// equipment limit. The sets are still logged and credited; only progression is suppressed.
    static func excludeFromProgrammeProgression(order: Int, in session: WorkoutSession,
                                                 context: ModelContext) {
        for row in session.sortedLogs where row.order == order && !row.isWarmup {
            row.excludesProgrammeProgression = true
        }
        try? context.save()
    }

    /// Append a limitation to the athlete's profile, deduped and "; "-joined. No-op when the profile
    /// is missing, the text is blank, or the note is already recorded.
    static func noteInjury(_ text: String, profile: TrainingProfile?, context: ModelContext) {
        guard let profile else { return }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !profile.injuries.localizedCaseInsensitiveContains(trimmed) else { return }
        profile.injuries = [profile.injuries, trimmed].filter { !$0.isEmpty }.joined(separator: "; ")
        try? context.save()
    }

    /// Rebuild one slot in every already-materialised, unresolved session for a day from `fromWeek`
    /// onward — used after a future-weeks swap so no pre-built session (including the CURRENT one being
    /// trained) resurfaces the old movement. Tightly scoped (same programme + day, not
    /// complete/skipped, week >= fromWeek). The safety gate is per-SLOT, not per-session: a slot with
    /// no completed work is rebuilt in full, while a slot that already holds completed work is either
    /// left alone or — with `preservingLoggedWork`, which an exercise swap uses — keeps its logged
    /// rows and has only its unlogged tail moved to the new lift. Finished sets are never discarded.
    private static func propagateSwapToFutureSessions(order: Int, spec: SetSpec, fromWeek: Int,
                                                      dayIndex: Int, preservingLoggedWork: Bool = false,
                                                      programme: Programme, context: ModelContext) {
        guard dayIndex >= 0 else { return }
        let id = programme.uuid
        let sessions = (try? context.fetch(FetchDescriptor<WorkoutSession>(
            predicate: #Predicate { $0.programmeID == id && $0.dayIndex == dayIndex && $0.week >= fromWeek
                && !$0.isComplete && !$0.isSkipped }))) ?? []
        for s in sessions {
            let slot = (s.setLogs ?? []).filter { $0.order == order }
            if slot.contains(where: { $0.completed }) {
                if preservingLoggedWork {
                    rebuildUnloggedLogs(spec, in: s, programme: programme, context: context)
                }
                continue
            }
            rebuildLogs(spec, in: s, programme: programme, context: context)
        }
        try? context.save()
    }

    /// Move one slot's unlogged rows onto `s`, keeping every completed row as the record of the lift
    /// it was performed on — the "keep completed sets, reshape the unperformed tail" rule that
    /// `convertTechnique` follows, applied to a mid-session swap. Finish set one of a cable row,
    /// swap, and set one stays a cable row while sets two and three (plus the new lift's own
    /// warm-ups) are built for the new lift at its own seeded load. A slot with nothing logged is
    /// rebuilt in full.
    private static func rebuildUnloggedLogs(_ s: SetSpec, in session: WorkoutSession,
                                            programme: Programme, context: ModelContext) {
        let slot = session.sortedLogs.filter { $0.order == s.order }
        let logged = slot.filter(\.completed)
        guard !logged.isEmpty else {
            rebuildLogs(s, in: session, programme: programme, context: context)
            return
        }
        if session.isRebuild && logged.contains(where: { !$0.isWarmup }) { return }
        // As many sets as were still to do — so a set-count change made earlier today survives.
        let remaining = slot.filter { !$0.isWarmup && !$0.completed && !isContinuation($0) }.count
        for row in slot where !row.completed { context.delete(row) }
        var fresh: [SetLog] = []
        if remaining > 0 {
            let pos = programme.position(week: session.week)
            var spec = s
            spec.currentRIR = Periodization.targetRIR(at: pos)   // rows follow the week, as in rebuildLogs
            spec.sets = remaining
            fresh = makeSets(spec, isDeload: pos.isDeload, includeWarmups: programme.includeWarmups,
                             bodyweight: currentBodyweight(context: context), session: session, context: context)
        }
        // The new lift's rows follow the logged ones. Logged rows keep their indices: a running rest
        // timer is anchored to the set just finished by its index, and swapping mid-rest must not
        // cancel it. (Numbered here rather than with `renumberSetIndices`, which reads the
        // relationship and may still see the deleted rows.)
        let base = (logged.map(\.setIndex).max() ?? -1) + 1
        for (i, row) in fresh.enumerated() { row.setIndex = base + i }
    }

    /// Remove and regenerate the set logs for one slot (by order) in a session.
    private static func rebuildLogs(_ s: SetSpec, in session: WorkoutSession,
                                    programme: Programme, context: ModelContext) {
        if session.isRebuild && session.workingSets(forOrder: s.order).contains(where: \.completed) { return }
        for log in (session.setLogs ?? []) where log.order == s.order { context.delete(log) }
        let pos = programme.position(week: session.week)
        var spec = s
        spec.currentRIR = Periodization.targetRIR(at: pos)   // rows follow the week, not a blueprint's week-1 RIR
        _ = makeSets(spec, isDeload: pos.isDeload, includeWarmups: programme.includeWarmups,
                     bodyweight: currentBodyweight(context: context), session: session, context: context)
    }

    // MARK: - Exercise history ("last time" + PR baseline)

    /// One exercise's past-performance snapshot: what the athlete actually did the previous time
    /// they performed it (drives the "Last:" caption on the exercise card) plus their best-ever
    /// record e1RM (load × reps actually demonstrated, without RIR credit; the baseline a new set
    /// must beat to count as a personal record).
    struct ExerciseHistory: Sendable {
        /// A completed working set from the most recent session featuring the exercise. Loads are
        /// the DISPLAYED numbers as logged (per-hand for dumbbells, +kg for weighted bodyweight
        /// moves) so the card can render them exactly like its own rows.
        struct PastSet: Sendable {
            let load: Double
            let reps: Int
            let rir: Double
            var rirIsRecorded: Bool = true
        }
        /// One all-time completed set, expressed in the active programme's units. PR comparison
        /// replays these sets at one shared bodyweight so a Health weight change cannot turn a
        /// visibly worse weighted pull-up (+5 × 8 after +6 × 8) into a record.
        struct RecordSet: Sendable {
            let load: Double
            let reps: Int
            let loadMode: LoadMode
            let bodyweightFactor: Double
            let unitCount: Int

            func e1RM(normalizedBodyweight: Double) -> Double {
                let effective = loadMode.effectiveLoad(
                    displayed: load * Double(max(1, unitCount)),
                    bodyweight: normalizedBodyweight,
                    factor: bodyweightFactor)
                return Estimators.e1RM(load: effective, reps: reps, rir: 0)
            }
        }
        let lastSets: [PastSet]   // counting sets only, in performed order — drop sub-sets would
                                  // spell out a whole descending ladder and blow the one-line budget
        let lastDrops: Int        // completed drop sub-sets that session, summarised as "+N drops"
        let lastDate: Date        // when that session happened
        let bestE1RM: Double      // best record e1RM across ALL completed history; 0 ⇒ no usable history
        /// Hardest external displayed load in the target unit (nil for pure bodyweight). For
        /// total/added work higher is harder; for assisted work lower assistance is harder.
        let bestLoad: Double?
        var recordSets: [RecordSet] = []
    }

    /// Build the per-exercise history map in ONE fetch of completed sessions. Records are lifetime,
    /// matching the exercise-history sheet; values from older programmes are normalised into the
    /// active programme's unit before comparison.
    /// The Today screen loads this once per session (never inside a card/row body — a workout can
    /// have 100+ set rows and fetching per row would wreck scrolling) and hands each card its entry.
    /// The in-progress session is never `isComplete`, so it excludes itself; travel sessions are
    /// real work and count. "Last time" is the most recent completed session containing completed
    /// working sets for the exercise, preferring the same programme day when supplied.
    static func exerciseHistories(for programme: Programme, dayIndex: Int? = nil,
                                  context: ModelContext) -> [String: ExerciseHistory] {
        var descriptor = FetchDescriptor<WorkoutSession>(
            predicate: #Predicate { $0.isComplete }
        )
        descriptor.relationshipKeyPathsForPrefetching = [\WorkoutSession.setLogs]
        let sessions = (try? context.fetch(descriptor)) ?? []
        var unitByProgramme: [String: Units] = [:]
        for p in (try? context.fetch(FetchDescriptor<Programme>())) ?? [] { unitByProgramme[p.uuid] = p.units }

        return makeExerciseHistories(targetUnits: programme.units, programmeID: programme.uuid,
                                     dayIndex: dayIndex, sessions: sessions,
                                     unitByProgramme: unitByProgramme, since: BaselineService.resetDate(context: context))
    }

    /// Pure assembly step shared with the background history reader. All @Model values passed here
    /// belong to the caller's ModelContext; the returned dictionary is fully Sendable.
    nonisolated fileprivate static func makeExerciseHistories(
        targetUnits: Units,
        programmeID: String? = nil,
        dayIndex: Int? = nil,
        sessions: [WorkoutSession],
        unitByProgramme: [String: Units],
        since: Date? = nil
    ) -> [String: ExerciseHistory] {
        var latest: [String: (date: Date, sets: [ExerciseHistory.PastSet], drops: Int, sameDay: Bool)] = [:]
        var best: [String: Double] = [:]
        var bestLoad: [String: Double] = [:]
        var recordSets: [String: [ExerciseHistory.RecordSet]] = [:]
        for s in sessions where s.date >= (since ?? .distantPast) {
            let conv = UnitConvert(stored: unitByProgramme[s.programmeID] ?? targetUnits,
                                   display: targetUnits)
            var byExercise: [String: [SetLog]] = [:]
            for log in s.sortedLogs where !log.isWarmup && log.completed {
                byExercise[log.exerciseID, default: []].append(log)
                // The PR baseline is *everything* ever done — including drop sub-sets and travel
                // work. A new set only earns the badge by beating every set on record.
                best[log.exerciseID] = max(best[log.exerciseID] ?? 0, conv.toDisplay(log.recordE1RM))
                recordSets[log.exerciseID, default: []].append(.init(
                    load: conv.toDisplay(log.actualLoad), reps: log.actualReps,
                    loadMode: log.loadMode, bodyweightFactor: log.bodyweightFactor,
                    unitCount: log.unitCount))
                if (log.countsForProgression || s.isExtraSession), log.loadMode != .bodyweight {
                    let displayed = conv.toDisplay(log.actualLoad)
                    if let prior = bestLoad[log.exerciseID] {
                        if isHarderLoad(displayed, than: prior, mode: log.loadMode) {
                            bestLoad[log.exerciseID] = displayed
                        }
                    } else {
                        // Optional state matters: +0 is a real baseline for an unweighted `.added`
                        // pull-up, while nil means the movement has never established a load best.
                        bestLoad[log.exerciseID] = displayed
                    }
                }
            }
            for (exID, sets) in byExercise {
                // "Last time" lists the counting sets; drop sub-sets are only tallied. A session
                // with nothing but drops completed doesn't displace an older, fuller one. Travel
                // sets are force-non-progressing but are the session's real work — same carve-out
                // as the PR rule.
                let counting = sets.filter { $0.countsForProgression || s.isExtraSession }
                guard !counting.isEmpty else { continue }
                // Each programme day progresses independently. Prefer its last performance, but
                // retain any-day history until this slot has completed counting sets of its own.
                let sameDay = s.programmeID == programmeID && s.dayIndex == dayIndex
                if let current = latest[exID] {
                    if current.sameDay && !sameDay { continue }
                    if current.sameDay == sameDay && current.date >= s.date { continue }
                }
                latest[exID] = (s.date,
                                counting.map { .init(load: conv.toDisplay($0.actualLoad),
                                                     reps: $0.actualReps, rir: $0.rir,
                                                     rirIsRecorded: !s.isRebuild || $0.recoveryRIRConfirmed) },
                                sets.count - counting.count, sameDay)
            }
        }
        return latest.reduce(into: [:]) { out, entry in
            out[entry.key] = ExerciseHistory(lastSets: entry.value.sets, lastDrops: entry.value.drops,
                                             lastDate: entry.value.date, bestE1RM: best[entry.key] ?? 0,
                                             bestLoad: bestLoad[entry.key],
                                             recordSets: recordSets[entry.key] ?? [])
        }
    }

    /// Full, ALL-TIME history for one exercise (across every programme) plus the lifetime PR baseline
    /// — drives the exercise-history sheet opened from the card menu. Like `exerciseHistories` this
    /// compares every programme; it also keeps every session for the timeline instead of just the
    /// latest performance summary. One fetch of all completed sessions;
    /// called once when the sheet opens (never on the scroll path).
    struct ExerciseFullHistory: Sendable {
        struct Session: Sendable {
            let date: Date
            let week: Int
            let isTravel: Bool
            let isHold: Bool                      // this session logged timed holds (seconds, not reps)
            let sets: [ExerciseHistory.PastSet]   // completed counting sets, in performed order
            let drops: Int                        // completed drop sub-sets, summarised as "+N drops"
            let bestE1RM: Double                  // best e1RM this session (0 for a timed hold)
            let bestLoad: Double?                  // hardest external load this session
            let holdsPR: Bool                     // this session holds the all-time strength/hold record
            let holdsLoadMilestone: Bool          // this session used the hardest external load
            var isRebuild: Bool = false
        }
        let sessions: [Session]        // newest first
        let bestE1RM: Double           // best e1RM across all history (0 ⇒ none, or a timed hold)
        let bestLoad: Double?           // hardest external displayed load; nil for pure bodyweight
        let recordLoad: Double         // displayed load of the record set
        let recordReps: Int
        let recordDate: Date?
        let isDuration: Bool           // timed hold — no e1RM PR; use the hold fields instead
        let bestHoldSeconds: Int
        let bestHoldLoad: Double
        var resetAt: Date? = nil
        var isEmpty: Bool { sessions.isEmpty }
    }

    /// All loads/e1RMs are normalised to `targetUnit` (the unit the sheet renders in). Sessions can
    /// belong to programmes stored in DIFFERENT units — a later programme converted to lb leaves an
    /// earlier kg programme's sessions untouched — so each session's numbers are converted from its
    /// own programme's stored unit before they're compared or listed.
    static func exerciseFullHistory(exerciseID: String, targetUnit: Units,
                                    context: ModelContext) -> ExerciseFullHistory {
        let sessions = (try? context.fetch(FetchDescriptor<WorkoutSession>(
            predicate: #Predicate { $0.isComplete }))) ?? []
        var unitByProgramme: [String: Units] = [:]
        for p in (try? context.fetch(FetchDescriptor<Programme>())) ?? [] { unitByProgramme[p.uuid] = p.units }

        let cutoff = BaselineService.resetDate(context: context)
        var rows: [ExerciseFullHistory.Session] = []
        var bestE1RM = 0.0
        var bestLoad: Double?
        var record: (load: Double, reps: Int, date: Date)?
        var isDuration = false
        var bestHoldSeconds = 0
        var bestHoldLoad = 0.0
        var holdRecordDate: Date?
        // Compare every bodyweight/added/assisted set at today's same bodyweight. The external load
        // and reps remain historical; only the changing Health snapshot is neutralised.
        let normalizedBodyweight = currentBodyweight(context: context)

        for s in sessions {
            let eligible = s.date >= (cutoff ?? .distantPast)
            let logs = s.sortedLogs.filter { !$0.isWarmup && $0.completed && $0.exerciseID == exerciseID }
            // Counting sets vs drop sub-sets — same carve-out as exerciseHistories (travel counts).
            let counting = logs.filter { $0.countsForProgression || s.isExtraSession }
            guard !counting.isEmpty else { continue }
            // Convert this session's numbers from its own programme's unit into the render unit. e1RM
            // and loads are load-like, so they scale linearly; hold seconds are NOT converted.
            let conv = UnitConvert(stored: unitByProgramme[s.programmeID] ?? targetUnit, display: targetUnit)
            let sessionIsHold = counting.contains { $0.metric == .duration }

            var sessionBestLoad: Double?
            for log in counting where log.loadMode != .bodyweight {
                let displayed = conv.toDisplay(log.actualLoad)
                if let prior = sessionBestLoad {
                    if isHarderLoad(displayed, than: prior, mode: log.loadMode) { sessionBestLoad = displayed }
                } else {
                    sessionBestLoad = displayed
                }
                if !eligible { continue }
                if let prior = bestLoad {
                    if isHarderLoad(displayed, than: prior, mode: log.loadMode) { bestLoad = displayed }
                } else {
                    bestLoad = displayed
                }
            }

            var sessionBest = 0.0
            for log in logs {
                let e = ExerciseHistory.RecordSet(
                    load: conv.toDisplay(log.actualLoad), reps: log.actualReps,
                    loadMode: log.loadMode, bodyweightFactor: log.bodyweightFactor,
                    unitCount: log.unitCount
                ).e1RM(normalizedBodyweight: normalizedBodyweight)
                if e > sessionBest { sessionBest = e }
                if eligible && e > bestE1RM { bestE1RM = e; record = (conv.toDisplay(log.actualLoad), log.actualReps, s.date) }
                if log.metric == .duration {
                    isDuration = true
                    if eligible && log.actualReps > bestHoldSeconds {   // actualReps carries seconds for a hold
                        bestHoldSeconds = log.actualReps
                        bestHoldLoad = conv.toDisplay(log.actualLoad)
                        holdRecordDate = s.date
                    }
                }
            }
            rows.append(.init(date: s.date, week: s.week, isTravel: s.isTravel, isHold: sessionIsHold,
                              sets: counting.map { .init(load: conv.toDisplay($0.actualLoad),
                                                         reps: $0.actualReps, rir: $0.rir,
                                                         rirIsRecorded: !s.isRebuild || $0.recoveryRIRConfirmed) },
                              drops: logs.count - counting.count, bestE1RM: sessionBest,
                              bestLoad: sessionBestLoad, holdsPR: false,
                              holdsLoadMilestone: false, isRebuild: s.isRebuild))
        }
        rows.sort { $0.date > $1.date }   // newest first
        // Flag strength/hold records separately from hardest-load milestones.
        let flagged = rows.map { row -> ExerciseFullHistory.Session in
            guard !row.isRebuild, row.date >= (cutoff ?? .distantPast) else { return row }
            let strengthRecord = bestE1RM > 0 && row.bestE1RM >= bestE1RM - 0.0001
            let holdRecord = bestE1RM <= 0 && bestHoldSeconds > 0 && row.date == holdRecordDate
            let loadRecord = bestLoad.map { best in
                row.bestLoad.map { abs($0 - best) < 0.0001 } ?? false
            } ?? false
            guard strengthRecord || holdRecord || loadRecord else { return row }
            return .init(date: row.date, week: row.week, isTravel: row.isTravel, isHold: row.isHold,
                         sets: row.sets, drops: row.drops, bestE1RM: row.bestE1RM,
                         bestLoad: row.bestLoad, holdsPR: strengthRecord || holdRecord,
                         holdsLoadMilestone: loadRecord)
        }
        return ExerciseFullHistory(sessions: flagged, bestE1RM: bestE1RM, bestLoad: bestLoad,
                                   recordLoad: record?.load ?? 0, recordReps: record?.reps ?? 0,
                                   recordDate: record?.date, isDuration: isDuration,
                                   bestHoldSeconds: bestHoldSeconds, bestHoldLoad: bestHoldLoad, resetAt: cutoff)
    }

    /// Whether `candidate` is a harder displayed external load than `baseline`. For assistance the
    /// direction is inverted: 15 kg assistance is a harder-load milestone after 20 kg assistance.
    nonisolated static func isHarderLoad(_ candidate: Double, than baseline: Double, mode: LoadMode) -> Bool {
        switch mode {
        case .total, .added: return candidate > baseline + 0.0001
        case .assisted:     return candidate < baseline - 0.0001
        case .bodyweight:   return false
        }
    }

    /// Next loadable displayed number that establishes a hardest-external-load milestone. This is deliberately
    /// separate from estimated 1RM: +2.5 kg on a first weighted pull-up is a real load milestone even when
    /// a prior high-rep bodyweight set still has the higher e1RM.
    static func nextLoadMilestone(bestHistoricalLoad: Double?,
                                  prescription p: ExercisePrescription) -> Double? {
        guard let bestHistoricalLoad, p.metric == .reps, p.loadMode != .bodyweight else { return nil }
        let inc = p.loadIncrement > 0 ? p.loadIncrement : Units.kg.smallIncrement
        switch p.loadMode {
        case .total, .added:
            var target = (bestHistoricalLoad / inc).rounded(.up) * inc
            if target <= bestHistoricalLoad + 0.0001 { target += inc }
            return target
        case .assisted:
            var target = max(0, (bestHistoricalLoad / inc).rounded(.down) * inc)
            if target >= bestHistoricalLoad - 0.0001 { target = max(0, target - inc) }
            return target < bestHistoricalLoad ? target : nil
        case .bodyweight: return nil
        }
    }

    /// The displayed load that, for `reps` clean reps at RIR 0, STRICTLY beats `e1RM`. The candidate
    /// is validated through the same effective-load/e1RM pipeline used to stamp a record; this avoids
    /// an exact increment boundary being rounded to a tie and advertised as a winning target.
    static func loadToBeat(e1RM: Double, reps: Int, prescription p: ExercisePrescription,
                           bodyweight: Double) -> Double? {
        guard e1RM > 0, reps > 0, p.metric == .reps, p.loadMode != .bodyweight else { return nil }
        let effective = Estimators.loadFor(e1RM: e1RM, reps: reps)
        guard effective > 0 else { return nil }
        let combined = p.loadMode.displayed(forEffective: effective, bodyweight: bodyweight, factor: p.bodyweightFactor)
        let inc = p.loadIncrement > 0 ? p.loadIncrement : Units.kg.smallIncrement
        let raw = combined / Double(max(1, p.unitCount))
        let beatsBaseline: (Double) -> Bool = { displayed in
            let combined = displayed * Double(max(1, p.unitCount))
            let effective = p.loadMode.effectiveLoad(displayed: combined, bodyweight: bodyweight,
                                                     factor: p.bodyweightFactor)
            return Estimators.e1RM(load: effective, reps: reps, rir: 0) > e1RM + 0.0001
        }
        var target: Double
        switch p.loadMode {
        case .added, .total:
            target = max(p.loadMode == .total ? inc : 0, (raw / inc).rounded(.up) * inc)
            if !beatsBaseline(target) { target += inc }
        case .assisted:
            target = max(0, (raw / inc).rounded(.down) * inc)
            if !beatsBaseline(target) { target = max(0, target - inc) }
        case .bodyweight:
            return nil
        }
        return beatsBaseline(target) ? target : nil
    }

    struct RecordStatus: Equatable, Sendable {
        let isStrengthPR: Bool
        let isLoadMilestone: Bool
        static let none = RecordStatus(isStrengthPR: false, isLoadMilestone: false)
    }

    /// Classify a completed set without conflating two different achievements: demonstrated
    /// load×reps strength and a first use of a harder external load. A first-ever session establishes
    /// the baseline without wall-to-wall badges. Reduced drops never qualify; travel sets do.
    static func recordStatus(_ log: SetLog, among exerciseSets: [SetLog],
                             bestHistoricalE1RM: Double,
                             bestHistoricalLoad: Double? = nil,
                             historicalRecordSets: [ExerciseHistory.RecordSet] = []) -> RecordStatus {
        // Rebuild celebrates recovery, not records. Its completed sets still contribute to the
        // lifetime history used by future programmes; only the celebratory stamps are suppressed.
        guard log.session?.isRebuild != true else { return .none }
        guard !log.isWarmup, log.completed, log.actualReps > 0 else { return .none }
        guard log.countsForProgression || log.session?.isExtraSession == true else { return .none }
        // PR badges record milestones AS THEY HAPPEN. Only sets completed earlier in this exercise
        // can decide whether this set establishes a new mark; a later improvement must not revoke a
        // badge already earned (for example two progressively better squat sets can both be PRs).
        let earlierPeers = exerciseSets.filter {
            $0 !== log && !$0.isWarmup && $0.completed && $0.exerciseID == log.exerciseID
                && ($0.countsForProgression || $0.session?.isExtraSession == true)
                && $0.setIndex < log.setIndex
        }

        let e = log.recordE1RM
        // Loaded/bodyweight movements must be compared at ONE bodyweight. `recordE1RM` correctly
        // describes the work done on its own day, but comparing two such values directly lets a
        // Health-synced weight change manufacture a PR. Replay history and same-session peers at
        // today's snapshotted bodyweight so only the visible load/reps performance can move the mark.
        let normalizedBodyweight = log.bodyweightAtTime
        let normalizedE = ExerciseHistory.RecordSet(
            load: log.actualLoad, reps: log.actualReps, loadMode: log.loadMode,
            bodyweightFactor: log.bodyweightFactor, unitCount: log.unitCount
        ).e1RM(normalizedBodyweight: normalizedBodyweight)
        let normalizedHistoricalBest = historicalRecordSets
            .map { $0.e1RM(normalizedBodyweight: normalizedBodyweight) }
            .max()
        let strengthBaseline = normalizedHistoricalBest ?? bestHistoricalE1RM
        let isStrengthPB = strengthBaseline > 0 && normalizedE > strengthBaseline + 0.0001
            && earlierPeers.allSatisfy {
                ExerciseHistory.RecordSet(
                    load: $0.actualLoad, reps: $0.actualReps, loadMode: $0.loadMode,
                    bodyweightFactor: $0.bodyweightFactor, unitCount: $0.unitCount
                ).e1RM(normalizedBodyweight: normalizedBodyweight) < normalizedE - 0.0001
            }

        let isLoadPB: Bool
        if let bestHistoricalLoad, log.loadMode != .bodyweight,
           isHarderLoad(log.actualLoad, than: bestHistoricalLoad, mode: log.loadMode) {
            // A harder load is a milestone; a later improvement at that SAME new load is another.
            // Identical or worse repeats are not. This preserves the first badge and lets a later
            // 92.5 × 10 earn one after 92.5 × 8, without badging an unchanged middle set.
            let quality = log.metric == .duration ? Double(log.actualReps) : e
            isLoadPB = earlierPeers.allSatisfy { peer in
                if isHarderLoad(peer.actualLoad, than: log.actualLoad, mode: log.loadMode) { return false }
                if abs(peer.actualLoad - log.actualLoad) < 0.0001 {
                    let peerQuality = peer.metric == .duration ? Double(peer.actualReps) : peer.recordE1RM
                    if peerQuality >= quality - 0.0001 { return false }
                }
                return true
            }
        } else {
            isLoadPB = false
        }
        return RecordStatus(isStrengthPR: isStrengthPB, isLoadMilestone: isLoadPB)
    }

    /// Compatibility/readability helper for callers that care only about genuine strength PRs.
    static func isPersonalRecord(_ log: SetLog, among exerciseSets: [SetLog],
                                 bestHistoricalE1RM: Double,
                                 bestHistoricalLoad: Double? = nil,
                                 historicalRecordSets: [ExerciseHistory.RecordSet] = []) -> Bool {
        recordStatus(log, among: exerciseSets, bestHistoricalE1RM: bestHistoricalE1RM,
                     bestHistoricalLoad: bestHistoricalLoad,
                     historicalRecordSets: historicalRecordSets).isStrengthPR
    }

    /// Re-evaluate every row in an in-progress session after its lifetime history arrives. This is
    /// both the normal initial stamp and a repair path for a badge persisted by an older PR formula:
    /// reopening the workout removes it immediately instead of waiting for another set/edit.
    static func restampPersonalRecords(in session: WorkoutSession,
                                       histories: [String: ExerciseHistory]) {
        if let context = session.modelContext, let cutoff = BaselineService.resetDate(context: context), session.date < cutoff {
            for log in session.sortedLogs { log.isPR = false; log.isLoadMilestone = false }
            return
        }
        var byExercise: [String: [SetLog]] = [:]
        for log in session.sortedLogs where !log.isWarmup {
            byExercise[log.exerciseID, default: []].append(log)
        }
        for (exerciseID, sets) in byExercise {
            let baseline = histories[exerciseID]
            for log in sets {
                let status = recordStatus(
                    log, among: sets,
                    bestHistoricalE1RM: baseline?.bestE1RM ?? 0,
                    bestHistoricalLoad: baseline?.bestLoad,
                    historicalRecordSets: baseline?.recordSets ?? [])
                log.isPR = status.isStrengthPR
                log.isLoadMilestone = status.isLoadMilestone
            }
        }
    }

    /// Recompute persisted badges with the current formula, oldest session first. This repairs
    /// records stamped by earlier builds (including already-completed weighted-bodyweight sets),
    /// while preserving the intentional "milestones as they happen" semantics within each session.
    static func repairStoredPersonalRecords(context: ModelContext) {
        var descriptor = FetchDescriptor<WorkoutSession>(predicate: #Predicate { $0.isComplete })
        descriptor.sortBy = [SortDescriptor(\WorkoutSession.date)]
        descriptor.relationshipKeyPathsForPrefetching = [\WorkoutSession.setLogs]
        let sessions = (try? context.fetch(descriptor)) ?? []
        var unitByProgramme: [String: Units] = [:]
        for programme in (try? context.fetch(FetchDescriptor<Programme>())) ?? [] {
            unitByProgramme[programme.uuid] = programme.units
        }

        let cutoff = BaselineService.resetDate(context: context) ?? .distantPast
        var prior: [WorkoutSession] = []
        for session in sessions {
            guard session.date >= cutoff else {
                for log in session.sortedLogs { log.isPR = false; log.isLoadMilestone = false }
                continue
            }
            let targetUnits = unitByProgramme[session.programmeID] ?? .kg
            let histories = makeExerciseHistories(targetUnits: targetUnits, sessions: prior,
                                                  unitByProgramme: unitByProgramme)
            restampPersonalRecords(in: session, histories: histories)
            prior.append(session)
        }
        try? context.save()
    }

    /// One-time wrapper for the on-device migration above. Bump the version whenever PR stamping
    /// semantics change and old persisted badges need another chronological pass.
    static func repairStoredPersonalRecordsIfNeeded(context: ModelContext) {
        let key = "werk.personal-record-repair-version"
        let version = 4
        guard UserDefaults.standard.integer(forKey: key) < version else { return }
        repairStoredPersonalRecords(context: context)
        UserDefaults.standard.set(version, forKey: key)
    }

    // MARK: - Completion + auto-progression

    /// What happened in a finished session — drives the post-workout summary screen.
    struct SessionSummary: Identifiable, Sendable {
        let id = UUID()
        struct Lift: Identifiable, Sendable {
            let id = UUID()
            let name: String
            let loadMode: LoadMode
            let metric: SetMetric         // reps vs a timed hold (bestReps/nextRepTarget are then seconds)
            let bestLoad: Double          // displayed load of the best completed working set
            let bestReps: Int
            let nextLoad: Double          // displayed load prescribed for next time
            let nextRepTarget: Int
            let progressed: Bool          // next prescription is harder or higher-rep
            let isPR: Bool                // a set of this lift was flagged a strength personal record
            let isLoadMilestone: Bool     // a set used the lift's hardest external load
            var isSessionOnly: Bool = false // temporary substitute has no standing next target
        }
        /// Something the session did differently from the plan that the athlete may want to keep.
        ///
        /// Offered on the summary rather than asked at the moment of the change: you often don't
        /// know mid-set whether an extra set is "felt good today" or "this lift needs four", and
        /// the summary is already where the session is reconciled against what comes next. Nothing
        /// here is applied unless the athlete taps it — the session itself stays today-only.
        ///
        /// These are value snapshots taken BEFORE `complete()` deletes the day's one-off
        /// prescriptions, because for a custom add-on that row is the only record of what it was.
        enum Adjustment: Identifiable, Sendable {
            /// A template lift worked a different number of sets than its programme calls for.
            /// `dayIndex` travels with it because `order` is only unique WITHIN a day.
            /// `nextIsDeload` is captured at completion because `apply` runs later and cannot
            /// re-derive it — see the guard in `apply`.
            case setCount(dayIndex: Int, order: Int, exerciseName: String,
                          planned: Int, performed: Int, nextIsDeload: Bool)
            /// A typed-in / added exercise that isn't part of the standing programme.
            case promoteOneOff(dayIndex: Int, order: Int, dayName: String,
                               blueprint: PrescriptionBlueprint, performedSets: Int)

            var id: String {
                switch self {
                case .setCount(let dayIndex, let order, _, _, _, _): return "sets-\(dayIndex)-\(order)"
                // `order` (not exerciseID) — the same movement can be added twice in a session,
                // and two rows sharing an id would collapse in the summary's ForEach.
                case .promoteOneOff(let dayIndex, let order, _, _, _): return "promote-\(dayIndex)-\(order)"
                }
            }

            var exerciseName: String {
                switch self {
                case .setCount(_, _, let name, _, _, _): return name
                case .promoteOneOff(_, _, _, let bp, _): return bp.exerciseName
                }
            }
        }

        let dayName: String
        let week: Int
        let durationSeconds: Int
        let setsCompleted: Int
        let totalSets: Int
        let totalVolume: Double           // Σ effective-load × reps over completed working sets
        let units: Units
        let lifts: [Lift]
        let prCount: Int                  // personal-record sets across the whole session
        let loadMilestoneCount: Int       // hardest-external-load milestones, reported separately
        /// Optional "keep this?" offers — see `Adjustment`. Empty when the session matched the plan.
        var adjustments: [Adjustment] = []
    }

    /// Whether a session is in a state where "complete" is meaningful: it was started and has at
    /// least one logged working set. Guards against the phantom-session bug where tapping complete
    /// on a freshly-built, never-started session would advance the programme on auto-filled rows.
    static func canComplete(_ session: WorkoutSession) -> Bool {
        guard session.startedAt != nil, !session.isComplete, !session.isSkipped else { return false }
        return session.sortedLogs.contains { !$0.isWarmup && $0.completed && !$0.needsDropReps }
    }

    /// A standing prescription represents the furthest resolved point for one training day. An
    /// older/backfilled session remains valid history, but replaying its week transition on top of
    /// newer state would rewind (or double-advance) the next prescription.
    private static func programmeResetDate(_ id: String, context: ModelContext) -> Date? {
        ((try? context.fetch(FetchDescriptor<Programme>())) ?? []).first { $0.uuid == id }?.baselineResetAt
    }

    private static func canAdvanceProgramme(from session: WorkoutSession, context: ModelContext) -> Bool {
        guard !session.isBonus, session.date >= (programmeResetDate(session.programmeID, context: context) ?? .distantPast) else { return false }
        let id = session.programmeID
        let dayIndex = session.dayIndex
        let resolved = ((try? context.fetch(FetchDescriptor<WorkoutSession>(
            predicate: #Predicate { $0.programmeID == id && $0.dayIndex == dayIndex
                && ($0.isComplete || $0.isSkipped) }))) ?? []).filter(resolvesProgrammeSlot)
        return !resolved.contains {
            $0.week > session.week
                || ($0.week == session.week && $0.isComplete && !$0.isTravel && !$0.isBonus)
        }
    }

    /// A skipped/travel-resolved slot earns no reps or load progression, but it still has to move
    /// the standing prescription into the next periodisation phase. With empty results, ordinary
    /// accumulation weeks hold steady; scheduled deload and new-block transitions still occur.
    private static func advanceWithoutPerformanceIfCurrent(_ session: WorkoutSession,
                                                           programme: Programme,
                                                           context: ModelContext) {
        guard canAdvanceProgramme(from: session, context: context),
              let day = programme.allDays.first(where: { $0.dayIndex == session.dayIndex }) else {
            return
        }
        if programme.isRebuild {
            let phase = RebuildPhase.at(week: session.week + 1)
            for p in day.sortedPrescriptions {
                p.sets = RebuildService.workingSetCount(exerciseID: p.exerciseID, role: p.role,
                    week: session.week + 1, recoveryLimit: p.rebuildSetLimit)
                p.currentRIR = phase.rir
            }
            return
        }
        let completedWeek = programme.position(week: session.week)
        let nextWeek = programme.position(week: session.week + 1)
        for p in day.sortedPrescriptions where !p.oneOff {
            let blockSeed = nextWeek.blockNumber > completedWeek.blockNumber
                ? newBlockSeedLoad(for: p, programme: programme, dayIndex: session.dayIndex,
                                   completedWeek: completedWeek, context: context)
                : nil
            let input = ExerciseProgressInput(
                repMin: p.repMin, repMax: p.repMax, prescribedSets: p.baseSets,
                currentLoad: p.currentLoad, currentRepTarget: p.currentRepTarget,
                loadIncrement: p.loadIncrement, rule: p.progressionRule,
                results: [], blockStartLoad: p.blockStartLoad,
                repStep: p.metric == .duration ? p.metric.durationStepSeconds : 1,
                targetRIR: p.currentRIR, loadMode: p.loadMode,
                newBlockSeedLoad: blockSeed)
            let update = ProgressionEngine.advance(input, completedWeek: completedWeek,
                                                   nextWeek: nextWeek)
            p.currentLoad = update.newLoad
            p.currentRepTarget = update.newRepTarget
            p.currentRIR = update.newTargetRIR
            p.sets = update.newSets
            if update.action == .newBlock { p.blockStartLoad = update.newLoad }
        }
    }

    /// Mark the session complete and advance every prescription to next week per the engine.
    /// Returns a summary of the session (nil if the session can't be completed).
    @discardableResult
    static func complete(_ session: WorkoutSession, programme: Programme, context: ModelContext,
                         travelDisposition: TravelCompletionDisposition = .programmeSlot) -> SessionSummary? {
        guard canComplete(session) else { return nil }
        PhoneWorkoutSync.shared.finish(session, save: true)
        // An older client can have ticked a cleared field. Exclude it before tallying work.
        for row in session.sortedLogs where row.completed && row.needsDropReps {
            row.toggleCompletion()
        }
        // Do not trust a badge cached by an older build (or a stale async UI baseline). The current
        // session is not complete yet, so this lifetime fetch excludes it and gives a clean baseline.
        restampPersonalRecords(in: session, histories: exerciseHistories(for: programme, context: context))
        // A travel/maintenance session is logged for credit but must never advance any lift.
        if session.isExtraSession {
            return completeTravel(session, programme: programme, context: context,
                                  disposition: session.isBonus ? .maintenanceOnly : travelDisposition)
        }
        let completedWeek = programme.position(week: session.week)
        let nextWeek = programme.position(week: session.week + 1)
        let advancesProgramme = canAdvanceProgramme(from: session, context: context)
        recordDuration(session)
        if programme.isRebuild {
            var recovery = session.recovery; recovery.completedAt = Date(); session.recovery = recovery
        }
        guard let day = programme.allDays.first(where: { $0.dayIndex == session.dayIndex }) else {
            session.isComplete = true; try? context.save(); return nil
        }

        var lifts: [SessionSummary.Lift] = []
        var setsCompleted = 0, totalSets = 0
        var totalVolume = 0.0
        var adjustments: [SessionSummary.Adjustment] = []

        for p in day.sortedPrescriptions where !p.oneOff {
            let working = session.workingSets(forOrder: p.order)
            guard !working.isEmpty else { continue }

            // All working sets count toward the recap; only progression-bearing sets (i.e. not the
            // reduced drop-set sub-sets) drive the load decision and calibration.
            totalSets += working.count
            let slotDone = working.filter(\.completed)
            setsCompleted += slotDone.count
            // Volume is load × reps; a timed hold's "reps" are seconds, so load × seconds isn't
            // comparable tonnage — exclude holds from the volume total rather than inflating it.
            totalVolume += slotDone.filter { $0.metric == .reps }
                .reduce(0) { $0 + $1.effectiveLoad * Double($1.actualReps) }

            // A this-session swap leaves the SUBSTITUTE's logs on this slot while the prescription
            // still describes the original movement. The original wasn't trained today, so it must
            // NOT progress off a different exercise's numbers (that would prescribe, say, a machine's
            // load on a barbell). Rebuild names the performed substitute without a next target.
            // The slot's LAST rows are what it ended up as: a mid-session swap keeps the replaced
            // lift's logged sets ahead of the new lift's rows, so the first row can be either.
            if let loggedID = working.last?.exerciseID, loggedID != p.exerciseID {
                if programme.isRebuild,
                   let best = slotDone.max(by: { ($0.effectiveLoad, $0.actualReps) < ($1.effectiveLoad, $1.actualReps) }) {
                    lifts.append(.init(name: best.exerciseName, loadMode: best.loadMode, metric: best.metric,
                                       bestLoad: best.actualLoad, bestReps: best.actualReps,
                                       nextLoad: 0, nextRepTarget: 0, progressed: false,
                                       isPR: slotDone.contains(where: \.isPR),
                                       isLoadMilestone: slotDone.contains(where: \.isLoadMilestone),
                                       isSessionOnly: true))
                }
                continue
            }

            // Past the guard the slot ends on this prescription's lift. After a mid-session
            // future-weeks swap it can still open with the replaced lift's logged sets; those belong
            // to that lift's history and must not calibrate or progress the new one.
            let mixed = working.contains { $0.exerciseID != p.exerciseID }
            let own = mixed ? working.filter { $0.exerciseID == p.exerciseID } : working
            let done = own.filter(\.completed)

            // Did this lift work a different number of sets than it was set up for? Deliberately
            // placed BELOW the swap guard: on a swapped slot the rows describe a substitute, so
            // their count says nothing about this prescription, and the offer would name the
            // original (untrained) lift while proposing to rewrite it.
            //
            // Gated hard, because accepting rewrites the template:
            //  - not a deload, and the session was built at full volume (`sets == baseSets`) —
            //    otherwise the count being compared is a reduced one and "keep it" banks a cut;
            //  - every row that was set up got ticked, so this was a deliberate re-specification
            //    rather than running out of time. That also keeps the copy honest: "you did N"
            //    must never count rows the completion dialog just told the athlete weren't logged;
            //  - not split by a mid-session swap, whose set count spans two lifts.
            if !programme.isRebuild, advancesProgramme, !completedWeek.isDeload, p.sets == p.baseSets, !mixed {
                let rows = primaryWorkingSets(forOrder: p.order, in: session)
                let performed = rows.filter(\.completed).count
                if performed > 0, performed == rows.count, performed != p.baseSets,
                   !rows.contains(where: \.excludesProgrammeProgression) {
                    adjustments.append(.setCount(dayIndex: session.dayIndex, order: p.order,
                                                 exerciseName: p.exerciseName,
                                                 planned: p.baseSets, performed: performed,
                                                 nextIsDeload: nextWeek.isDeload))
                }
            }

            let progressionSets = own.filter {
                $0.countsForProgression && !$0.excludesProgrammeProgression
            }
            // The recap describes work actually done even when a temporary hotel/equipment
            // adaptation is intentionally excluded from the standing programme's progression.
            let best = done
                .max { ($0.effectiveLoad, $0.actualReps) < ($1.effectiveLoad, $1.actualReps) }

            // The work still belongs in history/volume, but an older or duplicate slot must not
            // overwrite state already prepared by a newer completion of this training day.
            if !advancesProgramme {
                lifts.append(liftSummary(p, best: best, oldLoad: p.currentLoad,
                                         oldRep: p.currentRepTarget,
                                         isPR: done.contains(where: \.isPR),
                                         isLoadMilestone: done.contains(where: \.isLoadMilestone)))
                continue
            }

            // A fully temporary slot earns volume/history credit but leaves the normal load, reps,
            // estimated-load calibration and next-week target untouched.
            if progressionSets.isEmpty, own.contains(where: \.excludesProgrammeProgression) {
                lifts.append(liftSummary(p, best: best, oldLoad: p.currentLoad,
                                         oldRep: p.currentRepTarget,
                                         isPR: done.contains(where: \.isPR),
                                         isLoadMilestone: done.contains(where: \.isLoadMilestone)))
                continue
            }

            if programme.isRebuild {
                let oldLoad = p.currentLoad, oldRep = p.currentRepTarget
                let update = RebuildService.update(for: p, session: session)
                RebuildService.apply(update, to: p)
                var recovery = session.recovery
                recovery.progressionNotes = (recovery.progressionNotes ?? []) + ["\(p.exerciseName): \(update.rationale)"]
                session.recovery = recovery
                lifts.append(liftSummary(p, best: best, oldLoad: oldLoad, oldRep: oldRep,
                                        isPR: false, isLoadMilestone: false))
                continue
            }

            // Respect the load actually worked at: the user may have overridden the prescribed number
            // mid-session. Sync the prescription to it BEFORE progressing, or the engine would keep
            // climbing from the stale prescribed load and ignore what was really lifted.
            let manuallyAdjusted: Bool
            if let lifted = representativeLoad(progressionSets), lifted != p.currentLoad {
                p.currentLoad = lifted
                if completedWeek.accumulationWeek == 1 { p.blockStartLoad = lifted }  // re-anchor the block
                manuallyAdjusted = true
            } else {
                manuallyAdjusted = false
            }
            let oldLoad = p.currentLoad, oldRep = p.currentRepTarget

            // First real session after a cold-start estimate: snap to demonstrated strength rather
            // than nudging a guess by one increment. Only on a normal accumulation week — a deload
            // or new-block transition is handled by the engine below. Either way the flag is cleared
            // so subsequent weeks progress purely off logged history.
            if p.loadEstimated && !nextWeek.isDeload && nextWeek.blockNumber == completedWeek.blockNumber {
                p.loadEstimated = false
                p.loadSource = manuallyAdjusted ? .userAdjusted : .demonstrated
                if let calibrated = calibratedLoad(prescription: p, working: progressionSets,
                                                   nextRIR: Periodization.targetRIR(at: nextWeek)) {
                    p.currentLoad = calibrated
                    p.blockStartLoad = calibrated
                    p.currentRepTarget = p.repMin
                    p.currentRIR = Periodization.targetRIR(at: nextWeek)
                    p.sets = p.baseSets
                    lifts.append(liftSummary(p, best: best, oldLoad: oldLoad, oldRep: oldRep,
                                             isPR: done.contains(where: \.isPR),
                                             isLoadMilestone: done.contains(where: \.isLoadMilestone)))
                    continue
                }
            }
            p.loadEstimated = false
            p.loadSource = manuallyAdjusted ? .userAdjusted : .demonstrated

            let results = progressionSets.map {
                WorkingSetResult(prescribedReps: $0.prescribedReps,
                                 actualReps: $0.actualReps,
                                 load: $0.actualLoad,
                                 rir: $0.completed ? $0.rir : nil,
                                 completed: $0.completed,
                                 // The heavy top set of a top-set/backoff scheme is prescribed at repMin;
                                 // exclude it from the rep gate so hitting the backoff targets progresses.
                                 gatesProgression: $0.specialSet != .topSetBackoff)
            }
            let input = ExerciseProgressInput(
                repMin: p.repMin, repMax: p.repMax, prescribedSets: p.baseSets,
                currentLoad: p.currentLoad, currentRepTarget: p.currentRepTarget,
                loadIncrement: p.loadIncrement, rule: p.progressionRule,
                results: results, blockStartLoad: p.blockStartLoad,
                // A timed hold climbs in seconds, not single reps.
                repStep: p.metric == .duration ? p.metric.durationStepSeconds : 1,
                targetRIR: p.currentRIR,
                loadMode: p.loadMode,
                newBlockSeedLoad: nextWeek.blockNumber > completedWeek.blockNumber
                    ? newBlockSeedLoad(for: p, programme: programme, dayIndex: session.dayIndex,
                                       completedWeek: completedWeek, context: context)
                    : nil
            )
            let update = ProgressionEngine.advance(input, completedWeek: completedWeek, nextWeek: nextWeek)
            p.currentLoad = update.newLoad
            p.currentRepTarget = update.newRepTarget
            p.currentRIR = update.newTargetRIR
            p.sets = update.newSets
            if update.action == .newBlock { p.blockStartLoad = update.newLoad }
            lifts.append(liftSummary(p, best: best, oldLoad: oldLoad, oldRep: oldRep,
                                     isPR: done.contains(where: \.isPR),
                                     isLoadMilestone: done.contains(where: \.isLoadMilestone)))
        }

        // One-off add-ons are logged into history but don't persist or progress. Snapshot any that
        // were actually WORKED before deleting them — the prescription is the only record of what
        // the exercise was, so the summary's "add this to your programme?" offer has to carry a
        // full value copy rather than a reference to a row that is about to vanish.
        for p in day.sortedPrescriptions where p.oneOff {
            let worked = session.workingSets(forOrder: p.order)
            let rows = primaryWorkingSets(forOrder: p.order, in: session)
            let performed = rows.filter(\.completed).count
            // Same identity guard as the template path: a this-session swap leaves the row
            // describing a different movement than its logs, so the logs aren't this exercise's.
            // Never offer to add something the day already has — the copy would be false and
            // `apply` would refuse it as a duplicate anyway.
            let alreadyInTemplate = day.sortedPrescriptions.contains {
                !$0.oneOff && $0.exerciseID == p.exerciseID
            }
            if !programme.isRebuild, performed > 0, !alreadyInTemplate, worked.first?.exerciseID == p.exerciseID {
                // Seed from what was ACTUALLY lifted. One-offs are skipped by the progression loop
                // above, so `p.currentLoad` is still the cold-start guess — promoting on that would
                // discard today's real numbers, the opposite of what `complete()` does for every
                // other lift.
                let lifted = representativeLoad(rows.filter(\.countsForProgression))
                adjustments.append(.promoteOneOff(dayIndex: session.dayIndex, order: p.order,
                                                  dayName: session.dayName,
                                                  blueprint: blueprint(from: p, sets: performed, load: lifted),
                                                  performedSets: performed))
            }
            context.delete(p)
        }

        session.isComplete = true
        try? context.save()

        // Count PR sets session-wide (one-off add-ons included — a record is a record even on a
        // lift that isn't part of the standing programme).
        let prCount = session.sortedLogs.filter { !$0.isWarmup && $0.completed && $0.isPR }.count
        let loadMilestoneCount = session.sortedLogs.filter {
            !$0.isWarmup && $0.completed && $0.isLoadMilestone
        }.count

        return SessionSummary(dayName: session.dayName, week: session.week,
                              durationSeconds: session.durationSeconds, setsCompleted: setsCompleted,
                              totalSets: totalSets, totalVolume: totalVolume, units: programme.units,
                              lifts: lifts, prCount: prCount,
                              loadMilestoneCount: loadMilestoneCount,
                              adjustments: adjustments)
    }

    // MARK: - Applying a summary's "keep this?" offers

    /// Sendable value copy of a prescription, so a one-off can be rebuilt as a template row after
    /// the original has been deleted. `sets` is what was actually performed, not what was planned.
    private static func blueprint(from p: ExercisePrescription, sets: Int, load: Double?) -> PrescriptionBlueprint {
        let m = muscles(for: p)
        return PrescriptionBlueprint(
            exerciseID: p.exerciseID, exerciseName: p.exerciseName,
            primaryMuscle: m.primary, secondaryMuscles: m.secondary, role: p.role,
            sets: sets, repMin: p.repMin, repMax: p.repMax, targetRIR: p.targetRIR,
            restSeconds: p.restSeconds, specialSet: p.specialSet, progressionRule: p.progressionRule,
            loadIncrement: p.loadIncrement, initialLoad: load ?? p.currentLoad, loadMode: p.loadMode,
            bodyweightFactor: p.bodyweightFactor,
            // A demonstrated load is real data, so the promoted lift must NOT be re-estimated.
            loadEstimated: load == nil ? p.loadEstimated : false,
            loadSource: load == nil ? p.loadSource : .demonstrated,
            unitCount: p.unitCount, unilateral: p.unilateral, metric: p.metric)
    }

    /// Apply one of the summary's offers to the standing programme. Only ever called from an
    /// explicit tap — nothing here happens on its own.
    ///
    /// Deliberately touches the TEMPLATE only. Today's session is already complete and its rows are
    /// history; rewriting them would change what the athlete is looking at on the summary.
    @discardableResult
    static func apply(_ adjustment: SessionSummary.Adjustment, programme: Programme,
                      context: ModelContext) -> Bool {
        switch adjustment {
        case .setCount(let dayIndex, let order, _, _, let performed, let nextIsDeload):
            guard let day = programme.sortedDays.first(where: { $0.dayIndex == dayIndex }),
                  let p = day.sortedPrescriptions.first(where: { $0.order == order && !$0.oneOff })
            else { return false }
            // `baseSets` is the template's full-volume count — the engine reads it
            // (`prescribedSets:`) and a deload restores from it, so it must always be updated or
            // the change would silently revert at the next deload.
            p.baseSets = performed
            // `sets` is what the NEXT session is built from, and `complete()` may have just staged
            // a HALVED deload count there. Overwriting it would delete the recovery week for this
            // lift. Leave the engine's decision alone; `baseSets` makes it permanent from the week
            // after, and the deload itself rescales off the new base next cycle.
            if !nextIsDeload { p.sets = performed }
            try? context.save()
            return true

        case .promoteOneOff(let dayIndex, _, _, let bp, _):
            guard let day = programme.sortedDays.first(where: { $0.dayIndex == dayIndex }) else { return false }
            // Don't add a second copy if it's already in the template (e.g. the offer was tapped
            // twice, or the athlete added it by hand in between).
            guard !day.sortedPrescriptions.contains(where: { $0.exerciseID == bp.exerciseID && !$0.oneOff })
            else { return false }
            let p = ExercisePrescription()
            p.order = (day.sortedPrescriptions.map(\.order).max() ?? -1) + 1
            p.oneOff = false                     // the whole point: it becomes part of the programme
            p.exerciseID = bp.exerciseID
            p.exerciseName = bp.exerciseName
            p.primaryMuscleRaw = bp.primaryMuscle.rawValue
            p.secondaryMusclesRaw = Muscle.encodeList(bp.secondaryMuscles)
            p.roleRaw = bp.role.rawValue
            p.sets = bp.sets
            p.baseSets = bp.sets
            p.repMin = bp.repMin
            p.repMax = bp.repMax
            p.targetRIR = bp.targetRIR
            p.restSeconds = bp.restSeconds
            p.specialSetRaw = bp.specialSet.rawValue
            p.progressionRuleRaw = bp.progressionRule.rawValue
            p.loadIncrement = bp.loadIncrement
            p.loadModeRaw = bp.loadMode.rawValue
            p.bodyweightFactor = bp.bodyweightFactor
            p.loadEstimated = bp.loadEstimated
            p.loadSource = bp.loadSource
            p.unitCount = bp.unitCount
            p.unilateral = bp.unilateral
            p.metricRaw = bp.metric.rawValue
            p.currentLoad = bp.initialLoad
            p.currentRepTarget = bp.repMin
            p.currentRIR = bp.targetRIR
            p.blockStartLoad = bp.initialLoad
            p.day = day
            context.insert(p)
            try? context.save()
            return true
        }
    }

    /// Complete a travel/maintenance session: record time + volume for credit (history, Health,
    /// streak), clear the session's one-off exercises, and mark it done — without touching any
    /// prescription. No lift progresses; the programme resumes exactly where it was.
    private static func completeTravel(_ session: WorkoutSession, programme: Programme,
                                       context: ModelContext,
                                       disposition: TravelCompletionDisposition) -> SessionSummary? {
        recordDuration(session)
        let working = session.sortedLogs.filter { !$0.isWarmup }
        let done = working.filter(\.completed)
        // Volume is load × reps; a timed hold's "reps" are seconds, so exclude holds (mirrors the
        // main complete() path) rather than counting load × seconds as tonnage.
        let totalVolume = done.filter { $0.metric == .reps }.reduce(0) { $0 + $1.effectiveLoad * Double($1.actualReps) }

        session.countsTowardProgrammeWeek = !session.isBonus && disposition == .programmeSlot
        // Travel work never earns performance progression. Only the explicit "count this workout"
        // choice resolves the slot and carries its standing prescription into the next phase.
        if session.countsTowardProgrammeWeek {
            advanceWithoutPerformanceIfCurrent(session, programme: programme, context: context)
        }

        // Travel exercises live as one-offs on the day; remove them so the template is untouched.
        if let day = programme.allDays.first(where: { $0.dayIndex == session.dayIndex }) {
            for p in day.sortedPrescriptions where p.oneOff { context.delete(p) }
        }
        session.isComplete = true
        try? context.save()

        // Travel PRs are real lifts (heavier hotel dumbbells still count) — surface them even
        // though a travel session never lists per-lift progressions.
        return SessionSummary(dayName: session.dayName, week: session.week,
                              durationSeconds: session.durationSeconds, setsCompleted: done.count,
                              totalSets: working.count, totalVolume: totalVolume, units: programme.units,
                              lifts: [], prCount: done.filter(\.isPR).count,
                              loadMilestoneCount: done.filter(\.isLoadMilestone).count)
    }

    private static func liftSummary(_ p: ExercisePrescription, best: SetLog?,
                                    oldLoad: Double, oldRep: Int, isPR: Bool,
                                    isLoadMilestone: Bool) -> SessionSummary.Lift {
        SessionSummary.Lift(
            name: p.exerciseName, loadMode: p.loadMode, metric: p.metric,
            bestLoad: best?.actualLoad ?? 0, bestReps: best?.actualReps ?? 0,
            nextLoad: p.currentLoad, nextRepTarget: p.currentRepTarget,
            progressed: isHarderLoad(p.currentLoad, than: oldLoad, mode: p.loadMode)
                || p.currentRepTarget > oldRep,
            isPR: isPR, isLoadMilestone: isLoadMilestone)
    }

    /// The load the athlete actually worked at across a set of working sets — the hardest completed
    /// set (falling back to any set if none were ticked). Used to sync the prescription to reality.
    /// For assisted work, the smallest number is hardest because it means less assistance.
    /// Returns nil only when there are no sets at all. Note: 0 is a valid result (bodyweight).
    private static func representativeLoad(_ sets: [SetLog]) -> Double? {
        let completed = sets.filter(\.completed)
        let pool = completed.isEmpty ? sets : completed
        guard !pool.isEmpty else { return nil }
        return pool.first?.loadMode == .assisted
            ? pool.map(\.actualLoad).min()
            : pool.map(\.actualLoad).max()
    }

    /// Calibrated next-week displayed load for a just-completed estimated lift, derived purely from
    /// logged performance: best effective e1RM → working load for the bottom of the rep range at the
    /// upcoming RIR → backed out to the displayed number via LoadMode. Returns nil when there's no
    /// usable logged set (caller then leaves the estimate in place). Works entirely in display units
    /// (loads and the bodyweight snapshot share the user's unit).
    private static func calibratedLoad(prescription p: ExercisePrescription, working: [SetLog],
                                       nextRIR: Double) -> Double? {
        let usable = working.filter { $0.completed && $0.actualReps > 0 }
        guard !usable.isEmpty else { return nil }
        let bestE1RM = usable.map(\.e1RM).max() ?? 0
        guard bestE1RM > 0 else { return nil }

        let bodyweight = usable.first?.bodyweightAtTime ?? 0
        let targetReps = max(1, p.repMin + Int(nextRIR.rounded()))   // leave the RIR in the tank
        let workingEffective = Estimators.loadFor(e1RM: bestE1RM, reps: targetReps)
        let inc = p.loadIncrement > 0 ? p.loadIncrement : Units.kg.smallIncrement

        let combined = p.loadMode.displayed(forEffective: workingEffective, bodyweight: bodyweight,
                                            factor: p.bodyweightFactor)
        var displayed = combined / Double(max(1, p.unitCount))   // back to the per-implement number
        switch p.loadMode {
        case .added:      if displayed < inc { return 0 }   // not strong enough for plates → bodyweight only
        case .assisted:   displayed = max(0, displayed)
        case .total:      displayed = max(displayed, inc)
        case .bodyweight: return nil
        }
        return Estimators.round(displayed, to: inc)
    }

    /// Finish the clock, including a final open break when completing a paused workout.
    private static func recordDuration(_ session: WorkoutSession) {
        guard session.startedAt != nil else { return }
        let now = Date()
        session.durationSeconds = session.elapsedSeconds(at: now)
        session.endPause(at: now)
        session.endedAt = now
    }
}

/// Reads lifetime set history on SwiftData's model executor instead of the main actor. The Today
/// screen can remain interactive while a larger CloudKit-backed store materialises its old logs.
@ModelActor
actor ExerciseHistoryReader {
    func read(programmeID: String, dayIndex: Int? = nil) -> [String: WorkoutService.ExerciseHistory] {
        let programmeDescriptor = FetchDescriptor<Programme>(
            predicate: #Predicate { $0.uuid == programmeID }
        )
        guard let programme = try? modelContext.fetch(programmeDescriptor).first else { return [:] }

        var sessionDescriptor = FetchDescriptor<WorkoutSession>(
            predicate: #Predicate { $0.isComplete }
        )
        sessionDescriptor.relationshipKeyPathsForPrefetching = [\WorkoutSession.setLogs]
        let sessions = (try? modelContext.fetch(sessionDescriptor)) ?? []

        var unitByProgramme: [String: Units] = [:]
        for item in (try? modelContext.fetch(FetchDescriptor<Programme>())) ?? [] {
            unitByProgramme[item.uuid] = item.units
        }
        return WorkoutService.makeExerciseHistories(
            targetUnits: programme.units, programmeID: programmeID, dayIndex: dayIndex,
            sessions: sessions,
            unitByProgramme: unitByProgramme, since: BaselineService.resetDate(context: modelContext)
        )
    }
}
