import Foundation
import SwiftData

/// SwiftData loading for the companion panel. The fetch deliberately avoids any predicate or sort on
/// the optional `session?` relationship: sorting on `\SetLog.session?.date` traps at runtime
/// (EXC_BREAKPOINT) on the first fetch, which crashed unfolded-landscape launches. Rows are filtered
/// and ordered in memory instead.
enum ExerciseCompanionStore {
    static let pageSize = 60

    /// Completed working sets for `exerciseID` from other, completed sessions, newest session first
    /// (then by set index). Paged so each model fetch stays bounded, but every page is read because
    /// the all-time best needs the whole history.
    @MainActor
    static func loadEntries(
        context: ModelContext, exerciseID key: String, excluding currentSession: PersistentIdentifier,
        fallbackUnits: Units, displayUnits: Units, pageSize: Int = ExerciseCompanionStore.pageSize
    ) async throws -> [ExerciseCompanionHistory.Entry] {
        var unitByProgramme: [String: Units] = [:]
        for programme in try context.fetch(FetchDescriptor<Programme>()) {
            unitByProgramme[programme.uuid] = programme.units
        }
        // No sortBy: insertion order is stable across offset pages; ordering happens below.
        var descriptor = FetchDescriptor<SetLog>(
            predicate: #Predicate { $0.exerciseID == key && $0.completed && !$0.isWarmup })
        descriptor.fetchLimit = pageSize
        var entries: [ExerciseCompanionHistory.Entry] = []
        var seen = Set<String>()
        while !Task.isCancelled {
            let logs = try context.fetch(descriptor)
            for log in logs {
                guard let session = log.session, session.isComplete,
                      session.persistentModelID != currentSession else { continue }
                let id = String(describing: log.persistentModelID)
                guard seen.insert(id).inserted else { continue }
                let conversion = UnitConvert(stored: unitByProgramme[session.programmeID] ?? fallbackUnits,
                                             display: displayUnits)
                entries.append(.init(
                    id: id, sessionID: String(describing: session.persistentModelID), date: session.date,
                    setIndex: log.setIndex, load: conversion.toDisplay(log.actualLoad),
                    effectiveLoad: conversion.toDisplay(log.effectiveLoad), reps: log.actualReps,
                    rir: log.rir, isWarmup: log.isWarmup, completed: log.completed,
                    sessionComplete: session.isComplete, isDuration: log.metric == .duration))
            }
            if logs.count < pageSize { break }
            descriptor.fetchOffset = (descriptor.fetchOffset ?? 0) + logs.count
            await Task.yield()
        }
        return entries.sorted {
            $0.date != $1.date ? $0.date > $1.date
                : $0.sessionID != $1.sessionID ? $0.sessionID < $1.sessionID
                : $0.setIndex < $1.setIndex
        }
    }
}
