import Foundation

/// Allowlisted metadata only, including cwd for resumption. Never forward prompts, answers, transcript paths, tool
/// input/output, permission suggestions, or API error messages to the app.
struct GusttyClaudeEvent: Codable, Sendable {
    let name: String
    let sessionID: String
    var promptID: String?
    var toolName: String?
    var toolID: String?
    var source: String?
    var notificationType: String?
    var isInterrupt: Bool = false
    var workingDirectory: String?
    let emittedAt: TimeInterval

    // SubagentStop also fires for /btw and internal prompt suggestions. It has
    // no reliable matching /btw start, so it cannot complete the main turn.
    static let names = ["SessionStart", "SessionEnd", "UserPromptSubmit", "PreToolUse", "PermissionRequest",
                        "PostToolUse", "PostToolUseFailure", "PostToolBatch", "Notification", "Stop", "StopFailure"]

    static func validID(_ value: String) -> Bool {
        !value.isEmpty && value.utf8.count <= 256 && value.rangeOfCharacter(from: .controlCharacters) == nil
    }

    static func decodeHook(_ data: Data, now: TimeInterval) throws -> Self? {
        guard let input = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let name = input["hook_event_name"] as? String, names.contains(name),
              let session = input["session_id"] as? String, validID(session) else { return nil }
        if let agent = input["agent_id"] as? String, !agent.isEmpty { return nil }
        let notification = input["notification_type"] as? String
        if name == "Notification", notification != "permission_prompt" { return nil }
        return .init(name: name, sessionID: session, promptID: input["prompt_id"] as? String,
                     toolName: input["tool_name"] as? String, toolID: input["tool_use_id"] as? String,
                     source: input["source"] as? String, notificationType: notification,
                     isInterrupt: input["is_interrupt"] as? Bool == true,
                     workingDirectory: input["cwd"] as? String, emittedAt: now)
    }
}

struct GusttyClaudeState: GusttyAgentState {
    static let staleInterval: TimeInterval = 300
    private(set) var sessionID: String?
    private(set) var promptID: String?
    private(set) var status: GusttyAgentStatus = .unknown
    private(set) var detail: String? = "Waiting for hooks"
    private(set) var lastEvent: TimeInterval = 0
    private var ended = false
    private var sessionEnded = false
    private var waitingTools: [String: TimeInterval] = [:]
    private var permissionPending = false
    private var restored = false
    private var order = GusttyHookOrder()

    init(resuming session: GusttyAgentResume? = nil) {
        guard let session else { return }
        sessionID = session.sessionID
        restored = true
        (status, detail) = session.restoredState
    }

    mutating func apply(_ event: GusttyClaudeEvent, now: TimeInterval) -> Bool {
        let independent = ["PreToolUse", "PostToolUse", "PostToolUseFailure", "PermissionRequest", "Notification", "PostToolBatch"].contains(event.name)
            && !event.isInterrupt
        guard GusttyClaudeEvent.names.contains(event.name), GusttyClaudeEvent.validID(event.sessionID),
              event.emittedAt.isFinite, independent || event.emittedAt > lastEvent,
              now - event.emittedAt < 30, event.emittedAt - now < 5 else { return false }
        if event.name == "SessionStart" {
            // /clear creates a new session within the same foreground process.
            // Other nested sessions must not take over an already bound run.
            guard sessionID == nil || sessionID == event.sessionID || event.source == "clear" else { return false }
            if sessionID != event.sessionID {
                self = Self()
                sessionID = event.sessionID
            }
            sessionEnded = false
            lastEvent = event.emittedAt
            if promptID == nil, !restored { detail = "Ready" }
            return true
        }
        if sessionID == nil, event.name == "UserPromptSubmit" { sessionID = event.sessionID }
        guard sessionID == event.sessionID, !sessionEnded else { return false }
        if event.name == "SessionEnd" {
            status = .unknown
            detail = "Session ended"
            ended = true
            sessionEnded = true
        } else {
            // Prompt identity prevents a late event from an earlier turn from
            // completing a newer one. Missing identity stays unconfirmed.
            guard let prompt = event.promptID, GusttyClaudeEvent.validID(prompt) else { return false }
            if event.name == "UserPromptSubmit" {
                guard promptID != prompt else { return false }
                promptID = prompt
                order = GusttyHookOrder(turnStartedAt: event.emittedAt)
                waitingTools.removeAll()
                permissionPending = false
                ended = false
                status = .working
                detail = nil
            } else {
                guard promptID == prompt, event.emittedAt > order.turnStartedAt else { return false }
                // Another Stop hook can continue the same prompt. A fresh tool
                // start is evidence of that; late tool results are not.
                guard !ended || (event.name == "PreToolUse" && event.emittedAt > lastEvent) else { return false }
                switch event.name {
                case "PreToolUse":
                    guard let id = event.toolID, GusttyClaudeEvent.validID(id) else { return false }
                    guard order.acceptTool(id, at: event.emittedAt, now: now) else { return false }
                    ended = false
                    if event.toolName == "AskUserQuestion" || event.toolName == "ExitPlanMode" { waitingTools[id] = event.emittedAt }
                case "PermissionRequest":
                    guard order.acceptPermission(at: event.emittedAt) else { return false }
                    permissionPending = true
                case "Notification":
                    guard event.notificationType == "permission_prompt" else { return false }
                    guard order.acceptPermission(at: event.emittedAt) else { return false }
                    permissionPending = true
                case "PostToolUse", "PostToolUseFailure":
                    guard let id = event.toolID, GusttyClaudeEvent.validID(id) else { return false }
                    guard order.acceptTool(id, at: event.emittedAt, now: now) else { return false }
                    waitingTools.removeValue(forKey: id)
                    if event.isInterrupt {
                        status = .unknown
                        detail = "Interrupted"
                        ended = true
                    }
                case "PostToolBatch":
                    // PermissionRequest has no reliable call ID. The batch
                    // boundary follows all resolutions, including denials.
                    guard order.endBatch(at: event.emittedAt) else { return false }
                    waitingTools = waitingTools.filter { $0.value > event.emittedAt }
                    if order.acceptPermission(at: event.emittedAt) { permissionPending = false }
                case "Stop":
                    if !permissionPending && waitingTools.isEmpty {
                        status = .done
                        detail = nil
                        ended = true
                    }
                case "StopFailure":
                    status = .unknown
                    detail = "Response did not complete"
                    ended = true
                default: return false
                }
                if !ended {
                    status = permissionPending || !waitingTools.isEmpty ? .blocked : .working
                    detail = status == .blocked ? "Needs input" : nil
                }
            }
        }
        lastEvent = max(lastEvent, event.emittedAt)
        return true
    }

    mutating func expire(now: TimeInterval) {
        if status == .working || status == .blocked, now - lastEvent >= Self.staleInterval {
            status = .unknown
            detail = "No recent report"
        }
    }
}
