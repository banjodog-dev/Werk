import Foundation
import SwiftData

/// Build-time feature gates.
enum Features {
    /// When off, the in-workout coach still answers questions (the shipped chat), but does NOT propose
    /// or apply live changes (skip/swap/adjust) and the post-session reflection is suppressed — i.e.
    /// the coach never mutates workout data. Flip to `true` once the live-edit loop is device-tested.
    static let coachLiveEdits = true
}

/// Older summaries, design notes and service errors can include a provider credit.
/// Normalise it only for display so saved history and backups stay intact.
enum CoachCopy {
    static func display(_ text: String) -> String {
        text.replacingOccurrences(of: "Claude", with: "AI", options: .caseInsensitive)
    }
}

/// Builds the grounding text that both the programme-summary screen and the in-workout coach feed
/// to Claude: the full designed programme plus the inputs that shaped it. Kept in one place so the
/// assistant and the explainer always describe the athlete identically.
enum CoachContext {
    static func describe(programme: Programme, profile: TrainingProfile?, currentSession: WorkoutSession? = nil) -> String {
        var lines: [String] = []
        if let session = currentSession {
            lines.append(currentSessionLine(session))
            lines.append("")
        }
        lines.append("PROGRAMME: \"\(programme.title)\"")
        lines.append("- Goal: \(programme.goal.display)")
        lines.append("- Split: \(programme.splitType.display), \(programme.daysPerWeek) days/week")
        if programme.isEssentials {
            lines.append("- Essentials: \(programme.totalWeeks) weeks of steady RIR 2, straight sets, four foundational slots and two varied accessories. No scheduled failure ramp or routine recovery surveys.")
        } else {
            lines.append("- Length: \(programme.totalWeeks) weeks, in blocks of \(programme.accumulationWeeks) build weeks + 1 deload")
        }
        if let reset = programme.baselineResetAt {
            lines.append("- Baseline reset on \(reset.formatted(date: .abbreviated, time: .omitted)). Current loads are a fresh starting point. Earlier records must not be used as targets to regain or automatic load increases.")
        }
        lines.append("- Designed by: \(programme.designSource == .ai ? "AI" : programme.designSource == .template ? "built-in template" : "unknown")")

        if let p = profile {
            lines.append("")
            lines.append("ATHLETE INPUTS:")
            lines.append("- Experience: \(p.experience.display)")
            lines.append("- Session length: \(p.sessionMinutes) min")
            lines.append("- Bodyweight: \(Int(p.bodyweight)) \(p.units.display.lowercased()), sex: \(p.sex.display)")
            lines.append("- Equipment: \(p.equipment.map(\.display).sorted().joined(separator: ", "))")
            lines.append("- Injuries/limitations: \(p.injuries.isEmpty ? "none stated" : p.injuries)")
            lines.append("- Likes: \(p.likes.isEmpty ? "none stated" : p.likes)")
            lines.append("- Dislikes/avoid: \(p.dislikes.isEmpty ? "none stated" : p.dislikes)")
        }

        lines.append("")
        lines.append("WEEKLY SESSIONS (loads/reps/RIR are current values; the engine progresses them each week):")
        for day in programme.sortedDays {
            lines.append("\(day.name):")
            for p in day.sortedPrescriptions where !p.oneOff {
                let load = Format.load(p.currentLoad, units: programme.units, mode: p.loadMode)
                let special = p.specialSet == .none ? "" : " · \(p.specialSet.display)"
                // A timed hold's rep fields are SECONDS — present it as a hold so the coach doesn't
                // read a 20–60s plank as 20–60 reps.
                let target = p.metric == .duration
                    ? "\(p.sets) × \(Format.hold(p.repMin))–\(Format.hold(p.repMax)) hold"
                    : "\(p.sets)×\(Format.reps(min: p.repMin, max: p.repMax))\(p.unilateral ? "/side" : "")"
                lines.append("  - \(p.exerciseName) [\(p.role.rawValue)] — \(target) @ \(Format.rir(p.currentRIR)), ~\(load), \(p.restSeconds)s rest\(special)")
            }
        }
        return lines.joined(separator: "\n")
    }

    /// One-line summary of the session the athlete is looking at right now, so the coach answers
    /// "warm-up?", "stretches?", "these exercises" for THIS day rather than the whole programme.
    static func currentSessionLine(_ session: WorkoutSession) -> String {
        let kind = session.isBonus ? "optional bonus workout: RIR 3, no programme progression or catch-up requirement" : session.isTravel ? "travel/maintenance session" : "week \(session.week) session"
        let names = workingExerciseNames(session)
        let list = names.isEmpty ? "(exercises not loaded yet)" : names.joined(separator: ", ")
        return "TODAY'S SESSION (what the athlete is doing now): \(session.dayName) — \(kind). Exercises: \(list)."
    }

    /// Unique non-warmup exercise names in session order.
    static func workingExerciseNames(_ session: WorkoutSession) -> [String] {
        var names: [String] = []
        var seen = Set<Int>()
        for log in session.sortedLogs where !log.isWarmup {
            if seen.insert(log.order).inserted { names.append(log.exerciseName) }
        }
        return names
    }

