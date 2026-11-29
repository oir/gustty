import Combine
import Foundation
import Testing
import XCTest
@testable import Ghostty

struct GusttyClaudeTests {
    @Test func parallelToolReportsDoNotHideDelayedQuestionsOrPermissions() {
        var state = GusttyClaudeState()
        _ = state.apply(event("UserPromptSubmit", at: 100), now: 100)
        _ = state.apply(event("PreToolUse", at: 104, tool: "Bash", toolID: "other"), now: 104)
        #expect(state.apply(event("PreToolUse", at: 102, tool: "AskUserQuestion", toolID: "question"), now: 104) == true)
        #expect(state.status == .blocked && state.lastEvent == 104)
        #expect(state.apply(event("PreToolUse", at: 102, tool: "AskUserQuestion", toolID: "question"), now: 104) == false)
        #expect(state.apply(event("PermissionRequest", at: 103), now: 104) == true)
        _ = state.apply(event("PostToolUse", at: 105, toolID: "question"), now: 105)
        #expect(state.status == .blocked)
        _ = state.apply(event("PostToolBatch", at: 106), now: 106)
        #expect(state.status == .working)
        _ = state.apply(event("Stop", at: 108), now: 108)
        #expect(state.apply(event("PreToolUse", at: 107, tool: "AskUserQuestion", toolID: "late"), now: 108) == false)
        #expect(state.status == .done)
        #expect(state.apply(event("PreToolUse", at: 109, tool: "Bash", toolID: "continuation"), now: 109) == true)
        #expect(state.status == .working)
    }

    @Test func batchBoundariesResolveOnlyEarlierWaitsRegardlessOfArrivalOrder() {
        var state = GusttyClaudeState()
        _ = state.apply(event("UserPromptSubmit", at: 100), now: 100)
        _ = state.apply(event("PostToolUse", at: 103, toolID: "question"), now: 103)
        #expect(state.apply(event("PreToolUse", at: 102, tool: "AskUserQuestion", toolID: "question"), now: 103) == false)
        _ = state.apply(event("PostToolBatch", at: 105), now: 105)
        #expect(state.apply(event("PermissionRequest", at: 104), now: 105) == false)
        #expect(state.apply(event("PreToolUse", at: 104, tool: "AskUserQuestion", toolID: "old"), now: 105) == false)
        #expect(state.status == .working)
        _ = state.apply(event("PreToolUse", at: 107, tool: "AskUserQuestion", toolID: "next"), now: 107)
        #expect(state.apply(event("PostToolBatch", at: 106), now: 107) == true)
        #expect(state.status == .blocked, "An older batch completion cannot answer a newer question")
        _ = state.apply(event("PermissionRequest", at: 109), now: 109)
        #expect(state.apply(event("PostToolBatch", at: 108), now: 109) == true)
        #expect(state.status == .blocked, "The newer permission request remains pending")
        _ = state.apply(event("PostToolBatch", at: 110), now: 110)
        #expect(state.status == .working)
        _ = state.apply(event("UserPromptSubmit", at: 111, prompt: "next-prompt"), now: 111)
        #expect(state.apply(event("PermissionRequest", at: 110.5, prompt: "next-prompt"), now: 111) == false)
    }

    private func event(_ name: String, at time: Double, prompt: String = "prompt-1", tool: String? = nil,
                       toolID: String? = nil) -> GusttyClaudeEvent {
        .init(name: name, sessionID: "session-1", promptID: prompt, toolName: tool, toolID: toolID, emittedAt: time)
    }

    @Test func questionWaitsForItsOwnResultAndCompletionIsExplicit() {
        var state = GusttyClaudeState()
        #expect(state.apply(event("UserPromptSubmit", at: 100), now: 100) == true)
        #expect(state.status == .working)
        #expect(state.apply(event("PreToolUse", at: 101, tool: "AskUserQuestion", toolID: "question"), now: 101) == true)
        #expect(state.status == .blocked)
        #expect(state.apply(event("PostToolUse", at: 102, tool: "Bash", toolID: "other"), now: 102) == true)
        #expect(state.status == .blocked)
        #expect(state.apply(event("UserPromptSubmit", at: 103), now: 103) == false, "Duplicate prompts must not acknowledge input")
        #expect(state.apply(event("Stop", at: 104), now: 104) == true)
        #expect(state.status == .blocked)
        #expect(state.apply(event("PostToolUse", at: 105, tool: "AskUserQuestion", toolID: "question"), now: 105) == true)
        #expect(state.status == .working)
        #expect(state.apply(event("Stop", at: 106), now: 106) == true)
        #expect(state.status == .done)
        #expect(state.apply(event("PostToolUse", at: 107, tool: "Bash", toolID: "late"), now: 107) == false)
        // A Stop hook can continue the same prompt; actual new work supersedes Done.
        #expect(state.apply(event("PreToolUse", at: 108, tool: "Bash", toolID: "continued"), now: 108) == true)
        #expect(state.status == .working)
    }

