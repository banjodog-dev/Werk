import SwiftUI

/// Shared screen scaffold: near-black background, the WERK wordmark + subtle pride keyline,
/// a serif title, and scrollable content. Used by the Programme / Progress / Settings tabs so
/// they match the Today screen's chrome exactly.
struct WerkScreen<Content: View, Trailing: View>: View {
    let title: LocalizedStringKey
    @ViewBuilder var content: Content
    @ViewBuilder var trailing: Trailing

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    content
                }
                .padding(.horizontal, 20)
                .padding(.top, 8)
                .padding(.bottom, 30)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .background(Theme.background)
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.large)
            .toolbar { ToolbarItem(placement: .topBarTrailing) { trailing } }
        }
    }
}

extension WerkScreen where Trailing == EmptyView {
    init(title: LocalizedStringKey, @ViewBuilder content: () -> Content) {
        self.title = title
        self.content = content()
        self.trailing = EmptyView()
    }
}

/// A titled dark card section (small tracked caption header + a card of content).
struct CardSection<Content: View>: View {
    var title: LocalizedStringKey? = nil
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let title {
                // .textCase uppercases the *localised* string, so titles still localise (e.g. en-US).
                Text(title).textCase(.uppercase).font(.caption).tracking(1.5).foregroundStyle(Theme.secondaryText)
            }
            VStack(alignment: .leading, spacing: 12) { content }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(16)
                .werkCard()
        }
    }
}

/// Label on the left (muted), value on the right (white).
struct InfoRow: View {
    let label: String
    let value: String
    var body: some View {
        HStack {
            Text(label).foregroundStyle(Theme.secondaryText)
            Spacer()
            Text(value).foregroundStyle(.white).multilineTextAlignment(.trailing)
        }
        .font(.subheadline)
    }
}