    /// Live per-set state for the coach's tools: one line per exercise keyed by its SLOT number (==
    /// SetLog.order == prescription.order — the stable handle the tools address), how many working
    /// sets are done, the completed sets' actual reps/RIR (so the coach can reason "you've done 2 of
    /// 3"), and any per-exercise note. Loads are in the athlete's units.
    static func liveState(_ session: WorkoutSession, units: Units, notesByOrder: [Int: String] = [:]) -> String {
        var lines = ["LIVE SESSION STATE (address exercises by their slot number; loads in \(units.display)):"]
        var seen = Set<Int>()
        for order in session.sortedLogs.map(\.order) where seen.insert(order).inserted {
            let working = session.workingSets(forOrder: order)
                .filter { !($0.specialSet == .dropSet && !$0.countsForProgression) }
            guard let first = working.first ?? session.sortedLogs.first(where: { $0.order == order }) else { continue }
            let done = working.filter(\.completed)
            let detail = done.isEmpty ? "" : " (" + done.map {
                // Duration sets log SECONDS held, not reps — render them as a hold time for the coach.
                $0.metric == .duration
                    ? "\(Format.load($0.actualLoad, units: units, mode: $0.loadMode)) \(Format.hold($0.actualReps)) @\(Format.rir($0.rir))"
                    : "\(Format.load($0.actualLoad, units: units, mode: $0.loadMode))×\($0.actualReps) @\(Format.rir($0.rir))"
            }.joined(separator: "; ") + ")"
            // Name the slot by the lift its remaining sets belong to; a mid-session swap keeps the
            // replaced lift's logged sets at the front of the slot.
            let current = working.last ?? first
            let swapped = current.exerciseName != first.exerciseName
                ? " (swapped mid-session from \(first.exerciseName); its logged sets stay on that lift)" : ""
            var line = "  [slot \(order)] \(current.exerciseName)\(swapped) — \(done.count) of \(working.count) working sets done\(detail)"
            if !session.isBonus, working.contains(where: \.excludesProgrammeProgression) {
                line += " · TEMPORARY EQUIPMENT ADJUSTMENT (logged, but does not change the normal programme)"
            }
            let note = notesByOrder[order] ?? session.exerciseNote(forOrder: order)
            if !note.isEmpty { line += " · note: \"\(note)\"" }
            lines.append(line)
        }
        return lines.joined(separator: "\n")
    }

    /// Catalog movements the athlete can do with their equipment (excluding ones already in the
    /// session), so the coach can only pick a valid `toExerciseID` for a swap. Capped for prompt size.
    static func swapMenu(input: TrainingInput, exclude: Set<String>,
                         catalog: ExerciseCatalog = .shared) -> String {
        let options = catalog.available(with: input.equipment)
            .filter { !exclude.contains($0.id) }
            .prefix(60)
        var lines = ["SWAP MENU (pick toExerciseID EXACTLY from this list):"]
        for def in options {
            lines.append("  \(def.id): \(def.name) [\(def.primaryMuscle.rawValue), \(def.pattern)]")
        }
        return lines.joined(separator: "\n")
    }
}

/// Produces the user-facing "how this programme was developed" summary. Prefers a Claude-written
/// narrative (cached on the Programme), falling back to a deterministic description offline.
enum ProgrammeExplainer {
    static func cached(_ programme: Programme) -> String? {
        programme.designRationale.isEmpty ? nil : programme.designRationale
    }

    /// Returns the summary text and whether it's worth caching (AI results are; offline fallbacks
    /// are not, so they regenerate as AI once a connection/key is available). Takes pre-built
    /// strings (not the SwiftData models) so it's safe to await off the main actor.
    static func generate(context: String, fallback: String) async -> (text: String, cacheable: Bool) {
        guard let endpoint = APIKeyProvider.endpoint else {
            return (fallback, false)
        }
        let system = """
        You are the strength coach who designed this athlete's training programme, explaining your \
        thinking to them in plain, encouraging language. Write a short overview (≈180–260 words) of \
        HOW and WHY the programme was put together. Cover: the split and why it suits their goal, \
        days and experience; weekly frequency and exercise ordering; how their equipment, injuries, \
        likes and dislikes shaped the choices where specified; and how it progresses over the weeks. \
        Essentials uses steady RIR 2 and double progression without a scheduled failure ramp or deload. \
        Only describe build blocks and deloads for programmes that use them. Do not claim a template \
        interpreted injury notes unless that is explicitly documented. Be specific — reference real exercises and \
        their inputs. Do NOT invent numbers or facts not present below. Structure it as a few short \
        sections, each introduced by a `##` Markdown heading, with plain prose underneath; no \
        preamble — start straight into the first heading.
        """
        do {
            let text = try await AnthropicClient(endpoint: endpoint)
                .reply(system: system, messages: [ChatTurn(role: "user", content: context)], maxTokens: 1200)
            return (text, true)
        } catch {
            return (fallback, false)
        }
    }

    /// Offline/no-key fallback: a factual description assembled from the programme itself.
    static func deterministic(_ programme: Programme, _ profile: TrainingProfile?) -> String {
        let dayNames = programme.sortedDays.map(\.name).joined(separator: ", ")
        if programme.isEssentials {
            var out = """
            **Full-body training, a little variety**
            Werk Essentials spreads your training across \(programme.daysPerWeek) full-body sessions: \(dayNames). Each session has four foundational slots and two accessories. The foundations stay familiar so progress is easy to follow.

            **Steady effort**
            Train for \(programme.totalWeeks) weeks using straight sets, aiming to finish with about two reps in reserve. There is no scheduled push to failure or routine recovery questionnaire. Take rest days between sessions where possible; if you miss a day, continue with the next workout.

            **Progress at your pace**
            Add reps within the prescribed range, then increase the weight when your logged performance supports it. Three longer sessions or four shorter ones spread a similar amount of weekly work across your schedule.
            """
            if let profile, !profile.injuries.isEmpty {
                out += "\n\nReview the exercise choices against your stated limitations: \(profile.injuries). Swap movements where needed."
            }
            return out
        }
        var out = """
        **The shape of it**
        A \(programme.daysPerWeek)-day \(programme.splitType.display) split built for \(programme.goal.display.lowercased()). Your week: \(dayNames).

        **How it’s structured**
        Each muscle is trained with balanced antagonists and compound-before-isolation ordering. The plan runs \(programme.totalWeeks) weeks in blocks of \(programme.accumulationWeeks) progressively harder “build” weeks followed by a lighter deload, so fatigue resets before it piles up.

        **How it progresses**
        Lifts use double progression — you add reps toward the top of the range, then nudge the load and reset. The engine handles every number each week; you just log what you lift.
        """
        if let p = profile, !p.injuries.isEmpty || !p.dislikes.isEmpty {
            out += "\n\n**Tailored to you**\n"
            if !p.injuries.isEmpty { out += "Exercise selection works around: \(p.injuries). " }
            if !p.dislikes.isEmpty { out += "Avoided where possible: \(p.dislikes)." }
        }
        return out
    }
}

