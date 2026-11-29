import Combine
import Foundation
import Testing
import XCTest
@testable import Ghostty

struct GusttyCodexTests {
    @Test func parallelToolReportsDoNotHideDelayedQuestionsOrPermissions() {
        var state = GusttyCodexState()
        _ = state.apply(event("UserPromptSubmit", at: 100), now: 100)
        _ = state.apply(event("PreToolUse", at: 104, tool: "shell", toolID: "other"), now: 104)
        #expect(state.apply(event("PreToolUse", at: 102, tool: "request_user_input", toolID: "question"), now: 104) == true)
        #expect(state.status == .blocked && state.lastEvent == 104)
        #expect(state.apply(event("PreToolUse", at: 102, tool: "request_user_input", toolID: "question"), now: 104) == false)
        #expect(state.apply(event("PermissionRequest", at: 103), now: 104) == true)
        _ = state.apply(event("PostToolUse", at: 105, toolID: "question"), now: 105)
        #expect(state.status == .blocked, "Completing the question does not answer the independent permission request")
        _ = state.apply(event("PreModelRequest", at: 106), now: 106)
        #expect(state.status == .working)
        _ = state.apply(event("Stop", at: 108), now: 108)
        #expect(state.apply(event("PreToolUse", at: 107, tool: "request_user_input", toolID: "late"), now: 108) == false)
        #expect(state.status == .done)
    }

    @Test func resolutionsSupersedeEarlierToolAndPermissionReportsWithoutClearingNewerWaits() {
        var state = GusttyCodexState()
        _ = state.apply(event("UserPromptSubmit", at: 100), now: 100)
        _ = state.apply(event("PostToolUse", at: 103, toolID: "question"), now: 103)
        #expect(state.apply(event("PreToolUse", at: 102, tool: "request_user_input", toolID: "question"), now: 103) == false)
        _ = state.apply(event("PreModelRequest", at: 105), now: 105)
        #expect(state.apply(event("PermissionRequest", at: 104), now: 105) == false)
        #expect(state.status == .working)
        _ = state.apply(event("PermissionRequest", at: 107), now: 107)
        #expect(state.apply(event("PreModelRequest", at: 106), now: 107) == false)
        #expect(state.status == .blocked)
        _ = state.apply(event("PreToolUse", at: 110, tool: "shell", toolID: "parallel"), now: 110)
        #expect(state.apply(event("PreModelRequest", at: 109), now: 110) == true)
        #expect(state.status == .working && state.lastEvent == 110)
        _ = state.apply(event("UserPromptSubmit", at: 111), now: 111)
        #expect(state.apply(event("PermissionRequest", at: 110.5), now: 111) == false)
    }

    @Test func delayedAsyncQuestionSurvivesStopButCannotReviveAnAnsweredOrInterruptedTurn() {
        var state = GusttyCodexState()
        _ = state.apply(event("UserPromptSubmit", at: 100), now: 100)
        _ = state.apply(event("Stop", at: 105), now: 105)
        #expect(state.apply(event("PostToolUse", at: 104, tool: "request_user_input_async", toolID: "question"), now: 105) == true)
        #expect(state.status == .blocked && state.lastEvent == 105)
        #expect(state.apply(event("PreToolUse", at: 103, tool: "request_user_input_async", toolID: "question"), now: 105) == false)
        _ = state.apply(event("UserPromptSubmit", at: 106), now: 106)
        #expect(state.apply(event("PreToolUse", at: 105.5, tool: "request_user_input_async", toolID: "question"), now: 106) == false)
        #expect(state.status == .working)
        _ = state.apply(event("Interrupt", at: 109), now: 109)
        #expect(state.apply(event("PreToolUse", at: 108, tool: "request_user_input_async", toolID: "next"), now: 109) == false)
        #expect(state.status == .unknown)
    }

    private func event(_ name: String, at time: Double, turn: String = "turn-1", tool: String? = nil,
                       toolID: String? = nil) -> GusttyCodexEvent {
        .init(name: name, sessionID: "session-1", turnID: turn, toolName: tool, toolID: toolID, emittedAt: time)
    }

