import XCTest
@testable import Werk

final class TrainingSummaryTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func set(warmup: Bool = false, load: Double = 80, name: String = "Squat") -> BackupService.SetLogDTO {
        BackupService.SetLogDTO(order: 0, setIndex: 0, prescribedReps: 8, actualReps: 8,
            exerciseID: "squat", exerciseName: name, specialSetRaw: "none",
            isWarmup: warmup, completed: true, prescribedLoad: load, actualLoad: load, rir: 2,
            isPR: !warmup, note: warmup ? "Warm-up note must not appear" : "Knee felt fine",
            painScore: warmup ? nil : 1)
    }

    private func session(daysAgo: Double = 1, complete: Bool = true) -> BackupService.SessionDTO {
        BackupService.SessionDTO(date: now.addingTimeInterval(-daysAgo * 86400),
            week: 2, blockNumber: 1, dayIndex: 0, durationSeconds: 3600,
            reentryGapDays: 0, reentryPercent: 100, dayName: "Lower", programmeID: "plan",
            sessionNotes: "Good session", isComplete: complete, isSkipped: false, isReentry: false,
            setLogs: [set(), set(warmup: true, load: 20, name: "Warm-up squat")])
    }

    private func fixture(units: String = "kg", sessions: [BackupService.SessionDTO] = []) -> BackupService.BackupFile {
        let profile = BackupService.ProfileDTO(goalRaw: "strength", experienceRaw: "intermediate",
            unitsRaw: units, daysPerWeek: 3, sessionMinutes: 60, equipmentRaw: [],
            injuries: "Sensitive knee", likes: "Squats", dislikes: "Running", bodyweight: 80,
            includeWarmups: true, createdAt: now)
        let prescription = BackupService.PrescriptionDTO(order: 0, sets: 3, baseSets: 3,
            repMin: 6, repMax: 10, restSeconds: 120, currentRepTarget: 8,
            exerciseID: "squat", exerciseName: "Squat", primaryMuscleRaw: "quads", roleRaw: "primary",
            specialSetRaw: "none", progressionRuleRaw: "doubleProgression",
            targetRIR: 2, loadIncrement: 2.5, currentLoad: 80, currentRIR: 2, blockStartLoad: 70, oneOff: false)
        let programme = BackupService.ProgrammeDTO(uuid: "plan", title: "Strength plan",
            goalRaw: "strength", splitTypeRaw: "fullBody", unitsRaw: "kg", notes: "Plan notes",
            totalWeeks: 12, accumulationWeeks: 5, daysPerWeek: 3, reentryGapDays: 14,
            includeWarmups: true, isActive: true,
            days: [.init(dayIndex: 0, name: "Lower", targetMusclesRaw: [], prescriptions: [prescription])])
        return .init(exportedAt: now, profiles: [profile], programmes: [programme], sessions: sessions)
    }

    func testRecentSessionsAndWorkingSetsWithNotesAndPRs() {
        var recent = session()
        recent.isTravel = true
        recent.isRebuild = true
        let summary = TrainingSummary.generate(fixture(sessions: [recent, session(daysAgo: 60), session(complete: false)]), week: 3, block: 1)
        XCTAssertTrue(summary.contains("80.0 × 8 @ 2.0 PR pain:1/10 (Knee felt fine)"))
        XCTAssertTrue(summary.contains("60 min TRAVEL · REBUILD"))
        XCTAssertTrue(summary.contains("Current week: 3 · block: 1"))
        XCTAssertTrue(summary.contains("Sensitive knee"))
        XCTAssertEqual(summary.components(separatedBy: "### 20").count - 1, 1)
    }

    func testWarmupsAreOnlyCounted() {
        let summary = TrainingSummary.generate(fixture(sessions: [session()]))
        XCTAssertTrue(summary.contains("warm-ups: 1"))
        XCTAssertFalse(summary.contains("Warm-up squat"))
        XCTAssertFalse(summary.contains("Warm-up note must not appear"))
        XCTAssertFalse(summary.contains("20.0 × 8"))
    }

    func testNoSessionsStillIncludesProgrammeAndTargets() {
        let summary = TrainingSummary.generate(fixture())
        XCTAssertTrue(summary.contains("No completed sessions"))
        XCTAssertTrue(summary.contains("Strength plan"))
        XCTAssertTrue(summary.contains("3 × 80.0 kg × 8 reps"))
        XCTAssertTrue(summary.contains("insufficient comparable data"))
    }

    func testUnitsConvertHistoricalAndTargetLoads() {
        let kg = TrainingSummary.generate(fixture(sessions: [session()]))
        let lb = TrainingSummary.generate(fixture(units: "lb", sessions: [session()]))
        XCTAssertTrue(kg.contains("Units: kg"))
        XCTAssertTrue(lb.contains("Units: lb"))
        XCTAssertTrue(lb.contains("176.4 × 8 @ 2.0"))
        XCTAssertTrue(lb.contains("3 × 176.4 lb × 8 reps"))
    }

    func testSkippedSessionsAndLineLimit() {
        var skipped = session()
        skipped.isComplete = false
        skipped.isSkipped = true
        skipped.sessionNotes = "Line one\nLine two"
        let summary = TrainingSummary.generate(fixture(sessions: Array(repeating: skipped, count: 200)))
        XCTAssertTrue(summary.contains("SKIPPED"))
        XCTAssertTrue(summary.contains("Line one Line two"))
        XCTAssertTrue(summary.contains("Older sessions omitted"))
        XCTAssertLessThanOrEqual(summary.split(separator: "\n", omittingEmptySubsequences: false).count, 300)
    }

    func testTrendsIdentifyRegression() {
        var old = session(daysAgo: 40)
        old.setLogs = [set(load: 100)]
        let summary = TrainingSummary.generate(fixture(sessions: [old, session()]))
        XCTAssertTrue(summary.contains("best 100.0 kg"))
        XCTAssertTrue(summary.contains("estimated change -20.0% · regressed (2 sessions)"))
    }
}
