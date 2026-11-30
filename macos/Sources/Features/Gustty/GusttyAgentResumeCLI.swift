import Darwin
import Foundation

/// Called once by the restored interactive shell, after its startup files.
/// Uses argv and the existing tracked launchers, never terminal input injection.
enum GusttyAgentResumeCLI {
    static func capture(_ provider: GusttyAgentResume.Provider, arguments: [String],
                        environment: [String: String]) -> GusttyAgentResume.Context? {
        guard isatty(STDIN_FILENO) == 1, isatty(STDOUT_FILENO) == 1,
              tcgetpgrp(STDIN_FILENO) == getpgrp(),
              provider != .codex || GusttyCodexCLI.isInteractiveInvocation(arguments) else { return nil }
        let context = GusttyAgentResume.Context.capture(provider: provider, arguments: arguments,
                                                        directory: FileManager.default.currentDirectoryPath,
                                                        environment: environment)
        if context == nil {
            FileHandle.standardError.write(Data("Gustty: these launch options do not support automatic session resumption.\n".utf8))
        }
        return context
    }

    static func runIfRequested(_ arguments: [String], environment: [String: String]) -> Int32? {
        guard arguments.starts(with: ["agents", "restore"]) else { return nil }
        do {
            guard arguments.count == 3, let token = UUID(uuidString: arguments[2]),
                  let terminal = environment["GUSTTY_TERMINAL_ID"].flatMap(UUID.init(uuidString:)),
                  isatty(STDIN_FILENO) == 1, isatty(STDOUT_FILENO) == 1 else {
                throw GusttyControlSocket.SocketError(message: "Session resumption requires its restored interactive pane")
            }
            let path = environment["GUSTTY_SOCKET"] ?? GusttyControlSocket.defaultPath()
            let response = try claim(token, terminalID: terminal, path: path)
            if let session = response.customResume {
                guard session.isValid else { throw GusttyControlSocket.SocketError(message: "Invalid saved harness reference") }
                guard FileManager.default.changeCurrentDirectoryPath(session.command.cwd) else {
                    throw GusttyControlSocket.SocketError(message: "The saved working directory is unavailable")
                }
                FileHandle.standardError.write(Data("Gustty: reopening \(session.name).\n".utf8))
                try GusttyCustomAgentCLI.launch(session.launch, name: session.name,
                    arguments: Array(session.command.argv.dropFirst()), environment: environment, socket: path, resumeToken: token)
            }
            guard let session = response.resume else { throw GusttyControlSocket.SocketError(message: "Missing saved session reference") }
            guard session.isValid else { throw GusttyControlSocket.SocketError(message: "Invalid saved session reference") }
            // A deleted/moved project must not fall back to launching in HOME.
            guard FileManager.default.changeCurrentDirectoryPath(session.context.workingDirectory) else {
                throw GusttyControlSocket.SocketError(message: "The saved working directory is unavailable")
            }
            var launchEnvironment = environment
            if let directory = session.context.configurationDirectory {
                let key = session.context.provider == .codex ? "CODEX_HOME" : "CLAUDE_CONFIG_DIR"
                setenv(key, directory, 1)
                launchEnvironment[key] = directory
            }
            let destination = session.sessionID.map { "session \($0)" } ?? "before its first prompt"
            FileHandle.standardError.write(Data("Gustty: reopening \(session.context.provider.rawValue) \(destination).\n".utf8))
            if !session.context.options.isEmpty {
                let options = session.context.options.map(GusttyProviderCLI.shellQuote).joined(separator: " ")
                FileHandle.standardError.write(Data("Gustty: saved launch options: \(options)\n".utf8))
            }
            // No prompt or continuation action: the provider opens its history
            // ready for input, and owns missing-history/authentication errors.
            let command = ["agents", "run-\(session.context.provider.rawValue)", "--"] + session.arguments
            if session.context.provider == .codex {
                return GusttyCodexCLI.runIfRequested(command, environment: launchEnvironment) ?? 1
            }
            return GusttyClaudeCLI.runIfRequested(command, environment: launchEnvironment) ?? 1
        } catch {
            FileHandle.standardError.write(Data("Gustty: could not resume agent (\(error)). This pane is available as a shell.\n".utf8))
            return 1
        }
    }

    private static func claim(_ token: UUID, terminalID: UUID, path: String) throws -> GusttyControlResponse {
        let deadline = ProcessInfo.processInfo.systemUptime + 5
        repeat {
            let response = try? GusttyControlSocket.request(
                .init(command: "agents.claim-resume", terminalID: terminalID, processID: getpid(), resumeToken: token),
                path: path, timeoutSeconds: 0.25)
            if let response {
                if response.ok, response.resume != nil || response.customResume != nil { return response }
                if response.error?.code != "terminal_not_ready" {
                    throw GusttyControlSocket.SocketError(message: response.error?.message ?? "Resume claim failed")
                }
            }
            Thread.sleep(forTimeInterval: 0.1)
        } while ProcessInfo.processInfo.systemUptime < deadline
        throw GusttyControlSocket.SocketError(message: "Timed out waiting for the restored pane")
    }
}
