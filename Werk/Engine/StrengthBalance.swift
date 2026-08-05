import Foundation

/// Long-horizon strength balance, deliberately separate from `MuscleFatigue`.
///
/// A raw 1RM cannot be compared across exercises: 100 kg means something entirely different on a
/// squat, row and curl. Each observation is therefore divided by Werk's exercise-specific expected
/// 1RM for the athlete's bodyweight, sex and experience. The resulting unitless ratios can be
/// combined without rewarding someone merely for logging more exercises or more sets.
enum StrengthBalance {
    /// Twelve weeks is long enough to survive a deload or short exercise rotation while still
    /// dropping stale evidence after a programme has materially changed.
    static let evidenceWindowDays = 84

    /// A compound lift is useful evidence for a supporting muscle, but far less direct than it is
    /// for the primary mover. This changes confidence/aggregation weight, never the score itself.
    static let secondaryMuscleShare = 0.25

    /// Gaps below this are described as normal variation rather than a training opportunity.
    static let actionableGap = 0.15

    enum Pattern: String, CaseIterable, Hashable, Sendable {
        case kneeDominant, hipDominant
        case horizontalPush, horizontalPull
        case verticalPush, verticalPull

        init?(_ movement: MovementPattern) {
            switch movement {
            case .squat, .lunge: self = .kneeDominant
            case .hinge: self = .hipDominant
            case .horizontalPush: self = .horizontalPush
            case .horizontalPull: self = .horizontalPull
            case .verticalPush: self = .verticalPush
            case .verticalPull: self = .verticalPull
            // Carries and isolations do not have a defensible opposing 1RM comparison. Timed carries
            // also produce no e1RM, so neither belongs in the balance model.
            case .carry, .isolation: return nil
            }
        }

        var display: String {
            switch self {
            case .kneeDominant: return "Knee dominant"
            case .hipDominant: return "Hip dominant"
            case .horizontalPush: return "Horizontal push"
            case .horizontalPull: return "Horizontal pull"
            case .verticalPush: return "Vertical push"
            case .verticalPull: return "Vertical pull"
            }
        }
    }

    enum Confidence: Int, Comparable, Sendable {
        case low, medium, high

        static func < (lhs: Self, rhs: Self) -> Bool { lhs.rawValue < rhs.rawValue }

        var display: String {
            switch self {
            case .low: return "Early signal"
            case .medium: return "Medium confidence"
            case .high: return "High confidence"
            }
        }

        var downgraded: Self {
            switch self {
            case .high: return .medium
            case .medium, .low: return .low
            }
        }
    }

    struct Profile: Sendable {
        let sex: BiologicalSex
        let experience: Experience
        /// Stored in the same unit as the observations. It is only a fallback for old logs that did
        /// not snapshot bodyweight; ratios are unitless, so kg and lb both work when kept consistent.
        let fallbackBodyweight: Double
    }

    /// Pure value snapshot made by the Progress view; keeps SwiftData models out of the engine and
    /// makes the calculation deterministic and straightforward to test.
    struct Observation: Sendable {
        let exerciseID: String
        let exerciseName: String
        let sessionDate: Date
        let e1RM: Double
        let bodyweight: Double
        let primaryMuscle: Muscle
        let secondaryMuscles: [Muscle]
    }

    struct ExerciseEvidence: Sendable, Identifiable {
        var id: String { exerciseID }
        let exerciseID: String
        let exerciseName: String
        let pattern: Pattern
        /// 1.0 means exactly at the exercise-specific standard for the athlete's selected level.
        let ratio: Double
        let sessionCount: Int
        let latestDate: Date
        let weight: Double
        let confidence: Confidence
        let primaryMuscle: Muscle
        let secondaryMuscles: [Muscle]
    }

    struct Score: Sendable {
        let ratio: Double
        let confidence: Confidence
        let evidence: [ExerciseEvidence]

        /// Human scale used by the UI: 100 is the selected experience-level standard.
        var points: Int { Int((ratio * 100).rounded()) }
    }

    struct MuscleScore: Sendable {
        let ratio: Double
        let confidence: Confidence
        let evidenceNames: [String]
        var points: Int { Int((ratio * 100).rounded()) }
    }

