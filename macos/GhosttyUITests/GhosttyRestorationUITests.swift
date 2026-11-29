import XCTest

/// Exercises AppKit restoration across a normal quit, using a fresh app identity.
/// Run with the test helper's --restoration option; ordinary UI runs skip it.
final class GhosttyRestorationUITests: GhosttyCustomConfigCase {
    /// An observation of this Mac's defaults, not an assertion that defaults restore.
    /// The baseline runner gives this method its own fresh app identity.
    @MainActor
    func testDefaultPolicyQuitRelaunchObservation() throws {
        let appURL = try isolatedApplicationURL()
        let runtime = FileManager.default.temporaryDirectory
            .appendingPathComponent("gustty-default-policy-\(UUID().uuidString)", isDirectory: true)
        for directory in ["start", "alpha", "beta", "gamma"] {
            try FileManager.default.createDirectory(
                at: runtime.appendingPathComponent(directory), withIntermediateDirectories: true)
        }
        defer { try? FileManager.default.removeItem(at: runtime) }
        let fixture = try writeFixture(in: runtime)
        try updateConfig("""
        command = /bin/sh \(shellQuote(fixture.path)) \(shellQuote(runtime.path))
        working-directory = \(runtime.appendingPathComponent("start").path)
        title = Gustty Default Policy
        macos-titlebar-style = tabs
        window-width = 100
        window-height = 28
        window-save-state = default
        confirm-close-surface = false
        shell-integration = none
        cursor-style-blink = false
        font-family = Menlo
        font-size = 14
        keybind = ctrl+shift+a=set_tab_title:Default Alpha
        keybind = ctrl+shift+b=set_tab_title:Default Beta
        """)
        let app = try ghosttyApplication(defaultsSuite: nil, restoreState: nil, applicationURL: appURL)
        XCTAssertFalse(app.launchArguments.contains("-ApplePersistenceIgnoreState"))
        XCTAssertEqual(app.state, .notRunning)
        app.launchEnvironment["GHOSTTY_RESTORATION_PHASE"] = "before-quit"
        defer { app.terminate() }
        app.launch()
        let window = app.windows.firstMatch
        XCTAssertTrue(window.waitForExistence(timeout: 15))
        waitForText("CWD: start", in: window.textViews.firstMatch)
        app.typeText("alpha\n")
        waitForText("CWD: alpha", in: window.textViews.firstMatch)
        app.typeKey("a", modifierFlags: [.control, .shift])
        XCTAssertTrue(window.wait(for: \.title, toEqual: "Default Alpha", timeout: 5))
        app.typeKey("t", modifierFlags: .command)
        XCTAssertTrue(app.wait(for: \.tabs.count, toEqual: 2, timeout: 10))
        waitForText("BOOT: before-quit", in: window.textViews.firstMatch)
        app.typeText("beta\n")
        waitForText("CWD: beta", in: window.textViews.firstMatch)
        app.typeKey("b", modifierFlags: [.control, .shift])
        XCTAssertTrue(window.wait(for: \.title, toEqual: "Default Beta", timeout: 5))
        app.typeKey("d", modifierFlags: .command)
        XCTAssertTrue(window.wait(for: \.textViews.count, toEqual: 2, timeout: 10))
        let panes = panesLeftToRight(in: window)
        waitForText("BOOT: before-quit", in: panes[1])
        panes[1].typeText("gamma\n")
        waitForText("CWD: gamma", in: panes[1])
        capture(window, named: "default-before-quit")
        let before = layoutObservation(app)
        quitNormally(app)
        app.launchEnvironment["GHOSTTY_RESTORATION_PHASE"] = "after-quit"
        app.launch()
        XCTAssertTrue(window.waitForExistence(timeout: 15))
        waitForText("BOOT: after-quit", in: window.textViews.firstMatch)
        // AppKit may restore additional tabs asynchronously. Allow that to settle;
        // no layout outcome is prescribed by the default-policy observation.
        Thread.sleep(forTimeInterval: 3)
        capture(window, named: "default-after-relaunch")
        let report: [String: Any] = [
            "windowSaveState": "default",
            "applePersistenceIgnoreStateOverridden": false,
            "globalNSQuitAlwaysKeepsWindows": UserDefaults.standard
                .persistentDomain(forName: UserDefaults.globalDomain)?["NSQuitAlwaysKeepsWindows"] ?? "unset",
            "before": before,
            "after": layoutObservation(app)
        ]
        let data = try JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys])
        let attachment = XCTAttachment(data: data, uniformTypeIdentifier: "public.json")
        attachment.name = "default-policy-observation"
        attachment.lifetime = .keepAlways
        add(attachment)
        quitNormally(app)
    }

    @MainActor
    func testAlwaysRestoresTabsSplitsDirectoriesAndFocusAfterQuit() throws {
        let appURL = try isolatedApplicationURL()

        let runtime = FileManager.default.temporaryDirectory
            .appendingPathComponent("gustty-restoration-\(UUID().uuidString)", isDirectory: true)
        for directory in ["start", "alpha", "beta", "gamma"] {
            try FileManager.default.createDirectory(
                at: runtime.appendingPathComponent(directory), withIntermediateDirectories: true)
        }
        defer { try? FileManager.default.removeItem(at: runtime) }
        let fixture = try writeFixture(in: runtime)
        try updateConfig("""
        command = /bin/sh \(shellQuote(fixture.path)) \(shellQuote(runtime.path))
        working-directory = \(runtime.appendingPathComponent("start").path)
        title = Gustty Restoration
        macos-titlebar-style = tabs
        window-width = 100
        window-height = 28
        window-save-state = always
        confirm-close-surface = false
        shell-integration = none
        cursor-style-blink = false
        font-family = Menlo
        font-size = 14
        background = 151922
        foreground = d6dce8
        window-theme = dark
        keybind = ctrl+shift+a=set_tab_title:Restore Alpha
        keybind = ctrl+shift+b=set_tab_title:Restore Beta
        keybind = ctrl+shift+r=resize_split:left,10
        keybind = ctrl+shift+l=goto_split:left
        """)

        // AppKit reads the app's standard defaults, not our custom preferences suite.
        // The unique bundle ID isolates both these defaults and AppKit's saved windows.
        let app = try ghosttyApplication(defaultsSuite: nil, restoreState: true, applicationURL: appURL)
        XCTAssertEqual(app.state, .notRunning)
        app.launchEnvironment["GHOSTTY_CLEAR_USER_DEFAULTS"] = nil
        app.launchEnvironment["GHOSTTY_RESTORATION_PHASE"] = "before-quit"
        defer { app.terminate() }
        app.launch()

        let window = app.windows.firstMatch
        XCTAssertTrue(window.waitForExistence(timeout: 15))
        let firstTerminal = window.textViews.firstMatch
        XCTAssertTrue(firstTerminal.waitForExistence(timeout: 10))
        waitForText("CWD: start", in: firstTerminal)
        firstTerminal.typeText("alpha\n")
        waitForText("CWD: alpha", in: firstTerminal)
        firstTerminal.typeKey("a", modifierFlags: [.control, .shift])
        XCTAssertTrue(window.wait(for: \.title, toEqual: "Restore Alpha", timeout: 5))
        capture(window, named: "01-before-alpha")

        firstTerminal.typeKey("t", modifierFlags: .command)
        XCTAssertTrue(app.wait(for: \.tabs.count, toEqual: 2, timeout: 10))
        let secondTerminal = window.textViews.firstMatch
        waitForText("BOOT: before-quit", in: secondTerminal)
        secondTerminal.typeText("beta\n")
        waitForText("CWD: beta", in: secondTerminal)
        secondTerminal.typeKey("b", modifierFlags: [.control, .shift])
        XCTAssertTrue(window.wait(for: \.title, toEqual: "Restore Beta", timeout: 5))
        secondTerminal.typeKey("d", modifierFlags: .command)
        XCTAssertTrue(window.wait(for: \.textViews.count, toEqual: 2, timeout: 10))
        let beforePanes = panesLeftToRight(in: window)
        waitForText("BOOT: before-quit", in: beforePanes[1])
        beforePanes[1].typeText("gamma\n")
        waitForText("CWD: gamma", in: beforePanes[1])
        beforePanes[1].typeKey("r", modifierFlags: [.control, .shift])
        let unequalSplit = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            abs(beforePanes[0].frame.width - beforePanes[1].frame.width) > 20
        }, object: nil)
        wait(for: [unequalSplit], timeout: 5)
        app.typeKey("l", modifierFlags: [.control, .shift])
        // Verify focus without clicking a pane, so the saved focus has a known value.
        app.typeText("probe-before\n")
        waitForText("FOCUS: probe-before", in: beforePanes[0])
        capture(window, named: "02-before-beta-split")

        let beforeFrame = window.frame
        let beforeRatio = beforePanes[0].frame.width / window.frame.width
        let beforeTitles = app.tabs.allElementsBoundByIndex.map(\.title)
        XCTAssertEqual(beforeTitles, ["Restore Alpha", "Restore Beta"])

        // terminate() uses a debugger halt/SIGKILL; it cannot test a normal quit.
        quitNormally(app)
        app.launchEnvironment["GHOSTTY_RESTORATION_PHASE"] = "after-quit"
        app.launch()

        XCTAssertTrue(window.waitForExistence(timeout: 15))
        XCTAssertTrue(app.wait(for: \.tabs.count, toEqual: 2, timeout: 10), "Both tabs must return")
        XCTAssertTrue(window.wait(for: \.title, toEqual: "Restore Beta", timeout: 10),
                      "The selected tab must return")
        XCTAssertTrue(window.wait(for: \.textViews.count, toEqual: 2, timeout: 10))
        XCTAssertEqual(app.tabs.allElementsBoundByIndex.map(\.title), beforeTitles)
        let afterPanes = panesLeftToRight(in: window)
        for (pane, directory) in zip(afterPanes, ["beta", "gamma"]) {
            waitForText("BOOT: after-quit", in: pane)
            waitForText("CWD: \(directory)", in: pane)
        }
        XCTAssertEqual(window.frame.minX, beforeFrame.minX, accuracy: 3)
        XCTAssertEqual(window.frame.minY, beforeFrame.minY, accuracy: 3)
        XCTAssertEqual(window.frame.width, beforeFrame.width, accuracy: 3)
        XCTAssertEqual(window.frame.height, beforeFrame.height, accuracy: 3)
        // Keep the tolerance below our deliberate offset from an equal split.
        XCTAssertEqual(afterPanes[0].frame.width / window.frame.width, beforeRatio, accuracy: 0.005)
        // New fixture processes must receive input in the restored focused pane.
        app.typeText("probe-after\n")
        waitForText("FOCUS: probe-after", in: afterPanes[0])
        XCTAssertFalse((afterPanes[1].value as? String ?? "").contains("FOCUS: probe-after"))
        capture(window, named: "03-after-beta-split")

        app.tabs.element(boundBy: 0).click()
        XCTAssertTrue(window.wait(for: \.title, toEqual: "Restore Alpha", timeout: 5))
        XCTAssertTrue(window.wait(for: \.textViews.count, toEqual: 1, timeout: 5))
        waitForText("BOOT: after-quit", in: window.textViews.firstMatch)
        waitForText("CWD: alpha", in: window.textViews.firstMatch)
        capture(window, named: "04-after-alpha")
        quitNormally(app)
    }

    @MainActor
    func testNativeWindowsRestoreTabsAndHonorNeverPolicy() throws {
        let appURL = try isolatedApplicationURL()
        let binary = try XCTUnwrap(Bundle(url: appURL)?.executableURL)
        let runtime = FileManager.default.temporaryDirectory.appendingPathComponent("gustty-window-restore-\(UUID())")
        for directory in ["start", "alpha", "beta", "gamma", "project"] {
            try FileManager.default.createDirectory(at: runtime.appendingPathComponent(directory), withIntermediateDirectories: true)
        }
        let socket = FileManager.default.temporaryDirectory.appendingPathComponent("tr-\(UUID().uuidString.prefix(8))").path
        defer {
            try? FileManager.default.removeItem(at: runtime)
            try? FileManager.default.removeItem(atPath: socket + ".lock")
        }
        let fixture = try writeFixture(in: runtime)
        let config = """
        command = /bin/sh \(shellQuote(fixture.path)) \(shellQuote(runtime.path))
        working-directory = \(runtime.appendingPathComponent("start").path)
        macos-titlebar-style = tabs
        window-save-state = always
        confirm-close-surface = false
        shell-integration = none
        cursor-style-blink = false
        window-width = 100
        window-height = 28
        """
        try updateConfig(config)
        let app = try ghosttyApplication(defaultsSuite: nil, restoreState: nil, applicationURL: appURL)
        app.launchEnvironment["GHOSTTY_CLEAR_USER_DEFAULTS"] = nil
        app.launchEnvironment["GUSTTY_DISABLE_CONTROL"] = "0"
        app.launchEnvironment["GUSTTY_DISABLE_SIDEBAR"] = "0"
        app.launchEnvironment["GUSTTY_APP_SOCKET"] = socket
        app.launchEnvironment["GHOSTTY_RESTORATION_PHASE"] = "before-quit"
        defer { app.terminate() }
        app.launch()
        var window = app.windows.firstMatch
        XCTAssertTrue(window.waitForExistence(timeout: 15))
        waitForText("BOOT: before-quit", in: window.textViews.firstMatch)
        let main = try XCTUnwrap(nativeWindows(binary, socket).first)
        let mainTabID = try XCTUnwrap(main["selectedTabID"] as? String)
        app.typeText("alpha\n")
        waitForText("CWD: alpha", in: window.textViews.firstMatch)
        app.typeKey("d", modifierFlags: .command)
        XCTAssertTrue(window.wait(for: \.textViews.count, toEqual: 2, timeout: 10))
        let panes = panesLeftToRight(in: window)
        waitForText("BOOT: before-quit", in: panes[1])
        panes[1].typeText("beta\n")
        waitForText("CWD: beta", in: panes[1])
        capture(window, named: "windows-01-before-main")

        let projectFolder = runtime.appendingPathComponent("project").path
        let created = try gusttyCLI(binary, socket, ["windows", "create", "--directory", projectFolder])
        let project = try XCTUnwrap(created["window"] as? [String: Any])
        let projectID = try XCTUnwrap(project["id"] as? String)
        _ = try gusttyCLI(binary, socket, ["tabs", "create", projectID])
        window = app.windows.firstMatch
        waitForText("BOOT: before-quit", in: window.textViews.firstMatch)
        XCTAssertTrue(window.wait(for: \.tabs.count, toEqual: 2, timeout: 10))
        app.typeText("gamma\n")
        waitForText("CWD: gamma", in: window.textViews.firstMatch)
        let before = try nativeWindows(binary, socket)
        capture(window, named: "windows-02-before-project")
        quitNormally(app)

        app.launchEnvironment["GHOSTTY_RESTORATION_PHASE"] = "after-quit"
        app.launch()
        window = app.windows.firstMatch
        XCTAssertTrue(window.waitForExistence(timeout: 15))
        let restored = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            guard let windows = try? self.nativeWindows(binary, socket) else { return false }
            return windows.count == 2 && windows.contains { ($0["tabIDs"] as? [String])?.contains(mainTabID) == true }
        }, object: nil)
        wait(for: [restored], timeout: 15)
        let after = try nativeWindows(binary, socket)
        XCTAssertEqual(after.count, before.count)
        for saved in before {
            let savedTabs = try XCTUnwrap(saved["tabIDs"] as? [String])
            let actual = try XCTUnwrap(after.first { Set($0["tabIDs"] as? [String] ?? []) == Set(savedTabs) })
            XCTAssertEqual(actual["tabIDs"] as? [String], saved["tabIDs"] as? [String])
            XCTAssertEqual(actual["selectedTabID"] as? String, saved["selectedTabID"] as? String)
        }
        let projectTabID = try XCTUnwrap(before.first { $0["id"] as? String == projectID }?["selectedTabID"] as? String)
        _ = try gusttyCLI(binary, socket, ["tabs", "focus", projectTabID])
        window = app.windows.firstMatch
        XCTAssertTrue(window.wait(for: \.tabs.count, toEqual: 2, timeout: 10))
        waitForText("BOOT: after-quit", in: window.textViews.firstMatch)
        waitForText("CWD: gamma", in: window.textViews.firstMatch)
        capture(window, named: "windows-03-after-project")
        _ = try gusttyCLI(binary, socket, ["tabs", "focus", mainTabID])
        window = app.windows.firstMatch
        XCTAssertTrue(window.wait(for: \.textViews.count, toEqual: 2, timeout: 10))
        for (pane, directory) in zip(panesLeftToRight(in: window), ["alpha", "beta"]) {
            waitForText("BOOT: after-quit", in: pane)
            waitForText("CWD: \(directory)", in: pane)
        }
        capture(window, named: "windows-04-after-main")
        quitNormally(app)

        // Changing the existing setting before launch must also reject saved
        // Gustty tab metadata, using the same native restoration policy.
        try updateConfig(config.replacingOccurrences(of: "window-save-state = always", with: "window-save-state = never"))
        app.launchEnvironment["GHOSTTY_RESTORATION_PHASE"] = "never"
        app.launch()
        window = app.windows.firstMatch
        XCTAssertTrue(window.waitForExistence(timeout: 15))
        waitForText("BOOT: never", in: window.textViews.firstMatch)
        waitForText("CWD: start", in: window.textViews.firstMatch)
        let fresh = try nativeWindows(binary, socket)
        XCTAssertEqual(fresh.count, 1)
        XCTAssertNotEqual(fresh.first?["selectedTabID"] as? String, mainTabID)
        XCTAssertEqual((fresh.first?["tabIDs"] as? [String])?.count, 1)
        capture(window, named: "windows-05-never")
        quitNormally(app)
    }

    private func nativeWindows(_ binary: URL, _ socket: String) throws -> [[String: Any]] {
        try XCTUnwrap(gusttyCLI(binary, socket, ["windows", "list"])["windows"] as? [[String: Any]])
    }

    private func isolatedApplicationURL() throws -> URL {
        let environment = ProcessInfo.processInfo.environment
        guard let appPath = environment["GHOSTTY_TEST_APP_PATH"],
              let bundleID = environment["GHOSTTY_TEST_APP_BUNDLE_ID"] else {
            throw XCTSkip("Requires an isolated restoration app from a test runner")
        }
        let prefix = "local.gustty.restorationtests."
        XCTAssertTrue(bundleID.hasPrefix(prefix))
        XCTAssertNotNil(UUID(uuidString: String(bundleID.dropFirst(prefix.count))))
        let appURL = URL(fileURLWithPath: appPath, isDirectory: true)
        XCTAssertEqual(Bundle(url: appURL)?.bundleIdentifier, bundleID)
        return appURL
    }

    @MainActor
    private func layoutObservation(_ app: XCUIApplication) -> [String: Any] {
        [
            "tabTitles": app.tabs.allElementsBoundByIndex.map(\.title),
            "windows": app.windows.allElementsBoundByIndex.map { window in
                ["title": window.title, "frame": NSStringFromRect(window.frame),
                 "visiblePanes": window.textViews.allElementsBoundByIndex.map { pane in
                     ["frame": NSStringFromRect(pane.frame), "text": pane.value as? String ?? ""]
                 }] as [String: Any]
            }
        ]
    }

    private func writeFixture(in runtime: URL) throws -> URL {
        let fixture = runtime.appendingPathComponent("terminal.sh")
        try #"""
        set -eu
        root=$1
        report() {
            printf '\033[2J\033[H'
            # OSC 7 reports cwd just as shell integration would. No user shell files run.
            printf '\033]7;file://localhost%s\007' "$(pwd -P)"
            printf 'Gustty restoration fixture\nBOOT: %s\nCWD: %s\n' \
                "$GHOSTTY_RESTORATION_PHASE" "${PWD##*/}"
        }
        report
        while IFS= read -r line; do
            case "$line" in
                alpha|beta|gamma) cd "$root/$line"; report ;;
                probe-*) printf 'FOCUS: %s\n' "$line" ;;
            esac
        done
        """#.write(to: fixture, atomically: true, encoding: .utf8)
        return fixture
    }

    private func shellQuote(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    @MainActor
    private func panesLeftToRight(in window: XCUIElement) -> [XCUIElement] {
        window.textViews.allElementsBoundByIndex.sorted { $0.frame.minX < $1.frame.minX }
    }

    @MainActor
    private func quitNormally(_ app: XCUIApplication) {
        app.typeKey("q", modifierFlags: .command)
        XCTAssertTrue(app.wait(for: .notRunning, timeout: 15), "Command-Q must finish before relaunch")
    }

    @MainActor
    private func waitForText(_ text: String, in element: XCUIElement) {
        let expectation = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "value CONTAINS %@", text), object: element)
        wait(for: [expectation], timeout: 10)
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