    @Test func automaticLaunchRecognizesInteractiveArgumentsWithoutCapturingOtherCommands() {
        let interactive: [[String]] = [
            [], ["hello"], ["review this code"], ["--model", "exec", "hello"], ["-mexample", "hello"],
            ["--config=model='example'", "hello"], ["-c", "model='example'", "hello"],
            ["--cd", "/tmp/project with spaces", "--sandbox", "read-only"],
            ["resume", "--last"], ["--model", "example", "resume", "--last"],
            ["resume", "session", "--all"], ["fork", "--last", "new direction"],
            ["--", "--help"], ["--", "exec"], ["--no-daemon", "--search", "hello"]
        ]
        for arguments in interactive {
            #expect(GusttyCodexCLI.isInteractiveInvocation(arguments), "\(arguments)")
        }
        let passthrough: [[String]] = [
            ["--version"], ["-V"], ["--help"], ["-h"], ["resume", "--help"], ["fork", "--help"],
            ["exec", "hello"], ["e", "hello"], ["review"], ["login"], ["logout"], ["completion", "zsh"],
            ["features", "list"], ["--model", "example", "exec", "hello"], ["-mexample", "login"],
            ["--remote", "unix://socket"], ["resume", "--remote=unix://socket"], ["--new-unknown-option"],
            ["--model"], ["--config"], ["--last"], ["agents"], ["app-server"], ["doctor"], ["update"],
            ["mcp", "list"], ["queue", "session", "message"], ["help", "resume"], ["--config=x=1", "exec"]
        ]
        for arguments in passthrough {
            #expect(!GusttyCodexCLI.isInteractiveInvocation(arguments), "\(arguments)")
        }
    }

    @Test func automaticTrackingRequiresAnEligibleForegroundTerminal() {
        let environment = ["GUSTTY_TERMINAL_ID": UUID().uuidString]
        #expect(GusttyCodexCLI.shouldTrackAutomatically([], environment: environment, foregroundTTY: true))
        #expect(!GusttyCodexCLI.shouldTrackAutomatically([], environment: environment, foregroundTTY: false))
        #expect(!GusttyCodexCLI.shouldTrackAutomatically([], environment: [:], foregroundTTY: true))
        for (key, value) in [("GUSTTY_TERMINAL_ID", "invalid"), ("GUSTTY_DISABLE_CODEX_INTEGRATION", "1"),
                             ("GUSTTY_AGENT_ID", UUID().uuidString), ("CODEX_THREAD_ID", "nested-session")] {
            var changed = environment
            changed[key] = value
            #expect(!GusttyCodexCLI.shouldTrackAutomatically([], environment: changed, foregroundTTY: true))
        }
        #expect(!GusttyCodexCLI.shouldTrackAutomatically(["exec", "hello"], environment: environment, foregroundTTY: true))
    }

    @Test func reportsWorkingInputCompletionAndRejectsLateTools() {
        var state = GusttyCodexState()
        #expect(state.apply(event("UserPromptSubmit", at: 100), now: 100) == true)
        #expect(state.status == .working)
        #expect(state.apply(event("PreToolUse", at: 101, tool: "request_user_input", toolID: "question"), now: 101) == true)
        #expect(state.status == .blocked)
        #expect(state.apply(event("PostToolUse", at: 102, tool: "Bash", toolID: "other"), now: 102) == true)
        #expect(state.status == .blocked)
        #expect(state.apply(event("PostToolUse", at: 103, tool: "request_user_input", toolID: "question"), now: 103) == true)
        #expect(state.status == .working)
        #expect(state.apply(event("Stop", at: 104), now: 104) == true)
        #expect(state.status == .done)
        #expect(state.apply(event("PostToolUse", at: 105, tool: "Bash"), now: 105) == false)
        #expect(state.apply(event("Stop", at: 103), now: 105) == false)
        #expect(state.status == .done)
        #expect(state.apply(event("UserPromptSubmit", at: 106, turn: "turn-2"), now: 106) == true)
        #expect(state.apply(event("Stop", at: 107), now: 107) == false)
        #expect(state.status == .working)
    }

