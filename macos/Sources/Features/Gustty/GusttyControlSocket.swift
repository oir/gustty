import Darwin
import Foundation

enum GusttyControlSocket {
    struct SocketError: Error, CustomStringConvertible {
        let description: String
        init(_ operation: String) { description = "\(operation): \(String(cString: strerror(errno)))" }
        init(message: String) { description = message }
    }

    static var directory: String { "/tmp/gustty-\(geteuid())" }

    // A valid registration can contain 8 KiB of launch options and two 4 KiB
    // paths. Leave room for JSON escaping, field names, identities and framing.
    static let requestLimit = 64 * 1024
    // Reserved for admission rejection, before a command reaches its handler.
    static let busyCode = "server_busy"
    static var busyResponse: GusttyControlResponse { .failure(busyCode, "Gustty control is busy. Try again shortly") }

    static func defaultPath(bundleID: String = Bundle.main.bundleIdentifier ?? "local.gustty.debug") -> String {
        GusttyControlEndpoint.resolve(bundleID: bundleID).path
    }

    // Capture the app-only override before main.swift removes it from child
    // inheritance. GUSTTY_SOCKET belongs to CLI callers, not new app instances.
    static let appEndpoint = GusttyControlEndpoint.resolve(environment: ProcessInfo.processInfo.environment)
    static var appPath: String { appEndpoint.path }

    static func appPath(environment: [String: String], bundleID: String = Bundle.main.bundleIdentifier ?? "local.gustty.debug") -> String {
        GusttyControlEndpoint.resolve(environment: environment, bundleID: bundleID).path
    }

    static func prepareDirectory(_ path: String) throws {
        if mkdir(path, 0o700) != 0 && errno != EEXIST { throw SocketError("create control directory") }
        try checkDirectory(path)
    }

