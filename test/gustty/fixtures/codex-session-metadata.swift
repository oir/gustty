import Darwin
import Foundation

func printJSON(_ value: [String: Any]) throws {
    let data = try JSONSerialization.data(withJSONObject: value, options: [.sortedKeys])
    guard let text = String(bytes: data, encoding: .utf8) else { fatalError("Expected UTF-8 JSON") }
    print(text)
}

if ["--archive", "--archive-claude"].contains(CommandLine.arguments.dropFirst().first ?? "") {
    guard CommandLine.arguments.count == 6 else {
        fatalError("Expected --archive UUID_OR_UNUSED HOME_OR_UNSET CWD OPTIONS_JSON")
    }
    let provider: GusttyAgentResume.Provider = CommandLine.arguments[1] == "--archive-claude" ? .claude : .codex
    let configKey = provider == .claude ? "CLAUDE_CONFIG_DIR" : "CODEX_HOME"
    let environment = CommandLine.arguments[3] == "unset"
        ? [:] : [configKey: CommandLine.arguments[3]]
    guard let options = try JSONSerialization.jsonObject(
            with: Data(CommandLine.arguments[5].utf8)) as? [String],
          let context = GusttyAgentResume.Context.capture(
            provider: provider, arguments: options, directory: CommandLine.arguments[4],
            environment: environment) else {
        fatalError("Expected --archive UUID_OR_UNUSED HOME_OR_UNSET CWD OPTIONS_JSON")
    }
    let session: GusttyAgentResume
    if CommandLine.arguments[2] == "unused" {
        session = .init(context: context, launchID: UUID())
    } else {
        session = .init(context: context, sessionID: CommandLine.arguments[2])
    }
    let encoded = try JSONEncoder().encode(session)
    let decoded = try JSONDecoder().decode(GusttyAgentResume.self, from: encoded)
    let value: [String: Any] = [
        "archive": try JSONSerialization.jsonObject(with: encoded),
        "arguments": decoded.arguments,
        "isValid": decoded.isValid,
        "roundTripEqual": decoded == session
    ]
    try printJSON(value)
    exit(0)
}

// Compiled alongside the production lookup, rather than reimplementing it.
for offset in stride(from: 1, to: CommandLine.arguments.count, by: 2) {
    guard offset + 1 < CommandLine.arguments.count,
          let pid = Int32(CommandLine.arguments[offset]) else { fatalError("Expected PID HOME pairs") }
    let home = CommandLine.arguments[offset + 1]
    let session = GusttyCodexSessionMetadata.sessionID(processID: pid, configurationDirectory: home)
    let value: [String: Any] = ["pid": pid, "alive": kill(pid, 0) == 0, "sessionID": session as Any? ?? NSNull()]
    try printJSON(value)
}
