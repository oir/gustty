import Foundation
import Testing
@testable import Ghostty

struct GusttyAgentResumeTests {
    private let sessionID = "01234567-89ab-4cde-8fab-0123456789ab"

    @Test func codexResumesExactHistoryWithoutReplayingPromptOrWorktreeCreation() throws {
        let context = try #require(GusttyAgentResume.Context.capture(
            provider: .codex, arguments: ["--worktree", "-C", "/tmp/project", "-m", "example",
                                         "-c", "model_reasoning_effort=\"high\"", "private original prompt"],
            directory: "/tmp/start", environment: ["CODEX_HOME": "/tmp/custom-codex", "SECRET": "not persisted"]))
        let session = GusttyAgentResume(context: context, sessionID: sessionID)
        #expect(session.isValid)
        #expect(context.workingDirectory == "/tmp/project")
        #expect(context.configurationDirectory == "/tmp/custom-codex")
        #expect(session.arguments == ["--model", "example", "--config", "model_reasoning_effort=\"high\"", "resume", sessionID])
        let json = String(data: try JSONEncoder().encode(session), encoding: .utf8)!
        #expect(!json.contains("private original prompt") && !json.contains("not persisted"))
        #expect(try JSONDecoder().decode(GusttyAgentResume.self, from: Data(json.utf8)) == session)
    }

    @Test func claudeReplacesPickerContinueAndForkWithExactResume() throws {
        let context = try #require(GusttyAgentResume.Context.capture(
            provider: .claude, arguments: ["--continue", "--fork-session", "--resume", "old-session",
                                          "--model=example", "--effort", "high", "private prompt"],
            directory: "/tmp/project", environment: ["CLAUDE_CONFIG_DIR": "/tmp/custom-claude"]))
        #expect(context.isValid)
        #expect(context.configurationDirectory == "/tmp/custom-claude")
        #expect(GusttyAgentResume(context: context, sessionID: sessionID).arguments ==
                ["--model", "example", "--effort", "high", "--resume", sessionID])
    }

    @Test func unsupportedSettingsDoNotSilentlyChangeLaunchIntent() {
        for (provider, arguments) in [
            (GusttyAgentResume.Provider.codex, ["-c", "mcp_servers.custom.env.TOKEN=secret"]),
            (.codex, ["--dangerously-bypass-approvals-and-sandbox"]),
            (.codex, ["--config", "hooks.SessionStart=[]"]),
            (.codex, ["--model"]), (.codex, ["--model=--option"]), (.codex, ["--new-unknown-option"]),
            (.claude, ["--settings", "/tmp/custom.json"]),
            (.claude, ["--mcp-config", "/tmp/mcp.json"]),
            (.claude, ["--add-dir", "/tmp/a", "/tmp/b"])
        ] {
            #expect(GusttyAgentResume.Context.capture(provider: provider, arguments: arguments,
                                                       directory: "/tmp/project", environment: [:]) == nil)
        }
    }

    @Test func pathsAreAbsoluteAndInvalidArchivedOptionsAreRejected() throws {
        let context = try #require(GusttyAgentResume.Context.capture(
            provider: .codex, arguments: ["--cd=../project", "--add-dir", "../shared"], directory: "/tmp/start", environment: [:]))
        #expect(context.workingDirectory == "/tmp/project")
        #expect(context.options == ["--add-dir", "/tmp/shared"] && context.isValid)
        #expect(!GusttyAgentResume(context: context, sessionID: "--last").isValid)
        #expect(!GusttyAgentResume.Context(provider: .codex, workingDirectory: "relative", options: [], configurationDirectory: nil).isValid)
        #expect(!GusttyAgentResume.Context(provider: .codex, workingDirectory: "/tmp", options: ["private prompt"], configurationDirectory: nil).isValid)
        #expect(!GusttyAgentResume.Context(provider: .codex, workingDirectory: "/tmp", options: ["--last"], configurationDirectory: nil).isValid)
        #expect(GusttyAgentResume.Context.capture(provider: .codex, arguments: [], directory: "/tmp",
                                                   environment: ["CODEX_HOME": "relative"]) == nil)
    }

    @Test func resumeQueueRejectsDuplicatesWrongPaneAndSecondLauncherButAllowsRetries() throws {
        let context = GusttyAgentResume.Context(provider: .codex, workingDirectory: "/tmp", options: [], configurationDirectory: nil)
        let session = GusttyAgentResume(context: context, sessionID: sessionID)
        let pane = UUID(), other = UUID()
        var queue = GusttyAgentResumeQueue()
        let pending = queue.enqueue(session, terminalID: pane)
        let token = try #require(pending)
        #expect(queue.enqueue(session, terminalID: other) == nil)
        #expect(queue.claim(token, terminalID: other, processID: 42) == nil)
        #expect(queue.claim(token, terminalID: pane, processID: 42) == session)
        #expect(queue.claim(token, terminalID: pane, processID: 42) == session)
        #expect(queue.claim(token, terminalID: pane, processID: 43) == nil)
        // Preserve the reference across saves while the provider starts up.
        #expect(queue.session(for: pane) == session)
        queue.remove(terminalID: pane)
        #expect(queue.session(for: pane) == nil)
        #expect(queue.enqueue(session, terminalID: other) != nil)
    }

    @Test func oldControlMessagesRemainReadableAndHookCwdIsMetadataOnly() throws {
        let request = try JSONDecoder().decode(GusttyControlRequest.self, from: Data(#"{"version":1,"command":"agents.list"}"#.utf8))
        #expect(request.resumeContext == nil && request.resumeToken == nil)
        let payload = Data(#"{"hook_event_name":"SessionStart","session_id":"01234567-89ab-4cde-8fab-0123456789ab","cwd":"/tmp/project","prompt":"private","transcript_path":"private"}"#.utf8)
        let codex = try #require(try GusttyCodexEvent.decodeHook(payload, now: 10))
        let claude = try #require(try GusttyClaudeEvent.decodeHook(payload, now: 10))
        #expect(codex.workingDirectory == "/tmp/project" && claude.workingDirectory == "/tmp/project")
        #expect(String(data: try JSONEncoder().encode(codex), encoding: .utf8)?.contains("private") == false)
        #expect(String(data: try JSONEncoder().encode(claude), encoding: .utf8)?.contains("private") == false)
    }

    @Test func missingOrUnrecognizedStatusDoesNotDiscardSavedConversation() throws {
        let session = GusttyAgentResume(context: .init(provider: .codex, workingDirectory: "/tmp", options: [], configurationDirectory: nil),
                                        sessionID: sessionID)
        var json = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(session)) as? [String: Any])
        #expect(json["lastStatus"] == nil, "Old archives had only launch context and session ID")
        for status in [NSNull(), "future-status", ["unexpected": true]] as [Any] {
            json["lastStatus"] = status
            let decoded = try JSONDecoder().decode(GusttyAgentResume.self, from: JSONSerialization.data(withJSONObject: json))
            #expect(decoded == session && decoded.isValid)
        }
    }

    @Test func onlyUnusedCodexInvocationsCanRelaunchWithoutHistory() throws {
        for arguments in [[], ["--model", "example", "-C", "../project"], ["--no-alt-screen", "--"]] {
            let context = try #require(GusttyAgentResume.Context.capture(
                provider: .codex, arguments: arguments, directory: "/tmp/start", environment: [:]))
            #expect(context.canRelaunchWithoutSession && context.isValid)
        }
        for arguments in [["resume", sessionID], ["resume", "--last"], ["fork", sessionID],
                          ["private prompt"], ["--", "private prompt"], ["--worktree"], ["--all"]] {
            let context = try #require(GusttyAgentResume.Context.capture(
                provider: .codex, arguments: arguments, directory: "/tmp/start", environment: [:]))
            #expect(!context.canRelaunchWithoutSession, "A prompt or history selector must not become a blank session")
            #expect(GusttyAgentResume(context: context, sessionID: sessionID).isValid)
        }
        let claude = try #require(GusttyAgentResume.Context.capture(
            provider: .claude, arguments: [], directory: "/tmp", environment: [:]))
        #expect(!claude.canRelaunchWithoutSession)
    }

    @Test func unusedLaunchesRoundTripAndDoNotCollapsePanesInTheSameDirectory() throws {
        let context = try #require(GusttyAgentResume.Context.capture(
            provider: .codex, arguments: ["--model", "example"], directory: "/tmp/project", environment: [:]))
        let first = GusttyAgentResume(context: context, launchID: UUID())
        let second = GusttyAgentResume(context: context, launchID: UUID())
        #expect(first.isValid && first.sessionID == nil && first.lastStatus == nil)
        #expect(first.arguments == ["--model", "example"])
        #expect(first.restoredState.status == .unknown && first.restoredState.detail == "Restored")
        let saved = try JSONEncoder().encode(first)
        #expect(try JSONDecoder().decode(GusttyAgentResume.self, from: saved) == first)
        var queue = GusttyAgentResumeQueue()
        #expect(queue.enqueue(first, terminalID: UUID()) != nil)
        #expect(queue.enqueue(second, terminalID: UUID()) != nil)
        #expect(queue.enqueue(first, terminalID: UUID()) == nil, "Duplicate archives must not launch the same pane twice")
    }

    @Test func oldArchivesStillResumeHistoryAndAmbiguousLaunchesAreRejected() throws {
        let context = try #require(GusttyAgentResume.Context.capture(
            provider: .codex, arguments: [], directory: "/tmp", environment: [:]))
        var oldContext = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(context)) as? [String: Any])
        oldContext.removeValue(forKey: "canRelaunchWithoutSession")
        let old = try JSONDecoder().decode(GusttyAgentResume.self, from: JSONSerialization.data(withJSONObject: [
            "context": oldContext, "sessionID": sessionID
        ]))
        #expect(old.isValid && !old.context.canRelaunchWithoutSession)
        #expect(old.arguments == ["resume", sessionID])
        #expect(!GusttyAgentResume(context: old.context, launchID: UUID()).isValid)
        var json = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(
            GusttyAgentResume(context: context, launchID: UUID()))) as? [String: Any])
        json["sessionID"] = sessionID
        let ambiguous = try JSONDecoder().decode(GusttyAgentResume.self, from: JSONSerialization.data(withJSONObject: json))
        #expect(!ambiguous.isValid)
        json.removeValue(forKey: "launchID")
        json.removeValue(forKey: "sessionID")
        #expect(try !JSONDecoder().decode(GusttyAgentResume.self, from: JSONSerialization.data(withJSONObject: json)).isValid)
    }
}
