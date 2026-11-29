import Foundation
import Testing
@testable import Ghostty

struct GusttyIntegrationHealthTests {
    private func context(path: String = "/tmp", codex: GusttyShellIntegrationContext.Wrapper = .active,
                         claude: GusttyShellIntegrationContext.Wrapper = .active, disabled: Bool = false) -> GusttyShellIntegrationContext {
        .init(shell: .zsh, searchPath: path, codex: codex, claude: claude, codexDisabled: disabled, claudeDisabled: false)
    }

    @Test func shellCaptureOnlyRetainsBoundedObservations() throws {
        let captured = try #require(GusttyShellIntegrationContext.capture([
            "PATH": "/tmp/provider bin", "GUSTTY_INTEGRATION_SHELL": "fish", "GUSTTY_CODEX_WRAPPER": "active",
            "GUSTTY_CLAUDE_WRAPPER": "custom_function", "GUSTTY_DISABLE_CLAUDE_INTEGRATION": "1",
            "ANTHROPIC_API_KEY": "PRIVATE_VALUE", "FUNCTION_BODY": "PRIVATE_VALUE", "PROMPT": "PRIVATE_VALUE"
        ]))
        let encoded = try JSONEncoder().encode(captured)
        #expect(!(String(data: encoded, encoding: .utf8) ?? "").contains("PRIVATE_VALUE"))
        #expect(captured.shell == .fish && captured.codex == .active && captured.claude == .customFunction)
        #expect(captured.claudeDisabled && !captured.codexDisabled)
        #expect(GusttyShellIntegrationContext.capture(["PATH": String(repeating: "a", count: 32_769)]) == nil)
        #expect(GusttyShellIntegrationContext.capture(["PATH": "/tmp\nprivate"]) == nil)
        #expect(GusttyShellIntegrationContext.capture([:])?.shell == .unknown)
    }

    @Test func wrapperStatesDoNotClaimCustomizedCommandsAreBroken() {
        #expect(GusttyIntegrationHealth.wrapperCheck(.codex, context: context()).state == .passed)
        #expect(GusttyIntegrationHealth.wrapperCheck(.codex, context: context(disabled: true)).state == .disabled)
        #expect(GusttyIntegrationHealth.wrapperCheck(.claude, context: context(disabled: true)).state == .passed)
        for state in [GusttyShellIntegrationContext.Wrapper.alias, .customFunction] {
            #expect(GusttyIntegrationHealth.wrapperCheck(.codex, context: context(codex: state)).state == .unknown)
        }
        #expect(GusttyIntegrationHealth.wrapperCheck(.codex, context: nil).state == .unknown)
        #expect(GusttyIntegrationHealth.wrapperCheck(.codex, context: context(codex: .missing)).state == .attention)
    }

    @Test func relativePathUsesTerminalDirectoryOrRemainsUnconfirmed() {
        #expect(GusttyIntegrationHealth.resolvedSearchPath("bin::/opt/bin", workingDirectory: "/tmp/project")
                == "/tmp/project/bin:/tmp/project:/opt/bin")
        #expect(GusttyIntegrationHealth.resolvedSearchPath(".:/opt/bin", workingDirectory: nil) == nil)
        #expect(GusttyIntegrationHealth.resolvedSearchPath("/opt/bin", workingDirectory: nil) == "/opt/bin")
        #expect(GusttyIntegrationHealth.resolvedSearchPath(nil, workingDirectory: "/tmp") == nil)
    }

    @Test func hooksRequireAcceptedCurrentRunEvidenceAndQuietWorkStaysUnconfirmed() throws {
        let id = UUID()
        let connection = GusttyIntegrationCheck(id: "connection", state: .passed, message: "Connected")
        let cases: [(TimeInterval?, GusttyIntegrationCheck.State)] = [(nil, .unknown), (99, .passed), (-300, .unknown)]
        for (received, expected) in cases {
            let hook = GusttyHookObservation(agentID: UUID(), terminalID: id, provider: .codex, status: .done,
                                              receivedAt: received, event: received == nil ? nil : "Stop")
            let snapshot = GusttyIntegrationSnapshot(terminalID: id, terminalAvailable: true, shell: context(), shellUpdatedAt: 0, hooks: [hook])
            let report = GusttyIntegrationHealth.collect(searchPath: nil, context: context(), snapshot: snapshot, connection: connection, now: 100)
            let check = try #require(report.providers.first?.checks.first { $0.id == "hooks" })
            #expect(check.state == expected, "Saved Done without a new hook must remain unconfirmed")
            #expect(report.providers.last?.checks.first { $0.id == "hooks" }?.state == .unknown)
        }
    }

    @Test func versionChecksUseOnlyVersionAndDoNotRetainUnexpectedOutput() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("gustty-health-\(UUID())")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        for (name, version) in [("codex", "codex-cli 0.171.0"), ("claude", "2.1.329 (Claude Code)")] {
            let body = """
            #!/bin/sh
            [ "$#" = 1 ] && [ "$1" = --version ] || exit 7
            [ "$DISABLE_UPDATES" = 1 ] && [ "$DISABLE_AUTOUPDATER" = 1 ] || exit 8
            if read -r unexpected; then exit 9; fi
            printf '%s\\n' '\(version)'
            """
            let path = root.appendingPathComponent(name)
            try body.write(to: path, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: path.path)
        }
        let connection = GusttyIntegrationCheck(id: "connection", state: .unknown, message: "No app")
        let report = GusttyIntegrationHealth.collect(searchPath: root.path, context: context(path: root.path), snapshot: nil, connection: connection)
        #expect(report.providers.map(\.version) == ["codex-cli 0.171.0", "2.1.329 (Claude Code)"])
        #expect(report.providers.allSatisfy { $0.checks.first { $0.id == "version" }?.state == .passed })
        try "#!/bin/sh\nprintf 'PRIVATE_VERSION_OUTPUT'\n".write(to: root.appendingPathComponent("codex"), atomically: false, encoding: .utf8)
        let unknown = GusttyIntegrationHealth.collect(searchPath: root.path, context: nil, snapshot: nil, connection: connection)
        #expect(unknown.providers.first?.version == nil)
        #expect(!(String(data: try JSONEncoder().encode(unknown), encoding: .utf8) ?? "").contains("PRIVATE_VERSION_OUTPUT"))
        try "#!/bin/sh\nprintf 'codex-cli 0.167.0\\n'\n".write(to: root.appendingPathComponent("codex"), atomically: false, encoding: .utf8)
        let old = GusttyIntegrationHealth.collect(searchPath: root.path, context: nil, snapshot: nil, connection: connection)
        #expect(old.providers.first?.checks.first { $0.id == "version" }?.state == .attention)
    }

    @MainActor private final class Terminal: GusttyTerminalHandle {
        let id = UUID(), ownerID = UUID(), windowID = UUID()
        var isAlive = true
        var focusCount = 0
        var info: GusttyTerminalInfo? {
            .init(id: id, tabID: ownerID, title: "Test", tabTitle: "Tab", workingDirectory: nil, isFocused: true, windowID: windowID)
        }
        func focus() async -> Bool { focusCount += 1; return true }
    }

    @MainActor @Test func versionCheckSettingsReachExistingTerminalSnapshotsAfterReload() throws {
        let registry = GusttyTerminalRegistry(), terminal = Terminal()
        registry.register(terminal)
        let store = GusttyIntegrationStore(terminals: registry, agents: GusttyAgentStore(terminals: registry))
        #expect(store.snapshot(for: terminal.id).versionChecks == .init())
        store.versionChecks = .init(codex: false, claude: true)
        let encoded = try JSONEncoder().encode(store.snapshot(for: terminal.id))
        let snapshot = try JSONDecoder().decode(GusttyIntegrationSnapshot.self, from: encoded)
        #expect(snapshot.versionChecks == store.versionChecks)
        store.versionChecks = .init(codex: true, claude: false)
        #expect(store.snapshot(for: terminal.id).versionChecks == store.versionChecks)
        #expect(store.snapshot(for: nil).versionChecks == store.versionChecks)
        #expect(terminal.focusCount == 0)
    }

    @MainActor @Test func shellObservationsAreScopedDeduplicatedAndRemovedWithTerminals() throws {
        let registry = GusttyTerminalRegistry(), terminal = Terminal(), other = Terminal()
        registry.register(terminal)
        registry.register(other)
        let agents = GusttyAgentStore(terminals: registry)
        var clock: TimeInterval = 100
        let store = GusttyIntegrationStore(terminals: registry, agents: agents, now: { clock })
        #expect(store.execute(.report(terminal.id, context())).ok)
        clock = 200
        #expect(store.execute(.report(terminal.id, context())).ok)
        #expect(store.snapshot(for: terminal.id).shellUpdatedAt == 100)
        #expect(store.snapshot(for: other.id).shell == nil)
        #expect(store.execute(.report(terminal.id, context(codex: .alias))).ok)
        #expect(store.snapshot(for: terminal.id).shellUpdatedAt == 200)
        registry.remove(terminal.id, ownerID: terminal.ownerID)
        #expect(!store.snapshot(for: terminal.id).terminalAvailable)
        #expect(store.snapshot(for: terminal.id).shell == nil)
        #expect(!store.execute(.report(terminal.id, context())).ok)
        #expect(terminal.focusCount == 0 && agents.agents.isEmpty)
    }

    @MainActor @Test func delayedShellRetriesCannotReplaceNewerObservations() throws {
        let registry = GusttyTerminalRegistry(), terminal = Terminal()
        registry.register(terminal)
        var clock: TimeInterval = 200
        let store = GusttyIntegrationStore(terminals: registry, agents: GusttyAgentStore(terminals: registry), now: { clock })
        let current = context(path: "/new/path")
        let first = GusttyControlRequest(command: "integrations.report-shell", terminalID: terminal.id,
                                        shellContext: current, shellObservedAt: 100)
        guard case .integration(let parsed) = try GusttyControlCommand.parse(first) else { Issue.record("Wrong command"); return }
        #expect(store.execute(parsed).ok)
        clock = 300
        #expect(store.execute(.report(terminal.id, current, observedAt: 200)).ok)
        #expect(store.execute(.report(terminal.id, context(path: "/old/path"), observedAt: 150)).ok)
        #expect(store.snapshot(for: terminal.id).shell == current)
        #expect(store.snapshot(for: terminal.id).shellUpdatedAt == 200)
        #expect(store.execute(.report(terminal.id, context(path: "/latest/path"), observedAt: 250)).ok)
        #expect(store.snapshot(for: terminal.id).shell?.searchPath == "/latest/path")
        #expect(store.snapshot(for: terminal.id).shellUpdatedAt == 300)
        for invalid in [-1, Double.infinity, Double.nan] {
            #expect(throws: (any Error).self) {
                try GusttyControlCommand.parse(.init(command: "integrations.report-shell", terminalID: terminal.id,
                                                    shellContext: current, shellObservedAt: invalid))
            }
        }
    }

    @MainActor @Test func onlyAcceptedProviderHooksConfirmReportingAndQueriesPreserveAttention() async throws {
        let registry = GusttyTerminalRegistry(), terminal = Terminal()
        registry.register(terminal)
        var clock: TimeInterval = 100
        let store = GusttyAgentStore(terminals: registry, now: { clock })
        let registration = await store.execute(.init(command: "agents.register-claude", terminalID: terminal.id,
            name: "Claude", processID: ProcessInfo.processInfo.processIdentifier))
        let agent = try #require(registration.agent)
        #expect(store.integrationHooks(in: terminal.id).first?.receivedAt == nil)
        let event = GusttyClaudeEvent(name: "SessionStart", sessionID: "session", source: "startup", emittedAt: clock)
        #expect(await store.execute(.init(command: "agents.claude-event", agentID: agent.id, claudeEvent: event)).ok)
        let before = store.agents
        #expect(store.integrationHooks(in: terminal.id).first?.receivedAt == 100)
        #expect(store.integrationHooks(in: UUID()).isEmpty)
        clock = 101
        #expect(!(await store.execute(.init(command: "agents.claude-event", agentID: agent.id, claudeEvent: event))).ok)
        #expect(store.integrationHooks(in: terminal.id).first?.receivedAt == 100)
        #expect(store.agents == before && terminal.focusCount == 0 && store.toasts.isEmpty)
        _ = await store.execute(.init(command: "agents.remove", agentID: agent.id))
        #expect(store.integrationHooks(in: terminal.id).isEmpty)
    }

    @MainActor @Test func shellReportSurvivesTemporaryRegistryDetachment() async {
        let registry = GusttyTerminalRegistry(), terminal = Terminal()
        registry.register(terminal)
        let store = GusttyIntegrationStore(terminals: registry, agents: GusttyAgentStore(terminals: registry))
        #expect(store.execute(.report(terminal.id, context())).ok)
        registry.remove(terminal.id, ownerID: terminal.ownerID)
        #expect(store.snapshot(for: terminal.id).shell == nil)
        registry.register(terminal)
        #expect(store.snapshot(for: terminal.id).shell == context())
        await Task.yield()
        #expect(store.snapshot(for: terminal.id).shell == context())
        #expect(terminal.focusCount == 0)
    }

    @MainActor @Test func closedTerminalDoesNotReuseItsOldShellReport() async throws {
        let registry = GusttyTerminalRegistry(), terminal = Terminal()
        registry.register(terminal)
        let store = GusttyIntegrationStore(terminals: registry, agents: GusttyAgentStore(terminals: registry))
        #expect(store.execute(.report(terminal.id, context())).ok)
        registry.remove(terminal.id, ownerID: terminal.ownerID)
        try await Task.sleep(for: .milliseconds(10))
        registry.register(terminal)
        #expect(store.snapshot(for: terminal.id).shell == nil)
    }

    @Test func wireCommandsRejectExtraneousFieldsAndInvalidContext() throws {
        let id = UUID()
        #expect(throws: (any Error).self) { try GusttyControlCommand.parse(.init(command: "integrations.report-shell", terminalID: id)) }
        #expect(throws: (any Error).self) { try GusttyControlCommand.parse(.init(command: "integrations.snapshot", agentID: id)) }
        #expect(throws: (any Error).self) { try GusttyControlCommand.parse(.init(command: "agents.list", shellContext: context())) }
        #expect(throws: (any Error).self) {
            try GusttyControlCommand.parse(.init(command: "integrations.report-shell", terminalID: id, shellContext: context(path: "/tmp\nbad")))
        }
        guard case .integration(.snapshot(let terminal)) = try GusttyControlCommand.parse(.init(command: "integrations.snapshot", terminalID: id)) else {
            Issue.record("Expected typed integration snapshot"); return
        }
        #expect(terminal == id)
    }
}
