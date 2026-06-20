import Foundation

/// Resolves the Anthropic API key. A hardcoded build-time key (`Secrets.swift`, gitignored)
/// takes precedence; otherwise it falls back to a key saved in the Keychain via Settings.
enum APIKeyProvider {
    private static var hardcoded: String? {
        let key = Secrets.anthropicAPIKey.trimmingCharacters(in: .whitespacesAndNewlines)
        return key.hasPrefix("sk-ant-") ? key : nil
    }

    /// The key to use, or nil if none is configured anywhere.
    static var key: String? { hardcoded ?? KeychainStore.apiKey() }

    static var hasKey: Bool { key != nil }

    /// True when the key comes from the baked-in Secrets file (so Settings entry is unnecessary).
    static var usingHardcodedKey: Bool { hardcoded != nil }
}