/// A change the coach PROPOSES to the athlete — rendered as a confirm card and only dispatched to a
/// `WorkoutService` mutation when the athlete taps Apply. A Sendable value type: it crosses back from
/// the async client call and is applied on the main actor. Carries both the human-readable card copy
/// (`title`/`detail`/`applyLabel`) and the opaque payload the dispatcher needs.
struct ProposedAction: Identifiable, Equatable, Sendable {
    enum Kind: String, Sendable { case skip, swap, adjust, noteInjury }
    let id = UUID()
    let kind: Kind
    let title: String
    let detail: String
    let applyLabel: String
    // Payload
    let order: Int
    let toExerciseID: String?
    let newSets: Int?
    let newLoad: Double?
    let newReps: Int?
    /// True for a one-session constraint such as hotel equipment. The work is logged, but the
    /// normal programme must not be recalibrated down to the temporary load on completion.
    let temporary: Bool
    let injuryText: String?
    let scope: WorkoutService.SwapScope

    var iconName: String {
        switch kind {
        case .skip: return "forward.end"
        case .swap: return "arrow.left.arrow.right"
        case .adjust: return "slider.horizontal.3"
        case .noteInjury: return "cross.case"
        }
    }
}

// Decoded tool inputs. File-private so both WorkoutCoach and PostSessionReflector can reuse them.
private struct SkipArgs: Decodable { let order: Int; let exerciseName: String; let reason: String }
private struct SwapArgs: Decodable { let order: Int; let exerciseName: String; let toExerciseID: String; let reason: String }
private struct AdjustArgs: Decodable {
    let order: Int
    let exerciseName: String
    let sets: Int?
    let load: Double?
    let reps: Int?
    let temporary: Bool?
    let reason: String
}
private struct InjuryArgs: Decodable { let text: String; let reason: String }

/// The coach's tool definitions. Exercises are addressed by `order` (the slot number, validated
/// against the live session) plus `exerciseName` (a self-confirming label).
enum CoachTools {
    static func live() -> [ToolSpec] { [skip, swap, liveAdjust, noteInjury] }
    static func reflect() -> [ToolSpec] { [swap, programmeAdjust, noteInjury] }   // no skip — the session is over

    private static var skip: ToolSpec {
        ToolSpec(name: "skip_exercise",
                 description: "Propose dropping the remaining sets of one exercise from today's session (e.g. the athlete has pain or is short on time).",
                 inputSchema: obj(["order": int("Slot number from LIVE SESSION STATE."),
                                   "exerciseName": str("The exercise being skipped."),
                                   "reason": str("Short reason for the athlete, e.g. 'elbow pain'.")],
                                  required: ["order", "exerciseName", "reason"]))
    }
    private static var swap: ToolSpec {
        ToolSpec(name: "swap_exercise",
                 description: "Propose replacing one exercise with a different movement.",
                 inputSchema: obj(["order": int("Slot number from LIVE SESSION STATE."),
                                   "exerciseName": str("The movement being replaced."),
                                   "toExerciseID": str("EXACT id from the SWAP MENU."),
                                   "reason": str("Short reason for the athlete.")],
                                  required: ["order", "exerciseName", "toExerciseID", "reason"]))
    }
    private static var liveAdjust: ToolSpec {
        ToolSpec(name: "adjust_exercise",
                 description: "Propose changing the working sets, load and/or rep target on the remaining sets of one exercise. Call once per affected exercise. Provide at least one of sets, load or reps.",
                 inputSchema: obj(["order": int("Slot number from LIVE SESSION STATE."),
                                   "exerciseName": str("The exercise being adjusted."),
                                   "sets": int("New TOTAL working-set count. Omit to leave unchanged."),
                                   "load": num("New displayed load (athlete's units) for the remaining sets. Omit to leave unchanged."),
                                   "reps": int("New target reps on each remaining set. Omit to leave unchanged."),
                                   "temporary": bool("True when adapting only to a temporary constraint such as a hotel gym's load cap; false for a genuine strength recalibration."),
                                   "reason": str("Short reason for the athlete.")],
                                  required: ["order", "exerciseName", "temporary", "reason"]))
    }
    private static var programmeAdjust: ToolSpec {
        ToolSpec(name: "adjust_exercise",
                 description: "Propose changing the standing number of working sets and/or starting load for one exercise in future weeks. Provide at least one of sets or load.",
                 inputSchema: obj(["order": int("Slot number from the completed session state."),
                                   "exerciseName": str("The exercise being adjusted."),
                                   "sets": int("New standing working-set count. Omit to leave unchanged."),
                                   "load": num("New displayed starting load in the athlete's units. Omit to leave unchanged."),
                                   "reason": str("Short reason for the athlete.")],
                                  required: ["order", "exerciseName", "reason"]))
    }
    private static var noteInjury: ToolSpec {
        ToolSpec(name: "note_injury",
                 description: "Record a limitation on the athlete's profile so future programme design steers around it.",
                 inputSchema: obj(["text": str("Concise limitation, e.g. 'left elbow — tennis elbow; avoid heavy direct biceps'."),
                                   "reason": str("Short reason for the athlete.")],
                                  required: ["text", "reason"]))
    }

