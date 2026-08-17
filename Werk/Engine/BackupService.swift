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
    }

    struct ProgrammeDTO: Codable {
        var uuid, title, goalRaw, splitTypeRaw, unitsRaw, notes: String
        var totalWeeks, accumulationWeeks, daysPerWeek, reentryGapDays: Int
        var lastReentryReferenceDate, startDate, createdAt: Date?
        var includeWarmups, isActive: Bool
        var days: [DayDTO]
        var loadModelMigrated: Bool?   // added later — optional so older backups still decode
    }

    struct DayDTO: Codable {
        var dayIndex: Int
        var name: String
        var targetMusclesRaw: [String]
        var prescriptions: [PrescriptionDTO]
    }

    struct PrescriptionDTO: Codable {
        var order, sets, baseSets, repMin, repMax, restSeconds, currentRepTarget: Int
        var exerciseID, exerciseName, primaryMuscleRaw, roleRaw, specialSetRaw, progressionRuleRaw: String
        var targetRIR, loadIncrement, currentLoad, currentRIR, blockStartLoad: Double
        var oneOff: Bool
        var loadModeRaw: String?       // added later — optional so older backups still decode
        var bodyweightFactor: Double?
        var loadEstimated: Bool?
        var unitCount: Int?
        var unilateral: Bool?
        var metricRaw: String?         // added later — optional so older backups still decode
        var secondaryMusclesRaw: [String]?   // added later — optional so older backups still decode
    }

    struct SessionDTO: Codable {
        var date: Date
        var week, blockNumber, dayIndex, durationSeconds, reentryGapDays, reentryPercent: Int
        var dayName, programmeID, sessionNotes: String
        var startedAt: Date?
        var isComplete, isSkipped, isReentry: Bool
        var coachReview: String?       // added later — optional so older backups still decode
        var setLogs: [SetLogDTO]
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
        var metricRaw: String?         // added later — optional so older backups still decode
        var primaryMuscleRaw: String?  // muscle attribution snapshot; optional so older backups decode
        var secondaryMusclesRaw: [String]?
    }

    // MARK: - Export

    @MainActor
    static func export(context: ModelContext, now: Date = Date()) -> Data? {
        let profiles = (try? context.fetch(FetchDescriptor<TrainingProfile>())) ?? []
        let programmes = (try? context.fetch(FetchDescriptor<Programme>())) ?? []
        let sessions = (try? context.fetch(FetchDescriptor<WorkoutSession>())) ?? []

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

    // MARK: - Restore (replace everything)

    @MainActor
    static func restore(from data: Data, context: ModelContext) throws {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let file = try decoder.decode(BackupFile.self, from: data)

        // Clear existing graph (cascades remove days/prescriptions/logs).
        for p in (try? context.fetch(FetchDescriptor<Programme>())) ?? [] { context.delete(p) }
        for s in (try? context.fetch(FetchDescriptor<WorkoutSession>())) ?? [] { context.delete(s) }
        for pr in (try? context.fetch(FetchDescriptor<TrainingProfile>())) ?? [] { context.delete(pr) }

        for dto in file.profiles { context.insert(makeProfile(dto)) }
        for dto in file.programmes { context.insert(makeProgramme(dto, context: context)) }
        for dto in file.sessions { context.insert(makeSession(dto, context: context)) }
        try context.save()
    }

    // MARK: - Model → DTO

    private static func profileDTO(_ p: TrainingProfile) -> ProfileDTO {
        ProfileDTO(goalRaw: p.goalRaw, experienceRaw: p.experienceRaw, unitsRaw: p.unitsRaw,
                   daysPerWeek: p.daysPerWeek, sessionMinutes: p.sessionMinutes, equipmentRaw: p.equipmentRaw,
                   injuries: p.injuries, likes: p.likes, dislikes: p.dislikes, bodyweight: p.bodyweight,
                   includeWarmups: p.includeWarmups, createdAt: p.createdAt, sexRaw: p.sexRaw)
    }

    private static func programmeDTO(_ p: Programme) -> ProgrammeDTO {
        ProgrammeDTO(uuid: p.uuid, title: p.title, goalRaw: p.goalRaw, splitTypeRaw: p.splitTypeRaw,
                     unitsRaw: p.unitsRaw, notes: p.notes, totalWeeks: p.totalWeeks,
                     accumulationWeeks: p.accumulationWeeks, daysPerWeek: p.daysPerWeek,
                     reentryGapDays: p.reentryGapDays, lastReentryReferenceDate: p.lastReentryReferenceDate,
                     startDate: p.startDate, createdAt: p.createdAt, includeWarmups: p.includeWarmups,
                     isActive: p.isActive, days: p.sortedDays.map(dayDTO), loadModelMigrated: p.loadModelMigrated)
    }

    private static func dayDTO(_ d: TrainingDay) -> DayDTO {
        DayDTO(dayIndex: d.dayIndex, name: d.name, targetMusclesRaw: d.targetMusclesRaw,
               prescriptions: d.sortedPrescriptions.map(prescriptionDTO))
    }

    private static func prescriptionDTO(_ p: ExercisePrescription) -> PrescriptionDTO {
        PrescriptionDTO(order: p.order, sets: p.sets, baseSets: p.baseSets, repMin: p.repMin, repMax: p.repMax,
                        restSeconds: p.restSeconds, currentRepTarget: p.currentRepTarget,
                        exerciseID: p.exerciseID, exerciseName: p.exerciseName, primaryMuscleRaw: p.primaryMuscleRaw,
                        roleRaw: p.roleRaw, specialSetRaw: p.specialSetRaw, progressionRuleRaw: p.progressionRuleRaw,
                        targetRIR: p.targetRIR, loadIncrement: p.loadIncrement, currentLoad: p.currentLoad,
                        currentRIR: p.currentRIR, blockStartLoad: p.blockStartLoad, oneOff: p.oneOff,
                        loadModeRaw: p.loadModeRaw, bodyweightFactor: p.bodyweightFactor,
                        loadEstimated: p.loadEstimated, unitCount: p.unitCount, unilateral: p.unilateral,
                        metricRaw: p.metricRaw, secondaryMusclesRaw: p.secondaryMusclesRaw)
    }

    private static func sessionDTO(_ s: WorkoutSession) -> SessionDTO {
        SessionDTO(date: s.date, week: s.week, blockNumber: s.blockNumber, dayIndex: s.dayIndex,
                   durationSeconds: s.durationSeconds, reentryGapDays: s.reentryGapDays,
                   reentryPercent: s.reentryPercent, dayName: s.dayName, programmeID: s.programmeID,
                   sessionNotes: s.sessionNotes, startedAt: s.startedAt, isComplete: s.isComplete,
                   isSkipped: s.isSkipped, isReentry: s.isReentry, coachReview: s.coachReview,
                   setLogs: s.sortedLogs.map(setLogDTO))
    }

    private static func setLogDTO(_ l: SetLog) -> SetLogDTO {
        SetLogDTO(order: l.order, setIndex: l.setIndex, prescribedReps: l.prescribedReps, actualReps: l.actualReps,
                  exerciseID: l.exerciseID, exerciseName: l.exerciseName, specialSetRaw: l.specialSetRaw,
                  isWarmup: l.isWarmup, completed: l.completed, prescribedLoad: l.prescribedLoad,
                  actualLoad: l.actualLoad, rir: l.rir, loadModeRaw: l.loadModeRaw,
                  bodyweightAtTime: l.bodyweightAtTime, bodyweightFactor: l.bodyweightFactor,
                  unitCount: l.unitCount, countsForProgression: l.countsForProgression,
                  excludesProgrammeProgression: l.excludesProgrammeProgression,
                  metricRaw: l.metricRaw, primaryMuscleRaw: l.primaryMuscleRaw,
                  secondaryMusclesRaw: l.secondaryMusclesRaw)
    }

    // MARK: - DTO → Model

    private static func makeProfile(_ d: ProfileDTO) -> TrainingProfile {
        let p = TrainingProfile()
        p.goalRaw = d.goalRaw; p.experienceRaw = d.experienceRaw; p.unitsRaw = d.unitsRaw
        p.daysPerWeek = d.daysPerWeek; p.sessionMinutes = d.sessionMinutes; p.equipmentRaw = d.equipmentRaw
        p.injuries = d.injuries; p.likes = d.likes; p.dislikes = d.dislikes; p.bodyweight = d.bodyweight
        p.includeWarmups = d.includeWarmups; p.createdAt = d.createdAt
        p.sexRaw = d.sexRaw ?? BiologicalSex.male.rawValue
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
        var days: [TrainingDay] = []
        for dd in d.days {
            let day = TrainingDay()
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
                e.unitCount = pd.unitCount ?? 1
                e.unilateral = pd.unilateral ?? false
                e.secondaryMusclesRaw = pd.secondaryMusclesRaw ?? []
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
        var logs: [SetLog] = []
        for ld in d.setLogs {
            let l = SetLog()
            l.order = ld.order; l.setIndex = ld.setIndex; l.prescribedReps = ld.prescribedReps
            l.actualReps = ld.actualReps; l.exerciseID = ld.exerciseID; l.exerciseName = ld.exerciseName
            l.specialSetRaw = ld.specialSetRaw; l.isWarmup = ld.isWarmup; l.completed = ld.completed
            l.prescribedLoad = ld.prescribedLoad; l.actualLoad = ld.actualLoad; l.rir = ld.rir
            l.loadModeRaw = ld.loadModeRaw ?? LoadMode.total.rawValue
            l.bodyweightAtTime = ld.bodyweightAtTime ?? 0
            l.bodyweightFactor = ld.bodyweightFactor ?? 1
            l.unitCount = ld.unitCount ?? 1
            l.countsForProgression = ld.countsForProgression ?? true
            l.excludesProgrammeProgression = ld.excludesProgrammeProgression ?? false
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
