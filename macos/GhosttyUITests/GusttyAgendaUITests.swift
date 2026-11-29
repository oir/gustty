import XCTest

final class GusttyAgendaUITests: GhosttyCustomConfigCase {
    @MainActor
    func testSampleAgendaSharesEventsAndKeepsPaneSelectionIndependent() throws {
        let context = try gusttyFixture("agenda")
        let binary = context.binary, socket = context.socket, runtime = context.runtime
        let shell = runtime.appendingPathComponent("terminal.sh"), starts = runtime.appendingPathComponent("shell-starts")
        try #"""
        printf '%s\n' "$GUSTTY_TERMINAL_ID" >> "$1"
        printf '\033[2J\033[HREADY id=%s\n' "$GUSTTY_TERMINAL_ID"
        while IFS= read -r line; do printf 'ECHO: %s\n' "$line"; done
        """#.write(to: shell, atomically: true, encoding: .utf8)
        func quote(_ url: URL) -> String { "'" + url.path.replacingOccurrences(of: "'", with: "'\\''") + "'" }
        try updateConfig("""
        command = /bin/sh \(quote(shell)) \(quote(starts))
        working-directory = \(runtime.path)
        macos-titlebar-style = tabs
        window-save-state = never
        confirm-close-surface = false
        shell-integration = none
        cursor-style-blink = false
        window-width = 110
        window-height = 28
        """)
        let app = context.app
        app.launch()
        var window = app.windows.firstMatch
        XCTAssertTrue(window.waitForExistence(timeout: 15))
        waitForText("READY id=", in: window.textViews.firstMatch)
        let terminals = try XCTUnwrap(gusttyCLI(binary, socket, ["terminals", "list"])["terminals"] as? [[String: Any]])
        let terminal = try XCTUnwrap(terminals.first?["id"] as? String)
        app.typeText("preserve-")
        window.buttons["gustty-new-agenda"].click()
        window = app.windows.firstMatch
        XCTAssertTrue(window.staticTexts["gustty-agenda-heading"].waitForExistence(timeout: 10))
        let panes = try XCTUnwrap(gusttyCLI(binary, socket, ["panes", "list"])["panes"] as? [[String: Any]])
        let first = try XCTUnwrap(panes.first { $0["kind"] as? String == "agenda" }?["id"] as? String)
        let shared = try agenda(binary, socket, ["list"])
        let today = try XCTUnwrap(shared["today"] as? String)
        let events = try XCTUnwrap(shared["events"] as? [[String: Any]])
        let firstEvent = try XCTUnwrap(events.first?["id"] as? String), lastEvent = try XCTUnwrap(events.last?["id"] as? String)
        XCTAssertEqual(shared["sampleData"] as? Bool, true)
        XCTAssertEqual(events.count, 6)
        let tomorrow = try nextDay(today, offset: 1), emptyDay = try nextDay(today, offset: 3)

        // Queries and hidden-pane date changes preserve the partly typed shell line.
        _ = try gusttyCLI(binary, socket, ["panes", "focus", terminal])
        _ = try agenda(binary, socket, ["list", tomorrow])
        _ = try agenda(binary, socket, ["inspect", first])
        _ = try agenda(binary, socket, ["date", first, tomorrow])
        try assertFocus(terminal, binary, socket)
        app.typeText("focus\n")
        waitForText("ECHO: preserve-focus", in: window.textViews.firstMatch)
        _ = try gusttyCLI(binary, socket, ["panes", "focus", first])
        window = app.windows.firstMatch
        waitForDay(tomorrow, in: window)
        XCTAssertTrue(window.staticTexts["gustty-agenda-sample"].exists)
        capture(window, named: "agenda-01-shared-sample-day")

        // Mouse navigation, scrolling, and selection use the same per-pane model.
        window.buttons["gustty-agenda-previous"].click()
        waitForDay(today, in: window)
        let lastRow = window.buttons["gustty-agenda-event-\(lastEvent)"]
        window.scrollViews["gustty-agenda-events"].scroll(byDeltaX: 0, deltaY: -600)
        XCTAssertTrue(lastRow.wait(for: \.isHittable, toEqual: true, timeout: 5))
        lastRow.click()
        waitForEventDetails(in: window)
        XCTAssertEqual(try agenda(binary, socket, ["inspect", first])["selectedEventID"] as? String, lastEvent)
        capture(window, named: "agenda-02-scroll-and-event-details")

        let split = try gusttyCLI(binary, socket, ["panes", "split-agenda", terminal, "right"])
        let second = try XCTUnwrap((split["pane"] as? [String: Any])?["id"] as? String)
        XCTAssertNotEqual(first, second)
        window = app.windows.firstMatch
        waitForDay(today, in: window)
        let secondState = try agenda(binary, socket, ["inspect", second])
        XCTAssertNil(secondState["selectedEventID"])
        XCTAssertEqual((secondState["events"] as? [[String: Any]])?.compactMap { $0["id"] as? String },
                       events.compactMap { $0["id"] as? String })
        _ = try agenda(binary, socket, ["date", first, emptyDay])
        try assertFocus(second, binary, socket)
        _ = try gusttyCLI(binary, socket, ["panes", "focus", terminal])
        app.typeText("safe-")
        let before = try agenda(binary, socket, ["inspect", second])
        for args in [["date", second, "2026-02-30"], ["open", second, UUID().uuidString],
                     ["open", terminal, firstEvent], ["open", UUID().uuidString, firstEvent]] {
            _ = try gusttyCLI(binary, socket, ["agenda"] + args, expectedExit: 1)
        }
        try assertFocus(terminal, binary, socket)
        XCTAssertEqual(try agenda(binary, socket, ["inspect", second])["date"] as? String, before["date"] as? String)
        app.typeText("after-invalid\n")
        waitForText("ECHO: safe-after-invalid", in: window.textViews.firstMatch)
        let opened = try agenda(binary, socket, ["open", second, lastEvent])
        XCTAssertEqual(opened["selectedEventID"] as? String, lastEvent)
        try assertFocus(second, binary, socket)
        waitForEventDetails(in: window)
        XCTAssertEqual(try agenda(binary, socket, ["inspect", first])["date"] as? String, emptyDay)
        capture(window, named: "agenda-03-independent-pane-beside-terminal")

        // Explicit open can reveal another tab and navigate to the event's date.
        _ = try agenda(binary, socket, ["open", first, firstEvent])
        window = app.windows.firstMatch
        waitForDay(today, in: window)
        try assertFocus(first, binary, socket)
        XCTAssertEqual(try agenda(binary, socket, ["inspect", second])["selectedEventID"] as? String, lastEvent)
        _ = try agenda(binary, socket, ["date", first, emptyDay])
        XCTAssertTrue(window.staticTexts["gustty-agenda-empty"].waitForExistence(timeout: 5))
        XCTAssertNil(try agenda(binary, socket, ["inspect", first])["selectedEventID"])
        capture(window, named: "agenda-04-empty-day")
        window.buttons["gustty-agenda-today"].click()
        waitForDay(today, in: window)
        app.typeKey("w", modifierFlags: .command)
        try waitForRemoval(first, binary, socket)
        _ = try gusttyCLI(binary, socket, ["agenda", "inspect", first], expectedExit: 1)
        _ = try agenda(binary, socket, ["open", second, firstEvent])
        let remaining = try agenda(binary, socket, ["list"])
        XCTAssertEqual((remaining["events"] as? [[String: Any]])?.count, 6)
        XCTAssertEqual(try String(contentsOf: starts, encoding: .utf8).split(separator: "\n").map(String.init), [terminal])
        _ = try gusttyCLI(binary, socket, ["panes", "close", second])
        _ = try gusttyCLI(binary, socket, ["panes", "focus", terminal])
        window = app.windows.firstMatch
        app.typeText("still-alive\n")
        waitForText("ECHO: still-alive", in: window.textViews.firstMatch)
    }

    private func agenda(_ binary: URL, _ socket: String, _ args: [String]) throws -> [String: Any] {
        try XCTUnwrap(gusttyCLI(binary, socket, ["agenda"] + args)["agenda"] as? [String: Any])
    }

    private func nextDay(_ day: String, offset: Int) throws -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyy-MM-dd"
        let date = try XCTUnwrap(formatter.date(from: day))
        return formatter.string(from: date.addingTimeInterval(Double(offset) * 86_400))
    }

    private func assertFocus(_ id: String, _ binary: URL, _ socket: String) throws {
        let response = try gusttyCLI(binary, socket, ["panes", "inspect", id])
        XCTAssertEqual((response["pane"] as? [String: Any])?["isFocused"] as? Bool, true)
    }

    private func waitForRemoval(_ id: String, _ binary: URL, _ socket: String) throws {
        for _ in 0..<50 {
            let panes = try XCTUnwrap(gusttyCLI(binary, socket, ["panes", "list"])["panes"] as? [[String: Any]])
            if !panes.contains(where: { $0["id"] as? String == id }) { return }
            Thread.sleep(forTimeInterval: 0.1)
        }
        XCTFail("Closed agenda is still registered: \(id)")
    }

    @MainActor private func waitForDay(_ day: String, in window: XCUIElement) {
        let heading = window.staticTexts["gustty-agenda-heading"]
        XCTAssertTrue(heading.waitForExistence(timeout: 10))
        let expected = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", day), object: heading)
        wait(for: [expected], timeout: 5)
    }

    @MainActor private func waitForEventDetails(in window: XCUIElement) {
        let detail = window.staticTexts["gustty-agenda-detail"]
        let events = window.scrollViews["gustty-agenda-events"]
        let expected = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            detail.exists && events.exists && detail.isHittable
                && events.frame.insetBy(dx: -1, dy: -1).contains(detail.frame)
                && window.frame.insetBy(dx: -1, dy: -1).contains(detail.frame)
        }, object: nil)
        let result = XCTWaiter.wait(for: [expected], timeout: 5)
        if result != .completed { capture(window, named: "agenda-event-details-layout-failure") }
        XCTAssertEqual(result, .completed, "Selected event notes must be fully visible in the scroll viewport")
    }

    @MainActor private func waitForText(_ text: String, in element: XCUIElement) {
        let expected = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value CONTAINS %@", text), object: element)
        wait(for: [expected], timeout: 10)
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
