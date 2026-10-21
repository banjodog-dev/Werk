import Foundation

/// Rebuild uses explicit phases, never the normal volume ramp or failure-based progression.
struct RebuildPhase: Equatable, Sendable {
    let name: String
    let sets: Int
    let accessorySets: Int
    let targetRIR: ClosedRange<Double>
    let intent: String

    // Default to the easier end; confirmed effort anywhere in the range meets the target.
    var rir: Double { targetRIR.upperBound }
    var rirLabel: String { Self.rirLabel(targetRIR) }
    var setLabel: String {
        sets == accessorySets ? "\(sets) sets per exercise" : "\(sets) sets main / \(accessorySets) accessory"
    }

    func rirRange(lighter: Bool) -> ClosedRange<Double> {
        let extra = lighter ? 1.0 : 0
        return min(5, targetRIR.lowerBound + extra)...min(5, targetRIR.upperBound + extra)
    }

    static func rirLabel(_ range: ClosedRange<Double>) -> String {
        let low = Int(range.lowerBound), high = Int(range.upperBound)
        return low == high ? "\(low)" : "\(low)–\(high)"
    }

    static func at(week: Int) -> Self {
        switch week {
        case ...1: return .init(name: "Reset", sets: 2, accessorySets: 1, targetRIR: 4...5,
            intent: "Leave plenty in reserve. Notice how you feel 24–48 hours later, rather than adding sets because you feel good.")
        case 2: return .init(name: "Reload", sets: 2, accessorySets: 2, targetRIR: 4...4,
            intent: "Two sets for every exercise. Keep the load steady and finish feeling fresh.")
        case 3...4: return .init(name: "Build", sets: 2, accessorySets: 2, targetRIR: 3...3,
            intent: "Earn reps, then load, with comfortable next-day recovery. Keep volume at two sets.")
        case 5...7: return .init(name: "Consolidate", sets: 2, accessorySets: 2, targetRIR: 2...3,
            intent: "Repeat productive training at mostly RIR 2–3. Progress on two sets without adding volume.")
        default: return .init(name: "Reassess", sets: 2, accessorySets: 2, targetRIR: 2...3,
            intent: "Hold the dose and compare recovery with week one. If two sets are working, keep them; do not automatically add volume.")
        }
    }
}

enum ReadinessLevel: String, Codable, Sendable { case green, amber, red }

struct RebuildReadiness: Codable, Equatable, Sendable {
    var sleep = 3
    var energy = 3
    var soreness = 0
    var pain = 0
    var significantWeakness = false
    var systemicExhaustion = false

    // Keep the original answers when reading/resaving older recovery JSON. New check-ins ask
    // about pain anywhere; the highest legacy score preserves the existing readiness threshold.
    private var legacyElbowPain: Int?
    private var legacyPalmPain: Int?
    private enum CodingKeys: String, CodingKey {
        case sleep, energy, soreness, pain, significantWeakness, systemicExhaustion
        case legacyElbowPain = "elbowPain"
        case legacyPalmPain = "palmPain"
    }

    init() {}

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        sleep = try values.decodeIfPresent(Int.self, forKey: .sleep) ?? 3
        energy = try values.decodeIfPresent(Int.self, forKey: .energy) ?? 3
        soreness = try values.decodeIfPresent(Int.self, forKey: .soreness) ?? 0
        legacyElbowPain = try values.decodeIfPresent(Int.self, forKey: .legacyElbowPain)
        legacyPalmPain = try values.decodeIfPresent(Int.self, forKey: .legacyPalmPain)
        pain = try values.decodeIfPresent(Int.self, forKey: .pain)
            ?? max(legacyElbowPain ?? 0, legacyPalmPain ?? 0)
        significantWeakness = try values.decodeIfPresent(Bool.self, forKey: .significantWeakness) ?? false
        systemicExhaustion = try values.decodeIfPresent(Bool.self, forKey: .systemicExhaustion) ?? false
    }

    var level: ReadinessLevel {
        if pain >= 4 || significantWeakness || systemicExhaustion { return .red }
        if sleep <= 2 || energy <= 2 || soreness >= 3 || pain == 3 { return .amber }
        return .green
    }
}

struct RebuildPostSession: Codable, Equatable, Sendable {
    var difficulty = 3   // 1...5, easy to very hard
    var energy = 3       // 1...5, drained to energised
    var poor: Bool { difficulty >= 4 || energy <= 2 }
}

struct RebuildNextDay: Codable, Equatable, Sendable {
    var soreness = 0
    var symptomsWorsened = false
    var poor: Bool { soreness >= 3 || symptomsWorsened }
}

/// One additive JSON column keeps optional check-ins compatible with old SwiftData/CloudKit stores.
struct RebuildRecovery: Codable, Equatable, Sendable {
    var readiness: RebuildReadiness?
    var readinessDate: Date?
    var post: RebuildPostSession?
    var nextDay: RebuildNextDay?
    var completedAt: Date?
    var stoppedOrders: [Int] = []
    var adjustmentNotes: [String] = []
    var progressionNotes: [String]? = nil
    var planVersion: Int? = nil
}

/// Relative training demands, 0...5. These are programming heuristics, not injury diagnoses.
struct ExerciseStress: Codable, Hashable, Sendable {
    var elbow: Int
    var palmCompression: Int
    var grip: Int
    var axial: Int
    var systemic: Int
    var doms: Int
    var modifiers: [String] = []
}

