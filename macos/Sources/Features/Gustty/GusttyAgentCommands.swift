import Foundation

/// Command names only: shell integration supplies the launcher, and the
/// executable supplies its own activity reports through the custom protocol.
struct GusttyAgentCommands: Equatable, Sendable {
    static let environmentKey = "GUSTTY_AGENT_COMMANDS"
    static let maximumCount = 64
    private(set) var names: [String] = []

    var environmentValue: String { names.joined(separator: ":") }

    static func validName(_ name: String) -> Bool {
        guard let first = name.utf8.first, (97...122).contains(first), name.utf8.count <= 64,
              !["codex", "claude", "gustty", "ghostty"].contains(name) else { return false }
        return name.utf8.allSatisfy { (97...122).contains($0) || (48...57).contains($0) || [45, 46, 95].contains($0) }
    }

    mutating func apply(value: String?) -> String? {
        guard let value else { return "expected a command name, or an empty value to clear the list" }
        if value.isEmpty {
            names.removeAll()
            return nil
        }
        guard Self.validName(value) else {
            return "expected a command name of 1–64 lowercase ASCII letters, digits, dots, underscores or hyphens, starting with a letter; codex, claude, gustty and ghostty are reserved"
        }
        if names.contains(value) { return nil }
        guard names.count < Self.maximumCount else { return "at most 64 agent commands can be registered" }
        names.append(value)
        return nil
    }

    static func registered(_ name: String, environment: [String: String]) -> Bool {
        guard validName(name), let value = environment[environmentKey], value.utf8.count <= 64 * 65 else { return false }
        return value.split(separator: ":").contains(Substring(name))
    }
}
