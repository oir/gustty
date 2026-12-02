import XCTest

final class GusttyPaneEditingUITests: GhosttyCustomConfigCase {
    @MainActor
    func testTransfersKeepTerminalProcessesAgentsAndInputAcrossNativeTabsAndWindows() throws {
        let fixture = try gusttyLayoutFixture(confirmClose: true, undoTimeout: 60)
        let app = fixture.app
        func cli(_ args: [String], exit: Int32 = 0) throws -> [String: Any] {
            try gusttyCLI(fixture.binary, fixture.socket, args, expectedExit: exit)
        }
        func layout(_ tab: String) throws -> [String: Any] { try gusttyLayout(fixture.binary, fixture.socket, tabID: tab) }
        func ids(_ tab: String) throws -> [String] { try gusttyLayoutPanes(layout(tab)).compactMap { $0["id"] as? String } }
        func window(_ id: String) throws -> [String: Any] {
            try XCTUnwrap((cli(["windows", "list"])["windows"] as? [[String: Any]])?.first { $0["id"] as? String == id })
        }
        func view(_ id: String) -> XCUIElement {
            app.textViews.matching(NSPredicate(format: "value CONTAINS %@", "ID=\(id)")).firstMatch
        }
        let first = try XCTUnwrap((cli(["terminals", "list"])["terminals"] as? [[String: Any]])?.first)
        let a = try XCTUnwrap(first["id"] as? String), sourceTab = try XCTUnwrap(first["tabID"] as? String)
        let windowID = try XCTUnwrap(first["windowID"] as? String)
        let b = try XCTUnwrap((cli(["panes", "split-terminal", a, "right"])["pane"] as? [String: Any])?["id"] as? String)
        gusttyWaitForText("READY ID=", in: view(b))
        let aPID = try fixture.pid(a), bPID = try fixture.pid(b)
        let agent = try XCTUnwrap((cli(["agents", "add-fixture", b, "Transferred agent"])["agent"] as? [String: Any])?["id"] as? String)
        _ = try cli(["agents", "report", agent, "blocked"])
        let tab = try XCTUnwrap(cli(["tabs", "create", windowID])["tabID"] as? String)
        let d = try XCTUnwrap(ids(tab).first)
        gusttyWaitForText("READY ID=", in: view(d))
        let dPID = try fixture.pid(d)
        _ = try cli(["panes", "focus", a])

        // Neither a running process nor a pending native dialog may be bypassed.
        _ = try cli(["panes", "close", a])
        XCTAssertTrue(app.sheets.buttons["Cancel"].waitForExistence(timeout: 5))
        let busy = try cli(["panes", "move", b, d, "down"], exit: 1)
        XCTAssertEqual((busy["error"] as? [String: Any])?["code"] as? String, "busy")
        XCTAssertEqual(try ids(sourceTab), [a, b])
        app.sheets.buttons["Cancel"].click()

        app.typeText("source-")
        let moved = try cli(["panes", "move", b, d, "down"])
        XCTAssertEqual(((moved["layout"] as? [String: Any])?["tab"] as? [String: Any])?["id"] as? String, tab)
        XCTAssertEqual(try ids(sourceTab), [a])
        XCTAssertEqual(try ids(tab), [d, b])
        XCTAssertEqual(try layout(sourceTab)["focusedPaneID"] as? String, a)
        app.typeText("kept\n")
        gusttyWaitForText("ECHO: source-kept", in: view(a))
        let tracked = try XCTUnwrap((cli(["agents", "list"])["agents"] as? [[String: Any]])?.first { $0["id"] as? String == agent })
        XCTAssertEqual(tracked["tabID"] as? String, tab)
        XCTAssertEqual(tracked["status"] as? String, "blocked")
        gusttyCapture(app.windows.firstMatch, "transfer-01-background-tab-keeps-input")

        // Moving back invalidates the destination's pending geometry Redo too.
        _ = try cli(["tabs", "focus", tab])
        _ = try cli(["panes", "resize", b, "down", "20"])
        app.typeKey("z", modifierFlags: .command)
        _ = try cli(["panes", "focus", a])
        _ = try cli(["panes", "move", b, a, "right"])
        let expected = try layout(sourceTab)["root"] as? NSDictionary
        app.typeKey("z", modifierFlags: [.command, .shift])
        XCTAssertEqual(try layout(sourceTab)["root"] as? NSDictionary, expected)
        XCTAssertEqual(try ids(tab), [d])

        _ = try cli(["panes", "focus", b])
        app.typeText("follow-")
        _ = try cli(["panes", "move", b, d, "right"])
        XCTAssertEqual(try layout(tab)["focusedPaneID"] as? String, b)
        app.typeText("kept\n")
        gusttyWaitForText("ECHO: follow-kept", in: view(b))
        gusttyCapture(app.windows.firstMatch, "transfer-02-active-terminal-follows")

        // Moving the final leaf retires its native tab without closing the PTY
        // or retaining an old Close Tab snapshot that could resurrect it twice.
        _ = try cli(["panes", "focus", a])
        app.typeText("last-")
        _ = try cli(["panes", "move", a, b, "down"])
        try gusttyWaitForClosed("tabs", sourceTab, fixture)
        XCTAssertEqual(try layout(tab)["focusedPaneID"] as? String, a)
        XCTAssertEqual(Set(try ids(tab)), [a, b, d])
        XCTAssertFalse(app.sheets.firstMatch.exists)
        app.typeText("alive\n")
        gusttyWaitForText("ECHO: last-alive", in: view(a))
        gusttyCapture(app.windows.firstMatch, "transfer-03-last-pane-retires-source-tab")

        let created = try cli(["windows", "create", "--no-focus"])
        let otherTab = try XCTUnwrap(created["tabID"] as? String)
        let otherWindow = try XCTUnwrap((created["window"] as? [String: Any])?["id"] as? String)
        let e = try XCTUnwrap(ids(otherTab).first)
        app.typeText("window-")
        _ = try cli(["panes", "move", b, e, "left"])
        XCTAssertEqual(try layout(tab)["focusedPaneID"] as? String, a)
        app.typeText("kept\n")
        gusttyWaitForText("ECHO: window-kept", in: view(a))
        _ = try cli(["agents", "report", agent, "working"])
        let updated = try XCTUnwrap((cli(["agents", "list"])["agents"] as? [[String: Any]])?.first { $0["id"] as? String == agent })
        XCTAssertEqual(updated["windowID"] as? String, otherWindow)
        XCTAssertEqual(updated["tabID"] as? String, otherTab)
        XCTAssertEqual(updated["status"] as? String, "working")
        _ = try cli(["panes", "focus", b])
        app.typeText("transferred-process-alive\n")
        gusttyWaitForText("ECHO: transferred-process-alive", in: view(b))
        XCTAssertEqual(try fixture.pid(a), aPID)
        XCTAssertEqual(try fixture.pid(b), bPID)
        XCTAssertEqual(try fixture.pid(d), dPID)
        let panes = try XCTUnwrap(cli(["panes", "list"])["panes"] as? [[String: Any]])
        XCTAssertEqual(panes.filter { $0["id"] as? String == b }.count, 1)
        gusttyCapture(app.windows.firstMatch, "transfer-04-cross-window-agent-and-process")

        _ = try cli(["panes", "move", d, b, "down"])
        _ = try cli(["panes", "move", a, b, "right"])
        try gusttyWaitForClosed("windows", windowID, fixture)
        XCTAssertEqual(try layout(otherTab)["focusedPaneID"] as? String, b)
        XCTAssertEqual(Set(try ids(otherTab)), [a, b, d, e])
        app.typeText("source-window-closed\n")
        gusttyWaitForText("ECHO: source-window-closed", in: view(b))
        XCTAssertEqual(try fixture.pid(a), aPID)
        XCTAssertEqual(try fixture.pid(d), dPID)
        gusttyCapture(app.windows.firstMatch, "transfer-05-empty-source-window-closes")

        // Cross-tab moves must preserve minimized windows, the inactive app,
        // and an unrelated tab's pending input and geometry undo history.
        let backgroundSource = try cli(["windows", "create", "--no-focus"])
        let backgroundSourceTab = try XCTUnwrap(backgroundSource["tabID"] as? String)
        let backgroundSourceWindow = try XCTUnwrap((backgroundSource["window"] as? [String: Any])?["id"] as? String)
        let moving = try XCTUnwrap(ids(backgroundSourceTab).first)
        let remaining = try XCTUnwrap((cli(["panes", "split-terminal", moving, "right", "--no-focus"])["pane"] as? [String: Any])?["id"] as? String)
        let backgroundTarget = try cli(["windows", "create", "--no-focus"])
        let backgroundTargetTab = try XCTUnwrap(backgroundTarget["tabID"] as? String)
        let backgroundTargetWindow = try XCTUnwrap((backgroundTarget["window"] as? [String: Any])?["id"] as? String)
        let target = try XCTUnwrap(ids(backgroundTargetTab).first)
        for (id, pane) in [(backgroundSourceWindow, moving), (backgroundTargetWindow, target)] {
            _ = try cli(["windows", "focus", id])
            gusttyWaitForText("READY ID=", in: view(pane))
            app.typeKey("m", modifierFlags: .command)
            waitUntil { (try? window(id)["isMinimized"] as? Bool) == true }
        }
        let movingPID = try fixture.pid(moving)

        // Complete native window/tab setup before registering the geometry edit.
        let historyTab = try XCTUnwrap(cli(["tabs", "create", otherWindow])["tabID"] as? String)
        let historyPane = try XCTUnwrap(ids(historyTab).first)
        let historyInput = try XCTUnwrap((cli(["panes", "split-terminal", historyPane, "right"])["pane"] as? [String: Any])?["id"] as? String)
        gusttyWaitForText("READY ID=", in: view(historyInput))
        let beforeResize = try layout(historyTab)["root"] as? NSDictionary
        _ = try cli(["panes", "resize", historyPane, "right", "20"])
        let afterResize = try layout(historyTab)["root"] as? NSDictionary
        XCTAssertNotEqual(afterResize, beforeResize)
        app.typeText("unrelated-")

        XCUIApplication(bundleIdentifier: "com.apple.finder").activate()
        XCTAssertTrue(app.wait(for: .runningBackground, timeout: 5))
        _ = try cli(["panes", "move", moving, target, "right"])
        XCTAssertEqual(app.state, .runningBackground)
        XCTAssertEqual(try window(backgroundSourceWindow)["isMinimized"] as? Bool, true)
        XCTAssertEqual(try window(backgroundTargetWindow)["isMinimized"] as? Bool, true)
        XCTAssertEqual(try window(otherWindow)["selectedTabID"] as? String, historyTab)
        XCTAssertEqual(try ids(backgroundSourceTab), [remaining])
        XCTAssertEqual(try ids(backgroundTargetTab), [target, moving])
        XCTAssertEqual(try fixture.pid(moving), movingPID)

        app.activate()
        _ = try cli(["tabs", "focus", historyTab])
        XCTAssertEqual(try layout(historyTab)["focusedPaneID"] as? String, historyInput)
        app.typeText("kept\n")
        gusttyWaitForText("ECHO: unrelated-kept", in: view(historyInput))
        app.typeKey("z", modifierFlags: .command)
        XCTAssertEqual(try layout(historyTab)["root"] as? NSDictionary, beforeResize)
        app.typeKey("z", modifierFlags: [.command, .shift])
        XCTAssertEqual(try layout(historyTab)["root"] as? NSDictionary, afterResize)
        XCTAssertEqual(try window(backgroundSourceWindow)["isMinimized"] as? Bool, true)
        XCTAssertEqual(try window(backgroundTargetWindow)["isMinimized"] as? Bool, true)
        gusttyCapture(app.windows.firstMatch, "transfer-06-background-move-keeps-unrelated-undo")
    }

