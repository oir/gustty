import Foundation

enum GusttyCLI {
    static let usage = """
    Usage: gustty +gustty [--socket PATH] terminals list
           gustty +gustty [--socket PATH] terminals inspect UUID
           gustty +gustty [--socket PATH] terminals focus UUID
           gustty +gustty [--socket PATH] windows list
           gustty +gustty [--socket PATH] windows inspect|focus|close WINDOW_UUID
           gustty +gustty [--socket PATH] windows create [--directory PATH] [--no-focus]
           gustty +gustty [--socket PATH] tabs list [WINDOW_UUID]
           gustty +gustty [--socket PATH] tabs inspect|layout|focus|close TAB_UUID
           gustty +gustty [--socket PATH] tabs create WINDOW_UUID [--directory PATH] [--no-focus]
           gustty +gustty [--socket PATH] panes list
           gustty +gustty [--socket PATH] panes inspect|focus|close|zoom|equalize PANE_UUID
           gustty +gustty [--socket PATH] panes add-agenda|add-tasks WINDOW_UUID
           gustty +gustty [--socket PATH] panes split-agenda|split-tasks|split-terminal PANE_UUID left|right|up|down
           gustty +gustty [--socket PATH] panes split-terminal PANE_UUID left|right|up|down --no-focus
           gustty +gustty [--socket PATH] panes resize PANE_UUID left|right|up|down AMOUNT
           gustty +gustty [--socket PATH] panes swap PANE_UUID OTHER_PANE_UUID
           gustty +gustty [--socket PATH] panes move PANE_UUID TARGET_PANE_UUID left|right|up|down
           gustty +gustty [--socket PATH] tasks list
           gustty +gustty [--socket PATH] tasks add TITLE
           gustty +gustty [--socket PATH] tasks complete|reopen TASK_UUID
           gustty +gustty [--socket PATH] utility tasks|agenda
           gustty +gustty [--socket PATH] utility NAME
           gustty +gustty [--socket PATH] utility list
           gustty +gustty [--socket PATH] utility inspect NAME [--load]
           gustty +gustty [--socket PATH] utility invoke PANE_UUID JSON
           gustty +gustty [--socket PATH] agenda list [YYYY-MM-DD]
           gustty +gustty [--socket PATH] agenda inspect PANE_UUID
           gustty +gustty [--socket PATH] agenda date PANE_UUID YYYY-MM-DD
           gustty +gustty [--socket PATH] agenda open PANE_UUID EVENT_UUID
           gustty +gustty [--socket PATH] agents list
           gustty +gustty [--socket PATH] agents add-fixture TERMINAL_UUID NAME
           gustty +gustty [--socket PATH] agents inspect|focus|remove AGENT_UUID
           gustty +gustty [--socket PATH] agents report AGENT_UUID unknown|idle|working|blocked|done|error
           gustty +gustty [--socket PATH] agents run --app ID [--name NAME] -- EXECUTABLE [ARGUMENTS...]
           gustty +gustty [--socket PATH] agents report-custom < REPORT.json
           gustty +gustty [--socket PATH] agents run-codex [-- CODEX_ARGUMENTS...]
           gustty +gustty [--socket PATH] agents run-claude [-- CLAUDE_ARGUMENTS...]
           gustty +gustty [--socket PATH] integrations check

    Uses GUSTTY_SOCKET when set, otherwise this app bundle's local socket.
    Results and errors are JSON on stdout. Exit status: 0 success, 1 app error,
    2 usage error, 3 connection/protocol error. Queries never activate the app.
    Foreground utility commands wait for closure and write errors to stderr.
    """

    struct Invocation {
        let path: String
        let request: GusttyControlRequest
    }

