import Foundation
import Testing
@testable import Ghostty

struct GusttyControlCommandTests {
    struct Fixture: Sendable, CustomTestStringConvertible {
        let request: GusttyControlRequest
        let allowed: Set<String>
        let required: Set<String>
        let family: String
        var testDescription: String { request.command }

        init(_ request: GusttyControlRequest, _ family: String, allowed: Set<String> = [], required: Set<String> = []) {
            self.request = request
            self.family = family
            self.allowed = allowed
            self.required = required
        }
    }

    private static let id = UUID(), other = UUID()
    static let fixtures: [Fixture] = {
        var values: [Fixture] = [
            .init(.init(command: "list"), "terminal"),
            .init(.init(command: "windows.list"), "window"),
            .init(.init(command: "windows.create"), "window", allowed: ["workingDirectory"]),
            .init(.init(command: "windows.create-no-focus"), "window", allowed: ["workingDirectory"]),
            .init(.init(command: "tabs.list"), "window", allowed: ["windowID"]),
            .init(.init(command: "tabs.create", windowID: id), "window", allowed: ["windowID", "workingDirectory"], required: ["windowID"]),
            .init(.init(command: "tabs.create-no-focus", windowID: id), "window", allowed: ["windowID", "workingDirectory"], required: ["windowID"]),
            .init(.init(command: "panes.list"), "pane"),
            .init(.init(command: "agents.list"), "agent"),
            .init(.init(command: "integrations.snapshot"), "integration", allowed: ["terminalID"]),
            .init(.init(command: "integrations.report-shell", terminalID: id,
                        shellContext: .init(shell: .zsh, searchPath: "/tmp", codex: .active, claude: .active,
                                            codexDisabled: false, claudeDisabled: false), shellObservedAt: 100), "integration",
                  allowed: ["terminalID", "shellContext", "shellObservedAt"], required: ["terminalID", "shellContext"]),
            .init(.init(command: "agenda.list"), "agenda", allowed: ["date"]),
            .init(.init(command: "tasks.list"), "tasks"),
            .init(.init(command: "utility.list"), "utility"),
            .init(.init(command: "utility.inspect", name: "session-tasks"), "utility", allowed: ["name"], required: ["name"]),
            .init(.init(command: "utility.inspect-load", name: "session-tasks"), "utility", allowed: ["name"], required: ["name"]),
            .init(.init(command: "utility.open-named", terminalID: id, name: "session-tasks", processID: 42, utilityToken: other), "utility",
                  allowed: ["terminalID", "name", "processID", "utilityToken"], required: ["terminalID", "name", "processID", "utilityToken"]),
            .init(.init(command: "utility.status", terminalID: id, utilityToken: other), "utility",
                  allowed: ["terminalID", "utilityToken"], required: ["terminalID", "utilityToken"]),
            .init(.init(command: "utility.invoke", paneID: id, utilityCommand: #"{"action":"list"}"#), "utility",
                  allowed: ["paneID", "utilityCommand"], required: ["paneID", "utilityCommand"]),
            .init(.init(command: "tasks.add", name: "Task"), "tasks", allowed: ["name"], required: ["name"]),
            .init(.init(command: "agents.add-fixture", terminalID: id, name: "Fixture"), "agent",
                  allowed: ["terminalID", "name"], required: ["terminalID", "name"]),
            .init(.init(command: "agents.report", agentID: id, status: "working"), "agent",
                  allowed: ["agentID", "status"], required: ["agentID"]),
            .init(.init(command: "agents.codex-event", agentID: id, codexEvent: .init(name: "Stop", sessionID: "session", emittedAt: 10)), "agent",
                  allowed: ["agentID", "codexEvent"], required: ["agentID", "codexEvent"]),
            .init(.init(command: "agents.claude-event", agentID: id, claudeEvent: .init(name: "Stop", sessionID: "session", emittedAt: 10)), "agent",
                  allowed: ["agentID", "claudeEvent"], required: ["agentID", "claudeEvent"]),
            .init(.init(command: "agents.claim-resume", terminalID: id, processID: 42, resumeToken: other), "agent",
                  allowed: ["terminalID", "processID", "resumeToken"], required: ["terminalID", "processID", "resumeToken"]),
            .init(.init(command: "agents.register-custom", terminalID: id, name: "Harness", processID: 42,
                        customLaunch: .init(app: "harness", executable: "/opt/harness")), "agent",
                  allowed: ["terminalID", "name", "processID", "customLaunch", "resumeToken"],
                  required: ["terminalID", "name", "processID", "customLaunch"]),
            .init(.init(command: "agents.custom-report", agentID: id,
                        customReport: .init(sequence: 1, state: .working), agentToken: other), "agent",
                  allowed: ["agentID", "customReport", "agentToken"], required: ["agentID", "customReport", "agentToken"]),
            .init(.init(command: "agenda.inspect", paneID: id), "agenda", allowed: ["paneID"], required: ["paneID"]),
            .init(.init(command: "agenda.date", paneID: id, date: "2026-01-01"), "agenda",
                  allowed: ["paneID", "date"], required: ["paneID", "date"]),
            .init(.init(command: "agenda.open", paneID: id, eventID: other), "agenda",
                  allowed: ["paneID", "eventID"], required: ["paneID", "eventID"]),
            .init(.init(command: "panes.resize", paneID: id, direction: "left", amount: 10), "edit",
                  allowed: ["paneID", "direction", "amount"], required: ["paneID", "direction", "amount"]),
            .init(.init(command: "panes.swap", paneID: id, targetPaneID: other), "edit",
                  allowed: ["paneID", "targetPaneID"], required: ["paneID", "targetPaneID"]),
            .init(.init(command: "panes.move", paneID: id, direction: "up", targetPaneID: other), "edit",
                  allowed: ["paneID", "targetPaneID", "direction"], required: ["paneID", "targetPaneID", "direction"]),
        ]
        for command in ["inspect", "focus"] {
            values.append(.init(.init(command: command, terminalID: id), "terminal", allowed: ["terminalID"], required: ["terminalID"]))
        }
        for command in ["windows.inspect", "windows.focus", "windows.close"] {
            values.append(.init(.init(command: command, windowID: id), command == "windows.close" ? "close" : "window",
                                allowed: ["windowID"], required: ["windowID"]))
        }
        for command in ["tabs.inspect", "tabs.layout", "tabs.focus", "tabs.close"] {
            values.append(.init(.init(command: command, tabID: id), command == "tabs.close" ? "close" : "window",
                                allowed: ["tabID"], required: ["tabID"]))
        }
        for command in ["panes.inspect", "panes.focus", "panes.close", "panes.zoom", "panes.equalize"] {
            let family = command == "panes.close" ? "close" : (["panes.zoom", "panes.equalize"].contains(command) ? "layout" : "pane")
            values.append(.init(.init(command: command, paneID: id), family, allowed: ["paneID"], required: ["paneID"]))
        }
        for command in ["agents.inspect", "agents.focus", "agents.remove"] {
            values.append(.init(.init(command: command, agentID: id), "agent", allowed: ["agentID"], required: ["agentID"]))
        }
        for provider in [GusttyAgentResume.Provider.codex, .claude] {
            values.append(.init(.init(command: "agents.register-\(provider.rawValue)", terminalID: id, name: "Provider", processID: 42), "agent",
                                allowed: ["terminalID", "name", "processID", "resumeContext"], required: ["terminalID", "name"]))
        }
        for command in ["tasks.complete", "tasks.reopen"] {
            values.append(.init(.init(command: command, taskID: id), "tasks", allowed: ["taskID"], required: ["taskID"]))
        }
        for kind in GusttyUtilityKind.builtins {
            values.append(.init(.init(command: kind.addCommand, windowID: id), "window", allowed: ["windowID"], required: ["windowID"]))
            values.append(.init(.init(command: "utility.open-\(kind.rawValue)", terminalID: id, processID: 42, utilityToken: other), "utility",
                                allowed: ["terminalID", "processID", "utilityToken"], required: ["terminalID", "processID", "utilityToken"]))
        }
        for command in ["panes.split-terminal", "panes.split-terminal-no-focus"] + GusttyUtilityKind.builtins.map(\.splitCommand) {
            values.append(.init(.init(command: command, paneID: id, direction: "right"), "layout",
                                allowed: ["paneID", "direction"], required: ["paneID", "direction"]))
        }
        return values
    }()

    @Test(arguments: fixtures)
    func everyCommandRejectsUnrelatedFieldsAndMissingTargets(_ fixture: Fixture) throws {
        let data = try JSONEncoder().encode(fixture.request)
        let object = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let decoded = try JSONDecoder().decode(GusttyControlRequest.self, from: data)
        #expect(family(try .parse(decoded)) == fixture.family)
        for (field, value) in Self.fieldSamples where !fixture.allowed.contains(field) {
            var invalid = object
            invalid[field] = value
            #expect(try failure(invalid) == "invalid_request", "\(fixture.request.command) must reject \(field)")
        }
        for field in fixture.required {
            var invalid = object
            invalid.removeValue(forKey: field)
            #expect(try failure(invalid) == "invalid_request", "\(fixture.request.command) requires \(field)")
        }
        var unsupported = object
        unsupported["version"] = 2
        #expect(try failure(unsupported) == "unsupported_version")
    }

    @Test func typedArgumentsRetainExplicitIDsAndOperationSemantics() throws {
        let id = Self.id, other = Self.other
        guard case .edit(.move(let pane, let target, .up)) = try GusttyControlCommand.parse(
            .init(command: "panes.move", paneID: id, direction: "up", targetPaneID: other)) else { Issue.record("Expected move"); return }
        #expect(pane == id && target == other)
        guard case .layout(.split(let source, .left, nil, false)) = try GusttyControlCommand.parse(
            .init(command: "panes.split-terminal-no-focus", paneID: id, direction: "left")) else { Issue.record("Expected split"); return }
        #expect(source == id)
        guard case .window(.createTab(let window, let directory, .tasks, true)) = try GusttyControlCommand.parse(
            .init(command: "panes.add-tasks", windowID: other)) else { Issue.record("Expected utility tab"); return }
        #expect(window == other && directory == nil)
        guard case .tasks(.setComplete(let task, false)) = try GusttyControlCommand.parse(
            .init(command: "tasks.reopen", taskID: id)) else { Issue.record("Expected reopen"); return }
        #expect(task == id)
        guard case .agent(.register(let registration)) = try GusttyControlCommand.parse(
            .init(command: "agents.add-fixture", terminalID: id, name: "  Fixture  ")) else { Issue.record("Expected registration"); return }
        #expect(registration.terminalID == id && registration.name == "Fixture")
        guard case .fixture = registration.launch else { Issue.record("Expected fixture"); return }
    }

    @Test func unknownCommandsAndInvalidValuesNeverBecomeOperations() throws {
        for command in ["", "spaces.list", "agents.future", "tasks.delete", "panes.split-unknown", "windows.future", "focus "] {
            #expect(gusttyValidationFailure(.init(command: command))?.error?.code == "unknown_command")
        }
        for request in [GusttyControlRequest(command: "panes.resize", paneID: Self.id, direction: "left", amount: 0),
                        .init(command: "panes.move", paneID: Self.id, direction: "up", targetPaneID: Self.id),
                        .init(command: "panes.split-terminal", paneID: Self.id, direction: "sideways"),
                        .init(command: "agents.claim-resume", terminalID: Self.id, processID: 1, resumeToken: Self.other)] {
            #expect(gusttyValidationFailure(request)?.error?.code == "invalid_request")
        }
        #expect(gusttyValidationFailure(.init(command: "agents.report", agentID: Self.id))?.error?.code == "invalid_status")
        #expect(gusttyValidationFailure(.init(command: "agents.report", agentID: Self.id, status: "invented"))?.error?.code == "invalid_status")
        for name in ["", "\n", "bad\u{0}name", String(repeating: "a", count: 81)] {
            #expect(gusttyValidationFailure(.init(command: "agents.add-fixture", terminalID: Self.id, name: name))?.error?.code == "invalid_name")
        }
        let context = GusttyAgentResume.Context(provider: .claude, workingDirectory: "/tmp", options: [], configurationDirectory: nil)
        #expect(gusttyValidationFailure(.init(command: "agents.register-codex", terminalID: Self.id, name: "Codex",
                                              processID: 42, resumeContext: context))?.error?.code == "invalid_request")
        #expect(gusttyValidationFailure(.init(command: "agents.register-codex", terminalID: Self.id, name: "Codex"))?
            .error?.code == "process_not_found")
    }

    @Test func fieldCoverageAndMalformedWireValues() throws {
        let fields = Set(Mirror(reflecting: GusttyControlRequest(command: "list")).children.compactMap(\.label))
        #expect(Set(Self.fieldSamples.keys) == fields.subtracting(["version", "command"]))
        for json in [#"{"version":1,"command":"focus","terminalID":"bad-id"}"#,
                     #"{"version":1,"command":"list","amount":-1}"#,
                     #"{"version":1,"command":"list","amount":65536}"#,
                     #"{"version":1,"command":"list","processID":2147483648}"#,
                     #"{"version":1,"command":"list","status":true}"#,
                     #"{"version":1,"command":"integrations.report-shell","shellObservedAt":"yesterday"}"#] {
            #expect(throws: (any Error).self) { try JSONDecoder().decode(GusttyControlRequest.self, from: Data(json.utf8)) }
        }
    }

    private func family(_ command: GusttyControlCommand) -> String {
        switch command {
        case .terminal: "terminal"
        case .window: "window"
        case .pane: "pane"
        case .close: "close"
        case .layout: "layout"
        case .edit: "edit"
        case .agent: "agent"
        case .agenda: "agenda"
        case .tasks: "tasks"
        case .utility: "utility"
        case .integration: "integration"
        }
    }

    private func failure(_ object: [String: Any]) throws -> String? {
        let request = try JSONDecoder().decode(GusttyControlRequest.self, from: JSONSerialization.data(withJSONObject: object))
        return gusttyValidationFailure(request)?.error?.code
    }

    private static var fieldSamples: [String: Any] {
        ["terminalID": id.uuidString, "windowID": id.uuidString, "tabID": id.uuidString, "name": "Extra",
         "workingDirectory": "/tmp", "agentID": id.uuidString, "status": "working", "processID": 42,
         "codexEvent": ["name": "Stop", "sessionID": "session", "emittedAt": 10],
         "claudeEvent": ["name": "Stop", "sessionID": "session", "isInterrupt": false, "emittedAt": 10],
         "paneID": id.uuidString, "direction": "right", "date": "2026-01-01", "eventID": id.uuidString,
         "taskID": id.uuidString, "resumeToken": id.uuidString, "targetPaneID": other.uuidString, "amount": 10, "utilityToken": other.uuidString,
         "utilityBundlePath": "/tmp/Example.gustty", "utilityCommand": #"{"action":"list"}"#,
         "shellObservedAt": 100,
         "customLaunch": ["app": "harness", "executable": "/opt/harness"],
         "customReport": ["version": 1, "sequence": 1, "state": "working"], "agentToken": other.uuidString,
         "shellContext": ["shell": "zsh", "searchPath": "/tmp", "codex": "active", "claude": "active",
                          "codexDisabled": false, "claudeDisabled": false],
         "resumeContext": ["provider": "codex", "workingDirectory": "/tmp", "options": [], "canRelaunchWithoutSession": false]]
    }
}
