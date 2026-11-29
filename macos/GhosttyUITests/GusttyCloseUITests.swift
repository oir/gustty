import XCTest

final class GusttyCloseUITests: GhosttyCustomConfigCase {
    @MainActor
    func testImmediateClosureAndNativeConfirmationCancellation() throws {
        try checkImmediateClosure()
        let fixture = try gusttyLayoutFixture(confirmClose: true)
        let app = fixture.app
        func cli(_ args: [String], exit: Int32 = 0) throws -> [String: Any] {
            try gusttyCLI(fixture.binary, fixture.socket, args, expectedExit: exit)
        }
        func list(_ group: String) throws -> [[String: Any]] { try XCTUnwrap(cli([group, "list"])[group] as? [[String: Any]]) }
        func pending(_ group: String, _ id: String) throws {
            XCTAssertEqual(try cli([group, "close", id])["closeStatus"] as? String, "confirmation_pending")
            XCTAssertTrue(app.sheets.firstMatch.waitForExistence(timeout: 5))
        }
        func decide(_ title: String) {
            let sheet = app.sheets.firstMatch
            XCTAssertTrue(sheet.buttons[title].waitForExistence(timeout: 5))
            sheet.buttons[title].click()
            if title == "Cancel" { XCTAssertTrue(sheet.wait(for: \.exists, toEqual: false, timeout: 5)) }
        }
        let a = try XCTUnwrap(list("terminals").first?["id"] as? String)
        let windowID = try XCTUnwrap(list("windows").first?["id"] as? String)
        let b = try XCTUnwrap((cli(["panes", "split-terminal", a, "right"])["pane"] as? [String: Any])?["id"] as? String)
        gusttyWaitForText("READY ID=", in: app.windows.firstMatch.textViews.matching(
            NSPredicate(format: "value CONTAINS %@", "ID=\(b)")).firstMatch)
        let agent = try XCTUnwrap((cli(["agents", "add-fixture", b, "Closing agent"])["agent"] as? [String: Any])?["id"] as? String)
        let pids = try [a, b].map { try fixture.pid($0) }
        try pending("panes", b)
        let duplicate = try cli(["panes", "close", a], exit: 1)
        XCTAssertEqual((duplicate["error"] as? [String: Any])?["code"] as? String, "busy")
        gusttyCapture(app.windows.firstMatch, "close-3-terminal-confirmation")
        decide("Cancel")
        XCTAssertEqual(Set(try list("terminals").compactMap { $0["id"] as? String }), [a, b])
        XCTAssertEqual(try [a, b].map { try fixture.pid($0) }, pids)
        XCTAssertEqual(try list("agents").first?["id"] as? String, agent)
        app.typeText("cancel-kept\n")
        gusttyWaitForText("ECHO: cancel-kept", in: app.windows.firstMatch.textViews.matching(
            NSPredicate(format: "value CONTAINS %@", "ID=\(b)")).firstMatch)
        try pending("panes", b)
        decide("Close")
        try gusttyWaitForClosed("panes", b, fixture)
        try gusttyWaitForClosed("agents", agent, fixture)
        let closed = try cli(["panes", "close", b], exit: 1)
        XCTAssertEqual((closed["error"] as? [String: Any])?["code"] as? String, "pane_not_found")
        gusttyCapture(app.windows.firstMatch, "close-4-confirmed-pane-removes-agent")

        let tab = try XCTUnwrap(cli(["tabs", "create", windowID])["tabID"] as? String)
        gusttyWaitForText("READY ID=", in: app.windows.firstMatch.textViews.firstMatch)
        try pending("tabs", tab)
        decide("Cancel")
        XCTAssertEqual(try list("tabs").count, 2)
        try pending("tabs", tab)
        decide("Close")
        try gusttyWaitForClosed("tabs", tab, fixture)
        XCTAssertEqual(try list("terminals").first?["id"] as? String, a)
        let staleTab = try cli(["tabs", "close", tab], exit: 1)
        XCTAssertEqual((staleTab["error"] as? [String: Any])?["code"] as? String, "tab_not_found")

        let currentWindow = try XCTUnwrap(list("windows").first?["id"] as? String)
        _ = try cli(["tabs", "create", currentWindow])
        gusttyWaitForText("READY ID=", in: app.windows.firstMatch.textViews.firstMatch)
        try pending("windows", currentWindow)
        XCTAssertTrue(app.sheets.firstMatch.buttons["Review Windows..."].exists)
        gusttyCapture(app.windows.firstMatch, "close-5-native-window-review")
        decide("Cancel")
        XCTAssertEqual(try list("tabs").count, 2)
        try pending("windows", currentWindow)
        decide("Review Windows...")
        XCTAssertTrue(app.sheets.firstMatch.staticTexts["Close Window?"].waitForExistence(timeout: 5))
        decide("Close")
        // Native review can close one tab and then cancel at the next.
        XCTAssertTrue(app.sheets.firstMatch.staticTexts["Close Window?"].waitForExistence(timeout: 5))
        decide("Cancel")
        XCTAssertEqual(try list("tabs").count, 1)
        XCTAssertEqual(try list("terminals").count, 1)
        gusttyCapture(app.windows.firstMatch, "close-6-review-cancel-keeps-remaining-tab")
        let remainingWindow = try XCTUnwrap(list("windows").first?["id"] as? String)
        try pending("windows", remainingWindow)
        decide("Close")
        try gusttyWaitForClosed("windows", remainingWindow, fixture)
        XCTAssertEqual(try list("terminals").count, 0)
        let staleWindow = try cli(["windows", "close", remainingWindow], exit: 1)
        XCTAssertEqual((staleWindow["error"] as? [String: Any])?["code"] as? String, "window_not_found")
    }

