import XCTest

/// Exercise the shipped CLI binary against an isolated GUI, including inactive tabs.
final class GusttyControlUITests: GhosttyCustomConfigCase {
    @MainActor
    func testListInspectFocusAndClosedIDs() throws {
        let context = try gusttyFixture("control")
        let appURL = context.appURL, binary = context.binary, socket = context.socket, runtime = context.runtime
        let fixture = runtime.appendingPathComponent("terminal.sh")
        try #"""
        printf '\033[2J\033[H'
        printf '\033]7;file://localhost%s\007' "$(pwd -P)"
        printf 'READY: Gustty CLI fixture\n'
        printf 'ID=%s\n' "$GUSTTY_TERMINAL_ID"
        while IFS= read -r line; do
            printf 'ECHO: %s\n' "$line"
        done
        """#.write(to: fixture, atomically: true, encoding: .utf8)
        let quoted = "'" + fixture.path.replacingOccurrences(of: "'", with: "'\\''") + "'"
        try updateConfig("""
        command = /bin/sh \(quoted)
        working-directory = \(runtime.path)
        title = Gustty CLI Fixture
        macos-titlebar-style = tabs
        window-save-state = never
        confirm-close-surface = false
        shell-integration = none
        cursor-style-blink = false
        window-width = 100
        window-height = 28
        keybind = ctrl+shift+a=set_tab_title:CLI Alpha
        keybind = ctrl+shift+b=set_tab_title:CLI Beta
        """)
        let app = context.app
        let endpoint = XCTAttachment(string: "Test socket: \(socket)\nApp bundle: \(appURL.path)")
        endpoint.name = "control-test-endpoint"
        endpoint.lifetime = .keepAlways
        add(endpoint)
        app.launch()
        let window = app.windows.firstMatch
        XCTAssertTrue(window.waitForExistence(timeout: 15))
        waitForText("READY:", in: window.textViews.firstMatch)
        app.typeKey("a", modifierFlags: [.control, .shift])
        let alpha = try XCTUnwrap(terminals(binary, socket).first?["id"] as? String)

        app.typeKey("t", modifierFlags: .command)
        XCTAssertTrue(app.wait(for: \.tabs.count, toEqual: 2, timeout: 10))
        waitForText("READY:", in: window.textViews.firstMatch)
        app.typeKey("b", modifierFlags: [.control, .shift])
        let beta = try XCTUnwrap(terminals(binary, socket).first { $0["id"] as? String != alpha }?["id"] as? String)
        app.typeKey("d", modifierFlags: .command)
        XCTAssertTrue(window.wait(for: \.textViews.count, toEqual: 2, timeout: 10))
        for pane in window.textViews.allElementsBoundByIndex { waitForText("READY:", in: pane) }
        let three = try terminals(binary, socket)
        let ids = Set(three.compactMap { $0["id"] as? String })
        XCTAssertEqual(ids.count, 3)
        let gamma = try XCTUnwrap(ids.subtracting([alpha, beta]).first)
        XCTAssertEqual(Set(try terminals(binary, socket).compactMap { $0["id"] as? String }), ids)
        let initialFocus = try focusedID(binary, socket)
        let inspected = try cli(binary, socket, ["inspect", alpha])
        let alphaInfo = try XCTUnwrap(inspected["terminal"] as? [String: Any])
        XCTAssertEqual(alphaInfo["id"] as? String, alpha)
        XCTAssertEqual(alphaInfo["workingDirectory"] as? String, runtime.resolvingSymlinksInPath().path)
        XCTAssertEqual(try focusedID(binary, socket), initialFocus, "Queries must preserve focus")
        capture(window, named: "control-01-three-terminals")

        _ = try cli(binary, socket, ["focus", alpha])
        XCTAssertTrue(window.wait(for: \.title, toEqual: "CLI Alpha", timeout: 5))
        XCTAssertEqual(try focusedID(binary, socket), alpha)
        app.typeText("focus-alpha\n")
        waitForText("ECHO: focus-alpha", in: window.textViews.firstMatch)
        capture(window, named: "control-02-focus-hidden-tab")

        _ = try cli(binary, socket, ["focus", beta])
        XCTAssertTrue(window.wait(for: \.title, toEqual: "CLI Beta", timeout: 5))
        XCTAssertEqual(try focusedID(binary, socket), beta)
        app.typeText("focus-beta\n")
        let panes = window.textViews.allElementsBoundByIndex.sorted { $0.frame.minX < $1.frame.minX }
        waitForText("ECHO: focus-beta", in: panes[0])
        XCTAssertFalse((panes[1].value as? String ?? "").contains("ECHO: focus-beta"))
        capture(window, named: "control-03-focus-requested-pane")

        try checkLayoutAndUnfocusedSplits(app, window, binary, socket, ids: [alpha, beta, gamma])

        let unknown = try cli(binary, socket, ["focus", UUID().uuidString], expectedExit: 1)
        XCTAssertEqual((unknown["error"] as? [String: Any])?["code"] as? String, "terminal_not_found")
        _ = try cli(binary, socket, ["focus", "not-a-uuid"], expectedExit: 2)
        XCTAssertEqual(try focusedID(binary, socket), beta, "Invalid targets must not change focus")
        app.typeKey("w", modifierFlags: .command)
        XCTAssertTrue(window.wait(for: \.textViews.count, toEqual: 1, timeout: 10))
        XCTAssertEqual(Set(try terminals(binary, socket).compactMap { $0["id"] as? String }), [alpha, gamma])
        let closed = try cli(binary, socket, ["focus", beta], expectedExit: 1)
        XCTAssertEqual((closed["error"] as? [String: Any])?["code"] as? String, "terminal_not_found")
        XCTAssertEqual(try focusedID(binary, socket), gamma)
        let afterClose = try gusttyLayout(binary, socket, tabID: XCTUnwrap(three.first { $0["id"] as? String == gamma }?["tabID"] as? String))
        XCTAssertEqual(try gusttyLayoutPanes(afterClose).compactMap { $0["id"] as? String }, [gamma])
        capture(window, named: "control-04-closed-id-rejected")
        app.typeKey("q", modifierFlags: .command)
        XCTAssertTrue(app.wait(for: .notRunning, timeout: 15))
        _ = try cli(binary, socket, ["list"], expectedExit: 3)
    }

    @MainActor
    private func checkLayoutAndUnfocusedSplits(
        _ app: XCUIApplication, _ window: XCUIElement,
        _ binary: URL, _ socket: String, ids: [String]
    ) throws {
        let alpha = ids[0], beta = ids[1], gamma = ids[2]
        let listed = try terminals(binary, socket)
        let tabID = try XCTUnwrap(listed.first { $0["id"] as? String == beta }?["tabID"] as? String)
        let hiddenTabID = try XCTUnwrap(listed.first { $0["id"] as? String == alpha }?["tabID"] as? String)
        let agent = try gusttyCLI(binary, socket, ["agents", "add-fixture", beta, "Layout agent"])
        let agentID = try XCTUnwrap((agent["agent"] as? [String: Any])?["id"] as? String)
        let initial = try gusttyLayout(binary, socket, tabID: tabID)
        XCTAssertEqual(initial["selectedPaneID"] as? String, beta)
        XCTAssertEqual(initial["focusedPaneID"] as? String, beta)
        XCTAssertEqual(initial["zoomedPaneIDs"] as? [String], [])
        XCTAssertEqual(try gusttyLayoutPanes(initial).compactMap { $0["id"] as? String }, [beta, gamma])
        XCTAssertEqual(try gusttyLayoutPanes(initial).first?["agentIDs"] as? [String], [agentID])
        XCTAssertEqual((initial["root"] as? [String: Any])?["direction"] as? String, "left-right")

        func view(_ id: String) -> XCUIElement {
            window.textViews.matching(NSPredicate(format: "value CONTAINS %@", "ID=\(id)")).firstMatch
        }
        app.typeText("queries-")
        let hidden = try gusttyLayout(binary, socket, tabID: hiddenTabID)
        XCTAssertNil(hidden["focusedPaneID"])
        XCTAssertEqual(hidden["selectedPaneID"] as? String, alpha)
        XCTAssertEqual(try gusttyLayoutPanes(hidden).compactMap { $0["id"] as? String }, [alpha])
        let invalid = try gusttyCLI(binary, socket, ["tabs", "layout", UUID().uuidString], expectedExit: 1)
        XCTAssertEqual((invalid["error"] as? [String: Any])?["code"] as? String, "tab_not_found")
        XCTAssertEqual(try focusedID(binary, socket), beta)
        app.typeText("kept\n")
        waitForText("ECHO: queries-kept", in: view(beta))

        let divider = window.buttons["Horizontal split divider"]
        let handle = divider.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        handle.click(forDuration: 0.2, thenDragTo: handle.withOffset(CGVector(dx: -50, dy: 0)))
        let resized = try gusttyLayout(binary, socket, tabID: tabID)
        XCTAssertLessThan(try XCTUnwrap((resized["root"] as? [String: Any])?["ratio"] as? Double), 0.48)
        _ = try cli(binary, socket, ["focus", beta])

        // Split a different pane in this tab without disturbing pending input.
        app.typeText("split-")
        let split = try gusttyCLI(binary, socket, ["panes", "split-terminal", gamma, "down", "--no-focus"])
        let newID = try XCTUnwrap((split["pane"] as? [String: Any])?["id"] as? String)
        XCTAssertEqual((split["pane"] as? [String: Any])?["isFocused"] as? Bool, false)
        waitForText("READY:", in: view(newID))
        XCTAssertEqual(try focusedID(binary, socket), beta)
        let nested = try gusttyLayout(binary, socket, tabID: tabID)
        XCTAssertEqual(try gusttyLayoutPanes(nested).compactMap { $0["id"] as? String }, [beta, gamma, newID])
        let children = try XCTUnwrap((nested["root"] as? [String: Any])?["children"] as? [[String: Any]])
        XCTAssertEqual(children[1]["direction"] as? String, "top-bottom")
        app.typeText("kept\n")
        waitForText("ECHO: split-kept", in: view(beta))
        capture(window, named: "control-05-unfocused-nested-split")

        app.typeKey("z", modifierFlags: .command)
        try waitForRemoval(newID, binary, socket)
        XCTAssertEqual(try focusedID(binary, socket), beta)
        app.typeKey("z", modifierFlags: [.command, .shift])
        waitForText("READY:", in: view(newID))
        XCTAssertEqual(try focusedID(binary, socket), beta, "Redo of an unfocused split must keep its original behavior")

        // Creating behind a zoom preserves the zoom and exposes the full tree.
        _ = try gusttyCLI(binary, socket, ["panes", "zoom", beta])
        app.typeText("zoom-")
        let zoomSplit = try gusttyCLI(binary, socket, ["panes", "split-terminal", gamma, "right", "--no-focus"])
        let zoomID = try XCTUnwrap((zoomSplit["pane"] as? [String: Any])?["id"] as? String)
        let zoomed = try gusttyLayout(binary, socket, tabID: tabID)
        XCTAssertEqual(zoomed["zoomedPaneIDs"] as? [String], [beta])
        XCTAssertEqual(zoomed["focusedPaneID"] as? String, beta)
        XCTAssertEqual(Set(try gusttyLayoutPanes(zoomed).compactMap { $0["id"] as? String }), [beta, gamma, newID, zoomID])
        XCTAssertEqual(window.textViews.count, 1)
        app.typeText("kept\n")
        waitForText("ECHO: zoom-kept", in: view(beta))
        _ = try gusttyCLI(binary, socket, ["panes", "focus", zoomID])
        let revealed = try gusttyLayout(binary, socket, tabID: tabID)
        XCTAssertEqual(revealed["zoomedPaneIDs"] as? [String], [])
        XCTAssertEqual(revealed["focusedPaneID"] as? String, zoomID)
        capture(window, named: "control-07-explicit-focus-reveals-new-pane")
        for id in [zoomID, newID] {
            _ = try cli(binary, socket, ["focus", id])
            app.typeKey("w", modifierFlags: .command)
            try waitForRemoval(id, binary, socket)
        }
        _ = try cli(binary, socket, ["focus", beta])

        // A hidden native tab keeps its selection and never becomes the key tab.
        app.typeText("background-")
        let background = try gusttyCLI(binary, socket, ["panes", "split-terminal", alpha, "right", "--no-focus"])
        let backgroundID = try XCTUnwrap((background["pane"] as? [String: Any])?["id"] as? String)
        let backgroundLayout = try gusttyLayout(binary, socket, tabID: hiddenTabID)
        XCTAssertEqual(backgroundLayout["selectedPaneID"] as? String, alpha)
        XCTAssertNil(backgroundLayout["focusedPaneID"])
        XCTAssertEqual((backgroundLayout["tab"] as? [String: Any])?["isSelected"] as? Bool, false)
        XCTAssertEqual(try gusttyLayoutPanes(backgroundLayout).compactMap { $0["id"] as? String }, [alpha, backgroundID])
        XCTAssertEqual(try focusedID(binary, socket), beta)
        app.typeText("kept\n")
        waitForText("ECHO: background-kept", in: view(beta))
        capture(window, named: "control-06-background-tab-split")
        _ = try cli(binary, socket, ["focus", backgroundID])
        app.typeKey("w", modifierFlags: .command)
        try waitForRemoval(backgroundID, binary, socket)
        _ = try cli(binary, socket, ["focus", beta])
        _ = try gusttyCLI(binary, socket, ["agents", "remove", agentID])

        // Target a separate native window while preserving input in this one.
        let newWindow = try gusttyCLI(binary, socket, ["windows", "create"])
        let otherTabID = try XCTUnwrap(newWindow["tabID"] as? String)
        let other = try XCTUnwrap(terminals(binary, socket).first { $0["tabID"] as? String == otherTabID }?["id"] as? String)
        _ = try cli(binary, socket, ["focus", beta])
        app.typeText("window-")
        let otherSplit = try gusttyCLI(binary, socket, ["panes", "split-terminal", other, "down", "--no-focus"])
        let otherNew = try XCTUnwrap((otherSplit["pane"] as? [String: Any])?["id"] as? String)
        let otherLayout = try gusttyLayout(binary, socket, tabID: otherTabID)
        XCTAssertEqual(otherLayout["selectedPaneID"] as? String, other)
        XCTAssertNil(otherLayout["focusedPaneID"])
        XCTAssertEqual(try focusedID(binary, socket), beta)
        app.typeText("kept\n")
        waitForText("ECHO: window-kept", in: view(beta))
        for id in [otherNew, other] {
            _ = try cli(binary, socket, ["focus", id])
            app.typeKey("w", modifierFlags: .command)
            try waitForRemoval(id, binary, socket)
        }
        _ = try cli(binary, socket, ["focus", beta])

        let defaultSplit = try gusttyCLI(binary, socket, ["panes", "split-terminal", gamma, "down"])
        let defaultID = try XCTUnwrap((defaultSplit["pane"] as? [String: Any])?["id"] as? String)
        XCTAssertEqual(try focusedID(binary, socket), defaultID, "Default splits still select the new pane")
        app.typeKey("w", modifierFlags: .command)
        try waitForRemoval(defaultID, binary, socket)
        _ = try cli(binary, socket, ["focus", beta])
    }

    private func waitForRemoval(_ id: String, _ binary: URL, _ socket: String) throws {
        for _ in 0..<50 {
            if try !terminals(binary, socket).contains(where: { $0["id"] as? String == id }) { return }
            Thread.sleep(forTimeInterval: 0.1)
        }
        XCTFail("Closed terminal is still registered: \(id)")
    }

    private func cli(_ binary: URL, _ socket: String, _ command: [String], expectedExit: Int32 = 0) throws -> [String: Any] {
        try gusttyCLI(binary, socket, ["terminals"] + command, expectedExit: expectedExit)
    }

    private func terminals(_ binary: URL, _ socket: String) throws -> [[String: Any]] {
        try XCTUnwrap(cli(binary, socket, ["list"])["terminals"] as? [[String: Any]])
    }

    private func focusedID(_ binary: URL, _ socket: String) throws -> String? {
        try terminals(binary, socket).first { $0["isFocused"] as? Bool == true }?["id"] as? String
    }

    @MainActor
    private func waitForText(_ text: String, in element: XCUIElement) {
        let condition = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value CONTAINS %@", text), object: element)
        wait(for: [condition], timeout: 10)
    }

    @MainActor
    private func capture(_ window: XCUIElement, named name: String) {
        let image = XCTAttachment(screenshot: window.screenshot())
        image.name = name
        image.lifetime = .keepAlways
        add(image)
        let tree = XCTAttachment(string: window.debugDescription)
        tree.name = "\(name)-accessibility"
        tree.lifetime = .keepAlways
        add(tree)
    }
}
