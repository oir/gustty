import AppKit
import Vision
import XCTest

/// Check rendered scrollback: Ghostty's AX value describes the live screen,
/// so reading that value alone would not prove the viewport actually scrolled.
final class GhosttyScrollingUITests: GhosttyCustomConfigCase {
    @MainActor
    func testScrollbackGestureAndKeyboardNavigation() throws {
        let environment = ProcessInfo.processInfo.environment
        guard let path = environment["GHOSTTY_TEST_APP_PATH"],
              let bundleID = environment["GHOSTTY_TEST_APP_BUNDLE_ID"],
              bundleID.hasPrefix("local.gustty.baselinetests.") else {
            throw XCTSkip("Requires test/gustty/test-baseline.sh and its isolated app")
        }
        let appURL = URL(fileURLWithPath: path, isDirectory: true)
        XCTAssertEqual(Bundle(url: appURL)?.bundleIdentifier, bundleID)
        let runtime = FileManager.default.temporaryDirectory
            .appendingPathComponent("gustty-scrolling-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: runtime, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: runtime) }
        let fixture = runtime.appendingPathComponent("terminal.sh")
        // Keep markers within one word so Vision cannot split repeated text into columns.
        try #"""
        set -eu
        printf '\033[2J\033[HSCROLLSTART\n'
        row=1
        while [ "$row" -le 200 ]; do
            printf 'SCROLLROW%04d\n' "$row"
            row=$((row + 1))
        done
        printf 'SCROLLEND\n'
        while IFS= read -r line; do
            printf 'ECHO: %s\n' "$line"
        done
        """#.write(to: fixture, atomically: true, encoding: .utf8)
        let quotedFixture = "'" + fixture.path.replacingOccurrences(of: "'", with: "'\\''") + "'"
        try updateConfig("""
        command = /bin/sh \(quotedFixture)
        title = Gustty Scrolling
        window-width = 100
        window-height = 28
        window-save-state = never
        confirm-close-surface = false
        shell-integration = none
        cursor-style-blink = false
        font-family = Menlo
        font-size = 14
        background = 151922
        foreground = d6dce8
        window-theme = dark
        keybind = ctrl+shift+u=scroll_to_top
        keybind = ctrl+shift+j=scroll_to_bottom
        """)
        let app = try ghosttyApplication(defaultsSuite: nil, applicationURL: appURL)
        XCTAssertEqual(app.state, .notRunning)
        defer { app.terminate() }
        app.launch()
        let window = app.windows.firstMatch
        XCTAssertTrue(window.waitForExistence(timeout: 15))
        let terminal = window.textViews.firstMatch
        XCTAssertTrue(terminal.waitForExistence(timeout: 10))
        try captureVisible(window, named: "scroll-01-bottom") { $0.contains("SCROLLEND") }

        terminal.hover()
        terminal.scroll(byDeltaX: 0, deltaY: 400)
        try captureVisible(window, named: "scroll-02-wheel") {
            $0.contains("SCROLLROW") && !$0.contains("SCROLLEND")
        }
        app.typeKey("u", modifierFlags: [.control, .shift])
        try captureVisible(window, named: "scroll-03-top") { $0.contains("SCROLLSTART") }
        app.typeKey("j", modifierFlags: [.control, .shift])
        try captureVisible(window, named: "scroll-04-bottom-again") { $0.contains("SCROLLEND") }
        app.typeText("input-after-scrolling\n")
        let echo = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "value CONTAINS %@", "ECHO: input-after-scrolling"), object: terminal)
        wait(for: [echo], timeout: 10)
        app.typeKey("q", modifierFlags: .command)
        XCTAssertTrue(app.wait(for: .notRunning, timeout: 15))
    }

    @MainActor
    private func captureVisible(
        _ window: XCUIElement, named name: String, matching predicate: (String) -> Bool
    ) throws {
        let deadline = Date().addingTimeInterval(10)
        var text = ""
        var screenshot = window.screenshot()
        repeat {
            screenshot = window.screenshot()
            let cgImage = try XCTUnwrap(screenshot.image.cgImage(forProposedRect: nil, context: nil, hints: nil))
            let request = VNRecognizeTextRequest()
            request.recognitionLevel = .accurate
            request.recognitionLanguages = ["en-US"]
            request.usesLanguageCorrection = false
            try VNImageRequestHandler(cgImage: cgImage).perform([request])
            text = (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }.joined(separator: "\n")
            if predicate(text) { break }
            Thread.sleep(forTimeInterval: 0.2)
        } while Date() < deadline
        let image = XCTAttachment(screenshot: screenshot)
        image.name = name
        image.lifetime = .keepAlways
        add(image)
        let evidence = XCTAttachment(string: "Recognized viewport:\n\(text)\n\n\(window.debugDescription)")
        evidence.name = "\(name)-viewport-and-accessibility"
        evidence.lifetime = .keepAlways
        add(evidence)
        XCTAssertTrue(predicate(text), "Expected rendered scrollback at \(name); recognized:\n\(text)")
    }
}
