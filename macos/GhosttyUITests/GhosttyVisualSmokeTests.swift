import XCTest

/// A small desktop smoke test with retained images for human/agent review.
/// It runs a fixture program instead of the user's shell startup files.
final class GhosttyVisualSmokeTests: GhosttyCustomConfigCase {
    @MainActor
    func testTerminalTabsSplitsAndPalette() throws {
        let runtime = FileManager.default.temporaryDirectory
            .appendingPathComponent("ghostty-visual-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: runtime, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: runtime) }

        let fixture = runtime.appendingPathComponent("terminal.sh")
        try #"""
        printf '\033[2J\033[H'
        printf '\033[1;36mGhostty visual smoke\033[0m\n\n'
        printf 'READY: isolated terminal fixture\n'
        printf '\033[32mGreen\033[0m  \033[33mYellow\033[0m  \033[35mMagenta\033[0m\n\n'
        while IFS= read -r line; do
            printf 'ECHO: %s\n' "$line"
        done
        """#.write(to: fixture, atomically: true, encoding: .utf8)

        let quotedFixture = "'" + fixture.path.replacingOccurrences(of: "'", with: "'\\''") + "'"
        try updateConfig("""
        command = /bin/sh \(quotedFixture)
        title = Ghostty Visual Smoke
        macos-titlebar-style = tabs
        window-width = 100
        window-height = 28
        window-save-state = never
        confirm-close-surface = false
        shell-integration = none
        cursor-style-blink = false
        font-family = Menlo
        font-size = 14
        background = 151922
        foreground = d6dce8
        window-theme = dark
        """)

        let suite = "com.mitchellh.ghostty.visualtests.\(UUID().uuidString)"
        let app = try ghosttyApplication(defaultsSuite: suite)
        app.launchEnvironment["GHOSTTY_CLEAR_USER_DEFAULTS"] = "1"
        app.launchEnvironment["XDG_CACHE_HOME"] = runtime.appendingPathComponent("cache").path
        app.launchEnvironment["XDG_STATE_HOME"] = runtime.appendingPathComponent("state").path
        defer {
            app.terminate()
            UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite)
        }
        app.launch()

        let window = app.windows.firstMatch
        XCTAssertTrue(window.waitForExistence(timeout: 15))
        XCTAssertEqual(window.title, "Ghostty Visual Smoke")
        let terminal = window.textViews.firstMatch
        XCTAssertTrue(terminal.waitForExistence(timeout: 10))
        waitForText("READY: isolated terminal fixture", in: terminal)
        terminal.typeText("hello-smoke\n")
        waitForText("ECHO: hello-smoke", in: terminal)
        capture(window, named: "01-terminal")

        terminal.typeKey("t", modifierFlags: .command)
        XCTAssertTrue(app.wait(for: \.tabs.count, toEqual: 2, timeout: 10))
        waitForText("READY: isolated terminal fixture", in: window.textViews.firstMatch)
        capture(window, named: "02-tabs")

        window.textViews.firstMatch.typeKey("d", modifierFlags: .command)
        XCTAssertTrue(window.wait(for: \.textViews.count, toEqual: 2, timeout: 10))
        for index in 0..<2 {
            waitForText("READY: isolated terminal fixture", in: window.textViews.element(boundBy: index))
        }
        capture(window, named: "03-split")

        app.typeKey("p", modifierFlags: [.command, .shift])
        let clearScreen = app.buttons.containing(NSPredicate(format: "label CONTAINS[c] 'Clear Screen'")).firstMatch
        XCTAssertTrue(clearScreen.waitForExistence(timeout: 10))
        capture(window, named: "04-command-palette")
        app.typeKey(.escape, modifierFlags: [])
        XCTAssertTrue(clearScreen.waitForNonExistence(timeout: 5))
    }

    @MainActor
    private func waitForText(_ text: String, in element: XCUIElement) {
        let expectation = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "value CONTAINS %@", text),
            object: element
        )
        wait(for: [expectation], timeout: 10)
    }

    @MainActor
    private func capture(_ window: XCUIElement, named name: String) {
        let screenshot = XCTAttachment(screenshot: window.screenshot())
        screenshot.name = name
        screenshot.lifetime = .keepAlways
        add(screenshot)

        let tree = XCTAttachment(string: window.debugDescription)
        tree.name = "\(name)-accessibility"
        tree.lifetime = .keepAlways
        add(tree)
    }
}
