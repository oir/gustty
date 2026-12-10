import Darwin
import Foundation

/// Process and transport mechanics shared by the provider-specific adapters.
/// Argument policies, hook schemas and event decoding stay with each provider.
enum GusttyProviderCLI {
    /// Read the app's effective settings on each launch so reloads also apply
    /// to existing shells. Older/unavailable listeners never disable a check.
    static func versionCheckEnabled(_ provider: GusttyAgentResume.Provider, terminalID: UUID, socket: String) -> Bool {
        guard let response = try? GusttyControlSocket.request(
            .init(command: "integrations.snapshot", terminalID: terminalID), path: socket, timeoutSeconds: 1),
              response.ok, let settings = response.integrationSnapshot?.versionChecks else { return true }
        return settings.isEnabled(for: provider)
    }

    static func findExecutable(_ name: String, environment: [String: String]) throws -> String {
        let directories = environment["PATH"]?.split(separator: ":", omittingEmptySubsequences: false) ?? []
        for directory in directories {
            let path = URL(fileURLWithPath: directory.isEmpty ? "." : String(directory)).appendingPathComponent(name).path
            var isDirectory = ObjCBool(false)
            if FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory), !isDirectory.boolValue,
               FileManager.default.isExecutableFile(atPath: path) { return path }
        }
        throw GusttyControlSocket.SocketError(message: "\(name) was not found on PATH")
    }

    static func checkVersion(_ executable: String, provider: String, requirement: String,
                             timeout: TimeInterval = 5, environment: [String: String]? = nil,
                             accepts: (String) -> Bool) throws {
        let process = Process(), output = Pipe()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = ["--version"]
        if let environment { process.environment = environment }
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        let finished = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in finished.signal() }
        defer {
            try? output.fileHandleForReading.close()
            try? output.fileHandleForWriting.close()
        }
        let deadline = DispatchTime.now() + timeout
        do {
            try process.run()
        } catch {
            throw GusttyControlSocket.SocketError(message: "Could not run \(executable) --version: \(error.localizedDescription)")
        }
        defer {
            if process.isRunning {
                kill(process.processIdentifier, SIGKILL)
                // Allow reaping through the termination handler without an
                // unbounded waitUntilExit on a misbehaving version process.
                _ = finished.wait(timeout: .now() + 0.25)
            }
        }
        try? output.fileHandleForWriting.close()
        let data = try readVersionOutput(output.fileHandleForReading, deadline: deadline, provider: provider)
        guard DispatchTime.now() < deadline, finished.wait(timeout: deadline) == .success else {
            throw GusttyControlSocket.SocketError(message: "Timed out checking the \(provider) version")
        }
        let version = String(data: data, encoding: .utf8) ?? ""
        guard process.terminationStatus == 0, accepts(version) else {
            throw GusttyControlSocket.SocketError(message: "This adapter requires \(requirement)")
        }
    }

    /// Drain while the process runs: neither a full pipe nor inherited stdout
    /// may extend the version probe's deadline. Limit memory before decoding.
    private static func readVersionOutput(_ output: FileHandle, deadline: DispatchTime, provider: String) throws -> Data {
        let fd = output.fileDescriptor
        let flags = fcntl(fd, F_GETFL)
        guard flags >= 0, fcntl(fd, F_SETFL, flags | O_NONBLOCK) == 0 else {
            throw GusttyControlSocket.SocketError("configure \(provider) version output")
        }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while true {
            let now = DispatchTime.now()
            guard now < deadline else {
                throw GusttyControlSocket.SocketError(message: "Timed out checking the \(provider) version")
            }
            let remaining = (deadline.uptimeNanoseconds - now.uptimeNanoseconds + 999_999) / 1_000_000
            var event = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
            let ready = poll(&event, 1, Int32(clamping: remaining))
            if ready < 0 {
                if errno == EINTR { continue }
                throw GusttyControlSocket.SocketError("poll \(provider) version output")
            }
            if ready == 0 { continue }
            let count = read(fd, &buffer, buffer.count)
            if count < 0 {
                if errno == EINTR || errno == EAGAIN { continue }
                throw GusttyControlSocket.SocketError("read \(provider) version output")
            }
            if count == 0 { return data }
            guard count <= 8192 - data.count else {
                throw GusttyControlSocket.SocketError(message: "The \(provider) version output exceeds the 8192-byte limit")
            }
            data.append(contentsOf: buffer.prefix(count))
        }
    }

    static func shellQuote(_ string: String) -> String {
        "'" + string.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    static func replaceProcess(_ executable: String, arguments: [String], provider: String) throws -> Never {
        let argv = ([executable] + arguments).map { strdup($0) } + [nil]
        defer { for pointer in argv { free(pointer) } }
        argv.withUnsafeBufferPointer { _ = execv(executable, $0.baseAddress!) }
        throw GusttyControlSocket.SocketError("launch \(provider)")
    }

    /// Registration belongs to the adapter; exec keeps its tracked PID and TTY.
    /// Failed exec removes the entry before an automatic launcher can fall back.
    static func launchRegistered(_ executable: String, arguments: [String], agentID: UUID,
                                 socket: String, provider: String) throws -> Never {
        setenv("GUSTTY_AGENT_ID", agentID.uuidString, 1)
        setenv("GUSTTY_SOCKET", socket, 1)
        FileHandle.standardError.write(Data("Gustty: review the status hooks with /hooks if \(provider) requests it.\n".utf8))
        do {
            try replaceProcess(executable, arguments: arguments, provider: provider)
        } catch {
            _ = try? GusttyControlSocket.request(.init(command: "agents.remove", agentID: agentID), path: socket)
            unsetenv("GUSTTY_AGENT_ID")
            throw error
        }
    }

    static func readHookInput(_ input: FileHandle) throws -> Data? {
        var data = Data()
        while let chunk = try input.read(upToCount: 8192), !chunk.isEmpty {
            data.append(chunk)
            guard data.count <= 1_048_576 else { return nil }
        }
        return data
    }

    static func hook(environment: [String: String], socket: String,
                     report: (UUID, Data, TimeInterval) throws -> GusttyControlRequest?) -> Int32 {
        // Empty JSON is a no-op, including for Stop and permission events.
        // Never emit the socket response, inject context, or approve a tool.
        defer { print("{}") }
        guard let agent = environment["GUSTTY_AGENT_ID"].flatMap(UUID.init(uuidString:)) else { return 0 }
        let emittedAt = Date().timeIntervalSince1970
        do {
            guard let data = try readHookInput(.standardInput), let request = try report(agent, data, emittedAt) else { return 0 }
            _ = try GusttyControlSocket.request(request, path: socket, timeoutSeconds: 0.5)
        } catch {
            // Status is advisory: malformed input or a closed socket must not
            // interfere with provider permissions or keep a turn running.
        }
        return 0
    }
}
