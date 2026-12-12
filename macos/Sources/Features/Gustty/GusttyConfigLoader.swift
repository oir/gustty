import Foundation
import GhosttyKit

/// Layers the optional app configuration over a complete upstream configuration.
/// Ghostty owns file traversal, repeated values and relative paths. GusttyConfig
/// consumes the known app-owned keys using the resulting source diagnostics.
enum GusttyConfigLoader {
    static func overridesURL(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        home: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> URL {
        let root: URL
        if let xdg = environment["XDG_CONFIG_HOME"], xdg.hasPrefix("/") {
            root = URL(fileURLWithPath: xdg, isDirectory: true)
        } else {
            root = home.appendingPathComponent(".config", isDirectory: true)
        }
        return root.appendingPathComponent("gustty/config")
    }

    static func load(
        into config: ghostty_config_t,
        overrides: URL = overridesURL(),
        loadInherited: (ghostty_config_t) -> Void = ghostty_config_load_default_files,
        loadArguments: (ghostty_config_t) -> Void = ghostty_config_load_cli_args
    ) throws {
        // The public API only accepts files. These small, private driver files
        // contain include directives, never copies of the user's configuration.
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("gustty-config-\(UUID())")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false,
                                               attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: directory) }
        let clear = directory.appendingPathComponent("clear")
        let overlay = directory.appendingPathComponent("overlay")
        try Data("config-file =\n".utf8).write(to: clear)
        // Includes retain the source file's directory for relative paths and
        // diagnostics. A missing override is normal and does not create a file.
        let path = overrides.path
        guard !path.contains("\n"), !path.contains("\r"), !path.contains("\0") else {
            throw CocoaError(.fileReadInvalidFileName)
        }
        try Data("config-file =\nconfig-file = \"?\(path)\"\n".utf8).write(to: overlay)

        loadInherited(config)
        ghostty_config_load_recursive_files(config)

        // Each include traversal starts at the beginning of the queue. Clear
        // the consumed queue before adding the next layer to avoid replaying
        // inherited files (and duplicating list entries or undoing overrides).
        ghostty_config_load_file(config, overlay.path)
        ghostty_config_load_recursive_files(config)
        ghostty_config_load_file(config, clear.path)

        // Explicit launch arguments win over the two file layers. Their own
        // includes are resolved last, following Ghostty's existing semantics.
        // --config-default-files=false discards both file layers upstream.
        loadArguments(config)
        ghostty_config_load_recursive_files(config)
    }

    /// Called only when the user explicitly opens Preferences.
    static func prepareForEditing(at url: URL = overridesURL()) throws -> URL {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        if !FileManager.default.fileExists(atPath: url.path) {
            let text = """
            # Gustty inherits your Ghostty configuration, then applies this file.
            # Only put overrides here. For example:
            # window-save-state = always
            # gustty-agent-icon = color
            # gustty-agent-label = title
            # gustty-agent-sort = priority
            # gustty-agent-status-display = icons
            # gustty-agent-density = comfortable
            # gustty-agent-show-folder = true
            # gustty-sidebar-width = 180
            # gustty-notification-position = top-right
            # gustty-agent-notify-needs-input = persistent
            # gustty-agent-notify-done = temporary
            # gustty-agent-sound-needs-input = default
            # gustty-agent-sound-done = tink
            # gustty-extension-notify = temporary
            # gustty-extension-sound = off
            # gustty-codex-version-check = true
            # gustty-claude-version-check = true
            # gustty-agent-command = my-harness
            # gustty-keybind = super+alt+a=focus_next_attention
            # gustty-keybind = super+alt+j=focus_next_agent
            # gustty-keybind = super+alt+k=focus_previous_agent
            # gustty-keybind = super+shift+enter=back_to_terminal

            """
            do {
                try Data(text.utf8).write(to: url, options: .withoutOverwriting)
            } catch CocoaError.fileWriteFileExists {
                // Another editor or app instance created it in the meantime.
            }
        }
        return url
    }
}
