import SwiftUI

enum CoachChatPreference {
    static let showKey = "werk.show-coach-chat"
}

/// In-workout AI assistant. Knows the athlete's full programme and the inputs behind it, so it can
/// answer "what is a Pendlay row?", "why two biceps exercises?", "stretches for after this?" etc.
/// Conversation lives only for as long as the sheet is open (per-session, in memory).
struct CoachChatView: View {
    @StateObject private var coach: WorkoutCoach
    @Environment(\.dismiss) private var dismiss
    @State private var draft = ""
    @FocusState private var inputFocused: Bool

    init(programme: Programme, profile: TrainingProfile?, session: WorkoutSession?,
         input: TrainingInput, initialDraft: String = "", apply: @escaping @MainActor (ProposedAction) -> String) {
        _draft = State(initialValue: initialDraft)
        _coach = StateObject(wrappedValue: WorkoutCoach(programme: programme, profile: profile,
                                                        session: session, input: input, apply: apply))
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
                        .werkReadableWidth()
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
            .background { ThemeCanvas() }
            .navigationTitle("Coach")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .topBarTrailing) { Button("Done") { dismiss() }.bold() } }
        }
        .preferredColorScheme(Theme.colorScheme)
    }

    private var intro: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                Image(systemName: "bubble.left").foregroundStyle(Theme.accent)
                Text("Ask your coach").font(.title3.weight(.semibold)).foregroundStyle(Theme.text)
            }
            Text("I know your full programme and the inputs behind it. Ask about a movement, why something's in your plan, or what to do before/after.")
                .font(.subheadline).foregroundStyle(Theme.secondaryText)
            VStack(alignment: .leading, spacing: 8) {
                ForEach(coach.starters, id: \.self) { s in
                    Button { send(s) } label: {
                        Text(s).font(.subheadline)
                            .padding(.horizontal, 12).padding(.vertical, 9)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .foregroundStyle(Theme.text)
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
        return VStack(alignment: isUser ? .trailing : .leading, spacing: 8) {
            HStack {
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
                .background(isUser ? AnyShapeStyle(Theme.accent) : AnyShapeStyle(Theme.text.opacity(0.06)),
                            in: RoundedRectangle(cornerRadius: 16))
                .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(isUser ? .clear : Theme.cardStroke))
                if !isUser { Spacer(minLength: 40) }
            }
            // A record-setting change proposal rides under the assistant bubble as an inline confirm
            // card — each resolves independently, so the athlete can accept the load drop and reject
            // the skip.
            ForEach(m.actions) { action in
                ProposedActionCard(action: action,
                                   state: coach.actionStates[action.id] ?? .pending,
                                   onApply: { coach.apply(action) },
                                   onDismiss: { coach.dismiss(action) })
            }
        }
        .frame(maxWidth: .infinity, alignment: isUser ? .trailing : .leading)
    }

    private var inputBar: some View {
        HStack(spacing: 10) {
            TextField("Ask anything…", text: $draft, axis: .vertical)
                .lineLimit(1...4)
                .focused($inputFocused)
                .padding(.horizontal, 14).padding(.vertical, 10)
                .background(Theme.text.opacity(0.06), in: Capsule())
                .overlay(Capsule().strokeBorder(Theme.cardStroke))
                .onSubmit { send(draft) }
            Button { send(draft) } label: {
                Image(systemName: "arrow.up.circle.fill")
                    .font(.title)
                    .foregroundStyle(canSend ? AnyShapeStyle(Theme.accent) : AnyShapeStyle(Theme.secondaryText))
            }
            .buttonStyle(.plain)
            .disabled(!canSend)
        }
        .padding(.horizontal, 16).padding(.vertical, 10)
        .werkReadableWidth()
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

/// The inline confirm card for a coach change proposal. Shared by the live chat and the post-session
/// reflection — one component for the whole "AI proposes, you confirm" flow.
struct ProposedActionCard: View {
    let action: ProposedAction
    let state: WorkoutCoach.ActionState
    let onApply: () -> Void
    let onDismiss: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: action.iconName).foregroundStyle(Theme.accent)
                Text(CoachCopy.display(action.title)).font(.subheadline.weight(.semibold)).foregroundStyle(Theme.text)
            }
            Text(CoachCopy.display(action.detail)).font(.caption).foregroundStyle(Theme.secondaryText)
            switch state {
            case .pending:
                HStack(spacing: 10) {
                    Button(action: onApply) {
                        Text(action.applyLabel).font(.subheadline.weight(.semibold))
                            .frame(maxWidth: .infinity).padding(.vertical, 10)
                            .background(Theme.accentFill, in: RoundedRectangle(cornerRadius: 11))
                            .foregroundStyle(Theme.background)
                    }
                    .buttonStyle(.plain)
                    Button(action: onDismiss) {
                        Text("Dismiss").font(.subheadline)
                            .frame(maxWidth: .infinity).padding(.vertical, 10)
                            .foregroundStyle(Theme.secondaryText)
                            .overlay(RoundedRectangle(cornerRadius: 11).strokeBorder(Theme.cardStroke))
                    }
                    .buttonStyle(.plain)
                }
            case .applied:
                Label("Applied", systemImage: "checkmark.circle.fill")
                    .font(.caption.weight(.semibold)).foregroundStyle(Theme.accent)
            case .dismissed:
                Label("Dismissed", systemImage: "xmark.circle")
                    .font(.caption).foregroundStyle(Theme.secondaryText)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .werkCard()
        .opacity(state == .dismissed ? 0.5 : 1)
    }
}