    private static func obj(_ props: [String: Any], required: [String]) -> [String: Any] {
        ["type": "object", "properties": props, "required": required]
    }
    private static func str(_ d: String) -> [String: Any] { ["type": "string", "description": d] }
    private static func int(_ d: String) -> [String: Any] { ["type": "integer", "description": d] }
    private static func num(_ d: String) -> [String: Any] { ["type": "number", "description": d] }
    private static func bool(_ d: String) -> [String: Any] { ["type": "boolean", "description": d] }
}

/// Applies a confirmed `ProposedAction` on the main actor and returns a short receipt line for the
/// chat/summary transcript. Split by scope: live changes mutate today's session; programme changes
/// (from the post-session reflection) edit the template for future weeks.
enum CoachActionDispatch {
    @MainActor
    static func applyLive(_ a: ProposedAction, session: WorkoutSession, programme: Programme,
                          profile: TrainingProfile?, input: TrainingInput, context: ModelContext) -> String {
        let name = liveName(a.order, session) ?? "that exercise"
        switch a.kind {
        case .skip:
            WorkoutService.removeExercise(order: a.order, from: session, context: context)
            return "Done — dropped the remaining sets of \(name) from today."
        case .swap:
            guard let toID = a.toExerciseID, let def = ExerciseCatalog.shared.exercise(id: toID),
                  let p = WorkoutService.prescription(forOrder: a.order, dayIndex: session.dayIndex, in: programme) else {
                return "Couldn't find that exercise to swap in."
            }
            WorkoutService.swap(prescription: p, to: def, scope: .thisSession,
                                input: input, session: session, programme: programme, context: context)
            return "Done — swapped in \(def.name) for today."
        case .adjust:
            var parts: [String] = []
            if let sets = a.newSets {
                let actual = WorkoutService.setSetCount(order: a.order, to: sets, in: session, programme: programme, context: context)
                parts.append("\(actual) working sets")
            }
            if let load = a.newLoad {
                WorkoutService.adjustLoad(order: a.order, to: load, in: session, programme: programme, context: context)
                parts.append("\(Format.load(load, units: programme.units)) on the remaining sets")
            }
            if let reps = a.newReps {
                let actual = WorkoutService.adjustReps(order: a.order, to: reps, in: session, context: context)
                parts.append("\(actual) reps")
            }
            if a.temporary {
                WorkoutService.excludeFromProgrammeProgression(order: a.order, in: session, context: context)
            }
            guard !parts.isEmpty else { return "Nothing to change." }
            let suffix = a.temporary ? " This is for today only; your normal programme target stays unchanged." : ""
            return "Done — \(name) now \(parts.joined(separator: " and ")).\(suffix)"
        case .noteInjury:
            WorkoutService.noteInjury(a.injuryText ?? "", profile: profile, context: context)
            return "Noted — added it to your profile so future sessions steer around it."
        }
    }

    /// Apply a coach action to the TEMPLATE, after a session has been completed.
    ///
    /// `nextIsDeload` must be supplied by the caller: this runs post-completion, so the
    /// prescription's `sets` already holds the count `complete()` staged for the upcoming week, and
    /// there is no session in scope here to re-derive that week from.
    @MainActor
    static func applyProgramme(_ a: ProposedAction, dayIndex: Int, programme: Programme,
                               profile: TrainingProfile?, input: TrainingInput,
                               nextIsDeload: Bool, context: ModelContext) -> String {
        switch a.kind {
        case .noteInjury:
            WorkoutService.noteInjury(a.injuryText ?? "", profile: profile, context: context)
            return "Noted — added it to your profile."
        case .swap:
            guard let toID = a.toExerciseID, let def = ExerciseCatalog.shared.exercise(id: toID),
                  let p = WorkoutService.prescription(forOrder: a.order, dayIndex: dayIndex, in: programme) else {
                return "Couldn't find that exercise to swap in."
            }
            // session: nil ⇒ rewrites the template only; the completed session's rows are left intact.
            WorkoutService.swap(prescription: p, to: def, scope: .futureWeeks,
                                input: input, session: nil, programme: programme, context: context)
            return "Done — \(def.name) will replace it from next week."
        case .adjust:
            guard let p = WorkoutService.prescription(forOrder: a.order, dayIndex: dayIndex, in: programme) else {
                return "Couldn't find that exercise."
            }
            var parts: [String] = []
            if let sets = a.newSets {
                // `baseSets` is the template's full-volume count — the engine reads it
                // (`prescribedSets:`) and a deload restores from it, so it always takes the change.
                p.baseSets = sets
                // `sets` is what the NEXT session is built from, and this runs AFTER `complete()`
                // has already staged that value — which on the last accumulation week is the
                // deliberately HALVED deload count. Overwriting it would delete the recovery week
                // for this lift. Leave the engine's decision alone; `baseSets` carries the change
                // from the week after, and the deload rescales off the new base next cycle.
                if !nextIsDeload { p.sets = sets }
                parts.append("\(sets) sets")
            }
            if let load = a.newLoad {
                p.currentLoad = Estimators.round(load, to: p.loadIncrement)
                p.blockStartLoad = p.currentLoad
                parts.append("\(Format.load(p.currentLoad, units: programme.units)) to start")
            }
            // Rep ranges are a programme-design decision rather than a post-session scalar edit.
            // Live rep targets are supported, but the reflection tool should not silently rewrite
            // the standing range.
            try? context.save()
            return parts.isEmpty ? "Nothing to change." : "Done — updated to \(parts.joined(separator: " and ")) going forward."
        case .skip:
            return "Skipping only applies during a session."
        }
    }

    /// The lift a slot's remaining sets belong to (a mid-session swap leaves the replaced lift's
    /// logged sets ahead of them).
    @MainActor
    private static func liveName(_ order: Int, _ session: WorkoutSession) -> String? {
        session.sortedLogs.last { $0.order == order && !$0.isWarmup }?.exerciseName
            ?? session.sortedLogs.first { $0.order == order }?.exerciseName
    }
}

