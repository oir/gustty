import Darwin
import Foundation

enum GusttyCustomAgentCLI {
    struct Invocation: Equatable {
        let app: String
        let name: String
        let executable: String
        let arguments: [String]
    }

    static func parseLaunch(_ arguments: [String]) throws -> Invocation {
        var index = 0
        var app: String?, name: String?
        while index + 1 < arguments.count, arguments[index] != "--" {
            switch arguments[index] {
            case "--app" where app == nil: app = arguments[index + 1]
            case "--name" where name == nil: name = arguments[index + 1]
            default: throw failure("Use agents run --app ID [--name NAME] -- EXECUTABLE [ARGUMENTS...]")
            }
            index += 2
        }
        guard let app, index + 1 < arguments.count, arguments[index] == "--",
              GusttyCustomAgent.Launch(app: app, executable: "/placeholder").isValid,
              GusttyCustomAgent.validText(name ?? app, limit: 80), !arguments[index + 1].isEmpty else {
            throw failure("Use agents run --app ID [--name NAME] -- EXECUTABLE [ARGUMENTS...]")
        }
        return Invocation(app: app, name: name ?? app, executable: arguments[index + 1],
                          arguments: Array(arguments.dropFirst(index + 2)))
    }

    static func runIfRequested(_ arguments: [String], environment: [String: String]) -> Int32? {
        var args = arguments
        var socket = environment["GUSTTY_SOCKET"] ?? GusttyControlSocket.defaultPath()
        if args.first == "--socket", args.count >= 2 {
            socket = args[1]
            args.removeFirst(2)
        }
        if args == ["agents", "report-custom"] { return report(environment: environment, socket: socket) }
        let automatic = args.starts(with: ["agents", "auto-custom"])
        guard automatic || args.starts(with: ["agents", "run"]) else { return nil }
        do {
            let invocation: Invocation
            if automatic {
                guard args.count >= 4, args[2] == "--", GusttyAgentCommands.validName(args[3]) else {
                    throw failure("Use agents auto-custom -- COMMAND [ARGUMENTS...]")
                }
                invocation = .init(app: args[3], name: args[3], executable: args[3], arguments: Array(args.dropFirst(4)))
            } else {
                invocation = try parseLaunch(Array(args.dropFirst(2)))
            }
            let executable = try resolveExecutable(invocation.executable, environment: environment)
            if automatic && !shouldTrackAutomatically(invocation.executable, environment: environment,
                foregroundTTY: isatty(STDIN_FILENO) == 1 && isatty(STDOUT_FILENO) == 1 && tcgetpgrp(STDIN_FILENO) == getpgrp()) {
                try GusttyProviderCLI.replaceProcess(executable, arguments: invocation.arguments, provider: invocation.name)
            }
            do {
                try launch(.init(app: invocation.app, executable: executable), name: invocation.name,
                           arguments: invocation.arguments, environment: environment, socket: socket)
            } catch {
                guard automatic else { throw error }
                FileHandle.standardError.write(Data("Gustty: tracking unavailable (\(error)); starting \(invocation.name) normally.\n".utf8))
                try GusttyProviderCLI.replaceProcess(executable, arguments: invocation.arguments, provider: invocation.name)
            }
        } catch {
            FileHandle.standardError.write(Data("Gustty: \(error)\n".utf8))
            return 1
        }
    }

    static func shouldTrackAutomatically(_ command: String, environment: [String: String], foregroundTTY: Bool) -> Bool {
        foregroundTTY && GusttyAgentCommands.registered(command, environment: environment)
            && environment["GUSTTY_DISABLE_CUSTOM_AGENT_INTEGRATION"] != "1"
            && environment["GUSTTY_TERMINAL_ID"].flatMap(UUID.init(uuidString:)) != nil
            && ["GUSTTY_AGENT_ID", "CODEX_THREAD_ID", "CLAUDECODE"].allSatisfy { environment[$0, default: ""].isEmpty }
    }

