import Foundation
import GhosttyKit
import Testing
@testable import Ghostty

struct GusttyConfigLoaderTests {
    @MainActor @Test func notificationPositionFollowsIncludesResetAndReload() throws {
        let files = try Files()
        let base = try files.write("ghostty", "gustty-notification-position = bottom-right\n")
        try files.write("gustty", "gustty-notification-position = top-right\nconfig-file = alerts\n")
        try files.write("alerts", "gustty-notification-position = bottom-right\n")
        let raw = try #require(ghostty_config_new())
        try GusttyConfigLoader.load(into: raw, overrides: files.overlay,
                                    loadInherited: { ghostty_config_load_file($0, base.path) }, loadArguments: { _ in })
        let config = Ghostty.Config(config: raw, finalize: true)
        #expect(config.errors.isEmpty && config.gustty.appearance.notificationPosition == .bottomRight)
        let clone = Ghostty.Config(clone: raw, gustty: config.gustty)
        #expect(clone.gustty.appearance.notificationPosition == .bottomRight)

        let editable = try TemporaryConfig("# Use defaults\n")
        #expect(editable.gustty.appearance.notificationPosition == .topRight)
        try editable.reload("gustty-notification-position = bottom-right\ngustty-notification-position = invalid\n")
        #expect(editable.gustty.appearance.notificationPosition == .bottomRight)
        #expect(editable.errors.count == 1)
        #expect(editable.errors.first?.contains("gustty-notification-position: expected top-right or bottom-right") == true)
        try editable.reload("gustty-notification-position = bottom-right\ngustty-notification-position =\n")
        #expect(editable.errors.isEmpty && editable.gustty.appearance.notificationPosition == .topRight)
        try editable.reload("gustty-notification-position = bottom-right\n")
        #expect(editable.errors.isEmpty && editable.gustty.appearance.notificationPosition == .bottomRight)
        try editable.reload("# Removed the override\n")
        #expect(editable.errors.isEmpty && editable.gustty.appearance.notificationPosition == .topRight)
    }

    @MainActor @Test func extensionNotificationSettingsFollowIncludesResetsAndReloads() throws {
        let files = try Files()
        let base = try files.write("ghostty", "gustty-extension-notify = persistent\n")
        try files.write("gustty", "gustty-extension-sound = default\nconfig-file = alerts\n")
        try files.write("alerts", "gustty-extension-notify = off\ngustty-extension-sound = tink\n")
        let raw = try #require(ghostty_config_new())
        try GusttyConfigLoader.load(into: raw, overrides: files.overlay,
                                    loadInherited: { ghostty_config_load_file($0, base.path) }, loadArguments: { _ in })
        let config = Ghostty.Config(config: raw, finalize: true)
        #expect(config.errors.isEmpty)
        #expect(config.gustty.extensionNotifications == .init(policy: .off, sound: .tink))
        #expect(config.gustty.notifications == .init(), "Extension preferences do not change agent notifications")
        let clone = Ghostty.Config(clone: raw, gustty: config.gustty)
        #expect(clone.gustty.extensionNotifications == config.gustty.extensionNotifications)

        let editable = try TemporaryConfig("""
        gustty-extension-notify = persistent
        gustty-extension-sound = default
        gustty-extension-notify = invalid
        gustty-extension-sound = invalid
        """)
        #expect(editable.errors.count == 2)
        #expect(editable.gustty.extensionNotifications == .init(policy: .persistent, sound: .default))
        try editable.reload("gustty-extension-notify = off\ngustty-extension-notify =\ngustty-extension-sound =\n")
        #expect(editable.errors.isEmpty && editable.gustty.extensionNotifications == .init())
    }

    @MainActor @Test func agentCommandsFollowLayersIncludesResetAndReload() throws {
        let files = try Files()
        let base = try files.write("ghostty", "gustty-agent-command = inherited-agent\n")
        try files.write("gustty", "gustty-agent-command = my-program\nconfig-file = agents\n")
        try files.write("agents", "gustty-agent-command = my-program\ngustty-agent-command = other-program\n")
        let raw = try #require(ghostty_config_new())
        try GusttyConfigLoader.load(into: raw, overrides: files.overlay,
                                    loadInherited: { ghostty_config_load_file($0, base.path) }, loadArguments: { _ in })
        let config = Ghostty.Config(config: raw, finalize: true)
        #expect(config.errors.isEmpty)
        #expect(config.gustty.agentCommands.names == ["inherited-agent", "my-program", "other-program"])
        let clone = Ghostty.Config(clone: raw, gustty: config.gustty)
        #expect(clone.gustty.agentCommands == config.gustty.agentCommands)

        let editable = try TemporaryConfig("""
        gustty-agent-command = old-program
        gustty-agent-command =
        gustty-agent-command = "my-program"
        gustty-agent-command = my-program --flag
        """)
        #expect(editable.gustty.agentCommands.names == ["my-program"])
        #expect(editable.errors.count == 1)
        #expect(editable.errors.first?.contains("gustty-agent-command: expected a command name") == true)
        try editable.reload("gustty-agent-command = new-program\n")
        #expect(editable.gustty.agentCommands.names == ["new-program"] && editable.errors.isEmpty)
        try editable.reload("# Removed the registrations\n")
        #expect(editable.gustty.agentCommands.names.isEmpty && editable.errors.isEmpty)
    }

