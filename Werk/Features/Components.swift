import SwiftUI
import SwiftData

/// Tab roots opt into the shared controls. Sheets can supply just their own trailing item.
struct WerkScreen<Content: View, Trailing: ToolbarContent>: View {
    let title: LocalizedStringKey
    var chromeProgramme: Programme? = nil
    var coachID: String = "werk.coach"
    var titleMode: NavigationBarItem.TitleDisplayMode = .large
    @ViewBuilder var content: Content
    @ToolbarContentBuilder var trailing: Trailing

    @State private var width: CGFloat = 0

    var body: some View {
        let bentoRoot = Theme.isBento && chromeProgramme != nil
        NavigationStack {
            ScrollView {
                WerkColumns(columns: WerkLayout.columnCount(forContainerWidth: width), spacing: Theme.isBento ? 20 : 32) {
                    content
                }
                .environment(\.werkColumnCount, WerkLayout.columnCount(forContainerWidth: width))
                .padding(.horizontal, WerkLayout.horizontalPadding(forContainerWidth: width))
                .padding(.top, bentoRoot ? 6 : 16)
                .padding(.bottom, 40)
                .werkReadableWidth(WerkLayout.columnCount(forContainerWidth: width) == 1
                    ? WerkLayout.readableWidth : WerkLayout.maxTwoColumnWidth)
            }
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
            .background { ThemeCanvas() }
            .scrollEdgeEffectHidden(bentoRoot, for: .top)
            .toolbarBackground(bentoRoot ? .hidden : .automatic, for: .navigationBar)
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(titleMode)
            // Toolbar preferences belong to the navigation root, outside the scrolling columns.
            .toolbar { trailing }
            .modifier(WerkChrome(programme: chromeProgramme, coachID: coachID))
        }
    }
}

extension EnvironmentValues {
    @Entry var werkColumnCount = 1
    @Entry var askCoachAboutLift: (@MainActor @Sendable (String) -> Void)? = nil
}

/// Keep presentation on the screen so the sheets survive changes in toolbar layout.
struct WerkChrome: ViewModifier {
    let programme: Programme?
    let coachID: String
    var session: WorkoutSession? = nil
    @AppStorage(CoachChatPreference.showKey) private var showCoachChat = true
    @State private var chat: Chat?

    private struct Chat: Identifiable {
        let id = UUID()
        let lift: String?
    }

    private var liftAction: (@MainActor @Sendable (String) -> Void)? {
        guard showCoachChat, session != nil else { return nil }
        return { lift in chat = Chat(lift: lift) }
    }

    private var coachButton: some View {
        WerkToolbarButton(title: "Coach", icon: "bubble.left") { chat = Chat(lift: nil) }
    }

    func body(content: Content) -> some View {
        if let programme {
            content
                .environment(\.askCoachAboutLift, liftAction)
                .toolbar {
                    if showCoachChat {
                        if #available(iOS 27.1, *) {
                            ToolbarItem(id: coachID, placement: .topBarTrailing) { coachButton }
                                .sharedBackgroundVisibility(.hidden)
                                .axisBehavior(.verticalPreferred)
                        } else {
                            ToolbarItem(id: coachID, placement: .topBarTrailing) { coachButton }
                                .sharedBackgroundVisibility(.hidden)
                        }
                    }
                }
                .sheet(item: $chat) { request in
                    WerkCoachSheet(programme: programme, session: session, lift: request.lift)
                }
                .onChange(of: NotificationNavigation.shared.workoutRequest) { chat = nil }
        } else {
            content
        }
    }
}

struct WerkToolbarButton: View {
    let title: LocalizedStringKey
    let icon: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            WerkToolbarIcon(icon: icon)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
    }
}

private struct WerkToolbarIcon: View {
    let icon: String

    var body: some View {
        Image(systemName: icon)
            .symbolRenderingMode(.monochrome)
            .font(.system(size: 19, weight: .semibold))
            .foregroundStyle(Theme.ink)
            .frame(width: 44, height: 44)
            .contentShape(Circle())
            .werkGlassPill(interactive: true)
    }
}

/// One glass layer and a stable identity per destination, even when the bar changes axis.
@MainActor
struct WerkOptionsMenu<Actions: View>: ToolbarContent {
    let itemID: String
    let title: LocalizedStringKey
    @ViewBuilder var actions: Actions

    var body: some ToolbarContent {
        if #available(iOS 27.1, *) {
            ToolbarItem(id: itemID, placement: .topBarTrailing) { menu }
                .sharedBackgroundVisibility(.hidden)
                .axisBehavior(.verticalPreferred)
                .visibilityPriority(.high)
        } else {
            ToolbarItem(id: itemID, placement: .topBarTrailing) { menu }
                .sharedBackgroundVisibility(.hidden)
        }
    }

    private var menu: some View {
        Menu { actions } label: {
            WerkToolbarIcon(icon: "ellipsis")
        }
        .menuIndicator(.hidden)
        .buttonStyle(.plain)
        .tint(Theme.ink)
        .accessibilityLabel(title)
        .id(itemID)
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
                .font(.headline)
                .foregroundStyle(Theme.ink)
                .layoutPriority(1)
                .accessibilityAddTraits(.isHeader)
            if showsDivider {
                Rectangle().fill(Theme.hairline).frame(height: 1 / displayScale)
            }
        }
    }
}

/// A card with an optional section heading.
struct CardSection<Content: View>: View {
    var title: LocalizedStringKey? = nil
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if let title {
                if Theme.isBento {
                    Text(title).microLabel().accessibilityAddTraits(.isHeader)
                } else if Theme.isAtelier {
                    AtelierSectionHeader(title: title, showsDivider: true)
                } else {
                    Text(title).textCase(.uppercase).font(.caption).tracking(1.5).foregroundStyle(Theme.secondaryText)
                }
            }
            VStack(alignment: .leading, spacing: 16) { content }
                .lineSpacing(6)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(20)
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
