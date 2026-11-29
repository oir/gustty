import Foundation

enum GusttyIntegrationCLI {
    static func runIfRequested(_ arguments: [String], environment: [String: String]) -> Int32? {
        var args = arguments
        var path = environment["GUSTTY_SOCKET"] ?? GusttyControlSocket.defaultPath()
        if args.first == "--socket", args.count >= 2 {
            path = args[1]
            args.removeFirst(2)
        }
        guard args.first == "integrations" else { return nil }
        let terminal = environment["GUSTTY_TERMINAL_ID"].flatMap(UUID.init(uuidString:))
        let context = GusttyShellIntegrationContext.capture(environment)
        let nested = ["GUSTTY_AGENT_ID", "CODEX_THREAD_ID", "CLAUDECODE"].contains { !(environment[$0] ?? "").isEmpty }
        if args == ["integrations", "report-shell"] || args == ["integrations", "report-shell", "--retry"] {
            guard !nested, let terminal, let context else { return 1 }
            let observedAt = environment["GUSTTY_SHELL_OBSERVED_AT"].flatMap(TimeInterval.init) ?? Date().timeIntervalSince1970
            guard observedAt.isFinite, observedAt >= 0 else { return 1 }
            return reportShell(terminal, context: context, path: path, retry: args.last == "--retry", observedAt: observedAt)
        }
        guard args == ["integrations", "check"] else {
            return emit(.failure("usage", "Use gustty +gustty [--socket PATH] integrations check"), status: 2)
        }
        if !nested, let terminal, let context, context.shell != .unknown {
            _ = try? GusttyControlSocket.request(
                .init(command: "integrations.report-shell", terminalID: terminal, shellContext: context,
                      shellObservedAt: Date().timeIntervalSince1970),
                path: path, timeoutSeconds: 0.1)
        }
        var snapshot: GusttyIntegrationSnapshot?
        let connection: GusttyIntegrationCheck
        do {
            let response = try GusttyControlSocket.request(.init(command: "integrations.snapshot", terminalID: terminal),
                                                           path: path, timeoutSeconds: 1)
            snapshot = response.integrationSnapshot
            if response.ok, let snapshot {
                connection = .init(id: "connection", state: snapshot.terminalAvailable ? .passed : .attention,
                                   message: snapshot.terminalAvailable ? "Connected to this Gustty terminal." : "Connected to Gustty, but this terminal is not registered.",
                                   guidance: snapshot.terminalAvailable ? nil : "Run this check inside a Gustty terminal; check GUSTTY_SOCKET if you override it.")
            } else {
                connection = .init(id: "connection", state: .attention, message: "The running app cannot provide integration observations.",
                                   guidance: "Update/restart Gustty and check that local control is enabled.")
            }
        } catch {
            connection = .init(id: "connection", state: .attention, message: "Could not connect to Gustty's control socket.",
                               guidance: "Open/restart Gustty; check GUSTTY_SOCKET if you override it.")
        }
        let selected = nested ? snapshot?.shell ?? context : context
        // Never publish an agent tool subprocess's environment as its parent shell.
        let report = GusttyIntegrationHealth.collect(searchPath: selected?.searchPath, context: selected,
            snapshot: snapshot, connection: connection,
            workingDirectory: nested ? snapshot?.workingDirectory : FileManager.default.currentDirectoryPath)
        return emit(.init(ok: true, integrationHealth: report), status: 0)
    }

    private static func reportShell(_ terminal: UUID, context: GusttyShellIntegrationContext,
                                    path: String, retry: Bool, observedAt: TimeInterval) -> Int32 {
        let request = GusttyControlRequest(command: "integrations.report-shell", terminalID: terminal,
                                           shellContext: context, shellObservedAt: observedAt)
        for attempt in 0..<(retry ? 6 : 1) {
            if attempt > 0 { Thread.sleep(forTimeInterval: 0.1) }
            do {
                let response = try GusttyControlSocket.request(request, path: path, timeoutSeconds: 0.1)
                if response.ok { return 0 }
                // A terminal can report before its controller is registered.
                // Configuration/compatibility errors need user action instead.
                guard response.error?.code == "terminal_not_found" else { return 1 }
            } catch { /* A listener that is still starting is retryable. */ }
        }
        if !retry { retryShellInBackground(terminal, context: context, path: path, observedAt: observedAt) }
        return 1
    }

    /// A bounded CLI child retries without holding up a shell's first prompt.
    /// It exits after six attempts and inherits only the diagnostic allowlist.
    private static func retryShellInBackground(_ terminal: UUID, context: GusttyShellIntegrationContext,
                                               path: String, observedAt: TimeInterval) {
        guard let executable = Bundle.main.executableURL else { return }
        let process = Process()
        process.executableURL = executable
        process.arguments = ["+gustty", "--socket", path, "integrations", "report-shell", "--retry"]
        process.environment = [
            "HOME": NSHomeDirectory(), "PATH": context.searchPath, "GUSTTY_TERMINAL_ID": terminal.uuidString,
            "GUSTTY_INTEGRATION_SHELL": context.shell.rawValue,
            "GUSTTY_CODEX_WRAPPER": context.codex.rawValue, "GUSTTY_CLAUDE_WRAPPER": context.claude.rawValue,
            "GUSTTY_DISABLE_CODEX_INTEGRATION": context.codexDisabled ? "1" : "0",
            "GUSTTY_DISABLE_CLAUDE_INTEGRATION": context.claudeDisabled ? "1" : "0",
            "GUSTTY_SHELL_OBSERVED_AT": String(observedAt),
        ]
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try? process.run()
    }

    private static func emit(_ response: GusttyControlResponse, status: Int32) -> Int32 {
        do {
            FileHandle.standardOutput.write(try response.encoded())
            FileHandle.standardOutput.write(Data([10]))
            return status
        } catch { return 3 }
    }
}