    @Test func permissionWaitSurvivesParallelToolsUntilBatchCompletes() {
        var state = GusttyClaudeState()
        _ = state.apply(event("UserPromptSubmit", at: 100), now: 100)
        _ = state.apply(event("PermissionRequest", at: 101), now: 101)
        _ = state.apply(event("PostToolUse", at: 102, tool: "Bash", toolID: "other"), now: 102)
        #expect(state.status == .blocked)
        _ = state.apply(event("PreToolUse", at: 103, tool: "Read", toolID: "parallel"), now: 103)
        #expect(state.status == .blocked)
        _ = state.apply(event("PostToolBatch", at: 104), now: 104)
        #expect(state.status == .working)
        _ = state.apply(event("Stop", at: 105), now: 105)
        #expect(state.status == .done)
    }

    @Test func planApprovalFailuresInterruptsAndNotifications() {
        var state = GusttyClaudeState()
        _ = state.apply(event("UserPromptSubmit", at: 100), now: 100)
        _ = state.apply(event("PreToolUse", at: 101, tool: "ExitPlanMode", toolID: "plan"), now: 101)
        #expect(state.status == .blocked)
        _ = state.apply(event("PostToolUseFailure", at: 102, tool: "ExitPlanMode", toolID: "plan"), now: 102)
        #expect(state.status == .working)
        var notification = event("Notification", at: 103)
        notification.notificationType = "idle_prompt"
        #expect(state.apply(notification, now: 103) == false)
        notification.notificationType = "permission_prompt"
        #expect(state.apply(notification, now: 103) == true)
        #expect(state.status == .blocked)
        var interrupted = event("PostToolUseFailure", at: 104, tool: "Bash", toolID: "tool")
        interrupted.isInterrupt = true
        #expect(state.apply(interrupted, now: 104) == true)
        #expect(state.status == .unknown && state.detail == "Interrupted")
        _ = state.apply(event("UserPromptSubmit", at: 105, prompt: "prompt-2"), now: 105)
        _ = state.apply(event("StopFailure", at: 106, prompt: "prompt-2"), now: 106)
        #expect(state.status == .unknown && state.detail == "Response did not complete")
    }

    @Test func staleMissingForeignAndPreviousPromptEventsAreRejected() {
        var state = GusttyClaudeState()
        #expect(state.apply(event("Stop", at: 100), now: 100) == false)
        var missing = event("UserPromptSubmit", at: 100)
        missing.promptID = nil
        #expect(state.apply(missing, now: 100) == false)
        #expect(state.status == .unknown)
        _ = state.apply(event("UserPromptSubmit", at: 101), now: 101)
        _ = state.apply(event("UserPromptSubmit", at: 102, prompt: "prompt-2"), now: 102)
        #expect(state.apply(event("Stop", at: 103), now: 103) == false)
        #expect(state.apply(event("PreToolUse", at: 104, prompt: "prompt-2", tool: "AskUserQuestion"), now: 104) == false)
        let foreign = GusttyClaudeEvent(name: "Stop", sessionID: "other", promptID: "prompt-2", emittedAt: 104)
        #expect(state.apply(foreign, now: 104) == false)
        state.expire(now: 402)
        #expect(state.status == .unknown && state.detail == "No recent report")
        #expect(state.apply(event("Stop", at: 105, prompt: "prompt-2"), now: 402) == false)
        #expect(state.apply(event("Stop", at: 500, prompt: "prompt-2"), now: 402) == false)
        #expect(state.apply(event("Stop", at: .nan, prompt: "prompt-2"), now: 402) == false)
    }

