import XCTest

/// Exercises the actual launch/exec/hook/socket/process-monitor path with a
/// deterministic provider substitute. The separate live check still needs Codex.
final class GusttyCodexUITests: GhosttyCustomConfigCase {
    @MainActor private var diagnosticContext: GusttyUITestFixture?

    @MainActor
    func testCodexHooksPreserveFocusAndProcessExitRemovesRow() throws {
        let context = try gusttyFixture("codex")
        diagnosticContext = context
        let appURL = context.appURL, binary = context.binary, socket = context.socket, runtime = context.runtime
        // The shell runner stages executable fixtures outside the sandboxed UI
        // process. Files we write here are data read by those executables.
        let providerDirectory = appURL.deletingLastPathComponent().appendingPathComponent("GusttyFixtures")
        // Use an ordinary zsh prompt and Ghostty's real automatic injection.
        // ZDOTDIR isolates startup files; the fixture executable is on PATH.
        try #"""
        unset HISTFILE
        # macOS login startup runs path_helper, which can reorder inherited PATH.
        # Set the fixture path after login startup and verify it before readiness.
        export PATH="$GUSTTY_CODEX_FIXTURE_BIN:/usr/bin:/bin"
        if [[ "$(whence -p codex)" != "$GUSTTY_CODEX_FIXTURE_BIN/codex" ]]; then
            print -u2 'GUSTTY FIXTURE PATH ERROR'
            return 1
        fi
        PROMPT='READY: $GUSTTY_TERMINAL_ID> '
        setopt PROMPT_SUBST
        printf '\033[2J\033[HREADY: %s\n' "$GUSTTY_TERMINAL_ID"
        """#.write(to: runtime.appendingPathComponent(".zshrc"), atomically: true, encoding: .utf8)
        try updateConfig("""
        command = /bin/zsh
        working-directory = \(runtime.path)
        macos-titlebar-style = tabs
        window-save-state = never
        confirm-close-surface = false
        shell-integration = zsh
        cursor-style-blink = false
        window-width = 100
        window-height = 28
        gustty-agent-notify-done = off
        """)
        let app = context.app
        app.launchEnvironment["GUSTTY_CODEX_FIXTURE"] = runtime.path
        app.launchEnvironment["GUSTTY_CODEX_FIXTURE_BIN"] = providerDirectory.path
        app.launchEnvironment["PATH"] = providerDirectory.path + ":/usr/bin:/bin"
        app.launchEnvironment["CODEX_THREAD_ID"] = ""
        app.launchEnvironment["GUSTTY_AGENT_ID"] = ""
        app.launchEnvironment["GUSTTY_DISABLE_CODEX_INTEGRATION"] = "0"
        app.launchEnvironment["ZDOTDIR"] = runtime.path
        app.launch()
        let window = app.windows.firstMatch
        XCTAssertTrue(window.waitForExistence(timeout: 15))
        waitForText("READY:", in: window.textViews.firstMatch)
        let terminal = try XCTUnwrap(focusedID(binary, socket))
        waitForText(terminal, in: window.textViews.firstMatch)
        app.typeText("codex --version\n")
        waitForText("codex-cli 0.167.1", in: window.textViews.firstMatch)
        let beforeLaunch = try gusttyCLI(binary, socket, ["agents", "list"])
        XCTAssertEqual((beforeLaunch["agents"] as? [[String: Any]])?.count, 0)
        app.typeText("codex\n")
        try waitForProvider(in: window)
        let listed = try gusttyCLI(binary, socket, ["agents", "list"])
        let agents = try XCTUnwrap(listed["agents"] as? [[String: Any]])
        XCTAssertEqual(agents.count, 1)
        let agent = try XCTUnwrap(agents.first?["id"] as? String)
        XCTAssertEqual(agents.first?["source"] as? String, "codex")
        waitForAgent(agent, status: "Unknown", in: window)
        app.typeKey("d", modifierFlags: .command)
        let split = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in window.textViews.count == 2 }, object: nil)
        let splitResult = XCTWaiter.wait(for: [split], timeout: 10)
        if splitResult != .completed { diagnose(window, named: "codex-split-failure") }
        XCTAssertEqual(splitResult, .completed, "Command-D must create a second terminal")
        let writing = try XCTUnwrap(focusedID(binary, socket))
        XCTAssertNotEqual(terminal, writing)
        let panes = window.textViews.allElementsBoundByIndex.sorted { $0.frame.minX < $1.frame.minX }
        waitForText(writing, in: panes[1])

        try report("UserPromptSubmit", number: 1, to: runtime)
        waitForAgent(agent, status: "Working", in: window)
        XCTAssertEqual(try focusedID(binary, socket), writing)
        capture(window, named: "codex-01-launched-working")
        app.typeText("print -r -- ECHO: preserve-")
        try report("PermissionRequest", number: 2, to: runtime)
        waitForAgent(agent, status: "Blocked", in: window)
        let toast = window.buttons["gustty-toast-\(agent)"]
        XCTAssertTrue(toast.waitForExistence(timeout: 5))
        window.buttons["gustty-dismiss-toast-\(agent)"].click()
        XCTAssertTrue(toast.waitForNonExistence(timeout: 5))
        XCTAssertEqual(try focusedID(binary, socket), writing)
        app.typeText("focus\n")
        waitForText("ECHO: preserve-focus", in: panes[1])
        try report("PreModelRequest", number: 3, to: runtime)
        waitForAgent(agent, status: "Working", in: window)
        app.typeText("print -r -- ECHO: preserve-async-")
        try report("PreToolUse", number: 4, to: runtime, tool: "request_user_input_async", toolID: "question")
        waitForAgent(agent, status: "Blocked", in: window)
        try report("PostToolUse", number: 5, to: runtime, tool: "request_user_input_async", toolID: "question")
        try report("PreModelRequest", number: 6, to: runtime)
        try report("Stop", number: 7, to: runtime)
        waitForText("CODEX TEST DOUBLE: handled 7", in: panes[0])
        waitForAgent(agent, status: "Blocked", in: window)
        XCTAssertTrue(toast.waitForExistence(timeout: 5))
        XCTAssertEqual(window.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'gustty-toast-'")).count, 1)
        // Retain the row's hover appearance while proving typing stays in the other pane.
        window.buttons["gustty-agent-\(agent)"].hover()
        XCTAssertEqual(try focusedID(binary, socket), writing)
        app.typeText("focus\n")
        waitForText("ECHO: preserve-async-focus", in: panes[1])
        capture(window, named: "codex-02-async-question-keeps-focus")

        window.buttons["gustty-agent-\(agent)"].click()
        for _ in 0..<50 {
            if try focusedID(binary, socket) == terminal { break }
            Thread.sleep(forTimeInterval: 0.1)
        }
        XCTAssertEqual(try focusedID(binary, socket), terminal)
        XCTAssertTrue(toast.waitForNonExistence(timeout: 5))
        try report("UserPromptSubmit", number: 8, to: runtime)
        try report("PreModelRequest", number: 9, to: runtime)
        waitForAgent(agent, status: "Working", in: window)
        try report("Stop", number: 10, to: runtime)
        waitForAgent(agent, status: "Idle", in: window)
        XCTAssertFalse(toast.exists, "Completion must not create a toast")
        capture(window, named: "codex-03-completed-explicit-focus")

        try Data().write(to: runtime.appendingPathComponent("exit"))
        XCTAssertTrue(window.buttons["gustty-agent-\(agent)"].waitForNonExistence(timeout: 5))
        // The provider exits 7. A plain command preserves that status and shell.
        app.typeText("print -r -- CODEX-EXIT:$?\n")
        waitForText("CODEX-EXIT:7", in: panes[0])
        _ = try gusttyCLI(binary, socket, ["terminals", "inspect", terminal])
        app.typeText("print -r -- ECHO: still-alive\n")
        waitForText("ECHO: still-alive", in: panes[0])
        XCTAssertEqual(window.textViews.count, 2)
        XCTAssertTrue(window.staticTexts["gustty-agents-empty"].exists)
        capture(window, named: "codex-04-process-exit-terminal-survives")
    }

    private func report(_ name: String, number: Int, to directory: URL, tool: String = "Bash", toolID: String? = nil) throws {
        var payload = ["hook_event_name": name, "session_id": "desktop-test", "turn_id": "turn-1", "tool_name": tool]
        if let toolID { payload["tool_use_id"] = toolID }
        try JSONSerialization.data(withJSONObject: payload).write(
            to: directory.appendingPathComponent("\(number).json"), options: .atomic)
    }

    private func focusedID(_ binary: URL, _ socket: String) throws -> String? {
        let result = try gusttyCLI(binary, socket, ["terminals", "list"])
        let terminals = try XCTUnwrap(result["terminals"] as? [[String: Any]])
        return terminals.first { $0["isFocused"] as? Bool == true }?["id"] as? String
    }

    @MainActor private func waitForAgent(_ id: String, status: String, in window: XCUIElement) {
        let expected = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "value BEGINSWITH %@ AND value ENDSWITH %@", "\(status), ", ", Codex"),
            object: window.buttons["gustty-agent-\(id)"])
        let result = XCTWaiter.wait(for: [expected], timeout: 5)
        if result != .completed { diagnose(window, named: "codex-\(status.lowercased())-failure") }
        XCTAssertEqual(result, .completed, "Expected \(status); actual row value: \(window.buttons["gustty-agent-\(id)"].value ?? "missing")")
    }

    @MainActor private func diagnose(_ window: XCUIElement, named name: String) {
        guard let context = diagnosticContext else { return }
        var details = "App state: \(context.app.state.rawValue)\n"
        for command in ["terminals", "agents", "windows"] {
            do {
                let response = try gusttyCLI(context.binary, context.socket, [command, "list"])
                let data = try JSONSerialization.data(withJSONObject: response, options: [.prettyPrinted, .sortedKeys])
                details += "\n\(command):\n\(String(data: data, encoding: .utf8) ?? "<invalid UTF-8>")\n"
            } catch { details += "\n\(command): \(error)\n" }
        }
        details += "\nTerminal contents:\n" + window.textViews.allElementsBoundByIndex
            .map { $0.value as? String ?? "" }.joined(separator: "\n---\n")
        let attachment = XCTAttachment(string: details)
        attachment.name = name + "-state"
        attachment.lifetime = .keepAlways
        add(attachment)
        capture(window, named: name)
    }

    @MainActor private func waitForText(_ text: String, in element: XCUIElement) {
        let expected = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value CONTAINS %@", text), object: element)
        wait(for: [expected], timeout: 10)
    }

    @MainActor private func waitForProvider(in window: XCUIElement) throws {
        let terminal = window.textViews.firstMatch
        let started = "CODEX TEST DOUBLE: started"
        let expected = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "value CONTAINS %@", started),
            object: terminal)
        let result = XCTWaiter.wait(for: [expected], timeout: 10)
        let contents = terminal.value as? String ?? "<no terminal contents>"
        guard result == .completed, contents.contains(started) else {
            capture(window, named: "codex-launch-failure")
            throw NSError(domain: "GusttyCodexUITests", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: "Codex fixture did not start. Terminal: \(contents.prefix(2000))"])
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
