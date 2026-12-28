import Foundation
import SwiftData

/// JSON export/import of the entire data graph — a manual safety net independent of iCloud.
/// Restore replaces everything currently stored with the backup's contents.
enum BackupService {

    // MARK: - DTOs

    struct BackupFile: Codable {
        var version = 1
        var exportedAt: Date
        var profiles: [ProfileDTO]
        var programmes: [ProgrammeDTO]
        var sessions: [SessionDTO]
    }

    struct ProfileDTO: Codable {
        var goalRaw, experienceRaw, unitsRaw: String
        var daysPerWeek, sessionMinutes: Int
        var equipmentRaw: [String]
        var injuries, likes, dislikes: String
        var bodyweight: Double
        var includeWarmups: Bool
        var createdAt: Date
        var sexRaw: String?   // added later — optional so older backups still decode
        var exerciseRotationRaw: String?   // optional so older backups keep the default
        var essentials: Bool?
        var baselineResetAt: Date?
    }

    struct ProgrammeDTO: Codable {
        var uuid, title, goalRaw, splitTypeRaw, unitsRaw, notes: String
        var totalWeeks, accumulationWeeks, daysPerWeek, reentryGapDays: Int
        var lastReentryReferenceDate, startDate, createdAt: Date?
        var includeWarmups, isActive: Bool
        var days: [DayDTO]
        var loadModelMigrated: Bool?   // added later — optional so older backups still decode
        var designSourceRaw, designNote, designRationale: String?
        var designedAt: Date?
        var trainingModeRaw: String?
        var baselineResetAt: Date?
    }

    struct DayDTO: Codable {
        var dayIndex: Int
        var name: String
        var targetMusclesRaw: [String]
        var prescriptions: [PrescriptionDTO]
        var isBonus: Bool?
    }

    struct PrescriptionDTO: Codable {
        var order, sets, baseSets, repMin, repMax, restSeconds, currentRepTarget: Int
        var exerciseID, exerciseName, primaryMuscleRaw, roleRaw, specialSetRaw, progressionRuleRaw: String
        var targetRIR, loadIncrement, currentLoad, currentRIR, blockStartLoad: Double
        var oneOff: Bool
        var loadModeRaw: String?       // added later — optional so older backups still decode
        var bodyweightFactor: Double?
        var loadEstimated: Bool?
        var loadSourceRaw: String?          // optional so older backups remain legacy-repair eligible
        var unitCount: Int?
        var unilateral: Bool?
        var metricRaw: String?         // added later — optional so older backups still decode
        var secondaryMusclesRaw: [String]?   // added later — optional so older backups still decode
        var setupNotes: String?
        var rebuildSetLimit: Int?
    }

    struct SessionDTO: Codable {
        var date: Date
        var week, blockNumber, dayIndex, durationSeconds, reentryGapDays, reentryPercent: Int
        var dayName, programmeID, sessionNotes: String
        var startedAt: Date?
        var isComplete, isSkipped, isReentry: Bool
        var isBonus: Bool?
        var isTravel: Bool?                    // optional so older backups still decode
        var countsTowardProgrammeWeek: Bool?  // maintenance-only travel sessions set false
        var coachReview: String?       // added later — optional so older backups still decode
        var onDeckPreview: String?
        var setLogs: [SetLogDTO]
        var isRebuild: Bool?
        var recoveryJSON: String?
        var recoveryActivity: String?
        var focusedExerciseOrder: Int?
        var focusedSetIndex: Int?
        var pausedAt: Date?
        var endedAt: Date?
        var pauseIntervalsJSON: String?
        var exerciseOrderJSON: String?
    }

    struct SetLogDTO: Codable {
        var order, setIndex, prescribedReps, actualReps: Int
        var exerciseID, exerciseName, specialSetRaw: String
        var isWarmup, completed: Bool
        var prescribedLoad, actualLoad, rir: Double
        var loadModeRaw: String?       // added later — optional so older backups still decode
        var bodyweightAtTime: Double?
        var bodyweightFactor: Double?
        var unitCount: Int?
        var countsForProgression: Bool?
        var excludesProgrammeProgression: Bool?  // temporary session constraint; older backups default false
        var isPR: Bool?                       // strength PR; optional for older backups
        var isLoadMilestone: Bool?            // hardest external load, separate from strength
        var metricRaw: String?         // added later — optional so older backups still decode
        var primaryMuscleRaw: String?  // muscle attribution snapshot; optional so older backups decode
        var secondaryMusclesRaw: [String]?
        var note: String?
        var painScore: Int?
        var sharpPain: Bool?
        var recoveryRIRConfirmed: Bool?
        var prescribedRIR: Double?
        var prescribedRIRUpperBound: Double?
    }

