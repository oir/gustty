import Foundation

/// A row describes the agent's own pane, independent of the selected pane's tab title.
struct GusttyAgentPresentation: Equatable {
    let title: String
    let project: String?
    let directory: String?
    /// A useful live title, excluding provider defaults and transient activity.
    let sessionTitle: String?

    init(agent: GusttyAgentInfo, terminal: GusttyTerminalInfo?,
         previousTitle: String? = nil, homeDirectory: String = NSHomeDirectory()) {
        directory = terminal?.workingDirectory
        project = Self.folderName(directory, homeDirectory: homeDirectory)
        let transient = Self.isPermissionTitle(terminal?.title)
        sessionTitle = transient ? nil : Self.taskTitle(terminal?.title, project: project)
        title = sessionTitle ?? (transient ? previousTitle : nil) ?? agent.name
    }

    private static func isPermissionTitle(_ raw: String?) -> Bool {
        guard let raw else { return false }
        let normalized = raw.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        let stripped = normalized.replacingOccurrences(of: #"^(?:\[\s*[!.]\s*\]|⚠️?)\s+"#, with: "", options: .regularExpression)
        // Codex blinks between "[ ! ] Action Required" and "[ . ] Action Required".
        // Require a warning marker so an intentional "Action Required" name
        // (even with a folder/spinner icon) remains valid. Ignore a folder suffix.
        let message = stripped.components(separatedBy: " | ").first ?? stripped
        return normalized != stripped && message.caseInsensitiveCompare("Action Required") == .orderedSame
    }

    private static func taskTitle(_ raw: String?, project: String?) -> String? {
        guard let raw else { return nil }
        // Programs often prefix their title with a spinner, bell, or status glyph.
        var title = raw.split(whereSeparator: \.isWhitespace).joined(separator: " ")
            .replacingOccurrences(of: #"^[^\p{L}\p{N}~/]+"#, with: "", options: .regularExpression)
        // Filter bare program defaults before shortening contextual task titles.
        // App names can be intentional session names, including "gustty".
        let lower = title.lowercased()
        let generic = ["codex", "openai codex", "claude", "claude code", "claude-code",
                       "zsh", "bash", "fish", "sh", "terminal"]
        guard !title.isEmpty, !generic.contains(lower),
              !title.hasPrefix("/"), !title.hasPrefix("~"), !lower.hasPrefix("file://"),
              title.range(of: #"^[A-Za-z]:[/\\]|^\S+@\S+(?:\s|$)|^\d+$"#, options: .regularExpression) == nil,
              title.range(of: #"^(?:openai codex|codex|claude(?: code|-code)?)(?:\s+\(?v?\d|\s+--)"#,
                          options: [.regularExpression, .caseInsensitive]) == nil else { return nil }
        if let project, title.hasSuffix(" | \(project)") {
            title.removeLast(project.count + 3)
            title = title.trimmingCharacters(in: .whitespaces)
        }
        return title.isEmpty ? nil : title
    }

    private static func folderName(_ directory: String?, homeDirectory: String) -> String? {
        guard let directory, !directory.isEmpty else { return nil }
        let path = (directory as NSString).standardizingPath
        if path == homeDirectory || directory == "~" { return "~" }
        let name = (path as NSString).lastPathComponent
        return name.isEmpty ? nil : name
    }
}
