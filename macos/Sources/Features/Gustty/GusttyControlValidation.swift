import Foundation

extension GusttyControlCommand {
    static func parse(_ request: GusttyControlRequest) throws -> Self {
        guard request.version == 1 else {
            throw GusttyControlResponse.Failure(code: "unsupported_version", message: "Supported protocol version: 1")
        }
        let arguments = Arguments(request)
        switch request.command {
        case "list":
            try arguments.check([])
            return .terminal(.list)
        case "inspect", "focus":
            try arguments.check([.terminalID], required: [.terminalID])
            return .terminal(request.command == "inspect" ? .inspect(request.terminalID!) : .focus(request.terminalID!))
        case "windows.list":
            try arguments.check([])
            return .window(.list)
        case "windows.create", "windows.create-no-focus":
            try arguments.check([.workingDirectory])
            return .window(.create(directory: request.workingDirectory, focus: request.command != "windows.create-no-focus"))
        case "windows.inspect", "windows.focus", "windows.close":
            try arguments.check([.windowID], required: [.windowID])
            let id = request.windowID!
            switch request.command {
            case "windows.inspect": return .window(.inspect(id))
            case "windows.focus": return .window(.focus(id))
            default: return .close(.window(id))
            }
        case "tabs.list":
            try arguments.check([.windowID])
            return .window(.tabs(window: request.windowID))
        case "tabs.create", "tabs.create-no-focus":
            try arguments.check([.windowID, .workingDirectory], required: [.windowID])
            return .window(.createTab(window: request.windowID!, directory: request.workingDirectory,
                                     utility: nil, focus: request.command != "tabs.create-no-focus"))
        case "tabs.inspect", "tabs.layout", "tabs.focus", "tabs.close":
            try arguments.check([.tabID], required: [.tabID])
            let id = request.tabID!
            switch request.command {
            case "tabs.inspect": return .window(.inspectTab(id))
            case "tabs.layout": return .window(.layout(id))
            case "tabs.focus": return .window(.focusTab(id))
            default: return .close(.tab(id))
            }
        case "panes.list":
            try arguments.check([])
            return .pane(.list)
        case "panes.inspect", "panes.focus", "panes.close", "panes.zoom", "panes.equalize":
            try arguments.check([.paneID], required: [.paneID])
            let id = request.paneID!
            switch request.command {
            case "panes.inspect": return .pane(.inspect(id))
            case "panes.focus": return .pane(.focus(id))
            case "panes.close": return .close(.pane(id))
            case "panes.zoom": return .layout(.zoom(id))
            default: return .layout(.equalize(id))
            }
        case "panes.resize":
            try arguments.check([.paneID, .direction, .amount], required: [.paneID, .direction, .amount])
            guard let amount = request.amount, amount > 0 else { throw arguments.invalid("Resize amount must be from 1 to 65535") }
            return .edit(.resize(request.paneID!, try arguments.direction(), amount))
        case "panes.swap", "panes.move":
            let fields: Set<Arguments.Field> = request.command == "panes.swap" ? [.paneID, .targetPaneID] : [.paneID, .targetPaneID, .direction]
            try arguments.check(fields, required: fields)
            guard request.paneID != request.targetPaneID else { throw arguments.invalid("Choose two different panes") }
            if request.command == "panes.swap" { return .edit(.swap(request.paneID!, request.targetPaneID!)) }
            return .edit(.move(request.paneID!, request.targetPaneID!, try arguments.direction()))
        case "agents.list":
            try arguments.check([])
            return .agent(.list)
        case "integrations.snapshot":
            try arguments.check([.terminalID])
            return .integration(.snapshot(request.terminalID))
        case "integrations.report-shell":
            try arguments.check([.terminalID, .shellContext, .shellObservedAt], required: [.terminalID, .shellContext])
            guard request.shellContext!.isValid else { throw arguments.invalid("Invalid shell integration context") }
            if let time = request.shellObservedAt, !time.isFinite || time < 0 {
                throw arguments.invalid("Invalid shell observation time")
            }
            return .integration(.report(request.terminalID!, request.shellContext!, observedAt: request.shellObservedAt))
        case "agents.add-fixture", "agents.register-codex", "agents.register-claude":
            let provider: GusttyAgentResume.Provider? = switch request.command {
            case "agents.register-codex": .codex
            case "agents.register-claude": .claude
            default: nil
            }
            let fields: Set<Arguments.Field> = provider == nil ? [.terminalID, .name] : [.terminalID, .name, .processID, .resumeContext]
            try arguments.check(fields, required: [.terminalID, .name])
            let name = request.name!.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty, name.count <= 80, name.rangeOfCharacter(from: .controlCharacters) == nil else {
                throw GusttyControlResponse.Failure(code: "invalid_name", message: "Use an agent name of 1–80 characters")
            }
            if let context = request.resumeContext {
                guard context.isValid, context.provider == provider else { throw arguments.invalid("Invalid agent resume context") }
            }
            let launch: Agent.Launch
            if let provider {
                guard let pid = request.processID, pid > 1 else {
                    throw GusttyControlResponse.Failure(code: "process_not_found", message: "Agent launcher process is not running")
                }
                launch = .provider(provider, process: pid, resume: request.resumeContext)
            } else { launch = .fixture }
            return .agent(.register(.init(terminalID: request.terminalID!, name: name, launch: launch)))
        case "agents.register-custom":
            try arguments.check([.terminalID, .name, .processID, .customLaunch, .resumeToken],
                                required: [.terminalID, .name, .processID, .customLaunch])
            guard let launch = request.customLaunch, launch.isValid,
                  GusttyCustomAgent.validText(request.name!, limit: 80), request.processID! > 1 else {
                throw arguments.invalid("Invalid custom harness launch")
            }
            return .agent(.register(.init(terminalID: request.terminalID!, name: request.name!,
                launch: .custom(launch, process: request.processID!, resumeToken: request.resumeToken))))
        case "agents.custom-report":
            try arguments.check([.agentID, .agentToken, .customReport], required: [.agentID, .agentToken, .customReport])
            guard request.customReport!.isValid else { throw arguments.invalid("Invalid custom harness report") }
            return .agent(.customReport(request.agentID!, token: request.agentToken!, request.customReport!))
        case "agents.inspect", "agents.focus", "agents.remove", "agents.report":
            let fields: Set<Arguments.Field> = request.command == "agents.report" ? [.agentID, .status] : [.agentID]
            try arguments.check(fields, required: [.agentID])
            let id = request.agentID!
            switch request.command {
            case "agents.inspect": return .agent(.inspect(id))
            case "agents.focus": return .agent(.focus(id))
            case "agents.remove": return .agent(.remove(id))
            default:
                guard let raw = request.status, let status = GusttyAgentStatus(rawValue: raw) else {
                    throw GusttyControlResponse.Failure(code: "invalid_status", message: "Use unknown, idle, working, blocked, done, or error")
                }
                return .agent(.report(id, status))
            }
        case "agents.codex-event":
            try arguments.check([.agentID, .codexEvent], required: [.agentID, .codexEvent])
            return .agent(.codexEvent(request.agentID!, request.codexEvent!))
        case "agents.claude-event":
            try arguments.check([.agentID, .claudeEvent], required: [.agentID, .claudeEvent])
            return .agent(.claudeEvent(request.agentID!, request.claudeEvent!))
        case "agents.claim-resume":
            try arguments.check([.terminalID, .resumeToken, .processID], required: [.terminalID, .resumeToken, .processID])
            guard request.processID! > 1 else { throw arguments.invalid("Invalid resume claim") }
            return .agent(.claimResume(terminal: request.terminalID!, token: request.resumeToken!, process: request.processID!))
        case "agenda.list":
            try arguments.check([.date])
            return .agenda(.list(date: request.date))
        case "agenda.inspect":
            try arguments.check([.paneID], required: [.paneID])
            return .agenda(.inspect(request.paneID!))
        case "agenda.date":
            try arguments.check([.paneID, .date], required: [.paneID, .date])
            return .agenda(.date(request.paneID!, request.date!))
        case "agenda.open":
            try arguments.check([.paneID, .eventID], required: [.paneID, .eventID])
            return .agenda(.open(request.paneID!, request.eventID!))
        case "tasks.list":
            try arguments.check([])
            return .tasks(.list)
        case "utility.list":
            try arguments.check([])
            return .utility(.list)
        case "utility.inspect", "utility.inspect-load":
            try arguments.check([.name], required: [.name])
            guard GusttyExtensionName.isValid(request.name!), !GusttyExtensionName.isReserved(request.name!) else {
                throw arguments.invalid("Use the name of an installed extension")
            }
            return .utility(.inspect(name: request.name!, load: request.command == "utility.inspect-load"))
        case "utility.open-named":
            try arguments.check([.terminalID, .name, .processID, .utilityToken], required: [.terminalID, .name, .processID, .utilityToken])
            guard request.processID! > 1, GusttyExtensionName.isValid(request.name!) else {
                throw arguments.invalid("Use a valid utility name and a live launcher process")
            }
            return .utility(.openNamed(terminal: request.terminalID!, name: request.name!, process: request.processID!, token: request.utilityToken!))
        case "utility.open-tasks", "utility.open-agenda":
            try arguments.check([.terminalID, .processID, .utilityToken], required: [.terminalID, .processID, .utilityToken])
            guard request.processID! > 1 else { throw arguments.invalid("Invalid utility process") }
            return .utility(.open(terminal: request.terminalID!, kind: request.command == "utility.open-tasks" ? .tasks : .agenda,
                                  process: request.processID!, token: request.utilityToken!))
        case "utility.status":
            try arguments.check([.terminalID, .utilityToken], required: [.terminalID, .utilityToken])
            return .utility(.status(terminal: request.terminalID!, token: request.utilityToken!))
        case "utility.open-extension":
            throw GusttyControlResponse.Failure(code: "extension_install_required",
                message: "Path-based loading was removed. Use Gustty > Install Extension…, then utility NAME")
        case "utility.invoke":
            try arguments.check([.paneID, .utilityCommand], required: [.paneID, .utilityCommand])
            guard GusttyNativeExtension.isJSONObject(Data(request.utilityCommand!.utf8), limit: 2048) else {
                throw arguments.invalid("Use a JSON command object of at most 2 KiB")
            }
            return .utility(.invoke(pane: request.paneID!, json: request.utilityCommand!))
        case "tasks.add":
            try arguments.check([.name], required: [.name])
            return .tasks(.add(request.name!))
        case "tasks.complete", "tasks.reopen":
            try arguments.check([.taskID], required: [.taskID])
            return .tasks(.setComplete(request.taskID!, request.command == "tasks.complete"))
        default:
            if let utility = GusttyUtilityKind.addCommand(request.command) {
                try arguments.check([.windowID], required: [.windowID])
                return .window(.createTab(window: request.windowID!, directory: nil, utility: utility))
            }
            if let utility = GusttyUtilityKind.splitCommand(request.command) {
                return try split(request, arguments, utility: utility)
            }
            if ["panes.split-terminal", "panes.split-terminal-no-focus"].contains(request.command) {
                return try split(request, arguments, utility: nil)
            }
            throw GusttyControlResponse.Failure(code: "unknown_command", message: "Unknown control command: \(request.command)")
        }
    }

