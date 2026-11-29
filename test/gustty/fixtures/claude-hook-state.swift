import Foundation

struct ProbeInput: Decodable {
    let command: String
    let agentID: UUID
    var claudeEvent: GusttyClaudeEvent?
}

struct ProbeSnapshot: Encodable {
    let agentID: UUID
    let accepted: Bool
    let event: GusttyClaudeEvent?
    let status: GusttyAgentStatus
    let detail: String?
    let sessionID: String?
    let promptID: String?
}

var states: [UUID: GusttyClaudeState] = [:]
while let line = readLine() {
    let input = try JSONDecoder().decode(ProbeInput.self, from: Data(line.utf8))
    var state = states[input.agentID] ?? GusttyClaudeState()
    let accepted: Bool
    if input.command == "agents.register-claude" {
        state = GusttyClaudeState()
        accepted = true
    } else if input.command == "agents.claude-event", let event = input.claudeEvent {
        accepted = state.apply(event, now: Date().timeIntervalSince1970)
    } else {
        accepted = false
    }
    states[input.agentID] = state
    let snapshot = ProbeSnapshot(
        agentID: input.agentID, accepted: accepted, event: input.claudeEvent,
        status: state.status, detail: state.detail, sessionID: state.sessionID, promptID: state.promptID)
    let data = try JSONEncoder().encode(snapshot)
    guard let text = String(bytes: data, encoding: .utf8) else { fatalError("Expected UTF-8 JSON") }
    print(text)
    fflush(stdout)
}