/// In-workout chat assistant. Holds the conversation for the current session (in memory only) and
/// is seeded with full knowledge of the programme and the athlete's inputs.
@MainActor
final class WorkoutCoach: ObservableObject {
    struct Message: Identifiable, Equatable {
        let id = UUID()
        let role: String          // "user" | "assistant"
        let text: String
        var actions: [ProposedAction] = []   // change proposals attached to an assistant turn
    }

    /// Resolution state of a proposed action, keyed by `action.id` (absent ⇒ pending).
    enum ActionState: Equatable, Sendable { case pending, applied(String), dismissed }

    @Published private(set) var messages: [Message] = []
    @Published private(set) var thinking = false
    @Published private(set) var actionStates: [UUID: ActionState] = [:]

    /// Example prompts shown before the first message — tailored to today's actual exercises.
    let starters: [String]

    private let system: String
    private let allowsLiveEdits: Bool
    private let programme: Programme
    private let profile: TrainingProfile?
    private let session: WorkoutSession?
    private let input: TrainingInput
    private let catalog: ExerciseCatalog
    /// Injected by the view so the SwiftData mutation runs on @MainActor with the live environment.
    private let applyHandler: @MainActor (ProposedAction) -> String

    init(programme: Programme, profile: TrainingProfile?, session: WorkoutSession?,
         input: TrainingInput, catalog: ExerciseCatalog = .shared,
         apply: @escaping @MainActor (ProposedAction) -> String) {
        self.programme = programme
        self.profile = profile
        self.session = session
        self.input = input
        self.catalog = catalog
        self.applyHandler = apply
        self.starters = Self.starters(for: session, programme: programme)
        // Rebuild uses its own readiness and substitution controls.
        let allowsLiveEdits = session != nil && !programme.isRebuild && Features.coachLiveEdits
        self.allowsLiveEdits = allowsLiveEdits
        var sys = """
        You are the athlete's personal strength & hypertrophy coach in Werk. \
        Answer their questions clearly and concisely (a few sentences unless they ask for more). You \
        have full knowledge of their programme and the inputs behind it, shown below — use it to give \
        personalised answers (e.g. why an exercise was chosen, how to perform a movement, sensible \
        swaps or stretches). If asked about something medical or an injury, give general guidance and \
        suggest seeing a professional. Be encouraging and practical.

        \(CoachContext.describe(programme: programme, profile: profile, currentSession: session))
        """
        if let session {
            sys += "\n\nTreat today, this workout, these exercises, warm-ups and cool-downs as referring to TODAY'S SESSION. Answer for its actual exercises unless asked about a different day."
            sys += "\n\n" + CoachContext.liveState(session, units: programme.units)
        } else {
            sys += "\n\nAnswer about the programme as a whole. No workout is selected. Ask which day the athlete means if needed."
        }
        if allowsLiveEdits, let session {
            let exclude = Set(session.sortedLogs.map(\.exerciseID))
            sys += "\n\n" + CoachContext.swapMenu(input: input, exclude: exclude, catalog: catalog)
            sys += "\n\n" + Self.toolGuidance
        } else {
            sys += "\n\nThis chat is read-only. Never claim to have changed the programme or workout."
        }
        self.system = sys
    }

    private static let toolGuidance = """
    MAKING CHANGES: When the athlete asks to skip, swap, lighten/increase the load, or change the \
    number of sets or target reps of an exercise — or reports pain that clearly warrants one of those — PROPOSE the \
    change by calling the matching tool (skip_exercise, swap_exercise, adjust_exercise, note_injury). \
    Address exercises by their slot number from LIVE SESSION STATE; pick swap targets ONLY by an exact \
    id from the SWAP MENU. You may also reply in text in the same turn. NEVER claim a change is done — \
    every proposal is shown to the athlete to confirm first. If they're just asking a question, answer \
    in text with no tool.

    If one request affects MULTIPLE exercises, call the matching tool once for EVERY affected slot in \
    the same response; do not acknowledge a bulk request after proposing only one change. For a temporary \
    equipment limit (for example hotel dumbbells maxing out below the planned load), adapt load plus reps \
    and/or sets to keep useful effort, and set temporary=true so the normal programme is preserved. \

    LOAD IS ONE NUMBER PER EXERCISE. adjust_exercise sets an absolute new working weight; that number \
    is the whole resistance the app tracks (for a machine it's the full stack reading, for a barbell \
    the bar+plates, and for a two-dumbbell movement it is the PER-HAND number shown in each row). \
    You CANNOT change how a weight is counted: there is no "count only the plates", \
    no machine base/sled-weight subtraction, no per-exercise offset. If the athlete asks for that \
    (e.g. "only count the plates on the leg press", "ignore the machine's base weight"), do NOT put a \
    plates-only number into the load — that would understate the lift and corrupt their progression \
    and PRs. Instead say plainly that you can't re-label how the weight is counted, and offer what you \
    CAN do: set a specific lower working weight, or note the machine's setup for their reference.

    NEVER answer a change request with a bare acknowledgement like "ok" or "done" while doing nothing. \
    If a request doesn't map to a tool, say so and offer the nearest thing you can actually do.
    """

    /// Build example questions from today's session so they reference real exercises on screen.
    private static func starters(for session: WorkoutSession?, programme: Programme) -> [String] {
        guard let session else {
            return ["How is my week structured?",
                    "How do my loads progress?",
                    "Why these exercises for me?"]
        }
        let names = CoachContext.workingExerciseNames(session)
        var out: [String] = []
        if let first = names.first { out.append("How do I do a \(first)?") }
        out.append("Warm-up for \(session.dayName)?")
        if names.count >= 2 { out.append("Why \(names[0]) and \(names[1]) together?") }
        out.append("Cool-down stretches after this session?")
        return Array(out.prefix(3))
    }

