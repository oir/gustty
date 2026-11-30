import AppKit
import Testing
@testable import Ghostty

@MainActor
struct AppIconTests {
    @Test func savedRetiredStylesResetWithoutArtwork() throws {
        let suite = "local.gustty.icon-tests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        for style in ["blueprint", "chalkboard", "glass", "holographic", "microchip", "paper", "retro", "xray", "customStyle", "woodblock"] {
            let saved = try JSONSerialization.data(withJSONObject: [style: [:]])
            defaults.set(saved, forKey: "CustomGhosttyIcon2")
            #expect(defaults.appIcon == nil)
            #expect(defaults.data(forKey: "CustomGhosttyIcon2") == nil)
        }
        defaults.appIcon = .official
        #expect(defaults.appIcon?.image(in: .main) == nil)
    }

    @Test func lightIconIsChosenByItsSettingAndYieldsToACustomImage() throws {
        let config = try TemporaryConfig("gustty-app-icon = light\n")
        #expect(config.errors.isEmpty)
        let icon = try #require(AppIcon(config: config))
        #expect(icon == .light)
        #expect(icon.image(in: .main) != nil)

        let suite = "local.gustty.icon-tests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.appIcon = icon
        #expect(defaults.appIcon == .light)
        #expect(defaults.appIcon?.image(in: .main) != nil)

        // A custom image wins while its file can be read.
        let image = try #require(Bundle.main.image(forResource: "GusttyImage"))
        let data = try #require(image.tiffRepresentation)
        let path = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).tiff")
        try data.write(to: path)
        try config.reload("gustty-app-icon = light\nmacos-icon = custom\nmacos-custom-icon = \(path.path)\n")
        #expect(AppIcon(config: config) == .custom(data))
        try FileManager.default.removeItem(at: path)
        #expect(AppIcon(config: config) == .light)

        for reset in ["system", "flat", ""] {
            try config.reload("gustty-app-icon = light\ngustty-app-icon = \(reset)\n")
            #expect(config.errors.isEmpty)
            #expect(config.gustty.appearance.appIcon == .system)
            #expect(AppIcon(config: config) == nil)
        }
        try config.reload("gustty-app-icon = woodblock\n")
        #expect(config.errors.contains { $0.contains("expected system or light") })
        #expect(AppIcon(config: config) == nil)
    }

    @Test func customImageSurvivesDockPreferencesAndMissingFilesUseDefault() throws {
        let image = try #require(Bundle.main.image(forResource: "GusttyImage"))
        let data = try #require(image.tiffRepresentation)
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let path = directory.appendingPathComponent("custom.tiff")
        try data.write(to: path)
        let config = try TemporaryConfig("macos-icon = custom\nmacos-custom-icon = \(path.path)\n")
        let icon = try #require(AppIcon(config: config))
        #expect(icon == .custom(data))

        let suite = "local.gustty.icon-tests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.appIcon = icon
        try FileManager.default.removeItem(at: path)
        #expect(defaults.appIcon == icon)
        #expect(defaults.appIcon?.image(in: .main) != nil)
        #expect(AppIcon(config: config) == nil)
        defaults.appIcon = nil
        #expect(defaults.appIcon == nil)
    }
}