    private static func split(_ request: GusttyControlRequest, _ arguments: Arguments, utility: GusttyUtilityKind?) throws -> Self {
        try arguments.check([.paneID, .direction], required: [.paneID, .direction])
        return .layout(.split(request.paneID!, try arguments.direction(), utility: utility, focus: request.command != "panes.split-terminal-no-focus"))
    }

    private struct Arguments {
        enum Field: String {
            case terminalID, windowID, tabID, name, workingDirectory, agentID, status, processID, codexEvent, claudeEvent
            case paneID, direction, date, eventID, taskID, resumeContext, resumeToken, targetPaneID, amount, utilityToken
            case utilityBundlePath, utilityCommand, shellContext, shellObservedAt
            case customLaunch, customReport, agentToken
        }
        let request: GusttyControlRequest
        let supplied: Set<Field>

        init(_ request: GusttyControlRequest) {
            self.request = request
            let fields: [Field: Bool] = [
                .terminalID: request.terminalID != nil, .windowID: request.windowID != nil, .tabID: request.tabID != nil,
                .name: request.name != nil, .workingDirectory: request.workingDirectory != nil,
                .agentID: request.agentID != nil, .status: request.status != nil, .processID: request.processID != nil,
                .codexEvent: request.codexEvent != nil, .claudeEvent: request.claudeEvent != nil,
                .paneID: request.paneID != nil, .direction: request.direction != nil, .date: request.date != nil,
                .eventID: request.eventID != nil, .taskID: request.taskID != nil, .resumeContext: request.resumeContext != nil,
                .resumeToken: request.resumeToken != nil, .targetPaneID: request.targetPaneID != nil, .amount: request.amount != nil,
                .utilityToken: request.utilityToken != nil,
                .utilityBundlePath: request.utilityBundlePath != nil, .utilityCommand: request.utilityCommand != nil,
                .shellContext: request.shellContext != nil,
                .shellObservedAt: request.shellObservedAt != nil,
                .customLaunch: request.customLaunch != nil, .customReport: request.customReport != nil,
                .agentToken: request.agentToken != nil,
            ]
            supplied = Set(fields.compactMap { $0.value ? $0.key : nil })
        }

        func invalid(_ message: String) -> GusttyControlResponse.Failure { .init(code: "invalid_request", message: message) }

        func check(_ allowed: Set<Field>, required: Set<Field> = []) throws {
            let extra = supplied.subtracting(allowed).map(\.rawValue).sorted()
            guard extra.isEmpty else { throw invalid("\(request.command) does not accept: \(extra.joined(separator: ", "))") }
            let missing = required.subtracting(supplied).map(\.rawValue).sorted()
            guard missing.isEmpty else { throw invalid("\(request.command) requires: \(missing.joined(separator: ", "))") }
        }

        func direction() throws -> Direction {
            guard let raw = request.direction, let direction = Direction(rawValue: raw) else {
                throw invalid("Direction must be left, right, up, or down")
            }
            return direction
        }
    }
}
