import XCTest

final class GusttyUtilityUITests: GhosttyCustomConfigCase {
    @MainActor
    func testNativeUtilityUsesTabsWithoutStartingATerminal() throws {
        let context = try gusttyFixture("utility")
        let binary = context.binary, socket = context.socket, runtime = context.runtime
        let shell = runtime.appendingPathComponent("terminal.sh")
        let starts = runtime.appendingPathComponent("shell-starts")
        try #"""
        printf '%s\n' "$GUSTTY_TERMINAL_ID" >> "$1"
        printf '\033[2J\033[HREADY pid=%s id=%s\n' "$$" "$GUSTTY_TERMINAL_ID"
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
        window-width = 100
        window-height = 28
        """)
        let app = context.app
        app.launch()
        var window = app.windows.firstMatch
        XCTAssertTrue(window.waitForExistence(timeout: 15))
        waitForText("READY pid=", in: window.textViews.firstMatch)
        let original = try XCTUnwrap(terminalList(binary, socket).first)
        let terminal = try XCTUnwrap(original["id"] as? String)
        let windowID = try XCTUnwrap(original["windowID"] as? String)
        let ready = try readyLine(window.textViews.firstMatch)
        app.typeText("preserve-")

        // Create through UI; the shared CLI reports a utility, never a terminal.
        window.buttons["gustty-new-agenda"].click()
        window = app.windows.firstMatch
        waitForUtility(in: window)
        let listed = try paneList(binary, socket)
        let utilityInfo = try XCTUnwrap(listed.first { $0["kind"] as? String == "agenda" })
        let utility = try XCTUnwrap(utilityInfo["id"] as? String)
        let utilityTab = try XCTUnwrap(utilityInfo["tabID"] as? String)
        try waitForFocus(utility, binary, socket)
        XCTAssertEqual(utilityInfo["windowID"] as? String, windowID)
        XCTAssertEqual(Set(listed.compactMap { $0["id"] as? String }), [terminal, utility])
        XCTAssertEqual(try terminalList(binary, socket).count, 1)
        XCTAssertEqual(try shellStarts(starts), [terminal])
        XCTAssertEqual(window.textViews.count, 0)
        capture(window, named: "utility-01-native-content")

        _ = try gusttyCLI(binary, socket, ["panes", "focus", terminal])
        window = app.windows.firstMatch
        waitForText(ready, in: window.textViews.firstMatch)
        _ = try gusttyCLI(binary, socket, ["panes", "inspect", utility])
        try waitForFocus(terminal, binary, socket)
        app.typeText("focus\n")
        waitForText("ECHO: preserve-focus", in: window.textViews.firstMatch)
        _ = try gusttyCLI(binary, socket, ["panes", "focus", utility])
        window = app.windows.firstMatch
        waitForUtility(in: window)

        // Native New Tab while a utility is focused must create an ordinary shell.
        app.typeKey("t", modifierFlags: .command)
        window = app.windows.firstMatch
        waitForText("READY pid=", in: window.textViews.firstMatch)
        let second = try XCTUnwrap(terminalList(binary, socket).first { $0["id"] as? String != terminal }?["id"] as? String)
        XCTAssertEqual(Set(try shellStarts(starts)), [terminal, second])
        XCTAssertTrue(window.wait(for: \.tabs.count, toEqual: 3, timeout: 5))
        XCTAssertTrue(window.tabs.allElementsBoundByIndex.map(\.title).contains("Agenda"))
        capture(window, named: "utility-02-normal-native-tabs")

        _ = try gusttyCLI(binary, socket, ["panes", "focus", utility])
        window = app.windows.firstMatch
        waitForUtility(in: window)
        let before = window.frame
        // Use straight edges to avoid rounded corners. Resize vertically from
        // the top because a bottom-aligned window can trigger the hidden Dock.
        let rightEdge = window.coordinate(withNormalizedOffset: CGVector(dx: 1, dy: 0.5))
            .withOffset(CGVector(dx: -1, dy: 0))
        rightEdge.click(forDuration: 0.2, thenDragTo: rightEdge.withOffset(CGVector(dx: -100, dy: 0)))
        let afterWidthDrag = window.frame
        let topEdge = window.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0))
            .withOffset(CGVector(dx: 0, dy: 1))
        topEdge.click(forDuration: 0.2, thenDragTo: topEdge.withOffset(CGVector(dx: 0, dy: 60)))
        let resized = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            window.frame.width < before.width - 40 && window.frame.height < before.height - 20
        }, object: nil)
        let resizeResult = XCTWaiter.wait(for: [resized], timeout: 5)
        if resizeResult != .completed {
            capture(window, named: "utility-resize-failure")
        }
        XCTAssertEqual(resizeResult, .completed,
                       "Utility window must shrink by more than 40pt horizontally and 20pt vertically. " +
                       "Before: \(before); after right-edge drag: \(afterWidthDrag); after top-edge drag: \(window.frame)")
        XCTAssertTrue(window.staticTexts["gustty-agenda-heading"].isHittable)
        XCTAssertEqual(try paneList(binary, socket).first { $0["id"] as? String == utility }?["tabID"] as? String, utilityTab)
        capture(window, named: "utility-03-resized-native-content")

        // Switching windows returns to the utility without starting a replacement shell.
        let created = try gusttyCLI(binary, socket, ["windows", "create"])
        let otherWindowID = try XCTUnwrap((created["window"] as? [String: Any])?["id"] as? String)
        window = app.windows.firstMatch
        waitForText("READY pid=", in: window.textViews.firstMatch)
        let otherTerminal = try XCTUnwrap(terminalList(binary, socket).first { $0["windowID"] as? String == otherWindowID }?["id"] as? String)
        _ = try gusttyCLI(binary, socket, ["windows", "focus", windowID])
        window = app.windows.firstMatch
        waitForUtility(in: window)
        try waitForFocus(utility, binary, socket)
        XCTAssertEqual(Set(try shellStarts(starts)), [terminal, second, otherTerminal])
        _ = try gusttyCLI(binary, socket, ["panes", "focus", UUID().uuidString], expectedExit: 1)
        _ = try gusttyCLI(binary, socket, ["panes", "close", UUID().uuidString], expectedExit: 1)
        try waitForFocus(utility, binary, socket)
        window.buttons["gustty-close-utility"].click()
        try waitForRemoval(utility, binary, socket)
        _ = try gusttyCLI(binary, socket, ["panes", "focus", utility], expectedExit: 1)

        // Create through CLI too, then close both fixture terminals in this window.
        // The sole utility pane must keep the tab/window alive on its own.
        let added = try gusttyCLI(binary, socket, ["panes", "add-agenda", windowID])
        let sole = try XCTUnwrap((added["pane"] as? [String: Any])?["id"] as? String)
        XCTAssertNotEqual(sole, utility)
        for id in [terminal, second] {
            let closed = try gusttyCLI(binary, socket, ["panes", "close", id])
            XCTAssertEqual(closed["closeStatus"] as? String, "closed")
            try waitForRemoval(id, binary, socket)
            try waitForFocus(sole, binary, socket)
        }
        _ = try gusttyCLI(binary, socket, ["panes", "focus", sole])
        window = app.windows.firstMatch
        waitForUtility(in: window)
        XCTAssertEqual(try paneList(binary, socket).filter { $0["windowID"] as? String == windowID }.count, 1)
        XCTAssertEqual(try terminalList(binary, socket).compactMap { $0["id"] as? String }, [otherTerminal])
        XCTAssertEqual(Set(try shellStarts(starts)), [terminal, second, otherTerminal])
        capture(window, named: "utility-04-only-pane-in-window")
        _ = try gusttyCLI(binary, socket, ["panes", "close", sole])
        try waitForRemoval(sole, binary, socket)
        _ = try gusttyCLI(binary, socket, ["panes", "focus", otherTerminal])
        window = app.windows.firstMatch
        app.typeText("still-alive\n")
        waitForText("ECHO: still-alive", in: window.textViews.firstMatch)
    }

    private func paneList(_ binary: URL, _ socket: String) throws -> [[String: Any]] {
        try XCTUnwrap(gusttyCLI(binary, socket, ["panes", "list"])["panes"] as? [[String: Any]])
    }

    private func terminalList(_ binary: URL, _ socket: String) throws -> [[String: Any]] {
        try XCTUnwrap(gusttyCLI(binary, socket, ["terminals", "list"])["terminals"] as? [[String: Any]])
    }

    private func shellStarts(_ url: URL) throws -> [String] {
        try String(contentsOf: url, encoding: .utf8).split(separator: "\n").map(String.init)
    }

    @MainActor private func waitForUtility(in window: XCUIElement) {
        XCTAssertTrue(window.buttons["gustty-close-utility"].waitForExistence(timeout: 10))
        XCTAssertTrue(window.staticTexts["gustty-agenda-heading"].waitForExistence(timeout: 5))
    }

    @MainActor private func waitForText(_ text: String, in element: XCUIElement) {
        let expected = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value CONTAINS %@", text), object: element)
        wait(for: [expected], timeout: 10)
    }

    private func readyLine(_ element: XCUIElement) throws -> String {
        try XCTUnwrap((element.value as? String)?.split(separator: "\n").first { $0.hasPrefix("READY pid=") }).description
    }

    private func waitForFocus(_ id: String, _ binary: URL, _ socket: String) throws {
        for _ in 0..<50 {
            if try paneList(binary, socket).first(where: { $0["id"] as? String == id })?["isFocused"] as? Bool == true { return }
            Thread.sleep(forTimeInterval: 0.1)
        }
        XCTFail("Pane did not receive focus: \(id)")
    }

    private func waitForRemoval(_ id: String, _ binary: URL, _ socket: String) throws {
        for _ in 0..<50 {
            if try !paneList(binary, socket).contains(where: { $0["id"] as? String == id }) { return }
            Thread.sleep(forTimeInterval: 0.1)
        }
        XCTFail("Closed pane is still registered: \(id)")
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
