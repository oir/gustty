import XCTest

/// Both launchers and real hook/socket paths, with no account or model requests.
final class GusttyClaudeUITests: GhosttyCustomConfigCase {
    @MainActor func testClaudeAndCodexShareAttentionWithoutStealingFocus() throws {
        let context = try gusttyFixture("claude")
        let appURL = context.appURL, binary = context.binary, socket = context.socket, runtime = context.runtime
        let claudeData = runtime.appendingPathComponent("claude")
        let codexData = runtime.appendingPathComponent("codex")
        for directory in [claudeData, codexData] {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        }
        let shell = runtime.appendingPathComponent("terminal.sh")
        try #"""
        printf '\033]7;file://localhost%s\007' "$PWD"
        printf '\033[2J\033[HREADY: %s\n' "$GUSTTY_TERMINAL_ID"
        while IFS= read -r line; do
            case "$line" in
                codex)
                    printf '\033]2;Codex review\007'
                    "$GUSTTY_CLI" +gustty agents run-codex; printf 'RETURNED CODEX\n'
                    ;;
                claude)
                    printf '\033]2;Claude review\007'
                    "$GUSTTY_CLI" +gustty agents run-claude -- --model fixture; printf 'RETURNED CLAUDE\n'
                    ;;
                *) printf 'ECHO: %s\n' "$line" ;;
            esac
        done
        """#.write(to: shell, atomically: true, encoding: .utf8)
        let darkTheme = runtime.appendingPathComponent("dark-theme")
        let lightTheme = runtime.appendingPathComponent("light-theme")
        try "background = 112233\nforeground = eeeeee\n".write(to: darkTheme, atomically: true, encoding: .utf8)
        try "background = eeeeee\nforeground = 112233\n".write(to: lightTheme, atomically: true, encoding: .utf8)
        let quoted = "'" + shell.path.replacingOccurrences(of: "'", with: "'\\''") + "'"
        let configuration = """
        theme = dark:\(darkTheme.path),light:\(lightTheme.path)
        gustty-agent-icon = color
        gustty-agent-label = title
        gustty-agent-show-folder = true
        gustty-sidebar-width = 180
        gustty-agent-notify-done = off
        command = /bin/sh \(quoted)
        working-directory = \(runtime.path)
        macos-titlebar-style = tabs
        window-save-state = never
        confirm-close-surface = false
        shell-integration = none
        cursor-style-blink = false
        window-width = 100
        window-height = 28
        """
        try updateConfig(configuration)
        let app = context.app
        let fixtures = appURL.deletingLastPathComponent().appendingPathComponent("GusttyFixtures")
        app.launchEnvironment.merge(["GUSTTY_CODEX_FIXTURE": codexData.path,
                                    "GUSTTY_CLAUDE_FIXTURE": claudeData.path, "CODEX_THREAD_ID": "",
                                    "PATH": fixtures.path + ":/usr/bin:/bin"]) { _, new in new }
        app.launch()
        let window = app.windows.firstMatch
        XCTAssertTrue(window.waitForExistence(timeout: 15))
        waitForText("READY:", in: window.textViews.firstMatch)
        let codexTerminal = try XCTUnwrap(focusedID(binary, socket))
        app.typeText("codex\n")
        try waitForProvider("CODEX", in: window.textViews.firstMatch, window: window)
        app.typeKey("d", modifierFlags: .command)
        XCTAssertTrue(window.wait(for: \.textViews.count, toEqual: 2, timeout: 10))
        let claudeTerminal = try XCTUnwrap(focusedID(binary, socket))
        let panes = window.textViews.allElementsBoundByIndex.sorted { $0.frame.minX < $1.frame.minX }
        waitForText(claudeTerminal, in: panes[1])
        app.typeText("claude\n")
        try waitForProvider("CLAUDE", in: panes[1], window: window)
        let result = try gusttyCLI(binary, socket, ["agents", "list"])
        let agents = try XCTUnwrap(result["agents"] as? [[String: Any]])
        XCTAssertEqual(agents.count, 2)
        let claude = try XCTUnwrap(agents.first { $0["source"] as? String == "claude" }?["id"] as? String)
        let codex = try XCTUnwrap(agents.first { $0["source"] as? String == "codex" }?["id"] as? String)
        XCTAssertNotEqual(claudeTerminal, codexTerminal)
        app.typeKey("t", modifierFlags: .command)
        XCTAssertTrue(window.wait(for: \.textViews.count, toEqual: 1, timeout: 10))
        let writing = try XCTUnwrap(focusedID(binary, socket))
        XCTAssertFalse([claudeTerminal, codexTerminal].contains(writing))
        waitForText(writing, in: window.textViews.firstMatch)
        try report("UserPromptSubmit", number: 1, to: codexData)
        // Establish the arrival order across the independent provider hooks.
        waitForAgent(codex, status: "Working", source: "Codex", in: window)
        try report("SessionStart", number: 1, to: claudeData)
        try report("UserPromptSubmit", number: 2, to: claudeData)
        waitForAgent(claude, status: "Working", in: window)
        waitForGroup("working", count: 2, in: window)
        capture(window, named: "claude-01-two-providers-working")

        // Reload appearance while preserving a partially typed line and both agents.
        let frame = window.frame
        app.typeText("preserve-")
        try updateConfig(configuration + """

        gustty-agent-icon = color
        gustty-agent-label = provider
        gustty-agent-show-folder = false
        gustty-sidebar-width = 260
        gustty-agent-status-display = text
        """)
        app.typeKey(",", modifierFlags: [.command, .shift])
        waitForRow(codex, title: "Codex", value: "Working, Codex", width: 236, in: window)
        waitForRow(claude, title: "Claude Code", value: "Working, Claude Code", width: 236, in: window)
        XCTAssertEqual(try focusedID(binary, socket), writing)
        capture(window, named: "claude-config-01-color-provider-labels")

        try updateConfig(configuration + """

        gustty-agent-icon = none
        gustty-sidebar-width = 300
        gustty-agent-status-display = both
        """)
        app.typeKey(",", modifierFlags: [.command, .shift])
        let folder = runtime.lastPathComponent
        waitForRow(codex, title: "Codex review", value: "Working, \(folder), Codex", width: 276, in: window)
        waitForRow(claude, title: "Claude review", value: "Working, \(folder), Claude Code", width: 276, in: window)
        XCTAssertEqual(try focusedID(binary, socket), writing)
        capture(window, named: "claude-config-02-hidden-icons")

        try updateConfig(configuration + """

        gustty-agent-icon =
        gustty-agent-label =
        gustty-agent-show-folder =
        gustty-sidebar-width =
        gustty-agent-status-display =
        """)
        app.typeKey(",", modifierFlags: [.command, .shift])
        waitForRow(codex, title: "Codex review", value: "Working, \(folder), Codex", width: 156, in: window)
        waitForRow(claude, title: "Claude review", value: "Working, \(folder), Claude Code", width: 156, in: window)
        XCTAssertEqual(window.frame, frame, "Sidebar reload should retain the window's frame")
        XCTAssertEqual(try focusedID(binary, socket), writing)
        let after = try XCTUnwrap(gusttyCLI(binary, socket, ["agents", "list"])["agents"] as? [[String: Any]])
        XCTAssertEqual(Set(after.compactMap { $0["id"] as? String }), Set([codex, claude]))
        app.typeText("reload\n")
        waitForText("ECHO: preserve-reload", in: window.textViews.firstMatch)
        capture(window, named: "claude-config-03-restored-defaults")

        // An empty sort override restores grouping while retaining unfinished input.
        app.typeText("preserve-")
        try updateConfig(configuration + "\ngustty-agent-sort = fixed\ngustty-agent-sort =\n")
        app.typeKey(",", modifierFlags: [.command, .shift])
        waitForGroup("working", count: 2, in: window)
        XCTAssertLessThan(window.buttons["gustty-agent-\(claude)"].frame.minY,
                          window.buttons["gustty-agent-\(codex)"].frame.minY)
        window.buttons["gustty-agent-group-working"].click()
        waitForGroup("working", count: 2, collapsed: true, in: window)
        XCTAssertTrue(window.buttons["gustty-agent-\(codex)"].waitForNonExistence(timeout: 5))
        XCTAssertTrue(window.buttons["gustty-agent-\(claude)"].waitForNonExistence(timeout: 5))
        XCTAssertEqual(try focusedID(binary, socket), writing)
        // Folding belongs to the window, including its other native tabs.
        _ = try gusttyCLI(binary, socket, ["terminals", "focus", codexTerminal])
        waitForGroup("working", count: 2, collapsed: true, in: window)
        _ = try gusttyCLI(binary, socket, ["terminals", "focus", writing])
        waitForGroup("working", count: 2, collapsed: true, in: window)
        capture(window, named: "claude-grouping-01-collapsed-working")

        try report("PermissionRequest", number: 3, to: claudeData)
        try report("PostToolUse", number: 4, to: claudeData, tool: "Bash", toolID: "other")
        waitForAgent(claude, status: "Blocked", in: window)
        // Exercise toast navigation within its eight-second lifetime. Inspect
        // the persistent groups afterward so their waits cannot expire the toast.
        let toast = window.buttons["gustty-toast-\(claude)"]
        XCTAssertTrue(toast.waitForExistence(timeout: 5))
        XCTAssertEqual(try focusedID(binary, socket), writing)
        app.typeText("focus\n")
        waitForText("ECHO: preserve-focus", in: window.textViews.firstMatch)
        capture(window, named: "claude-02-permission-keeps-focus")
        toast.click()
        XCTAssertTrue(window.wait(for: \.textViews.count, toEqual: 2, timeout: 10))
        try waitForFocus(claudeTerminal, binary: binary, socket: socket)
        XCTAssertTrue(toast.waitForNonExistence(timeout: 5))
        let activePanes = window.textViews.allElementsBoundByIndex.sorted { $0.frame.minX < $1.frame.minX }
        waitForText("CLAUDE TEST DOUBLE: handled 4", in: activePanes[1])
        waitForAgent(claude, status: "Blocked", in: window)
        waitForGroup("needs-input", count: 1, in: window)
        waitForGroup("working", count: 1, collapsed: true, in: window)
        XCTAssertFalse(window.buttons["gustty-agent-\(codex)"].exists)
        window.buttons["gustty-agent-group-working"].click()
        waitForGroup("working", count: 1, in: window)
        waitForAgent(codex, status: "Working", source: "Codex", in: window)
        XCTAssertLessThan(window.buttons["gustty-agent-\(claude)"].frame.minY,
                          window.buttons["gustty-agent-\(codex)"].frame.minY)
        XCTAssertEqual(try focusedID(binary, socket), claudeTerminal)
        try report("PostToolBatch", number: 5, to: claudeData)
        waitForAgent(claude, status: "Working", in: window)
        try report("PreToolUse", number: 6, to: claudeData, tool: "AskUserQuestion", toolID: "question")
        waitForAgent(claude, status: "Blocked", in: window)
        XCTAssertFalse(toast.exists, "An already focused question stays quiet")
        _ = try gusttyCLI(binary, socket, ["terminals", "focus", writing])
        try report("PostToolUse", number: 7, to: claudeData, tool: "AskUserQuestion", toolID: "question")
        waitForAgent(claude, status: "Working", in: window)
        try report("Stop", number: 8, to: claudeData)
        waitForAgent(claude, status: "Done", in: window)
        waitForGroup("done", count: 1, in: window)
        XCTAssertFalse(toast.exists)
        let inspected = try gusttyCLI(binary, socket, ["agents", "inspect", claude])
        XCTAssertEqual((inspected["agent"] as? [String: Any])?["hasUnseenCompletion"] as? Bool, true)
        capture(window, named: "claude-03-quiet-completion")

        window.buttons["gustty-agent-\(claude)"].click()
        try waitForFocus(claudeTerminal, binary: binary, socket: socket)
        let seen = try gusttyCLI(binary, socket, ["agents", "inspect", claude])
        XCTAssertEqual((seen["agent"] as? [String: Any])?["hasUnseenCompletion"] as? Bool, false)
        waitForAgent(claude, status: "Idle", in: window)
        waitForGroup("idle", count: 1, in: window)
        XCTAssertFalse(window.buttons["gustty-agent-group-done"].exists)
        window.buttons["gustty-agent-group-idle"].click()
        waitForGroup("idle", count: 1, collapsed: true, in: window)
        XCTAssertTrue(window.buttons["gustty-agent-\(claude)"].waitForNonExistence(timeout: 5))
        XCTAssertEqual(try focusedID(binary, socket), claudeTerminal)
        // Explicit fixed mode makes all rows reappear in registration order.
        try updateConfig(configuration + "\ngustty-agent-sort = fixed\n")
        app.typeKey(",", modifierFlags: [.command, .shift])
        waitForAgent(claude, status: "Done", in: window)
        XCTAssertFalse(window.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'gustty-agent-group-'")).firstMatch.exists)
        XCTAssertLessThan(window.buttons["gustty-agent-\(codex)"].frame.minY,
                          window.buttons["gustty-agent-\(claude)"].frame.minY)
        XCTAssertEqual(try focusedID(binary, socket), claudeTerminal)
        XCTAssertEqual(window.frame, frame)
        capture(window, named: "claude-grouping-02-restored-fixed-order")
        try Data().write(to: claudeData.appendingPathComponent("exit"))
        XCTAssertTrue(window.buttons["gustty-agent-\(claude)"].waitForNonExistence(timeout: 5))
        waitForAgent(codex, status: "Working", source: "Codex", in: window)
        let finalPanes = window.textViews.allElementsBoundByIndex.sorted { $0.frame.minX < $1.frame.minX }
        waitForText("RETURNED CLAUDE", in: finalPanes[1])
        app.typeText("still-alive\n")
        waitForText("ECHO: still-alive", in: finalPanes[1])
        try Data().write(to: codexData.appendingPathComponent("exit"))
        XCTAssertTrue(window.buttons["gustty-agent-\(codex)"].waitForNonExistence(timeout: 5))
        waitForText("RETURNED CODEX", in: finalPanes[0])
        XCTAssertTrue(window.staticTexts["gustty-agents-empty"].exists)
        capture(window, named: "claude-04-provider-exits-shells-survive")
    }

    private func report(_ name: String, number: Int, to directory: URL, tool: String? = nil, toolID: String? = nil) throws {
        var payload = ["hook_event_name": name, "session_id": "desktop-\(directory.lastPathComponent)",
                       "prompt_id": "prompt-1", "turn_id": "turn-1"]
        payload["tool_name"] = tool
        payload["tool_use_id"] = toolID
        try JSONSerialization.data(withJSONObject: payload).write(
            to: directory.appendingPathComponent("\(number).json"), options: .atomic)
    }

    private func focusedID(_ binary: URL, _ socket: String) throws -> String? {
        let result = try gusttyCLI(binary, socket, ["terminals", "list"])
        let terminals = try XCTUnwrap(result["terminals"] as? [[String: Any]])
        return terminals.first { $0["isFocused"] as? Bool == true }?["id"] as? String
    }

    private func waitForFocus(_ id: String, binary: URL, socket: String) throws {
        for _ in 0..<50 {
            if try focusedID(binary, socket) == id { return }
            Thread.sleep(forTimeInterval: 0.1)
        }
        XCTAssertEqual(try focusedID(binary, socket), id)
    }

    @MainActor private func waitForAgent(_ id: String, status: String, source: String = "Claude Code", in window: XCUIElement) {
        let expected = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value BEGINSWITH %@ AND value CONTAINS %@", "\(status), ", ", \(source)"),
                                                object: window.buttons["gustty-agent-\(id)"])
        wait(for: [expected], timeout: 5)
    }

    @MainActor private func waitForGroup(_ group: String, count: Int, collapsed: Bool = false, in window: XCUIElement) {
        let value = "\(count) \(count == 1 ? "agent" : "agents"), \(collapsed ? "Collapsed" : "Expanded")"
        let expected = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", value),
                                                object: window.buttons["gustty-agent-group-\(group)"])
        wait(for: [expected], timeout: 5)
    }

    @MainActor private func waitForRow(_ id: String, title: String, value: String, width: Double, in window: XCUIElement) {
        let row = window.buttons["gustty-agent-\(id)"]
        let expected = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            row.label == title && row.value as? String == value && abs(row.frame.width - width) < 1
        }, object: row)
        wait(for: [expected], timeout: 10)
    }

    @MainActor private func waitForText(_ text: String, in element: XCUIElement) {
        let expected = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value CONTAINS %@", text), object: element)
        wait(for: [expected], timeout: 10)
    }

    @MainActor private func waitForProvider(_ provider: String, in terminal: XCUIElement, window: XCUIElement) throws {
        let started = "\(provider) TEST DOUBLE: started"
        let expected = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "value CONTAINS %@ OR value CONTAINS %@", started, "RETURNED \(provider)"),
            object: terminal)
        let result = XCTWaiter.wait(for: [expected], timeout: 10)
        let contents = terminal.value as? String ?? "<no terminal contents>"
        guard result == .completed, contents.contains(started) else {
            capture(window, named: "claude-launch-failure")
            throw NSError(domain: "GusttyClaudeUITests", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: "\(provider) fixture did not start: \(contents.prefix(2000))"])
        }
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