extension ExerciseDef {
    var stress: ExerciseStress {
        switch id {
        case "machine_row":
            return .init(elbow: 2, palmCompression: 1, grip: 2, axial: 0, systemic: 1, doms: 1,
                         modifiers: ["Use a neutral grip", "Straps if comfortable"])
        case "bb_row", "pendlay_row":
            return .init(elbow: 3, palmCompression: 2, grip: 4, axial: 3, systemic: 3, doms: 2)
        case "neutral_lat_pulldown":
            return .init(elbow: 2, palmCompression: 1, grip: 2, axial: 0, systemic: 1, doms: 1,
                         modifiers: ["Neutral grip", "Straps if comfortable"])
        default:
            let lowerMachine = equipment.contains(.machine) && (primaryMuscle.group == .legs)
            if lowerMachine {
                return .init(elbow: 0, palmCompression: 0, grip: 0, axial: id == "hack_squat" ? 1 : 0,
                             systemic: pattern == .isolation ? 1 : 2, doms: 2)
            }
            let supported = equipment.contains(.machine) || equipment.contains(.cable)
            return .init(elbow: 2, palmCompression: 2, grip: supported ? 2 : 3,
                         axial: supported ? 0 : 2, systemic: supported ? 1 : 3, doms: supported ? 1 : 3)
        }
    }
}

struct RebuildSetResult: Sendable {
    var load: Double
    var reps: Int
    var rir: Double?
    var targetRIR: Double
    var pain: Int?
    var sharpPain: Bool
    var completed: Bool
}

enum RebuildEngine {
    /// Safety gates come first, including pain on a set that was stopped before completion.
    static func advance(load: Double, repTarget: Int, repMin: Int, repMax: Int,
                        increment: Double, mode: LoadMode, completedWeek: Int,
                        results: [RebuildSetResult], recovery: RebuildRecovery) -> PrescriptionUpdate {
        let phase = RebuildPhase.at(week: completedWeek + 1)
        func update(_ action: ProgressionAction, _ rationale: String,
                    load nextLoad: Double? = nil, reps: Int? = nil, sets: Int? = nil) -> PrescriptionUpdate {
            .init(newLoad: nextLoad ?? load, newRepTarget: reps ?? repTarget,
                  newSets: sets ?? phase.sets, newTargetRIR: phase.rir, action: action, rationale: rationale)
        }
        if results.contains(where: { $0.sharpPain || ($0.pain ?? 0) >= 4 }) {
            return update(.hold, "Stop this exercise. Choose a comfortable substitute or leave it out.")
        }
        if results.contains(where: { $0.pain == 3 }) || recovery.post?.poor == true || recovery.nextDay?.poor == true {
            // Choose a loadable 5–10% cut. If the equipment cannot express one, reduce
            // volume instead; a small cable load must not drop 25% just due to rounding.
            if mode == .total, load > 0 {
                let reduced = increment > 0 ? max(0, (load * 0.95 / increment).rounded(.down) * increment) : load * 0.925
                let fraction = (load - reduced) / load
                if fraction >= 0.05 - 0.00001 && fraction <= 0.10 + 0.00001 {
                    return update(.reduce, "Pain or recovery calls for 5–10% less load.", load: reduced)
                }
            }
            return update(.reduce, "Use one fewer set and keep the movement comfortable; leave it out if symptoms persist.",
                          sets: max(1, phase.sets - 1))
        }
        guard let readiness = recovery.readiness else {
            return update(.hold, "No pre-workout readiness was recorded. Keep the load steady.")
        }
        guard readiness.level == .green else {
            return update(.hold, "This workout began with reduced readiness. Repeat the load before progressing.")
        }
        guard recovery.post != nil else {
            return update(.hold, "The after-workout check is missing. Keep the load steady.")
        }
        guard completedWeek >= 3 && completedWeek < 7 else {
            return update(.hold, completedWeek >= 7
                ? "Hold the dose for reassessment. Review recovery before changing training; do not add volume automatically."
                : "Keep the load steady for the first three weeks. The first increase can follow a successful week-three workout.")
        }
        guard !results.isEmpty, results.allSatisfy(\.completed) else {
            return update(.hold, "Some working sets are incomplete. Repeat the load.")
        }
        guard results.allSatisfy({ $0.pain != nil }) else {
            return update(.hold, "Record pain for every working set before progression can be earned.")
        }
        guard results.allSatisfy({ $0.rir != nil }) else {
            return update(.hold, "Confirm actual reps in reserve for every working set before progression can be earned.")
        }
        guard results.allSatisfy({ ($0.rir ?? -1) >= $0.targetRIR }) else {
            return update(.hold, "The sets were harder than the target reps in reserve. Repeat the load.")
        }
        guard recovery.nextDay != nil else {
            return update(.hold, "Next-day recovery is still needed before reps or load can increase.")
        }
        let floorReps = results.map(\.reps).min() ?? 0
        if floorReps >= repMax, mode == .total, load > 0, increment > 0 {
            let candidate = ((load * 1.05 + 0.00001) / increment).rounded(.down) * increment
            let percent = (candidate - load) / load
            if percent >= 0.025 - 0.00001 && percent <= 0.05 + 0.00001 {
                return update(.addLoad, "Reps, effort, pain and recovery cleared: add \(Int((percent * 100).rounded()))%.",
                              load: candidate, reps: repMin)
            }
            return update(.hold, "The next equipment increment exceeds 5%. Hold the load or use a smaller increment.")
        }
        if floorReps >= repTarget && floorReps < repMax {
            return update(.addReps, "Recovery is comfortable. Add a rep with the same load.", reps: min(repMax, floorReps + 1))
        }
        return update(.hold, "Keep the load steady and consolidate comfortable reps.")
    }
}