    @Test func permissionRemainsBlockedUntilBatchResolves() {
        var state = GusttyCodexState()
        #expect(state.apply(event("UserPromptSubmit", at: 100), now: 100) == true)
        #expect(state.apply(event("PermissionRequest", at: 101, tool: "Bash"), now: 101) == true)
        #expect(state.apply(event("PostToolUse", at: 102, tool: "Bash"), now: 102) == true)
        #expect(state.status == .blocked)
        #expect(state.apply(event("PreModelRequest", at: 103), now: 103) == true)
        #expect(state.status == .working)
        #expect(state.apply(event("Interrupt", at: 104), now: 104) == true)
        #expect(state.status == .unknown && state.detail == "Interrupted")
        #expect(state.apply(event("Stop", at: 105), now: 105) == false)
    }

    @Test func asyncQuestionWaitsForUserInputAcrossBackgroundWork() {
        // Sequence observed with Codex 0.167.1: the async tool returns before
        // the answer, which arrives later as UserPromptSubmit in the same turn.
        var state = GusttyCodexState()
        #expect(state.apply(event("UserPromptSubmit", at: 100), now: 100) == true)
        let pending = [
            event("PreToolUse", at: 101, tool: "request_user_input_async", toolID: "question"),
            event("PostToolUse", at: 102, tool: "request_user_input_async", toolID: "question"),
            event("PreModelRequest", at: 103),
            event("PostModelRequest", at: 104),
            event("PreToolUse", at: 105, tool: "clocksleep", toolID: "background"),
            event("PostToolUse", at: 106, tool: "clocksleep", toolID: "background")
        ]
        for report in pending {
            #expect(state.apply(report, now: report.emittedAt) == true)
            #expect(state.status == .blocked && state.detail == "Needs input")
        }
        #expect(state.apply(event("UserPromptSubmit", at: 107), now: 107) == true)
        #expect(state.status == .working && state.detail == nil)
        #expect(state.apply(event("PreModelRequest", at: 108), now: 108) == true)
        #expect(state.status == .working)
        #expect(state.apply(event("Stop", at: 109), now: 109) == true)
        #expect(state.status == .done)
    }

    @Test func finishedTurnKeepsUnansweredAsyncQuestionVisible() {
        var state = GusttyCodexState()
        #expect(state.apply(event("UserPromptSubmit", at: 100), now: 100) == true)
        #expect(state.apply(event("PreToolUse", at: 101, tool: "request_user_input_async", toolID: "question"), now: 101) == true)
        #expect(state.apply(event("PostToolUse", at: 102, tool: "request_user_input_async", toolID: "question"), now: 102) == true)
        #expect(state.apply(event("Stop", at: 103), now: 103) == true)
        #expect(state.status == .blocked && state.detail == "Needs input")
        #expect(state.apply(event("PostToolUse", at: 104, tool: "Bash", toolID: "late"), now: 104) == false)
        #expect(state.status == .blocked)
        // A reply or a new instruction can resume with the same or a new turn ID.
        #expect(state.apply(event("UserPromptSubmit", at: 105, turn: "turn-2"), now: 105) == true)
        #expect(state.status == .working && state.detail == nil)
        #expect(state.apply(event("Stop", at: 106), now: 106) == false)
        #expect(state.apply(event("Stop", at: 107, turn: "turn-2"), now: 107) == true)
        #expect(state.status == .done)
    }

    @Test func missingStaleForeignAndFailedReportsStayHonest() {
        var state = GusttyCodexState()
        #expect(state.apply(event("Stop", at: 100), now: 100) == false)
        #expect(state.status == .unknown)
        #expect(state.apply(event("UserPromptSubmit", at: 101), now: 101) == true)
        state.expire(now: 401)
        #expect(state.status == .unknown && state.detail == "No recent report")
        #expect(state.apply(event("Stop", at: 102), now: 401) == false)
        #expect(state.apply(event("Stop", at: 500), now: 401) == false)
        let foreign = GusttyCodexEvent(name: "Stop", sessionID: "other", turnID: "turn-1", emittedAt: 402)
        #expect(state.apply(foreign, now: 402) == false)
        var failed = event("PostModelRequest", at: 403)
        failed.outcome = "failed"
        #expect(state.apply(failed, now: 403) == true)
        #expect(state.status == .unknown)
        #expect(state.apply(event("PreModelRequest", at: 404), now: 404) == true)
        #expect(state.status == .working)
    }