    struct PairAssessment: Sendable, Identifiable {
        let id: String
        let title: String
        let leftPattern: Pattern
        let rightPattern: Pattern
        let left: Score?
        let right: Score?

        var confidence: Confidence? {
            guard let left, let right else { return nil }
            return min(left.confidence, right.confidence)
        }

        /// Symmetric proportional difference: 120 vs 100 and 100 vs 120 both report 20%.
        var gap: Double? {
            guard let left, let right, left.ratio > 0, right.ratio > 0 else { return nil }
            return max(left.ratio, right.ratio) / min(left.ratio, right.ratio) - 1
        }

        var strongerPattern: Pattern? {
            guard let left, let right else { return nil }
            if abs(left.ratio - right.ratio) < 0.0001 { return nil }
            return left.ratio > right.ratio ? leftPattern : rightPattern
        }

        var weakerPattern: Pattern? {
            guard let strongerPattern else { return nil }
            return strongerPattern == leftPattern ? rightPattern : leftPattern
        }

        var isActionable: Bool {
            guard let gap, gap >= StrengthBalance.actionableGap,
                  let confidence else { return false }
            return confidence >= .medium
        }
    }

    struct Assessment: Sendable {
        let patternScores: [Pattern: Score]
        let muscleScores: [Muscle: MuscleScore]
        let pairs: [PairAssessment]
        /// Recent loaded observations whose exercise could not be resolved to a comparable catalog
        /// movement. Exposed so the UI can be transparent rather than silently pretending coverage.
        let ignoredExerciseNames: [String]

        var hasData: Bool { !patternScores.isEmpty }
    }

