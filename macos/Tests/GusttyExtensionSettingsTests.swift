import Foundation
import GhosttyKit
import Testing
@testable import Ghostty

struct GusttyExtensionSettingsTests {
    @Test func removedConfigOptionExplainsMigrationThroughTheRealParser() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("gustty-config-migration-\(UUID())")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("config")
        try Data("gustty-extension = work=/project/work.gustty\n".utf8).write(to: file)
        let native = try #require(ghostty_config_new())
        ghostty_config_load_file(native, file.path)
        let config = Ghostty.Config(config: native, finalize: true)
        #expect(config.errors.count == 1)
        #expect(config.errors.first?.contains("Install Extension") == true)
        #expect(config.errors.first?.contains("remove this line") == true)
    }
}
