import Darwin
import Foundation
import Testing
@testable import Ghostty

struct GusttyControlSocketTests {
    private func endpoint() -> String { "/tmp/tsty-\(UUID().uuidString)/control.sock" }

    private actor HandlerGate {
        var calls: [String] = []
        private var waiters: [CheckedContinuation<Void, Never>] = []
        private var opened = false
        func handle(_ command: String) async -> GusttyControlResponse {
            calls.append(command)
            if command == "hold", !opened { await withCheckedContinuation { waiters.append($0) } }
            return .init(ok: true)
        }
        func release() {
            opened = true
            waiters.forEach { $0.resume() }
            waiters.removeAll()
        }
    }

    @Test func overloadRetriesOnlyRejectedCommandsWithinTheCallersBudget() async throws {
        let path = endpoint(), gate = HandlerGate()
        defer { try? FileManager.default.removeItem(atPath: (path as NSString).deletingLastPathComponent) }
        let server = try GusttyControlServer(path: path) { await gate.handle($0.command) }
        defer { server.stop() }
        let held = (0..<8).map { _ in Task.detached { try GusttyControlSocket.request(.init(command: "hold"), path: path) } }
        defer { Task { await gate.release() } }
        for _ in 0..<100 where await gate.calls.count < 8 { try await Task.sleep(for: .milliseconds(10)) }
        #expect(await gate.calls.count == 8)
        let start = ProcessInfo.processInfo.systemUptime
        let busy = try await Task.detached {
            try GusttyControlSocket.request(.init(command: "must-not-run"), path: path, timeoutSeconds: 0.1)
        }.value
        #expect(busy.error?.code == GusttyControlSocket.busyCode)
        #expect(ProcessInfo.processInfo.systemUptime - start < 0.5)
        #expect(await gate.calls.count == 8)
        let burst = (0..<16).map { index in Task.detached {
            try GusttyControlSocket.request(.init(command: "create-\(index)"), path: path, timeoutSeconds: 1)
        } }
        try await Task.sleep(for: .milliseconds(100))
        #expect(await gate.calls.count == 8)
        await gate.release()
        for task in held + burst { #expect(try await task.value.ok) }
        let calls = await gate.calls
        for index in 0..<16 { #expect(calls.filter { $0 == "create-\(index)" }.count == 1) }
        #expect(!calls.contains("must-not-run"))
    }

    @Test func timedOutResponsesDoNotReplayPossiblyCompletedMutations() async throws {
        let path = endpoint(), gate = HandlerGate()
        defer { try? FileManager.default.removeItem(atPath: (path as NSString).deletingLastPathComponent) }
        let server = try GusttyControlServer(path: path) { request in
            let response = await gate.handle(request.command)
            try? await Task.sleep(for: .milliseconds(150))
            return response
        }
        defer { server.stop() }
        let failed = await Task.detached {
            do {
                _ = try GusttyControlSocket.request(.init(command: "create-once"), path: path, timeoutSeconds: 0.05)
                return false
            } catch { return true }
        }.value
        #expect(failed)
        try await Task.sleep(for: .milliseconds(200))
        #expect(await gate.calls == ["create-once"])
    }

    @Test func slowClientsCannotCreateUnboundedReaders() async throws {
        let path = endpoint()
        defer { try? FileManager.default.removeItem(atPath: (path as NSString).deletingLastPathComponent) }
        let server = try GusttyControlServer(path: path) { _ in .failure("unexpected_dispatch", "Incomplete request") }
        defer { server.stop() }
        var clients: [Int32] = []
        defer { clients.forEach { close($0) } }
        for _ in 0..<32 {
            let client = socket(AF_UNIX, SOCK_STREAM, 0)
            #expect(client >= 0)
            clients.append(client)
            try GusttyControlSocket.configure(client)
            var address = try GusttyControlSocket.address(path)
            let result = withUnsafePointer(to: &address) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(client, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
            }
            #expect(result == 0)
            // Occupy a reader without completing its JSON frame.
            #expect("{".withCString { send(client, $0, 1, 0) } == 1)
        }
        try await Task.sleep(for: .milliseconds(100))
        let response = try await Task.detached {
            try GusttyControlSocket.request(.init(command: "list"), path: path, timeoutSeconds: 0.1)
        }.value
        #expect(response.error?.code == GusttyControlSocket.busyCode)
    }

    @Test func appStartupPublishesItsEndpointAndConsumesTheListenerOverride() throws {
        let exported = try #require(getenv("GUSTTY_SOCKET"))
        #expect(String(cString: exported) == GusttyControlSocket.appPath)
        #expect(getenv("GUSTTY_APP_SOCKET") == nil)
    }

    @Test func appListenerIgnoresInheritedClientEndpointAndUsesItsOwnIdentity() throws {
        let inherited = ["GUSTTY_SOCKET": "/tmp/parent.sock", "GUSTTY_TERMINAL_ID": UUID().uuidString]
        let own = GusttyControlSocket.defaultPath(bundleID: "local.gustty.child")
        #expect(GusttyControlSocket.appPath(environment: inherited, bundleID: "local.gustty.child") == own)
        var explicit = inherited
        explicit["GUSTTY_APP_SOCKET"] = "/tmp/isolated.sock"
        #expect(GusttyControlSocket.appPath(environment: explicit, bundleID: "local.gustty.child") == "/tmp/isolated.sock")
        // The same environment still targets the parent for CLI invocations.
        #expect(try GusttyCLI.parse(["terminals", "list"], environment: explicit).path == "/tmp/parent.sock")
        #expect(try GusttyCLI.parse(["--socket", "/tmp/other.sock", "terminals", "list"], environment: explicit).path == "/tmp/other.sock")
    }

    @Test func roundTripAndEndpointCollision() async throws {
        let path = endpoint()
        defer { try? FileManager.default.removeItem(atPath: (path as NSString).deletingLastPathComponent) }
        let server = try GusttyControlServer(path: path) { request in
            .failure("fixture", request.command)
        }
        defer { server.stop() }
        let response = try await Task.detached {
            try GusttyControlSocket.request(.init(command: "list"), path: path)
        }.value
        #expect(response.error?.code == "fixture")
        #expect(response.error?.message == "list")
        #expect(throws: (any Error).self) {
            try GusttyControlServer(path: path) { _ in .init(ok: true) }
        }
        // A failed second listener must leave the original app reachable.
        let stillListening = try await Task.detached {
            try GusttyControlSocket.request(.init(command: "inspect"), path: path)
        }.value
        #expect(stillListening.error?.message == "inspect")
        var info = stat()
        #expect(lstat(path, &info) == 0)
        #expect(info.st_mode & 0o777 == 0o600)
        #expect(info.st_uid == geteuid())
    }

    @Test func normalStopRemovesSocketAndAllowsRestart() async throws {
        let path = endpoint()
        defer { try? FileManager.default.removeItem(atPath: (path as NSString).deletingLastPathComponent) }
        let server = try GusttyControlServer(path: path) { _ in .init(ok: true, terminals: []) }
        server.stop()
        for _ in 0..<100 where FileManager.default.fileExists(atPath: path) {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(!FileManager.default.fileExists(atPath: path))
        let restarted = try GusttyControlServer(path: path) { _ in .init(ok: true, terminals: []) }
        defer { restarted.stop() }
        let response = try await Task.detached {
            try GusttyControlSocket.request(.init(command: "list"), path: path)
        }.value
        #expect(response.ok && response.terminals == [])
    }

    @Test(arguments: [GusttyAgentResume.Provider.codex, .claude])
    func largestValidResumeContextFitsTheRequest(provider: GusttyAgentResume.Provider) async throws {
        let path = endpoint()
        defer { try? FileManager.default.removeItem(atPath: (path as NSString).deletingLastPathComponent) }
        let option = provider == .codex ? "--profile" : "--agent"
        // Exercise all three size bounds, with characters that expand in JSON.
        let context = GusttyAgentResume.Context(
            provider: provider,
            workingDirectory: "/" + String(repeating: "\\", count: 4095),
            options: ["--model", String(repeating: "\"", count: 4096), option,
                      String(repeating: "\\", count: 8192 - 7 - 4096 - option.utf8.count)],
            configurationDirectory: "/" + String(repeating: "\"", count: 4095))
        #expect(context.isValid)
        let request = GusttyControlRequest(command: "agents.register-\(provider.rawValue)", terminalID: UUID(),
                                           name: provider.rawValue, processID: getpid(), resumeContext: context)
        #expect(try JSONEncoder().encode(request).count > 16 * 1024)
        let server = try GusttyControlServer(path: path) { received in
            .init(ok: received.resumeContext == context && received.terminalID == request.terminalID)
        }
        defer { server.stop() }
        let response = try await Task.detached { try GusttyControlSocket.request(request, path: path) }.value
        #expect(response.ok)
    }

    @Test func serverRejectsRequestsAboveTheLimitBeforeDispatch() async throws {
        let path = endpoint()
        defer { try? FileManager.default.removeItem(atPath: (path as NSString).deletingLastPathComponent) }
        let server = try GusttyControlServer(path: path) { _ in .failure("unexpected_dispatch", "Oversized request reached handler") }
        defer { server.stop() }
        let response = try await Task.detached {
            try GusttyControlSocket.request(.init(command: "list", name: String(repeating: "x", count: GusttyControlSocket.requestLimit)), path: path)
        }.value
        #expect(response.error?.code == "invalid_request")
        #expect(response.error?.message == "Control message exceeds the size limit")
    }

    @Test func refusesUnsafeDirectoryAndExistingFile() throws {
        let path = endpoint()
        let directory = (path as NSString).deletingLastPathComponent
        defer { try? FileManager.default.removeItem(atPath: directory) }
        try FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: false)
        #expect(chmod(directory, 0o755) == 0)
        #expect(throws: (any Error).self) {
            try GusttyControlServer(path: path) { _ in .init(ok: true) }
        }
        #expect(chmod(directory, 0o700) == 0)
        try Data("keep".utf8).write(to: URL(fileURLWithPath: path))
        #expect(throws: (any Error).self) {
            try GusttyControlServer(path: path) { _ in .init(ok: true) }
        }
        #expect(try String(contentsOfFile: path, encoding: .utf8) == "keep")
    }

    @Test func missingServerAndOverlongPathsFail() {
        #expect(throws: (any Error).self) {
            try GusttyControlSocket.request(.init(command: "list"), path: endpoint())
        }
        #expect(throws: (any Error).self) { try GusttyControlSocket.address("/" + String(repeating: "x", count: 104)) }
    }

    @Test func framingPreservesPayloadAndRejectsOversizedMessages() throws {
        var sockets: [Int32] = [-1, -1]
        guard socketpair(AF_UNIX, SOCK_STREAM, 0, &sockets) == 0 else {
            throw GusttyControlSocket.SocketError("create test socket pair")
        }
        defer { sockets.forEach { close($0) } }
        try sockets.forEach { try GusttyControlSocket.configure($0) }
        let payload = Data(#"{"title":"hello\nworld"}"#.utf8)
        try GusttyControlSocket.writeFrame(sockets[0], data: payload)
        #expect(try GusttyControlSocket.readFrame(sockets[1], limit: 1024) == payload)
        try GusttyControlSocket.writeFrame(sockets[0], data: Data(repeating: 65, count: 256))
        #expect(throws: (any Error).self) { try GusttyControlSocket.readFrame(sockets[1], limit: 128) }
    }

    @Test func commandLineRequiresExplicitValidTargets() throws {
        let id = UUID()
        let command = try GusttyCLI.parse(["--socket", "/tmp/explicit", "terminals", "focus", id.uuidString],
                                          environment: ["GUSTTY_SOCKET": "/tmp/environment"])
        #expect(command.path == "/tmp/explicit")
        #expect(command.request.terminalID == id)
        #expect(try GusttyCLI.parse(["terminals", "list"], environment: ["GUSTTY_SOCKET": "/tmp/env"]).path == "/tmp/env")
        for args in [["terminals", "focus"], ["terminals", "focus", "bad-id"],
                     ["terminals", "close", id.uuidString], ["terminals", "list", "extra"]] {
            #expect(throws: (any Error).self) { try GusttyCLI.parse(args, environment: [:]) }
        }
    }
}