    @Test func sessionClearRebindsButNestedSessionCannotTakeOver() {
        var state = GusttyClaudeState()
        _ = state.apply(event("SessionStart", at: 100), now: 100)
        #expect(state.status == .unknown && state.detail == "Ready")
        _ = state.apply(event("UserPromptSubmit", at: 101), now: 101)
        let nested = GusttyClaudeEvent(name: "SessionStart", sessionID: "nested", source: "startup", emittedAt: 102)
        #expect(state.apply(nested, now: 102) == false)
        _ = state.apply(event("SessionEnd", at: 103), now: 103)
        #expect(state.apply(event("PreToolUse", at: 104, tool: "Bash", toolID: "late"), now: 104) == false)
        let clear = GusttyClaudeEvent(name: "SessionStart", sessionID: "cleared", source: "clear", emittedAt: 105)
        #expect(state.apply(clear, now: 105) == true)
        #expect(state.sessionID == "cleared" && state.promptID == nil && state.detail == "Ready")
        #expect(state.apply(event("Stop", at: 106), now: 106) == false)
    }

    @Test func decoderAndSocketPayloadRetainOnlyMetadata() throws {
        var payload: [String: Any] = ["hook_event_name": "PreToolUse", "session_id": "session", "prompt_id": "prompt",
                                     "tool_name": "AskUserQuestion", "tool_use_id": "question",
                                     "prompt": "private prompt", "last_assistant_message": "private response",
                                     "transcript_path": "/private/path", "error": "private error",
                                     "tool_input": ["questions": ["private question"]]]
        let decoded = try #require(try GusttyClaudeEvent.decodeHook(JSONSerialization.data(withJSONObject: payload), now: 1))
        let request = GusttyControlRequest(command: "agents.claude-event", agentID: UUID(), claudeEvent: decoded)
        let data = try JSONEncoder().encode(request)
        let encoded = try #require(String(data: data, encoding: .utf8))
        #expect(!encoded.contains("private") && !encoded.contains("transcript") && !encoded.contains("questions"))
        #expect(try JSONDecoder().decode(GusttyControlRequest.self, from: data).claudeEvent?.toolID == "question")
        payload["agent_id"] = "child"
        #expect(try GusttyClaudeEvent.decodeHook(JSONSerialization.data(withJSONObject: payload), now: 1) == nil)
        payload.removeValue(forKey: "agent_id")
        payload["hook_event_name"] = "Notification"
        payload["notification_type"] = "idle_prompt"
        #expect(try GusttyClaudeEvent.decodeHook(JSONSerialization.data(withJSONObject: payload), now: 1) == nil)
        payload["hook_event_name"] = "FutureEvent"
        #expect(try GusttyClaudeEvent.decodeHook(JSONSerialization.data(withJSONObject: payload), now: 1) == nil)
        #expect(throws: (any Error).self) { try GusttyClaudeEvent.decodeHook(Data("invalid".utf8), now: 1) }
    }

    @Test func automaticLaunchRecognizesInteractiveArgumentsWithoutCapturingOtherCommands() {
        let interactive: [[String]] = [
            [], ["hello"], ["--continue"], ["-c"], ["--resume"], ["-r"],
            ["--resume", "auth"], ["--resume=auth"], ["-rsession"], ["--resume", "session", "--fork-session"],
            ["--model", "auth", "hello"], ["--model=haiku", "hello"], ["--name", "auth"], ["-nName"],
            ["--debug", "--continue"], ["-dapi", "--continue"], ["--worktree", "auth", "--continue"],
            ["--allowedTools", "Bash", "Edit", "--model", "auth", "hello"],
            ["--tools=AskUserQuestion", "Bash", "--continue"], ["--tools", "", "--continue"],
            ["--plugin-dir", "/tmp/auth", "/tmp/mcp", "--continue"],
            ["--", "--help"], ["--", "--settings={}"], ["--", "auth"]
        ]
        for arguments in interactive {
            #expect(GusttyClaudeCLI.isInteractiveInvocation(arguments), "\(arguments)")
        }
        let passthrough: [[String]] = [
            ["--version"], ["-v"], ["--help"], ["-h"], ["--resume", "session", "--help"],
            ["--settings", "{}"], ["--settings={}"], ["-p", "hello"], ["-phello"], ["--print"],
            ["--brief"], ["--bare"], ["--safe-mode"], ["--bg"], ["--background"],
            ["--cloud", "task"], ["--remote-control"], ["--remote=socket"], ["--desktop"], ["--tmux"],
            ["--new-unknown-option"], ["--model"], ["--model", "--print"], ["--tools"],
            ["auth", "status"], ["--model", "haiku", "auth", "status"], ["doctor"], ["mcp", "list"],
            ["update"], ["upgrade"], ["install"], ["setup-token"], ["auto-mode", "defaults"],
            ["agents", "--json"], ["attach", "session"], ["logs", "session"], ["respawn"], ["stop"],
            ["kill"], ["rm"], ["purge"], ["gateway"], ["ultrareview"], ["plugin", "list"], ["plugins"],
            ["import"], ["daemon"], ["rc"], ["remote-control"], ["help"]
        ]
        for arguments in passthrough {
            #expect(!GusttyClaudeCLI.isInteractiveInvocation(arguments), "\(arguments)")
        }
    }

