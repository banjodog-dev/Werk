import SwiftUI

/// In-workout AI assistant. Knows the athlete's full programme and the inputs behind it, so it can
/// answer "what is a Pendlay row?", "why two biceps exercises?", "stretches for after this?" etc.
/// Conversation lives only for as long as the sheet is open (per-session, in memory).
struct CoachChatView: View {
    @StateObject private var coach: WorkoutCoach
    @Environment(\.dismiss) private var dismiss
    @State private var draft = ""
    @FocusState private var inputFocused: Bool

    private let starters = [
        "What's a Pendlay row?",
        "Why these exercises for me?",
        "Stretches for after this workout?"
    ]

    init(programme: Programme, profile: TrainingProfile?) {
        _coach = StateObject(wrappedValue: WorkoutCoach(programme: programme, profile: profile))
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 14) {
                            if coach.messages.isEmpty { intro }
                            ForEach(coach.messages) { bubble($0) }
                            if coach.thinking {
                                HStack(spacing: 8) {
                                    ProgressView().tint(Theme.accent)
                                    Text("Thinking…").font(.caption).foregroundStyle(Theme.secondaryText)
                                }
                                .id("thinking")
                            }
                        }
                        .padding(20)
                    }
                    .onChange(of: coach.messages) { _, _ in
                        if let last = coach.messages.last?.id {
                            withAnimation { proxy.scrollTo(last, anchor: .bottom) }
                        }
                    }
                    .onChange(of: coach.thinking) { _, busy in
                        if busy { withAnimation { proxy.scrollTo("thinking", anchor: .bottom) } }
                    }
                }
                inputBar
            }
            .background(Theme.background)
            .navigationTitle("Coach")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .topBarTrailing) { Button("Done") { dismiss() }.bold() } }
        }
        .preferredColorScheme(.dark)
    }

    private var intro: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                Image(systemName: "sparkles").foregroundStyle(Theme.accentGradient)
                Text("Ask your coach").font(.title3.weight(.semibold)).foregroundStyle(.white)
            }
            Text("I know your full programme and the inputs behind it. Ask about a movement, why something's in your plan, or what to do before/after.")
                .font(.subheadline).foregroundStyle(Theme.secondaryText)
            VStack(alignment: .leading, spacing: 8) {
                ForEach(starters, id: \.self) { s in
                    Button { send(s) } label: {
                        Text(s).font(.subheadline)
                            .padding(.horizontal, 12).padding(.vertical, 9)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .foregroundStyle(.white)
                            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Theme.cardStroke))
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.top, 4)
        }
    }

    private func bubble(_ m: WorkoutCoach.Message) -> some View {
        let isUser = m.role == "user"
        return HStack {
            if isUser { Spacer(minLength: 40) }
            Group {
                if isUser {
                    Text(m.text).foregroundStyle(Theme.background)
                } else {
                    MarkdownText(markdown: m.text)
                }
            }
            .font(.callout)
            .padding(.horizontal, 14).padding(.vertical, 10)
            .background(isUser ? AnyShapeStyle(Theme.accentGradient) : AnyShapeStyle(Color.white.opacity(0.06)),
                        in: RoundedRectangle(cornerRadius: 16))
            .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(isUser ? .clear : Theme.cardStroke))
            if !isUser { Spacer(minLength: 40) }
        }
        .frame(maxWidth: .infinity, alignment: isUser ? .trailing : .leading)
    }

    private var inputBar: some View {
        HStack(spacing: 10) {
            TextField("Ask anything…", text: $draft, axis: .vertical)
                .lineLimit(1...4)
                .focused($inputFocused)
                .padding(.horizontal, 14).padding(.vertical, 10)
                .background(Color.white.opacity(0.06), in: Capsule())
                .overlay(Capsule().strokeBorder(Theme.cardStroke))
                .onSubmit { send(draft) }
            Button { send(draft) } label: {
                Image(systemName: "arrow.up.circle.fill")
                    .font(.title)
                    .foregroundStyle(canSend ? AnyShapeStyle(Theme.accentGradient) : AnyShapeStyle(Theme.secondaryText))
            }
            .buttonStyle(.plain)
            .disabled(!canSend)
        }
        .padding(.horizontal, 16).padding(.vertical, 10)
        .background(.ultraThinMaterial)
    }

    private var canSend: Bool {
        !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !coach.thinking
    }

    private func send(_ text: String) {
        coach.send(text)
        draft = ""
        inputFocused = false
    }
}