    static func parse(_ arguments: [String], environment: [String: String]) throws -> Invocation {
        var args = arguments
        var path = environment["GUSTTY_SOCKET"] ?? GusttyControlSocket.defaultPath()
        if args.first == "--socket" {
            guard args.count >= 2 else { throw GusttyControlSocket.SocketError(message: usage) }
            path = args[1]
            args.removeFirst(2)
        }
        guard args.count >= 2 else { throw GusttyControlSocket.SocketError(message: usage) }
        let command = args[1]
        switch args[0] {
        case "terminals":
            if command == "list", args.count == 2 {
                return .init(path: path, request: .init(command: command))
            }
            if ["inspect", "focus"].contains(command), args.count == 3, let id = UUID(uuidString: args[2]) {
                return .init(path: path, request: .init(command: command, terminalID: id))
            }
        case "windows":
            if command == "list", args.count == 2 {
                return .init(path: path, request: .init(command: "windows.list"))
            }
            if ["inspect", "focus", "close"].contains(command), args.count == 3, let id = UUID(uuidString: args[2]) {
                return .init(path: path, request: .init(command: "windows.\(command)", windowID: id))
            }
            if command == "create" {
                let options = try creationOptions(Array(args.dropFirst(2)))
                return .init(path: path, request: .init(command: options.noFocus ? "windows.create-no-focus" : "windows.create",
                                                        workingDirectory: options.directory))
            }
        case "tabs":
            if command == "list", args.count == 2 {
                return .init(path: path, request: .init(command: "tabs.list"))
            }
            if command == "list", args.count == 3, let id = UUID(uuidString: args[2]) {
                return .init(path: path, request: .init(command: "tabs.list", windowID: id))
            }
            if ["inspect", "layout", "focus", "close"].contains(command), args.count == 3, let id = UUID(uuidString: args[2]) {
                return .init(path: path, request: .init(command: "tabs.\(command)", tabID: id))
            }
            if command == "create", args.count >= 3, let id = UUID(uuidString: args[2]) {
                let options = try creationOptions(Array(args.dropFirst(3)))
                return .init(path: path, request: .init(command: options.noFocus ? "tabs.create-no-focus" : "tabs.create",
                                                        windowID: id, workingDirectory: options.directory))
            }
        case "panes":
            if command == "resize", args.count == 5, let id = UUID(uuidString: args[2]),
               ["left", "right", "up", "down"].contains(args[3]), let amount = UInt16(args[4]), amount > 0 {
                return .init(path: path, request: .init(command: "panes.resize", paneID: id, direction: args[3], amount: amount))
            }
            if (command == "swap" && args.count == 4) || (command == "move" && args.count == 5),
               let id = UUID(uuidString: args[2]), let target = UUID(uuidString: args[3]), id != target,
               command == "swap" || ["left", "right", "up", "down"].contains(args[4]) {
                return .init(path: path, request: .init(command: "panes.\(command)", paneID: id,
                    direction: command == "move" ? args[4] : nil, targetPaneID: target))
            }
            if command == "list", args.count == 2 {
                return .init(path: path, request: .init(command: "panes.list"))
            }
            if GusttyUtilityKind.addCommand("panes.\(command)") != nil, args.count == 3, let id = UUID(uuidString: args[2]) {
                return .init(path: path, request: .init(command: "panes.\(command)", windowID: id))
            }
            if ["inspect", "focus", "close", "zoom", "equalize"].contains(command), args.count == 3, let id = UUID(uuidString: args[2]) {
                return .init(path: path, request: .init(command: "panes.\(command)", paneID: id))
            }
            let noFocus = command == "split-terminal" && args.count == 5 && args[4] == "--no-focus"
            if GusttyUtilityKind.splitCommand("panes.\(command)") != nil || command == "split-terminal", args.count == 4 || noFocus,
               let id = UUID(uuidString: args[2]), ["left", "right", "up", "down"].contains(args[3]) {
                // A distinct wire command makes older apps reject this operation
                // instead of silently ignoring a new optional focus argument.
                let operation = noFocus ? "panes.split-terminal-no-focus" : "panes.\(command)"
                return .init(path: path, request: .init(command: operation, paneID: id, direction: args[3]))
            }
        case "tasks":
            if command == "list", args.count == 2 { return .init(path: path, request: .init(command: "tasks.list")) }
            if command == "add", args.count == 3 { return .init(path: path, request: .init(command: "tasks.add", name: args[2])) }
            if ["complete", "reopen"].contains(command), args.count == 3, let id = UUID(uuidString: args[2]) {
                return .init(path: path, request: .init(command: "tasks.\(command)", taskID: id))
            }
        case "agenda":
            if command == "list", args.count == 2 || args.count == 3 {
                return .init(path: path, request: .init(command: "agenda.list", date: args.count == 3 ? args[2] : nil))
            }
            if command == "inspect", args.count == 3, let id = UUID(uuidString: args[2]) {
                return .init(path: path, request: .init(command: "agenda.inspect", paneID: id))
            }
            if command == "date", args.count == 4, let id = UUID(uuidString: args[2]) {
                return .init(path: path, request: .init(command: "agenda.date", paneID: id, date: args[3]))
            }
            if command == "open", args.count == 4, let id = UUID(uuidString: args[2]), let eventID = UUID(uuidString: args[3]) {
                return .init(path: path, request: .init(command: "agenda.open", paneID: id, eventID: eventID))
            }
        case "agents":
            if command == "list", args.count == 2 {
                return .init(path: path, request: .init(command: "agents.list"))
            }
            if command == "add-fixture", args.count == 4, let id = UUID(uuidString: args[2]) {
                return .init(path: path, request: .init(command: "agents.add-fixture", terminalID: id, name: args[3]))
            }
            if ["inspect", "focus", "remove"].contains(command), args.count == 3, let id = UUID(uuidString: args[2]) {
                return .init(path: path, request: .init(command: "agents.\(command)", agentID: id))
            }
            if command == "report", args.count == 4, let id = UUID(uuidString: args[2]),
               GusttyAgentStatus(rawValue: args[3]) != nil {
                return .init(path: path, request: .init(command: "agents.report", agentID: id, status: args[3]))
            }
        default: break
        }
        throw GusttyControlSocket.SocketError(message: usage)
    }