    @MainActor @Test func providerVersionChecksFollowConfigLayersAndReloads() throws {
        let files = try Files()
        let base = try files.write("ghostty", "gustty-codex-version-check = false\n")
        try files.write("gustty", "gustty-codex-version-check = true\nconfig-file = providers\n")
        try files.write("providers", "gustty-claude-version-check = false\n")
        let raw = try #require(ghostty_config_new())
        try GusttyConfigLoader.load(into: raw, overrides: files.overlay,
                                    loadInherited: { ghostty_config_load_file($0, base.path) }, loadArguments: { _ in })
        let config = Ghostty.Config(config: raw, finalize: true)
        #expect(config.errors.isEmpty)
        #expect(config.gustty.versionChecks == .init(codex: true, claude: false))
        let clone = Ghostty.Config(clone: raw, gustty: config.gustty)
        #expect(clone.gustty.versionChecks == config.gustty.versionChecks)

        let editable = try TemporaryConfig("gustty-codex-version-check = false\ngustty-claude-version-check = false\n")
        #expect(editable.gustty.versionChecks == .init(codex: false, claude: false))
        try editable.reload("""
        gustty-codex-version-check = false
        gustty-codex-version-check = invalid
        gustty-claude-version-check = false
        gustty-claude-version-check =
        """)
        #expect(editable.gustty.versionChecks == .init(codex: false, claude: true))
        #expect(editable.errors.count == 1)
        #expect(editable.errors.first?.contains("gustty-codex-version-check: expected true or false") == true)
        try editable.reload("# Overrides removed\n")
        #expect(editable.gustty.versionChecks == .init())
        #expect(editable.errors.isEmpty)
    }

    @Test func optionalOverlayInheritsWithoutCreatingFiles() throws {
        let files = try Files()
        let base = try files.write("ghostty", "font-size = 19\nwindow-save-state = never\n")
        let config = try files.load(base: base)
        defer { ghostty_config_free(config) }
        #expect(number(config, "font-size") == 19)
        #expect(string(config, "window-save-state") == "never")
        #expect(!FileManager.default.fileExists(atPath: files.overlay.path))
        #expect(diagnostics(config).isEmpty)
    }

    @Test func overlayWinsOverInheritedNestedIncludes() throws {
        let files = try Files()
        let original = "config-file = inherited/child\nfont-size = 15\n"
        let base = try files.write("ghostty", original)
        try files.write("inherited/child", "font-size = 17\nconfig-file = grandchild\n")
        try files.write("inherited/grandchild", "font-size = 20\nwindow-save-state = never\n")
        try files.write("gustty", "font-size = 24\nwindow-save-state = always\n")
        let config = try files.load(base: base)
        defer { ghostty_config_free(config) }
        #expect(number(config, "font-size") == 24)
        #expect(string(config, "window-save-state") == "always")
        #expect(try String(contentsOf: base, encoding: .utf8) == original)
        #expect(diagnostics(config).isEmpty)
    }

    @Test func overlayIncludesUseTheirOwnDirectoriesAndLoadAfterParent() throws {
        let files = try Files()
        let base = try files.write("ghostty", "font-size = 15\n")
        try files.write("gustty", "config-file = \"extras/override file\"\nfont-size = 20\n")
        try files.write("extras/override file", "font-size = 26\nconfig-file = ?missing\n")
        let config = try files.load(base: base)
        defer { ghostty_config_free(config) }
        #expect(number(config, "font-size") == 26)
        #expect(diagnostics(config).isEmpty)
    }

    @Test func unrelatedBindingsSurviveWhileMatchingShortcutIsOverridden() throws {
        let files = try Files()
        let base = try files.write("ghostty", """
        keybind = clear
        keybind = ctrl+one=new_tab
        keybind = ctrl+two=new_window
        config-file = extra-bindings
        """)
        try files.write("extra-bindings", "keybind = ctrl+three=close_surface\n")
        try files.write("gustty", "keybind = ctrl+one=toggle_fullscreen\n")
        let config = try files.load(base: base)
        defer { ghostty_config_free(config) }
        #expect(ghostty_config_trigger(config, "new_window", 10).key.unicode == 50)
        #expect(ghostty_config_trigger(config, "close_surface", 13).key.unicode == 51)
        #expect(ghostty_config_trigger(config, "toggle_fullscreen", 17).key.unicode == 49)
        #expect(diagnostics(config).isEmpty)
    }