    @MainActor
    private func checkImmediateClosure() throws {
        let fixture = try gusttyLayoutFixture(confirmClose: false)
        // End this phase before the same test opens its confirmation fixture.
        // The registered teardown remains a fallback if setup fails.
        defer { fixture.cleanup() }
        let app = fixture.app
        func cli(_ args: [String]) throws -> [String: Any] { try gusttyCLI(fixture.binary, fixture.socket, args) }
        let first = try XCTUnwrap((cli(["terminals", "list"])["terminals"] as? [[String: Any]])?.first)
        let a = try XCTUnwrap(first["id"] as? String), windowID = try XCTUnwrap(first["windowID"] as? String)
        let b = try XCTUnwrap((cli(["panes", "split-terminal", a, "right"])["pane"] as? [String: Any])?["id"] as? String)
        let utility = try XCTUnwrap((cli(["panes", "split-tasks", b, "down"])["pane"] as? [String: Any])?["id"] as? String)
        gusttyCapture(app.windows.firstMatch, "close-1-mixed-layout")
        XCTAssertEqual(try cli(["panes", "close", b])["closeStatus"] as? String, "closed")
        try gusttyWaitForClosed("panes", b, fixture)
        XCTAssertEqual(try cli(["panes", "close", utility])["closeStatus"] as? String, "closed")
        try gusttyWaitForClosed("panes", utility, fixture)
        let tab = try XCTUnwrap(cli(["tabs", "create", windowID])["tabID"] as? String)
        XCTAssertEqual(try cli(["tabs", "close", tab])["closeStatus"] as? String, "closed")
        try gusttyWaitForClosed("tabs", tab, fixture)
        let other = try XCTUnwrap((cli(["windows", "create"])["window"] as? [String: Any])?["id"] as? String)
        XCTAssertEqual(try cli(["windows", "close", other])["closeStatus"] as? String, "closed")
        try gusttyWaitForClosed("windows", other, fixture)
        let retained = try XCTUnwrap(cli(["terminals", "list"])["terminals"] as? [[String: Any]])
        XCTAssertEqual(retained.compactMap { $0["id"] as? String }, [a])
        XCTAssertFalse(app.sheets.firstMatch.exists)
        gusttyCapture(app.windows.firstMatch, "close-2-immediate-closures-keep-other-terminal")
    }
}
