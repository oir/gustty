import AppKit
import CryptoKit
import XCTest

/// Whole-app baselines. Use test/gustty/test-performance.sh for an optimized, isolated build.
final class GhosttyPerformanceUITests: GhosttyCustomConfigCase {
    @MainActor
    func testIdleOneTerminal() throws {
        try withFixture { app, runtime in
            recordConditions(app, runtime: runtime, phase: "before")
            measure(metrics: metrics(for: app), options: options()) {
                Thread.sleep(forTimeInterval: 10)
            }
            recordConditions(app, runtime: runtime, phase: "after")
        }
    }

    @MainActor
    func testIdleEightTerminals() throws {
        try withFixture { app, runtime in
            let window = app.windows.firstMatch
            for tab in 0..<2 {
                if tab == 1 {
                    app.typeKey("t", modifierFlags: .command)
                    XCTAssertTrue(app.wait(for: \.tabs.count, toEqual: 2, timeout: 10))
                }
                for pane in 2...4 {
                    app.typeKey("d", modifierFlags: .command)
                    XCTAssertTrue(window.wait(for: \.textViews.count, toEqual: pane, timeout: 10))
                }
            }
            XCTAssertTrue(waitForReadyFixtures(8, in: runtime))
            recordConditions(app, runtime: runtime, phase: "before")
            // Four visible panes and four in the inactive tab; no AX polling during measurement.
            measure(metrics: metrics(for: app), options: options()) {
                Thread.sleep(forTimeInterval: 10)
            }
            recordConditions(app, runtime: runtime, phase: "after")
        }
    }

    @MainActor
    func testOutput32MiB() throws {
        try withFixture { app, runtime in
            let files = try FileManager.default.contentsOfDirectory(at: runtime, includingPropertiesForKeys: nil)
            let ready = try XCTUnwrap(files.first { $0.lastPathComponent.hasPrefix("ready-") })
            let pid = String(ready.lastPathComponent.dropFirst("ready-".count))
            let fifo = runtime.appendingPathComponent("control-\(pid)")
            // O_RDWR avoids blocking forever if the fixture unexpectedly exits.
            let fd = open(fifo.path, O_RDWR | O_NONBLOCK)
            XCTAssertGreaterThanOrEqual(fd, 0)
            let control = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
            defer { try? control.close() }
            recordConditions(app, runtime: runtime, phase: "before")
            let measureOptions = options()
            measureOptions.invocationOptions = [.manuallyStart, .manuallyStop]
            measure(metrics: metrics(for: app), options: measureOptions) {
                let token = UUID().uuidString
                let completed = runtime.appendingPathComponent("done-\(token)")
                startMeasuring()
                do {
                    try control.write(contentsOf: Data("\(token)\n".utf8))
                    // This file is written only after the terminal answers a cursor-position query
                    // following the corpus. It measures parser completion, not last-frame display.
                    let deadline = Date().addingTimeInterval(60)
                    while !FileManager.default.fileExists(atPath: completed.path), Date() < deadline {
                        Thread.sleep(forTimeInterval: 0.01)
                    }
                    stopMeasuring()
                    XCTAssertTrue(FileManager.default.fileExists(atPath: completed.path),
                                  "Fixture/terminal must acknowledge output within 60 seconds")
                } catch {
                    stopMeasuring()
                    XCTFail("Could not trigger output: \(error)")
                }
            }
            recordConditions(app, runtime: runtime, phase: "after")
        }
    }

