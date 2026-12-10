import Foundation
import Testing
@testable import Ghostty

struct GusttyClaudeSideQuestionTests {
    private let session = "c1391d89-86f0-4ef0-8fd8-a9ea9ce11bd7"

    private func hook(_ name: String, prompt: String = "main", fields: [String: Any] = [:]) -> [String: Any] {
        fields.merging(["hook_event_name": name, "session_id": session, "prompt_id": prompt]) { _, value in value }
    }

    @discardableResult
    private func deliver(_ hook: [String: Any], to state: inout GusttyClaudeState, at time: TimeInterval) throws -> Bool {
        let data = try JSONSerialization.data(withJSONObject: hook)
        guard let event = try GusttyClaudeEvent.decodeHook(data, now: time) else { return false }
        return state.apply(event, now: time)
    }

    @Test func mainContinuesAfterAnOverlappingSideAnswer() throws {
        // Claude Code 2.1.336: /btw emits SubagentStop with the main prompt ID
        // when it overlaps a main turn. It emits no UserPromptSubmit or
        // SubagentStart of its own. The main Stop retains its original ID.
        var state = GusttyClaudeState()
        #expect(try deliver(hook("SessionStart", fields: ["source": "startup"]), to: &state, at: 100))
        #expect(try deliver(hook("UserPromptSubmit"), to: &state, at: 101))
        let side = hook("SubagentStop", fields: ["agent_id": "side", "agent_type": "", "stop_hook_active": false])
        #expect(try !deliver(side, to: &state, at: 102))
        #expect(state.status == .working && state.lastEvent == 101)
        #expect(state.sessionID == session && state.promptID == "main")
        #expect(try deliver(hook("Stop"), to: &state, at: 103))
        #expect(state.status == .done)

        // A fresh main prompt after dismissing the overlay still tracks tools
        // and completion normally.
        #expect(try deliver(hook("UserPromptSubmit", prompt: "next"), to: &state, at: 104))
        #expect(state.status == .working)
        let question = ["tool_name": "AskUserQuestion", "tool_use_id": "question"]
        #expect(try deliver(hook("PreToolUse", prompt: "next", fields: question), to: &state, at: 105))
        #expect(state.status == .blocked)
        #expect(try deliver(hook("PostToolUse", prompt: "next", fields: question), to: &state, at: 106))
        #expect(state.status == .working)
        #expect(try deliver(hook("Stop", prompt: "next"), to: &state, at: 107))
        #expect(state.status == .done && state.promptID == "next")
    }

    @Test(arguments: ["", "custom-agent"])
    func idleSideAnswerDoesNotReplaceMainIdentity(agentType: String) throws {
        // When main is idle, /btw can report a different prompt ID without a
        // UserPromptSubmit. agent_type is empty or the session's --agent name.
        var state = GusttyClaudeState()
        #expect(try deliver(hook("UserPromptSubmit"), to: &state, at: 100))
        #expect(try deliver(hook("Stop"), to: &state, at: 101))
        let side = hook("SubagentStop", prompt: "side-prompt", fields: ["agent_id": "side", "agent_type": agentType])
        #expect(try !deliver(side, to: &state, at: 102))
        #expect(state.status == .done && state.detail == nil && state.lastEvent == 101)
        #expect(state.sessionID == session && state.promptID == "main")
        #expect(try deliver(hook("UserPromptSubmit", prompt: "next"), to: &state, at: 103))
        #expect(state.status == .working && state.promptID == "next")
    }

    @Test(arguments: ["PermissionRequest", "StopFailure"])
    func sideAnswerCannotClearMainWaitOrFailure(mainEvent: String) throws {
        var state = GusttyClaudeState()
        #expect(try deliver(hook("UserPromptSubmit"), to: &state, at: 100))
        #expect(try deliver(hook(mainEvent), to: &state, at: 101))
        let side = hook("SubagentStop", fields: ["agent_id": "side", "agent_type": ""])
        #expect(try !deliver(side, to: &state, at: 102))
        #expect(state.status == (mainEvent == "PermissionRequest" ? .blocked : .unknown))
        #expect(state.detail == (mainEvent == "PermissionRequest" ? "Needs input" : "Response did not complete"))
        #expect(state.lastEvent == 101 && state.promptID == "main")
    }

    @Test func subagentToolsSharingMainPromptCannotAnswerItsQuestion() throws {
        var state = GusttyClaudeState()
        let question = ["tool_name": "AskUserQuestion", "tool_use_id": "question"]
        #expect(try deliver(hook("UserPromptSubmit"), to: &state, at: 100))
        #expect(try deliver(hook("PreToolUse", fields: question), to: &state, at: 101))
        for name in ["PreToolUse", "PostToolUse", "PostToolBatch", "Stop", "StopFailure"] {
            let child = hook(name, fields: ["agent_id": "child", "tool_name": "Bash", "tool_use_id": "other"])
            #expect(try !deliver(child, to: &state, at: 102))
        }
        #expect(state.status == .blocked && state.lastEvent == 101)
        #expect(try deliver(hook("PostToolUse", fields: question), to: &state, at: 103))
        #expect(state.status == .working)
        #expect(try deliver(hook("Stop"), to: &state, at: 104))
        #expect(state.status == .done)
    }
}
