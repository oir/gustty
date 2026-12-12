import Foundation

/// A snapshot of app settings and their diagnostics for one configuration load.
struct GusttyConfig {
    private(set) var appearance = GusttyAppearance()
    private(set) var notifications = GusttyAgentNotificationSettings()
    private(set) var extensionNotifications = GusttyExtensionNotificationSettings()
    private(set) var keybindings = GusttyKeybindings()
    private(set) var versionChecks = GusttyProviderVersionChecks()
    private(set) var agentCommands = GusttyAgentCommands()
    private var handledDiagnostics: [String: String] = [:]
    private var handledCounts: [String: Int] = [:]
    private var appErrors: [String] = []

    init() {}

    /// The upstream C API accepts files, not filtered text or custom keys. Its
    /// unknown-field diagnostics identify the exact files/lines in load order.
    /// Capture before finalization: loading a theme replays the config and drops
    /// these locations. The snapshot also recognizes those replayed diagnostics.
    /// Consume ONLY our known keys at those locations. Ghostty continues to own
    /// includes, resets, relative paths, CLI precedence and all other errors.
    /// This avoids copying configs or maintaining a second include traversal.
    /// If the format changes or the source no longer matches the location, keep
    /// an error instead of accepting a different key. Tests use the real parser.
    init(diagnostics: [String], readFile: (String) throws -> String = {
        try String(contentsOfFile: $0, encoding: .utf8)
    }) {
        let pattern = #"^(/.*):([0-9]+):(gustty-agent-icon|gustty-agent-label|gustty-agent-sort|gustty-agent-status-display|gustty-agent-density|gustty-agent-show-folder|gustty-sidebar-width|gustty-notification-position|gustty-app-icon|gustty-agent-notify-needs-input|gustty-agent-notify-done|gustty-agent-sound-needs-input|gustty-agent-sound-done|gustty-extension-notify|gustty-extension-sound|gustty-extension|gustty-keybind|gustty-codex-version-check|gustty-claude-version-check|gustty-agent-command): unknown field$"#
        guard let expression = try? NSRegularExpression(pattern: pattern) else { return }
        var files: [String: [String]] = [:]
        for diagnostic in diagnostics {
            let text = diagnostic as NSString
            guard let match = expression.firstMatch(in: diagnostic, range: NSRange(location: 0, length: text.length)),
                  let line = Int(text.substring(with: match.range(at: 2))), line > 0 else { continue }
            let path = text.substring(with: match.range(at: 1))
            let key = text.substring(with: match.range(at: 3))
            let location = "\(path):\(line):\(key)"
            let replayed = "\(key): unknown field"
            handledDiagnostics[diagnostic] = replayed
            handledCounts[replayed, default: 0] += 1
            do {
                if files[path] == nil {
                    var contents = try readFile(path)
                    if contents.hasPrefix("\u{FEFF}") { contents.removeFirst() }
                    files[path] = contents.components(separatedBy: "\n")
                }
                guard let lines = files[path], line <= lines.count,
                      let entry = Self.entry(lines[line - 1]), entry.key == key else {
                    appErrors.append("\(location): source changed while loading; reload configuration")
                    continue
                }
                let error: String?
                if key == "gustty-keybind" {
                    error = keybindings.apply(value: entry.value)
                } else if key == "gustty-agent-command" {
                    error = agentCommands.apply(value: entry.value)
                } else if key == "gustty-extension-notify" || key == "gustty-extension-sound" {
                    error = extensionNotifications.apply(key: key, value: entry.value)
                } else if key == "gustty-extension" {
                    error = "this option was removed; use Gustty > Install Extension… and remove this line"
                } else if key.hasPrefix("gustty-agent-notify-") || key.hasPrefix("gustty-agent-sound-") {
                    error = notifications.apply(key: key, value: entry.value)
                } else if key == "gustty-codex-version-check" || key == "gustty-claude-version-check" {
                    error = versionChecks.apply(key: key, value: entry.value)
                } else {
                    error = appearance.apply(key: key, value: entry.value)
                }
                if let error {
                    appErrors.append("\(location): \(error)")
                }
            } catch {
                appErrors.append("\(location): could not read Gustty setting; reload configuration")
            }
        }
    }

    func errors(in diagnostics: [String]) -> [String] {
        // Only suppress as many locationless messages as we originally handled.
        // Additional occurrences (for example unsupported direct CLI flags) must
        // remain errors. Account for exact matches first, regardless of order.
        var remaining = handledCounts
        for diagnostic in diagnostics {
            if let replayed = handledDiagnostics[diagnostic] {
                remaining[replayed, default: 0] -= 1
            }
        }
        return diagnostics.filter { diagnostic in
            if handledDiagnostics[diagnostic] != nil { return false }
            guard let count = remaining[diagnostic], count > 0 else { return true }
            remaining[diagnostic] = count - 1
            return false
        } + appErrors
    }

    /// Match Ghostty's LineIterator: whole-line comments, ASCII whitespace,
    /// optional surrounding double quotes, and no inline-comment processing.
    private static func entry(_ line: String) -> (key: String, value: String?)? {
        let whitespace = CharacterSet(charactersIn: " \t\r")
        let line = line.trimmingCharacters(in: whitespace)
        guard !line.isEmpty, !line.hasPrefix("#") else { return nil }
        guard let equals = line.firstIndex(of: "=") else { return (line, nil) }
        let key = String(line[..<equals]).trimmingCharacters(in: whitespace)
        var value = String(line[line.index(after: equals)...]).trimmingCharacters(in: whitespace)
        if value.count >= 2, value.hasPrefix("\""), value.hasSuffix("\"") {
            value.removeFirst()
            value.removeLast()
        }
        return (key, value)
    }
}
