import XCTest

/// Owns only a runner-selected app, its private runtime, and a short sandbox-local socket.
@MainActor
final class GusttyUITestFixture {
    enum Kind: String {
        case control = "local.gustty.i1tests."
        case restoration = "local.gustty.restorationtests."

        var command: String {
            switch self {
            case .control: "test/gustty/test-control.sh"
            case .restoration: "test/gustty/test-visual.sh --agent-restoration"
            }
        }
    }

    let app: XCUIApplication
    let appURL: URL
    let socket: String
    let runtime: URL
    private var isCleanedUp = false

    init(app: XCUIApplication, appURL: URL, socket: String, runtime: URL) {
        self.app = app
        self.appURL = appURL
        self.socket = socket
        self.runtime = runtime
    }

    var binary: URL { appURL.appendingPathComponent("Contents/MacOS/gustty") }

    func cleanup() {
        guard !isCleanedUp else { return }
        isCleanedUp = true
        app.terminate()
        try? FileManager.default.removeItem(at: runtime)
        for path in [socket, socket + ".lock"] { try? FileManager.default.removeItem(atPath: path) }
    }

    func pid(_ id: String) throws -> String {
        try String(contentsOf: runtime.appendingPathComponent(id + ".pid"), encoding: .utf8)
    }
}

extension GhosttyCustomConfigCase {
    /// Registers cleanup before any fixture scripts/configuration can throw.
    /// Restoration keeps native persistence policy; control tests explicitly disable it.
    @MainActor
    func gusttyFixture(_ name: String, kind: GusttyUITestFixture.Kind = .control,
                       restoreState: Bool = false) throws -> GusttyUITestFixture {
        let env = ProcessInfo.processInfo.environment
        guard let path = env["GHOSTTY_TEST_APP_PATH"], let bundleID = env["GHOSTTY_TEST_APP_BUNDLE_ID"],
              bundleID.hasPrefix(kind.rawValue) else { throw XCTSkip("Use \(kind.command) with its isolated app") }
        let appURL = URL(fileURLWithPath: path, isDirectory: true)
        _ = try XCTUnwrap(Bundle(url: appURL)?.bundleIdentifier == bundleID ? bundleID : nil,
                          "Test app identity does not match the runner's isolated identity")
        let temp = FileManager.default.temporaryDirectory
        // CLI subprocesses inherit the UI runner's sandbox. Keep the endpoint
        // inside its writable container and below sockaddr_un's 104-byte limit.
        let socket = temp.appendingPathComponent("tt-\(UUID().uuidString.prefix(8))").path
        _ = try XCTUnwrap(socket.utf8.count < 104 ? socket : nil, "Test socket exceeds the Unix socket path limit")
        let runtime = temp.appendingPathComponent("gustty-\(name)-\(UUID())")
        let app = try ghosttyApplication(defaultsSuite: nil, restoreState: kind == .restoration || restoreState ? nil : false,
                                         applicationURL: appURL)
        app.launchEnvironment.merge(["GUSTTY_APP_SOCKET": socket, "GUSTTY_DISABLE_CONTROL": "0",
                                     "GUSTTY_DISABLE_SIDEBAR": "0",
                                     "GUSTTY_TEST_EXTENSION_ROOT": runtime.appendingPathComponent("managed-extensions").path]) { _, new in new }
        // Never terminate an already running app as part of fixture setup.
        _ = try XCTUnwrap(app.state == .notRunning ? app : nil, "The isolated test app is already running")
        let fixture = GusttyUITestFixture(app: app, appURL: appURL, socket: socket, runtime: runtime)
        addTeardownBlock { @MainActor in fixture.cleanup() }
        try FileManager.default.createDirectory(at: runtime, withIntermediateDirectories: true)
        return fixture
    }
}