    static func launch(_ launch: GusttyCustomAgent.Launch, name: String, arguments: [String],
                       environment: [String: String], socket: String, resumeToken: UUID? = nil) throws -> Never {
        guard let terminal = environment["GUSTTY_TERMINAL_ID"].flatMap(UUID.init(uuidString:)),
              environment["GUSTTY_AGENT_ID", default: ""].isEmpty,
              isatty(STDIN_FILENO) == 1, isatty(STDOUT_FILENO) == 1, tcgetpgrp(STDIN_FILENO) == getpgrp() else {
            throw failure("Run a custom harness in a foreground Gustty terminal with no existing agent")
        }
        guard launch.isValid, GusttyCustomAgent.validText(name, limit: 80) else { throw failure("Invalid custom harness launch") }
        _ = try resolveExecutable(launch.executable, environment: environment)
        let response = try GusttyControlSocket.request(
            .init(command: "agents.register-custom", terminalID: terminal, name: name, processID: getpid(),
                  resumeToken: resumeToken, customLaunch: launch), path: socket)
        guard response.ok, let agent = response.agent, let token = response.agentToken else {
            throw failure(response.error?.message ?? "Custom harness registration failed")
        }
        setenv("GUSTTY_AGENT_ID", agent.id.uuidString, 1)
        setenv("GUSTTY_AGENT_TOKEN", token.uuidString, 1)
        setenv("GUSTTY_AGENT_PROTOCOL", String(GusttyCustomAgent.version), 1)
        setenv("GUSTTY_AGENT_EXECUTABLE", launch.executable, 1)
        setenv("GUSTTY_SOCKET", socket, 1)
        if let executable = Bundle.main.executablePath { setenv("GUSTTY_CLI", executable, 1) }
        unsetenv("GUSTTY_RESUME_TOKEN")
        do {
            try GusttyProviderCLI.replaceProcess(launch.executable, arguments: arguments, provider: name)
        } catch {
            _ = try? GusttyControlSocket.request(.init(command: "agents.remove", agentID: agent.id), path: socket)
            for key in ["GUSTTY_AGENT_ID", "GUSTTY_AGENT_TOKEN", "GUSTTY_AGENT_PROTOCOL", "GUSTTY_AGENT_EXECUTABLE"] { unsetenv(key) }
            throw error
        }
    }

    private static func resolveExecutable(_ executable: String, environment: [String: String]) throws -> String {
        let path = try executable.contains("/")
            ? URL(fileURLWithPath: executable).standardizedFileURL.path
            : GusttyProviderCLI.findExecutable(executable, environment: environment)
        var directory = ObjCBool(false)
        guard FileManager.default.fileExists(atPath: path, isDirectory: &directory), !directory.boolValue,
              FileManager.default.isExecutableFile(atPath: path) else { throw failure("Harness executable is unavailable") }
        return URL(fileURLWithPath: path).standardizedFileURL.path
    }

    private static func report(environment: [String: String], socket: String) -> Int32 {
        // A portable harness can call its reporter when integration is absent.
        guard environment["GUSTTY_AGENT_PROTOCOL"] != nil else { return 0 }
        do {
            guard environment["GUSTTY_AGENT_PROTOCOL"] == String(GusttyCustomAgent.version),
                  let agent = environment["GUSTTY_AGENT_ID"].flatMap(UUID.init(uuidString:)),
                  let token = environment["GUSTTY_AGENT_TOKEN"].flatMap(UUID.init(uuidString:)) else {
                throw failure("Missing or unsupported custom harness context")
            }
            var input = Data()
            while let chunk = try FileHandle.standardInput.read(upToCount: 8192), !chunk.isEmpty {
                guard input.count + chunk.count <= GusttyCustomAgent.maximumReportBytes else { throw failure("Report exceeds 64 KiB") }
                input.append(chunk)
            }
            let report: GusttyCustomAgent.Report
            do { report = try JSONDecoder().decode(GusttyCustomAgent.Report.self, from: input) } catch {
                throw failure("Invalid custom harness report JSON")
            }
            guard report.isValid else { throw failure("Invalid custom harness report") }
            let response = try GusttyControlSocket.request(
                .init(command: "agents.custom-report", agentID: agent, customReport: report, agentToken: token),
                path: socket, timeoutSeconds: 0.5)
            FileHandle.standardOutput.write(try response.encoded() + Data([10]))
            return response.ok ? 0 : 1
        } catch {
            FileHandle.standardError.write(Data("Gustty: \(error)\n".utf8))
            return 1
        }
    }

    private static func failure(_ message: String) -> GusttyControlSocket.SocketError { .init(message: message) }
}
