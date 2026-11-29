import XCTest

/// Runs real shell startup, provider launchers, hooks, and AppKit restoration
/// against offline providers. No accounts, model calls, or personal history.
final class GusttyAgentRestorationUITests: GhosttyCustomConfigCase {
    @MainActor
    func testExactSessionsResumeInTheirPanesAndExitedAgentsStayClosed() throws {
        let context = try gusttyFixture("resume", kind: .restoration)
        let appURL = context.appURL, binary = context.binary, socket = context.socket, runtime = context.runtime
        let project = runtime.appendingPathComponent("project")
        try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
        try #"""
        unset HISTFILE
        export PATH="$GUSTTY_RESUME_FIXTURE_BIN:/usr/bin:/bin"
        PROMPT='SHELL READY> '
        """#.write(to: runtime.appendingPathComponent(".zshrc"), atomically: true, encoding: .utf8)
        let config = """
        command = /bin/zsh
        working-directory = \(runtime.path)
        macos-titlebar-style = tabs
        window-save-state = always
        confirm-close-surface = false
        shell-integration = zsh
        cursor-style-blink = false
        window-width = 110
        window-height = 28
        """
        try updateConfig(config)
        let app = context.app
        configureFixture(app, appURL: appURL, runtime: runtime)
        app.launch()
        var window = app.windows.firstMatch
        XCTAssertTrue(window.waitForExistence(timeout: 15))
        waitForText("SHELL READY", in: window.textViews.firstMatch)
        app.typeText("codex --model fixture\n")
        waitForText("AGENT READY: codex before", in: window.textViews.firstMatch)
        app.typeText("done\n")
        waitForText("AGENT DONE", in: window.textViews.firstMatch)
        app.typeKey("d", modifierFlags: .command)
        XCTAssertTrue(window.wait(for: \.textViews.count, toEqual: 2, timeout: 10))
        capture(window, "resume-01-before-main")
        _ = try gusttyCLI(binary, socket, ["windows", "create", "--directory", project.path])
        window = app.windows.firstMatch
        waitForText("SHELL READY", in: window.textViews.firstMatch)
        app.typeText("\"$GUSTTY_CLI\" +gustty agents run-claude -- --model fixture\n")
        waitForText("AGENT READY: claude before", in: window.textViews.firstMatch)
        app.typeText("question\n")
        waitForText("AGENT WAITING", in: window.textViews.firstMatch)
        let initial = try agents(binary, socket)
        XCTAssertEqual(initial.count, 2)
        XCTAssertEqual(initial.first { $0["source"] as? String == "codex" }?["status"] as? String, "done")
        XCTAssertEqual(initial.first { $0["source"] as? String == "claude" }?["status"] as? String, "blocked")
        let codexPane = try XCTUnwrap(initial.first { $0["source"] as? String == "codex" }?["terminalID"] as? String)
        let claudePane = try XCTUnwrap(initial.first { $0["source"] as? String == "claude" }?["terminalID"] as? String)
        capture(window, "resume-02-before-project")
        quit(app)

        app.launchEnvironment["GUSTTY_RESUME_FIXTURE_PHASE"] = "after"
        app.launch()
        window = app.windows.firstMatch
        XCTAssertTrue(window.waitForExistence(timeout: 15))
        waitForAgentCount(2, binary, socket)
        _ = try gusttyCLI(binary, socket, ["terminals", "focus", claudePane])
        window = app.windows.firstMatch
        waitForText("AGENT READY: claude after", in: window.textViews.firstMatch)
        let resumed = try agents(binary, socket)
        XCTAssertEqual(Set(resumed.compactMap { $0["terminalID"] as? String }), Set(initial.compactMap { $0["terminalID"] as? String }))
        XCTAssertTrue(Set(resumed.compactMap { $0["id"] as? String }).isDisjoint(with: Set(initial.compactMap { $0["id"] as? String })))
        XCTAssertEqual(resumed.first { $0["source"] as? String == "codex" }?["status"] as? String, "done")
        XCTAssertEqual(resumed.first { $0["source"] as? String == "claude" }?["status"] as? String, "unknown")
        XCTAssertEqual(resumed.first { $0["source"] as? String == "claude" }?["statusDetail"] as? String, "Interrupted")
        XCTAssertTrue(resumed.allSatisfy { $0["hasUnseenCompletion"] as? Bool == false })
        capture(window, "resume-03-after-project")
        _ = try gusttyCLI(binary, socket, ["terminals", "focus", codexPane])
        window = app.windows.firstMatch
        XCTAssertTrue(window.wait(for: \.textViews.count, toEqual: 2, timeout: 10))
        let panes = window.textViews.allElementsBoundByIndex.sorted { $0.frame.minX < $1.frame.minX }
        waitForText("AGENT READY: codex after", in: panes[0])
        waitForText("SHELL READY", in: panes[1])
        let records = try launches(runtime)
        XCTAssertEqual(records.count, 4, "Exactly one launch per live session per app lifetime")
        for source in ["codex", "claude"] {
            let pair = records.filter { $0["provider"] as? String == source }
            XCTAssertEqual(pair.count, 2)
            XCTAssertEqual(pair[0]["session"] as? String, pair[1]["session"] as? String)
            XCTAssertEqual(pair[0]["directory"] as? String, pair[1]["directory"] as? String)
            XCTAssertNotEqual(pair[0]["pid"] as? Int, pair[1]["pid"] as? Int)
        }
        _ = try gusttyCLI(binary, socket, ["terminals", "focus", codexPane])
        app.typeText("question\n")
        waitForText("AGENT WAITING", in: panes[0])
        let codex = try XCTUnwrap(agents(binary, socket).first { $0["terminalID"] as? String == codexPane })
        XCTAssertEqual(codex["status"] as? String, "blocked", "Resumed sessions must still deliver status hooks")
        capture(window, "resume-04-after-main-blocked")
        app.typeText("exit\n")
        waitForAgentCount(1, binary, socket)
        app.typeKey("t", modifierFlags: .command)
        XCTAssertTrue(window.wait(for: \.tabs.count, toEqual: 2, timeout: 10))
        waitForText("SHELL READY", in: window.textViews.firstMatch)
        XCTAssertEqual(try launches(runtime).count, 4, "New tabs must not inherit resumption")
        quit(app)

        app.launchEnvironment["GUSTTY_RESUME_FIXTURE_PHASE"] = "after-exit"
        app.launch()
        window = app.windows.firstMatch
        XCTAssertTrue(window.waitForExistence(timeout: 15))
        waitForText("SHELL READY", in: window.textViews.firstMatch)
        waitForAgentCount(1, binary, socket)
        let remaining = try XCTUnwrap(agents(binary, socket).first)
        XCTAssertEqual(remaining["source"] as? String, "claude")
        XCTAssertEqual(remaining["statusDetail"] as? String, "Interrupted", "Repeated restarts preserve the last activity")
        XCTAssertEqual(remaining["hasUnseenCompletion"] as? Bool, false)
        let launched = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            (try? self.launches(runtime).count) == 5
        }, object: nil)
        wait(for: [launched], timeout: 15)
        XCTAssertEqual(try launches(runtime).count, 5, "An exited Codex session must not return")
        capture(window, "resume-05-exited-agent-stays-closed")
        quit(app)

        try updateConfig(config.replacingOccurrences(of: "window-save-state = always", with: "window-save-state = never"))
        app.launchEnvironment["GUSTTY_RESUME_FIXTURE_PHASE"] = "never"
        app.launch()
        window = app.windows.firstMatch
        XCTAssertTrue(window.waitForExistence(timeout: 15))
        waitForText("SHELL READY", in: window.textViews.firstMatch)
        XCTAssertEqual(try agents(binary, socket).count, 0)
        XCTAssertEqual(try launches(runtime).count, 5)
        capture(window, "resume-06-never")
        quit(app)
    }

    @MainActor
    func testUnusedCodexReopensAcrossRestartsThenResumesItsFirstConversation() throws {
        let context = try gusttyFixture("unused", kind: .restoration)
        let appURL = context.appURL, binary = context.binary, socket = context.socket, runtime = context.runtime
        try #"""
        unset HISTFILE
        export PATH="$GUSTTY_RESUME_FIXTURE_BIN:/usr/bin:/bin"
        PROMPT='SHELL READY> '
        """#.write(to: runtime.appendingPathComponent(".zshrc"), atomically: true, encoding: .utf8)
        try updateConfig("""
        command = /bin/zsh
        working-directory = \(runtime.path)
        window-save-state = always
        confirm-close-surface = false
        shell-integration = zsh
        cursor-style-blink = false
        window-width = 110
        window-height = 28
        """)
        let app = context.app
        configureFixture(app, appURL: appURL, runtime: runtime)
        var terminalID: String?
        for (index, phase) in ["before", "after", "again", "conversation", "after-exit", "after-unused-exit"].enumerated() {
            app.launchEnvironment["GUSTTY_RESUME_FIXTURE_PHASE"] = phase
            app.launch()
            let window = app.windows.firstMatch
            XCTAssertTrue(window.waitForExistence(timeout: 15))
            let terminal = window.textViews.firstMatch
            if phase == "after-exit" || phase == "after-unused-exit" {
                waitForText("SHELL READY", in: terminal)
                XCTAssertEqual(try agents(binary, socket).count, 0)
                XCTAssertEqual(try launches(runtime).count, phase == "after-exit" ? 4 : 5,
                               "Exiting Codex must clear both kinds of saved reference")
                if phase == "after-exit" {
                    app.typeText("codex --model unstarted\n")
                    waitForText("AGENT READY: codex after-exit", in: terminal)
                    app.typeText("exit\n")
                    waitForText("SHELL READY", in: terminal)
                    waitForAgentCount(0, binary, socket)
                }
            } else {
                if phase == "before" {
                    waitForText("SHELL READY", in: terminal)
                    app.typeText("codex --model unstarted\n")
                }
                waitForText("AGENT READY: codex \(phase)", in: terminal)
                let current = try agents(binary, socket)
                XCTAssertEqual(current.count, 1)
                let agent = try XCTUnwrap(current.first)
                if let terminalID { XCTAssertEqual(agent["terminalID"] as? String, terminalID) }
                terminalID = try XCTUnwrap(agent["terminalID"] as? String)
                XCTAssertEqual(agent["status"] as? String, phase == "conversation" ? "done" : "unknown")
                XCTAssertEqual(agent["hasUnseenCompletion"] as? Bool, false)
                if phase == "again" {
                    app.typeText("done\n")
                    waitForText("AGENT DONE", in: terminal)
                    XCTAssertEqual(try agents(binary, socket).first?["status"] as? String, "done")
                } else if phase == "conversation" {
                    app.typeText("exit\n")
                    waitForText("SHELL READY", in: terminal)
                    waitForAgentCount(0, binary, socket)
                }
            }
            capture(window, "unused-\(index + 1)-\(phase)")
            quit(app)
        }
        let records = try launches(runtime)
        XCTAssertEqual(records.count, 5)
        XCTAssertEqual(Set(records.compactMap { $0["terminal"] as? String }), Set([try XCTUnwrap(terminalID)]))
        XCTAssertEqual(Set(records.compactMap { $0["directory"] as? String }), Set([runtime.path]))
        XCTAssertEqual(Set(records.compactMap { $0["pid"] as? Int }).count, 5)
        XCTAssertEqual(Set(records.prefix(3).compactMap { $0["session"] as? String }).count, 3)
        for record in records.prefix(3) { XCTAssertEqual(record["arguments"] as? [String], ["--model", "unstarted"]) }
        let sessionID = try XCTUnwrap(records[2]["session"] as? String)
        XCTAssertEqual(records[3]["arguments"] as? [String], ["--model", "unstarted", "resume", sessionID])
        XCTAssertEqual(records[4]["arguments"] as? [String], ["--model", "unstarted"])
    }

    @MainActor
    func testResumeLastWithoutAPromptRestoresTheSelectedConversation() throws {
        let context = try gusttyFixture("selection", kind: .restoration)
        let appURL = context.appURL, binary = context.binary, socket = context.socket, runtime = context.runtime
        try #"""
        unset HISTFILE
        export PATH="$GUSTTY_RESUME_FIXTURE_BIN:/usr/bin:/bin"
        PROMPT='SHELL READY> '
        """#.write(to: runtime.appendingPathComponent(".zshrc"), atomically: true, encoding: .utf8)
        try updateConfig("""
        command = /bin/zsh
        working-directory = \(runtime.path)
        window-save-state = always
        confirm-close-surface = false
        shell-integration = zsh
        cursor-style-blink = false
        window-width = 110
        window-height = 28
        """)
        let app = context.app
        configureFixture(app, appURL: appURL, runtime: runtime)
        let home = runtime.appendingPathComponent("codex-home")
        app.launchEnvironment["CODEX_HOME"] = home.path
        app.launchEnvironment["GUSTTY_RESUME_FIXTURE_SELECTION"] = "1"
        app.launch()
        var window = app.windows.firstMatch
        XCTAssertTrue(window.waitForExistence(timeout: 15))
        waitForText("SHELL READY", in: window.textViews.firstMatch)
        app.typeText("codex resume --last\n")
        waitForText("AGENT READY: codex before", in: window.textViews.firstMatch)
        let initial = try XCTUnwrap(agents(binary, socket).first)
        XCTAssertEqual(initial["statusDetail"] as? String, "Waiting for hooks")
        capture(window, "selection-1-before-any-prompt")
        quit(app)
        // A different history is now newer. Restore must still select the one
        // held open by that pane, without replaying the original --last selector.
        let newer = home.appendingPathComponent("sessions/2026/11/15/rollout-2026-11-15T13-00-00-31234567-89ab-4cde-8fab-0123456789ab.jsonl")
        try Data("newer, unrelated fixture".utf8).write(to: newer)
        app.launchEnvironment["GUSTTY_RESUME_FIXTURE_PHASE"] = "after"
        app.launch()
        window = app.windows.firstMatch
        XCTAssertTrue(window.waitForExistence(timeout: 15))
        waitForText("AGENT READY: codex after", in: window.textViews.firstMatch)
        let resumed = try XCTUnwrap(agents(binary, socket).first)
        XCTAssertEqual(resumed["terminalID"] as? String, initial["terminalID"] as? String)
        XCTAssertEqual(resumed["statusDetail"] as? String, "Restored")
        XCTAssertEqual(resumed["hasUnseenCompletion"] as? Bool, false)
        let records = try launches(runtime)
        XCTAssertEqual(records.count, 2)
        XCTAssertEqual(records[0]["session"] as? String, records[1]["session"] as? String)
        XCTAssertEqual(records[1]["arguments"] as? [String], ["resume", try XCTUnwrap(records[0]["session"] as? String)])
        XCTAssertEqual(records[0]["directory"] as? String, records[1]["directory"] as? String)
        XCTAssertNotEqual(records[0]["pid"] as? Int, records[1]["pid"] as? Int)
        capture(window, "selection-2-restored-exact-history")
        // Clear this scenario's saved workspace for the next test in this app.
        app.typeText("exit\n")
        waitForAgentCount(0, binary, socket)
        quit(app)
        try updateConfig("""
        command = /bin/zsh
        working-directory = \(runtime.path)
        window-save-state = never
        confirm-close-surface = false
        shell-integration = zsh
        """)
        app.launch()
        window = app.windows.firstMatch
        XCTAssertTrue(window.waitForExistence(timeout: 15))
        waitForText("SHELL READY", in: window.textViews.firstMatch)
        XCTAssertEqual(try launches(runtime).count, 2)
        quit(app)
    }

    @MainActor
    private func configureFixture(_ app: XCUIApplication, appURL: URL, runtime: URL) {
        app.launchEnvironment["GHOSTTY_CLEAR_USER_DEFAULTS"] = nil
        app.launchEnvironment["GUSTTY_DISABLE_CODEX_INTEGRATION"] = "0"
        app.launchEnvironment["GUSTTY_RESUME_FIXTURE"] = runtime.path
        app.launchEnvironment["GUSTTY_RESUME_FIXTURE_BIN"] = appURL.deletingLastPathComponent().appendingPathComponent("GusttyResumeFixtures").path
        app.launchEnvironment["GUSTTY_RESUME_FIXTURE_PHASE"] = "before"
        app.launchEnvironment["ZDOTDIR"] = runtime.path
    }

    private func agents(_ binary: URL, _ socket: String) throws -> [[String: Any]] {
        try XCTUnwrap(gusttyCLI(binary, socket, ["agents", "list"])["agents"] as? [[String: Any]])
    }

    private func launches(_ runtime: URL) throws -> [[String: Any]] {
        let text = try String(contentsOf: runtime.appendingPathComponent("launches.jsonl"), encoding: .utf8)
        let attachment = XCTAttachment(string: text)
        attachment.name = "provider-launches"
        attachment.lifetime = .keepAlways
        add(attachment)
        return try text.split(separator: "\n").map { try XCTUnwrap(JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any]) }
    }

    @MainActor private func waitForAgentCount(_ count: Int, _ binary: URL, _ socket: String) {
        let expectation = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            (try? self.agents(binary, socket).count) == count
        }, object: nil)
        wait(for: [expectation], timeout: 15)
    }

    @MainActor private func waitForText(_ text: String, in element: XCUIElement) {
        let expectation = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value CONTAINS %@", text), object: element)
        wait(for: [expectation], timeout: 15)
    }

    @MainActor private func quit(_ app: XCUIApplication) {
        app.typeKey("q", modifierFlags: .command)
        XCTAssertTrue(app.wait(for: .notRunning, timeout: 15))
    }

    @MainActor private func capture(_ window: XCUIElement, _ name: String) {
        let attachment = XCTAttachment(screenshot: window.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
