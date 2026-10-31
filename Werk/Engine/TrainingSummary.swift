import Foundation

/// Pure renderer over the existing backup snapshot. Never reads SwiftData or the filesystem.
enum TrainingSummary {
    static func generate(_ file: BackupService.BackupFile, week: Int? = nil, block: Int? = nil) -> String {
        let profile = file.profiles.sorted { $0.createdAt < $1.createdAt }.first
        let programme = file.programmes.filter(\.isActive).sorted { $0.uuid < $1.uuid }.first
        let units = profile?.unitsRaw ?? programme?.unitsRaw ?? "kg"
        let iso = ISO8601DateFormatter()
        func clean(_ text: String) -> String {
            String(text.split(whereSeparator: \.isNewline).joined(separator: " ").prefix(600))
        }
        func number(_ value: Double) -> String { String(format: "%.1f", locale: Locale(identifier: "en_US_POSIX"), value) }
        func load(_ value: Double, source: String) -> Double {
            guard source != units else { return value }
            return units == "lb" ? value * 2.2046226218 : value / 2.2046226218
        }
        func sourceUnits(_ session: BackupService.SessionDTO) -> String {
            file.programmes.first { $0.uuid == session.programmeID }?.unitsRaw ?? units
        }
        let recent = file.sessions.filter {
            ($0.isComplete || $0.isSkipped) && $0.date <= file.exportedAt &&
            $0.date >= file.exportedAt.addingTimeInterval(-56 * 86400)
        }.sorted { $0.date > $1.date }
        var lines = ["# Werk training summary", "Generated: \(iso.string(from: file.exportedAt)) · Units: \(units)", ""]
        if let programme {
            lines += ["## Current programme", "\(clean(programme.title)) · goal: \(programme.goalRaw) · split: \(programme.splitTypeRaw) · \(programme.daysPerWeek) days/week"]
            if let week, let block { lines.append("Current week: \(week) · block: \(block)") }
            if !programme.notes.isEmpty { lines.append("Notes: \(clean(programme.notes))") }
        } else { lines.append("No active programme.") }
        if let profile {
            lines += ["## Profile", "Goal: \(profile.goalRaw) · experience: \(profile.experienceRaw)",
                      "Injuries/notes: \(clean(profile.injuries))", "Likes: \(clean(profile.likes)) · dislikes: \(clean(profile.dislikes))"]
        }
        if let programme {
            lines.append("## Current targets (displayed load; added / assistance as labelled)")
            for day in programme.days.sorted(by: { $0.dayIndex < $1.dayIndex }) {
                lines.append("### \(clean(day.name))")
                for p in day.prescriptions.sorted(by: { $0.order < $1.order }) {
                    lines.append("- \(clean(p.exerciseName)): \(p.sets) × \(number(load(p.currentLoad, source: programme.unitsRaw))) \(units) × \(p.currentRepTarget)\(p.metricRaw == "duration" ? " seconds" : " reps") [\(p.loadModeRaw ?? "total"), \(p.unitCount ?? 1) unit(s)]")
                }
            }
            lines += ["## Main exercise trends (8 weeks)", "Best displayed load; estimated 1RM change compares first/last session best load × (1 + reps/30). Heuristic only (flat = ±2%); assistance, bodyweight and timed sets excluded."]
            let main = programme.days.flatMap(\.prescriptions).filter { $0.roleRaw == "primary" || $0.roleRaw == "secondary" }
            var seen = Set<String>()
            for p in main where seen.insert(p.exerciseID).inserted {
                var samples: [(Double, Double)] = []
                for s in recent.reversed() where !s.isSkipped && s.isTravel != true && s.isRebuild != true {
                    let sets = s.setLogs.filter {
                        $0.exerciseID == p.exerciseID && $0.completed && !$0.isWarmup &&
                        ($0.metricRaw ?? "reps") == "reps" && ($0.loadModeRaw ?? "total") != "assisted" &&
                        ($0.loadModeRaw ?? "total") != "bodyweight" && ($0.loadModeRaw ?? "total") != "added"
                    }
                    let estimates = sets.filter { $0.actualLoad > 0 && $0.actualReps > 0 }.map {
                        load($0.actualLoad, source: sourceUnits(s)) * (1 + Double($0.actualReps) / 30)
                    }
                    if let best = estimates.max() {
                        samples.append((sets.map { load($0.actualLoad, source: sourceUnits(s)) }.max() ?? 0, best))
                    }
                }
                guard let first = samples.first, let last = samples.last else {
                    lines.append("- \(clean(p.exerciseName)): insufficient comparable data")
                    continue
                }
                let change = (last.1 / first.1 - 1) * 100
                let status = samples.count < 2 ? "insufficient history" : change < -2 ? "regressed" : change <= 2 ? "stalled/flat" : "progressing"
                lines.append("- \(clean(p.exerciseName)): best \(number(samples.map { $0.0 }.max() ?? 0)) \(units); estimated change \(number(change))% · \(status) (\(samples.count) sessions)")
            }
        }
        lines += ["## Sessions — last 8 weeks", "Working sets only: load × reps @ RIR (or seconds for timed sets). Warm-ups counted only."]
        if recent.isEmpty { lines.append("No completed sessions in the last 8 weeks.") }
        for s in recent {
            var flags: [String] = []
            if s.isSkipped { flags.append("SKIPPED") }
            if s.isTravel == true { flags.append("TRAVEL") }
            if s.isRebuild == true { flags.append("REBUILD") }
            if s.isReentry { flags.append("RE-ENTRY") }
            var section = ["### \(iso.string(from: s.date).prefix(10)) · \(clean(s.dayName)) · \(s.durationSeconds / 60) min \(flags.joined(separator: " · ")) · warm-ups: \(s.setLogs.filter { $0.isWarmup && $0.completed }.count)"]
            if !s.sessionNotes.isEmpty { section.append("Notes: \(clean(s.sessionNotes))") }
            let working = s.setLogs.filter { !$0.isWarmup && $0.completed }.sorted {
                $0.order == $1.order ? $0.setIndex < $1.setIndex : $0.order < $1.order
            }
            for order in Set(working.map(\.order)).sorted() {
                let sets = working.filter { $0.order == order }
                guard let first = sets.first else { continue }
                let values = sets.map { l in
                    var value = "\(number(load(l.actualLoad, source: sourceUnits(s)))) × \(l.actualReps)\(l.metricRaw == "duration" ? "s" : "") @ \(number(l.rir))"
                    if l.isPR == true { value += " PR" }
                    if let pain = l.painScore { value += " pain:\(pain)/10" }
                    if l.sharpPain == true { value += " sharp pain" }
                    if let note = l.note, !note.isEmpty { value += " (\(clean(note)))" }
                    return value
                }
                section.append("- \(clean(first.exerciseName)) [\(first.loadModeRaw ?? "total"), \(first.unitCount ?? 1) unit(s)]: \(values.joined(separator: "; "))")
            }
            guard lines.count + section.count < 298 else {
                lines.append("Older sessions omitted to keep this summary compact; full history is in werk-backup.json.")
                break
            }
            lines += section
        }
        if lines.count > 299 { lines = Array(lines.prefix(298)) + ["Summary truncated; see werk-backup.json for all data."] }
        return lines.joined(separator: "\n") + "\n"
    }
}