    func send(_ text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !thinking else { return }
        messages.append(Message(role: "user", text: trimmed))
        guard let endpoint = APIKeyProvider.endpoint else {
            messages.append(Message(role: "assistant", text: "The AI coach needs a connection (or an API key in Settings) to answer. Try again when you're back online."))
            return
        }
        thinking = true
        // Transcript stays PURE text turns — tool_use blocks aren't echoed back, so there's no
        // tool_result obligation; the post-apply receipt keeps continuity.
        let history = messages.map { ChatTurn(role: $0.role, content: $0.text) }
        Task {
            var client = AnthropicClient(endpoint: endpoint)
            client.model = "claude-sonnet-5"   // fast/cheap for the interactive loop; design stays Opus
            do {
                if allowsLiveEdits {
                    let (reply, calls) = try await client.converse(
                        system: system, messages: history, tools: CoachTools.live(), maxTokens: 700)
                    receive(text: reply, calls: calls)
                } else {
                    // Chat-only (shipped behaviour): the coach answers but proposes no live changes.
                    let reply = try await client.reply(system: system, messages: history, maxTokens: 700)
                    messages.append(Message(role: "assistant", text: reply))
                }
            } catch {
                messages.append(Message(role: "assistant", text: "Sorry — I couldn't reach the coach just now. (\(error.localizedDescription))"))
            }
            thinking = false
        }
    }

    /// Fold a `converse` reply into the transcript. A bulk request can legitimately produce one tool
    /// call per affected exercise, so retain every valid proposal rather than silently dropping all
    /// but the first. Never fall back to a misleading bare "Okay" when every call was invalid.
    func receive(text: String, calls: [ToolCall]) {
        let actions = calls.compactMap { self.proposedAction(from: $0) }
        let body: String
        if !text.isEmpty {
            body = text
        } else if actions.count == 1 {
            body = actions[0].detail
        } else if actions.count > 1 {
            body = "I’ve prepared \(actions.count) adjustments for today. Review each one below."
        } else {
            body = "I couldn’t turn that into a safe workout change. Please name the exercise and the limit you need me to work around."
        }
        messages.append(Message(role: "assistant", text: body, actions: actions))
        for action in actions { actionStates[action.id] = .pending }
    }

    /// Apply a confirmed proposal via the injected handler; idempotent against double-taps.
    func apply(_ action: ProposedAction) {
        guard actionStates[action.id] == nil || actionStates[action.id] == .pending else { return }
        let receipt = applyHandler(action)
        actionStates[action.id] = .applied(receipt)
        messages.append(Message(role: "assistant", text: receipt))
    }

    func dismiss(_ action: ProposedAction) { actionStates[action.id] = .dismissed }

    private func liveName(_ order: Int) -> String? {
        session?.sortedLogs.last { $0.order == order && !$0.isWarmup }?.exerciseName
            ?? session?.sortedLogs.first { $0.order == order }?.exerciseName
    }

    /// Validate a decoded tool call against the live session and build a display-ready proposal.
    /// Returns nil (silently ignored) when the slot/target is unresolvable or the adjust is empty.
    private func proposedAction(from call: ToolCall) -> ProposedAction? {
        switch call.name {
        case "skip_exercise":
            guard let a = try? call.decoded(SkipArgs.self), let name = liveName(a.order) else { return nil }
            return ProposedAction(kind: .skip, title: "Skip \(name)",
                                  detail: "Drops the remaining sets of \(name) from today’s session. \(a.reason)",
                                  applyLabel: "Skip it", order: a.order, toExerciseID: nil,
                                  newSets: nil, newLoad: nil, newReps: nil, temporary: false,
                                  injuryText: nil, scope: .thisSession)
        case "swap_exercise":
            guard let a = try? call.decoded(SwapArgs.self), let name = liveName(a.order),
                  let def = catalog.exercise(id: a.toExerciseID) else { return nil }
            return ProposedAction(kind: .swap, title: "Swap \(name)",
                                  detail: "Replaces \(name) with \(def.name) for today. \(a.reason)",
                                  applyLabel: "Swap", order: a.order, toExerciseID: def.id,
                                  newSets: nil, newLoad: nil, newReps: nil, temporary: false,
                                  injuryText: nil, scope: .thisSession)
        case "adjust_exercise":
            guard let a = try? call.decoded(AdjustArgs.self), let name = liveName(a.order),
                  a.sets != nil || a.load != nil || a.reps != nil else { return nil }
            var bits: [String] = []
            if let s = a.sets { bits.append("\(s) working sets") }
            if let l = a.load { bits.append("\(Format.load(l, units: programme.units)) on the remaining sets") }
            if let r = a.reps { bits.append("\(r) reps") }
            if a.temporary == true { bits.append("today only") }
            return ProposedAction(kind: .adjust, title: "Adjust \(name)",
                                  detail: "\(name): \(bits.joined(separator: ", ")). \(a.reason)",
                                  applyLabel: "Apply", order: a.order, toExerciseID: nil,
                                  newSets: a.sets, newLoad: a.load, newReps: a.reps,
                                  temporary: a.temporary ?? false, injuryText: nil, scope: .thisSession)
        case "note_injury":
            guard let a = try? call.decoded(InjuryArgs.self) else { return nil }
            return ProposedAction(kind: .noteInjury, title: "Note in your profile",
                                  detail: "Records: “\(a.text)”. \(a.reason)",
                                  applyLabel: "Save", order: -1, toExerciseID: nil,
                                  newSets: nil, newLoad: nil, newReps: nil, temporary: false,
                                  injuryText: a.text, scope: .thisSession)
        default:
            return nil
        }
    }
}

