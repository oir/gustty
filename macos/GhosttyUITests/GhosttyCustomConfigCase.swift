//
//  GhosttyCustomConfigCase.swift
//  Ghostty
//
//  Created by luca on 16.10.2025.
//

import XCTest

class GhosttyCustomConfigCase: XCTestCase {
    /// UI tests run from Xcode or through an explicit CLI opt-in.
    /// Ordinary CLI test runs continue to skip desktop automation.
    override class var defaultTestSuite: XCTestSuite {
        // https://lldb.llvm.org/cpp_reference/PlatformDarwin_8cpp_source.html#:~:text==%20%22-,IDE_DISABLED_OS_ACTIVITY_DT_MODE

        let environment = ProcessInfo.processInfo.environment
        if environment["IDE_DISABLED_OS_ACTIVITY_DT_MODE"] != nil || environment["GHOSTTY_RUN_UI_TESTS"] == "1" {
            return XCTestSuite(forTestCaseClass: Self.self)
        } else {
            return XCTestSuite(name: "Skipping \(className())")
        }
    }

    static let defaultsSuiteName: String = "GHOSTTY_UI_TESTS"

    private let configFile: URL = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        .appendingPathExtension("ghostty")

    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: configFile)
    }

    func updateConfig(_ newConfig: String) throws {
        try newConfig.write(to: configFile, atomically: true, encoding: .utf8)
    }

    func ghosttyApplication(
        defaultsSuite: String? = GhosttyCustomConfigCase.defaultsSuiteName,
        restoreState: Bool? = false,
        applicationURL: URL? = nil
    ) throws -> XCUIApplication {
        let app: XCUIApplication
        if let applicationURL {
            app = XCUIApplication(url: applicationURL)
        } else {
            app = XCUIApplication()
        }
        // nil observes the system's policy without forcing restoration on or off.
        if let restoreState {
            app.launchArguments.append(contentsOf: ["-ApplePersistenceIgnoreState", restoreState ? "NO" : "YES"])
        }
        app.launchEnvironment["GHOSTTY_CONFIG_PATH"] = configFile.path
        app.launchEnvironment["GHOSTTY_USER_DEFAULTS_SUITE"] = defaultsSuite
        return app
    }
}
