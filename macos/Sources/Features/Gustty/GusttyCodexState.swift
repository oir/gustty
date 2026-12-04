import Foundation

/// Only lifecycle metadata crosses the socket. Prompts, tool arguments/results,
/// assistant messages, and transcript paths are deliberately not retained.
struct GusttyCodexEvent: Codable, Sendable {
    enum ConversationKind: String, Codable, Sendable { case persistent, ephemeral, side }

    let name: String
    let sessionID: String
    var turnID: String?
    var toolName: String?
    var toolID: String?
    var outcome: String?
    var source: String?
    var workingDirectory: String?
    var conversationKind: ConversationKind?
    let emittedAt: TimeInterval

    static let names = ["SessionStart", "SessionEnd", "UserPromptSubmit", "PreModelRequest",
                        "PostModelRequest", "PreToolUse", "PermissionRequest", "PostToolUse", "Stop", "Interrupt"]

    static func decodeHook(_ data: Data, now: TimeInterval, inheritedSession: String? = nil,
                           configurationDirectory: String? = nil) throws -> Self? {
        let value = try JSONSerialization.jsonObject(with: data)
        guard let input = value as? [String: Any],
              let name = input["hook_event_name"] as? String, names.contains(name),
              let session = input["session_id"] as? String, validID(session) else { return nil }
        // Subagents share their parent's session ID. Their own stops/tool calls
        // must not overwrite the main agent's status.
        if let agent = input["agent_id"] as? String, !agent.isEmpty { return nil }
        if let inheritedSession, !inheritedSession.isEmpty, inheritedSession != session { return nil }
        return .init(name: name, sessionID: session, turnID: input["turn_id"] as? String,
                     toolName: input["tool_name"] as? String, toolID: input["tool_use_id"] as? String,
                     outcome: input["status"] as? String, source: input["source"] as? String,
                     workingDirectory: input["cwd"] as? String,
                     conversationKind: GusttyCodexConversationMetadata.kind(input, configurationDirectory: configurationDirectory),
                     emittedAt: now)
    }

    static func validID(_ value: String) -> Bool {
        !value.isEmpty && value.utf8.count <= 256 && value.rangeOfCharacter(from: .controlCharacters) == nil
    }
}

/// A conservative reducer: only an explicit new prompt starts a new turn. Late
/// events from a finished turn cannot turn Done back into Working.
struct GusttyCodexConversationState: GusttyAgentState {
    static let staleInterval: TimeInterval = 300
    private(set) var sessionID: String?
    private(set) var turnID: String?
    private(set) var status: GusttyAgentStatus = .unknown
    private(set) var detail: String? = "Waiting for hooks"
    private(set) var lastEvent: TimeInterval = 0
    private(set) var turnEnded = false
    private(set) var turnInterrupted = false
    private(set) var sessionEnded = false
    private(set) var reportsExpired = false
    private var waitingTools: Set<String> = []
    private var asyncInputPending = false
    private var permissionPending = false
    private var restored = false
    private var order = GusttyHookOrder()
    private var asyncInputEventAt: TimeInterval = 0
    private var modelFailureAt: TimeInterval?

    private var hasPendingInput: Bool { asyncInputPending || permissionPending || !waitingTools.isEmpty }

    var hasModelFailure: Bool { modelFailureAt != nil && !turnEnded && !sessionEnded }

    var hasUnfinishedWork: Bool {
        guard !sessionEnded, !turnInterrupted else { return false }
        return hasPendingInput || modelFailureAt == nil && turnID != nil && !turnEnded
    }

    init(resuming session: GusttyAgentResume? = nil) {
        guard let session else { return }
        sessionID = session.sessionID
        restored = true
        (status, detail) = session.restoredState
    }

    init(tracking sessionID: String) { self.sessionID = sessionID }

