import XCTest

final class GusttyNotificationsUITests: GhosttyCustomConfigCase {
    @MainActor
    func testAttentionRoutesOnceAcrossTabsWindowsAndInactiveApp() throws {
        let context = try gusttyFixture("notifications")
        let app = context.app, log = context.runtime.appendingPathComponent("notifications.json")
        let script = context.runtime.appendingPathComponent("echo.sh")
        try "printf 'READY\\n'; while IFS= read -r line; do printf 'ECHO: %s\\n' \"$line\"; done\n"
            .write(to: script, atomically: true, encoding: .utf8)
        let quoted = "'" + script.path.replacingOccurrences(of: "'", with: "'\\''") + "'"
        let configuration = """
        command = /bin/sh \(quoted)
        working-directory = \(context.runtime.path)
        title = Notification fixture
        macos-titlebar-style = tabs
        window-save-state = never
        quit-after-last-window-closed = false
        confirm-close-surface = false
        shell-integration = none
        cursor-style-blink = false
        window-width = 100
        window-height = 28
        gustty-agent-notify-needs-input = temporary
        gustty-agent-notify-done = off
        gustty-agent-sound-needs-input = off
        gustty-agent-sound-done = off
        """
        try updateConfig(configuration)
        app.launchEnvironment["GUSTTY_TEST_NOTIFICATION_LOG"] = log.path
        app.launch()
        let source = app.windows.firstMatch
        XCTAssertTrue(source.waitForExistence(timeout: 15))
        gusttyWaitForText("READY", in: source.textViews.firstMatch)
        func cli(_ args: [String]) throws -> [String: Any] { try gusttyCLI(context.binary, context.socket, args) }
        func terminals() throws -> [[String: Any]] { try XCTUnwrap(cli(["terminals", "list"])["terminals"] as? [[String: Any]]) }
        func focused() throws -> String { try XCTUnwrap(terminals().first { $0["isFocused"] as? Bool == true }?["id"] as? String) }
        func report(_ id: String, _ status: String) throws { _ = try cli(["agents", "report", id, status]) }
        let original = try focused()
        let agent = try XCTUnwrap(cli(["agents", "add-fixture", original, "Codex"])["agent"] as? [String: Any])
        let alpha = try XCTUnwrap(agent["id"] as? String)
        app.typeKey("t", modifierFlags: .command)
        gusttyWaitForText("READY", in: source.textViews.firstMatch)
        let writing = try focused()
        app.typeText("preserve-")
        try report(alpha, "blocked")
        let initialToast = source.buttons["gustty-toast-\(alpha)"]
        XCTAssertTrue(initialToast.waitForExistence(timeout: 5))
        XCTAssertLessThan(initialToast.frame.maxY, source.frame.midY, "Agent toasts default to the top right")
        XCTAssertGreaterThan(initialToast.frame.midX, source.frame.midX)
        XCTAssertTrue(events(log).isEmpty, "The active native window uses only an in-app toast")
        app.typeText("input\n")
        gusttyWaitForText("ECHO: preserve-input", in: source.textViews.firstMatch)
        gusttyCapture(source, "notifications-01-active-window-toast")
        try report(alpha, "working")

        let background = try cli(["windows", "create", "--no-focus"])
        let backgroundTab = try XCTUnwrap(background["tabID"] as? String)
        let window = try XCTUnwrap((background["window"] as? [String: Any])?["id"] as? String)
        let target = try XCTUnwrap(terminals().first { $0["tabID"] as? String == backgroundTab }?["id"] as? String)
        let second = try XCTUnwrap(cli(["agents", "add-fixture", target, "Claude Code"])["agent"] as? [String: Any])
        let beta = try XCTUnwrap(second["id"] as? String)
        try report(beta, "blocked")
        waitForDeliveries(1, log)
        let first = try XCTUnwrap(events(log).first { $0["action"] == "deliver" }?["id"])
        XCTAssertEqual(try focused(), writing)
        XCTAssertFalse(source.buttons["gustty-toast-\(beta)"].exists)
        gusttyCapture(source, "notifications-02-other-window-preserves-focus")

        let otherTab = try XCTUnwrap(cli(["tabs", "create", window, "--no-focus"])["tabID"] as? String)
        _ = try cli(["tabs", "focus", otherTab])
        let destination = app.windows.firstMatch
        gusttyWaitForText("READY", in: destination.textViews.firstMatch)
        try report(beta, "blocked")
        XCTAssertFalse(destination.buttons["gustty-toast-\(beta)"].exists, "Returning must not replay the native alert as a toast")
        XCTAssertEqual(events(log).filter { $0["action"] == "deliver" }.count, 1)
        _ = try cli(["agents", "focus", beta])
        waitForRemoval(first, log)
        XCTAssertEqual(try focused(), target)
        gusttyCapture(destination, "notifications-03-visit-clears-native-alert")

        app.typeKey("h", modifierFlags: .command)
        let hidden = NSPredicate { _, _ in app.state == .runningBackground }
        wait(for: [XCTNSPredicateExpectation(predicate: hidden, object: nil)], timeout: 5)
        try report(alpha, "blocked")
        waitForDeliveries(2, log)
        XCTAssertEqual(app.state, .runningBackground, "Delivery must not activate Gustty")
        try report(alpha, "working")
        let last = try XCTUnwrap(events(log).last { $0["action"] == "deliver" }?["id"])
        waitForRemoval(last, log)
        try report(alpha, "done")
        XCTAssertEqual(events(log).filter { $0["action"] == "deliver" }.count, 2, "Completion stays quiet")
        app.activate()
        XCTAssertFalse(app.windows.firstMatch.buttons["gustty-toast-\(alpha)"].exists)
        gusttyCapture(app.windows.firstMatch, "notifications-04-return-without-replay")

        // Global reload applies both event policies without restarting sessions
        // or replaying old attention. Done uses the existing toast/click path.
        _ = try cli(["terminals", "focus", writing])
        var reloadCount = 0
        func reload(_ policies: String) throws {
            reloadCount += 1
            let title = "Notification policies \(reloadCount)"
            try updateConfig(configuration + "\n" + policies + "\ntitle = \(title)\n")
            app.typeKey(",", modifierFlags: [.command, .shift])
            let applied = NSPredicate { _, _ in
                (try? terminals().first { $0["id"] as? String == writing }?["title"] as? String) == title
            }
            wait(for: [XCTNSPredicateExpectation(predicate: applied, object: nil)], timeout: 5)
        }
        try reload("gustty-agent-notify-needs-input = persistent\ngustty-agent-notify-done = temporary")
        let active = app.windows.firstMatch
        try report(alpha, "working")
        try report(alpha, "blocked")
        let toast = active.buttons["gustty-toast-\(alpha)"]
        XCTAssertTrue(toast.waitForExistence(timeout: 5))
        let originalLabel = toast.label
        try reload("""
        gustty-agent-notify-needs-input = persistent
        gustty-agent-notify-done = temporary
        gustty-notification-position = bottom-right
        """)
        let atBottom = NSPredicate { _, _ in toast.exists && toast.frame.minY > active.frame.midY }
        wait(for: [XCTNSPredicateExpectation(predicate: atBottom, object: nil)], timeout: 5)
        XCTAssertGreaterThan(toast.frame.midX, active.frame.midX)
        gusttyCapture(active, "notifications-position-bottom-right")
        app.typeText("position-")
        try reload("""
        gustty-agent-notify-needs-input = persistent
        gustty-agent-notify-done = temporary
        gustty-notification-position = top-right
        """)
        let atTop = NSPredicate { _, _ in toast.exists && toast.frame.maxY < active.frame.midY }
        wait(for: [XCTNSPredicateExpectation(predicate: atTop, object: nil)], timeout: 5)
        XCTAssertEqual(toast.label, originalLabel, "Position changes keep the existing notification")
        XCTAssertEqual(events(log).filter { $0["action"] == "deliver" }.count, 2, "Moving a toast must not replay notifications")
        app.typeText("reload\n")
        gusttyWaitForText("ECHO: position-reload", in: active.textViews.firstMatch)
        gusttyCapture(active, "notifications-position-top-right-after-reload")
        try report(alpha, "done")
        let finished = NSPredicate { _, _ in toast.exists && toast.label.contains("finished") }
        wait(for: [XCTNSPredicateExpectation(predicate: finished, object: nil)], timeout: 5)
        gusttyCapture(active, "notifications-05-opt-in-completion-toast")
        try report(beta, "working")
        try report(beta, "done")
        waitForDeliveries(3, log)
        let completion = try XCTUnwrap(events(log).last { $0["action"] == "deliver" })
        XCTAssertEqual(completion["body"], "Done")
        try reload("gustty-agent-notify-needs-input = off\ngustty-agent-notify-done = off")
        let cleared = NSPredicate { _, _ in !toast.exists }
        wait(for: [XCTNSPredicateExpectation(predicate: cleared, object: nil)], timeout: 5)
        waitForRemoval(try XCTUnwrap(completion["id"]), log)
        try report(alpha, "working")
        try report(alpha, "blocked")
        try report(beta, "working")
        try report(beta, "blocked")
        XCTAssertFalse(toast.exists)
        XCTAssertEqual(events(log).filter { $0["action"] == "deliver" }.count, 3)
        XCTAssertEqual(try focused(), writing)
        gusttyCapture(active, "notifications-06-disabled-events-preserve-focus")

        // The isolated client records requested audio without playing through
        // the person's speakers or asking for notification/sound permission.
        try reload("""
        gustty-agent-notify-needs-input = persistent
        gustty-agent-notify-done = temporary
        gustty-agent-sound-needs-input = default
        gustty-agent-sound-done = off
        """)
        try report(alpha, "working")
        try report(alpha, "blocked")
        waitForDeliveries(4, log)
        let cue = try XCTUnwrap(events(log).last { $0["action"] == "deliver" })
        XCTAssertEqual(cue["kind"], "sound-only")
        XCTAssertEqual(cue["sound"], "default")
        XCTAssertEqual(cue["body"], "")
        XCTAssertTrue(toast.waitForExistence(timeout: 5))
        try report(alpha, "blocked")
        XCTAssertEqual(events(log).filter { $0["action"] == "deliver" }.count, 4)
        XCTAssertEqual(try focused(), writing)
        gusttyCapture(active, "notifications-07-toast-with-system-sound-request")
        try report(alpha, "done")
        waitForRemoval(try XCTUnwrap(cue["id"]), log)
        XCTAssertEqual(events(log).filter { $0["action"] == "deliver" }.count, 4, "Done remains silent independently")
        try report(beta, "working")
        try report(beta, "blocked")
        waitForDeliveries(5, log)
        let audible = try XCTUnwrap(events(log).last { $0["action"] == "deliver" })
        XCTAssertEqual(audible["kind"], "notification")
        XCTAssertEqual(audible["sound"], "default")
        XCTAssertEqual(audible["body"], "Needs input")
        try reload("""
        gustty-agent-notify-needs-input = off
        gustty-agent-notify-done = persistent
        gustty-agent-sound-needs-input = default
        gustty-agent-sound-done = tink
        """)
        waitForRemoval(try XCTUnwrap(audible["id"]), log)
        XCTAssertEqual(events(log).filter { $0["action"] == "deliver" }.count, 5, "Reload must not add sound to an old Done event")
        try report(beta, "working")
        try report(beta, "done")
        waitForDeliveries(6, log)
        let done = try XCTUnwrap(events(log).last { $0["action"] == "deliver" })
        XCTAssertEqual(done["body"], "Done")
        XCTAssertEqual(done["sound"], "tink")
        try report(alpha, "working")
        try report(alpha, "done")
        waitForDeliveries(7, log)
        let finalCue = try XCTUnwrap(events(log).last { $0["action"] == "deliver" })
        XCTAssertEqual(finalCue["kind"], "sound-only")
        XCTAssertEqual(finalCue["sound"], "tink")
        wait(for: [XCTNSPredicateExpectation(predicate: finished, object: nil)], timeout: 5)
        XCTAssertEqual(try focused(), writing)
        gusttyCapture(active, "notifications-08-done-sound-keeps-in-app-presentation")
        try report(alpha, "working")
        try report(beta, "working")
        waitForRemoval(try XCTUnwrap(finalCue["id"]), log)
        waitForRemoval(try XCTUnwrap(done["id"]), log)
        let attachment = XCTAttachment(contentsOfFile: log)
        attachment.name = "native-notification-delivery-record"
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    private func events(_ url: URL) -> [[String: String]] {
        guard let data = try? Data(contentsOf: url) else { return [] }
        return (try? JSONDecoder().decode([[String: String]].self, from: data)) ?? []
    }

    @MainActor private func waitForDeliveries(_ count: Int, _ log: URL) {
        let predicate = NSPredicate { _, _ in self.events(log).filter { $0["action"] == "deliver" }.count == count }
        wait(for: [XCTNSPredicateExpectation(predicate: predicate, object: nil)], timeout: 5)
    }

    @MainActor private func waitForRemoval(_ id: String, _ log: URL) {
        let predicate = NSPredicate { _, _ in self.events(log).contains { $0["action"] == "remove" && $0["id"] == id } }
        wait(for: [XCTNSPredicateExpectation(predicate: predicate, object: nil)], timeout: 5)
    }
}
