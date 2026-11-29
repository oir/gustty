import AppKit
import GhosttyKit
import SwiftUI
import Testing
@testable import Ghostty

// Keep native config cloning on the app's main thread: Debug libghostty can
// exceed the smaller stacks used by Swift Testing's worker threads.
@MainActor
struct GusttyAppearanceTests {
    @Test func extensionThemeCopiesTheResolvedPaletteAndSharesSidebarColors() throws {
        let files = try Files()
        let palette = (0..<256).map { String(format: "palette = %d=%02x%02x%02x", $0, $0, 255 - $0, ($0 * 17) % 256) }
        let path = try files.write("colors", "background = 112233\nforeground = ddeeff\n" + palette.joined(separator: "\n"))
        // The wrapper and native config are released before the snapshot is read.
        let theme = Ghostty.Config(config: files.load(path)).gusttyTheme
        func rgb(_ color: NSColor) throws -> [Int] {
            let rgb = try #require(color.usingColorSpace(.sRGB))
            return [rgb.redComponent, rgb.greenComponent, rgb.blueComponent].map { Int(($0 * 255).rounded()) }
        }
        #expect(try rgb(theme.background) == [0x11, 0x22, 0x33])
        #expect(try rgb(theme.foreground) == [0xdd, 0xee, 0xff])
        #expect(theme.palette.count == 256)
        for index in 0..<256 {
            #expect(try rgb(theme.palette[index]) == [index, 255 - index, (index * 17) % 256])
        }
        let status = theme.agentStatusColors
        #expect(try rgb(NSColor(status.working)) == rgb(theme.palette[4]))
        #expect(try rgb(NSColor(status.needsInput)) == rgb(theme.palette[3]))
        #expect(try rgb(NSColor(status.done)) == rgb(theme.palette[2]))
    }

