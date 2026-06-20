import SwiftUI

/// Shared screen scaffold: near-black background, the WERK wordmark + subtle pride keyline,
/// a serif title, and scrollable content. Used by the Programme / Progress / Settings tabs so
/// they match the Today screen's chrome exactly.
struct WerkScreen<Content: View>: View {
    let title: String
    @ViewBuilder var content: Content

    var body: some View {
        ZStack {
            Theme.background.ignoresSafeArea()
            VStack(alignment: .leading, spacing: 0) {
                HStack {
                    Text("WERK").font(.system(size: 15, weight: .semibold))
                        .tracking(6).foregroundStyle(Theme.secondaryText)
                    Spacer()
                }
                .padding(.horizontal, 20).padding(.top, 8)
                PrideKeyline(height: 0.75, opacity: 0.45)
                    .padding(.horizontal, 20).padding(.top, 10).padding(.bottom, 4)

                ScrollView {
                    VStack(alignment: .leading, spacing: 22) {
                        Text(title).font(.serif(40)).foregroundStyle(.white).padding(.top, 8)
                        content
                    }
                    .padding(.horizontal, 20)
                    .padding(.bottom, 30)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
    }
}

/// A titled dark card section (small tracked caption header + a card of content).
struct CardSection<Content: View>: View {
    var title: String? = nil
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let title {
                Text(title.uppercased()).font(.caption).tracking(1.5).foregroundStyle(Theme.secondaryText)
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
