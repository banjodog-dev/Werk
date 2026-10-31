import SwiftUI
import SwiftData

/// "How this programme was developed" — a friendly, AI-written overview of the design logic,
/// grounded in the actual programme + the athlete's inputs. Cached on first view.
struct ProgrammeSummaryView: View {
    let programme: Programme
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    @Query private var profiles: [TrainingProfile]

    @State private var summary: String?
    @State private var loading = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    HStack(spacing: 12) {
                        Image(systemName: "sparkles")
                            .font(.subheadline.weight(.bold)).foregroundStyle(Theme.background)
                            .frame(width: 30, height: 30)
                            .background(Theme.accentFill, in: RoundedRectangle(cornerRadius: 8))
                        Text(programme.designSource == .ai ? "Designed by Claude" : "How this was built")
                            .font(.title3.weight(.semibold)).foregroundStyle(Theme.text)
                        Spacer()
                    }

                    if loading {
                        HStack(spacing: 10) {
                            ProgressView().tint(Theme.accent)
                            Text("Putting the explanation together…")
                                .font(.subheadline).foregroundStyle(Theme.secondaryText)
                        }
                        .padding(.top, 8)
                    } else if let summary {
                        MarkdownText(markdown: summary)
                    }
                }
                .padding(20)
                .werkReadableWidth()
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .background { ThemeCanvas() }
            .navigationTitle("Your programme")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .topBarTrailing) { Button("Done") { dismiss() }.bold() } }
        }
        .preferredColorScheme(Theme.colorScheme)
        .task { await load() }
    }

    private func load() async {
        if let cached = ProgrammeExplainer.cached(programme) { summary = cached; return }
        guard summary == nil else { return }
        loading = true
        // Build the grounding text on the main actor (reads SwiftData models), then hand only
        // strings to the async network call.
        let grounding = CoachContext.describe(programme: programme, profile: profiles.first)
        let fallback = ProgrammeExplainer.deterministic(programme, profiles.first)
        let (text, cacheable) = await ProgrammeExplainer.generate(context: grounding, fallback: fallback)
        summary = text
        if cacheable {
            programme.designRationale = text
            try? context.save()
        }
        loading = false
    }
}
