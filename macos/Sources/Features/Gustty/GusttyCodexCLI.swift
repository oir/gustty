import Darwin
import Foundation

/// The launcher replaces itself with Codex, preserving the foreground TTY and
/// PID. The GUI watches that PID, so no daemon or polling wrapper is required.
enum GusttyCodexCLI {
    static func runIfRequested(_ arguments: [String], environment: [String: String]) -> Int32? {
        var args = arguments
        var socket = environment["GUSTTY_SOCKET"] ?? GusttyControlSocket.defaultPath()
        if args.first == "--socket", args.count >= 2 {
            socket = args[1]
            args.removeFirst(2)
        }
        if args == ["agents", "codex-hook"] {
            return hook(environment: environment, socket: socket)
        }
        let automatic = args.starts(with: ["agents", "auto-codex"])
        guard automatic || args.starts(with: ["agents", "run-codex"]) else { return nil }
        do {
            let providerArguments = Array(args.dropFirst(2))
            guard providerArguments.isEmpty || providerArguments.first == "--" else {
                throw GusttyControlSocket.SocketError(message: "Use agents run-codex [-- CODEX_ARGUMENTS...]")
            }
            let forwarded = Array(providerArguments.dropFirst())
            let codex = try GusttyProviderCLI.findExecutable("codex", environment: environment)
            if automatic && !shouldTrackAutomatically(forwarded, environment: environment,
                                                       foregroundTTY: isatty(STDIN_FILENO) == 1 && isatty(STDOUT_FILENO) == 1
                                                       && tcgetpgrp(STDIN_FILENO) == getpgrp()) {
                try GusttyProviderCLI.replaceProcess(codex, arguments: forwarded, provider: "Codex")
            }
            do {
                try launchTracked(codex, forwarded: forwarded, environment: environment, socket: socket)
            } catch {
                guard automatic else { throw error }
                // An advisory integration must not stop an otherwise usable CLI.
                FileHandle.standardError.write(Data("Gustty: tracking unavailable (\(error)); starting Codex normally.\n".utf8))
                try GusttyProviderCLI.replaceProcess(codex, arguments: forwarded, provider: "Codex")
            }
        } catch {
            FileHandle.standardError.write(Data("Gustty: \(error)\n".utf8))
            return 1
        }
    }

    private static func launchTracked(_ codex: String, forwarded: [String], environment: [String: String],
                                      socket: String) throws -> Never {
        guard let terminal = environment["GUSTTY_TERMINAL_ID"].flatMap(UUID.init(uuidString:)),
              let executable = Bundle.main.executablePath else {
            throw GusttyControlSocket.SocketError(message: "Run this command inside a Gustty terminal")
        }
        if GusttyProviderCLI.versionCheckEnabled(.codex, terminalID: terminal, socket: socket) {
            try GusttyProviderCLI.checkVersion(codex, provider: "Codex", requirement: "codex-cli 0.167.1 or newer", accepts: supportsVersion)
        }
        guard !forwarded.contains(where: { $0 == "--remote" || $0.hasPrefix("--remote=") }) else {
            throw GusttyControlSocket.SocketError(message: "Gustty tracks a local Codex process; --remote is unsupported")
        }
        let configured = try launchArguments(executable: executable, forwarded: forwarded)
        let context = GusttyAgentResumeCLI.capture(.codex, arguments: forwarded, environment: environment)
        let response = try GusttyControlSocket.request(
            .init(command: "agents.register-codex", terminalID: terminal, name: "Codex", processID: getpid(),
                  resumeContext: context), path: socket)
        guard response.ok, let agent = response.agent else {
            throw GusttyControlSocket.SocketError(message: response.error?.message ?? "Registration failed")
        }
        // Per-launch identity keeps hook definitions stable for normal /hooks review.
        try GusttyProviderCLI.launchRegistered(codex, arguments: configured, agentID: agent.id, socket: socket, provider: "Codex")
    }

    static func shouldTrackAutomatically(_ arguments: [String], environment: [String: String],
                                         foregroundTTY: Bool) -> Bool {
        guard foregroundTTY, environment["GUSTTY_DISABLE_CODEX_INTEGRATION"] != "1",
              environment["GUSTTY_TERMINAL_ID"].flatMap(UUID.init(uuidString:)) != nil,
              environment["GUSTTY_AGENT_ID", default: ""].isEmpty,
              environment["CODEX_THREAD_ID", default: ""].isEmpty else { return false }
        return isInteractiveInvocation(arguments)
    }