    private static func creationOptions(_ arguments: [String]) throws -> (directory: String?, noFocus: Bool) {
        var options = arguments
        var directory: String?
        var noFocus = false
        while let option = options.first {
            if option == "--no-focus", !noFocus {
                noFocus = true
                options.removeFirst()
            } else if option == "--directory", directory == nil, options.count >= 2,
                      !options[1].hasPrefix("--") {
                directory = options[1]
                options.removeFirst(2)
            } else { throw GusttyControlSocket.SocketError(message: usage) }
        }
        return (directory, noFocus)
    }

    /// Called before libghostty initialization so a client never creates a GUI,
    /// loads terminal configuration, or initializes the renderer/crash reporter.
    static func run(_ arguments: [String]) -> Int32 {
        if arguments == ["--help"] || arguments == ["help"] {
            print(usage)
            return 0
        }
        if let status = GusttyIntegrationCLI.runIfRequested(arguments, environment: ProcessInfo.processInfo.environment) {
            return status
        }
        if let status = GusttyForegroundUtilityCLI.runIfRequested(arguments, environment: ProcessInfo.processInfo.environment) {
            return status
        }
        if let status = GusttyAgentResumeCLI.runIfRequested(arguments, environment: ProcessInfo.processInfo.environment) {
            return status
        }
        if let status = GusttyCustomAgentCLI.runIfRequested(arguments, environment: ProcessInfo.processInfo.environment) {
            return status
        }
        if let status = GusttyCodexCLI.runIfRequested(arguments, environment: ProcessInfo.processInfo.environment) {
            return status
        }
        if let status = GusttyClaudeCLI.runIfRequested(arguments, environment: ProcessInfo.processInfo.environment) {
            return status
        }
        let invocation: Invocation
        do {
            invocation = try parse(arguments, environment: ProcessInfo.processInfo.environment)
        } catch {
            emit(.failure("usage", String(describing: error)))
            return 2
        }
        do {
            let response = try GusttyControlSocket.request(invocation.request, path: invocation.path)
            emit(response)
            return response.ok ? 0 : 1
        } catch {
            emit(.failure("connection_error", String(describing: error)))
            return 3
        }
    }

    private static func emit(_ response: GusttyControlResponse) {
        if let data = try? response.encoded() {
            FileHandle.standardOutput.write(data + Data([10]))
        }
    }
}
