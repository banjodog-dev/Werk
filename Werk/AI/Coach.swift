import Foundation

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
        lines.append("- Length: \(programme.totalWeeks) weeks, in blocks of \(programme.accumulationWeeks) build weeks + 1 deload")
        lines.append("- Designed by: \(programme.designSource == .ai ? "Claude (AI)" : programme.designSource == .template ? "built-in template" : "unknown")")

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
                lines.append("  - \(p.exerciseName) [\(p.role.rawValue)] — \(p.sets)×\(Format.reps(min: p.repMin, max: p.repMax))\(p.unilateral ? "/side" : "") @ \(Format.rir(p.currentRIR)), ~\(load), \(p.restSeconds)s rest\(special)")
            }
        }
        return lines.joined(separator: "\n")
    }

    /// One-line summary of the session the athlete is looking at right now, so the coach answers
    /// "warm-up?", "stretches?", "these exercises" for THIS day rather than the whole programme.
    static func currentSessionLine(_ session: WorkoutSession) -> String {
        let kind = session.isTravel ? "travel/maintenance session" : "week \(session.week) session"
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
        likes and dislikes shaped the choices; and how it progresses over the weeks (build blocks → \
        deload, double progression). Be specific to the details given — reference real exercises and \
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

/// In-workout chat assistant. Holds the conversation for the current session (in memory only) and
/// is seeded with full knowledge of the programme and the athlete's inputs.
@MainActor
final class WorkoutCoach: ObservableObject {
    struct Message: Identifiable, Equatable {
        let id = UUID()
        let role: String          // "user" | "assistant"
        let text: String
    }

    @Published private(set) var messages: [Message] = []
    @Published private(set) var thinking = false

    /// Example prompts shown before the first message — tailored to today's actual exercises.
    let starters: [String]

    private let system: String

    init(programme: Programme, profile: TrainingProfile?, session: WorkoutSession? = nil) {
        self.starters = Self.starters(for: session, programme: programme)
        self.system = """
        You are the athlete's personal strength & hypertrophy coach, available during their workout. \
        Answer their questions clearly and concisely (a few sentences unless they ask for more). You \
        have full knowledge of their programme and the inputs behind it, shown below — use it to give \
        personalised answers (e.g. why an exercise was chosen, how to perform a movement, sensible \
        swaps or stretches). If asked about something medical or an injury, give general guidance and \
        suggest seeing a professional. Be encouraging and practical.

        The athlete is partway through TODAY'S SESSION (shown below). Treat "today", "this workout", \
        "these exercises", warm-ups and cool-downs as referring to THAT session specifically — answer \
        for it directly with its actual exercises. Don't list other days or ask which day they're \
        doing unless they explicitly ask about a different day.

        \(CoachContext.describe(programme: programme, profile: profile, currentSession: session))
        """
    }

    /// Build example questions from today's session so they reference real exercises on screen.
    private static func starters(for session: WorkoutSession?, programme: Programme) -> [String] {
        guard let session else {
            return ["What's a good warm-up for today?",
                    "Cool-down stretches after this?",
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
        let history = messages.map { ChatTurn(role: $0.role, content: $0.text) }
        Task {
            do {
                let reply = try await AnthropicClient(endpoint: endpoint)
                    .reply(system: system, messages: history, maxTokens: 700)
                messages.append(Message(role: "assistant", text: reply))
            } catch {
                messages.append(Message(role: "assistant", text: "Sorry — I couldn't reach the coach just now. (\(error.localizedDescription))"))
            }
            thinking = false
        }
    }
}
