import AppKit
import XCTest

final class GusttyForegroundUtilityUITests: GhosttyCustomConfigCase {
    @MainActor
    func testForegroundCommandsPreserveShellLayoutAndNativeEditors() throws {
        let fixture = try foregroundFixture()
        try installExtension(fixture)
        let app = fixture.app, window = app.windows.firstMatch
        func cli(_ args: [String]) throws -> [String: Any] { try gusttyCLI(fixture.binary, fixture.socket, args) }
        app.typeKey("d", modifierFlags: .command)
        XCTAssertTrue(window.wait(for: \.textViews.count, toEqual: 2, timeout: 10))
        let original = try terminalList(fixture)
        let terminal = try XCTUnwrap(original.first { $0["isFocused"] as? Bool == true })
        let id = try XCTUnwrap(terminal["id"] as? String), tab = try XCTUnwrap(terminal["tabID"] as? String)
        let pid = try fixture.pid(id)
        let agent = try XCTUnwrap(cli(["agents", "add-fixture", id, "Utility focus fixture"])["agent"] as? [String: Any])
        let agentID = try XCTUnwrap(agent["id"] as? String)
        let row = window.buttons["gustty-agent-\(agentID)"]
        XCTAssertTrue(row.wait(for: \.isSelected, toEqual: true, timeout: 5))
        app.typeText("printf 'BEFORE UTILITY\\n'\nutility_fixture session-tasks\n")
        let draft = window.textFields["gustty-extension-tasks-draft"]
        let opened = draft.waitForExistence(timeout: 10)
        if !opened {
            gusttyCapture(window, "foreground-launch-failure")
            let text = XCTAttachment(string: window.textViews.allElementsBoundByIndex.map { $0.value as? String ?? "" }.joined(separator: "\n---\n"))
            text.name = "foreground-launch-terminal-output"
            text.lifetime = .keepAlways
            add(text)
            _ = try cli(["panes", "list"])
        }
        XCTAssertTrue(opened)
        XCTAssertTrue(row.wait(for: \.isSelected, toEqual: false, timeout: 5), "A utility must not highlight the hidden agent terminal")
        let result = fixture.runtime.appendingPathComponent(id + ".result")
        XCTAssertFalse(FileManager.default.fileExists(atPath: result.path), "The foreground command must still be waiting")
        let during = try XCTUnwrap(cli(["panes", "list"])["panes"] as? [[String: Any]])
        XCTAssertEqual(during.count, 2)
        XCTAssertEqual(during.first { $0["id"] as? String == id }?["kind"] as? String, "extension")
        XCTAssertEqual(Set(try terminalList(fixture).compactMap { $0["id"] as? String }), Set(original.compactMap { $0["id"] as? String }))
        gusttyCapture(window, "foreground-01-tasks-in-terminal-split")
        draft.click()
        app.typeText("Shared task\nDraft")
        _ = try cli(["panes", "resize", id, "left", "40"])
        app.typeText(" retained")
        XCTAssertEqual(draft.value as? String, "Draft retained")
        XCTAssertFalse(row.isSelected, "A native field editor belongs to the utility")
        // Background native window/tab creation must preserve the extension's field editor.
        let background = try cli(["windows", "create", "--no-focus"])
        app.typeText(" window")
        XCTAssertEqual(draft.value as? String, "Draft retained window")
        let windowID = try XCTUnwrap(terminal["windowID"] as? String)
        let backgroundTab = try cli(["tabs", "create", windowID, "--no-focus"])
        app.typeText(" tab")
        XCTAssertEqual(draft.value as? String, "Draft retained window tab")
        _ = try cli(["tabs", "close", XCTUnwrap(backgroundTab["tabID"] as? String)])
        _ = try cli(["windows", "close", XCTUnwrap((background["window"] as? [String: Any])?["id"] as? String)])
        app.typeKey("t", modifierFlags: .command)
        gusttyWaitForText("SHELL READY", in: app.windows.firstMatch.textViews.firstMatch)
        _ = try cli(["tabs", "focus", tab])
        XCTAssertTrue(draft.waitForExistence(timeout: 10))
        app.typeText(" after tab")
        XCTAssertEqual(draft.value as? String, "Draft retained window tab after tab")
        gusttyCapture(window, "foreground-02-editor-after-native-tab-switch")
        let tasks = try XCTUnwrap(cli(["utility", "invoke", id, #"{"action":"list"}"#])["tasks"] as? [[String: Any]])
        XCTAssertTrue(tasks.contains { $0["title"] as? String == "Shared task" })
        _ = try cli(["utility", "invoke", id, #"{"action":"set-draft","draft":""}"#])
        window.buttons["gustty-utility-back"].click()
        waitForFile(result)
        XCTAssertEqual(try String(contentsOf: result, encoding: .utf8), "session-tasks:0:\(pid)")
        XCTAssertEqual(try fixture.pid(id), pid)
        let terminalText = window.textViews.matching(NSPredicate(format: "value CONTAINS %@", "BEFORE UTILITY")).firstMatch
        gusttyWaitForText("UTILITY RETURNED", in: terminalText)
        XCTAssertTrue(row.wait(for: \.isSelected, toEqual: true, timeout: 5), "Back to Terminal restores the agent highlight")
        gusttyCapture(window, "foreground-03-original-shell-and-scrollback")
        try FileManager.default.removeItem(at: result)
        app.typeText("utility_fixture session-tasks\n")
        let reopened = window.textFields["gustty-extension-tasks-draft"]
        XCTAssertTrue(reopened.waitForExistence(timeout: 10))
        XCTAssertTrue(try cli(["utility", "invoke", id, #"{"action":"list"}"#])["ok"] as? Bool == true)
        app.typeKey("d", modifierFlags: .command)
        waitUntil { (try? self.terminalList(fixture).count) == original.count + 2 }
        XCTAssertTrue(reopened.exists, "Splitting from a utility must keep that utility alive")
        gusttyCapture(window, "foreground-04-extension-and-new-shell")
        let split = try XCTUnwrap(terminalList(fixture).first { $0["isFocused"] as? Bool == true }?["id"] as? String)
        _ = try cli(["panes", "zoom", split])
        _ = try cli(["panes", "focus", id])
        XCTAssertTrue(reopened.waitForExistence(timeout: 10), "Focusing the utility reveals it behind another pane's zoom")
        _ = try cli(["terminals", "focus", id])
        waitUntil { ((try? cli(["panes", "inspect", id]))?["pane"] as? [String: Any])?["kind"] as? String == "terminal" }
        waitForFile(result)
        XCTAssertEqual(try String(contentsOf: result, encoding: .utf8), "session-tasks:0:\(pid)")
        XCTAssertEqual(try fixture.pid(id), pid)
    }

    @MainActor
    func testForegroundUtilityFollowsMovesAndEndsWhenPaneCloses() throws {
        let fixture = try foregroundFixture()
        try installExtension(fixture)
        let app = fixture.app
        func cli(_ args: [String]) throws -> [String: Any] { try gusttyCLI(fixture.binary, fixture.socket, args) }
        let original = try XCTUnwrap(terminalList(fixture).first)
        let id = try XCTUnwrap(original["id"] as? String)
        let pid = try fixture.pid(id)
        let created = try cli(["windows", "create", "--no-focus"])
        let targetTab = try XCTUnwrap(created["tabID"] as? String)
        let target = try XCTUnwrap(terminalList(fixture).first { $0["tabID"] as? String == targetTab }?["id"] as? String)
        app.typeText("utility_fixture session-tasks\n")
        let source = app.windows.containing(.textField, identifier: "gustty-extension-tasks-draft").firstMatch
        let draft = source.textFields["gustty-extension-tasks-draft"]
        XCTAssertTrue(draft.waitForExistence(timeout: 10))
        draft.click()
        app.typeText("Moving draft")
        gusttyCapture(source, "foreground-move-01-original-utility")
        _ = try cli(["panes", "move", id, target, "right"])
        let destination = app.windows.firstMatch
        let moved = destination.textFields["gustty-extension-tasks-draft"]
        XCTAssertTrue(moved.waitForExistence(timeout: 10))
        app.typeText(" intact")
        XCTAssertEqual(moved.value as? String, "Moving draft intact")
        XCTAssertEqual(try fixture.pid(id), pid)
        XCTAssertEqual(try terminalList(fixture).first { $0["id"] as? String == id }?["tabID"] as? String, targetTab)
        gusttyCapture(destination, "foreground-move-02-editor-in-destination")
        _ = try cli(["utility", "invoke", id, #"{"action":"set-draft","draft":""}"#])
        destination.buttons["gustty-utility-back"].click()
        let result = fixture.runtime.appendingPathComponent(id + ".result")
        waitForFile(result)
        XCTAssertEqual(try String(contentsOf: result, encoding: .utf8), "session-tasks:0:\(pid)")
        gusttyCapture(destination, "foreground-move-03-original-shell-returned")
        app.typeText("utility_fixture session-tasks\n")
        XCTAssertTrue(destination.textFields["gustty-extension-tasks-draft"].waitForExistence(timeout: 10))
        _ = try cli(["panes", "close", id])
        waitUntil { (try? self.terminalList(fixture).contains { $0["id"] as? String == id }) == false }
        XCTAssertEqual(try terminalList(fixture).map { $0["id"] as? String }, [target])
        XCTAssertFalse(destination.buttons["gustty-utility-back"].exists)
        gusttyCapture(destination, "foreground-move-04-surviving-terminal")
    }

    @MainActor
    func testExtensionNotificationsPreserveFocusAndReturnToTheirView() throws {
        let fixture = try foregroundFixture(extraConfiguration: "gustty-extension-notify = persistent")
        let app = fixture.app, window = app.windows.firstMatch
        let log = fixture.runtime.appendingPathComponent("notifications.json")
        func cli(_ args: [String]) throws -> [String: Any] { try gusttyCLI(fixture.binary, fixture.socket, args) }
        let terminal = try XCTUnwrap(terminalList(fixture).first)
        let first = try XCTUnwrap(terminal["id"] as? String)
        func invoke(_ command: [String: Any]) throws -> [String: Any] {
            let data = try JSONSerialization.data(withJSONObject: command)
            return try cli(["utility", "invoke", first, XCTUnwrap(String(data: data, encoding: .utf8))])
        }
        func events() -> [[String: String]] {
            guard let data = try? Data(contentsOf: log),
                  let values = try? JSONSerialization.jsonObject(with: data) as? [[String: String]] else { return [] }
            return values
        }
        func notify(_ title: String) throws {
            XCTAssertEqual(try invoke(["action": "notify", "title": title, "message": "All checks passed."])["accepted"] as? Bool, true)
        }
        try installExtension(fixture)
        app.typeText("native_utility_fixture\n")
        let draft = window.textFields["gustty-extension-tasks-draft"]
        XCTAssertTrue(draft.waitForExistence(timeout: 10))
        draft.click()
        app.typeText("preserve")
        XCTAssertEqual(try invoke(["action": "get-context"])["isFocused"] as? Bool, true)
        try notify("Saved while focused")
        let toast = window.buttons["gustty-extension-toast-\(first)"]
        XCTAssertTrue(toast.waitForExistence(timeout: 5))
        XCTAssertLessThan(toast.frame.maxY, window.frame.midY, "Extension toasts use the same top-right default")
        XCTAssertGreaterThan(toast.frame.midX, window.frame.midX)
        app.typeText("-draft")
        XCTAssertEqual(draft.value as? String, "preserve-draft", "Notification must not steal the field editor")
        XCTAssertEqual(try invoke(["action": "get-context"])["isFocused"] as? Bool, true)
        XCTAssertTrue(events().isEmpty, "Default extension alerts are silent in-app toasts")
        gusttyCapture(window, "extension-notifications-01-focused-view")

        app.typeKey("t", modifierFlags: .command)
        gusttyWaitForText("SHELL READY", in: window.textViews.firstMatch)
        XCTAssertEqual(try invoke(["action": "get-context"])["isFocused"] as? Bool, false)
        try notify("Ready in another tab")
        XCTAssertTrue(toast.waitForExistence(timeout: 5))
        toast.click()
        XCTAssertTrue(draft.waitForExistence(timeout: 5))
        waitUntil { (try? invoke(["action": "get-context"])["isFocused"] as? Bool) == true }
        XCTAssertEqual(draft.value as? String, "preserve-draft")
        XCTAssertEqual((try cli(["panes", "inspect", first])["pane"] as? [String: Any])?["kind"] as? String, "extension")
        XCTAssertFalse(app.buttons["Discard Changes"].exists, "Notification clicks must not reveal the underlying shell")
        waitUntil { !toast.exists }
        try notify("Dismiss through context")
        XCTAssertTrue(toast.waitForExistence(timeout: 5))
        _ = try invoke(["action": "dismiss-notification"])
        waitUntil { !toast.exists }

        app.typeKey("n", modifierFlags: .command)
        waitUntil { app.windows.count == 2 }
        let other = app.windows.firstMatch
        gusttyWaitForText("SHELL READY", in: other.textViews.firstMatch)
        try notify("Ready in another window")
        waitUntil { events().contains { $0["action"] == "deliver" } }
        let delivered = try XCTUnwrap(events().first { $0["action"] == "deliver" })
        XCTAssertEqual(delivered["title"], "Extension Tasks")
        XCTAssertEqual(delivered["subtitle"], "Ready in another window")
        XCTAssertEqual(delivered["body"], "All checks passed.")
        XCTAssertEqual(try invoke(["action": "get-context"])["isFocused"] as? Bool, false)
        XCTAssertFalse(other.buttons["gustty-extension-toast-\(first)"].exists)
        app.typeText("printf 'STILL IN OTHER WINDOW\\n'\n")
        gusttyWaitForText("STILL IN OTHER WINDOW", in: other.textViews.firstMatch)
        gusttyCapture(other, "extension-notifications-02-background-view")

        app.typeKey("h", modifierFlags: .command)
        waitUntil { app.state == .runningBackground }
        try notify("Ready while inactive")
        waitUntil { events().filter { $0["action"] == "deliver" }.count == 2 }
        XCTAssertEqual(app.state, .runningBackground)
        XCTAssertEqual(try invoke(["action": "get-context"])["isFocused"] as? Bool, false)
        app.activate()
        _ = try cli(["panes", "focus", first])
        XCTAssertTrue(app.windows.firstMatch.textFields["gustty-extension-tasks-draft"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.windows.firstMatch.buttons["gustty-extension-toast-\(first)"].exists, "Native notifications do not replay as toasts")
        _ = try invoke(["action": "set-draft", "draft": ""])
        app.windows.firstMatch.buttons["gustty-utility-back"].click()
        gusttyWaitForText("NATIVE UTILITY RETURNED 0", in: app.windows.firstMatch.textViews.firstMatch)
        let lastID = try XCTUnwrap(events().last { $0["action"] == "deliver" }?["id"])
        waitUntil { events().contains { $0["action"] == "remove" && $0["id"] == lastID } }
        gusttyCapture(app.windows.firstMatch, "extension-notifications-03-close-clears-notification")
    }

    @MainActor
    func testCompiledNativeExtensionSharesUIAndCLIStateAndKeepsShell() throws {
        let fixture = try foregroundFixture()
        let app = fixture.app, window = app.windows.firstMatch
        func cli(_ args: [String]) throws -> [String: Any] { try gusttyCLI(fixture.binary, fixture.socket, args) }
        func invoke(_ pane: String, _ command: [String: Any]) throws -> [String: Any] {
            let data = try JSONSerialization.data(withJSONObject: command)
            let json = try XCTUnwrap(String(data: data, encoding: .utf8))
            return try cli(["utility", "invoke", pane, json])
        }
        let first = try XCTUnwrap(terminalList(fixture).first?["id"] as? String)
        let pid = try fixture.pid(first)
        try installExtension(fixture)
        let unopened = try XCTUnwrap(cli(["utility", "inspect", "session-tasks"])["extensionInfo"] as? [String: Any])
        XCTAssertNil(unopened["loaded"])
        XCTAssertNil(unopened["actions"])
        let discovered = try XCTUnwrap(cli(["utility", "inspect", "session-tasks", "--load"])["extensionInfo"] as? [String: Any])
        XCTAssertEqual((discovered["installed"] as? [String: Any])?["version"] as? String, "1.0.0")
        XCTAssertEqual((discovered["loaded"] as? [String: Any])?["apiVersion"] as? Int, 3)
        XCTAssertEqual(discovered["restartRequired"] as? Bool, false)
        XCTAssertEqual((discovered["actions"] as? [[String: Any]])?.map { $0["keybindingAction"] as? String },
                       ["extension:session-tasks:add_task", "extension:session-tasks:add_task_and_return"])
        let terminal = try XCTUnwrap(cli(["panes", "inspect", first])["pane"] as? [String: Any])
        XCTAssertEqual(terminal["kind"] as? String, "terminal", "Discovery creates no extension view")
        XCTAssertEqual(try fixture.pid(first), pid)
        XCTAssertEqual(try terminalList(fixture).first { $0["isFocused"] as? Bool == true }?["id"] as? String, first)
        app.typeText("printf 'BEFORE NATIVE UTILITY\\n'\nnative_utility_fixture\n")
        let drafts = window.textFields.matching(identifier: "gustty-extension-tasks-draft")
        XCTAssertTrue(drafts.firstMatch.waitForExistence(timeout: 10))
        let firstDraft = drafts.firstMatch
        firstDraft.click()
        app.typeText("From native UI\nFirst draft")
        let listed = try XCTUnwrap(invoke(first, ["action": "list"])["tasks"] as? [[String: Any]])
        let task = try XCTUnwrap(listed.first)
        XCTAssertEqual(task["title"] as? String, "From native UI")
        let taskID = try XCTUnwrap(task["id"] as? String)
        _ = try invoke(first, ["action": "set-complete", "id": taskID, "complete": true])
        let row = window.buttons["gustty-extension-task-\(taskID)"]
        waitUntil { row.value as? String == "Complete" }
        let info = try cli(["panes", "inspect", first])
        XCTAssertEqual((info["pane"] as? [String: Any])?["kind"] as? String, "extension")
        XCTAssertEqual((info["pane"] as? [String: Any])?["title"] as? String, "Extension Tasks")
        gusttyCapture(window, "native-extension-01-ui-and-cli")

        app.typeKey("d", modifierFlags: .command)
        waitUntil { (try? self.terminalList(fixture).count) == 2 }
        let second = try XCTUnwrap(terminalList(fixture).first { $0["isFocused"] as? Bool == true }?["id"] as? String)
        gusttyWaitForText("SHELL READY", in: window.textViews.firstMatch)
        app.typeText("native_utility_fixture\n")
        XCTAssertTrue(window.wait(for: \.textFields.count, toEqual: 2, timeout: 10))
        let ordered = drafts.allElementsBoundByIndex.sorted { $0.frame.minX < $1.frame.minX }
        XCTAssertEqual(ordered[0].value as? String, "First draft")
        ordered[1].click()
        _ = try invoke(second, ["action": "set-draft", "draft": "Second draft"])
        XCTAssertEqual(ordered[0].value as? String, "First draft", "Commands preserve the neighboring draft")
        waitUntil { ordered[1].value as? String == "Second draft" }
        XCTAssertEqual(try invoke(second, ["action": "get-draft"])["draft"] as? String, "Second draft")
        _ = try invoke(second, ["action": "add", "title": "From CLI in another pane"])
        let shared = window.buttons.matching(NSPredicate(format: "label == %@", "From CLI in another pane"))
        waitUntil { shared.count == 2 }
        gusttyCapture(window, "native-extension-02-shared-data-independent-drafts")

        _ = try cli(["panes", "resize", first, "right", "40"])
        ordered[1].click()
        let inspected = try XCTUnwrap(cli(["utility", "inspect", "session-tasks"])["extensionInfo"] as? [String: Any])
        XCTAssertEqual((inspected["actions"] as? [[String: Any]])?.count, 2)
        app.typeText(" after resize")
        XCTAssertEqual(ordered[1].value as? String, "Second draft after resize")
        gusttyCapture(window, "native-extension-03-native-focus-and-resize")
        let refused = try gusttyCLI(fixture.binary, fixture.socket, ["terminals", "focus", first], expectedExit: 1)
        XCTAssertEqual((refused["error"] as? [String: Any])?["code"] as? String, "unsaved_extension_changes")
        let back = window.buttons.matching(identifier: "gustty-utility-back").allElementsBoundByIndex
            .sorted { $0.frame.minX < $1.frame.minX }
        back[0].click()
        let discard = app.buttons["Discard Changes"].firstMatch
        XCTAssertTrue(discard.waitForExistence(timeout: 5))
        gusttyCapture(window, "native-extension-unsaved-cancel")
        app.buttons["Cancel"].firstMatch.click()
        XCTAssertEqual(ordered[0].value as? String, "First draft")
        back[0].click()
        XCTAssertTrue(discard.waitForExistence(timeout: 5))
        discard.click()
        waitForFile(fixture.runtime.appendingPathComponent(first + ".native-result"))
        XCTAssertEqual(try fixture.pid(first), pid)
        let shell = window.textViews.firstMatch
        gusttyWaitForText("NATIVE UTILITY RETURNED 0", in: shell)
        gusttyWaitForText("BEFORE NATIVE UTILITY", in: shell)
        let remaining = try XCTUnwrap(invoke(second, ["action": "list"])["tasks"] as? [[String: Any]])
        XCTAssertEqual(remaining.count, 2)
        gusttyCapture(window, "native-extension-04-original-shell-restored")
        // No process-close warning is enabled in this fixture: only the draft
        // should require confirmation, through both native keys and the CLI.
        _ = try cli(["panes", "focus", second])
        app.typeKey("w", modifierFlags: .command)
        XCTAssertTrue(app.buttons["Close"].firstMatch.waitForExistence(timeout: 5))
        app.buttons["Cancel"].firstMatch.click()
        let target = try XCTUnwrap(terminalList(fixture).first { $0["id"] as? String == second })
        for (group, key) in [("tabs", "tabID"), ("windows", "windowID")] {
            let targetID = try XCTUnwrap(target[key] as? String)
            XCTAssertEqual(try cli([group, "close", targetID])["closeStatus"] as? String, "confirmation_pending")
            XCTAssertTrue(app.buttons["Close"].firstMatch.waitForExistence(timeout: 5))
            app.buttons["Cancel"].firstMatch.click()
            XCTAssertEqual(try terminalList(fixture).count, 2)
        }
        let close = try cli(["panes", "close", second])
        XCTAssertEqual(close["closeStatus"] as? String, "confirmation_pending")
        let confirmClose = app.buttons["Close"].firstMatch
        XCTAssertTrue(confirmClose.waitForExistence(timeout: 5))
        app.buttons["Cancel"].firstMatch.click()
        XCTAssertEqual(drafts.firstMatch.value as? String, "Second draft after resize")
        _ = try cli(["panes", "close", second])
        XCTAssertTrue(confirmClose.waitForExistence(timeout: 5))
        confirmClose.click()
        waitUntil { (try? self.terminalList(fixture).count) == 1 }
        XCTAssertFalse(drafts.firstMatch.exists)
        XCTAssertEqual(try fixture.pid(first), pid)
    }

    @MainActor
    func testCompiledNativeExtensionThemeReloadPreservesDraftsAndFocus() throws {
        let fixture = try foregroundFixture()
        let app = fixture.app, window = app.windows.firstMatch
        let path = try XCTUnwrap(app.launchEnvironment["GHOSTTY_CONFIG_PATH"])
        let base = try String(contentsOfFile: path, encoding: .utf8)
        func reload(light: Bool) throws {
            let colors = light ? ["f8f0cc", "504834", "b3493d", "4f7a36", "416a91"]
                               : ["20252b", "e1d5b8", "c7524a", "9fb97d", "88b5cb"]
            let title = light ? "Extension light theme" : "Extension dark theme"
            try updateConfig(base + "\n" + """
            background = \(colors[0])
            foreground = \(colors[1])
            palette = 1=\(colors[2])
            palette = 2=\(colors[3])
            palette = 4=\(colors[4])
            title = \(title)
            """)
            app.typeKey(",", modifierFlags: [.command, .shift])
            waitUntil { window.title == title }
        }
        try reload(light: false)
        try installExtension(fixture)
        app.typeText("native_utility_fixture\n")
        let drafts = window.textFields.matching(identifier: "gustty-extension-tasks-draft")
        XCTAssertTrue(drafts.firstMatch.waitForExistence(timeout: 10))
        drafts.firstMatch.click()
        app.typeText("Shared task\nFirst unfinished draft")
        let task = window.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "gustty-extension-task-")).firstMatch
        task.click()
        app.typeKey("d", modifierFlags: .command)
        waitUntil { (try? self.terminalList(fixture).count) == 2 }
        gusttyWaitForText("SHELL READY", in: window.textViews.firstMatch)
        app.typeText("native_utility_fixture\n")
        waitUntil { drafts.count == 2 }
        let ordered = drafts.allElementsBoundByIndex.sorted { $0.frame.minX < $1.frame.minX }
        ordered[1].click()
        app.typeKey(.return, modifierFlags: [])
        XCTAssertTrue(window.staticTexts["gustty-extension-tasks-error"].firstMatch.exists)
        app.typeText("Second unfinished draft")
        func backgroundsMatch(light: Bool) -> Bool {
            guard let bitmap = NSBitmapImageRep(data: window.screenshot().pngRepresentation) else { return false }
            let scale = CGFloat(bitmap.pixelsWide) / window.frame.width
            let y = Int((window.frame.height - 80) * scale)
            // Compare rendered colors in the same screenshot color space;
            // display profiles can change their numeric values from config RGB.
            guard let sidebar = bitmap.colorAt(x: Int(20 * scale), y: y)?.usingColorSpace(.sRGB) else { return false }
            let expected = [sidebar.redComponent, sidebar.greenComponent, sidebar.blueComponent]
            guard light ? expected.allSatisfy({ $0 > 0.7 }) : expected.allSatisfy({ $0 < 0.3 }) else { return false }
            return ordered.allSatisfy { draft in
                let x = Int((draft.frame.midX - window.frame.minX) * scale)
                guard let color = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { return false }
                let actual = [color.redComponent, color.greenComponent, color.blueComponent]
                let matches = zip(actual, expected).allSatisfy { abs($0.0 - $0.1) < 0.01 }
                if !matches { print("Extension background at \(x),\(y): \(actual), sidebar \(expected)") }
                return matches
            }
        }
        gusttyCapture(window, "extension-theme-01-dark")
        waitUntil { backgroundsMatch(light: false) }
        try reload(light: true)
        gusttyCapture(window, "extension-theme-02-light-both-panes")
        waitUntil { backgroundsMatch(light: true) }
        XCTAssertEqual(ordered[0].value as? String, "First unfinished draft")
        XCTAssertEqual(ordered[1].value as? String, "Second unfinished draft")
        app.typeText(" retained")
        XCTAssertEqual(ordered[1].value as? String, "Second unfinished draft retained", "Theme updates retain the active field editor")
        gusttyCapture(window, "extension-theme-03-draft-retained")
    }

    @MainActor
    func testCompiledNativeExtensionActionsUseFocusedDraftAndReloadBindings() throws {
        let fixture = try foregroundFixture()
        let app = fixture.app, window = app.windows.firstMatch
        let configPath = try XCTUnwrap(app.launchEnvironment["GHOSTTY_CONFIG_PATH"])
        let base = try String(contentsOfFile: configPath, encoding: .utf8)
        func configuration(_ key: String) -> String {
            base + "\n" + """
            gustty-keybind = clear
            gustty-keybind = super+shift+\(key)=extension:session-tasks:add_task
            gustty-keybind = super+shift+l=extension:other-extension:add_task
            gustty-keybind = super+shift+u=extension:session-tasks:unknown
            gustty-keybind = super+shift+enter=back_to_terminal
            gustty-keybind = super+shift+r=extension:session-tasks:add_task_and_return
            keybind = super+shift+j=text:ACTION_FALLTHROUGH
            """
        }
        func reload(_ key: String, title: String) throws {
            try updateConfig(configuration(key) + "\ntitle = \(title)\n")
            app.typeKey(",", modifierFlags: [.command, .shift])
            waitUntil { window.title == title }
        }
        func cli(_ args: [String]) throws -> [String: Any] { try gusttyCLI(fixture.binary, fixture.socket, args) }
        func tasks(_ pane: String) throws -> [String] {
            let result = try cli(["utility", "invoke", pane, #"{"action":"list"}"#])
            return try XCTUnwrap(result["tasks"] as? [[String: Any]]).compactMap { $0["title"] as? String }
        }
        try reload("j", title: "Extension action fixture")
        let first = try XCTUnwrap(terminalList(fixture).first?["id"] as? String)
        try installExtension(fixture)
        // A configured action never opens an extension or captures shell input.
        app.typeText("printf '%s\\n' '")
        app.typeKey("j", modifierFlags: [.command, .shift])
        app.typeText("'\n")
        gusttyWaitForText("ACTION_FALLTHROUGH", in: window.textViews.firstMatch)
        app.typeText("native_utility_fixture\n")
        let drafts = window.textFields.matching(identifier: "gustty-extension-tasks-draft")
        XCTAssertTrue(drafts.firstMatch.waitForExistence(timeout: 10))
        drafts.firstMatch.click()
        app.typeText("First draft")
        app.typeKey("l", modifierFlags: [.command, .shift])
        app.typeKey("u", modifierFlags: [.command, .shift])
        XCTAssertTrue(try tasks(first).isEmpty, "Other extensions and unknown actions cannot submit this draft")
        XCTAssertEqual(drafts.firstMatch.value as? String, "First draft")
        app.typeKey("j", modifierFlags: [.command, .shift])
        waitUntil { drafts.firstMatch.value as? String == "" }
        XCTAssertEqual(try tasks(first), ["First draft"])
        gusttyCapture(window, "extension-actions-01-configured-action")

        app.typeText("Keep first draft")
        app.typeKey("d", modifierFlags: .command)
        waitUntil { (try? self.terminalList(fixture).count) == 2 }
        let second = try XCTUnwrap(terminalList(fixture).first { $0["isFocused"] as? Bool == true }?["id"] as? String)
        gusttyWaitForText("SHELL READY", in: window.textViews.firstMatch)
        app.typeText("native_utility_fixture\n")
        waitUntil { drafts.count == 2 }
        let ordered = drafts.allElementsBoundByIndex.sorted { $0.frame.minX < $1.frame.minX }
        ordered[1].click()
        app.typeText("Second draft")
        app.typeKey("j", modifierFlags: [.command, .shift])
        waitUntil { ordered[1].value as? String == "" }
        XCTAssertEqual(ordered[0].value as? String, "Keep first draft")
        XCTAssertEqual(try tasks(second), ["First draft", "Second draft"])
        gusttyCapture(window, "extension-actions-02-focused-view-only")

        try reload("k", title: "Extension actions reloaded")
        ordered[0].click()
        app.typeKey("j", modifierFlags: [.command, .shift])
        XCTAssertEqual(try tasks(first).count, 2, "The old shortcut is no longer an extension action")
        app.typeKey("k", modifierFlags: [.command, .shift])
        waitUntil { ordered[0].value as? String == "" }
        XCTAssertEqual(try tasks(first), ["First draft", "Second draft", "Keep first draft"])
        app.typeKey("k", modifierFlags: [.command, .shift])
        XCTAssertEqual(try tasks(first).count, 3, "An empty draft is handled without submitting anything")
        XCTAssertTrue(window.staticTexts["gustty-extension-tasks-error"].firstMatch.exists)
        gusttyCapture(window, "extension-actions-03-reload-and-validation")

        app.typeKey(.return, modifierFlags: [.command, .shift])
        waitForFile(fixture.runtime.appendingPathComponent(first + ".native-result"))
        app.typeText("printf '%s\\n' '")
        app.typeKey("j", modifierFlags: [.command, .shift])
        app.typeText("'\n")
        gusttyWaitForText("NATIVE UTILITY RETURNED 0", in: window.textViews.firstMatch)
        gusttyWaitForText("ACTION_FALLTHROUGH", in: window.textViews.firstMatch)
        XCTAssertEqual(try tasks(second).count, 3)
        gusttyCapture(window, "extension-actions-04-terminal-fallback")

        _ = try cli(["panes", "focus", second])
        let secondPID = try fixture.pid(second)
        let remainingDraft = drafts.firstMatch
        remainingDraft.click()
        app.typeText("Save before returning")
        app.typeKey("r", modifierFlags: [.command, .shift])
        waitForFile(fixture.runtime.appendingPathComponent(second + ".native-result"))
        XCTAssertFalse(drafts.firstMatch.exists)
        XCTAssertEqual(try fixture.pid(second), secondPID)
        app.typeText("utility_fixture session-tasks\n")
        let reopenedDraft = window.textFields["gustty-extension-tasks-draft"]
        XCTAssertTrue(reopenedDraft.waitForExistence(timeout: 10))
        reopenedDraft.click()
        app.typeKey(.return, modifierFlags: [.command, .shift])
        waitForFile(fixture.runtime.appendingPathComponent(second + ".result"))
        XCTAssertFalse(reopenedDraft.exists)
        XCTAssertEqual(try fixture.pid(second), secondPID)
        gusttyCapture(window, "extension-actions-05-return-callback-and-universal-shortcut")
    }

    @MainActor
    func testCompiledNativeExtensionInstallationRequiresApproval() throws {
        let fixture = try foregroundFixture()
        let app = fixture.app, window = app.windows.firstMatch
        func names() throws -> [String] {
            let response = try gusttyCLI(fixture.binary, fixture.socket, ["utility", "list"])
            return try XCTUnwrap(response["utilities"] as? [[String: Any]]).compactMap { $0["name"] as? String }
        }
        XCTAssertEqual(try names(), [])
        app.typeText("native_utility_fixture\n")
        gusttyWaitForText("Install session-tasks", in: window.textViews.firstMatch)
        try installExtension(fixture, approve: false)
        XCTAssertEqual(try names(), [])
        gusttyCapture(window, "extension-install-01-cancelled-without-approval")
        try installExtension(fixture)
        XCTAssertEqual(try names(), ["session-tasks"])
        app.typeText("native_utility_fixture\n")
        let draft = window.textFields["gustty-extension-tasks-draft"]
        XCTAssertTrue(draft.waitForExistence(timeout: 10))
        draft.click()
        app.typeText("Installed copy works\n")
        XCTAssertTrue(window.buttons.matching(NSPredicate(format: "label == %@", "Installed copy works")).firstMatch.exists)
        gusttyCapture(window, "extension-install-02-copied-bundle-launches-by-name")
    }

    @MainActor
    func testCompiledNativeExtensionRestoresIndependentDraftsOverNewShells() throws {
        let fixture = try foregroundFixture(restoreState: true)
        let app = fixture.app
        var window = app.windows.firstMatch
        func cli(_ args: [String]) throws -> [String: Any] { try gusttyCLI(fixture.binary, fixture.socket, args) }
        func checkContext(_ pane: String, directory: String) throws {
            let result = try cli(["utility", "invoke", pane, #"{"action":"get-context"}"#])
            XCTAssertEqual(result["paneID"] as? String, pane)
            XCTAssertEqual(result["initialWorkingDirectory"] as? String, directory)
        }
        func drafts() -> [XCUIElement] {
            window.textFields.matching(identifier: "gustty-extension-tasks-draft")
                .allElementsBoundByIndex.sorted { $0.frame.minX < $1.frame.minX }
        }
        func quit() {
            let dirty = !drafts().isEmpty
            app.typeKey("q", modifierFlags: .command)
            if dirty {
                let terminate = app.buttons["Terminate"].firstMatch
                XCTAssertTrue(terminate.waitForExistence(timeout: 5))
                app.buttons["Cancel"].firstMatch.click()
                XCTAssertEqual(app.state, .runningForeground)
                app.typeKey("q", modifierFlags: .command)
                XCTAssertTrue(terminate.waitForExistence(timeout: 5))
                terminate.click()
            }
            XCTAssertTrue(app.wait(for: .notRunning, timeout: 15))
        }
        try installExtension(fixture)
        let first = try XCTUnwrap(terminalList(fixture).first?["id"] as? String)
        let firstDirectory = try XCTUnwrap(terminalList(fixture).first?["workingDirectory"] as? String)
        let originalPID = try fixture.pid(first)
        app.typeText("native_utility_fixture\n")
        let draft = window.textFields["gustty-extension-tasks-draft"]
        XCTAssertTrue(draft.waitForExistence(timeout: 10))
        try checkContext(first, directory: firstDirectory)
        draft.click()
        app.typeText("First pending draft")
        _ = try cli(["utility", "invoke", first, #"{"action":"add","title":"Session-only task"}"#])
        app.typeKey("d", modifierFlags: .command)
        waitUntil { (try? self.terminalList(fixture).count) == 2 }
        let second = try XCTUnwrap(terminalList(fixture).first { $0["id"] as? String != first }?["id"] as? String)
        gusttyWaitForText("SHELL READY", in: try XCTUnwrap(window.textViews.allElementsBoundByIndex.last))
        let secondDirectory = fixture.runtime.appendingPathComponent("second repo")
        try FileManager.default.createDirectory(at: secondDirectory, withIntermediateDirectories: true)
        app.typeText("cd \"$GUSTTY_UTILITY_FIXTURE/second repo\"; printf '\\033]7;file://localhost%s\\007' \"$PWD\"\n")
        waitUntil {
            (try? self.terminalList(fixture).first { $0["id"] as? String == second }?["workingDirectory"] as? String)
                == secondDirectory.path
        }
        app.typeText("native_utility_fixture\n")
        waitUntil { drafts().count == 2 }
        try checkContext(second, directory: secondDirectory.path)
        try checkContext(first, directory: firstDirectory)
        drafts()[1].click()
        app.typeText("Second pending draft")
        gusttyCapture(window, "extension-restoration-01-independent-drafts")
        // On relaunch, withhold OSC 7 entirely: restored views must get their
        // saved launch directory without racing the new shell's first report.
        try Data().write(to: fixture.runtime.appendingPathComponent("skip-pwd"))
        quit()

        app.launch()
        window = app.windows.firstMatch
        XCTAssertTrue(window.waitForExistence(timeout: 15))
        waitUntil { drafts().count == 2 }
        XCTAssertEqual(drafts().map { $0.value as? String }, ["First pending draft", "Second pending draft"])
        XCTAssertEqual(Set(try terminalList(fixture).compactMap { $0["id"] as? String }), Set([first, second]))
        waitUntil { (try? fixture.pid(first)) != originalPID }
        XCTAssertNotEqual(try fixture.pid(first), originalPID, "Restoration starts a new shell, not a surviving CLI waiter")
        try checkContext(first, directory: firstDirectory)
        try checkContext(second, directory: secondDirectory.path)
        let response = try cli(["utility", "invoke", first, #"{"action":"list"}"#])
        XCTAssertEqual((response["tasks"] as? [Any])?.count, 0, "Per-pane drafts must not resurrect session-only shared data")
        gusttyCapture(window, "extension-restoration-02-restored")
        drafts()[1].click()
        app.typeText(" edited")
        let shellPID = try fixture.pid(first)
        let back = window.buttons.matching(identifier: "gustty-utility-back").allElementsBoundByIndex
            .sorted { $0.frame.minX < $1.frame.minX }
        back[0].click()
        let discard = app.buttons["Discard Changes"].firstMatch
        XCTAssertTrue(discard.waitForExistence(timeout: 5))
        discard.click()
        waitUntil { drafts().count == 1 }
        app.typeText("printf 'RESTORED SHELL USABLE\\n'\n")
        gusttyWaitForText("RESTORED SHELL USABLE", in: window.textViews.firstMatch)
        XCTAssertEqual(try fixture.pid(first), shellPID, "Back to Terminal keeps the restored shell")
        quit()

        app.launch()
        window = app.windows.firstMatch
        XCTAssertTrue(window.waitForExistence(timeout: 15))
        waitUntil { drafts().count == 1 }
        XCTAssertEqual(drafts()[0].value as? String, "Second pending draft edited")
        try checkContext(second, directory: secondDirectory.path)
        let panes = try XCTUnwrap(cli(["panes", "list"])["panes"] as? [[String: Any]])
        XCTAssertEqual(panes.first { $0["id"] as? String == first }?["kind"] as? String, "terminal")
        gusttyCapture(window, "extension-restoration-03-edited-and-dismissed")
        quit()

        // Delete only this fixture's installed copy. A stale archive must leave
        // both shells usable, without an install/approval dialog.
        try FileManager.default.removeItem(at: fixture.runtime.appendingPathComponent("managed-extensions/Extensions/session-tasks.gustty"))
        app.launch()
        window = app.windows.firstMatch
        XCTAssertTrue(window.waitForExistence(timeout: 15))
        gusttyWaitForText("SHELL READY", in: window.textViews.firstMatch)
        let remaining = try XCTUnwrap(cli(["panes", "list"])["panes"] as? [[String: Any]])
        XCTAssertEqual(remaining.count, 2)
        XCTAssertTrue(remaining.allSatisfy { $0["kind"] as? String == "terminal" })
        XCTAssertTrue(drafts().isEmpty)
        gusttyCapture(window, "extension-restoration-04-missing-extension-keeps-shells")
        quit()
    }

    @MainActor
    private func installExtension(_ fixture: GusttyUITestFixture, approve: Bool = true) throws {
        let app = fixture.app
        app.menuBars.menuBarItems.containing(.menuItem, identifier: "gustty-install-extension").firstMatch.click()
        app.menuBars.menuItems["gustty-install-extension"].click()
        let choose = app.buttons["Choose"].firstMatch
        XCTAssertTrue(choose.waitForExistence(timeout: 10))
        app.typeKey("g", modifierFlags: [.command, .shift])
        let pathField = app.textFields["PathTextField"]
        XCTAssertTrue(pathField.waitForExistence(timeout: 5))
        app.typeKey("a", modifierFlags: [.command])
        // The sandboxed XCTest runner quarantines executables it copies. Use
        // the independently built fixture directly, as for provider fixtures.
        let source = fixture.appURL.deletingLastPathComponent().appendingPathComponent("GusttyFixtures/session-tasks.gustty")
        pathField.typeText(source.path)
        app.typeKey(.return, modifierFlags: [])
        choose.click()
        let confirmation = app.buttons["Install Extension"].firstMatch
        XCTAssertTrue(confirmation.waitForExistence(timeout: 10))
        gusttyCapture(app.windows.firstMatch, approve ? "extension-install-approval" : "extension-install-cancel-review")
        if approve {
            confirmation.click()
            let done = app.buttons["OK"].firstMatch
            XCTAssertTrue(done.waitForExistence(timeout: 10))
            done.click()
        } else {
            app.buttons["Cancel"].firstMatch.click()
        }
    }

    @MainActor
    private func foregroundFixture(restoreState: Bool = false, extraConfiguration: String = "") throws -> GusttyUITestFixture {
        let fixture = try gusttyFixture("foreground-utilities", restoreState: restoreState)
        let runtime = fixture.runtime
        try #"""
        PROMPT='fixture> '
        printf '%s' "$$" > "$GUSTTY_UTILITY_FIXTURE/$GUSTTY_TERMINAL_ID.pid"
        if [[ ! -f "$GUSTTY_UTILITY_FIXTURE/skip-pwd" ]]; then
            printf '\033]7;file://localhost%s\007' "$PWD"
        fi
        printf 'SHELL READY ID=%s PID=%s\n' "$GUSTTY_TERMINAL_ID" "$$"
        utility_fixture() {
            "$GUSTTY_CLI" +gustty utility "$1"
            local utility_result=$?
            printf '%s:%s:%s' "$1" "$utility_result" "$$" > "$GUSTTY_UTILITY_FIXTURE/$GUSTTY_TERMINAL_ID.result"
            printf 'UTILITY RETURNED %s %s\n' "$1" "$utility_result"
        }
        native_utility_fixture() {
            "$GUSTTY_CLI" +gustty utility session-tasks
            local utility_result=$?
            printf '%s' "$utility_result" > "$GUSTTY_UTILITY_FIXTURE/$GUSTTY_TERMINAL_ID.native-result"
            printf 'NATIVE UTILITY RETURNED %s\n' "$utility_result"
        }
        """#.write(to: runtime.appendingPathComponent(".zshrc"), atomically: true, encoding: .utf8)
        try updateConfig("""
        command = /bin/zsh -d -i
        working-directory = \(runtime.path)
        title = Foreground utility fixture
        macos-titlebar-style = tabs
        window-save-state = \(restoreState ? "always" : "never")
        confirm-close-surface = false
        quit-after-last-window-closed = false
        shell-integration = none
        cursor-style-blink = false
        window-width = 110
        window-height = 30
        \(extraConfiguration)
        """)
        fixture.app.launchEnvironment["ZDOTDIR"] = runtime.path
        fixture.app.launchEnvironment["GUSTTY_UTILITY_FIXTURE"] = runtime.path
        fixture.app.launchEnvironment["GUSTTY_TEST_NOTIFICATION_LOG"] = runtime.appendingPathComponent("notifications.json").path
        fixture.app.launch()
        XCTAssertTrue(fixture.app.windows.firstMatch.waitForExistence(timeout: 15))
        gusttyWaitForText("SHELL READY", in: fixture.app.windows.firstMatch.textViews.firstMatch)
        return fixture
    }

    @MainActor private func terminalList(_ fixture: GusttyUITestFixture) throws -> [[String: Any]] {
        let response = try gusttyCLI(fixture.binary, fixture.socket, ["terminals", "list"])
        return try XCTUnwrap(response["terminals"] as? [[String: Any]])
    }

    @MainActor private func waitUntil(_ condition: @escaping () -> Bool) {
        wait(for: [XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in condition() }, object: nil)], timeout: 10)
    }

    @MainActor private func waitForFile(_ file: URL) {
        waitUntil { FileManager.default.fileExists(atPath: file.path) }
    }
}