    @Test func hookDecoderDropsContentAndSubagents() throws {
        let payload: [String: Any] = ["hook_event_name": "Stop", "session_id": "session", "turn_id": "turn",
                                     "prompt": "private prompt", "last_assistant_message": "private response",
                                     "transcript_path": "/private/path", "tool_input": ["command": "private command"]]
        let event = try #require(try GusttyCodexEvent.decodeHook(JSONSerialization.data(withJSONObject: payload), now: 1))
        let encoded = try #require(String(data: JSONEncoder().encode(event), encoding: .utf8))
        #expect(!encoded.contains("private") && !encoded.contains("transcript"))
        let nested = try GusttyCodexEvent.decodeHook(JSONSerialization.data(withJSONObject: payload), now: 1,
                                                     inheritedSession: "parent-session")
        #expect(nested == nil)
        var child = payload
        child["agent_id"] = "subagent"
        #expect(try GusttyCodexEvent.decodeHook(JSONSerialization.data(withJSONObject: child), now: 1) == nil)
        child.removeValue(forKey: "agent_id")
        child["hook_event_name"] = "FutureEvent"
        #expect(try GusttyCodexEvent.decodeHook(JSONSerialization.data(withJSONObject: child), now: 1) == nil)
        #expect(throws: (any Error).self) { try GusttyCodexEvent.decodeHook(Data("bad json".utf8), now: 1) }
    }

    @Test func launchConfigurationPreservesArgumentsAndHookTrust() throws {
        let path = "/tmp/Some 'App' $(literal)/ghostty"
        let args = try GusttyCodexCLI.launchArguments(executable: path, forwarded: ["--model", "test-model", "hello"])
        #expect(args.first == "--no-daemon")
        #expect(Array(args.suffix(3)) == ["--model", "test-model", "hello"])
        #expect(!args.joined().contains("dangerously"))
        #expect(!args.joined().contains("features.hooks=true"))
        #expect(args.filter { $0.hasPrefix("hooks.") }.count == GusttyCodexEvent.names.count)
        #expect(GusttyProviderCLI.shellQuote(path) == "'/tmp/Some '\\''App'\\'' $(literal)/ghostty'")
        #expect(GusttyCodexCLI.supportsVersion("codex-cli 0.167.1\n"))
        #expect(GusttyCodexCLI.supportsVersion("codex-cli 1.0.0"))
        #expect(!GusttyCodexCLI.supportsVersion("codex-cli 0.167.0"))
        #expect(!GusttyCodexCLI.supportsVersion("other 1.0.0"))
        #expect(!GusttyCodexCLI.supportsVersion("codex-cli 0.167.1-extra"))
    }

    @Test func nativeVersionsAreRecognizedWithSurroundingWhitespace() {
        for output in ["codex-cli 0.169.0", "codex-cli 0.169.0\n", "codex-cli\t0.169.0", "  codex-cli 0.169.0\r\n"] {
            #expect(GusttyCodexCLI.versionString(output) == "codex-cli 0.169.0")
            #expect(GusttyCodexCLI.supportsVersion(output))
        }
    }

    @Test func nativeVersionsRespectTheUpstreamMinimum() {
        for version in ["0.0.0", "0.166.99", "0.167.0"] {
            #expect(GusttyCodexCLI.versionString("codex-cli \(version)") == "codex-cli \(version)")
            #expect(!GusttyCodexCLI.supportsVersion("codex-cli \(version)"))
        }
        for version in ["0.167.1", "0.168.0", "1.0.0"] {
            #expect(GusttyCodexCLI.supportsVersion("codex-cli \(version)"))
        }
    }