    // MARK: - Export

    @MainActor
    static func export(context: ModelContext, now: Date = Date()) -> Data? {
        // A failed fetch must never produce a valid-looking, incomplete backup.
        guard let profiles = try? context.fetch(FetchDescriptor<TrainingProfile>()),
              let programmes = try? context.fetch(FetchDescriptor<Programme>()),
              let sessions = try? context.fetch(FetchDescriptor<WorkoutSession>()) else { return nil }

        let file = BackupFile(
            exportedAt: now,
            profiles: profiles.map(profileDTO),
            programmes: programmes.map(programmeDTO),
            sessions: sessions.map(sessionDTO)
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        return try? encoder.encode(file)
    }

    enum RestoreError: LocalizedError {
        case unsupportedVersion(Int)

        var errorDescription: String? {
            switch self {
            case .unsupportedVersion(let version):
                return "Backup version \(version) isn't supported by this version of Werk. Update Werk and try again."
            }
        }
    }

    // MARK: - Restore (replace everything)

    @MainActor
    static func restore(from data: Data, context: ModelContext) throws {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let file = try decoder.decode(BackupFile.self, from: data)

        guard file.version == 1 else { throw RestoreError.unsupportedVersion(file.version) }
        // Fetch everything before the first deletion so a read failure leaves the graph intact.
        let programmes = try context.fetch(FetchDescriptor<Programme>())
        let sessions = try context.fetch(FetchDescriptor<WorkoutSession>())
        let profiles = try context.fetch(FetchDescriptor<TrainingProfile>())
        // Preserve pending edits before replacing the graph; rollback then restores this checkpoint.
        try context.save()
        do {
            for p in programmes { context.delete(p) }
            for s in sessions { context.delete(s) }
            for pr in profiles { context.delete(pr) }
            for dto in file.profiles { context.insert(makeProfile(dto)) }
            for dto in file.programmes { context.insert(makeProgramme(dto, context: context)) }
            for dto in file.sessions { context.insert(makeSession(dto, context: context)) }
            try context.save()
        } catch {
            context.rollback()
            throw error
        }
        WorkoutService.deduplicateTrainingProfiles(context: context)
        RestActivityController.end()   // a restored graph must not inherit the replaced workout's timer
        WorkoutService.repairStoredPersonalRecords(context: context)
        RebuildService.refreshLegacyGuidance(context: context)
    }

    // MARK: - Model → DTO

    private static func profileDTO(_ p: TrainingProfile) -> ProfileDTO {
        ProfileDTO(goalRaw: p.goalRaw, experienceRaw: p.experienceRaw, unitsRaw: p.unitsRaw,
                   daysPerWeek: p.daysPerWeek, sessionMinutes: p.sessionMinutes, equipmentRaw: p.equipmentRaw,
                   injuries: p.injuries, likes: p.likes, dislikes: p.dislikes, bodyweight: p.bodyweight,
                   includeWarmups: p.includeWarmups, createdAt: p.createdAt, sexRaw: p.sexRaw,
                   exerciseRotationRaw: p.exerciseRotationRaw, essentials: p.essentials, baselineResetAt: p.baselineResetAt)
    }

    private static func programmeDTO(_ p: Programme) -> ProgrammeDTO {
        ProgrammeDTO(uuid: p.uuid, title: p.title, goalRaw: p.goalRaw, splitTypeRaw: p.splitTypeRaw,
                     unitsRaw: p.unitsRaw, notes: p.notes, totalWeeks: p.totalWeeks,
                     accumulationWeeks: p.accumulationWeeks, daysPerWeek: p.daysPerWeek,
                     reentryGapDays: p.reentryGapDays, lastReentryReferenceDate: p.lastReentryReferenceDate,
                     startDate: p.startDate, createdAt: p.createdAt, includeWarmups: p.includeWarmups,
                     isActive: p.isActive, days: p.allDays.map(dayDTO), loadModelMigrated: p.loadModelMigrated,
                     designSourceRaw: p.designSourceRaw, designNote: p.designNote,
                     designRationale: p.designRationale, designedAt: p.designedAt, trainingModeRaw: p.trainingModeRaw, baselineResetAt: p.baselineResetAt)
    }

    private static func dayDTO(_ d: TrainingDay) -> DayDTO {
        DayDTO(dayIndex: d.dayIndex, name: d.name, targetMusclesRaw: d.targetMusclesRaw,
               prescriptions: d.sortedPrescriptions.map(prescriptionDTO), isBonus: d.isBonus)
    }

    private static func prescriptionDTO(_ p: ExercisePrescription) -> PrescriptionDTO {
        PrescriptionDTO(order: p.order, sets: p.sets, baseSets: p.baseSets, repMin: p.repMin, repMax: p.repMax,
                        restSeconds: p.restSeconds, currentRepTarget: p.currentRepTarget,
                        exerciseID: p.exerciseID, exerciseName: p.exerciseName, primaryMuscleRaw: p.primaryMuscleRaw,
                        roleRaw: p.roleRaw, specialSetRaw: p.specialSetRaw, progressionRuleRaw: p.progressionRuleRaw,
                        targetRIR: p.targetRIR, loadIncrement: p.loadIncrement, currentLoad: p.currentLoad,
                        currentRIR: p.currentRIR, blockStartLoad: p.blockStartLoad, oneOff: p.oneOff,
                        loadModeRaw: p.loadModeRaw, bodyweightFactor: p.bodyweightFactor,
                        loadEstimated: p.loadEstimated, loadSourceRaw: p.loadSourceRaw,
                        unitCount: p.unitCount, unilateral: p.unilateral,
                        metricRaw: p.metricRaw, secondaryMusclesRaw: p.secondaryMusclesRaw, setupNotes: p.setupNotes, rebuildSetLimit: p.rebuildSetLimit)
    }

    private static func sessionDTO(_ s: WorkoutSession) -> SessionDTO {
        SessionDTO(date: s.date, week: s.week, blockNumber: s.blockNumber, dayIndex: s.dayIndex,
                   durationSeconds: s.durationSeconds, reentryGapDays: s.reentryGapDays,
                   reentryPercent: s.reentryPercent, dayName: s.dayName, programmeID: s.programmeID,
                   sessionNotes: s.sessionNotes, startedAt: s.startedAt, isComplete: s.isComplete,
                   isSkipped: s.isSkipped, isReentry: s.isReentry, isBonus: s.isBonus, isTravel: s.isTravel,
                   countsTowardProgrammeWeek: s.countsTowardProgrammeWeek,
                   coachReview: s.coachReview, onDeckPreview: s.onDeckPreview,
                   setLogs: s.sortedLogs.map(setLogDTO), isRebuild: s.isRebuild,
                   recoveryJSON: s.recoveryJSON, recoveryActivity: s.recoveryActivity,
                   focusedExerciseOrder: s.focusedExerciseOrder, focusedSetIndex: s.focusedSetIndex,
                   pausedAt: s.pausedAt, endedAt: s.endedAt, pauseIntervalsJSON: s.pauseIntervalsJSON,
                   exerciseOrderJSON: s.exerciseOrderJSON)
    }

    private static func setLogDTO(_ l: SetLog) -> SetLogDTO {
        SetLogDTO(order: l.order, setIndex: l.setIndex, prescribedReps: l.prescribedReps, actualReps: l.actualReps,
                  exerciseID: l.exerciseID, exerciseName: l.exerciseName, specialSetRaw: l.specialSetRaw,
                  isWarmup: l.isWarmup, completed: l.completed, prescribedLoad: l.prescribedLoad,
                  actualLoad: l.actualLoad, rir: l.rir, loadModeRaw: l.loadModeRaw,
                  bodyweightAtTime: l.bodyweightAtTime, bodyweightFactor: l.bodyweightFactor,
                  unitCount: l.unitCount, countsForProgression: l.countsForProgression,
                  excludesProgrammeProgression: l.excludesProgrammeProgression,
                  isPR: l.isPR, isLoadMilestone: l.isLoadMilestone,
                  metricRaw: l.metricRaw, primaryMuscleRaw: l.primaryMuscleRaw,
                  secondaryMusclesRaw: l.secondaryMusclesRaw, note: l.note, painScore: l.painScore,
                  sharpPain: l.sharpPain, recoveryRIRConfirmed: l.recoveryRIRConfirmed, prescribedRIR: l.prescribedRIR,
                  prescribedRIRUpperBound: l.prescribedRIRUpperBound)
    }

    // MARK: - DTO → Model

    private static func makeProfile(_ d: ProfileDTO) -> TrainingProfile {
        let p = TrainingProfile()
        p.goalRaw = d.goalRaw; p.experienceRaw = d.experienceRaw; p.unitsRaw = d.unitsRaw
        p.daysPerWeek = d.daysPerWeek; p.sessionMinutes = d.sessionMinutes; p.equipmentRaw = d.equipmentRaw
        p.injuries = d.injuries; p.likes = d.likes; p.dislikes = d.dislikes; p.bodyweight = d.bodyweight
        p.includeWarmups = d.includeWarmups; p.createdAt = d.createdAt
        p.essentials = d.essentials ?? false
        p.baselineResetAt = d.baselineResetAt
        p.sexRaw = d.sexRaw ?? BiologicalSex.male.rawValue
        p.exerciseRotationRaw = d.exerciseRotationRaw ?? ExerciseRotation.refreshAccessories.rawValue
        return p
    }

    private static func makeProgramme(_ d: ProgrammeDTO, context: ModelContext) -> Programme {
        let p = Programme()
        p.uuid = d.uuid; p.title = d.title; p.goalRaw = d.goalRaw; p.splitTypeRaw = d.splitTypeRaw
        p.unitsRaw = d.unitsRaw; p.notes = d.notes; p.totalWeeks = d.totalWeeks
        p.accumulationWeeks = d.accumulationWeeks; p.daysPerWeek = d.daysPerWeek
        p.reentryGapDays = d.reentryGapDays; p.lastReentryReferenceDate = d.lastReentryReferenceDate
        p.startDate = d.startDate ?? Date(); p.createdAt = d.createdAt ?? Date()
        p.includeWarmups = d.includeWarmups; p.isActive = d.isActive
        p.loadModelMigrated = d.loadModelMigrated ?? true   // restored data is already in new shape
        p.designSourceRaw = d.designSourceRaw ?? DesignSource.unknown.rawValue
        p.designNote = d.designNote ?? ""
        p.designRationale = d.designRationale ?? ""
        p.designedAt = d.designedAt
        p.baselineResetAt = d.baselineResetAt
        p.trainingModeRaw = d.trainingModeRaw ?? "standard"
        var days: [TrainingDay] = []
        for dd in d.days {
            let day = TrainingDay()
            day.isBonus = dd.isBonus ?? false
            day.dayIndex = dd.dayIndex; day.name = dd.name; day.targetMusclesRaw = dd.targetMusclesRaw
            day.programme = p
            context.insert(day)
            var rx: [ExercisePrescription] = []
            for pd in dd.prescriptions {
                let e = ExercisePrescription()
                e.order = pd.order; e.sets = pd.sets; e.baseSets = pd.baseSets; e.repMin = pd.repMin
                e.repMax = pd.repMax; e.restSeconds = pd.restSeconds; e.currentRepTarget = pd.currentRepTarget
                e.exerciseID = pd.exerciseID; e.exerciseName = pd.exerciseName; e.primaryMuscleRaw = pd.primaryMuscleRaw
                e.roleRaw = pd.roleRaw; e.specialSetRaw = pd.specialSetRaw; e.progressionRuleRaw = pd.progressionRuleRaw
                e.targetRIR = pd.targetRIR; e.loadIncrement = pd.loadIncrement; e.currentLoad = pd.currentLoad
                e.currentRIR = pd.currentRIR; e.blockStartLoad = pd.blockStartLoad; e.oneOff = pd.oneOff
                e.loadModeRaw = pd.loadModeRaw ?? LoadMode.total.rawValue
                e.metricRaw = pd.metricRaw ?? SetMetric.reps.rawValue
                e.bodyweightFactor = pd.bodyweightFactor ?? 1
                e.loadEstimated = pd.loadEstimated ?? false
                e.loadSourceRaw = pd.loadSourceRaw ?? PrescriptionLoadSource.legacyUnknown.rawValue
                e.unitCount = pd.unitCount ?? 1
                e.unilateral = pd.unilateral ?? false
                e.secondaryMusclesRaw = pd.secondaryMusclesRaw ?? []
                e.setupNotes = pd.setupNotes ?? ""
                e.rebuildSetLimit = pd.rebuildSetLimit
                e.day = day
                context.insert(e)
                rx.append(e)
            }
            day.prescriptions = rx
            days.append(day)
        }
        p.days = days
        return p
    }

    private static func makeSession(_ d: SessionDTO, context: ModelContext) -> WorkoutSession {
        let s = WorkoutSession()
        s.date = d.date; s.week = d.week; s.blockNumber = d.blockNumber; s.dayIndex = d.dayIndex
        s.durationSeconds = d.durationSeconds; s.reentryGapDays = d.reentryGapDays
        s.reentryPercent = d.reentryPercent; s.dayName = d.dayName; s.programmeID = d.programmeID
        s.sessionNotes = d.sessionNotes; s.startedAt = d.startedAt; s.isComplete = d.isComplete
        s.isSkipped = d.isSkipped; s.isReentry = d.isReentry; s.coachReview = d.coachReview ?? ""
        s.onDeckPreview = d.onDeckPreview ?? ""
        s.isRebuild = d.isRebuild ?? false
        s.recoveryJSON = d.recoveryJSON ?? ""
        s.recoveryActivity = d.recoveryActivity ?? ""
        s.focusedExerciseOrder = d.focusedExerciseOrder
        s.focusedSetIndex = d.focusedSetIndex
        s.pausedAt = d.pausedAt
        s.endedAt = d.endedAt
        s.pauseIntervalsJSON = d.pauseIntervalsJSON ?? ""
        s.exerciseOrderJSON = d.exerciseOrderJSON ?? ""
        s.isBonus = d.isBonus ?? false
        s.isTravel = d.isTravel ?? false
        s.countsTowardProgrammeWeek = d.countsTowardProgrammeWeek ?? true
        var logs: [SetLog] = []
        for ld in d.setLogs {
            let l = SetLog()
            l.order = ld.order; l.setIndex = ld.setIndex; l.prescribedReps = ld.prescribedReps
            l.actualReps = ld.actualReps; l.exerciseID = ld.exerciseID; l.exerciseName = ld.exerciseName
            l.specialSetRaw = ld.specialSetRaw; l.isWarmup = ld.isWarmup
            l.prescribedLoad = ld.prescribedLoad; l.actualLoad = ld.actualLoad; l.rir = ld.rir
            l.loadModeRaw = ld.loadModeRaw ?? LoadMode.total.rawValue
            l.bodyweightAtTime = ld.bodyweightAtTime ?? 0
            l.bodyweightFactor = ld.bodyweightFactor ?? 1
            l.unitCount = ld.unitCount ?? 1
            l.countsForProgression = ld.countsForProgression ?? true
            l.excludesProgrammeProgression = ld.excludesProgrammeProgression ?? false
            if !l.needsDropReps {
                l.completed = ld.completed
                l.isPR = ld.isPR ?? false
                l.isLoadMilestone = ld.isLoadMilestone ?? false
            }
            l.note = ld.note ?? ""
            l.painScore = ld.painScore
            l.sharpPain = ld.sharpPain ?? false
            l.recoveryRIRConfirmed = ld.recoveryRIRConfirmed ?? false
            l.prescribedRIR = ld.prescribedRIR ?? ld.rir
            l.prescribedRIRUpperBound = ld.prescribedRIRUpperBound
            l.metricRaw = ld.metricRaw ?? SetMetric.reps.rawValue
            // Empty primary ⇒ pre-snapshot row; backfillMuscleAttribution re-derives it on launch.
            l.primaryMuscleRaw = ld.primaryMuscleRaw ?? ""
            l.secondaryMusclesRaw = ld.secondaryMusclesRaw ?? []
            l.session = s
            context.insert(l)
            logs.append(l)
        }
        s.setLogs = logs
        return s
    }
}