    @MainActor private func waitUntil(_ condition: @escaping () -> Bool) {
        let expectation = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in condition() }, object: nil)
        wait(for: [expectation], timeout: 10)
    }

    @MainActor
    func testEditingPreservesProcessesFocusAgentsAndNativeTabs() throws {
        let fixture = try gusttyLayoutFixture(confirmClose: false)
        let app = fixture.app, binary = fixture.binary, socket = fixture.socket
        let window = app.windows.firstMatch
        func cli(_ args: [String], exit: Int32 = 0) throws -> [String: Any] { try gusttyCLI(binary, socket, args, expectedExit: exit) }
        let first = try XCTUnwrap((cli(["terminals", "list"])["terminals"] as? [[String: Any]])?.first)
        let a = try XCTUnwrap(first["id"] as? String), tab = try XCTUnwrap(first["tabID"] as? String)
        let nativeWindow = try XCTUnwrap(first["windowID"] as? String)
        func split(_ id: String, _ direction: String) throws -> String {
            try XCTUnwrap((cli(["panes", "split-terminal", id, direction])["pane"] as? [String: Any])?["id"] as? String)
        }
        func view(_ id: String) -> XCUIElement {
            window.textViews.matching(NSPredicate(format: "value CONTAINS %@", "ID=\(id)")).firstMatch
        }
        func layout() throws -> [String: Any] { try gusttyLayout(binary, socket, tabID: tab) }
        func order() throws -> [String] { try gusttyLayoutPanes(layout()).compactMap { $0["id"] as? String } }
        func focus() throws -> String? { try layout()["focusedPaneID"] as? String }
        let b = try split(a, "right"), c = try split(b, "down")
        for id in [a, b, c] { gusttyWaitForText("READY ID=", in: view(id)) }
        let pids = try [a, b, c].map { try fixture.pid($0) }
        let agentID = try XCTUnwrap((cli(["agents", "add-fixture", a, "Layout agent"])["agent"] as? [String: Any])?["id"] as? String)
        _ = try cli(["panes", "focus", a])
        app.typeText("resize-")
        let resized = try cli(["panes", "resize", c, "left", "80"])
        let resizedLayout = try XCTUnwrap(resized["layout"] as? [String: Any])
        XCTAssertLessThan(try XCTUnwrap((resizedLayout["root"] as? [String: Any])?["ratio"] as? Double), 0.49)
        XCTAssertEqual(try focus(), a)
        app.typeText("kept\n")
        gusttyWaitForText("ECHO: resize-kept", in: view(a))
        gusttyCapture(window, "editing-1-targeted-resize")

        app.typeText("swap-")
        _ = try cli(["panes", "swap", a, c])
        XCTAssertEqual(try order(), [c, b, a])
        XCTAssertEqual(try focus(), a)
        app.typeText("kept\n")
        gusttyWaitForText("ECHO: swap-kept", in: view(a))
        app.typeKey("z", modifierFlags: .command)
        XCTAssertEqual(try order(), [a, b, c])
        XCTAssertEqual(try focus(), a)
        app.typeKey("z", modifierFlags: [.command, .shift])
        XCTAssertEqual(try order(), [c, b, a])
        XCTAssertEqual(try focus(), a)
        gusttyCapture(window, "editing-2-swap-redo-keeps-input")

        _ = try cli(["panes", "move", a, b, "up"])
        XCTAssertEqual(try order(), [c, a, b])
        XCTAssertEqual(try focus(), a)
        _ = try cli(["panes", "zoom", a])
        _ = try cli(["panes", "swap", a, b])
        XCTAssertEqual(try layout()["zoomedPaneIDs"] as? [String], [a])
        XCTAssertEqual(try focus(), a)
        XCTAssertEqual(window.textViews.count, 1)
        _ = try cli(["panes", "resize", a, "up", "20"])
        XCTAssertEqual(try layout()["zoomedPaneIDs"] as? [String], [])

        let d = try XCTUnwrap((cli(["panes", "split-terminal", c, "right"])["pane"] as? [String: Any])?["id"] as? String)
        _ = try cli(["panes", "focus", a])
        app.typeText("extra-")
        _ = try cli(["panes", "swap", a, d])
        _ = try cli(["panes", "move", d, b, "down"])
        let beforeExtraResize = try layout()["root"] as? NSDictionary
        _ = try cli(["panes", "resize", d, "up", "20"])
        let afterExtraResize = try layout()["root"] as? NSDictionary
        XCTAssertNotEqual(beforeExtraResize, afterExtraResize)
        app.typeKey("z", modifierFlags: .command)
        XCTAssertEqual(try layout()["root"] as? NSDictionary, beforeExtraResize)
        XCTAssertEqual(try focus(), a)
        app.typeKey("z", modifierFlags: [.command, .shift])
        XCTAssertEqual(try layout()["root"] as? NSDictionary, afterExtraResize)
        XCTAssertEqual(try focus(), a)
        XCTAssertEqual(Set(try order()), [a, b, c, d])
        app.typeText("kept\n")
        gusttyWaitForText("ECHO: extra-kept", in: view(a))
        let agentPane = try gusttyLayoutPanes(layout()).first { $0["id"] as? String == a }
        XCTAssertEqual(agentPane?["agentIDs"] as? [String], [agentID])
        XCTAssertEqual(try [a, b, c].map { try fixture.pid($0) }, pids)
        gusttyCapture(window, "editing-3-panes-keep-state")

        let created = try cli(["tabs", "create", nativeWindow])
        let otherTab = try XCTUnwrap(created["tabID"] as? String)
        let other = try XCTUnwrap(try gusttyLayoutPanes(gusttyLayout(binary, socket, tabID: otherTab)).first?["id"] as? String)
        gusttyWaitForText("READY ID=", in: window.textViews.firstMatch)
        app.typeText("background-")
        _ = try cli(["panes", "swap", b, c])
        _ = try cli(["panes", "resize", b, "right", "10"])
        XCTAssertNil(try focus())
        XCTAssertEqual(try gusttyLayout(binary, socket, tabID: otherTab)["focusedPaneID"] as? String, other)
        let wrongTab = try cli(["panes", "swap", a, other], exit: 1)
        XCTAssertEqual((wrongTab["error"] as? [String: Any])?["code"] as? String, "different_tabs")
        let missing = try cli(["panes", "swap", a, UUID().uuidString], exit: 1)
        XCTAssertEqual((missing["error"] as? [String: Any])?["code"] as? String, "pane_not_found")
        let noDivider = try cli(["panes", "resize", other, "left", "10"], exit: 1)
        XCTAssertEqual((noDivider["error"] as? [String: Any])?["code"] as? String, "layout_edit_failed")
        app.typeText("kept\n")
        gusttyWaitForText("ECHO: background-kept", in: window.textViews.firstMatch)
        gusttyCapture(window, "editing-4-background-edits-preserve-native-tab")
    }
}