    @Test func customAndMalformedVersionOutputIsNotGuessed() {
        let outputs = [
            "", "0.169.0", "Example Codex CLI v99.0.0", "OpenAI Codex v0.169.0", "Upstream Codex v0.169.0",
            "Example CLI 0.1.0\ncodex-cli 0.169.0", "│ codex-cli 0.169.0 │", "\u{1B}[36mcodex-cli 0.169.0\u{1B}[0m",
            "codex-cli 0.169.0-preview", "codex-cli 0.169.0+local", "codex-cli 0.169.0 extra", "codex-cli 0.169",
            "codex-cli 0.169.0.1", "codex-cli -1.169.0", "codex-cli v0.169.0", "codex-cli 0..169.0",
            "codex-cli 999999999999999999999999999.0.0", "codex-cli 0.169.0\ncodex-cli 0.167.0",
            "codex-cli 0.169.0\nprivate diagnostic"
        ]
        for output in outputs {
            #expect(GusttyCodexCLI.versionString(output) == nil, "\(output)")
            #expect(!GusttyCodexCLI.supportsVersion(output), "\(output)")
        }
    }

    @Test func recognizedVersionOutputIsBoundedAndNormalized() {
        #expect(GusttyCodexCLI.versionString("codex-cli 00.0169.00") == "codex-cli 0.169.0")
        let version = "codex-cli 0.169.0"
        let padding = String(repeating: " ", count: 8_192 - version.utf8.count)
        #expect(GusttyCodexCLI.versionString(version + padding) == "codex-cli 0.169.0")
        #expect(GusttyCodexCLI.versionString(version + padding + " ") == nil)
    }

    @Test func foregroundFlagIsNotRepeatedForExplicitOrRestoredLaunches() throws {
        let context = GusttyAgentResume.Context(provider: .codex, workingDirectory: "/tmp/project",
                                                options: ["--no-daemon", "--model", "example"], configurationDirectory: nil)
        let session = GusttyAgentResume(context: context, sessionID: "01234567-89ab-4cde-8fab-0123456789ab")
        let saved = try JSONDecoder().decode(GusttyAgentResume.self, from: JSONEncoder().encode(session))
        #expect(saved.isValid)
        for forwarded in [["--no-daemon"], ["--model", "example", "--no-daemon"], saved.arguments] {
            let args = try GusttyCodexCLI.launchArguments(executable: "/tmp/Gustty.app/Contents/MacOS/gustty", forwarded: forwarded)
            #expect(args.filter { $0 == "--no-daemon" }.count == 1)
            #expect(Array(args.suffix(forwarded.count)) == forwarded)
            #expect(args.filter { $0.hasPrefix("hooks.") }.count == GusttyCodexEvent.names.count)
        }
    }

    @Test func foregroundFlagStillAddedWhenPromptTextMatchesItsName() throws {
        let forwarded = ["--", "--no-daemon"]
        let args = try GusttyCodexCLI.launchArguments(executable: "/tmp/Gustty.app/Contents/MacOS/gustty", forwarded: forwarded)
        #expect(args.first == "--no-daemon")
        #expect(args.prefix { $0 != "--" }.filter { $0 == "--no-daemon" }.count == 1)
        #expect(Array(args.suffix(forwarded.count)) == forwarded)
    }

    @MainActor
    private final class Terminal: GusttyTerminalHandle {
        let id = UUID(), ownerID = UUID(), windowID = UUID()
        let isAlive = true
        var focusCount = 0
        var info: GusttyTerminalInfo? {
            .init(id: id, tabID: ownerID, title: "Codex", tabTitle: "Tab", workingDirectory: nil,
                  isFocused: false, windowID: windowID)
        }
        func focus() async -> Bool { focusCount += 1; return true }
    }

    @MainActor @Test func realRunExpiresWithoutFocusAndRejectsFixtureReports() async throws {
        let registry = GusttyTerminalRegistry(), terminal = Terminal()
        registry.register(terminal)
        var clock: TimeInterval = 100
        let store = GusttyAgentStore(terminals: registry, now: { clock })
        let registered = await store.execute(.init(command: "agents.register-codex", terminalID: terminal.id,
                                                   name: "Codex", processID: ProcessInfo.processInfo.processIdentifier))
        let agent = try #require(registered.agent)
        #expect(agent.source == "codex" && agent.statusDetail == "Waiting for hooks")
        let reported = await store.execute(.init(command: "agents.codex-event", agentID: agent.id,
                                                 codexEvent: event("UserPromptSubmit", at: 100)))
        #expect(reported.agent?.status == .working)
        let fixture = await store.execute(.init(command: "agents.report", agentID: agent.id, status: "done"))
        #expect(fixture.error?.code == "provider_managed")
        clock = 401
        store.refreshReports()
        #expect(store.agents.first?.status == .unknown && store.agents.first?.statusDetail == "No recent report")
        #expect(terminal.focusCount == 0)
        _ = await store.execute(.init(command: "agents.remove", agentID: agent.id))
        let late = await store.execute(.init(command: "agents.codex-event", agentID: agent.id,
                                             codexEvent: event("Stop", at: 401)))
        #expect(late.error?.code == "agent_not_found" && registry.isAlive(terminal.id))
    }

