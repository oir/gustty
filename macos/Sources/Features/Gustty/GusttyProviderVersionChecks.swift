/// Compatibility overrides apply to future tracked launches, including restores.
/// They do not change provider permissions or the hooks supplied by Gustty.
struct GusttyProviderVersionChecks: Codable, Equatable, Sendable {
    var codex = true
    var claude = true

    func isEnabled(for provider: GusttyAgentResume.Provider) -> Bool {
        provider == .codex ? codex : claude
    }

    mutating func apply(key: String, value: String?) -> String? {
        let enabled: Bool
        switch value {
        case nil, "", "1", "t", "T", "true": enabled = true
        case "0", "f", "F", "false": enabled = false
        default: return "expected true or false"
        }
        switch key {
        case "gustty-codex-version-check": codex = enabled
        case "gustty-claude-version-check": claude = enabled
        default: return "unknown Gustty setting"
        }
        return nil
    }
}
