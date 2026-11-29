import Darwin
import Foundation

/// A foreground terminal command with short control requests. Waiting never
/// occupies a server connection or starts a second application runtime.
enum GusttyForegroundUtilityCLI {
    static func runIfRequested(_ arguments: [String], environment: [String: String]) -> Int32? {
        var args = arguments
        var path = environment["GUSTTY_SOCKET"] ?? GusttyControlSocket.defaultPath()
        if args.first == "--socket", args.count >= 2 {
            path = args[1]
            args.removeFirst(2)
        }
        guard args.first == "utility" else { return nil }
        if args == ["utility", "list"] {
            do {
                let response = try GusttyControlSocket.request(.init(command: "utility.list"), path: path)
                guard let output = String(data: try response.encoded(), encoding: .utf8) else {
                    return fail("Invalid utility list response", status: 3)
                }
                print(output)
                return response.ok ? 0 : 1
            } catch { return fail(String(describing: error), status: 3) }
        }
        if args.count >= 2, args[1] == "inspect" {
            guard args.count == 3 || (args.count == 4 && args[3] == "--load"),
                  GusttyExtensionName.isValid(args[2]), !GusttyExtensionName.isReserved(args[2]) else {
                return fail("Use utility inspect NAME [--load] with an installed extension name", status: 2)
            }
            do {
                let command = args.count == 4 ? "utility.inspect-load" : "utility.inspect"
                let response = try GusttyControlSocket.request(.init(command: command, name: args[2]), path: path)
                guard !response.ok || response.extensionInfo != nil,
                      let output = String(data: try response.encoded(), encoding: .utf8) else {
                    return fail("Invalid extension inspection response", status: 3)
                }
                print(output)
                return response.ok ? 0 : 1
            } catch { return fail(String(describing: error), status: 3) }
        }
        if args.count == 4, args[1] == "invoke", let pane = UUID(uuidString: args[2]) {
            guard GusttyNativeExtension.isJSONObject(Data(args[3].utf8), limit: 2048) else {
                return fail("Use a JSON command object of at most 2 KiB", status: 2)
            }
            do {
                let response = try GusttyControlSocket.request(.init(command: "utility.invoke", paneID: pane, utilityCommand: args[3]), path: path)
                guard response.ok else { return fail(response.error?.message ?? "Utility command failed", status: 1) }
                guard let output = response.utilityResult, GusttyNativeExtension.isJSONObject(Data(output.utf8)) else {
                    return fail("Invalid utility command response", status: 3)
                }
                print(output)
                return 0
            } catch { return fail(String(describing: error), status: 3) }
        }
        if args.count >= 2, args[1] == "--extension" {
            return fail("Path-based loading was removed. Use Gustty > Install Extension…, then utility NAME", status: 2)
        }
        guard args.count == 2, GusttyExtensionName.isValid(args[1]),
              !["list", "invoke"].contains(args[1]) else {
            return fail("Use utility NAME, utility list, utility inspect NAME [--load], or utility invoke PANE_UUID JSON", status: 2)
        }
        let builtin = GusttyUtilityKind(rawValue: args[1]).flatMap { GusttyUtilityKind.builtins.contains($0) ? $0 : nil }
        let kind = builtin ?? .nativeExtension
        let name = builtin == nil ? args[1] : nil
        guard let terminal = environment["GUSTTY_TERMINAL_ID"].flatMap(UUID.init(uuidString:)),
              isatty(STDIN_FILENO) == 1, isatty(STDOUT_FILENO) == 1,
              tcgetpgrp(STDIN_FILENO) == getpgrp() else {
            return fail("Run this utility as a foreground command inside a Gustty terminal", status: 2)
        }
        let token = UUID()
        do {
            let command = name == nil ? "utility.open-\(kind.rawValue)" : "utility.open-named"
            var response = try GusttyControlSocket.request(
                .init(command: command, terminalID: terminal, name: name, processID: getpid(),
                      utilityToken: token), path: path)
            while true {
                guard response.ok else { return fail(response.error?.message ?? "Utility request failed", status: 1) }
                guard let session = response.utilitySession, session.id == token, session.terminalID == terminal,
                      !session.isActive || session.kind == kind else {
                    return fail("Invalid utility session response", status: 3)
                }
                if !session.isActive { return 0 }
                Thread.sleep(forTimeInterval: 0.2)
                response = try pollStatus {
                    try GusttyControlSocket.request(
                        .init(command: "utility.status", terminalID: terminal, utilityToken: token), path: path)
                }
            }
        } catch {
            return fail(String(describing: error), status: 3)
        }
    }

    /// Retry only the read-only status request, never opening a second session.
    /// Three bounded socket attempts tolerate short stalls without waiting forever.
    static func pollStatus(pause: () -> Void = { Thread.sleep(forTimeInterval: 0.2) },
                           request: () throws -> GusttyControlResponse) throws -> GusttyControlResponse {
        var failures = 0
        while true {
            do { return try request() } catch {
                failures += 1
                if failures == 3 { throw error }
                pause()
            }
        }
    }

    private static func fail(_ message: String, status: Int32) -> Int32 {
        FileHandle.standardError.write(Data("Gustty: \(message)\n".utf8))
        return status
    }
}