    @MainActor @Test func processExitRemovesAgentWithoutClosingTerminalOrPolling() async throws {
        let process = Process(), input = Pipe()
        process.executableURL = URL(fileURLWithPath: "/bin/cat")
        process.standardInput = input
        process.standardOutput = FileHandle.nullDevice
        try process.run()
        defer { if process.isRunning { process.terminate() } }
        let registry = GusttyTerminalRegistry(), terminal = Terminal()
        registry.register(terminal)
        let store = GusttyAgentStore(terminals: registry)
        let result = await store.execute(.init(command: "agents.register-codex", terminalID: terminal.id,
                                               name: "Codex", processID: process.processIdentifier))
        let agent = try #require(result.agent)
        let now = Date().timeIntervalSince1970
        _ = await store.execute(.init(command: "agents.codex-event", agentID: agent.id,
                                      codexEvent: event("UserPromptSubmit", at: now)))
        _ = await store.execute(.init(command: "agents.codex-event", agentID: agent.id,
                                      codexEvent: event("PermissionRequest", at: now + 0.01)))
        #expect(store.toasts.count == 1)
        let removed = XCTestExpectation(description: "Exited Codex removed")
        let observation = store.$agents.dropFirst().sink { if $0.isEmpty { removed.fulfill() } }
        try input.fileHandleForWriting.close()
        let waited = await XCTWaiter.fulfillment(of: [removed], timeout: 3)
        #expect(waited == .completed)
        withExtendedLifetime(observation) {}
        #expect(store.toasts.isEmpty)
        #expect(registry.isAlive(terminal.id) && terminal.focusCount == 0)
        let late = await store.execute(.init(command: "agents.codex-event", agentID: agent.id,
                                             codexEvent: event("Stop", at: Date().timeIntervalSince1970)))
        #expect(late.error?.code == "agent_not_found")
    }

    @MainActor @Test func asyncHooksShareQuietCompletionAndDeduplicatedAttention() async throws {
        let registry = GusttyTerminalRegistry(), terminal = Terminal()
        registry.register(terminal)
        var clock: TimeInterval = 100
        let store = GusttyAgentStore(terminals: registry, now: { clock })
        store.configureNotifications(.init(done: .off))
        let result = await store.execute(.init(command: "agents.register-codex", terminalID: terminal.id,
                                               name: "Codex", processID: ProcessInfo.processInfo.processIdentifier))
        let agent = try #require(result.agent)
        let events = [event("UserPromptSubmit", at: 100),
                      event("PreToolUse", at: 101, tool: "request_user_input_async", toolID: "question"),
                      event("PostToolUse", at: 102, tool: "request_user_input_async", toolID: "question"),
                      event("PreModelRequest", at: 103), event("Stop", at: 104)]
        var toastID: UUID?
        for report in events {
            clock = report.emittedAt
            let response = await store.execute(.init(command: "agents.codex-event", agentID: agent.id, codexEvent: report))
            #expect(response.ok)
            if clock > 100 {
                if toastID == nil { toastID = try #require(store.toasts.first?.id) }
                #expect(store.toasts.count == 1 && store.toasts.first?.id == toastID)
            }
        }
        for report in [event("UserPromptSubmit", at: 105), event("Stop", at: 106)] {
            clock = report.emittedAt
            _ = await store.execute(.init(command: "agents.codex-event", agentID: agent.id, codexEvent: report))
            #expect(store.toasts.isEmpty)
        }
        #expect(store.agents.first?.hasUnseenCompletion == true && terminal.focusCount == 0)
        _ = await store.execute(.init(command: "agents.remove", agentID: agent.id))
    }
}