/// Renders a finished session's `SessionSummary` two ways: a compact grounding block the AI reads to
/// assess real progress, and a deterministic prose bookend used verbatim when the AI is unavailable.
enum SessionBookend {
    /// Structured "what actually happened" block for the AI grounding.
    static func grounding(_ s: WorkoutService.SessionSummary, display: Units) -> String {
        var lines = ["SESSION RESULT (what actually happened — assess progress from THIS):"]
        lines.append("- Completed \(s.setsCompleted) of \(s.totalSets) working sets in \(Format.duration(s.durationSeconds)).")
        let vol = UnitConvert(stored: s.units, display: display).toDisplay(s.totalVolume)
        lines.append("- Total volume: \(Int(vol)) \(display.display.lowercased()).")
        if s.prCount > 0 { lines.append("- Personal records this session: \(s.prCount).") }
        if s.loadMilestoneCount > 0 {
            lines.append("- Hardest-load milestones this session: \(s.loadMilestoneCount) (not necessarily strength PRs).")
        }
        if !s.lifts.isEmpty {
            lines.append("Per lift (best set this session -> target next time):")
            for l in s.lifts {
                let best = metricText(l.bestLoad, l.bestReps, lift: l, display: display, stored: s.units)
                let next = metricText(l.nextLoad, l.nextRepTarget, lift: l, display: display, stored: s.units)
                let tags = [l.progressed ? "up" : nil, l.isPR ? "PR" : nil,
                            l.isLoadMilestone ? "load milestone" : nil]
                    .compactMap { $0 }.joined(separator: ", ")
                lines.append("  - \(l.name): \(best) -> \(next)\(tags.isEmpty ? "" : " (\(tags))")")
            }
        }
        return lines.joined(separator: "\n")
    }

    /// Deterministic prose bookend (1–2 sentences) shown when no AI review is available.
    static func deterministic(_ s: WorkoutService.SessionSummary, display: Units) -> String {
        let vol = UnitConvert(stored: s.units, display: display).toDisplay(s.totalVolume)
        let volStr = vol >= 1000 ? String(format: "%.1fk", vol / 1000) : String(format: "%.0f", vol)
        let first = "You completed \(s.setsCompleted) of \(s.totalSets) sets in \(Format.duration(s.durationSeconds)) — \(volStr) \(display.display.lowercased()) of total volume."
        let second: String
        if s.prCount > 0 {
            second = "That's \(s.prCount) personal record\(s.prCount == 1 ? "" : "s") today — strong work."
        } else if s.loadMilestoneCount > 0 {
            second = "You used a new hardest load on \(s.loadMilestoneCount) set\(s.loadMilestoneCount == 1 ? "" : "s") — logged as a load milestone, not a strength PR."
        } else {
            let up = s.lifts.filter(\.progressed).map(\.name)
            if up.isEmpty {
                second = "Loads hold steady next time — keep stacking clean sets."
            } else if up.count <= 3 {
                second = "\(joinNames(up)) \(up.count == 1 ? "is" : "are") set to go up next time."
            } else {
                second = "\(up.count) lifts are set to go up next time — momentum's building."
            }
        }
        return "\(first) \(second)"
    }

    private static func joinNames(_ names: [String]) -> String {
        switch names.count {
        case 0:  return ""
        case 1:  return names[0]
        case 2:  return "\(names[0]) and \(names[1])"
        default: return names.dropLast().joined(separator: ", ") + ", and " + names[names.count - 1]
        }
    }

    private static func metricText(_ load: Double, _ value: Int, lift l: WorkoutService.SessionSummary.Lift,
                                   display: Units, stored: Units) -> String {
        let loadStr = Format.load(load, units: stored, display: display, mode: l.loadMode)
        if l.metric == .duration {
            return load > 0 && l.loadMode != .bodyweight ? "\(loadStr) · \(Format.hold(value))" : Format.hold(value)
        }
        return "\(loadStr) × \(value)"
    }
}

/// One punchy pre-workout hype line for the Today preview, grounded in today's plan. A cheap
/// Sonnet call; returns nil when there's no API key / offline (the preview's rules-based lines stand
/// on their own). Cached per session by the caller so it fires once per pre-start preview.
enum SessionPreviewCoach {
    static func onDeck(grounding: String) async -> String? {
        guard let endpoint = APIKeyProvider.endpoint else { return nil }
        let system = """
        You are the athlete's strength coach hyping them up RIGHT BEFORE a workout. Given today's plan \
        below, write ONE short, punchy, specific sentence (max ~20 words) about what's exciting today — \
        name a concrete lift / target / PR when there is one. Second person ("you"). No emoji, no \
        preamble, no surrounding quotes — just the sentence.

        \(grounding)
        """
        do {
            let client = AnthropicClient(endpoint: endpoint, model: "claude-sonnet-5")
            let text = try await client.reply(
                system: system,
                messages: [ChatTurn(role: "user", content: "What's on deck today?")],
                maxTokens: 80)
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : trimmed
        } catch {
            return nil
        }
    }
}

/// Post-session review ("bookend"): on completing ANY workout, assess overall progress + quality and,
/// only when a note or the data clearly warrants it, propose PROGRAMME/injury changes (never touching
/// the finished session). Shares the tool core with the live coach; every proposal is confirm-gated.
@MainActor
final class PostSessionReflector: ObservableObject {
    @Published private(set) var thinking = false
    @Published private(set) var reflectionText: String?
    @Published private(set) var proposals: [ProposedAction] = []
    @Published private(set) var actionStates: [UUID: WorkoutCoach.ActionState] = [:]