    static func checkDirectory(_ path: String) throws {
        var info = stat()
        guard lstat(path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR,
              info.st_uid == geteuid(), info.st_mode & 0o077 == 0 else {
            throw SocketError(message: "Socket directory must be owned by this user with mode 0700: \(path)")
        }
    }

    static func address(_ path: String) throws -> sockaddr_un {
        var address = sockaddr_un()
        let bytes = Array(path.utf8) + [UInt8(0)]
        guard path.hasPrefix("/"), !path.utf8.contains(0), bytes.count <= MemoryLayout.size(ofValue: address.sun_path) else {
            throw SocketError(message: "Socket path must be absolute and shorter than 104 UTF-8 bytes")
        }
        address.sun_family = sa_family_t(AF_UNIX)
        address.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
        withUnsafeMutableBytes(of: &address.sun_path) { target in
            target.copyBytes(from: bytes)
        }
        return address
    }

    static func configure(_ fd: Int32, timeoutSeconds: TimeInterval = 5) throws {
        var noSignal: Int32 = 1
        var timeout = timeval(tv_sec: Int(timeoutSeconds), tv_usec: Int32(timeoutSeconds.truncatingRemainder(dividingBy: 1) * 1_000_000))
        guard setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &noSignal, socklen_t(MemoryLayout.size(ofValue: noSignal))) == 0,
              setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout.size(ofValue: timeout))) == 0,
              setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &timeout, socklen_t(MemoryLayout.size(ofValue: timeout))) == 0 else {
            throw SocketError("configure socket")
        }
        guard fcntl(fd, F_SETFD, FD_CLOEXEC) == 0 else { throw SocketError("set close-on-exec") }
    }

    static func readFrame(_ fd: Int32, limit: Int, timeoutSeconds: TimeInterval = 5) throws -> Data {
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        let deadline = DispatchTime.now().uptimeNanoseconds + UInt64(timeoutSeconds * 1_000_000_000)
        while true {
            let now = DispatchTime.now().uptimeNanoseconds
            guard now < deadline else { throw SocketError(message: "Timed out reading control message") }
            var event = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
            let remaining = Int32((deadline - now + 999_999) / 1_000_000)
            let ready = poll(&event, 1, remaining)
            if ready < 0 && errno == EINTR { continue }
            guard ready > 0 else { throw SocketError(message: "Timed out reading control message") }
            let count = recv(fd, &buffer, buffer.count, 0)
            if count < 0 && errno == EINTR { continue }
            guard count > 0 else { throw SocketError(message: "Connection closed or timed out before a complete response") }
            data.append(contentsOf: buffer.prefix(count))
            guard data.count <= limit else { throw SocketError(message: "Control message exceeds the size limit") }
            if let newline = data.firstIndex(of: 10) {
                guard newline == data.count - 1 else { throw SocketError(message: "Expected one JSON message per connection") }
                return data.prefix(upTo: newline)
            }
        }
    }

    static func writeFrame(_ fd: Int32, data: Data) throws {
        let frame = data + Data([10])
        try frame.withUnsafeBytes { bytes in
            var offset = 0
            while offset < bytes.count {
                let count = send(fd, bytes.baseAddress!.advanced(by: offset), bytes.count - offset, 0)
                if count < 0 && errno == EINTR { continue }
                guard count > 0 else { throw SocketError("write control message") }
                offset += count
            }
        }
    }

    static func request(_ request: GusttyControlRequest, path: String, timeoutSeconds: TimeInterval = 5) throws -> GusttyControlResponse {
        let data = try JSONEncoder().encode(request)
        let deadline = ProcessInfo.processInfo.systemUptime + timeoutSeconds
        while true {
            let response = try exchange(data, path: path, deadline: deadline)
            // Only an explicit refusal before dispatch is safe to retry. A lost
            // connection/response may follow a completed mutation; never replay it.
            guard !response.ok, response.error?.code == busyCode,
                  deadline - ProcessInfo.processInfo.systemUptime > 0.025 else { return response }
            Thread.sleep(forTimeInterval: min(0.05, (deadline - ProcessInfo.processInfo.systemUptime) / 2))
        }
    }

    private static func exchange(_ data: Data, path: String, deadline: TimeInterval) throws -> GusttyControlResponse {
        let remaining = deadline - ProcessInfo.processInfo.systemUptime
        guard remaining > 0 else { throw SocketError(message: "Timed out waiting for control capacity") }
        var address = try address(path)
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw SocketError("create socket") }
        defer { close(fd) }
        try configure(fd, timeoutSeconds: remaining)
        let connected = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard connected == 0 else { throw SocketError("connect to \(path)") }
        var peerUID: uid_t = 0, peerGID: gid_t = 0
        guard getpeereid(fd, &peerUID, &peerGID) == 0, peerUID == geteuid() else {
            throw SocketError(message: "Control server must belong to the current user")
        }
        try writeFrame(fd, data: data)
        let readBudget = deadline - ProcessInfo.processInfo.systemUptime
        guard readBudget > 0 else { throw SocketError(message: "Timed out waiting for control response") }
        let response = try JSONDecoder().decode(GusttyControlResponse.self,
                                                from: readFrame(fd, limit: 2 * 1024 * 1024, timeoutSeconds: readBudget))
        guard response.version == 1 else { throw SocketError(message: "Unsupported control response version") }
        return response
    }
}

/// A local listener owned by the app. Socket I/O never runs on the UI thread.
/// The private directory, socket permissions, and peer UID limit access to this user.
final class GusttyControlServer: @unchecked Sendable {
    typealias Handler = @Sendable (GusttyControlRequest) async -> GusttyControlResponse
    private let source: DispatchSourceRead
    private let stopped = DispatchGroup()
    // Keep I/O bounded while leaving room to read and reject a burst cleanly
    // when all eight command handlers are occupied.
    private let slots = DispatchSemaphore(value: 32)
    private let handlers = DispatchSemaphore(value: 8)
    private let workers = DispatchQueue(label: "gustty.control.clients", attributes: .concurrent)
    private let handler: Handler

