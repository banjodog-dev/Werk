import Foundation
#if canImport(SwiftData)
import SwiftData
#endif
import XCTest
@testable import Werk

final class WorkoutEffortTests: XCTestCase {
    private let id = UUID().uuidString

    func testScale() {
        let labels = ["Easy", "Easy", "Easy", "Moderate", "Moderate", "Moderate",
                      "Hard", "Hard", "All Out", "All Out"]
        for score in 1...10 {
            XCTAssertEqual(EffortScale.clamp(score), score)
            XCTAssertEqual(EffortScale.label(for: score), labels[score - 1])
        }
        XCTAssertEqual(EffortScale.clamp(Int.min), 1)
        XCTAssertEqual(EffortScale.clamp(0), 1)
        XCTAssertEqual(EffortScale.clamp(11), 10)
        XCTAssertEqual(EffortScale.clamp(Int.max), 10)
        XCTAssertEqual(EffortScale.label(for: -1), "Easy")
        XCTAssertEqual(EffortScale.label(for: 20), "All Out")
    }

    func testEffortIsAnIndependentTransfer() throws {
        for origin in [WatchEffort.Device.phone, .watch] {
            for score in [7, nil] {
                let effort = WatchEffort(sessionID: id, score: score, origin: origin)
                let payload = effort.toTransferDictionary()
                XCTAssertEqual(payload.count, 1)
                let data = try XCTUnwrap(payload["werk.effort.v1"] as? Data)
                XCTAssertEqual(WatchEffort(transferDictionary: payload), effort)
                XCTAssertNil(WatchWorkoutSnapshot(transferDictionary: payload))
                XCTAssertNil(WatchWorkoutClear(transferDictionary: payload))
                XCTAssertNil(WatchCommand(transferDictionary: payload))
                XCTAssertNil(WatchEffort(transferDictionary: ["werk.effort.v2": data]))
            }
        }
        let clear = WatchWorkoutClear(sessionID: id, updatedAt: Date(), save: true)
        XCTAssertNil(WatchEffort(transferDictionary: clear.toTransferDictionary()))
        XCTAssertNil(WatchEffort(transferDictionary: [WatchEffort.transferKey: Data([0xff])]))
        XCTAssertNil(WatchEffort(transferDictionary: [WatchEffort.transferKey: "7"]))
        XCTAssertNil(WatchEffort(transferDictionary: [:]))
    }

    func testOnlyFinishingDevicePrompts() {
        let watch = EffortDecision(finishedOn: .watch)
        XCTAssertTrue(watch.shouldPrompt(on: .watch))
        XCTAssertFalse(watch.shouldPrompt(on: .phone))
        let phone = EffortDecision(finishedOn: .phone)
        XCTAssertTrue(phone.shouldPrompt(on: .phone))
        XCTAssertFalse(phone.shouldPrompt(on: .watch))
        XCTAssertEqual(phone.phoneWrite(watchRecorded: true, watchReachable: true), .none)
    }

    func testWatchAnswerCanPrecedeEndAndIsNeverEchoed() throws {
        let initial = EffortDecision(finishedOn: .phone)
        let effort = WatchEffort(sessionID: id, score: 8, origin: .watch)
        let result = try XCTUnwrap(initial.receiving(effort, on: .phone, sessionID: id))
        XCTAssertEqual(result.score, 8)
        XCTAssertTrue(result.answered)
        XCTAssertFalse(result.shouldPrompt(on: .phone))
        XCTAssertFalse(result.shouldPrompt(on: .watch))
        XCTAssertEqual(result.phoneWrite(watchRecorded: true, watchReachable: true), .none)
        XCTAssertEqual(result.phoneWrite(watchRecorded: true, watchReachable: false), .none)
        // When Watch collection failed, the phone saved the replacement workout.
        XCTAssertEqual(result.phoneWrite(watchRecorded: false, watchReachable: true), .local)
        XCTAssertNil(result.receiving(effort, on: .phone, sessionID: id))
        XCTAssertNil(initial.receiving(effort, on: .phone, sessionID: "another workout"))
        XCTAssertNil(initial.receiving(effort, on: .watch, sessionID: id))
    }

    func testSkipSuppressesPromptsAndAllWrites() throws {
        let skip = WatchEffort(sessionID: id, score: nil, origin: .watch)
        let result = try XCTUnwrap(EffortDecision(finishedOn: .watch).receiving(skip, on: .phone, sessionID: id))
        XCTAssertTrue(result.answered)
        XCTAssertNil(result.score)
        XCTAssertFalse(result.shouldPrompt(on: .phone))
        XCTAssertFalse(result.shouldPrompt(on: .watch))
        XCTAssertEqual(result.phoneWrite(watchRecorded: false, watchReachable: false), .none)
        XCTAssertEqual(result.phoneWrite(watchRecorded: true, watchReachable: true), .none)
        XCTAssertEqual(result.phoneWrite(watchRecorded: true, watchReachable: false), .none)
    }

    func testPhoneAnswerChoosesOneWriter() throws {
        let result = EffortDecision(finishedOn: .phone, answered: true, score: 7)
        XCTAssertEqual(result.phoneWrite(watchRecorded: false, watchReachable: true), .local)
        XCTAssertEqual(result.phoneWrite(watchRecorded: false, watchReachable: false), .local)
        XCTAssertEqual(result.phoneWrite(watchRecorded: true, watchReachable: true), .relay)
        XCTAssertEqual(result.phoneWrite(watchRecorded: true, watchReachable: false), .fallback)
        let relay = WatchEffort(sessionID: id, score: 12, origin: .phone)
        let watch = try XCTUnwrap(EffortDecision(finishedOn: .watch).receiving(relay, on: .watch, sessionID: id))
        XCTAssertFalse(watch.shouldPrompt(on: .watch))
        XCTAssertEqual(watch.score, 10)
    }

    #if canImport(SwiftData)
    @MainActor
    func testDelayedWatchAnswersPersistWithoutAnActiveWorkout() throws {
        let schema = Schema([WorkoutSession.self, SetLog.self])
        let container = try ModelContainer(for: schema, configurations: [
            ModelConfiguration(schema: schema, isStoredInMemoryOnly: true)
        ])
        let context = ModelContext(container)
        let rated = UUID()
        let skipped = UUID()
        for id in [rated, skipped] {
            let session = WorkoutSession()
            session.watchSessionID = id
            session.isComplete = true
            context.insert(session)
        }
        try context.save()
        func receive(_ id: UUID, _ score: Int?) {
            let effort = WatchEffort(sessionID: id.uuidString, score: score, origin: .watch)
            PhoneWorkoutSync.receiveEffort(effort, context: context)
        }
        receive(skipped, nil)
        receive(rated, 7)
        receive(skipped, 9)
        receive(rated, nil)
        let fresh = ModelContext(container)
        let results = try fresh.fetch(FetchDescriptor<WorkoutSession>())
        XCTAssertEqual(results.count, 2)
        XCTAssertTrue(results.allSatisfy { $0.effortAnswered && $0.finishedOnWatch })
        XCTAssertEqual(results.first { $0.watchSessionID == rated }?.effortScore, 7)
        XCTAssertNil(results.first { $0.watchSessionID == skipped }?.effortScore)
    }
    #endif
}
