import Darwin
import Foundation

/// The launcher replaces itself with Claude Code, preserving the foreground TTY and
/// PID. The GUI watches that PID, so no daemon or polling wrapper is required.
enum GusttyClaudeCLI {
    static func runIfRequested(_ arguments: [String], environment: [String: String]) -> Int32? {
        var args = arguments
        var socket = environment["GUSTTY_SOCKET"] ?? GusttyControlSocket.defaultPath()
        if args.first == "--socket", args.count >= 2 {
            socket = args[1]
            args.removeFirst(2)
        }
        if args == ["agents", "claude-hook"] {
            return hook(environment: environment, socket: socket)
        }
        let automatic = args.starts(with: ["agents", "auto-claude"])
        guard automatic || args.starts(with: ["agents", "run-claude"]) else { return nil }
        do {
            let providerArguments = Array(args.dropFirst(2))
            guard providerArguments.isEmpty || providerArguments.first == "--" else {
                throw GusttyControlSocket.SocketError(message: "Use agents run-claude [-- CLAUDE_ARGUMENTS...]")
            }
            let forwarded = Array(providerArguments.dropFirst())
            let claude = try GusttyProviderCLI.findExecutable("claude", environment: environment)
            if automatic && !shouldTrackAutomatically(forwarded, environment: environment,
                                                        foregroundTTY: isatty(STDIN_FILENO) == 1 && isatty(STDOUT_FILENO) == 1
                                                        && tcgetpgrp(STDIN_FILENO) == getpgrp()) {
                try GusttyProviderCLI.replaceProcess(claude, arguments: forwarded, provider: "Claude Code")
            }
            do {
                try launchTracked(claude, forwarded: forwarded, environment: environment, socket: socket)
            } catch {
                guard automatic else { throw error }
                FileHandle.standardError.write(Data("Gustty: tracking unavailable (\(error)); starting Claude Code normally.\n".utf8))
                try GusttyProviderCLI.replaceProcess(claude, arguments: forwarded, provider: "Claude Code")
            }
        } catch {
            FileHandle.standardError.write(Data("Gustty: \(error)\n".utf8))
            return 1
        }
    }

    private static func launchTracked(_ claude: String, forwarded: [String], environment: [String: String],
                                      socket: String) throws -> Never {
        guard let terminal = environment["GUSTTY_TERMINAL_ID"].flatMap(UUID.init(uuidString:)),
              let executable = Bundle.main.executablePath else {
            throw GusttyControlSocket.SocketError(message: "Run this command inside a Gustty terminal")
        }
        if GusttyProviderCLI.versionCheckEnabled(.claude, terminalID: terminal, socket: socket) {
            try GusttyProviderCLI.checkVersion(claude, provider: "Claude Code", requirement: "Claude Code 2.1.323 or newer", accepts: supportsVersion)
        }
        let configured = try launchArguments(executable: executable, forwarded: forwarded)
        let context = GusttyAgentResumeCLI.capture(.claude, arguments: forwarded, environment: environment)
        let response = try GusttyControlSocket.request(
            .init(command: "agents.register-claude", terminalID: terminal, name: "Claude Code", processID: getpid(),
                  resumeContext: context), path: socket)
        guard response.ok, let agent = response.agent else {
            throw GusttyControlSocket.SocketError(message: response.error?.message ?? "Registration failed")
        }
        // Per-launch identity keeps hook definitions stable for normal /hooks review.
        try GusttyProviderCLI.launchRegistered(claude, arguments: configured, agentID: agent.id, socket: socket, provider: "Claude Code")
    }

    static func shouldTrackAutomatically(_ arguments: [String], environment: [String: String],
                                         foregroundTTY: Bool) -> Bool {
        guard foregroundTTY, environment["GUSTTY_DISABLE_CLAUDE_INTEGRATION"] != "1",
              environment["GUSTTY_TERMINAL_ID"].flatMap(UUID.init(uuidString:)) != nil,
              environment["GUSTTY_AGENT_ID", default: ""].isEmpty,
              environment["CLAUDECODE", default: ""].isEmpty,
              environment["CODEX_THREAD_ID", default: ""].isEmpty else { return false }
        return isInteractiveInvocation(arguments)
    }

