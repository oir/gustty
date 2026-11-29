import XCTest

extension GhosttyCustomConfigCase {
    @MainActor
    func gusttyLayoutFixture(confirmClose: Bool, undoTimeout: Int = 5) throws -> GusttyUITestFixture {
        let context = try gusttyFixture("layout")
        let runtime = context.runtime
        let fixture = runtime.appendingPathComponent("echo.sh")
        try #"""
        printf '%s' "$$" > "$GUSTTY_TERMINAL_ID.pid"
        printf '\033]7;file://localhost%s\007' "$(pwd -P)"
        printf 'READY ID=%s PID=%s\n' "$GUSTTY_TERMINAL_ID" "$$"
        while IFS= read -r line; do printf 'ECHO: %s\n' "$line"; done
        """#.write(to: fixture, atomically: true, encoding: .utf8)
        let quoted = "'" + fixture.path.replacingOccurrences(of: "'", with: "'\\''") + "'"
        try updateConfig("""
        command = /bin/sh \(quoted)
        working-directory = \(runtime.path)
        title = Gustty Layout Fixture
        macos-titlebar-style = tabs
        window-save-state = never
        quit-after-last-window-closed = false
        confirm-close-surface = \(confirmClose ? "true" : "false")
        undo-timeout = \(undoTimeout)s
        shell-integration = none
        cursor-style-blink = false
        window-width = 110
        window-height = 30
        """)
        let app = context.app
        app.launch()
        XCTAssertTrue(app.windows.firstMatch.waitForExistence(timeout: 15))
        gusttyWaitForText("READY ID=", in: app.windows.firstMatch.textViews.firstMatch)
        return context
    }

    @MainActor
    func gusttyWaitForText(_ text: String, in element: XCUIElement) {
        let predicate = NSPredicate { _, _ in (element.value as? String ?? "").contains(text) }
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: predicate, object: nil)], timeout: 10), .completed)
    }

    @MainActor
    func gusttyCapture(_ window: XCUIElement, _ name: String) {
        let attachment = XCTAttachment(screenshot: window.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    @MainActor
    func gusttyWaitForClosed(_ group: String, _ id: String, _ fixture: GusttyUITestFixture) throws {
        for _ in 0..<100 {
            let response = try gusttyCLI(fixture.binary, fixture.socket, [group, "list"])
            if !(response[group] as? [[String: Any]] ?? []).contains(where: { $0["id"] as? String == id }) { return }
            Thread.sleep(forTimeInterval: 0.02)
        }
        XCTFail("\(group) still contains closed target \(id)")
    }
}
