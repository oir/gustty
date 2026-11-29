import AppKit
import CoreGraphics
import XCTest

final class GusttyWindowsUITests: GhosttyCustomConfigCase {
    /// Uses native shortcuts only, so this story can also be run against upstream Ghostty.
    @MainActor
    func testNativeTabRecreationPreservesLayoutAndInput() throws {
        let context = try gusttyFixture("native-tabs")
        let script = context.runtime.appendingPathComponent("echo.sh")
        try #"""
        printf 'READY\n'
        while IFS= read -r line; do printf 'ECHO: %s\n' "$line"; done
        """#.write(to: script, atomically: true, encoding: .utf8)
        let quotedScript = "'" + script.path.replacingOccurrences(of: "'", with: "'\\''") + "'"
        try updateConfig("""
        command = /bin/sh \(quotedScript)
        macos-titlebar-style = tabs
        window-save-state = never
        quit-after-last-window-closed = false
        confirm-close-surface = false
        undo-timeout = 60s
        shell-integration = none
        cursor-style-blink = false
        window-width = 110
        window-height = 30
        """)
        let app = context.app
        app.launch()
        let window = app.windows.firstMatch
        XCTAssertTrue(window.waitForExistence(timeout: 15))
        gusttyWaitForText("READY", in: window.textViews.firstMatch)
        gusttyCapture(window, "native-tabs-initial-single-tab")
        for iteration in 0..<3 {
            app.typeKey("t", modifierFlags: .command)
            XCTAssertTrue(app.wait(for: \.tabs.count, toEqual: 2, timeout: 5))
            // Ghostty registers New Tab on the originating tab's undo manager.
            app.typeKey("1", modifierFlags: .command)
            app.typeKey("z", modifierFlags: .command)
            XCTAssertTrue(app.wait(for: \.tabs.count, toEqual: 0, timeout: 5), "A single tab hides the native tab bar")
            app.typeKey("z", modifierFlags: [.command, .shift])
            XCTAssertTrue(app.wait(for: \.tabs.count, toEqual: 2, timeout: 5))
            app.typeText("redone-\(iteration)\n")
            gusttyWaitForText("ECHO: redone-\(iteration)", in: window.textViews.firstMatch)
            app.typeKey("w", modifierFlags: .command)
            XCTAssertTrue(app.wait(for: \.tabs.count, toEqual: 0, timeout: 5))
            app.typeKey("z", modifierFlags: .command)
            XCTAssertTrue(app.wait(for: \.tabs.count, toEqual: 2, timeout: 5))
            app.typeText("restored-\(iteration)\n")
            gusttyWaitForText("ECHO: restored-\(iteration)", in: window.textViews.firstMatch)
            for tab in window.tabs.allElementsBoundByIndex {
                XCTAssertGreaterThan(tab.frame.width, 40)
                XCTAssertGreaterThan(tab.frame.height, 10)
                XCTAssertTrue(window.frame.contains(tab.frame))
            }
            gusttyCapture(window, "native-tabs-recreated-\(iteration)")
            app.typeKey("w", modifierFlags: .command)
            XCTAssertTrue(app.wait(for: \.tabs.count, toEqual: 0, timeout: 5))
        }
    }

    @MainActor
    func testBackgroundWindowCreationPreservesFocusAndAvoidsFullscreen() throws {
        let context = try gusttyLayoutFixture(confirmClose: false, undoTimeout: 60)
        let binary = context.binary, socket = context.socket, app = context.app
        func cli(_ args: [String], expectedExit: Int32 = 0) throws -> [String: Any] {
            try gusttyCLI(binary, socket, args, expectedExit: expectedExit)
        }
        func windows() throws -> [[String: Any]] { try windowList(binary, socket) }
        func window(_ id: String) throws -> [String: Any] {
            try XCTUnwrap(windows().first { $0["id"] as? String == id })
        }
        func create(options: [String] = ["--no-focus"]) throws -> (window: String, tab: String) {
            let existing = try windows().compactMap { $0["id"] as? String }
            let response = try cli(["windows", "create"] + options)
            let info = try XCTUnwrap(response["window"] as? [String: Any])
            let id = try XCTUnwrap(info["id"] as? String)
            let tab = try XCTUnwrap(response["tabID"] as? String)
            XCTAssertFalse(existing.contains(id))
            XCTAssertEqual(info["tabIDs"] as? [String], [tab], "A window request must not become a tab")
            XCTAssertEqual(info["isKey"] as? Bool, false)
            XCTAssertEqual(info["isFullscreen"] as? Bool, false)
            return (id, tab)
        }
        let initial = try XCTUnwrap(windows().first)
        let windowID = try XCTUnwrap(initial["id"] as? String)
        let tabID = try XCTUnwrap(initial["selectedTabID"] as? String)
        let original = try XCTUnwrap(gusttyLayoutPanes(gusttyLayout(binary, socket, tabID: tabID)).first?["id"] as? String)
        let pidFile = context.runtime.appendingPathComponent("\(original).pid")
        let pid = try String(contentsOf: pidFile, encoding: .utf8)
        let agentID = try addAgent("Retained agent", binary, socket)
        let sourceWindow = app.windows.containing(.button, identifier: "gustty-agent-\(agentID)").firstMatch
        let directory = context.runtime.appendingPathComponent("background window directory")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        app.typeKey("f", modifierFlags: [.command, .control])
        waitUntil { (try? window(windowID)["isFullscreen"] as? Bool) == true }
        let configPath = try XCTUnwrap(app.launchEnvironment["GHOSTTY_CONFIG_PATH"])
        let config = try String(contentsOfFile: configPath, encoding: .utf8)
        try updateConfig(config + "\nfullscreen = true\n")
        app.typeKey(",", modifierFlags: [.command, .shift])
        app.typeText("fullscreen-")
        let fullscreenBackground = try create(options: ["--directory", directory.path, "--no-focus"])
        // isKey/isHittable alone also pass when a regular window overlays the
        // fullscreen terminal. Count only this fixture's on-screen content windows.
        let bundleID = try XCTUnwrap(ProcessInfo.processInfo.environment["GHOSTTY_TEST_APP_BUNDLE_ID"])
        let application = try XCTUnwrap(NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first)
        func visibleContentWindows() throws -> [[String: Any]] {
            let entries = try XCTUnwrap(CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements],
                                                                  kCGNullWindowID) as? [[String: Any]])
            return entries.filter {
                guard $0[kCGWindowOwnerPID as String] as? pid_t == application.processIdentifier,
                      $0[kCGWindowLayer as String] as? Int == 0,
                      let bounds = $0[kCGWindowBounds as String] as? [String: Any],
                      let height = bounds["Height"] as? Double else { return false }
                return height > 200 // Excludes AppKit's separate fullscreen toolbar windows.
            }
        }
        XCTAssertEqual(try visibleContentWindows().count, 1,
                       "A background window must not overlay the fullscreen source")
        XCTAssertEqual(try window(windowID)["isFullscreen"] as? Bool, true)
        XCTAssertEqual(try window(windowID)["isKey"] as? Bool, true)
        XCTAssertTrue(sourceWindow.isHittable, "Background creation must leave the original window visible")
        app.typeText("kept\n")
        gusttyWaitForText("ECHO: fullscreen-kept", in: sourceWindow.textViews.firstMatch)
        capture(sourceWindow, "window-creation-01-fullscreen-source")

        // Explicit focus switches to the regular desktop. Its temporary
        // presentation restrictions must then allow ordinary fullscreen use.
        _ = try cli(["windows", "focus", fullscreenBackground.window])
        waitUntil { (try? window(fullscreenBackground.window)["isKey"] as? Bool) == true }
        app.typeText("focused-background\n")
        gusttyWaitForText("ECHO: focused-background", in: app.windows.firstMatch.textViews.firstMatch)
        app.typeKey("f", modifierFlags: [.command, .control])
        waitUntil { (try? window(fullscreenBackground.window)["isFullscreen"] as? Bool) == true }
        XCTAssertEqual(try window(windowID)["isFullscreen"] as? Bool, true)
        capture(app.windows.firstMatch, "window-creation-01b-focused-background-fullscreen")
        app.typeKey("f", modifierFlags: [.command, .control])
        waitUntil { (try? window(fullscreenBackground.window)["isFullscreen"] as? Bool) == false }
        _ = try cli(["windows", "focus", windowID])
        waitUntil { (try? window(windowID)["isKey"] as? Bool) == true }

        let backgroundAfterExit = try create()
        XCTAssertEqual(try visibleContentWindows().count, 1)
        // Configured fullscreen remains true after leaving native fullscreen.
        app.typeKey("f", modifierFlags: [.command, .control])
        waitUntil { (try? window(windowID)["isFullscreen"] as? Bool) == false }
        // Leaving fullscreen without focusing the new window must also restore
        // its normal behavior; focusing it now does not change Spaces again.
        _ = try cli(["windows", "focus", backgroundAfterExit.window])
        app.typeKey("f", modifierFlags: [.command, .control])
        waitUntil { (try? window(backgroundAfterExit.window)["isFullscreen"] as? Bool) == true }
        capture(app.windows.firstMatch, "window-creation-01c-after-source-exits-fullscreen")
        app.typeKey("f", modifierFlags: [.command, .control])
        waitUntil { (try? window(backgroundAfterExit.window)["isFullscreen"] as? Bool) == false }
        _ = try cli(["windows", "focus", windowID])
        let split = try cli(["panes", "split-terminal", original, "right"])
        let focused = try XCTUnwrap((split["pane"] as? [String: Any])?["id"] as? String)
        _ = try cli(["panes", "zoom", focused])
        let before = try gusttyLayout(binary, socket, tabID: tabID)
        app.typeText("window-")
        let background = try create(options: ["--no-focus", "--directory", directory.path])
        let after = try gusttyLayout(binary, socket, tabID: tabID)
        XCTAssertEqual(after["root"] as? NSDictionary, before["root"] as? NSDictionary)
        XCTAssertEqual(after["zoomedPaneIDs"] as? [String], [focused])
        XCTAssertEqual(after["focusedPaneID"] as? String, focused)
        XCTAssertEqual(try window(windowID)["selectedTabID"] as? String, tabID)
        app.typeText("kept\n")
        gusttyWaitForText("ECHO: window-kept", in: sourceWindow.textViews.firstMatch)
        capture(sourceWindow, "window-creation-02-input-and-zoom")
        app.typeKey("z", modifierFlags: .command)
        try gusttyWaitForClosed("windows", background.window, context)
        let beforeRedo = try windows().compactMap { $0["id"] as? String }
        app.typeKey("z", modifierFlags: [.command, .shift])
        waitUntil { (try? windows().count) == beforeRedo.count + 1 }
        let redone = try XCTUnwrap(windows().first { !(beforeRedo.contains($0["id"] as? String ?? "")) })
        XCTAssertEqual(redone["isKey"] as? Bool, false)
        XCTAssertEqual(redone["isFullscreen"] as? Bool, false)
        XCTAssertEqual(try window(windowID)["isKey"] as? Bool, true)

        // Creation must preserve the native utility field editor as well.
        _ = try cli(["panes", "add-tasks", windowID])
        let draft = sourceWindow.textFields["gustty-tasks-draft"]
        XCTAssertTrue(draft.waitForExistence(timeout: 10))
        draft.click()
        app.typeText("Window draft")
        _ = try create()
        app.typeText(" retained\n")
        let items = try XCTUnwrap(cli(["tasks", "list"])["tasks"] as? [[String: Any]])
        XCTAssertTrue(items.contains { $0["title"] as? String == "Window draft retained" })
        capture(sourceWindow, "window-creation-03-utility-editor")
        XCTAssertEqual(try String(contentsOf: pidFile, encoding: .utf8), pid)
        XCTAssertEqual(try agent(agentID, binary, socket)["terminalID"] as? String, original)

        // A background request neither deminimizes an old window nor activates the app.
        app.typeKey("m", modifierFlags: .command)
        waitUntil { (try? window(windowID)["isMinimized"] as? Bool) == true }
        XCUIApplication(bundleIdentifier: "com.apple.finder").activate()
        XCTAssertTrue(app.wait(for: .runningBackground, timeout: 5))
        let inactive = try create()
        XCTAssertEqual(app.state, .runningBackground)
        XCTAssertEqual(try window(windowID)["isMinimized"] as? Bool, true)
        _ = try cli(["windows", "focus", inactive.window])
        XCTAssertEqual(try window(inactive.window)["isKey"] as? Bool, true)

        // The app stays available with no windows; creation still must not activate it.
        for id in try windows().compactMap({ $0["id"] as? String }) {
            _ = try cli(["windows", "close", id])
            try gusttyWaitForClosed("windows", id, context)
        }
        XCUIApplication(bundleIdentifier: "com.apple.finder").activate()
        let alone = try create(options: ["--directory", directory.path, "--no-focus"])
        XCTAssertEqual(app.state, .runningBackground)
        _ = try cli(["tabs", "focus", alone.tab])
        waitUntil {
            let response = try? cli(["terminals", "list"])
            return (response?["terminals"] as? [[String: Any]])?.contains {
                $0["tabID"] as? String == alone.tab && $0["isFocused"] as? Bool == true
                    && $0["workingDirectory"] as? String == directory.resolvingSymlinksInPath().path
            } == true
        }
        gusttyWaitForText("READY ID=", in: app.windows.firstMatch.textViews.firstMatch)
        capture(app.windows.firstMatch, "window-creation-04-explicit-focus-and-directory")
        app.typeKey("t", modifierFlags: .command)
        waitUntil { (try? window(alone.window)["tabIDs"] as? [String])?.count == 2 }
        XCTAssertEqual(try windows().count, 1, "Background presentation must restore ordinary native tabbing")
        XCTAssertEqual(try window(alone.window)["isFullscreen"] as? Bool, false)
        let foreground = try cli(["windows", "create"])
        XCTAssertEqual((foreground["window"] as? [String: Any])?["isKey"] as? Bool, true)
        let defaultID = try XCTUnwrap((foreground["window"] as? [String: Any])?["id"] as? String)
        waitUntil { (try? window(defaultID)["isFullscreen"] as? Bool) == true }
        let invalid = try cli(["windows", "create", "--directory", "relative", "--no-focus"], expectedExit: 1)
        XCTAssertEqual((invalid["error"] as? [String: Any])?["code"] as? String, "invalid_directory")
    }

    @MainActor
    func testBackgroundTabCreationPreservesInputAndNativeSelection() throws {
        let context = try gusttyLayoutFixture(confirmClose: false, undoTimeout: 60)
        let binary = context.binary, socket = context.socket, app = context.app
        func cli(_ args: [String], expectedExit: Int32 = 0) throws -> [String: Any] {
            try gusttyCLI(binary, socket, args, expectedExit: expectedExit)
        }
        func windows() throws -> [[String: Any]] { try windowList(binary, socket) }
        func window(_ id: String) throws -> [String: Any] {
            try XCTUnwrap(windows().first { $0["id"] as? String == id })
        }
        func create(_ id: String, options: [String] = ["--no-focus"]) throws -> String {
            let response = try cli(["tabs", "create", id] + options)
            let tab = try XCTUnwrap(response["tab"] as? [String: Any])
            XCTAssertEqual(tab["windowID"] as? String, id)
            XCTAssertEqual(tab["isSelected"] as? Bool, false)
            return try XCTUnwrap(response["tabID"] as? String)
        }
        let initial = try XCTUnwrap(windows().first)
        let windowID = try XCTUnwrap(initial["id"] as? String)
        let tabID = try XCTUnwrap(initial["selectedTabID"] as? String)
        let original = try XCTUnwrap(gusttyLayoutPanes(gusttyLayout(binary, socket, tabID: tabID)).first?["id"] as? String)
        let pidFile = context.runtime.appendingPathComponent("\(original).pid")
        let pid = try String(contentsOf: pidFile, encoding: .utf8)
        let agentID = try addAgent("Preserved agent", binary, socket)
        let split = try cli(["panes", "split-terminal", original, "right"])
        let focused = try XCTUnwrap((split["pane"] as? [String: Any])?["id"] as? String)
        _ = try cli(["panes", "zoom", focused])
        let before = try gusttyLayout(binary, socket, tabID: tabID)
        let directory = context.runtime.appendingPathComponent("new tab directory")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        app.typeText("tab-")
        let newTab = try create(windowID, options: ["--directory", directory.path, "--no-focus"])
        let after = try gusttyLayout(binary, socket, tabID: tabID)
        XCTAssertEqual(after["root"] as? NSDictionary, before["root"] as? NSDictionary)
        XCTAssertEqual(after["zoomedPaneIDs"] as? [String], [focused])
        XCTAssertEqual(after["focusedPaneID"] as? String, focused)
        XCTAssertEqual(try window(windowID)["selectedTabID"] as? String, tabID)
        app.typeText("kept\n")
        gusttyWaitForText("ECHO: tab-kept", in: app.windows.firstMatch.textViews.firstMatch)
        capture(app.windows.firstMatch, "tab-creation-01-pending-input-and-zoom")

        // Undo and Redo retain the background-creation policy.
        app.typeKey("z", modifierFlags: .command)
        try gusttyWaitForClosed("tabs", newTab, context)
        let tabsBeforeRedo = try XCTUnwrap(window(windowID)["tabIDs"] as? [String])
        app.typeKey("z", modifierFlags: [.command, .shift])
        waitUntil { (try? window(windowID)["tabIDs"] as? [String])?.count == tabsBeforeRedo.count + 1 }
        XCTAssertEqual(try window(windowID)["selectedTabID"] as? String, tabID)
        let recreated = try XCTUnwrap((window(windowID)["tabIDs"] as? [String])?.first { !tabsBeforeRedo.contains($0) })

        // A minimized native window keeps its selected tab and stays minimized.
        let other = try cli(["windows", "create"])
        let otherID = try XCTUnwrap((other["window"] as? [String: Any])?["id"] as? String)
        let otherTab = try XCTUnwrap(other["tabID"] as? String)
        app.typeKey("m", modifierFlags: .command)
        waitUntil { (try? window(otherID)["isMinimized"] as? Bool) == true }
        _ = try cli(["tabs", "focus", tabID])
        app.typeText("background-")
        _ = try create(otherID, options: ["--no-focus", "--directory", directory.path])
        XCTAssertEqual(try window(otherID)["selectedTabID"] as? String, otherTab)
        XCTAssertEqual(try window(otherID)["isMinimized"] as? Bool, true)
        XCTAssertEqual(try window(windowID)["isKey"] as? Bool, true)
        app.typeText("kept\n")
        gusttyWaitForText("ECHO: background-kept", in: app.windows.firstMatch.textViews.firstMatch)
        capture(app.windows.firstMatch, "tab-creation-02-minimized-window")

        // Native utility fields keep the shared field editor and their draft.
        let tasks = try cli(["panes", "add-tasks", windowID])
        let tasksTab = try XCTUnwrap(tasks["tabID"] as? String)
        let draft = app.windows.firstMatch.textFields["gustty-tasks-draft"]
        XCTAssertTrue(draft.waitForExistence(timeout: 10))
        draft.click()
        app.typeText("Draft")
        _ = try create(windowID)
        XCTAssertEqual(try window(windowID)["selectedTabID"] as? String, tasksTab)
        app.typeText(" retained\n")
        let items = try XCTUnwrap(cli(["tasks", "list"])["tasks"] as? [[String: Any]])
        XCTAssertTrue(items.contains { $0["title"] as? String == "Draft retained" })
        capture(app.windows.firstMatch, "tab-creation-03-utility-field-editor")

        // Requests while another app is active never reactivate Gustty.
        XCUIApplication(bundleIdentifier: "com.apple.finder").activate()
        XCTAssertTrue(app.wait(for: .runningBackground, timeout: 5))
        _ = try create(windowID)
        XCTAssertEqual(app.state, .runningBackground)
        XCTAssertEqual(try window(windowID)["selectedTabID"] as? String, tasksTab)
        app.activate()
        // Ghostty's fullscreen shortcut routes through a terminal surface.
        // Establish native fullscreen there before returning to the utility.
        _ = try cli(["panes", "focus", focused])
        app.typeKey("f", modifierFlags: [.command, .control])
        waitUntil { (try? window(windowID)["isFullscreen"] as? Bool) == true }
        _ = try cli(["tabs", "focus", tasksTab])
        _ = try create(windowID)
        XCTAssertEqual(try window(windowID)["selectedTabID"] as? String, tasksTab)
        XCTAssertEqual(try window(windowID)["isFullscreen"] as? Bool, true)
        let fullscreen = app.windows.containing(.textField, identifier: "gustty-tasks-draft").firstMatch
        capture(fullscreen, "tab-creation-04-fullscreen")

        // Explicit focus reveals the background terminal in its requested folder.
        _ = try cli(["tabs", "focus", recreated])
        waitUntil {
            let response = try? cli(["terminals", "list"])
            return (response?["terminals"] as? [[String: Any]])?.contains {
                $0["tabID"] as? String == recreated && $0["isFocused"] as? Bool == true
                    && $0["workingDirectory"] as? String == directory.resolvingSymlinksInPath().path
            } == true
        }
        let foreground = try cli(["tabs", "create", windowID])
        XCTAssertEqual((foreground["tab"] as? [String: Any])?["isSelected"] as? Bool, true)
        XCTAssertEqual(try window(windowID)["selectedTabID"] as? String, foreground["tabID"] as? String)
        XCTAssertEqual(try String(contentsOf: pidFile, encoding: .utf8), pid)
        XCTAssertEqual(try agent(agentID, binary, socket)["terminalID"] as? String, original)
        let invalid = try cli(["tabs", "create", UUID().uuidString, "--no-focus"], expectedExit: 1)
        XCTAssertEqual((invalid["error"] as? [String: Any])?["code"] as? String, "window_not_found")
        app.typeKey("f", modifierFlags: [.command, .control])
        waitUntil { (try? window(windowID)["isFullscreen"] as? Bool) == false }
    }

    @MainActor
    func testNativeTabMovesScopeAgentsAndPreserveFullscreen() throws {
        let context = try gusttyFixture("windows")
        let binary = context.binary, socket = context.socket, runtime = context.runtime
        let fixture = runtime.appendingPathComponent("terminal.sh")
        try #"""
        printf '\033[2J\033[HREADY pid=%s\n' "$$"
        while IFS= read -r line; do printf 'ECHO: %s\n' "$line"; done
        """#.write(to: fixture, atomically: true, encoding: .utf8)
        let quoted = "'" + fixture.path.replacingOccurrences(of: "'", with: "'\\''") + "'"
        try updateConfig("""
        command = /bin/sh \(quoted)
        working-directory = \(runtime.path)
        macos-titlebar-style = tabs
        window-save-state = never
        confirm-close-surface = false
        shell-integration = none
        cursor-style-blink = false
        window-width = 100
        window-height = 28
        keybind = ctrl+shift+a=set_tab_title:First original
        keybind = ctrl+shift+b=set_tab_title:First second
        keybind = ctrl+shift+c=set_tab_title:Other original
        keybind = ctrl+shift+e=set_tab_title:Other second
        keybind = ctrl+shift+m=move_tab_to_new_window
        """)
        let app = context.app
        app.launch()
        XCTAssertTrue(app.windows.firstMatch.waitForExistence(timeout: 15))
        waitForText("READY", in: app.windows.firstMatch.textViews.firstMatch)
        XCTAssertFalse(app.buttons["gustty-new-space"].exists)
        app.typeKey("a", modifierFlags: [.control, .shift])
        let alpha = try addAgent("Alpha", binary, socket)
        app.typeKey("t", modifierFlags: .command)
        waitForText("READY", in: app.windows.firstMatch.textViews.firstMatch)
        app.typeKey("b", modifierFlags: [.control, .shift])
        let betaBoot = try XCTUnwrap((app.windows.firstMatch.textViews.firstMatch.value as? String)?
            .components(separatedBy: "\n").first { $0.hasPrefix("READY pid=") })
        let beta = try addAgent("Beta", binary, socket)
        // Tiled only after the second tab exists, so the hidden first tab has to
        // follow the new size. On macOS 27.2.1 AppKit otherwise ends the tab drag
        // below as soon as the tab bar moves to that differently sized tab.
        app.menuItems["_zoomLeft:"].firstMatch.click()

        _ = try gusttyCLI(binary, socket, ["windows", "create", "--directory", runtime.path])
        waitForText("READY", in: app.windows.firstMatch.textViews.firstMatch)
        app.typeKey("c", modifierFlags: [.control, .shift])
        let gamma = try addAgent("Gamma", binary, socket)
        app.typeKey("t", modifierFlags: .command)
        waitForText("READY", in: app.windows.firstMatch.textViews.firstMatch)
        app.typeKey("e", modifierFlags: [.control, .shift])
        app.menuItems["_zoomRight:"].firstMatch.click()
        XCTAssertTrue(app.wait(for: \.windows.count, toEqual: 2, timeout: 5))
        let first = app.windows.containing(.tab, identifier: "First original").firstMatch
        let other = app.windows.containing(.tab, identifier: "Other original").firstMatch
        assertRows(first, present: [alpha, beta], absent: [gamma])
        assertRows(other, present: [gamma], absent: [alpha, beta])
        _ = try gusttyCLI(binary, socket, ["agents", "report", beta, "blocked"])
        XCTAssertFalse(other.buttons["gustty-toast-\(beta)"].exists, "Background-window attention must not leak into this window")
        capture(other, "windows-01-scoped-agents")

        // Use native dragging, not a Gustty move command. Assert sidebar changes
        // before issuing a query that could reconcile the shared registry.
        first.tabs["First second"].click(forDuration: 0.3, thenDragTo: other.tabs["Other original"])
        let afterDrag = XCTAttachment(string: app.debugDescription)
        afterDrag.name = "windows-native-drag-accessibility"
        afterDrag.lifetime = .keepAlways
        add(afterDrag)
        capture(other, "windows-native-drag-target")
        assertRows(app.windows["First original"], present: [alpha], absent: [beta, gamma])
        assertRows(other, present: [beta, gamma], absent: [alpha])
        XCTAssertTrue(other.wait(for: \.tabs.count, toEqual: 3, timeout: 5))
        let moved = try agent(beta, binary, socket)
        XCTAssertEqual(moved["status"] as? String, "blocked")
        XCTAssertEqual(moved["windowID"] as? String, try agent(gamma, binary, socket)["windowID"] as? String)
        capture(other, "windows-02-native-drag")

        _ = try gusttyCLI(binary, socket, ["agents", "focus", beta])
        waitForText(betaBoot, in: other.textViews.firstMatch)
        app.typeKey("m", modifierFlags: [.control, .shift])
        XCTAssertTrue(app.wait(for: \.windows.count, toEqual: 3, timeout: 5))
        assertRows(app.windows.firstMatch, present: [beta], absent: [alpha, gamma])
        waitForText(betaBoot, in: app.windows.firstMatch.textViews.firstMatch)
        XCTAssertNotEqual(try agent(beta, binary, socket)["windowID"] as? String, moved["windowID"] as? String)
        app.menuItems["mergeAllWindows:"].firstMatch.click()
        XCTAssertTrue(app.wait(for: \.windows.count, toEqual: 1, timeout: 5))
        let merged = app.windows.firstMatch
        XCTAssertTrue(merged.wait(for: \.tabs.count, toEqual: 4, timeout: 5))
        assertRows(merged, present: [alpha, beta, gamma], absent: [])
        let all = try XCTUnwrap(gusttyCLI(binary, socket, ["agents", "list"])["agents"] as? [[String: Any]])
        XCTAssertEqual(Set(all.compactMap { $0["windowID"] as? String }).count, 1)
        XCTAssertEqual(try agent(beta, binary, socket)["tabID"] as? String, moved["tabID"] as? String)
        capture(merged, "windows-03-merged")

        // Native fullscreen and top-edge reveal remain owned by AppKit.
        app.typeKey("f", modifierFlags: [.command, .control])
        waitUntil {
            let windows = try? self.windowList(binary, socket)
            return windows?.first?["isFullscreen"] as? Bool == true
        }
        let fullscreen = app.windows.containing(.button, identifier: "gustty-agent-\(alpha)").firstMatch
        fullscreen.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0)).hover()
        // AppKit can host the revealed bar in NSToolbarFullScreenWindow, outside
        // the terminal content window's accessibility subtree.
        XCTAssertTrue(app.tabs.firstMatch.waitForExistence(timeout: 5))
        app.typeKey("t", modifierFlags: .command)
        XCTAssertTrue(app.wait(for: \.tabs.count, toEqual: 5, timeout: 5))
        waitForText("READY", in: fullscreen.textViews.firstMatch)
        assertRows(fullscreen, present: [alpha, beta, gamma], absent: [])
        fullscreen.buttons["gustty-agent-\(alpha)"].click()
        app.typeText("native-focus\n")
        waitForText("ECHO: native-focus", in: fullscreen.textViews.firstMatch)
        capture(fullscreen, "windows-04-fullscreen")
        app.typeKey("f", modifierFlags: [.command, .control])
        waitUntil { (try? self.windowList(binary, socket).first?["isFullscreen"] as? Bool) == false }
        _ = try gusttyCLI(binary, socket, ["windows", "focus", UUID().uuidString], expectedExit: 1)
        _ = try gusttyCLI(binary, socket, ["spaces", "list"], expectedExit: 2)
        app.typeKey("q", modifierFlags: .command)
        XCTAssertTrue(app.wait(for: .notRunning, timeout: 15))
    }

    private func addAgent(_ name: String, _ binary: URL, _ socket: String) throws -> String {
        let terminals = try XCTUnwrap(gusttyCLI(binary, socket, ["terminals", "list"])["terminals"] as? [[String: Any]])
        let id = try XCTUnwrap(terminals.first { $0["isFocused"] as? Bool == true }?["id"] as? String)
        let response = try gusttyCLI(binary, socket, ["agents", "add-fixture", id, name])
        return try XCTUnwrap((response["agent"] as? [String: Any])?["id"] as? String)
    }

    private func agent(_ id: String, _ binary: URL, _ socket: String) throws -> [String: Any] {
        try XCTUnwrap(gusttyCLI(binary, socket, ["agents", "inspect", id])["agent"] as? [String: Any])
    }

    private func windowList(_ binary: URL, _ socket: String) throws -> [[String: Any]] {
        try XCTUnwrap(gusttyCLI(binary, socket, ["windows", "list"])["windows"] as? [[String: Any]])
    }

    @MainActor private func assertRows(_ window: XCUIElement, present: [String], absent: [String]) {
        waitUntil {
            present.allSatisfy { window.buttons["gustty-agent-\($0)"].exists }
                && absent.allSatisfy { !window.buttons["gustty-agent-\($0)"].exists }
        }
    }

    @MainActor private func waitUntil(_ condition: @escaping () -> Bool) {
        let expectation = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in condition() }, object: nil)
        wait(for: [expectation], timeout: 10)
    }

    @MainActor private func waitForText(_ text: String, in element: XCUIElement) {
        waitUntil { (element.value as? String)?.contains(text) == true }
    }

    @MainActor private func capture(_ window: XCUIElement, _ name: String) {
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