    @MainActor
    private func withFixture(_ body: (XCUIApplication, URL) throws -> Void) throws {
        let environment = ProcessInfo.processInfo.environment
        guard let path = environment["GHOSTTY_TEST_APP_PATH"],
              let bundleID = environment["GHOSTTY_TEST_APP_BUNDLE_ID"],
              bundleID.hasPrefix("local.gustty.performance.") else {
            throw XCTSkip("Requires test/gustty/test-performance.sh and its isolated ReleaseLocal app")
        }
        let appURL = URL(fileURLWithPath: path, isDirectory: true)
        XCTAssertEqual(Bundle(url: appURL)?.bundleIdentifier, bundleID)
        XCTAssertEqual(appURL.deletingLastPathComponent().lastPathComponent, "ReleaseLocal")
        let runtime = FileManager.default.temporaryDirectory
            .appendingPathComponent("gustty-performance-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: runtime, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: runtime) }
        let fixture = try writeFixture(in: runtime)
        // Generate deterministic input once, before launching or measuring the app.
        let row = Data(("\u{1B}[32m" + String(repeating: "x", count: 245) + "\u{1B}[0m\r\n").utf8)
        XCTAssertEqual(row.count, 256)
        var corpus = Data(capacity: 32 * 1024 * 1024)
        for _ in 0..<(128 * 1024) { corpus.append(row) }
        try corpus.write(to: runtime.appendingPathComponent("corpus.bin"))
        let digest = SHA256.hash(data: corpus).map { String(format: "%02x", $0) }.joined()
        try digest.write(to: runtime.appendingPathComponent("corpus.sha256"), atomically: true, encoding: .utf8)
        try updateConfig("""
        command = /bin/bash --noprofile --norc \(shellQuote(fixture.path)) \(shellQuote(runtime.path))
        working-directory = \(runtime.path)
        title = Gustty Performance
        macos-titlebar-style = tabs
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
        scrollback-limit-bytes = 2000000
        """)
        let app = try ghosttyApplication(defaultsSuite: nil, applicationURL: appURL)
        XCTAssertEqual(app.state, .notRunning)
        defer { app.terminate() }
        app.launch()
        XCTAssertTrue(app.windows.firstMatch.waitForExistence(timeout: 15))
        XCTAssertTrue(app.windows.firstMatch.textViews.firstMatch.waitForExistence(timeout: 10))
        XCTAssertTrue(waitForReadyFixtures(1, in: runtime))
        try body(app, runtime)
    }

    private func writeFixture(in runtime: URL) throws -> URL {
        let fixture = runtime.appendingPathComponent("terminal.sh")
        try #"""
        set -eu
        root=$1
        control="$root/control-$$"
        mkfifo "$control"
        trap 'rm -f "$control" "$root/ready-$$"' EXIT
        stty -echo -icanon -onlcr min 1 time 0
        printf 'READY: Gustty performance fixture\n'
        touch "$root/ready-$$"
        while IFS= read -r token < "$control"; do
            /bin/cat "$root/corpus.bin"
            printf '\033[6n'
            # Bash reads stdin (the terminal), not the FIFO used above.
            IFS= read -r -d R -t 30 response
            case "$response" in
                $'\033['[0-9]*';'[0-9]*) touch "$root/done-$token" ;;
                *) exit 1 ;;
            esac
        done
        """#.write(to: fixture, atomically: true, encoding: .utf8)
        return fixture
    }

    private func shellQuote(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    private func waitForReadyFixtures(_ count: Int, in runtime: URL) -> Bool {
        let deadline = Date().addingTimeInterval(10)
        repeat {
            let files = (try? FileManager.default.contentsOfDirectory(atPath: runtime.path)) ?? []
            if files.filter({ $0.hasPrefix("ready-") }).count == count { return true }
            Thread.sleep(forTimeInterval: 0.05)
        } while Date() < deadline
        return false
    }

    private func options() -> XCTMeasureOptions {
        let options = XCTMeasureOptions()
        // XCTest adds one unrecorded warm-up, then records these three iterations.
        options.iterationCount = 3
        return options
    }

    @MainActor
    private func metrics(for app: XCUIApplication) -> [XCTMetric] {
        [XCTClockMetric(), XCTCPUMetric(application: app), XCTMemoryMetric(application: app)]
    }

    @MainActor
    private func recordConditions(_ app: XCUIApplication, runtime: URL, phase: String) {
        let info = ProcessInfo.processInfo
        let screen = NSScreen.main
        let data: [String: Any] = [
            "phase": phase,
            "os": info.operatingSystemVersionString,
            "thermalState": info.thermalState.rawValue,
            "lowPowerMode": info.isLowPowerModeEnabled,
            "windowFrame": NSStringFromRect(app.windows.firstMatch.frame),
            "visiblePanes": app.windows.firstMatch.textViews.count,
            "displayScale": screen?.backingScaleFactor ?? 0,
            "displayMaximumFPS": screen?.maximumFramesPerSecond ?? 0,
            "corpusBytes": 32 * 1024 * 1024,
            "corpusSHA256": (try? String(contentsOf: runtime.appendingPathComponent("corpus.sha256"),
                                       encoding: .utf8)) ?? "unavailable"
        ]
        if let json = try? JSONSerialization.data(withJSONObject: data, options: [.sortedKeys, .prettyPrinted]) {
            let attachment = XCTAttachment(data: json, uniformTypeIdentifier: "public.json")
            attachment.name = "conditions-\(phase)"
            attachment.lifetime = .keepAlways
            add(attachment)
        }
    }
}