    /// Recognize the supported interactive entry points without changing admin,
    /// noninteractive, remote, help, or unknown-option invocations. Parse option
    /// values separately so a prompt/model/path named "exec" isn't a subcommand.
    static func isInteractiveInvocation(_ arguments: [String]) -> Bool {
        let commands: Set<String> = [
            "agents", "exec", "e", "review", "login", "logout", "mcp", "plugin", "app-server", "remote-control",
            "app", "completion", "update", "doctor", "sandbox", "debug", "apply", "a", "queue", "archive",
            "delete", "migrate-rollouts", "migrate-nfs-db", "unarchive", "cloud", "exec-server", "features", "help"
        ]
        let values: Set<String> = [
            "-c", "--config", "--enable", "--disable", "-i", "--image", "-m", "--model", "--local-provider",
            "-p", "--profile", "-s", "--sandbox", "-C", "--cd", "--add-dir", "-a", "--ask-for-approval"
        ]
        let flags: Set<String> = [
            "--strict-config", "--oss", "--approve-for-me", "--dangerously-bypass-approvals-and-sandbox",
            "--dangerously-bypass-hook-trust", "--worktree", "--search", "--no-alt-screen", "--no-daemon"
        ]
        var position = 0
        var hasPositional = false
        var sessionCommand = false
        while position < arguments.count {
            let argument = arguments[position]
            if argument == "--" { return true }
            if flags.contains(argument) || (sessionCommand && ["--last", "--all", "--include-non-interactive"].contains(argument)) {
                position += 1
                continue
            }
            let option = String(argument.prefix { $0 != "=" })
            if values.contains(option) {
                if argument == option {
                    position += 1
                    guard position < arguments.count else { return false }
                }
            } else if argument.hasPrefix("-"), argument.count > 2,
                      values.contains(String(argument.prefix(2))), !argument.hasPrefix("--") {
                // Attached short values, e.g. -mMODEL or -cmodel=MODEL.
            } else if argument.hasPrefix("-") {
                return false
            } else if !hasPositional {
                if commands.contains(argument) { return false }
                sessionCommand = argument == "resume" || argument == "fork"
                hasPositional = true
            }
            position += 1
        }
        return true
    }

    static func launchArguments(executable: String, forwarded: [String]) throws -> [String] {
        let command = GusttyProviderCLI.shellQuote(executable) + " +gustty agents codex-hook"
        let encoded = try JSONSerialization.data(withJSONObject: command, options: [.fragmentsAllowed, .withoutEscapingSlashes])
        let quoted = String(data: encoded, encoding: .utf8)!
        // User or saved options may already request foreground mode. Tokens
        // after `--` are prompt text, so they cannot supply this option.
        var args = forwarded.prefix { $0 != "--" }.contains("--no-daemon") ? [] : ["--no-daemon"]
        for event in GusttyCodexEvent.names {
            args += ["-c", "hooks.\(event)=[{hooks=[{type=\"command\",command=\(quoted),timeout=2}]}]"]
        }
        return args + forwarded
    }

    static func supportsVersion(_ output: String) -> Bool {
        guard let version = versionString(output) else { return false }
        let numbers = version.dropFirst("codex-cli ".count).split(separator: ".").compactMap { Int($0) }
        return numbers.lexicographicallyPrecedes([0, 167, 1]) == false
    }

    /// Accept only the native CLI format. Custom builds can explicitly disable
    /// the check; do not infer compatibility from vendor-specific banner text.
    static func versionString(_ output: String) -> String? {
        guard output.utf8.count <= 8_192 else { return nil }
        let text = output.trimmingCharacters(in: .whitespacesAndNewlines)
        let pattern = #"\Acodex-cli[ \t]+[0-9]+\.[0-9]+\.[0-9]+\z"#
        guard text.range(of: pattern, options: .regularExpression) != nil else { return nil }
        let value = text.dropFirst("codex-cli".count).trimmingCharacters(in: .whitespaces)
        let numbers = value.split(separator: ".").compactMap { Int($0) }
        guard numbers.count == 3 else { return nil }
        return "codex-cli " + numbers.map(String.init).joined(separator: ".")
    }

    private static func hook(environment: [String: String], socket: String) -> Int32 {
        GusttyProviderCLI.hook(environment: environment, socket: socket) { agent, data, emittedAt in
            guard let event = try GusttyCodexEvent.decodeHook(data, now: emittedAt,
                inheritedSession: environment["CODEX_THREAD_ID"],
                configurationDirectory: environment["CODEX_HOME"]
                    ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".codex").path) else { return nil }
            return .init(command: "agents.codex-event", agentID: agent, codexEvent: event)
        }
    }
}
