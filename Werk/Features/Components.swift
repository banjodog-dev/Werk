import SwiftUI
import SwiftData

/// Tab roots opt into the shared controls. Sheets can supply just their own trailing item.
struct WerkScreen<Content: View, Trailing: View>: View {
    let title: LocalizedStringKey
    var chromeProgramme: Programme? = nil
    @ViewBuilder var content: Content
    @ViewBuilder var trailing: Trailing

    @State private var width: CGFloat = 0

    var body: some View {
        NavigationStack {
            ScrollView {
                WerkColumns(columns: WerkLayout.columnCount(forContainerWidth: width), spacing: 22) {
                    content
                }
                .padding(.horizontal, WerkLayout.horizontalPadding(forContainerWidth: width))
                .padding(.top, 8)
                .padding(.bottom, 30)
                .werkReadableWidth(WerkLayout.columnCount(forContainerWidth: width) == 1
                    ? WerkLayout.readableWidth : WerkLayout.maxTwoColumnWidth)
            }
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
            .background { ThemeCanvas() }
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.large)
            .toolbar { ToolbarItem(placement: .topBarTrailing) { trailing } }
            .modifier(WerkChrome(programme: chromeProgramme))
        }
    }
}

extension WerkScreen where Trailing == EmptyView {
    init(title: LocalizedStringKey, chromeProgramme: Programme? = nil, @ViewBuilder content: () -> Content) {
        self.title = title
        self.chromeProgramme = chromeProgramme
        self.content = content()
        self.trailing = EmptyView()
    }
}

extension EnvironmentValues {
    @Entry var askCoachAboutLift: (@MainActor @Sendable (String) -> Void)? = nil
}

/// Keep presentation on the screen so the sheets survive changes in toolbar layout.
struct WerkChrome: ViewModifier {
    let programme: Programme?
    var session: WorkoutSession? = nil
    @AppStorage(CoachChatPreference.showKey) private var showCoachChat = true
    @State private var sheet: Sheet?

    private enum Sheet: Hashable, Identifiable {
        case coach(lift: String?), settings
        var id: Self { self }
    }

    private var liftAction: (@MainActor @Sendable (String) -> Void)? {
        guard showCoachChat, session != nil else { return nil }
        return { lift in sheet = .coach(lift: lift) }
    }

    func body(content: Content) -> some View {
        if let programme {
            content
                .environment(\.askCoachAboutLift, liftAction)
                .toolbar {
                    if showCoachChat {
                        ToolbarItem(placement: .topBarTrailing) {
                            button("Coach", icon: "bubble.left", opens: .coach(lift: nil))
                        }
                        .sharedBackgroundVisibility(.hidden)
                    }
                    ToolbarItem(placement: .topBarTrailing) {
                        button("Settings", icon: "gearshape", opens: .settings)
                    }
                    .sharedBackgroundVisibility(.hidden)
                }
                .sheet(item: $sheet) { destination in
                    switch destination {
                    case .coach(let lift): WerkCoachSheet(programme: programme, session: session, lift: lift)
                    case .settings: SettingsView()
                    }
                }
                .onChange(of: NotificationNavigation.shared.workoutRequest) { sheet = nil }
        } else {
            content
        }
    }

    private func button(_ title: LocalizedStringKey, icon: String, opens destination: Sheet) -> some View {
        Button { sheet = destination } label: {
            Image(systemName: icon)
                .font(.system(size: 19, weight: .medium))
                .foregroundStyle(Theme.ink)
                .frame(width: 44, height: 44)
                .contentShape(Circle())
                .werkGlassPill(interactive: true)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
    }
}

private struct WerkCoachSheet: View {
    let programme: Programme
    let session: WorkoutSession?
    let lift: String?
    @Query private var profiles: [TrainingProfile]
    @Environment(\.modelContext) private var context

    var body: some View {
        let profile = profiles.first
        let input = TrainingInput.forWorkout(programme, profile: profile)
        CoachChatView(programme: programme, profile: profile, session: session, input: input,
                      initialDraft: lift.map { "What should I focus on for \($0) today?" } ?? "") { action in
            guard let session else { return "Open a workout in Train to make changes." }
            return CoachActionDispatch.applyLive(action, session: session, programme: programme,
                                                 profile: profile, input: input, context: context)
        }
    }
}

struct AtelierSectionHeader: View {
    let title: LocalizedStringKey
    var showsDivider = false
    @Environment(\.displayScale) private var displayScale

    var body: some View {
        HStack(spacing: 12) {
            Text(title)
                .textCase(.uppercase)
                .font(.caption2.weight(.semibold))
                .tracking(1.4)
                .foregroundStyle(Theme.secondaryText)
                .layoutPriority(1)
                .accessibilityAddTraits(.isHeader)
            if showsDivider {
                Rectangle().fill(Theme.hairline).frame(height: 1 / displayScale)
            }
        }
    }
}

/// A titled card section (small tracked caption header + a card of content).
struct CardSection<Content: View>: View {
    var title: LocalizedStringKey? = nil
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let title {
                if Theme.isAtelier {
                    AtelierSectionHeader(title: title, showsDivider: true)
                } else {
                    Text(title).textCase(.uppercase).font(.caption).tracking(1.5).foregroundStyle(Theme.secondaryText)
                }
            }
            VStack(alignment: .leading, spacing: 12) { content }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(16)
                .werkCard()
        }
    }
}

/// Label on the left (muted), value on the right.
struct InfoRow: View {
    let label: String
    let value: String
    var body: some View {
        HStack {
            Text(label).foregroundStyle(Theme.secondaryText)
            Spacer()
            Text(value).foregroundStyle(Theme.text).multilineTextAlignment(.trailing)
        }
        .font(.subheadline)
    }
}
