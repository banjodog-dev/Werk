import XCTest
@testable import Werk

@MainActor
final class ExerciseOrderTests: XCTestCase {
    private func workout() -> WorkoutSession {
        let session = WorkoutSession()
        session.startedAt = Date()
        session.setLogs = [10, 30, 50, 70].flatMap { order in
            (0..<2).map { index in
                let log = SetLog()
                log.order = order
                log.setIndex = index
                log.session = session
                return log
            }
        }
        return session
    }

    func testDefaultAndMalformedOrdersUseNaturalSlotOrder() {
        let session = WorkoutSession()
        XCTAssertEqual(session.displayOrder(for: []), [])
        XCTAssertEqual(session.displayOrder(for: [30, 10, 30, 50]), [10, 30, 50])
        session.exerciseOrderJSON = "invalid"
        XCTAssertEqual(session.displayOrder(for: [50, 10, 30]), [10, 30, 50])
    }

    func testRemovedAndDuplicateSlotsAreIgnoredAndNewSlotsAppended() {
        let session = workout()
        session.exerciseOrderJSON = "[50,90,50,10]"
        XCTAssertEqual(session.exerciseSequence, [50, 10, 30, 70])
        XCTAssertEqual(session.displayOrder(for: [70, 50, 30]), [50, 30, 70])
    }

    func testMoveUpAndDownKeepsSlotIdentityAndNotes() {
        let session = workout()
        let logs = session.sortedLogs
        let orders = logs.map(\.order)
        session.setExerciseNote("Seat 5", forOrder: 50)
        session.focusedExerciseOrder = 50
        XCTAssertTrue(session.moveExercise(from: 2, to: 0))
        XCTAssertEqual(session.exerciseSequence, [50, 10, 30, 70])
        XCTAssertTrue(session.moveExercise(from: 0, to: 3))
        XCTAssertEqual(session.exerciseSequence, [10, 30, 70, 50])
        XCTAssertEqual(logs.map(\.order), orders)
        XCTAssertEqual(session.exerciseNote(forOrder: 50), "Seat 5")
        XCTAssertEqual(session.focusedExerciseOrder, 50)
    }

    func testNoOpAndOutOfBoundsMovesLeaveStorageAlone() {
        let session = workout()
        for (from, to) in [(0, -1), (3, 4), (-1, 0), (4, 3), (1, 1)] {
            XCTAssertFalse(session.moveExercise(from: from, to: to))
        }
        XCTAssertEqual(session.exerciseOrderJSON, "")
    }

    func testMoveRequiresActiveUnpausedWorkout() {
        let session = workout()
        session.startedAt = nil
        XCTAssertFalse(session.moveExercise(from: 0, to: 1))
        session.startedAt = Date()
        session.pausedAt = Date()
        XCTAssertFalse(session.moveExercise(from: 0, to: 1))
        session.pausedAt = nil
        session.isComplete = true
        XCTAssertFalse(session.moveExercise(from: 0, to: 1))
        session.isComplete = false
        session.isSkipped = true
        XCTAssertFalse(session.moveExercise(from: 0, to: 1))
        XCTAssertEqual(session.exerciseOrderJSON, "")
    }

    func testSessionOrderRoundTripsThroughJSON() throws {
        let session = workout()
        XCTAssertTrue(session.moveExercise(from: 3, to: 1))
        let stored = try JSONDecoder().decode([Int].self, from: Data(session.exerciseOrderJSON.utf8))
        XCTAssertEqual(stored, [10, 70, 30, 50])
        let restored = workout()
        XCTAssertEqual(restored.exerciseSequence, [10, 30, 50, 70])
        restored.exerciseOrderJSON = session.exerciseOrderJSON
        XCTAssertEqual(restored.exerciseSequence, stored)
    }

    func testCurrentAndNextFollowDisplayOrderWhileRespectingFocusAndWrapping() {
        let session = workout()
        session.exerciseOrderJSON = "[50,30,70,10]"
        XCTAssertEqual(WorkoutFlow.nextSet(in: session)?.order, 50)
        session.focusedExerciseOrder = 10
        session.focusedSetIndex = 1
        let logs = Dictionary(grouping: session.sortedLogs, by: \.order)
        let upcoming = WorkoutFlow.upcoming(in: session, sequence: session.exerciseSequence, logs: logs)
        XCTAssertEqual(upcoming.current?.order, 10)
        XCTAssertEqual(upcoming.current?.setIndex, 1)
        XCTAssertEqual(upcoming.nextOrder, 50)
        for log in session.workingSets(forOrder: 10) { log.completed = true }
        XCTAssertEqual(WorkoutFlow.nextSet(in: session)?.order, 50)
        session.isRebuild = true
        var recovery = session.recovery
        recovery.stoppedOrders = [50]
        session.recovery = recovery
        XCTAssertEqual(WorkoutFlow.nextSet(in: session)?.order, 30)
    }

    func testRemovingFocusedSlotResumesAfterItsOriginalDisplayPosition() {
        let session = workout()
        session.focusedExerciseOrder = 30
        session.setLogs?.removeAll { $0.order == 30 }
        XCTAssertEqual(WorkoutFlow.nextSet(in: session)?.order, 50)
        session.exerciseOrderJSON = "[50,30,10,70]"
        XCTAssertEqual(session.exerciseSequence, [50, 10, 70])
        XCTAssertEqual(WorkoutFlow.nextSet(in: session)?.order, 10)
    }

    func testDragCrossesUnevenNeighboursAndReversesWithoutDrift() throws {
        var drag = try XCTUnwrap(ExerciseDrag(order: 30, sequence: [50, 30, 70, 10],
                                              heights: [50: 300, 30: 80, 70: 120, 10: 400]))
        drag.update(translation: 59)
        XCTAssertEqual(drag.destination, 1)
        drag.update(translation: 61)
        XCTAssertEqual(drag.destination, 2)
        XCTAssertEqual(drag.shift(for: 70), -80)
        XCTAssertEqual(drag.shift(for: 10), 0)
        drag.update(translation: 321)
        XCTAssertEqual(drag.destination, 3)
        XCTAssertEqual(drag.shift(for: 10), -80)
        drag.update(translation: -151)
        XCTAssertEqual(drag.destination, 0)
        XCTAssertEqual(drag.shift(for: 50), 80)
        XCTAssertEqual(drag.shift(for: 70), 0)
        drag.update(translation: 0)
        XCTAssertEqual(drag.destination, 1)
        XCTAssertEqual(drag.shift(for: 50), 0)
    }
}
