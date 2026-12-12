import XCTest
import SwiftData
@testable import Werk

/// Day titles must never surface a template key. `DayKind` stringified as "fullBodyA" in the AI
/// prompt, Claude echoed it back as the day name, and every session copied it onto the Today card.
@MainActor
final class DayNamingTests: XCTestCase {

    private func makeContext() throws -> ModelContext {
        let schema = Schema([
            TrainingProfile.self, Programme.self, TrainingDay.self,
            ExercisePrescription.self, WorkoutSession.self, SetLog.self
        ])
        let config = ModelConfiguration(schema: schema, isStoredInMemoryOnly: true)
        return ModelContext(try ModelContainer(for: schema, configurations: [config]))
    }

    private func input(days: Int, essentials: Bool = false) -> TrainingInput {
        TrainingInput(
            goal: .hypertrophy, experience: .intermediate, daysPerWeek: days, sessionMinutes: 60,
            units: .kg, bodyweight: 80, equipment: [.barbell, .dumbbell, .machine, .cable, .pullupBar],
            injuries: "", likes: "", dislikes: "", essentials: essentials)
    }

    func testRawKeysBecomeDisplayNames() {
        XCTAssertEqual(DayNaming.sanitized(["fullBodyA", "fullBodyB", "fullBodyC"]),
                       ["Full Body A", "Full Body B", "Full Body C"])
        XCTAssertEqual(DayNaming.sanitized(["upper", "lower", "upper", "lower"]),
                       ["Upper", "Lower", "Upper B", "Lower B"])
        XCTAssertEqual(DayNaming.sanitized(["push", "pull", "legs", "upper", "lower"]),
                       ["Push", "Pull", "Legs", "Upper", "Lower"])
        // Obvious variants of the same keys.
        XCTAssertEqual(DayNaming.sanitized(["full_body_b", "FullBodyC", "UPPER", "upperB"]),
                       ["Full Body B", "Full Body C", "Upper", "Upper B"])
        // A repeat counts the already-pretty day before it.
        XCTAssertEqual(DayNaming.sanitized(["Upper", "lower", "upper"]), ["Upper", "Lower", "Upper B"])
    }

    func testDisplayTitlesAreUnchanged() {
        let pretty = ["Full Body A", "Push", "Strength A", "Upper B", "Legs", "Bonus Full Body", "Day"]
        XCTAssertEqual(DayNaming.sanitized(pretty), pretty)
        for name in pretty { XCTAssertFalse(DayNaming.isRawKey(name), name) }
        XCTAssertEqual(DayNaming.sanitized(["Push", "Push"]), ["Push", "Push"], "a real title is never rewritten")
    }

    /// The prompt's suggested structure and the built-in factory share these titles.
    func testTemplateNamesAreDisplayTitles() {
        XCTAssertEqual(DayNaming.displayNames(for: SplitLibrary.days(for: 3, experience: .intermediate).1),
                       ["Full Body A", "Full Body B", "Full Body C"])
        XCTAssertEqual(ProgrammeFactory.make(input: input(days: 4)).days.map(\.name),
                       ["Upper", "Lower", "Upper B", "Lower B"])
        XCTAssertEqual(ProgrammeFactory.make(input: input(days: 2)).days.map(\.name),
                       ["Full Body A", "Full Body B"])
    }

    func testDraftSanitisesBlueprintNames() {
        var blueprint = ProgrammeFactory.make(input: input(days: 4))
        for i in blueprint.days.indices { blueprint.days[i].name = i.isMultiple(of: 2) ? "upper" : "lower" }
        XCTAssertEqual(WorkoutService.draft(blueprint).sortedDays.map(\.name), ["Upper", "Lower", "Upper B", "Lower B"])
    }

    func testRepairFixesDaysAndCopiedSessions() throws {
        let context = try makeContext()
        let programme = WorkoutService.insert(ProgrammeFactory.make(input: input(days: 4)), into: context)
        for day in programme.sortedDays { day.name = day.dayIndex.isMultiple(of: 2) ? "upper" : "lower" }
        try context.save()
        let revision = programme.templateRevision

        // Built from the raw day, so it copies "upper" — on the SECOND upper day.
        let session = try XCTUnwrap(WorkoutService.session(for: programme, week: 1, dayIndex: 2, context: context))
        XCTAssertEqual(session.dayName, "upper")
        // No matching day: the key is converted directly.
        let orphan = WorkoutSession()
        orphan.programmeID = "archived"; orphan.dayIndex = 1; orphan.dayName = "fullBodyB"
        context.insert(orphan)
        try context.save()

        WorkoutService.repairDayNames(context: context)

        XCTAssertEqual(programme.sortedDays.map(\.name), ["Upper", "Lower", "Upper B", "Lower B"])
        XCTAssertEqual(session.dayName, "Upper B")
        XCTAssertEqual(orphan.dayName, "Full Body B")
        XCTAssertEqual(programme.templateRevision, revision, "a rename is not a template change")
        XCTAssertFalse(context.hasChanges, "the repair saves")

        WorkoutService.repairDayNames(context: context)
        XCTAssertEqual(programme.sortedDays.map(\.name), ["Upper", "Lower", "Upper B", "Lower B"])
        XCTAssertFalse(context.hasChanges, "idempotent")
    }

    func testCompletionOffersBonusForEveryProgrammeButRebuild() throws {
        let context = try makeContext()
        let essentials = WorkoutService.insert(ProgrammeFactory.make(input: input(days: 3, essentials: true)), into: context)
        XCTAssertTrue(ProgrammeCompletion.offersBonus(essentials))
        let essentialsFour = WorkoutService.insert(ProgrammeFactory.make(input: input(days: 4, essentials: true)), into: context)
        XCTAssertTrue(ProgrammeCompletion.offersBonus(essentialsFour))
        let standard = WorkoutService.insert(ProgrammeFactory.make(input: input(days: 3)), into: context)
        XCTAssertTrue(ProgrammeCompletion.offersBonus(standard))
        standard.trainingModeRaw = "rebuild"
        XCTAssertFalse(ProgrammeCompletion.offersBonus(standard))
    }

    func testNextProgrammePrefillsFromProfileThenProgramme() throws {
        let context = try makeContext()
        let programme = WorkoutService.insert(ProgrammeFactory.make(input: input(days: 3, essentials: true)), into: context)

        let fallback = ProgrammeCompletion.nextProgrammeInput(profile: nil, finished: programme)
        XCTAssertTrue(fallback.essentials)
        XCTAssertEqual(fallback.daysPerWeek, 3)
        XCTAssertEqual(fallback.goal, programme.goal)

        var saved = input(days: 5)
        saved.goal = .strength; saved.likes = "front squats"; saved.bodyweight = 91
        let profile = WorkoutService.upsertTrainingProfile(saved, context: context)
        let prefill = ProgrammeCompletion.nextProgrammeInput(profile: profile, finished: programme)
        XCTAssertEqual(prefill.goal, .strength)
        XCTAssertEqual(prefill.daysPerWeek, 5)
        XCTAssertEqual(prefill.likes, "front squats")
        XCTAssertEqual(prefill.bodyweight, 91)
        XCTAssertFalse(prefill.essentials)
    }
}