    @Test func themeReplayKeepsAppSettingsAndValidationErrors() throws {
        let files = try Files()
        let dark = try files.write("dark-theme", "background = 112233\n")
        let light = try files.write("light-theme", "background = eeeeee\n")
        let path = try files.write("settings", """
        theme = dark:\(dark.path),light:\(light.path)
        gustty-agent-icon = color
        gustty-agent-label = provider
        gustty-agent-show-folder = false
        gustty-sidebar-width = 264
        gustty-sidebar-width = invalid
        unknown-terminal-key = value
        gustty-agent-sort = fixed
        gustty-agent-status-display = both
        gustty-agent-notify-needs-input = persistent
        gustty-agent-notify-done = temporary
        gustty-agent-sound-needs-input = default
        gustty-agent-sound-done = default
        gustty-agent-density = compact
        """)
        let config = files.load(path, finalize: false)
        defer { ghostty_config_free(config) }
        let app = GusttyConfig(diagnostics: diagnostics(config))
        ghostty_config_finalize(config)
        let replayed = diagnostics(config)
        #expect(replayed.contains("gustty-agent-icon: unknown field"))
        #expect(app.appearance == GusttyAppearance(agentIcon: .color, agentLabel: .provider,
                                                   showFolder: false, sidebarWidth: 264, agentSort: .fixed,
                                                   statusDisplay: .both, agentDensity: .compact))
        #expect(app.notifications == GusttyAgentNotificationSettings(needsInput: .persistent, done: .temporary,
                                                                      needsInputSound: .default, doneSound: .default))
        let errors = app.errors(in: replayed)
        #expect(errors.count == 2)
        #expect(errors.contains("unknown-terminal-key: unknown field"))
        #expect(errors.contains { $0.contains("\(path.path):6:gustty-sidebar-width: expected") })
        try FileManager.default.removeItem(at: path)
        let clone = try #require(ghostty_config_clone(config))
        defer { ghostty_config_free(clone) }
        #expect(app.errors(in: diagnostics(clone)) == errors)
    }

    @Test func notificationPoliciesFollowIncludesValidateValuesAndKeepUnknownKeysVisible() throws {
        let files = try Files()
        let path = try files.write("settings", "gustty-agent-notify-needs-input = off\nconfig-file = included\n")
        for choice in ["temporary", "persistent", "off"] {
            try files.write("included", """
            gustty-agent-notify-needs-input = "\(choice)"
            gustty-agent-notify-done = "\(choice)"
            gustty-agent-notify-needs-input = invalid
            gustty-agent-notify-done
            gustty-agent-notify-typo = off
            """)
            let config = files.load(path)
            defer { ghostty_config_free(config) }
            let app = GusttyConfig(diagnostics: diagnostics(config))
            #expect(app.notifications.needsInput.rawValue == choice)
            #expect(app.notifications.done.rawValue == choice)
            let errors = app.errors(in: diagnostics(config))
            #expect(errors.count == 3)
            #expect(errors.contains { $0.contains("included:3:gustty-agent-notify-needs-input: expected temporary, persistent, or off") })
            #expect(errors.contains { $0.contains("included:4:gustty-agent-notify-done: expected temporary, persistent, or off") })
            #expect(errors.contains { $0.contains("gustty-agent-notify-typo: unknown field") })
        }
    }

    @Test func soundPreferencesUseNativeIncludesAndDoNotHideInvalidOrUnknownSettings() throws {
        let files = try Files()
        let path = try files.write("settings", "gustty-agent-sound-needs-input = off\nconfig-file = included\n")
        for choice in ["default", "tink", "off"] {
            try files.write("included", """
            gustty-agent-sound-needs-input = "\(choice)"
            gustty-agent-sound-done = "\(choice)"
            gustty-agent-sound-needs-input = custom.wav
            gustty-agent-sound-done
            gustty-agent-sound-typo = default
            """)
            let config = files.load(path)
            defer { ghostty_config_free(config) }
            let app = GusttyConfig(diagnostics: diagnostics(config))
            #expect(app.notifications.needsInputSound.rawValue == choice)
            #expect(app.notifications.doneSound.rawValue == choice)
            let errors = app.errors(in: diagnostics(config))
            #expect(errors.count == 3)
            #expect(errors.contains { $0.contains("included:3:gustty-agent-sound-needs-input: expected default, tink, or off") })
            #expect(errors.contains { $0.contains("included:4:gustty-agent-sound-done: expected default, tink, or off") })
            #expect(errors.contains { $0.contains("gustty-agent-sound-typo: unknown field") })
        }
    }

    @Test func replayFilteringDoesNotHideUnownedOccurrences() throws {
        let files = try Files()
        let path = try files.write("settings", "gustty-agent-icon = color\n")
        let config = files.load(path, finalize: false)
        defer { ghostty_config_free(config) }
        let original = diagnostics(config)
        let app = GusttyConfig(diagnostics: original)
        let unowned = "gustty-agent-icon: unknown field"
        // A direct CLI occurrence must remain visible, before or after replay.
        #expect(app.errors(in: [unowned] + original) == [unowned])
        #expect(app.errors(in: [unowned, unowned]) == [unowned])
        #expect(GusttyConfig().errors(in: [unowned]) == [unowned])
    }

    @Test func mixedSettingsUseOriginalPathsAndNativeParsing() throws {
        let files = try Files()
        let path = try files.write("settings", """
        \u{FEFF}# App and terminal settings share a file.
        gustty-agent-icon = "color"
        gustty-agent-label = provider
        gustty-agent-show-folder = false
        gustty-sidebar-width = 264.5
        font-size = 19
        background-image = images/background.png
        """)
        let config = files.load(path)
        defer { ghostty_config_free(config) }
        let app = GusttyConfig(diagnostics: diagnostics(config))
        #expect(app.appearance == GusttyAppearance(agentIcon: .color, agentLabel: .provider,
                                                   showFolder: false, sidebarWidth: 264.5))
        #expect(app.errors(in: diagnostics(config)).isEmpty)
        var font: Float = 0
        #expect(ghostty_config_get(config, &font, "font-size", 9))
        #expect(font == 19)
        var image = ghostty_config_path_s()
        #expect(ghostty_config_get(config, &image, "background-image", 16))
        #expect(String(cString: image.path) == files.root.appendingPathComponent("images/background.png").path)
    }

    @Test func inheritedIncludesOverlayAndArgumentFilesRetainLoadOrder() throws {
        let files = try Files()
        let base = try files.write("base", "gustty-sidebar-width = 200\nconfig-file = inherited\n")
        try files.write("inherited", "gustty-sidebar-width = 210\ngustty-agent-icon = color\n")
        let overlay = try files.write("overlay", "gustty-sidebar-width = 220\nconfig-file = nested/child\n")
        try files.write("nested/child", "gustty-sidebar-width = 230\nconfig-file = grandchild\n")
        try files.write("nested/grandchild", "gustty-sidebar-width = 240\n")
        let arguments = try files.write("arguments", "gustty-sidebar-width = 250\n")
        let config = try #require(ghostty_config_new())
        defer { ghostty_config_free(config) }
        try GusttyConfigLoader.load(into: config, overrides: overlay,
                                     loadInherited: { ghostty_config_load_file($0, base.path) },
                                     loadArguments: { ghostty_config_load_file($0, arguments.path) })
        ghostty_config_finalize(config)
        let app = GusttyConfig(diagnostics: diagnostics(config))
        #expect(app.appearance.sidebarWidth == 250)
        #expect(app.appearance.agentIcon == .color)
        #expect(app.errors(in: diagnostics(config)).isEmpty)
    }

    @Test func agentSortLoadsFromIncludesAndRetainsValidValuesOnErrors() throws {
        let files = try Files()
        let path = try files.write("settings", "gustty-agent-sort = fixed\nconfig-file = included\n")
        try files.write("included", "gustty-agent-sort = priority\ngustty-agent-sort = recent\n")
        let config = files.load(path)
        defer { ghostty_config_free(config) }
        let app = GusttyConfig(diagnostics: diagnostics(config))
        #expect(app.appearance.agentSort == .priority)
        let errors = app.errors(in: diagnostics(config))
        #expect(errors.count == 1)
        #expect(errors.first?.contains("included:2:gustty-agent-sort: expected fixed or priority") == true)
    }

    @Test func statusDisplayIncludesValidateModesWithoutHidingErrors() throws {
        let files = try Files()
        let path = try files.write("settings", "gustty-agent-status-display = text\nconfig-file = included\n")
        for choice in ["icons", "text", "both"] {
            try files.write("included", """
            gustty-agent-status-display = "\(choice)"
            gustty-agent-status-display = hidden
            gustty-agent-status-display-typo = icons
            """)
            let config = files.load(path)
            defer { ghostty_config_free(config) }
            let app = GusttyConfig(diagnostics: diagnostics(config))
            #expect(app.appearance.statusDisplay.rawValue == choice)
            let errors = app.errors(in: diagnostics(config))
            #expect(errors.count == 2)
            #expect(errors.contains { $0.contains("included:2:gustty-agent-status-display: expected icons, text, or both") })
            #expect(errors.contains { $0.contains("gustty-agent-status-display-typo: unknown field") })
        }
    }

    @Test func densityIncludesValidateModesWithoutHidingErrors() throws {
        let files = try Files()
        let path = try files.write("settings", "gustty-agent-density = tight\nconfig-file = included\n")
        for choice in ["comfortable", "tight", "compact"] {
            try files.write("included", """
            gustty-agent-density = "\(choice)"
            gustty-agent-density = dense
            gustty-agent-density
            gustty-agent-density-typo = compact
            """)
            let config = files.load(path)
            defer { ghostty_config_free(config) }
            let app = GusttyConfig(diagnostics: diagnostics(config))
            #expect(app.appearance.agentDensity.rawValue == choice)
            let errors = app.errors(in: diagnostics(config))
            #expect(errors.count == 3)
            #expect(errors.contains { $0.contains("included:2:gustty-agent-density: expected comfortable, tight, or compact") })
            #expect(errors.contains { $0.contains("included:3:gustty-agent-density: expected comfortable, tight, or compact") })
            #expect(errors.contains { $0.contains("gustty-agent-density-typo: unknown field") })
        }
    }

    @Test func includesFollowNativeQueueOrderAndResetSemantics() throws {
        let files = try Files()
        let path = try files.write("root", "config-file = first\nconfig-file = second\n")
        try files.write("first", "gustty-sidebar-width = 200\nconfig-file = third\n")
        try files.write("second", "gustty-sidebar-width = 240\n")
        try files.write("third", "gustty-sidebar-width = 280\n")
        let config = files.load(path)
        defer { ghostty_config_free(config) }
        #expect(GusttyConfig(diagnostics: diagnostics(config)).appearance.sidebarWidth == 280)
        try files.write("root", "config-file = missing\nconfig-file =\nconfig-file = ?optional\ngustty-agent-icon = none\n")
        let reset = files.load(path)
        defer { ghostty_config_free(reset) }
        let app = GusttyConfig(diagnostics: diagnostics(reset))
        #expect(app.appearance.agentIcon == .none)
        #expect(app.errors(in: diagnostics(reset)).isEmpty)
    }

    @Test func emptyValuesAndRemovalRestoreDefaults() throws {
        let files = try Files()
        let path = try files.write("settings", """
        gustty-agent-icon = none
        gustty-agent-label = provider
        gustty-agent-show-folder = false
        gustty-sidebar-width = 300
        gustty-agent-sort = fixed
        gustty-agent-status-display = text
        gustty-agent-density = compact
        gustty-agent-notify-needs-input = off
        gustty-agent-notify-done = persistent
        gustty-agent-sound-needs-input = off
        gustty-agent-sound-done = default
        gustty-agent-icon =
        gustty-agent-label =
        gustty-agent-show-folder =
        gustty-sidebar-width =
        gustty-agent-sort =
        gustty-agent-status-display =
        gustty-agent-density =
        gustty-agent-notify-needs-input =
        gustty-agent-notify-done =
        gustty-agent-sound-needs-input =
        gustty-agent-sound-done =
        """)
        let reset = files.load(path)
        defer { ghostty_config_free(reset) }
        #expect(GusttyConfig(diagnostics: diagnostics(reset)).appearance == GusttyAppearance())
        #expect(GusttyAppearance().agentIcon == .color)
        #expect(GusttyAppearance().agentDensity == .comfortable)
        #expect(GusttyConfig(diagnostics: diagnostics(reset)).notifications == GusttyAgentNotificationSettings())
        #expect(GusttyConfig(diagnostics: diagnostics(reset)).notifications.needsInput == .persistent)
        #expect(GusttyConfig(diagnostics: diagnostics(reset)).notifications.done == .temporary)
        #expect(GusttyConfig(diagnostics: diagnostics(reset)).notifications.needsInputSound == .default)
        #expect(GusttyConfig(diagnostics: diagnostics(reset)).notifications.doneSound == .tink)
        try files.write("settings", "# No app overrides\nfont-size = 20\n")
        let removed = files.load(path)
        defer { ghostty_config_free(removed) }
        #expect(GusttyConfig(diagnostics: diagnostics(removed)).appearance == GusttyAppearance())
        #expect(GusttyConfig(diagnostics: diagnostics(removed)).notifications == GusttyAgentNotificationSettings())
    }

    @Test func badValuesKeepEarlierValuesAndUnrelatedErrors() throws {
        let files = try Files()
        let path = try files.write("config:with:colons", """
        gustty-sidebar-width = 240
        gustty-sidebar-width = nan
        gustty-agent-icon = sparkle
        gustty-agent-label =
        gustty-agent-label = unexpected
        gustty-agent-show-folder = perhaps
        gustty-agent-typo = false
        font-size = invalid
        config-file = missing
        """)
        let config = files.load(path)
        defer { ghostty_config_free(config) }
        let app = GusttyConfig(diagnostics: diagnostics(config))
        #expect(app.appearance.sidebarWidth == 240)
        #expect(app.appearance.agentIcon == .color)
        let errors = app.errors(in: diagnostics(config))
        #expect(errors.count == 7)
        #expect(errors.contains { $0.contains("\(path.path):2:gustty-sidebar-width: expected") })
        #expect(errors.contains { $0.contains("gustty-agent-typo: unknown field") })
        #expect(errors.contains { $0.contains("font-size:") })
        #expect(errors.contains { $0.contains("error opening config-file") })
    }

    @Test func commentsBooleanFormsAndMissingValuesMatchScalarRules() throws {
        let files = try Files()
        let path = try files.write("settings", """
        # gustty-agent-icon = color
        gustty-agent-show-folder = 0
        gustty-agent-show-folder
        gustty-agent-icon
        gustty-sidebar-width = 240 # inline comments are values in Ghostty
        """)
        let config = files.load(path)
        defer { ghostty_config_free(config) }
        let app = GusttyConfig(diagnostics: diagnostics(config))
        #expect(app.appearance.showFolder)
        #expect(app.appearance.sidebarWidth == 180)
        #expect(app.errors(in: diagnostics(config)).count == 2)
    }

    @Test func nativeCyclesAndUnknownDiagnosticFormatsRemainErrors() throws {
        let files = try Files()
        let path = try files.write("cycle", "gustty-agent-icon = none\nconfig-file = cycle\n")
        let config = files.load(path)
        defer { ghostty_config_free(config) }
        let raw = diagnostics(config) + ["unexpected-format:gustty-agent-icon: unknown field"]
        let app = GusttyConfig(diagnostics: raw)
        #expect(app.appearance.agentIcon == .none)
        #expect(app.errors(in: raw).contains { $0.contains("cycle detected") })
        #expect(app.errors(in: raw).contains("unexpected-format:gustty-agent-icon: unknown field"))
    }

    @Test func disappearingOrChangedSourcesDoNotSilentlyHideErrors() throws {
        let files = try Files()
        let path = try files.write("settings", "gustty-agent-icon = none\n")
        let config = files.load(path)
        defer { ghostty_config_free(config) }
        let raw = diagnostics(config)
        try files.write("settings", "font-size = 20\n")
        let changed = GusttyConfig(diagnostics: raw)
        #expect(changed.appearance.agentIcon == .color)
        #expect(changed.errors(in: raw).first?.contains("source changed") == true)
        try FileManager.default.removeItem(at: path)
        #expect(GusttyConfig(diagnostics: raw).errors(in: raw).first?.contains("could not read") == true)
    }

    @Test func loadedSnapshotSurvivesSourceEditsAndNativeCloning() throws {
        let files = try Files()
        let path = try files.write("settings", "gustty-agent-icon = color\ngustty-sidebar-width = 240\n")
        let config = files.load(path)
        defer { ghostty_config_free(config) }
        var reads = 0
        let app = GusttyConfig(diagnostics: diagnostics(config), readFile: {
            reads += 1
            return try String(contentsOfFile: $0, encoding: .utf8)
        })
        #expect(reads == 1)
        try FileManager.default.removeItem(at: path)
        let clone = try #require(ghostty_config_clone(config))
        defer { ghostty_config_free(clone) }
        #expect(app.appearance.agentIcon == .color)
        #expect(app.errors(in: diagnostics(clone)).isEmpty)
    }

    private func diagnostics(_ config: ghostty_config_t) -> [String] {
        (0..<ghostty_config_diagnostics_count(config)).map { String(cString: ghostty_config_get_diagnostic(config, $0).message) }
    }

    private final class Files {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("gustty-appearance-\(UUID())")
        init() throws { try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true) }
        deinit { try? FileManager.default.removeItem(at: root) }

        @discardableResult func write(_ name: String, _ text: String) throws -> URL {
            let path = root.appendingPathComponent(name)
            try FileManager.default.createDirectory(at: path.deletingLastPathComponent(), withIntermediateDirectories: true)
            try text.write(to: path, atomically: true, encoding: .utf8)
            return path
        }

        func load(_ path: URL, finalize: Bool = true) -> ghostty_config_t {
            let config = ghostty_config_new()!
            ghostty_config_load_file(config, path.path)
            ghostty_config_load_recursive_files(config)
            if finalize { ghostty_config_finalize(config) }
            return config
        }
    }
}