    mutating func apply(_ event: GusttyCodexEvent, now: TimeInterval) -> Bool {
        let independent = ["PreToolUse", "PostToolUse", "PermissionRequest", "PreModelRequest"].contains(event.name)
        guard GusttyCodexEvent.names.contains(event.name), GusttyCodexEvent.validID(event.sessionID),
              event.emittedAt.isFinite, independent || event.emittedAt > lastEvent,
              now - event.emittedAt < 30, event.emittedAt - now < 5 else { return false }
        if event.name != "SessionStart" && event.name != "SessionEnd" {
            guard let turn = event.turnID, GusttyCodexEvent.validID(turn) else { return false }
        }
        if event.name == "SessionStart" {
            guard sessionID == nil || sessionID == event.sessionID else { return false }
            if sessionID == nil || sessionEnded {
                self = Self()
                sessionID = event.sessionID
            }
            lastEvent = event.emittedAt
            reportsExpired = false
            if turnID == nil, !restored { detail = "Ready" }
            return true
        }
        // Trust may be granted after SessionStart; the next prompt can bind it.
        if sessionID == nil, event.name == "UserPromptSubmit" { sessionID = event.sessionID }
        guard sessionID == event.sessionID else { return false }
        if event.name == "SessionEnd" {
            status = .unknown
            detail = "Session ended"
            turnEnded = true
            sessionEnded = true
        } else {
            guard let turn = event.turnID, GusttyCodexEvent.validID(turn) else { return false }
            if event.name == "UserPromptSubmit" {
                // A continuation can legitimately reuse a turn identifier.
                turnID = turn
                order = GusttyHookOrder(turnStartedAt: event.emittedAt)
                asyncInputEventAt = 0
                modelFailureAt = nil
                turnEnded = false
                turnInterrupted = false
                sessionEnded = false
                waitingTools.removeAll()
                asyncInputPending = false
                permissionPending = false
                status = .working
                detail = nil
            } else {
                let asyncQuestion = ["PreToolUse", "PostToolUse"].contains(event.name)
                    && event.toolName == "request_user_input_async"
                guard turnID == turn, event.emittedAt > order.turnStartedAt,
                      !turnEnded || (asyncQuestion && (status == .done || asyncInputPending && (status == .blocked || reportsExpired))) else { return false }
                switch event.name {
                case "PermissionRequest":
                    // Codex's approval event has no tool-call ID. Keep it blocked
                    // until the next model request, after the tool batch settles.
                    guard order.acceptPermission(at: event.emittedAt) else { return false }
                    permissionPending = true
                case "PreToolUse":
                    if asyncQuestion {
                        guard event.emittedAt > asyncInputEventAt else { return false }
                        asyncInputEventAt = event.emittedAt
                        asyncInputPending = true
                    } else if let id = event.toolID {
                        guard order.acceptTool(id, at: event.emittedAt, now: now) else { return false }
                        if event.toolName == "request_user_input" { waitingTools.insert(id) }
                    } else if event.emittedAt <= lastEvent { return false }
                case "PostToolUse":
                    // An async question returns an acknowledgment immediately.
                    // Its reply (or a superseding instruction) arrives through
                    // UserPromptSubmit, even when it resumes the same turn.
                    if asyncQuestion {
                        guard event.emittedAt > asyncInputEventAt else { return false }
                        asyncInputEventAt = event.emittedAt
                        asyncInputPending = true
                    } else if let id = event.toolID {
                        guard order.acceptTool(id, at: event.emittedAt, now: now) else { return false }
                        waitingTools.remove(id)
                    } else if event.emittedAt <= lastEvent { return false }
                case "PreModelRequest":
                    guard order.acceptPermission(at: event.emittedAt) else { return false }
                    permissionPending = false
                    // A retry starts work again. A delayed hook for the failed
                    // request must not undo its later failure report.
                    if event.emittedAt > (modelFailureAt ?? 0) { modelFailureAt = nil }
                case "PostModelRequest":
                    if event.outcome == "failed" || event.outcome == "cancelled" {
                        modelFailureAt = event.emittedAt
                    } else { modelFailureAt = nil }
                case "Stop":
                    // Finishing a turn does not answer a pending async question.
                    waitingTools.removeAll()
                    permissionPending = false
                    status = asyncInputPending ? .blocked : .done
                    detail = asyncInputPending ? "Needs input" : nil
                    turnEnded = true
                case "Interrupt":
                    status = .unknown
                    detail = "Interrupted"
                    turnEnded = true
                    turnInterrupted = true
                default: break
                }
                if !turnEnded {
                    status = hasPendingInput ? .blocked : modelFailureAt == nil ? .working : .unknown
                    detail = hasPendingInput ? "Needs input" : modelFailureAt == nil ? nil : "Model request did not complete"
                } else if asyncQuestion {
                    // Stop does not answer an async question whose hook was delayed.
                    status = .blocked
                    detail = "Needs input"
                }
            }
        }
        lastEvent = max(lastEvent, event.emittedAt)
        reportsExpired = false
        return true
    }

    mutating func expire(now: TimeInterval) {
        if hasUnfinishedWork, now - lastEvent >= Self.staleInterval { reportsExpired = true }
        if status == .working || status == .blocked, now - lastEvent >= Self.staleInterval {
            status = .unknown
            detail = "No recent report"
        }
    }
}