    @Test func explicitResetAndRemovingOverrideRevealDefaultsAndInheritance() throws {
        let files = try Files()
        let base = try files.write("ghostty", "font-size = 19\n")
        try files.write("gustty", "font-size =\n")
        let reset = try files.load(base: base)
        defer { ghostty_config_free(reset) }
        let defaults = try #require(ghostty_config_new())
        defer { ghostty_config_free(defaults) }
        #expect(number(reset, "font-size") == number(defaults, "font-size"))
        try FileManager.default.removeItem(at: files.overlay)
        let inherited = try files.load(base: base)
        defer { ghostty_config_free(inherited) }
        #expect(number(inherited, "font-size") == 19)
    }

    @Test func finalArgumentLayerWinsWithoutReplayingOldIncludes() throws {
        let files = try Files()
        let base = try files.write("ghostty", "font-size = 15\n")
        try files.write("gustty", "config-file = child\n")
        try files.write("child", "font-size = 20\n")
        let arguments = try files.write("arguments", "font-size = 28\n")
        let config = try files.load(base: base, arguments: arguments)
        defer { ghostty_config_free(config) }
        #expect(number(config, "font-size") == 28)
    }

    @Test func errorsKeepOriginalSourceLocationsAndCyclesAreReported() throws {
        let files = try Files()
        let base = try files.write("ghostty", "")
        try files.write("gustty", "not-a-setting = true\nconfig-file = gustty\n")
        let config = try files.load(base: base)
        defer { ghostty_config_free(config) }
        let errors = diagnostics(config)
        #expect(errors.contains { $0.contains("\(files.overlay.path):1:not-a-setting") })
        #expect(errors.contains { $0.contains("cycle detected") })
    }

    @Test func openingPreferencesCreatesOnlyTheOptionalFileAndPreservesEdits() throws {
        let files = try Files()
        let path = GusttyConfigLoader.overridesURL(environment: [:], home: files.root)
        #expect(path.path == files.root.appendingPathComponent(".config/gustty/config").path)
        #expect(GusttyConfigLoader.overridesURL(environment: ["XDG_CONFIG_HOME": files.root.path]).path
                == files.root.appendingPathComponent("gustty/config").path)
        #expect(GusttyConfigLoader.overridesURL(environment: ["XDG_CONFIG_HOME": "relative"], home: files.root) == path)
        _ = try GusttyConfigLoader.prepareForEditing(at: path)
        try Data("font-size = 22\n".utf8).write(to: path)
        _ = try GusttyConfigLoader.prepareForEditing(at: path)
        #expect(try String(contentsOf: path, encoding: .utf8) == "font-size = 22\n")
    }

    private func number(_ config: ghostty_config_t, _ key: String) -> Float {
        var value: Float = 0
        #expect(ghostty_config_get(config, &value, key, UInt(key.utf8.count)))
        return value
    }

    private func string(_ config: ghostty_config_t, _ key: String) -> String? {
        var value: UnsafePointer<CChar>?
        guard ghostty_config_get(config, &value, key, UInt(key.utf8.count)), let value else { return nil }
        return String(cString: value)
    }

    private func diagnostics(_ config: ghostty_config_t) -> [String] {
        (0..<ghostty_config_diagnostics_count(config)).map { String(cString: ghostty_config_get_diagnostic(config, $0).message) }
    }

    private final class Files {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("gustty-config-tests-\(UUID())")
        var overlay: URL { root.appendingPathComponent("gustty") }
        init() throws { try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true) }
        deinit { try? FileManager.default.removeItem(at: root) }

        @discardableResult func write(_ name: String, _ text: String) throws -> URL {
            let url = root.appendingPathComponent(name)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(text.utf8).write(to: url)
            return url
        }

        func load(base: URL, arguments: URL? = nil) throws -> ghostty_config_t {
            let config = try #require(ghostty_config_new())
            do {
                try GusttyConfigLoader.load(into: config, overrides: overlay,
                                             loadInherited: { ghostty_config_load_file($0, base.path) },
                                             loadArguments: { if let arguments { ghostty_config_load_file($0, arguments.path) } })
                ghostty_config_finalize(config)
                return config
            } catch {
                ghostty_config_free(config)
                throw error
            }
        }
    }
}
