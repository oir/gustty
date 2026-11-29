import XCTest

final class GusttyAgentsUITests: GhosttyCustomConfigCase {
    @MainActor
    func testAgentGroupsKeepSeparateFramesDuringActivityChanges() throws {
        let context = try gusttyFixture("agent-group-layout")
        try updateConfig("""
        command = /bin/cat
        window-save-state = never
        confirm-close-surface = false
        shell-integration = none
        window-width = 100
        window-height = 30
        gustty-sidebar-width = 180
        gustty-agent-sort = priority
        gustty-agent-notify-needs-input = off
        gustty-agent-notify-done = off
        """)
        let app = context.app, binary = context.binary, socket = context.socket
        func cli(_ args: [String]) throws -> [String: Any] { try gusttyCLI(binary, socket, args) }
        app.launch()
        let window = app.windows.firstMatch
        XCTAssertTrue(window.waitForExistence(timeout: 15))
        let firstTerminal = try XCTUnwrap(focusedID(binary, socket))
        var terminals = [firstTerminal]
        var agents = [try agentID(cli(["agents", "add-fixture", firstTerminal, "First agent"]))]
        for name in ["Second agent", "Third agent"] {
            let split = try cli(["panes", "split-terminal", firstTerminal, "right", "--no-focus"])
            let terminal = try XCTUnwrap((split["pane"] as? [String: Any])?["id"] as? String)
            terminals.append(terminal)
            agents.append(try agentID(cli(["agents", "add-fixture", terminal, name])))
        }
        let states = [
            ["done", "working", "working"], ["working", "done", "blocked"],
            ["done", "done", "working"], ["blocked", "working", "done"],
            ["done", "unknown", "blocked"], ["working", "working", "working"]
        ]
        for round in 0..<18 {
            for (agent, status) in zip(agents, states[round % states.count]) {
                _ = try cli(["agents", "report", agent, status])
            }
            // Verify actual rendered geometry after headings disappear/reappear
            // and rows move between sections, not just the grouping model.
            let settled = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
                let buttons = window.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "gustty-agent-"))
                    .allElementsBoundByIndex
                guard agents.allSatisfy({ id in buttons.contains { $0.identifier == "gustty-agent-\(id)" } }) else { return false }
                let frames = buttons.map(\.frame).sorted { $0.minY < $1.minY }
                return frames.allSatisfy { $0.height > 15 && $0.width > 50 }
                    && zip(frames, frames.dropFirst()).allSatisfy { $0.maxY + 7 <= $1.minY }
            }, object: nil)
            guard XCTWaiter.wait(for: [settled], timeout: 3) == .completed else {
                capture(window, named: "agent-group-layout-overlap-round-\(round)")
                XCTFail("Agent rows/headings overlap or lose spacing after activity round \(round)")
                return
            }
            if [0, 3, 12].contains(round) { capture(window, named: "agent-group-layout-round-\(round)") }
        }
        XCTAssertEqual(try focusedID(binary, socket), firstTerminal)
        func waitForOrder(_ ids: [String]) {
            let ordered = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
                let rows = ids.map { window.buttons["gustty-agent-\($0)"] }
                guard rows.allSatisfy(\.exists) else { return false }
                let frames = rows.map(\.frame)
                return zip(frames, frames.dropFirst()).allSatisfy { $0.maxY < $1.minY }
            }, object: nil)
            wait(for: [ordered], timeout: 5)
        }
        waitForOrder(Array(agents.reversed()))
        _ = try cli(["agents", "report", agents[0], "working"])
        waitForOrder(Array(agents.reversed()))
        for agent in agents { _ = try cli(["agents", "report", agent, "done"]) }
        window.buttons["gustty-agent-\(agents[2])"].click()
        try waitForFocus(terminals[2], binary, socket)
        waitForOrder([agents[1], agents[2], agents[0]])
        window.buttons["gustty-agent-\(agents[1])"].click()
        try waitForFocus(terminals[1], binary, socket)
        waitForOrder([agents[1], agents[2], agents[0]])
        XCTAssertFalse(window.buttons["gustty-agent-group-done"].exists)
        window.buttons["gustty-agent-\(agents[0])"].click()
        try waitForFocus(firstTerminal, binary, socket)
        waitForOrder([agents[1], agents[2], agents[0]])
        capture(window, named: "agent-group-layout-after-activity")
    }

    @MainActor
    func testAgentDensityReloadKeepsFocusAndFolderDetails() throws {
        let context = try gusttyFixture("agent-density")
        let project = context.runtime.appendingPathComponent("density-project")
        try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
        let script = context.runtime.appendingPathComponent("terminal.sh")
        try #"""
        printf '\033]2;Codex\007\033]7;file://localhost%s\007' "$PWD"
        printf 'READY: sidebar density\n'
        while IFS= read -r line; do printf 'ECHO: %s\n' "$line"; done
        """#.write(to: script, atomically: true, encoding: .utf8)
        let quoted = "'" + script.path.replacingOccurrences(of: "'", with: "'\\''") + "'"
        let baseConfig = """
        command = /bin/sh \(quoted)
        working-directory = \(project.path)
        window-save-state = never
        confirm-close-surface = false
        shell-integration = none
        cursor-style-blink = false
        window-width = 100
        window-height = 28
        gustty-agent-notify-needs-input = off
        gustty-agent-notify-done = off
        gustty-agent-sort = priority
        gustty-agent-icon = none
        gustty-agent-status-display = text
        gustty-sidebar-width = 280
        theme = Gruvbox Light
        """
        try updateConfig(baseConfig)
        let app = context.app, binary = context.binary, socket = context.socket
        func cli(_ args: [String]) throws -> [String: Any] { try gusttyCLI(binary, socket, args) }
        app.launch()
        var window = app.windows.firstMatch
        XCTAssertTrue(window.waitForExistence(timeout: 15))
        waitForText("READY:", in: window.textViews.firstMatch)
        let firstTerminal = try XCTUnwrap(focusedID(binary, socket))
        let first = try agentID(cli(["agents", "add-fixture", firstTerminal, "gustty"]))
        _ = try cli(["agents", "report", first, "blocked"])
        for name in ["Review focus", "A much longer session title to check truncation"] {
            app.typeKey("t", modifierFlags: .command)
            window = app.windows.firstMatch
            waitForText("READY:", in: window.textViews.firstMatch)
            let terminal = try XCTUnwrap(focusedID(binary, socket))
            let agent = try agentID(cli(["agents", "add-fixture", terminal, name]))
            _ = try cli(["agents", "report", agent, "working"])
        }
        _ = try cli(["terminals", "focus", firstTerminal])
        window = app.windows.firstMatch
        let row = window.buttons["gustty-agent-\(first)"]
        waitForLabel(first, title: "gustty", project: "density-project", in: window)
        XCTAssertTrue(row.wait(for: \.isSelected, toEqual: true, timeout: 5))
        let comfortableHeight = row.frame.height
        capture(window, named: "density-01-comfortable-light")

        func reload(_ settings: String, until condition: @escaping () -> Bool) throws {
            try updateConfig(baseConfig + "\n" + settings + "\n")
            app.typeKey(",", modifierFlags: [.command, .shift])
            let applied = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in condition() }, object: nil)
            wait(for: [applied], timeout: 10)
            XCTAssertEqual(try focusedID(binary, socket), firstTerminal)
            XCTAssertTrue(row.isSelected)
            XCTAssertFalse(app.windows["Configuration Errors"].exists)
        }
        try reload("gustty-agent-density = tight") { row.frame.height < comfortableHeight - 2 }
        let tightHeight = row.frame.height
        capture(window, named: "density-02-tight-light")
        try reload("gustty-agent-density = compact") { row.frame.height < tightHeight - 10 }
        let compactHeight = row.frame.height
        let wideWidth = row.frame.width
        waitForLabel(first, title: "gustty", project: "density-project", in: window)
        capture(window, named: "density-03-compact-wide-light")

        try reload("gustty-agent-density = compact\ngustty-sidebar-width = 180") { row.frame.width < wideWidth - 80 }
        XCTAssertEqual(row.frame.height, compactHeight, accuracy: 1)
        waitForLabel(first, title: "gustty", project: "density-project", in: window)
        capture(window, named: "density-04-compact-narrow-light")
        try reload("""
        gustty-agent-density = compact
        gustty-agent-show-folder = false
        gustty-agent-icon = color
        gustty-agent-status-display = both
        theme = Gruvbox Dark
        """) { !(row.value as? String ?? "").contains("density-project") && row.frame.width > wideWidth - 2 }
        XCTAssertEqual(row.frame.height, compactHeight, accuracy: 1)
        capture(window, named: "density-05-compact-both-dark-no-folder")
        try reload("""
        gustty-agent-density = compact
        gustty-agent-icon = color
        gustty-agent-status-display = icons
        gustty-sidebar-width = 120
        theme = Gruvbox Dark
        """) { row.frame.width < 100 }
        XCTAssertEqual(row.frame.height, compactHeight, accuracy: 1)
        capture(window, named: "density-06-compact-minimum-width-icons")

        // Group collapse, row activation and normal terminal input still work.
        let working = window.buttons["gustty-agent-group-working"]
        working.click()
        wait(for: [XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", "2 agents, Collapsed"),
                                            object: working)], timeout: 5)
        working.click()
        wait(for: [XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", "2 agents, Expanded"),
                                            object: working)], timeout: 5)
        row.click()
        app.typeText("density-input\n")
        waitForText("ECHO: density-input", in: window.textViews.firstMatch)
        try reload("gustty-agent-density =") { abs(row.frame.height - comfortableHeight) < 1 }
        capture(window, named: "density-07-reset-restores-comfortable")
    }

    @MainActor
    func testConfiguredAttentionShortcutsReloadAndRespectGhosttyKeyTables() throws {
        let context = try gusttyFixture("agent-keybindings")
        let script = context.runtime.appendingPathComponent("terminal.sh")
        try #"""
        printf 'READY: keybinding fixture\n'
        while IFS= read -r line; do printf 'ECHO: %s\n' "$line"; done
        """#.write(to: script, atomically: true, encoding: .utf8)
        let quoted = "'" + script.path.replacingOccurrences(of: "'", with: "'\\''") + "'"
        let baseConfig = """
        command = /bin/sh \(quoted)
        window-save-state = never
        confirm-close-surface = false
        shell-integration = none
        window-width = 110
        window-height = 35
        gustty-agent-notify-needs-input = off
        keybind = super+alt+a=text:ordinary-binding
        keybind = ctrl+x=activate_key_table_once:attention-test
        keybind = attention-test/ctrl+j=text:table-binding
        gustty-keybind = clear
        gustty-agent-sort = fixed
        theme = Gruvbox Dark
        """
        try updateConfig(baseConfig + "\ngustty-keybind = ctrl+j=focus_next_attention\n")
        let app = context.app, binary = context.binary, socket = context.socket
        func cli(_ args: [String]) throws -> [String: Any] { try gusttyCLI(binary, socket, args) }
        app.launch()
        var window = app.windows.firstMatch
        XCTAssertTrue(window.waitForExistence(timeout: 15))
        waitForText("READY:", in: window.textViews.firstMatch)
        let original = try XCTUnwrap(focusedID(binary, socket))
        app.typeKey("t", modifierFlags: .command)
        let targetTerminal = try XCTUnwrap(focusedID(binary, socket))
        let target = try agentID(cli(["agents", "add-fixture", targetTerminal, "Attention target"]))
        _ = try cli(["terminals", "focus", original])
        _ = try cli(["agents", "report", target, "blocked"])
        window = app.windows.firstMatch
        app.typeKey("a", modifierFlags: [.command, .option])
        app.typeKey(.return, modifierFlags: [])
        waitForText("ECHO: ordinary-binding", in: window.textViews.firstMatch)
        XCTAssertEqual(try focusedID(binary, socket), original, "Clearing Gustty defaults releases the shortcut to Ghostty")
        XCTAssertFalse(window.buttons["gustty-agent-\(target)"].isSelected)
        capture(window, named: "keybindings-01-ordinary-binding-preserved")

        app.typeKey("x", modifierFlags: .control)
        app.typeKey("j", modifierFlags: .control)
        app.typeKey(.return, modifierFlags: [])
        waitForText("ECHO: table-binding", in: window.textViews.firstMatch)
        XCTAssertEqual(try focusedID(binary, socket), original, "An active Ghostty key table takes precedence")
        app.typeText("preserved-draft")
        app.typeKey("j", modifierFlags: .control)
        try waitForFocus(targetTerminal, binary, socket)
        window = app.windows.firstMatch
        XCTAssertTrue(window.buttons["gustty-agent-\(target)"].wait(for: \.isSelected, toEqual: true, timeout: 5))
        capture(window, named: "keybindings-02-control-shortcut-visits-agent")
        _ = try cli(["terminals", "focus", original])
        window = app.windows.firstMatch
        app.typeKey(.return, modifierFlags: [])
        waitForText("ECHO: preserved-draft", in: window.textViews.firstMatch)
        XCTAssertTrue(window.buttons["gustty-agent-\(target)"].wait(for: \.isSelected, toEqual: false, timeout: 5))

        try updateConfig(baseConfig + "\ngustty-keybind = ctrl+k=focus_next_attention\ngustty-agent-status-display = text\ngustty-agent-sort = priority\n")
        app.typeKey(",", modifierFlags: [.command, .shift])
        XCTAssertTrue(window.buttons["gustty-agent-group-needs-input"].waitForExistence(timeout: 10))
        app.typeText("old-shortcut")
        app.typeKey("j", modifierFlags: .control)
        waitForText("ECHO: old-shortcut", in: window.textViews.firstMatch)
        XCTAssertEqual(try focusedID(binary, socket), original)
        capture(window, named: "keybindings-03-reload-removes-old-shortcut")
        app.typeKey("k", modifierFlags: .control)
        try waitForFocus(targetTerminal, binary, socket)
        _ = try cli(["agents", "report", target, "working"])
        app.typeKey("k", modifierFlags: .control)
        XCTAssertEqual(try focusedID(binary, socket), targetTerminal)
        app.typeText("no-input-leak\n")
        window = app.windows.firstMatch
        waitForText("ECHO: no-input-leak", in: window.textViews.firstMatch)
        XCTAssertTrue(window.buttons["gustty-agent-\(target)"].wait(for: \.isSelected, toEqual: true, timeout: 5))
        capture(window, named: "keybindings-04-new-shortcut-and-no-op")
    }

    @MainActor
    func testNextAttentionUsesSidebarOrderAcrossTabsAndStaysInItsWindow() throws {
        let context = try gusttyFixture("agent-navigation")
        let script = context.runtime.appendingPathComponent("terminal.sh")
        try #"""
        printf 'READY: agent navigation\n'
        while IFS= read -r line; do printf 'ECHO: %s\n' "$line"; done
        """#.write(to: script, atomically: true, encoding: .utf8)
        let quoted = "'" + script.path.replacingOccurrences(of: "'", with: "'\\''") + "'"
        try updateConfig("""
        command = /bin/sh \(quoted)
        window-save-state = never
        confirm-close-surface = false
        shell-integration = none
        window-width = 110
        window-height = 35
        gustty-agent-sort = priority
        gustty-agent-notify-needs-input = off
        gustty-keybind = super+alt+j=focus_next_agent
        gustty-keybind = super+alt+k=focus_previous_agent
        """)
        let app = context.app, binary = context.binary, socket = context.socket
        func cli(_ args: [String]) throws -> [String: Any] { try gusttyCLI(binary, socket, args) }
        app.launch()
        var window = app.windows.firstMatch
        XCTAssertTrue(window.waitForExistence(timeout: 15))
        waitForText("READY:", in: window.textViews.firstMatch)
        let doneTerminal = try XCTUnwrap(focusedID(binary, socket))
        let original = try XCTUnwrap(cli(["terminals", "inspect", doneTerminal])["terminal"] as? [String: Any])
        let windowID = try XCTUnwrap(original["windowID"] as? String)
        let tabID = try XCTUnwrap(original["tabID"] as? String)
        let done = try agentID(cli(["agents", "add-fixture", doneTerminal, "Finished agent"]))
        let split = try cli(["panes", "split-terminal", doneTerminal, "right", "--no-focus"])
        let blockedTerminal = try XCTUnwrap((split["pane"] as? [String: Any])?["id"] as? String)
        let blocked = try agentID(cli(["agents", "add-fixture", blockedTerminal, "Waiting agent"]))
        _ = try cli(["panes", "zoom", doneTerminal])
        XCTAssertEqual(try gusttyLayout(binary, socket, tabID: tabID)["zoomedPaneIDs"] as? [String], [doneTerminal])
        _ = try cli(["tabs", "create", windowID])
        let workingTerminal = try XCTUnwrap(focusedID(binary, socket))
        let working = try agentID(cli(["agents", "add-fixture", workingTerminal, "Working agent"]))
        _ = try cli(["agents", "report", working, "working"])
        _ = try cli(["agents", "report", done, "done"])
        _ = try cli(["agents", "report", blocked, "blocked"])

        // Pending input in another window must never enter this window's cycle.
        let other = try cli(["windows", "create", "--no-focus"])
        let otherTab = try XCTUnwrap(other["tabID"] as? String)
        let otherTerminal = try XCTUnwrap(gusttyLayoutPanes(gusttyLayout(binary, socket, tabID: otherTab)).first?["id"] as? String)
        let outside = try agentID(cli(["agents", "add-fixture", otherTerminal, "Other window"]))
        _ = try cli(["agents", "report", outside, "blocked"])
        XCTAssertEqual(try focusedID(binary, socket), workingTerminal)
        window = app.windows.firstMatch
        let group = window.buttons["gustty-agent-group-needs-input"]
        XCTAssertTrue(group.waitForExistence(timeout: 5))
        group.click()
        capture(window, named: "agent-navigation-01-collapsed-attention-in-another-tab")

        // The menu and shortcut share the action. Priority puts Needs input
        // ahead of Done despite the reverse registration order.
        app.menuBars.menuBarItems["Window"].click()
        let action = app.menuBars.menuItems["Focus Next Agent Needing Attention"]
        XCTAssertTrue(action.isEnabled)
        action.click()
        try waitForFocus(blockedTerminal, binary, socket)
        window = app.windows.firstMatch
        XCTAssertTrue(window.wait(for: \.textViews.count, toEqual: 2, timeout: 5), "Visit reveals the zoom-hidden split")
        XCTAssertEqual(try gusttyLayout(binary, socket, tabID: tabID)["zoomedPaneIDs"] as? [String], [])
        XCTAssertEqual(window.buttons["gustty-agent-group-needs-input"].value as? String, "1 agent, Collapsed")
        capture(window, named: "agent-navigation-02-needs-input-revealed")

        app.typeKey("a", modifierFlags: [.command, .option])
        try waitForFocus(doneTerminal, binary, socket)
        let viewed = try XCTUnwrap(cli(["agents", "inspect", done])["agent"] as? [String: Any])
        XCTAssertEqual(viewed["hasUnseenCompletion"] as? Bool, false)
        capture(window, named: "agent-navigation-03-done-result-acknowledged")
        app.typeKey("a", modifierFlags: [.command, .option])
        try waitForFocus(blockedTerminal, binary, socket)
        let waiting = try XCTUnwrap(cli(["agents", "inspect", blocked])["agent"] as? [String: Any])
        XCTAssertEqual(waiting["status"] as? String, "blocked", "Visiting does not answer the agent")
        _ = try cli(["agents", "report", blocked, "working"])
        app.menuBars.menuBarItems["Window"].click()
        XCTAssertTrue(action.isEnabled, "Keep consuming the shortcut even when nothing needs attention")
        action.click()
        XCTAssertEqual(try focusedID(binary, socket), blockedTerminal)
        let panes = window.textViews.allElementsBoundByIndex.sorted { $0.frame.minX < $1.frame.minX }
        app.typeKey("a", modifierFlags: [.command, .option])
        XCTAssertEqual(try focusedID(binary, socket), blockedTerminal)
        app.typeText("navigation-kept-shell\n")
        waitForText("ECHO: navigation-kept-shell", in: panes[1])
        XCTAssertFalse((panes[1].value as? String ?? "").contains("^["), "A no-op shortcut must not send Escape/Alt-A to the terminal")
        XCTAssertFalse((panes[0].value as? String ?? "").contains("ECHO: navigation-kept-shell"))
        XCTAssertEqual(try gusttyLayoutPanes(gusttyLayout(binary, socket, tabID: tabID)).compactMap { $0["id"] as? String },
                       [doneTerminal, blockedTerminal])
        XCTAssertEqual((try cli(["agents", "inspect", outside])["agent"] as? [String: Any])?["status"] as? String, "blocked")
        capture(window, named: "agent-navigation-04-idle-action-and-original-input")

        // General navigation stays in registration order (done, blocked,
        // working), even as activity changes the priority sidebar order.
        _ = try cli(["agents", "report", working, "blocked"])
        app.menuBars.menuBarItems["Window"].click()
        let nextAgent = app.menuBars.menuItems["Focus Next Agent"]
        XCTAssertTrue(nextAgent.isEnabled)
        nextAgent.click()
        try waitForFocus(workingTerminal, binary, socket)
        _ = try cli(["agents", "report", done, "working"])
        _ = try cli(["agents", "report", working, "working"])
        _ = try cli(["agents", "report", blocked, "blocked"])
        app.typeKey("j", modifierFlags: [.command, .option])
        try waitForFocus(doneTerminal, binary, socket)

        app.menuBars.menuBarItems["Window"].click()
        let previousAgent = app.menuBars.menuItems["Focus Previous Agent"]
        XCTAssertTrue(previousAgent.isEnabled)
        previousAgent.click()
        try waitForFocus(workingTerminal, binary, socket)
        app.typeKey("k", modifierFlags: [.command, .option])
        try waitForFocus(blockedTerminal, binary, socket)
        app.typeKey("k", modifierFlags: [.command, .option])
        try waitForFocus(doneTerminal, binary, socket)
        app.typeKey("j", modifierFlags: [.command, .option])
        try waitForFocus(blockedTerminal, binary, socket)
        app.typeText("general-navigation-kept-shell\n")
        waitForText("ECHO: general-navigation-kept-shell", in: panes[1])

        _ = try cli(["agents", "remove", done])
        _ = try cli(["agents", "remove", working])
        app.typeKey("j", modifierFlags: [.command, .option])
        XCTAssertEqual(try focusedID(binary, socket), blockedTerminal, "One agent is a no-op, even with agents in other windows")
        app.typeKey("k", modifierFlags: [.command, .option])
        XCTAssertEqual(try focusedID(binary, socket), blockedTerminal)
        _ = try cli(["agents", "remove", blocked])
        app.typeKey("j", modifierFlags: [.command, .option])
        XCTAssertEqual(try focusedID(binary, socket), blockedTerminal, "No agents is a no-op")
        app.typeKey("k", modifierFlags: [.command, .option])
        XCTAssertEqual(try focusedID(binary, socket), blockedTerminal)
        app.typeText("general-navigation-empty\n")
        waitForText("ECHO: general-navigation-empty", in: panes[1])
        XCTAssertFalse((panes[1].value as? String ?? "").contains("^["), "Handled traversal shortcuts must not leak terminal input")
        capture(window, named: "agent-navigation-05-general-cycle-and-empty-window")
    }

    @MainActor
    func testIntegrationHealthRefreshPreservesTerminalAndDoesNotStartAgents() throws {
        let context = try gusttyFixture("integration-health")
        // The sandboxed UI runner quarantines executables it creates. Reuse
        // the account-free providers staged by ui-runner.py before launch.
        let providers = context.appURL.deletingLastPathComponent().appendingPathComponent("GusttyFixtures")
        for name in ["codex", "claude"] {
            XCTAssertTrue(FileManager.default.isExecutableFile(atPath: providers.appendingPathComponent(name).path))
        }
        let fixture = context.runtime.appendingPathComponent("terminal.sh")
        try #"""
        export PATH="$GUSTTY_HEALTH_PROVIDERS"
        export GUSTTY_INTEGRATION_SHELL=zsh GUSTTY_CODEX_WRAPPER=active GUSTTY_CLAUDE_WRAPPER=active
        export GUSTTY_DISABLE_CODEX_INTEGRATION=0 GUSTTY_DISABLE_CLAUDE_INTEGRATION=0
        "$GUSTTY_CLI" +gustty integrations report-shell || exit 8
        printf 'READY: health fixture\n'
        while IFS= read -r line; do
            if [ "$line" = disable ]; then
                export GUSTTY_DISABLE_CODEX_INTEGRATION=1
                "$GUSTTY_CLI" +gustty integrations report-shell || exit 9
            fi
            printf 'ECHO: %s\n' "$line"
        done
        """#.write(to: fixture, atomically: true, encoding: .utf8)
        let quoted = "'" + fixture.path.replacingOccurrences(of: "'", with: "'\\''") + "'"
        try updateConfig("""
        command = /bin/sh \(quoted)
        window-save-state = never
        confirm-close-surface = false
        shell-integration = none
        window-width = 110
        window-height = 35
        """)
        let app = context.app, binary = context.binary, socket = context.socket
        app.launchEnvironment["GUSTTY_HEALTH_PROVIDERS"] = providers.path
        app.launch()
        let window = app.windows.firstMatch
        XCTAssertTrue(window.waitForExistence(timeout: 15))
        waitForText("READY:", in: window.textViews.firstMatch)
        let terminal = try XCTUnwrap(focusedID(binary, socket))
        let terminalRecords = try XCTUnwrap(gusttyCLI(binary, socket, ["terminals", "list"])["terminals"] as? [[String: Any]])
        let tabID = try XCTUnwrap(terminalRecords.first { $0["id"] as? String == terminal }?["tabID"] as? String)
        let originalRoot = try XCTUnwrap(gusttyLayout(binary, socket, tabID: tabID)["root"] as? NSDictionary)
        XCTAssertFalse(window.buttons["gustty-check-integrations"].exists)
        app.menuBars.menuBarItems["Help"].click()
        app.menuBars.menuItems["gustty-check-integrations"].click()
        let refresh = app.buttons["gustty-integration-refresh"]
        XCTAssertTrue(refresh.waitForExistence(timeout: 10))
        let version = app.staticTexts.matching(NSPredicate(format: "value == %@", "codex-cli 0.167.1")).firstMatch
        let hasVersion = version.waitForExistence(timeout: 10)
        if !hasVersion { capture(window, named: "integrations-version-failure") }
        XCTAssertTrue(hasVersion)
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "value == %@", "2.1.323 (Claude Code)")).firstMatch.exists)
        XCTAssertEqual(app.staticTexts.matching(NSPredicate(format: "value == %@", "No tracked session in this terminal.")).count, 2)
        capture(window, named: "integrations-01-read-only-report")
        refresh.click()
        XCTAssertTrue(refresh.wait(for: \.isEnabled, toEqual: true, timeout: 10))
        // The sheet owns keyboard focus while open; the layout stays intact.
        XCTAssertEqual(try gusttyLayout(binary, socket, tabID: tabID)["root"] as? NSDictionary, originalRoot)
        XCTAssertEqual((try gusttyCLI(binary, socket, ["agents", "list"])["agents"] as? [[String: Any]])?.count, 0)
        capture(window, named: "integrations-02-refreshed-report")
        app.typeKey(.escape, modifierFlags: [])
        XCTAssertTrue(refresh.waitForNonExistence(timeout: 5))
        try waitForFocus(terminal, binary, socket)
        app.typeText("disable\n")
        waitForText("ECHO: disable", in: window.textViews.firstMatch)
        app.menuBars.menuBarItems["Help"].click()
        app.menuBars.menuItems["gustty-check-integrations"].click()
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "value == %@", "Automatic tracking is disabled for this provider."))
            .firstMatch.waitForExistence(timeout: 10))
        capture(window, named: "integrations-03-provider-opt-out")
        app.typeKey(.escape, modifierFlags: [])
        XCTAssertTrue(refresh.waitForNonExistence(timeout: 5))
        app.typeText("still-usable\n")
        waitForText("ECHO: still-usable", in: window.textViews.firstMatch)
        XCTAssertEqual(try focusedID(binary, socket), terminal)
        capture(window, named: "integrations-04-returned-to-terminal")
    }

    @MainActor
    func testFixtureReportsPreserveFocusAndRowsVisitTheirTerminals() throws {
        let context = try gusttyFixture("agents")
        let binary = context.binary, socket = context.socket, runtime = context.runtime
        let project = runtime.appendingPathComponent("agent-labels")
        let otherProject = runtime.appendingPathComponent("other-project")
        for directory in [project, otherProject] {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        }
        let fixture = runtime.appendingPathComponent("terminal.sh")
        // Shell integration is disabled, so the fixture must report its initial directory.
        try #"""
        printf '\033]2;Codex\007'
        printf '\033]7;file://localhost%s\007' "$PWD"
        printf '\033[2J\033[HREADY: simulated agent terminal\n'
        while IFS= read -r line; do
            case "$line" in
                title=*) printf '\033]2;%s\007' "${line#title=}" ;;
                directory=*)
                    cd "${line#directory=}" || exit 1
                    printf '\033]7;file://localhost%s\007' "$PWD"
                    ;;
                later-title) (sleep 2; printf '\033]2;gustty | agent-labels\007') & ;;
                later-attention)
                    (sleep 2; printf '\033]2;[ ! ] Action Required\007'; sleep 1
                    printf '\033]2;[ . ] Action Required\007ATTENTION TITLE SET\n') &
                    ;;
            esac
            printf 'ECHO: %s\n' "$line"
        done
        """#.write(to: fixture, atomically: true, encoding: .utf8)
        let quoted = "'" + fixture.path.replacingOccurrences(of: "'", with: "'\\''") + "'"
        try updateConfig("""
        command = /bin/sh \(quoted)
        working-directory = \(project.path)
        macos-titlebar-style = tabs
        window-save-state = never
        confirm-close-surface = false
        shell-integration = none
        cursor-style-blink = false
        window-width = 100
        window-height = 28
        gustty-agent-notify-done = off
        theme = Gruvbox Light
        """)
        let app = context.app
        app.launch()
        var window = app.windows.firstMatch
        XCTAssertTrue(window.waitForExistence(timeout: 15))
        waitForText("READY:", in: window.textViews.firstMatch)
        XCTAssertTrue(window.staticTexts["gustty-agents-empty"].exists)
        let alphaTerminal = try XCTUnwrap(focusedID(binary, socket))
        let alpha = try agentID(gusttyCLI(binary, socket, ["agents", "add-fixture", alphaTerminal, "Codex demo"]))
        _ = try gusttyCLI(binary, socket, ["agents", "report", alpha, "working"])
        waitForLabel(alpha, title: "Codex demo", project: "agent-labels", in: window)
        XCTAssertTrue(window.buttons["gustty-agent-\(alpha)"].wait(for: \.isSelected, toEqual: true, timeout: 5))
        app.typeText("title=Fix tab restoration | agent-labels\n")
        waitForLabel(alpha, title: "Fix tab restoration", project: "agent-labels", in: window)

        // Two agents in the same tab keep their own live title and directory.
        app.typeKey("d", modifierFlags: .command)
        XCTAssertTrue(window.wait(for: \.textViews.count, toEqual: 2, timeout: 10))
        let writingTerminal = try XCTUnwrap(focusedID(binary, socket))
        XCTAssertNotEqual(writingTerminal, alphaTerminal)
        let sibling = try agentID(gusttyCLI(binary, socket, ["agents", "add-fixture", writingTerminal, "Second demo"]))
        app.typeText("title=Review split focus\ndirectory=../other-project\n")
        waitForLabel(sibling, title: "Review split focus", project: "other-project", in: window)
        waitForLabel(alpha, title: "Fix tab restoration", project: "agent-labels", in: window)
        _ = try gusttyCLI(binary, socket, ["agents", "report", sibling, "working"])
        waitForAgent(sibling, value: "Working, Simulated", in: window)
        XCTAssertTrue(window.buttons["gustty-agent-\(sibling)"].wait(for: \.isSelected, toEqual: true, timeout: 5))
        XCTAssertFalse(window.buttons["gustty-agent-\(alpha)"].isSelected)
        capture(window, named: "agents-00-staggered-working-spinners")
        let labelPanes = window.textViews.allElementsBoundByIndex.sorted { $0.frame.minX < $1.frame.minX }
        labelPanes[0].click()
        XCTAssertTrue(window.buttons["gustty-agent-\(alpha)"].wait(for: \.isSelected, toEqual: true, timeout: 5))
        XCTAssertFalse(window.buttons["gustty-agent-\(sibling)"].isSelected)
        app.typeText("later-title\n")
        labelPanes[1].click()
        XCTAssertTrue(window.buttons["gustty-agent-\(sibling)"].wait(for: \.isSelected, toEqual: true, timeout: 5))
        XCTAssertFalse(window.buttons["gustty-agent-\(alpha)"].isSelected)
        // Model a Codex rename to "gustty" while another pane has the keyboard.
        // Wait on the UI before any CLI query can trigger a refresh.
        waitForLabel(alpha, title: "gustty", project: "agent-labels", in: window)
        XCTAssertEqual(try focusedID(binary, socket), writingTerminal)
        capture(window, named: "agents-00-independent-pane-labels")

        // Permission titles must not replace the session name, including in a
        // background pane and before the corresponding status hook arrives.
        labelPanes[0].click()
        app.typeText("later-attention\n")
        labelPanes[1].click()
        waitForText("ATTENTION TITLE SET", in: labelPanes[0])
        waitForLabel(alpha, title: "gustty", project: "agent-labels", in: window)
        _ = try gusttyCLI(binary, socket, ["agents", "report", alpha, "blocked"])
        waitForAgent(alpha, value: "Blocked, Simulated", in: window)
        waitForLabel(alpha, title: "gustty", project: "agent-labels", in: window)
        XCTAssertEqual(try focusedID(binary, socket), writingTerminal)
        capture(window, named: "agents-00a-permission-preserves-session-title")
        _ = try gusttyCLI(binary, socket, ["agents", "report", alpha, "working"])
        waitForAgent(alpha, value: "Working, Simulated", in: window)
        _ = try gusttyCLI(binary, socket, ["agents", "remove", sibling])
        // This pane now represents the person's current work.
        app.typeKey("t", modifierFlags: .command)
        XCTAssertTrue(app.wait(for: \.windows.count, toEqual: 1, timeout: 5))
        window = app.windows.firstMatch
        waitForText("READY:", in: window.textViews.firstMatch)
        let betaTerminal = try XCTUnwrap(focusedID(binary, socket))
        let beta = try agentID(gusttyCLI(binary, socket, ["agents", "add-fixture", betaTerminal, "Claude demo"]))
        waitForAgent(alpha, value: "Working, Simulated", in: window)
        waitForAgent(beta, value: "Unknown, Simulated", in: window)
        XCTAssertEqual(try focusedID(binary, socket), betaTerminal, "Registration must preserve focus")
        XCTAssertTrue(window.buttons["gustty-agent-\(beta)"].wait(for: \.isSelected, toEqual: true, timeout: 5))
        XCTAssertFalse(window.buttons["gustty-agent-\(alpha)"].isSelected)
        capture(window, named: "agents-01-two-tabs-working-unknown")

        _ = try gusttyCLI(binary, socket, ["terminals", "focus", writingTerminal])
        XCTAssertTrue(app.wait(for: \.windows.count, toEqual: 1, timeout: 5))
        window = app.windows.firstMatch
        XCTAssertTrue(window.wait(for: \.textViews.count, toEqual: 2, timeout: 10))
        let panes = window.textViews.allElementsBoundByIndex.sorted { $0.frame.minX < $1.frame.minX }
        for pane in panes { waitForText("READY:", in: pane) }
        app.typeText("preserve-")
        _ = try gusttyCLI(binary, socket, ["agents", "report", beta, "blocked"])
        _ = try gusttyCLI(binary, socket, ["agents", "report", beta, "blocked"])
        _ = try gusttyCLI(binary, socket, ["agents", "list"])
        _ = try gusttyCLI(binary, socket, ["agents", "inspect", beta])
        waitForAgent(beta, value: "Blocked, Simulated", in: window)
        let toast = window.buttons["gustty-toast-\(beta)"]
        XCTAssertTrue(toast.waitForExistence(timeout: 5))
        XCTAssertEqual(window.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'gustty-toast-'")).count, 1)
        XCTAssertEqual(try focusedID(binary, socket), writingTerminal, "Reports and queries must preserve focus")
        XCTAssertFalse(window.buttons["gustty-agent-\(alpha)"].isSelected)
        XCTAssertFalse(window.buttons["gustty-agent-\(beta)"].isSelected)
        app.typeText("focus\n")
        waitForText("ECHO: preserve-focus", in: panes[1])
        XCTAssertFalse((panes[0].value as? String ?? "").contains("ECHO: preserve-focus"))
        capture(window, named: "agents-02-blocked-without-stealing-focus")

        // A toast is an explicit visit, including an agent in another tab.
        toast.click()
        try waitForFocus(betaTerminal, binary, socket)
        XCTAssertTrue(app.wait(for: \.windows.count, toEqual: 1, timeout: 5))
        window = app.windows.firstMatch
        XCTAssertFalse(window.buttons["gustty-toast-\(beta)"].exists)
        XCTAssertTrue(window.buttons["gustty-agent-\(beta)"].wait(for: \.isSelected, toEqual: true, timeout: 5))
        app.typeText("visit-claude\n")
        waitForText("ECHO: visit-claude", in: window.textViews.firstMatch)
        // A fresh blocked transition in the focused terminal stays quiet.
        _ = try gusttyCLI(binary, socket, ["agents", "report", beta, "working"])
        _ = try gusttyCLI(binary, socket, ["agents", "report", beta, "blocked"])
        waitForAgent(beta, value: "Blocked, Simulated", in: window)
        XCTAssertFalse(window.buttons["gustty-toast-\(beta)"].exists)
        _ = try gusttyCLI(binary, socket, ["agents", "report", alpha, "done"])
        _ = try gusttyCLI(binary, socket, ["agents", "report", beta, "working"])
        waitForAgent(alpha, value: "Done, Simulated, Unseen completion", in: window)
        waitForAgent(beta, value: "Working, Simulated", in: window)
        XCTAssertFalse(window.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'gustty-toast-'")).firstMatch.exists)
        let completed = try gusttyCLI(binary, socket, ["agents", "inspect", alpha])["agent"] as? [String: Any]
        XCTAssertEqual(completed?["hasUnseenCompletion"] as? Bool, true)
        XCTAssertEqual(try focusedID(binary, socket), betaTerminal)
        capture(window, named: "agents-03-row-focus-and-completion")

        // The other row returns to the correct split, not just its tab.
        window.buttons["gustty-agent-\(alpha)"].click()
        try waitForFocus(alphaTerminal, binary, socket)
        window = app.windows.firstMatch
        XCTAssertTrue(window.wait(for: \.textViews.count, toEqual: 2, timeout: 10))
        waitForAgent(alpha, value: "Idle, Simulated", in: window)
        XCTAssertTrue(window.buttons["gustty-agent-\(alpha)"].wait(for: \.isSelected, toEqual: true, timeout: 5))
        XCTAssertFalse(window.buttons["gustty-agent-\(beta)"].isSelected)
        app.typeText("visit-codex\n")
        let restoredPanes = window.textViews.allElementsBoundByIndex.sorted { $0.frame.minX < $1.frame.minX }
        waitForText("ECHO: visit-codex", in: restoredPanes[0])
        XCTAssertFalse((restoredPanes[1].value as? String ?? "").contains("ECHO: visit-codex"))
        capture(window, named: "agents-03a-focused-row-light-theme")
        // Another native window keeps this window's selection, visually dimmed.
        _ = try gusttyCLI(binary, socket, ["windows", "create"])
        let inactive = app.windows.containing(.button, identifier: "gustty-agent-\(alpha)").firstMatch
        XCTAssertTrue(inactive.buttons["gustty-agent-\(alpha)"].isSelected)
        capture(inactive, named: "agents-03b-inactive-row-light-theme")
        app.typeKey("w", modifierFlags: .command)
        try waitForFocus(alphaTerminal, binary, socket)
        // Native pane focus also clears unseen completion, without an agent/CLI visit.
        restoredPanes[1].click()
        XCTAssertTrue(window.buttons["gustty-agent-\(alpha)"].wait(for: \.isSelected, toEqual: false, timeout: 5))
        try waitForFocus(writingTerminal, binary, socket)
        _ = try gusttyCLI(binary, socket, ["agents", "report", alpha, "working"])
        _ = try gusttyCLI(binary, socket, ["agents", "report", alpha, "done"])
        waitForAgent(alpha, value: "Done, Simulated, Unseen completion", in: window)
        window.buttons["gustty-agent-\(alpha)"].hover()
        XCTAssertFalse(window.buttons["gustty-agent-\(alpha)"].isSelected, "Hover does not select an agent")
        waitForAgent(alpha, value: "Done, Simulated, Unseen completion", in: window)
        restoredPanes[0].click()
        XCTAssertTrue(window.buttons["gustty-agent-\(alpha)"].wait(for: \.isSelected, toEqual: true, timeout: 5))
        waitForAgent(alpha, value: "Idle, Simulated", in: window)
        _ = try gusttyCLI(binary, socket, ["agents", "report", alpha, "unknown"])
        _ = try gusttyCLI(binary, socket, ["agents", "report", beta, "done"])
        waitForAgent(alpha, value: "Unknown, Simulated", in: window)
        waitForAgent(beta, value: "Done, Simulated, Unseen completion", in: window)
        for args in [["agents", "focus", UUID().uuidString],
                     ["agents", "add-fixture", alphaTerminal, "Duplicate"]] {
            _ = try gusttyCLI(binary, socket, args, expectedExit: 1)
        }
        _ = try gusttyCLI(binary, socket, ["agents", "report", alpha, "invalid"], expectedExit: 2)
        XCTAssertEqual(try focusedID(binary, socket), alphaTerminal)
        app.typeKey("w", modifierFlags: .command)
        // Assert UI removal before querying, so CLI pruning cannot make this pass.
        XCTAssertTrue(window.buttons["gustty-agent-\(alpha)"].waitForNonExistence(timeout: 5))
        XCTAssertTrue(window.wait(for: \.textViews.count, toEqual: 1, timeout: 5))
        waitForAgent(beta, value: "Done, Simulated, Unseen completion", in: window)
        for command in ["focus", "report"] {
            let args = ["agents", command, alpha] + (command == "report" ? ["done"] : [])
            let result = try gusttyCLI(binary, socket, args, expectedExit: 1)
            XCTAssertEqual((result["error"] as? [String: Any])?["code"] as? String, "agent_not_found")
        }
        capture(window, named: "agents-04-closed-entry-removed")

        // Removing an entry is separate from closing a terminal.
        let focused = try focusedID(binary, socket)
        _ = try gusttyCLI(binary, socket, ["agents", "remove", beta])
        XCTAssertTrue(window.staticTexts["gustty-agents-empty"].waitForExistence(timeout: 5))
        XCTAssertEqual(try focusedID(binary, socket), focused)
        _ = try gusttyCLI(binary, socket, ["terminals", "inspect", betaTerminal])
        app.typeKey("q", modifierFlags: .command)
        XCTAssertTrue(app.wait(for: .notRunning, timeout: 15))
        _ = try gusttyCLI(binary, socket, ["agents", "list"], expectedExit: 3)
    }

    private func agentID(_ response: [String: Any]) throws -> String {
        let agent = try XCTUnwrap(response["agent"] as? [String: Any])
        XCTAssertEqual(agent["source"] as? String, "fixture")
        return try XCTUnwrap(agent["id"] as? String)
    }

    private func focusedID(_ binary: URL, _ socket: String) throws -> String? {
        let result = try gusttyCLI(binary, socket, ["terminals", "list"])
        let terminals = try XCTUnwrap(result["terminals"] as? [[String: Any]])
        return terminals.first { $0["isFocused"] as? Bool == true }?["id"] as? String
    }

    private func waitForFocus(_ id: String, _ binary: URL, _ socket: String) throws {
        for _ in 0..<50 {
            if try focusedID(binary, socket) == id { return }
            Thread.sleep(forTimeInterval: 0.1)
        }
        throw NSError(domain: "GusttyAgentsUITests", code: 1,
                      userInfo: [NSLocalizedDescriptionKey: "Agent's terminal did not receive focus"])
    }

    @MainActor
    private func waitForLabel(_ id: String, title: String, project: String, in window: XCUIElement) {
        let row = window.buttons["gustty-agent-\(id)"]
        let expected = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            row.label == title && (row.value as? String)?.contains(", \(project), ") == true
        }, object: row)
        wait(for: [expected], timeout: 10)
    }

    @MainActor
    private func waitForAgent(_ id: String, value: String, in window: XCUIElement) {
        let row = window.buttons["gustty-agent-\(id)"]
        let expected = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            guard let actual = row.value as? String else { return false }
            let expectedParts = value.components(separatedBy: ", ")
            return actual.hasPrefix(expectedParts[0] + ", ")
                && actual.contains(", Simulated")
                && actual.contains("Unseen completion") == value.contains("Unseen completion")
        }, object: row)
        wait(for: [expected], timeout: 5)
    }

    @MainActor
    private func waitForText(_ text: String, in element: XCUIElement) {
        let expected = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value CONTAINS %@", text), object: element)
        wait(for: [expected], timeout: 10)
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
