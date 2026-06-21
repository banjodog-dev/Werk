import Foundation

/// Resolves how the app reaches Claude.
///
/// By default, requests go through Werk's hosted proxy: the real Anthropic key lives on the
/// server (env var), never in the app binary, so there is nothing for a tester to extract. The
/// app only carries a proxy *token* (gated by a hard spend cap server-side).
///
/// A user can override this by pasting their own Anthropic key in Settings, which is stored in
/// the Keychain and used to call the API directly.
enum APIKeyProvider {
    /// The shipped hosted-proxy config, or nil if `Secrets.swift` isn't filled in.
    private static var proxy: (url: URL, token: String)? {
        let token = Secrets.proxyToken.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !token.isEmpty, !token.hasPrefix("PASTE"),
              let url = URL(string: Secrets.proxyURL), url.scheme != nil else { return nil }
        return (url, token)
    }

    /// A real Anthropic key the user saved in the Keychain, if present and well-formed.
    static var directKey: String? {
        guard let key = KeychainStore.apiKey()?.trimmingCharacters(in: .whitespacesAndNewlines),
              key.hasPrefix("sk-ant-") else { return nil }
        return key
    }

    /// The endpoint to use, preferring a user's own key over the hosted proxy. Nil if neither is
    /// configured — in which case the app falls back to the built-in best-practice template.
    static var endpoint: AnthropicClient.Endpoint? {
        if let key = directKey { return .direct(apiKey: key) }
        if let proxy { return .proxy(url: proxy.url, token: proxy.token) }
        return nil
    }

    static var hasEndpoint: Bool { endpoint != nil }

    /// True when AI runs through the hosted proxy (no user key needed). Used for Settings copy.
    static var usingHostedProxy: Bool { directKey == nil && proxy != nil }
}
