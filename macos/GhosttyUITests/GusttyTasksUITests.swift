import XCTest

final class GusttyTasksUITests: GhosttyCustomConfigCase {
    @MainActor
    func testTaskEditsShareDataAcrossNativePanesWithoutStealingFocus() throws {
        let context = try gusttyFixture("tasks")
        let binary = context.binary, socket = context.socket, runtime = context.runtime
        let shell = runtime.appendingPathComponent("terminal.sh"), starts = runtime.appendingPathComponent("shell-starts")
        try #"""
        printf '%s\n' "$GUSTTY_TERMINAL_ID" >> "$1"
        printf '\033[2J\033[HREADY id=%s\n' "$GUSTTY_TERMINAL_ID"
        while IFS= read -r line; do printf 'ECHO: %s\n' "$line"; done
        """#.write(to: shell, atomically: true, encoding: .utf8)
        func quote(_ url: URL) -> String { "'" + url.path.replacingOccurrences(of: "'", with: "'\\''") + "'" }
        try updateConfig("""
        command = /bin/sh \(quote(shell)) \(quote(starts))
        working-directory = \(runtime.path)
        macos-titlebar-style = tabs
        window-save-state = never
        confirm-close-surface = false
        shell-integration = none
        cursor-style-blink = false
        window-width = 130
        window-height = 36
        """)
        let app = context.app
        app.launch()
        var window = app.windows.firstMatch
        XCTAssertTrue(window.waitForExistence(timeout: 15))
        waitForText("READY id=", in: window.textViews.firstMatch)
        let original = try XCTUnwrap(paneList(binary, socket).first)
        let terminal = try XCTUnwrap(original["id"] as? String)
        app.typeText("preserve-")
        window.buttons["gustty-new-tasks"].click()
        window = app.windows.firstMatch
        XCTAssertTrue(window.staticTexts["gustty-tasks-empty"].waitForExistence(timeout: 10))
        let first = try XCTUnwrap(paneList(binary, socket).first { $0["kind"] as? String == "tasks" }?["id"] as? String)
        XCTAssertTrue(window.tabs.allElementsBoundByIndex.map(\.title).contains("Tasks"))

        // A shared-data update must not steal the task field's native editor.
        let draft = window.textFields["gustty-tasks-draft"]
        draft.click()
        app.typeText("Draft")
        try assertFocus(first, binary, socket)
        let added = try gusttyCLI(binary, socket, ["tasks", "add", "From CLI"])
        let cliTask = try XCTUnwrap((added["task"] as? [String: Any])?["id"] as? String)
        try assertFocus(first, binary, socket)
        app.typeText(" after update\n")
        let typed = try waitForTask("Draft after update", binary, socket)
        XCTAssertEqual(draft.value as? String, "")
        waitForTaskRow(cliTask, complete: false, in: window)
        capture(window, named: "tasks-01-ui-and-cli-additions")

        _ = try gusttyCLI(binary, socket, ["panes", "focus", terminal])
        window = app.windows.firstMatch
        app.typeText("focus\n")
        waitForText("ECHO: preserve-focus", in: window.textViews.firstMatch)
        let split = try gusttyCLI(binary, socket, ["panes", "split-tasks", terminal, "right"])
        let second = try XCTUnwrap((split["pane"] as? [String: Any])?["id"] as? String)
        let agenda = try gusttyCLI(binary, socket, ["panes", "split-agenda", second, "down"])
        let agendaID = try XCTUnwrap((agenda["pane"] as? [String: Any])?["id"] as? String)
        _ = try gusttyCLI(binary, socket, ["panes", "focus", second])
        window.textFields["gustty-tasks-draft"].click()
        app.typeText("Second pane draft")
        _ = try gusttyCLI(binary, socket, ["panes", "focus", terminal])
        app.typeText("safe-")
        _ = try gusttyCLI(binary, socket, ["tasks", "complete", cliTask])
        _ = try gusttyCLI(binary, socket, ["tasks", "complete", cliTask])
        _ = try gusttyCLI(binary, socket, ["tasks", "add", "   "], expectedExit: 1)
        _ = try gusttyCLI(binary, socket, ["tasks", "complete", UUID().uuidString], expectedExit: 1)
        _ = try gusttyCLI(binary, socket, ["panes", "split-tasks", UUID().uuidString, "right"], expectedExit: 1)
        try assertFocus(terminal, binary, socket)
        app.typeText("after-updates\n")
        waitForText("ECHO: safe-after-updates", in: window.textViews.firstMatch)
        waitForTaskRow(cliTask, complete: true, in: window)
        window.buttons["gustty-task-\(typed)"].click()
        XCTAssertEqual(try tasks(binary, socket).first { $0["id"] as? String == typed }?["isComplete"] as? Bool, true)
        XCTAssertTrue(window.staticTexts["gustty-agenda-heading"].isHittable)
        XCTAssertEqual(window.textFields["gustty-tasks-draft"].value as? String, "Second pane draft")
        capture(window, named: "tasks-02-shared-edits-beside-agenda-and-terminal")

        // The other copy shares task data, but not the unsubmitted draft.
        _ = try gusttyCLI(binary, socket, ["panes", "focus", first])
        window = app.windows.firstMatch
        waitForTaskRow(typed, complete: true, in: window)
        XCTAssertEqual(window.textFields["gustty-tasks-draft"].value as? String, "")
        window.buttons["gustty-task-\(cliTask)"].click()
        waitForTaskRow(cliTask, complete: false, in: window)
        XCTAssertEqual(try tasks(binary, socket).first { $0["id"] as? String == cliTask }?["isComplete"] as? Bool, false)
        capture(window, named: "tasks-03-independent-draft-shared-completion")

        // Native New Tab still creates a shell, even from a task text field.
        window.textFields["gustty-tasks-draft"].click()
        app.typeKey("t", modifierFlags: .command)
        window = app.windows.firstMatch
        waitForText("READY id=", in: window.textViews.firstMatch)
        let extra = try XCTUnwrap(paneList(binary, socket).first {
            $0["kind"] as? String == "terminal" && $0["id"] as? String != terminal
        }?["id"] as? String)
        app.typeKey("w", modifierFlags: .command)
        try waitForRemoval(extra, binary, socket)

        for id in [first, second] {
            _ = try gusttyCLI(binary, socket, ["panes", "close", id])
            try waitForRemoval(id, binary, socket)
        }
        XCTAssertFalse(try paneList(binary, socket).contains { $0["kind"] as? String == "tasks" })
        XCTAssertEqual(try tasks(binary, socket).count, 2)
        _ = try gusttyCLI(binary, socket, ["tasks", "reopen", typed])
        let created = try gusttyCLI(binary, socket, ["windows", "create"])
        let windowID = try XCTUnwrap((created["window"] as? [String: Any])?["id"] as? String)
        let reopened = try gusttyCLI(binary, socket, ["panes", "add-tasks", windowID])
        let reopenedID = try XCTUnwrap((reopened["pane"] as? [String: Any])?["id"] as? String)
        XCTAssertNotEqual(reopenedID, first)
        window = app.windows.firstMatch
        waitForTaskRow(typed, complete: false, in: window)
        waitForTaskRow(cliTask, complete: false, in: window)
        _ = try gusttyCLI(binary, socket, ["panes", "focus", first], expectedExit: 1)
        try assertFocus(reopenedID, binary, socket)
        XCTAssertEqual(try String(contentsOf: starts, encoding: .utf8).split(separator: "\n").count, 3)
        capture(window, named: "tasks-04-data-survives-pane-recreation")
        _ = try gusttyCLI(binary, socket, ["panes", "close", reopenedID])
        _ = try gusttyCLI(binary, socket, ["panes", "close", agendaID])
        _ = try gusttyCLI(binary, socket, ["panes", "focus", terminal])
        window = app.windows.firstMatch
        app.typeText("still-alive\n")
        waitForText("ECHO: still-alive", in: window.textViews.firstMatch)
    }

    private func tasks(_ binary: URL, _ socket: String) throws -> [[String: Any]] {
        try XCTUnwrap(gusttyCLI(binary, socket, ["tasks", "list"])["tasks"] as? [[String: Any]])
    }

    private func paneList(_ binary: URL, _ socket: String) throws -> [[String: Any]] {
        try XCTUnwrap(gusttyCLI(binary, socket, ["panes", "list"])["panes"] as? [[String: Any]])
    }

    private func waitForTask(_ title: String, _ binary: URL, _ socket: String) throws -> String {
        for _ in 0..<50 {
            if let id = try tasks(binary, socket).first(where: { $0["title"] as? String == title })?["id"] as? String { return id }
            Thread.sleep(forTimeInterval: 0.1)
        }
        throw NSError(domain: "GusttyTasksUITests", code: 1, userInfo: [NSLocalizedDescriptionKey: "Task was not added: \(title)"])
    }

    @MainActor private func waitForTaskRow(_ id: String, complete: Bool, in window: XCUIElement) {
        let row = window.buttons["gustty-task-\(id)"]
        XCTAssertTrue(row.waitForExistence(timeout: 10))
        let expected = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", complete ? "Complete" : "Open"), object: row)
        wait(for: [expected], timeout: 5)
        XCTAssertTrue(row.isHittable)
    }

    private func assertFocus(_ id: String, _ binary: URL, _ socket: String) throws {
        let response = try gusttyCLI(binary, socket, ["panes", "inspect", id])
        XCTAssertEqual((response["pane"] as? [String: Any])?["isFocused"] as? Bool, true)
    }

    private func waitForRemoval(_ id: String, _ binary: URL, _ socket: String) throws {
        for _ in 0..<50 {
            let panes = try XCTUnwrap(gusttyCLI(binary, socket, ["panes", "list"])["panes"] as? [[String: Any]])
            if !panes.contains(where: { $0["id"] as? String == id }) { return }
            Thread.sleep(forTimeInterval: 0.1)
        }
        XCTFail("Closed agenda is still registered: \(id)")
    }

    @MainActor private func waitForText(_ text: String, in element: XCUIElement) {
        let expected = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value CONTAINS %@", text), object: element)
        wait(for: [expected], timeout: 10)
    }

    @MainActor private func capture(_ window: XCUIElement, named name: String) {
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