    @Test func automaticTrackingRequiresAnEligibleForegroundTerminal() {
        let environment = ["GUSTTY_TERMINAL_ID": UUID().uuidString]
        #expect(GusttyClaudeCLI.shouldTrackAutomatically([], environment: environment, foregroundTTY: true))
        #expect(!GusttyClaudeCLI.shouldTrackAutomatically([], environment: environment, foregroundTTY: false))
        #expect(!GusttyClaudeCLI.shouldTrackAutomatically([], environment: [:], foregroundTTY: true))
        for (key, value) in [("GUSTTY_TERMINAL_ID", "invalid"), ("GUSTTY_DISABLE_CLAUDE_INTEGRATION", "1"),
                             ("GUSTTY_AGENT_ID", UUID().uuidString), ("CLAUDECODE", "1"), ("CODEX_THREAD_ID", "nested")] {
            var changed = environment
            changed[key] = value
            #expect(!GusttyClaudeCLI.shouldTrackAutomatically([], environment: changed, foregroundTTY: true))
        }
        #expect(!GusttyClaudeCLI.shouldTrackAutomatically(["--print", "hello"], environment: environment, foregroundTTY: true))
    }

    @Test func launchSettingsAreSessionScopedAndVersionChecked() throws {
        let path = "/tmp/Some 'App' $(literal)/ghostty"
        let args = try GusttyClaudeCLI.launchArguments(executable: path, forwarded: ["--model", "test-model", ""])
        #expect(args.first == "--settings" && Array(args.suffix(3)) == ["--model", "test-model", ""])
        let settings = try #require(try JSONSerialization.jsonObject(with: Data(args[1].utf8)) as? [String: Any])
        #expect(Set(settings.keys) == ["hooks"])
        let hooks = try #require(settings["hooks"] as? [String: [[String: Any]]])
        #expect(Set(hooks.keys) == Set(GusttyClaudeEvent.names))
        for entries in hooks.values {
            let commands = try #require(entries.first?["hooks"] as? [[String: Any]])
            #expect(commands.first?["command"] as? String == GusttyProviderCLI.shellQuote(path) + " +gustty agents claude-hook")
            #expect(commands.first?["type"] as? String == "command")
            #expect(commands.first?["timeout"] as? Int == 2)
        }
        #expect(hooks["Notification"]?.first?["matcher"] as? String == "^permission_prompt$")
        #expect(!args.joined().contains("dangerously") && !args.joined().contains("disableAllHooks"))
        #expect(GusttyClaudeCLI.supportsVersion("2.1.323 (Claude Code)\n"))
        #expect(GusttyClaudeCLI.supportsVersion("3.0.0 (Claude Code)"))
        #expect(!GusttyClaudeCLI.supportsVersion("2.1.322 (Claude Code)"))
        #expect(!GusttyClaudeCLI.supportsVersion("2.1.323-preview (Claude Code)"))
        for flag in ["--settings={}", "--background", "--bg", "--bare", "--safe-mode", "-p", "-phello", "--brief"] {
            #expect(throws: (any Error).self) { try GusttyClaudeCLI.launchArguments(executable: path, forwarded: [flag]) }
        }
        for literal in ["--settings={}", "--print", "auth"] {
            let args = try GusttyClaudeCLI.launchArguments(executable: path, forwarded: ["--", literal])
            #expect(Array(args.suffix(2)) == ["--", literal])
        }
    }

    @MainActor private final class Terminal: GusttyTerminalHandle {
        let id = UUID(), ownerID = UUID(), windowID = UUID()
        var isAlive = true
        var focusCount = 0
        var info: GusttyTerminalInfo? {
            .init(id: id, tabID: ownerID, title: "Agent", tabTitle: "Tab", workingDirectory: nil,
                  isFocused: false, windowID: windowID)
        }
        func focus() async -> Bool { focusCount += 1; return true }
    }

