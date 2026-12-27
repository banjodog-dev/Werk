import XCTest
import SwiftData
@testable import Werk

@MainActor
final class DisplayUnitsEditingTests: XCTestCase {
    private let pounds = UnitConvert(stored: .kg, display: .lb)

    func testSquatEditsRoundTripInPounds() {
        XCTAssertEqual(pounds.displayStep(5), 10)
        for entry in [185, 175, 195, 182.5, 190] {
            let stored = pounds.storeLoad(entry, increment: 5)
            XCTAssertEqual(stored, pounds.toStored(entry), accuracy: 0.000001)
            XCTAssertEqual(pounds.displayEditableLoad(stored, prescribed: 85, increment: 5), entry)
        }
    }

    func testUntouchedSquatMatchesTarget() {
        XCTAssertEqual(pounds.displayEditableLoad(85, prescribed: 85, increment: 5), 190)
        XCTAssertEqual(pounds.displayLoad(85, increment: 5), 190)
        XCTAssertEqual(Format.load(85, units: .kg, display: .lb, increment: 5), "190 lb")
    }

    func testEditsSnapToSmallestDisplayPlateAndCanBeCleared() {
        let stored = pounds.storeLoad(187, increment: 5)
        XCTAssertEqual(stored, pounds.toStored(187.5), accuracy: 0.000001)
        XCTAssertEqual(pounds.displayEditableLoad(stored, prescribed: 85, increment: 5), 187.5)
        XCTAssertEqual(pounds.storeLoad(0, increment: 5), 0)
        XCTAssertEqual(pounds.displayEditableLoad(0, prescribed: 85, increment: 5), 0)
    }

    func testKilogramEditBetweenConvertedSteps() {
        let kilos = UnitConvert(stored: .lb, display: .kg)
        XCTAssertEqual(kilos.displayStep(5), 2.5)
        let stored = kilos.storeLoad(81.25, increment: 5)
        XCTAssertEqual(kilos.displayEditableLoad(stored, prescribed: 185, increment: 5), 81.25)
    }

    func testSameUnitKeepsExactEntry() {
        for unit in Units.allCases {
            let conv = UnitConvert(stored: unit, display: unit)
            XCTAssertEqual(conv.storeLoad(83.3, increment: 5), 83.3)
            XCTAssertEqual(conv.displayEditableLoad(83.3, prescribed: 85, increment: 5), 83.3)
        }
    }

    private func makeContext() throws -> ModelContext {
        let schema = Schema([Programme.self, TrainingDay.self, ExercisePrescription.self,
                             WorkoutSession.self, SetLog.self])
        let config = ModelConfiguration(schema: schema, isStoredInMemoryOnly: true)
        return ModelContext(try ModelContainer(for: schema, configurations: [config]))
    }

    private func squat(_ index: Int, target: Double = 85) -> SetLog {
        let log = SetLog()
        log.exerciseID = "back_squat"
        log.setIndex = index
        log.prescribedLoad = target
        log.actualLoad = target
        log.actualReps = 8
        return log
    }

    func testCompletedEditAndCascadeSurviveReload() throws {
        let context = try makeContext()
        let session = WorkoutSession()
        let first = squat(0), next = squat(1)
        session.setLogs = [first, next]
        context.insert(session)
        XCTAssertTrue(first.toggleCompletion())
        first.actualLoad = pounds.storeLoad(185, increment: 5)
        first.enteredReps = 7
        WorkoutService.cascadeLoad(in: session.sortedLogs, from: first, increment: 5)
        XCTAssertEqual(next.actualLoad, first.actualLoad)
        XCTAssertEqual(LogMetrics.tonnage(session), pounds.toStored(185) * 7, accuracy: 0.000001)
        try context.save()

        let reloaded = ModelContext(context.container)
        let saved = try XCTUnwrap(reloaded.fetch(FetchDescriptor<WorkoutSession>()).first)
        let logs = saved.sortedLogs
        XCTAssertEqual(logs.map(\.completed), [true, false])
        XCTAssertEqual(logs.first?.actualReps, 7)
        for log in logs {
            XCTAssertEqual(log.actualLoad, pounds.toStored(185), accuracy: 0.000001)
            XCTAssertEqual(pounds.displayEditableLoad(log.actualLoad, prescribed: log.prescribedLoad, increment: 5), 185)
        }
    }

    func testCorrectingCompletedWeightReevaluatesPR() {
        let log = squat(0)
        XCTAssertTrue(log.toggleCompletion())
        let best = Estimators.e1RM(load: 84.5, reps: 8)
        XCTAssertTrue(WorkoutService.recordStatus(log, among: [log], bestHistoricalE1RM: best).isStrengthPR)
        log.actualLoad = pounds.storeLoad(185, increment: 5)
        XCTAssertFalse(WorkoutService.recordStatus(log, among: [log], bestHistoricalE1RM: best).isStrengthPR)
    }

    func testLaunchIncrementRepairPreservesEditedLoads() throws {
        let context = try makeContext()
        let programme = Programme()
        let day = TrainingDay()
        let prescription = ExercisePrescription()
        prescription.exerciseID = "back_squat"
        prescription.loadIncrement = 2.5
        day.prescriptions = [prescription]
        programme.days = [day]
        context.insert(programme)

        let session = WorkoutSession()
        session.programmeID = programme.uuid
        let edited = squat(0), untouched = squat(1, target: 82.5)
        edited.actualLoad = pounds.storeLoad(185, increment: 5)
        session.setLogs = [edited, untouched]
        context.insert(session)
        try context.save()

        WorkoutService.normalizeIncrements(programme, context: context)
        XCTAssertEqual(untouched.prescribedLoad, 85)
        XCTAssertEqual(untouched.actualLoad, 85)
        XCTAssertEqual(edited.actualLoad, pounds.toStored(185), accuracy: 0.000001)
    }
}