    static func assess(observations: [Observation], definitions: [ExerciseDef], profile: Profile,
                       now: Date = Date()) -> Assessment {
        let definitionsByID = Dictionary(definitions.map { ($0.id, $0) },
                                         uniquingKeysWith: { first, _ in first })
        let cutoff = Calendar.current.date(byAdding: .day, value: -evidenceWindowDays, to: now) ?? now
        let recent = observations.filter {
            $0.e1RM > 0 && $0.sessionDate >= cutoff && $0.sessionDate <= now.addingTimeInterval(86_400)
        }
        let grouped = Dictionary(grouping: recent, by: \Observation.exerciseID)

        var exerciseEvidence: [ExerciseEvidence] = []
        var ignored: [String] = []

        for (exerciseID, records) in grouped {
            guard let definition = definitionsByID[exerciseID],
                  definition.metric == .reps,
                  let pattern = Pattern(definition.pattern) else {
                if let name = records.first?.exerciseName, !name.isEmpty { ignored.append(name) }
                continue
            }

            let normalized: [(record: Observation, ratio: Double)] = records.compactMap { record in
                let bodyweight = record.bodyweight > 0 ? record.bodyweight : profile.fallbackBodyweight
                guard bodyweight > 0 else { return nil }
                let standard = StrengthStandards.oneRMMultiple(
                    StrengthStandards.lift(for: definition), sex: profile.sex,
                    experience: profile.experience
                )
                let expected = bodyweight * standard * StrengthStandards.variantScale(for: definition)
                guard expected > 0 else { return nil }
                let ratio = record.e1RM / expected
                // Extreme values almost always indicate old/malformed load metadata. Do not let one
                // corrupt row paint the entire athlete as exceptionally weak or strong.
                guard ratio >= 0.20, ratio <= 3.0 else { return nil }
                return (record, ratio)
            }
            guard let best = normalized.max(by: { $0.ratio < $1.ratio }) else { continue }

            let latest = records.map(\.sessionDate).max() ?? best.record.sessionDate
            let sessionCount = Set(records.map(\.sessionDate)).count
            let ageDays = max(0, now.timeIntervalSince(latest) / 86_400)
            let recencyWeight = ageDays <= 28 ? 1.0 : (ageDays <= 56 ? 0.85 : 0.70)
            let repeatWeight = min(1.0, 0.45 + 0.20 * Double(sessionCount))
            let confidence: Confidence
            if sessionCount >= 3, ageDays <= 42 {
                confidence = .high
            } else if sessionCount >= 2, ageDays <= 70 {
                confidence = .medium
            } else {
                confidence = .low
            }

            exerciseEvidence.append(ExerciseEvidence(
                exerciseID: exerciseID,
                exerciseName: best.record.exerciseName.isEmpty ? definition.name : best.record.exerciseName,
                pattern: pattern,
                ratio: best.ratio,
                sessionCount: sessionCount,
                latestDate: latest,
                weight: recencyWeight * repeatWeight,
                confidence: confidence,
                primaryMuscle: best.record.primaryMuscle,
                secondaryMuscles: best.record.secondaryMuscles
            ))
        }

        let byPattern = Dictionary(grouping: exerciseEvidence, by: \ExerciseEvidence.pattern)
        var patternScores: [Pattern: Score] = [:]
        for (pattern, evidence) in byPattern {
            patternScores[pattern] = Score(
                ratio: weightedMedian(evidence.map { ($0.ratio, $0.weight) }),
                confidence: evidence.map(\.confidence).max() ?? .low,
                evidence: evidence.sorted { $0.weight != $1.weight
                    ? $0.weight > $1.weight : $0.exerciseName < $1.exerciseName }
            )
        }

        var muscleEvidence: [Muscle: [(ratio: Double, weight: Double, confidence: Confidence,
                                       name: String)]] = [:]
        for evidence in exerciseEvidence {
            muscleEvidence[evidence.primaryMuscle, default: []].append(
                (evidence.ratio, evidence.weight, evidence.confidence, evidence.exerciseName)
            )
            var credited: Set<Muscle> = [evidence.primaryMuscle]
            for muscle in evidence.secondaryMuscles where credited.insert(muscle).inserted {
                muscleEvidence[muscle, default: []].append(
                    (evidence.ratio, evidence.weight * secondaryMuscleShare,
                     evidence.confidence.downgraded, evidence.exerciseName)
                )
            }
        }

        var muscleScores: [Muscle: MuscleScore] = [:]
        for (muscle, values) in muscleEvidence {
            let names = Array(Set(values.map(\.name))).sorted()
            muscleScores[muscle] = MuscleScore(
                ratio: weightedMedian(values.map { ($0.ratio, $0.weight) }),
                confidence: values.map(\.confidence).max() ?? .low,
                evidenceNames: names
            )
        }

        let pairDefinitions: [(String, Pattern, Pattern)] = [
            ("Horizontal upper body", .horizontalPush, .horizontalPull),
            ("Vertical upper body", .verticalPush, .verticalPull),
            ("Lower body", .kneeDominant, .hipDominant),
        ]
        let pairs = pairDefinitions.map { title, left, right in
            PairAssessment(id: "\(left.rawValue)-\(right.rawValue)", title: title,
                           leftPattern: left, rightPattern: right,
                           left: patternScores[left], right: patternScores[right])
        }

        return Assessment(patternScores: patternScores, muscleScores: muscleScores, pairs: pairs,
                          ignoredExerciseNames: Array(Set(ignored)).sorted())
    }

    /// Weighted median in ratio space. Unlike a sum, this cannot rise merely because more exercise
    /// variants were logged. The exact half-way case uses a geometric midpoint, which is natural for
    /// multiplicative ratios and avoids arbitrarily choosing the lower of two equally weighted lifts.
    private static func weightedMedian(_ values: [(value: Double, weight: Double)]) -> Double {
        let sorted = values.filter { $0.value > 0 && $0.weight > 0 }.sorted { $0.value < $1.value }
        guard !sorted.isEmpty else { return 0 }
        let total = sorted.reduce(0) { $0 + $1.weight }
        let midpoint = total / 2
        var running = 0.0
        for (index, item) in sorted.enumerated() {
            running += item.weight
            if abs(running - midpoint) < 0.000_000_1, index + 1 < sorted.count {
                return sqrt(item.value * sorted[index + 1].value)
            }
            if running >= midpoint { return item.value }
        }
        return sorted.last?.value ?? 0
    }
}