    @MainActor @Test func providersCoexistAndRejectEachOthersEvents() async throws {
        let registry = GusttyTerminalRegistry(), claude = Terminal(), codex = Terminal()
        registry.register(claude)
        registry.register(codex)
        var clock: TimeInterval = 100
        let store = GusttyAgentStore(terminals: registry, now: { clock })
        let pid = ProcessInfo.processInfo.processIdentifier
        let first = await store.execute(.init(command: "agents.register-claude", terminalID: claude.id, name: "Claude Code", processID: pid))
        let second = await store.execute(.init(command: "agents.register-codex", terminalID: codex.id, name: "Codex", processID: pid))
        let a = try #require(first.agent), b = try #require(second.agent)
        #expect(a.source == "claude" && a.sourceLabel == "Claude Code" && b.sourceLabel == "Codex")
        let codexEvent = GusttyCodexEvent(name: "UserPromptSubmit", sessionID: "codex", turnID: "turn", emittedAt: clock)
        let wrongCodex = await store.execute(.init(command: "agents.codex-event", agentID: a.id, codexEvent: codexEvent))
        let wrongClaude = await store.execute(.init(command: "agents.claude-event", agentID: b.id, claudeEvent: event("UserPromptSubmit", at: clock)))
        #expect(wrongCodex.error?.code == "agent_not_found" && wrongClaude.error?.code == "agent_not_found")
        let fixture = await store.execute(.init(command: "agents.report", agentID: a.id, status: "done"))
        #expect(fixture.error?.code == "provider_managed")
        _ = await store.execute(.init(command: "agents.codex-event", agentID: b.id, codexEvent: codexEvent))
        for e in [event("UserPromptSubmit", at: 100), event("PermissionRequest", at: 101), event("PermissionRequest", at: 102)] {
            clock = e.emittedAt
            let result = await store.execute(.init(command: "agents.claude-event", agentID: a.id, claudeEvent: e))
            #expect(result.ok)
        }
        #expect(store.toasts.count == 1 && store.toasts.first?.agentID == a.id)
        #expect(store.agents.first { $0.id == b.id }?.status == .working)
        for e in [event("PostToolBatch", at: 103), event("Stop", at: 104)] {
            clock = e.emittedAt
            _ = await store.execute(.init(command: "agents.claude-event", agentID: a.id, claudeEvent: e))
        }
        #expect(store.toasts.count == 1 && store.toasts.first?.status == .done && store.toasts.first?.agentID == a.id)
        #expect(store.agents.first { $0.id == a.id }?.hasUnseenCompletion == true)
        #expect(claude.focusCount == 0 && codex.focusCount == 0)
        clock = 405
        store.refreshReports()
        #expect(store.agents.first { $0.id == b.id }?.status == .unknown)
        claude.isAlive = false
        _ = await store.execute(.init(command: "agents.list"))
        #expect(store.agents.map(\.id) == [b.id])
        let late = await store.execute(.init(command: "agents.claude-event", agentID: a.id, claudeEvent: event("Stop", at: clock)))
        #expect(late.error?.code == "agent_not_found")
        _ = await store.execute(.init(command: "agents.remove", agentID: b.id))
    }

    @MainActor @Test func processExitRemovesClaudeWithoutSessionEndOrPolling() async throws {
        let process = Process(), input = Pipe()
        process.executableURL = URL(fileURLWithPath: "/bin/cat")
        process.standardInput = input
        process.standardOutput = FileHandle.nullDevice
        try process.run()
        defer { if process.isRunning { process.terminate() } }
        let registry = GusttyTerminalRegistry(), terminal = Terminal()
        registry.register(terminal)
        let store = GusttyAgentStore(terminals: registry)
        let result = await store.execute(.init(command: "agents.register-claude", terminalID: terminal.id,
                                               name: "Claude Code", processID: process.processIdentifier))
        let agent = try #require(result.agent)
        let now = Date().timeIntervalSince1970
        _ = await store.execute(.init(command: "agents.claude-event", agentID: agent.id,
                                      claudeEvent: event("UserPromptSubmit", at: now)))
        _ = await store.execute(.init(command: "agents.claude-event", agentID: agent.id,
                                      claudeEvent: event("PermissionRequest", at: now + 0.01)))
        #expect(store.toasts.count == 1)
        let removed = XCTestExpectation(description: "Exited Claude removed")
        let observation = store.$agents.dropFirst().sink { if $0.isEmpty { removed.fulfill() } }
        try input.fileHandleForWriting.close()
        #expect(await XCTWaiter.fulfillment(of: [removed], timeout: 3) == .completed)
        #expect(store.toasts.isEmpty)
        observation.cancel()
    }
}