    /// Unknown options pass through. Consume option values before recognizing
    /// commands so a model, path or resume selector named "auth" stays data.
    static func isInteractiveInvocation(_ arguments: [String]) -> Bool {
        let commands: Set<String> = [
            "agents", "attach", "auth", "auto-mode", "daemon", "doctor", "gateway", "help", "import",
            "install", "logs", "mcp", "plugin", "plugins", "purge", "remote-control", "rc", "respawn",
            "rm", "setup-token", "stop", "kill", "ultrareview", "update", "upgrade"
        ]
        let values: Set<String> = [
            "--agent", "--agents", "--append-system-prompt", "--autocompact", "--debug-file", "--effort",
            "--fallback-model", "--model", "--name", "-n", "--permission-mode", "--session-id",
            "--setting-sources", "--system-prompt", "--system-prompt-snapshot"
        ]
        let variadic: Set<String> = [
            "--add-dir", "--allowedTools", "--allowed-tools", "--betas", "--disallowedTools", "--disallowed-tools",
            "--file", "--mcp-config", "--plugin-dir", "--tools"
        ]
        let optional: Set<String> = ["--debug", "-d", "--from-pr", "--prompt-suggestions", "--resume", "-r", "--worktree", "-w"]
        let flags: Set<String> = [
            "--allow-dangerously-skip-permissions", "--ax-screen-reader", "--chrome", "--continue", "-c",
            "--dangerously-skip-permissions", "--disable-slash-commands", "--exclude-dynamic-system-prompt-sections",
            "--fork-session", "--ide", "--no-chrome", "--restricted", "--strict-mcp-config", "--verbose"
        ]
        var position = 0
        var hasPrompt = false
        while position < arguments.count {
            let argument = arguments[position]
            if argument == "--" { return true }
            if flags.contains(argument) { position += 1; continue }
            let parts = argument.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            var option = String(parts[0]), attached = parts.count == 2
            if !argument.hasPrefix("--"), argument.count > 2,
               values.contains(String(argument.prefix(2))) || optional.contains(String(argument.prefix(2))) {
                option = String(argument.prefix(2))
                attached = true
            }
            if values.contains(option) || optional.contains(option) || variadic.contains(option) {
                position += 1
                if !attached {
                    let hasValue = position < arguments.count && !arguments[position].hasPrefix("-")
                    guard hasValue || optional.contains(option) else { return false }
                    if hasValue { position += 1 }
                }
                if variadic.contains(option) {
                    while position < arguments.count && !arguments[position].hasPrefix("-") { position += 1 }
                }
                continue
            }
            if argument.hasPrefix("-") { return false }
            if !hasPrompt, commands.contains(argument) { return false }
            hasPrompt = true
            position += 1
        }
        return true
    }

    static func launchArguments(executable: String, forwarded: [String]) throws -> [String] {
        let command = GusttyProviderCLI.shellQuote(executable) + " +gustty agents claude-hook"
        let unsupported = ["--settings", "--bg", "--background", "--bare", "--safe-mode", "--remote",
                           "--remote-control", "--print", "-p", "--brief"]
        let options = forwarded.prefix { $0 != "--" }
        guard !options.contains(where: { unsupported.contains(String($0.prefix { $0 != "=" }))
            || ($0.hasPrefix("-p") && !$0.hasPrefix("--")) }) else {
            throw GusttyControlSocket.SocketError(message: "Use a local interactive Claude session with Gustty's hook settings")
        }
        let commands = ["auth", "agents", "attach", "daemon", "remote-control", "rc", "update", "install", "plugin", "mcp"]
        guard forwarded.first.map({ !commands.contains($0) }) ?? true else {
            throw GusttyControlSocket.SocketError(message: "Run Claude subcommands directly outside the agent launcher")
        }
        var hooks: [String: Any] = [:]
        for event in GusttyClaudeEvent.names {
            var entry: [String: Any] = ["hooks": [["type": "command", "command": command, "timeout": 2]]]
            if event == "Notification" { entry["matcher"] = "^permission_prompt$" }
            hooks[event] = [entry]
        }
        let encoded = try JSONSerialization.data(withJSONObject: ["hooks": hooks], options: [.sortedKeys, .withoutEscapingSlashes])
        return ["--settings", String(data: encoded, encoding: .utf8)!] + forwarded
    }

    static func supportsVersion(_ output: String) -> Bool {
        let text = output.trimmingCharacters(in: .whitespacesAndNewlines)
        guard text.hasSuffix(" (Claude Code)") else { return false }
        let version = text.dropLast(" (Claude Code)".count)
        let components = version.split(separator: ".")
        guard components.count == 3 else { return false }
        let numbers = components.compactMap { Int($0) }
        guard numbers.count == 3 else { return false }
        return !numbers.lexicographicallyPrecedes([2, 1, 323])
    }

    private static func hook(environment: [String: String], socket: String) -> Int32 {
        GusttyProviderCLI.hook(environment: environment, socket: socket) { agent, data, emittedAt in
            guard let event = try GusttyClaudeEvent.decodeHook(data, now: emittedAt) else { return nil }
            return .init(command: "agents.claude-event", agentID: agent, claudeEvent: event)
        }
    }
}