    private let grounding: String
    private let swapMenu: String
    private let namesByOrder: [Int: String]
    private let units: Units
    /// Rendered progress block (loads/reps moved, PRs, completion) so the review can assess real progress.
    private let sessionResult: String
    /// Deterministic bookend rendered from the summary — persisted up front and used verbatim when the
    /// AI is unavailable or errors, so a review always lands (offline included).
    private let deterministicBookend: String
    private let applyHandler: @MainActor (ProposedAction) -> String
    private let onReflection: (@MainActor (String) -> Void)?
    private var didRun = false

    init(grounding: String, swapMenu: String, namesByOrder: [Int: String], units: Units,
         sessionResult: String = "", deterministicBookend: String = "",
         apply: @escaping @MainActor (ProposedAction) -> String,
         onReflection: (@MainActor (String) -> Void)? = nil) {
        self.grounding = grounding
        self.swapMenu = swapMenu
        self.namesByOrder = namesByOrder
        self.units = units
        self.sessionResult = sessionResult
        self.deterministicBookend = deterministicBookend
        self.applyHandler = apply
        self.onReflection = onReflection
    }

    func reflect() async {
        guard !didRun else { return }
        didRun = true
        // Persist the deterministic bookend up front so History always has a review — even if the
        // recap is dismissed before the AI responds (the in-flight Task is then cancelled), or there
        // is no API key at all. A successful AI review overwrites it below.
        if !deterministicBookend.isEmpty { onReflection?(deterministicBookend) }
        guard let endpoint = APIKeyProvider.endpoint else {
            reflectionText = deterministicBookend.isEmpty ? nil : deterministicBookend
            return
        }
        thinking = true
        let system = """
        You are the athlete's strength coach writing a short "bookend" at the END of a workout they \
        just COMPLETED. Below are the programme, the SESSION RESULT (what they actually did vs \
        prescribed, with progression and any PRs), the live per-set state, and any per-exercise notes \
        they left.

        Write a short, specific, encouraging review (2–4 sentences) that assesses OVERALL PROGRESS and \
        comments on the QUALITY of the session — reference what actually moved (loads or reps up, PRs, \
        how much they completed, effort/RIR), not generic praise. If they left notes, weave them in.

        Only PROPOSE a programme change (swap_exercise, adjust_exercise, note_injury) when a note or the \
        data clearly warrants it — a nagging injury, a movement to swap out, or a set count to change \
        for future weeks. MOST sessions need NO proposal; do not invent one. Address exercises by their \
        slot number; swap targets must come from the SWAP MENU by exact id. Do NOT propose skipping — \
        the session is already done.

        Sets labelled as a temporary equipment adjustment were intentionally adapted for that session \
        and excluded from programme progression. Do not criticise their lower load or propose carrying \
        that temporary constraint into future weeks.

        \(grounding)

        \(sessionResult)

        \(swapMenu)
        """
        do {
            let client = AnthropicClient(endpoint: endpoint, model: "claude-sonnet-5")
            let (text, calls) = try await client.converse(
                system: system,
                messages: [ChatTurn(role: "user", content: "Wrap up my session — how did it go, and what stood out?")],
                tools: CoachTools.reflect(), maxTokens: 700)
            // Prefer the AI review; fall back to the deterministic bookend if it came back empty.
            reflectionText = text.isEmpty ? (deterministicBookend.isEmpty ? nil : deterministicBookend) : text
            if !text.isEmpty { onReflection?(text) }   // overwrite the persisted fallback with the richer review
            let actions = calls.compactMap { proposedAction(from: $0) }
            proposals = actions
            for a in actions { actionStates[a.id] = .pending }
        } catch {
            reflectionText = deterministicBookend.isEmpty ? nil : deterministicBookend
        }
        thinking = false
    }

    func apply(_ action: ProposedAction) {
        guard actionStates[action.id] == nil || actionStates[action.id] == .pending else { return }
        let receipt = applyHandler(action)
        actionStates[action.id] = .applied(receipt)
    }

    func dismiss(_ action: ProposedAction) { actionStates[action.id] = .dismissed }

    private func proposedAction(from call: ToolCall) -> ProposedAction? {
        switch call.name {
        case "swap_exercise":
            guard let a = try? call.decoded(SwapArgs.self), let name = namesByOrder[a.order],
                  let def = ExerciseCatalog.shared.exercise(id: a.toExerciseID) else { return nil }
            return ProposedAction(kind: .swap, title: "Swap \(name) going forward",
                                  detail: "Replaces \(name) with \(def.name) in future weeks. \(a.reason)",
                                  applyLabel: "Swap", order: a.order, toExerciseID: def.id,
                                  newSets: nil, newLoad: nil, newReps: nil, temporary: false,
                                  injuryText: nil, scope: .futureWeeks)
        case "adjust_exercise":
            guard let a = try? call.decoded(AdjustArgs.self), let name = namesByOrder[a.order],
                  a.sets != nil || a.load != nil else { return nil }
            var bits: [String] = []
            if let s = a.sets { bits.append("\(s) sets") }
            if let l = a.load { bits.append("\(Format.load(l, units: units)) to start") }
            return ProposedAction(kind: .adjust, title: "Adjust \(name) going forward",
                                  detail: "\(name): \(bits.joined(separator: ", ")) in future weeks. \(a.reason)",
                                  applyLabel: "Apply", order: a.order, toExerciseID: nil,
                                  newSets: a.sets, newLoad: a.load, newReps: nil, temporary: false,
                                  injuryText: nil, scope: .futureWeeks)
        case "note_injury":
            guard let a = try? call.decoded(InjuryArgs.self) else { return nil }
            return ProposedAction(kind: .noteInjury, title: "Note in your profile",
                                  detail: "Records: “\(a.text)”. \(a.reason)",
                                  applyLabel: "Save", order: -1, toExerciseID: nil,
                                  newSets: nil, newLoad: nil, newReps: nil, temporary: false,
                                  injuryText: a.text, scope: .futureWeeks)
        default:
            return nil
        }
    }
}