    init(path: String, handler: @escaping Handler) throws {
        var address = try GusttyControlSocket.address(path)
        let parent = (path as NSString).deletingLastPathComponent
        try GusttyControlSocket.prepareDirectory(parent)
        // Hold the lock for the listener's entire lifetime. A second app must
        // never unlink a live endpoint; stale sockets can be removed after a crash.
        let lock = open(path + ".lock", O_CREAT | O_RDWR | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard lock >= 0 else { throw GusttyControlSocket.SocketError("open control lock") }
        var keepLock = false
        defer { if !keepLock { close(lock) } }
        var lockInfo = stat()
        guard fstat(lock, &lockInfo) == 0, lockInfo.st_uid == geteuid(),
              lockInfo.st_mode & S_IFMT == S_IFREG, flock(lock, LOCK_EX | LOCK_NB) == 0 else {
            throw GusttyControlSocket.SocketError(message: "Control endpoint is already in use or its lock is invalid")
        }
        var existing = stat()
        if lstat(path, &existing) == 0 {
            guard existing.st_mode & S_IFMT == S_IFSOCK, existing.st_uid == geteuid() else {
                throw GusttyControlSocket.SocketError(message: "Refusing to replace a non-socket control path")
            }
            guard unlink(path) == 0 else { throw GusttyControlSocket.SocketError("remove stale socket") }
        } else if errno != ENOENT {
            throw GusttyControlSocket.SocketError("inspect control path")
        }
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw GusttyControlSocket.SocketError("create listener") }
        var keepSocket = false, bound = false
        defer {
            if !keepSocket {
                close(fd)
                if bound { unlink(path) }
            }
        }
        try GusttyControlSocket.configure(fd)
        let bindResult = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard bindResult == 0 else { throw GusttyControlSocket.SocketError("bind control socket") }
        bound = true
        guard chmod(path, 0o600) == 0, listen(fd, 32) == 0, fcntl(fd, F_SETFL, O_NONBLOCK) == 0 else {
            throw GusttyControlSocket.SocketError("listen on control socket")
        }
        self.handler = handler
        // App termination waits for this queue's short cancellation handler.
        // Match the UI caller's QoS so that cleanup isn't scheduled below it.
        // Client reads/writes remain on the separate worker queue.
        source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: DispatchQueue(label: "gustty.control.accept", qos: .userInteractive))
        source.setEventHandler { [weak self] in self?.acceptClients(fd) }
        let stopped = self.stopped
        stopped.enter()
        source.setCancelHandler {
            close(fd)
            unlink(path)
            close(lock)
            stopped.leave()
        }
        keepLock = true
        keepSocket = true
        source.resume()
    }

    deinit { source.cancel() }
    func stop() {
        source.cancel()
        // Only wait for the short listener cleanup, never for client I/O.
        stopped.wait()
    }

    private func acceptClients(_ listener: Int32) {
        for _ in 0..<16 {
            let client = accept(listener, nil, nil)
            guard client >= 0 else { return }
            var uid: uid_t = 0, gid: gid_t = 0
            guard getpeereid(client, &uid, &gid) == 0, uid == geteuid() else {
                close(client)
                continue
            }
            guard slots.wait(timeout: .now()) == .success else {
                // No unbounded rejection queue or blocking I/O on the accept
                // queue. Fresh sockets have space for this small response.
                if (try? GusttyControlSocket.configure(client)) != nil,
                   fcntl(client, F_SETFL, O_NONBLOCK) == 0 {
                    try? GusttyControlSocket.writeFrame(client, data: GusttyControlSocket.busyResponse.encoded())
                }
                close(client)
                continue
            }
            workers.async { [self] in
                do {
                    // Accepted sockets must be blocking even if a platform inherits
                    // the listener's flags. Reads/writes have a five-second timeout.
                    guard fcntl(client, F_SETFL, 0) == 0 else { throw GusttyControlSocket.SocketError("configure client") }
                    try GusttyControlSocket.configure(client)
                    let data = try GusttyControlSocket.readFrame(client, limit: GusttyControlSocket.requestLimit)
                    let request = try JSONDecoder().decode(GusttyControlRequest.self, from: data)
                    guard handlers.wait(timeout: .now()) == .success else {
                        finish(client, response: GusttyControlSocket.busyResponse)
                        return
                    }
                    Task {
                        let response = await handler(request)
                        workers.async { [self] in
                            finish(client, response: response)
                            handlers.signal()
                        }
                    }
                } catch {
                    finish(client, response: .failure("invalid_request", String(describing: error)))
                }
            }
        }
    }

    private func finish(_ client: Int32, response: GusttyControlResponse) {
        defer { close(client); slots.signal() }
        try? GusttyControlSocket.writeFrame(client, data: response.encoded())
    }
}
