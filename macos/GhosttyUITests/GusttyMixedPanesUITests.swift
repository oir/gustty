import XCTest

final class GusttyMixedPanesUITests: GhosttyCustomConfigCase {
    @MainActor
    func testMixedPanesPreserveProcessesFocusAndLayout() throws {
        let context = try gusttyFixture("mixed")
        let binary = context.binary, socket = context.socket, runtime = context.runtime
        let shell = runtime.appendingPathComponent("terminal.sh")
        let starts = runtime.appendingPathComponent("shell-starts")
        try #"""
        printf '%s\n' "$GUSTTY_TERMINAL_ID" >> "$1"
        printf '\033[2J\033[HREADY pid=%s id=%s\n' "$$" "$GUSTTY_TERMINAL_ID"
        while IFS= read -r line; do [ "$line" = exit ] && break; printf 'ECHO: %s\n' "$line"; done
        """#.write(to: shell, atomically: true, encoding: .utf8)
        func quote(_ url: URL) -> String { "'" + url.path.replacingOccurrences(of: "'", with: "'\\''") + "'" }
        try updateConfig("""
        command = /bin/sh \(quote(shell)) \(quote(starts))
        working-directory = \(runtime.path)
        macos-titlebar-style = tabs
        window-save-state = never
        confirm-close-surface = false
        shell-integration = none
        keybind = ctrl+shift+right=goto_split:right
        cursor-style-blink = false
        window-width = 130
        window-height = 36
        """)
        let app = context.app
        app.launch()
        var window = app.windows.firstMatch
        XCTAssertTrue(window.waitForExistence(timeout: 15))
        waitForText("READY pid=", in: window.textViews.firstMatch)
        let original = try XCTUnwrap(terminalList(binary, socket).first)
        let terminal = try XCTUnwrap(original["id"] as? String)
        let tabID = try XCTUnwrap(original["tabID"] as? String)
        let windowID = try XCTUnwrap(original["windowID"] as? String)
        let ready = try readyLine(window.textViews.firstMatch)
        app.typeText("preserve-")

        // UI creation converts the existing tab without replacing its terminal.
        window.buttons["gustty-split-agenda"].click()
        waitForUtility(in: window)
        let utility = try XCTUnwrap(paneList(binary, socket).first { $0["kind"] as? String == "agenda" }?["id"] as? String)
        let initial = try paneList(binary, socket)
        XCTAssertEqual(initial.count, 2)
        XCTAssertEqual(Set(initial.compactMap { $0["tabID"] as? String }).count, 1)
        XCTAssertEqual(Set(initial.compactMap { $0["windowID"] as? String }), [windowID])
        XCTAssertEqual(try shellStarts(starts), [terminal])
        XCTAssertEqual(window.textViews.count, 1)
        let initialLayout = try gusttyLayout(binary, socket, tabID: tabID)
        XCTAssertEqual(try gusttyLayoutPanes(initialLayout).compactMap { $0["id"] as? String }, [terminal, utility])
        XCTAssertEqual(try gusttyLayoutPanes(initialLayout).compactMap { $0["kind"] as? String }, ["terminal", "agenda"])
        capture(window, named: "mixed-01-terminal-and-native-utility")

        _ = try gusttyCLI(binary, socket, ["panes", "focus", terminal])
        app.typeText("focus\n")
        waitForText("ECHO: preserve-focus", in: window.textViews.firstMatch)
        waitForText(ready, in: window.textViews.firstMatch)
        app.typeKey(.rightArrow, modifierFlags: [.control, .shift])
        try waitForFocus(utility, binary, socket)

        // Cmd-D from a utility creates one ordinary terminal in the same tab.
        app.typeKey("d", modifierFlags: .command)
        let second = try waitForNewTerminal(excluding: [terminal], binary, socket)
        try waitForFocus(second, binary, socket)
        waitForTerminal(second, in: window)
        XCTAssertEqual(Set(try shellStarts(starts)), [terminal, second])
        XCTAssertEqual(Set(try paneList(binary, socket).compactMap { $0["tabID"] as? String }).count, 1)
        app.typeKey("w", modifierFlags: .command)
        try waitForRemoval(second, binary, socket)

        // Native splitting from a terminal also uses the complete mixed tree.
        _ = try gusttyCLI(binary, socket, ["panes", "focus", terminal])
        app.typeKey("d", modifierFlags: .command)
        let third = try waitForNewTerminal(excluding: [terminal], binary, socket)
        try waitForFocus(third, binary, socket)
        waitForTerminal(third, in: window)
        XCTAssertEqual(try paneList(binary, socket).count, 3)
        XCTAssertEqual(Set(try shellStarts(starts)), [terminal, second, third])
        app.typeKey("w", modifierFlags: .command)
        try waitForRemoval(third, binary, socket)
        _ = try gusttyCLI(binary, socket, ["panes", "focus", terminal])
        waitForText("ECHO: preserve-focus", in: window.textViews.firstMatch)

        let text = window.textViews.firstMatch
        let before = text.frame.width
        let divider = window.buttons["Horizontal split divider"]
        XCTAssertTrue(divider.waitForExistence(timeout: 5))
        let handle = divider.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        handle.press(forDuration: 0.2, thenDragTo: handle.withOffset(CGVector(dx: -80, dy: 0)))
        let resized = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in text.frame.width < before - 30 }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [resized], timeout: 5), .completed,
                       "Mixed divider did not resize: terminal width before \(before), after \(text.frame.width)")
        waitForText(ready, in: text)
        window.staticTexts["gustty-agenda-heading"].click()
        try waitForFocus(utility, binary, socket)
        window.buttons["gustty-utility-zoom"].click()
        XCTAssertTrue(window.wait(for: \.textViews.count, toEqual: 0, timeout: 5))
        XCTAssertEqual(try terminalList(binary, socket).count, 1)
        XCTAssertEqual(try paneList(binary, socket).count, 2)
        let zoomedLayout = try gusttyLayout(binary, socket, tabID: tabID)
        XCTAssertEqual(zoomedLayout["zoomedPaneIDs"] as? [String], [utility])
        XCTAssertEqual(zoomedLayout["focusedPaneID"] as? String, utility)
        XCTAssertEqual(try gusttyLayoutPanes(zoomedLayout).compactMap { $0["id"] as? String }, [terminal, utility])
        XCTAssertLessThan(try XCTUnwrap((zoomedLayout["root"] as? [String: Any])?["ratio"] as? Double), 0.48)
        capture(window, named: "mixed-02-utility-zoom-keeps-terminal")

        // Focusing the hidden terminal reveals it with the same contents and ID.
        _ = try gusttyCLI(binary, socket, ["panes", "focus", terminal])
        waitForText("ECHO: preserve-focus", in: window.textViews.firstMatch)
        XCTAssertTrue(window.staticTexts["gustty-agenda-heading"].exists)
        let nested = try gusttyCLI(binary, socket, ["panes", "split-agenda", utility, "down"])
        let nestedID = try XCTUnwrap((nested["pane"] as? [String: Any])?["id"] as? String)
        XCTAssertNotEqual(nestedID, utility)
        XCTAssertEqual(try paneList(binary, socket).count, 3)
        XCTAssertEqual(Set(try shellStarts(starts)), [terminal, second, third])
        _ = try gusttyCLI(binary, socket, ["panes", "equalize", nestedID])
        waitForUtilities(2, in: window)
        waitForStackedAgendas(top: utility, bottom: nestedID, in: window)
        let nestedLayout = try gusttyLayout(binary, socket, tabID: tabID)
        XCTAssertEqual(try gusttyLayoutPanes(nestedLayout).compactMap { $0["id"] as? String }, [terminal, utility, nestedID])
        let children = try XCTUnwrap((nestedLayout["root"] as? [String: Any])?["children"] as? [[String: Any]])
        XCTAssertEqual(children[1]["direction"] as? String, "top-bottom")
        capture(window, named: "mixed-03-nested-native-panes")

        let created = try gusttyCLI(binary, socket, ["windows", "create"])
        let otherWindowID = try XCTUnwrap((created["window"] as? [String: Any])?["id"] as? String)
        window = app.windows.firstMatch
        waitForText("READY pid=", in: window.textViews.firstMatch)
        let other = try XCTUnwrap(terminalList(binary, socket).first { $0["windowID"] as? String == otherWindowID }?["id"] as? String)
        _ = try gusttyCLI(binary, socket, ["windows", "focus", windowID])
        window = app.windows.firstMatch
        try waitForFocus(nestedID, binary, socket)
        waitForUtilities(2, in: window)
        _ = try gusttyCLI(binary, socket, ["panes", "focus", terminal])
        app.typeText("safe-")
        _ = try gusttyCLI(binary, socket, ["panes", "split-agenda", UUID().uuidString, "right"], expectedExit: 1)
        _ = try gusttyCLI(binary, socket, ["panes", "inspect", utility])
        try waitForFocus(terminal, binary, socket)
        app.typeText("after-invalid\n")
        waitForText("ECHO: safe-after-invalid", in: window.textViews.firstMatch)

        // Process exit removes only the terminal; both utility views remain.
        app.typeText("exit\n")
        try waitForRemoval(terminal, binary, socket)
        XCTAssertTrue(window.wait(for: \.textViews.count, toEqual: 0, timeout: 5))
        XCTAssertEqual(try paneList(binary, socket).filter { $0["windowID"] as? String == windowID }.count, 2)
        _ = try gusttyCLI(binary, socket, ["panes", "focus", nestedID])
        app.typeKey("w", modifierFlags: .command)
        try waitForRemoval(nestedID, binary, socket)
        _ = try gusttyCLI(binary, socket, ["panes", "focus", utility])
        waitForUtility(in: window)
        XCTAssertEqual(Set(try shellStarts(starts)), [terminal, second, third, other])
        capture(window, named: "mixed-04-utility-survives-terminal-exit")

        // A utility keeps keyboard focus when a terminal is inserted beside it.
        let unfocusedSplit = try gusttyCLI(binary, socket, ["panes", "split-terminal", utility, "right", "--no-focus"])
        let unfocusedID = try XCTUnwrap((unfocusedSplit["pane"] as? [String: Any])?["id"] as? String)
        waitForTerminal(unfocusedID, in: window)
        try waitForFocus(utility, binary, socket)
        let afterSplit = try gusttyLayout(binary, socket, tabID: tabID)
        XCTAssertEqual(afterSplit["selectedPaneID"] as? String, utility)
        XCTAssertEqual(afterSplit["focusedPaneID"] as? String, utility)
        XCTAssertEqual(try gusttyLayoutPanes(afterSplit).compactMap { $0["id"] as? String }, [utility, unfocusedID])
        XCTAssertEqual(Set(try shellStarts(starts)), [terminal, second, third, other, unfocusedID])
        capture(window, named: "mixed-05-split-preserves-utility-focus")
        _ = try gusttyCLI(binary, socket, ["panes", "focus", unfocusedID])
        app.typeKey("w", modifierFlags: .command)
        try waitForRemoval(unfocusedID, binary, socket)
        _ = try gusttyCLI(binary, socket, ["panes", "focus", utility])
        app.typeKey("w", modifierFlags: .command)
        try waitForRemoval(utility, binary, socket)
        let closedLayout = try gusttyCLI(binary, socket, ["tabs", "layout", tabID], expectedExit: 1)
        XCTAssertEqual((closedLayout["error"] as? [String: Any])?["code"] as? String, "tab_not_found")
        _ = try gusttyCLI(binary, socket, ["panes", "focus", other])
        window = app.windows.firstMatch
        app.typeText("still-alive\n")
        waitForText("ECHO: still-alive", in: window.textViews.firstMatch)
    }

    private func waitForNewTerminal(excluding ids: Set<String>, _ binary: URL, _ socket: String) throws -> String {
        for _ in 0..<50 {
            if let id = try terminalList(binary, socket).compactMap({ $0["id"] as? String }).first(where: { !ids.contains($0) }) { return id }
            Thread.sleep(forTimeInterval: 0.1)
        }
        throw NSError(domain: "GusttyMixedPanesUITests", code: 1,
                      userInfo: [NSLocalizedDescriptionKey: "Split did not start a terminal"])
    }

    @MainActor private func waitForTerminal(_ id: String, in window: XCUIElement) {
        let text = window.textViews.matching(NSPredicate(format: "value CONTAINS %@", "id=\(id)")).firstMatch
        XCTAssertTrue(text.waitForExistence(timeout: 10), "New terminal did not print its shell-ready marker: \(id)")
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

    @MainActor private func waitForUtilities(_ count: Int, in window: XCUIElement) {
        // First-responder state can settle before AppKit publishes the revealed
        // window's accessibility subtree after switching windows.
        let buttons = window.buttons.matching(identifier: "gustty-close-utility")
        let expected = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in buttons.count == count }, object: nil)
        let result = XCTWaiter.wait(for: [expected], timeout: 10)
        if result != .completed { capture(window, named: "mixed-utility-visibility-failure") }
        XCTAssertEqual(result, .completed, "Expected \(count) visible utility controls, found \(buttons.count)")
    }

    @MainActor private func waitForStackedAgendas(top: String, bottom: String, in window: XCUIElement) {
        let upper = window.descendants(matching: .any).matching(identifier: "gustty-utility-pane-\(top)").firstMatch
        let lower = window.descendants(matching: .any).matching(identifier: "gustty-utility-pane-\(bottom)").firstMatch
        let divider = window.buttons["Vertical split divider"]
        let expected = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            guard upper.exists, lower.exists, divider.exists else { return false }
            let bounds = window.frame.insetBy(dx: -1, dy: -1)
            return bounds.contains(upper.frame) && bounds.contains(lower.frame)
                && upper.frame.maxY <= divider.frame.midY + 1
                && lower.frame.minY >= divider.frame.midY - 1
                && upper.staticTexts["gustty-agenda-heading"].isHittable
                && lower.staticTexts["gustty-agenda-heading"].isHittable
        }, object: nil)
        let result = XCTWaiter.wait(for: [expected], timeout: 5)
        if result != .completed { capture(window, named: "mixed-agenda-layout-failure") }
        XCTAssertEqual(result, .completed,
                       "Stacked agendas must fit inside their panes without overlapping. " +
                       "Window: \(window.frame); top: \(upper.frame); bottom: \(lower.frame); divider: \(divider.frame)")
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
