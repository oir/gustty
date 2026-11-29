import Darwin
import Foundation

enum GusttyExtensionName {
    static func isValid(_ name: String) -> Bool {
        name.range(of: #"\A[a-z][a-z0-9_-]{0,63}\z"#, options: .regularExpression) != nil
    }

    static func isReserved(_ name: String) -> Bool { ["agenda", "tasks", "list", "inspect", "invoke"].contains(name) }
}

/// Installation is a local UI operation, never a control-socket command.
/// Receipts authorize a copied bundle version, not its editable source path.
struct GusttyExtensionInstallation: Sendable {
    static let shared = Self(root: defaultRoot)
    let root: URL
    var bundles: URL { root.appendingPathComponent("Extensions", isDirectory: true) }
    private var receiptsURL: URL { root.appendingPathComponent("ExtensionApprovals.json") }

    private static var defaultRoot: URL {
        #if DEBUG
        // Only isolated XCTest apps can redirect storage. Never read/write the
        // person's installations from a desktop fixture.
        if Bundle.main.bundleIdentifier?.hasPrefix("local.gustty.i1tests.") == true,
           let path = ProcessInfo.processInfo.environment["GUSTTY_TEST_EXTENSION_ROOT"], path.hasPrefix("/") {
            return URL(fileURLWithPath: path, isDirectory: true)
        }
        #endif
        return FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Gustty", isDirectory: true)
    }

    struct Receipt: Codable { let identifier: String; let fingerprint: String }
    struct Prepared: Sendable {
        let staging: URL
        let bundle: URL
        let metadata: GusttyExtensionBundle
        let replacing: Bool
        fileprivate let lease: GusttyExtensionInstallationLease
        var recoveryCopy: URL? {
            let previous = staging.appendingPathComponent("previous.gustty", isDirectory: true)
            return (try? FileManager.default.attributesOfItem(atPath: previous.path)) == nil ? nil : previous
        }
        func discard() {
            defer { lease.release() }
            // Preserve the previous installation if a failed rollback left it here.
            guard recoveryCopy == nil else { return }
            try? FileManager.default.removeItem(at: staging)
        }
    }

    struct Cleanup: Sendable {
        var recoveryCopies: [URL] = []
        var failures: [String] = []
    }

    /// A process lock covers staging, approval and installation. A new app may
    /// sweep abandoned snapshots only when no other installer is using them.
    /// Quitting or crashing releases the lock without needing a PID heuristic.
    func cleanupStaging() throws -> Cleanup {
        guard FileManager.default.fileExists(atPath: root.path) else { return .init() }
        try checkDirectory(root)
        guard let lease = try GusttyExtensionInstallationLease.acquire(root: root) else { return .init() }
        defer { lease.release() }
        var result = Cleanup()
        let prefix = ".extension-install-"
        for staging in try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil).sorted(by: { $0.path < $1.path }) {
            let name = staging.lastPathComponent
            guard name.hasPrefix(prefix), UUID(uuidString: String(name.dropFirst(prefix.count))) != nil else { continue }
            do {
                // Never follow symlinks, or remove an unrelated file/directory.
                try checkDirectory(staging)
                let previous = staging.appendingPathComponent("previous.gustty", isDirectory: true)
                if (try? FileManager.default.attributesOfItem(atPath: previous.path)) != nil {
                    result.recoveryCopies.append(previous)
                } else {
                    try FileManager.default.removeItem(at: staging)
                }
            } catch { result.failures.append("\(staging.path): \(error.localizedDescription)") }
        }
        return result
    }

    func installedNames() throws -> [String] {
        guard FileManager.default.fileExists(atPath: root.path) else { return [] }
        try checkDirectory(root)
        guard FileManager.default.fileExists(atPath: bundles.path) else { return [] }
        try checkDirectory(bundles)
        let receipts = try readReceipts()
        return try FileManager.default.contentsOfDirectory(at: bundles, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "gustty" && receipts[$0.deletingPathExtension().lastPathComponent] != nil }
            .map { $0.deletingPathExtension().lastPathComponent }
            .filter { GusttyExtensionName.isValid($0) && !GusttyExtensionName.isReserved($0) }.sorted()
    }

    /// Checks the entire copied bundle before any native code is loaded.
    func approvedBundle(named name: String) throws -> (URL, GusttyExtensionBundle) {
        guard GusttyExtensionName.isValid(name), !GusttyExtensionName.isReserved(name) else {
            throw failure("Use the name of an installed extension")
        }
        guard FileManager.default.fileExists(atPath: root.path), FileManager.default.fileExists(atPath: bundles.path) else {
            throw failure("Install \(name) using Gustty > Install Extension… before opening it")
        }
        try checkDirectory(root)
        try checkDirectory(bundles)
        guard let receipt = try readReceipts()[name] else {
            throw failure("Install \(name) using Gustty > Install Extension… before opening it")
        }
        let url = bundles.appendingPathComponent(name + ".gustty", isDirectory: true)
        let metadata = try GusttyExtensionBundle.inspect(url)
        guard metadata.identifier == receipt.identifier, metadata.fingerprint == receipt.fingerprint else {
            throw failure("\(name) has changed since approval. Use Gustty > Install Extension… to approve an update")
        }
        return (url, metadata)
    }

    /// Stage first, then ask the person about exactly this snapshot. A source
    /// rebuild while the confirmation is open cannot change what gets approved.
    func prepare(_ source: URL) throws -> Prepared {
        let original = try GusttyExtensionBundle.inspect(source)
        try ensureDirectories()
        guard let lease = try GusttyExtensionInstallationLease.acquire(root: root) else {
            throw failure("Another extension installation is in progress. Finish or cancel it before trying again")
        }
        let staging = root.appendingPathComponent(".extension-install-\(UUID())", isDirectory: true)
        try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: false,
                                               attributes: [.posixPermissions: 0o700])
        do {
            let bundle = staging.appendingPathComponent(original.name + ".gustty", isDirectory: true)
            try FileManager.default.copyItem(at: source, to: bundle)
            let snapshot = try GusttyExtensionBundle.inspect(bundle)
            guard snapshot.fingerprint == original.fingerprint else { throw failure("The source changed while copying. Try again") }
            let receipts = try readReceipts()
            guard !receipts.contains(where: { $0.key != snapshot.name && $0.value.identifier == snapshot.identifier }) else {
                throw failure("An extension with this bundle identifier is already installed under another name")
            }
            if let existing = receipts[snapshot.name], existing.identifier != snapshot.identifier {
                throw failure("That name already belongs to another extension. Rename the source bundle before installing")
            }
            return .init(staging: staging, bundle: bundle, metadata: snapshot,
                         replacing: FileManager.default.fileExists(atPath: bundles.appendingPathComponent(snapshot.name + ".gustty").path),
                         lease: lease)
        } catch {
            try? FileManager.default.removeItem(at: staging)
            throw error
        }
    }

    /// Caller must obtain UI approval for this Prepared value first.
    func install(_ prepared: Prepared, manager: FileManager = .default) throws {
        defer { prepared.lease.release() }
        try checkDirectory(root)
        try checkDirectory(bundles)
        guard prepared.staging.deletingLastPathComponent().path == root.path,
              prepared.bundle.deletingLastPathComponent().path == prepared.staging.path,
              try GusttyExtensionBundle.inspect(prepared.bundle).fingerprint == prepared.metadata.fingerprint else {
            throw failure("The staged extension changed. Choose the source bundle again")
        }
        var receipts = try readReceipts()
        let metadata = prepared.metadata
        guard !receipts.contains(where: { $0.key != metadata.name && $0.value.identifier == metadata.identifier }),
              receipts[metadata.name].map({ $0.identifier == metadata.identifier }) ?? true else {
            throw failure("The installed extensions changed. Choose the source bundle again")
        }
        let destination = bundles.appendingPathComponent(metadata.name + ".gustty", isDirectory: true)
        let previous = prepared.staging.appendingPathComponent("previous.gustty", isDirectory: true)
        // Finish writing and securing the new receipt before changing the live
        // installation. No fallible work may follow publication of this file.
        let stagedReceipts = prepared.staging.appendingPathComponent("ExtensionApprovals.json")
        receipts[metadata.name] = .init(identifier: metadata.identifier, fingerprint: metadata.fingerprint)
        try JSONEncoder().encode(receipts).write(to: stagedReceipts, options: .withoutOverwriting)
        try manager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: stagedReceipts.path)
        let exists = (try? manager.attributesOfItem(atPath: destination.path)) != nil
        if exists { try manager.moveItem(at: destination, to: previous) }
        do {
            try manager.moveItem(at: prepared.bundle, to: destination)
            // Both paths live under root, so rename atomically publishes the
            // prepared file with its final permissions, replacing any old receipt.
            guard rename(stagedReceipts.path, receiptsURL.path) == 0 else {
                throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno), userInfo: [NSFilePathErrorKey: receiptsURL.path])
            }
            try? manager.removeItem(at: previous)
        } catch {
            try? manager.removeItem(at: destination)
            if exists { try? manager.moveItem(at: previous, to: destination) }
            if let recovery = prepared.recoveryCopy {
                throw failure("\(error.localizedDescription)\n\nThe previous extension could not be restored. Its recovery copy is kept at:\n\(recovery.path)")
            }
            throw error
        }
    }

    private func readReceipts() throws -> [String: Receipt] {
        guard FileManager.default.fileExists(atPath: receiptsURL.path) else { return [:] }
        let attributes = try FileManager.default.attributesOfItem(atPath: receiptsURL.path)
        guard attributes[.type] as? FileAttributeType == .typeRegular,
              ((attributes[.size] as? NSNumber)?.intValue ?? Int.max) <= 1_048_576 else { throw failure("Invalid extension approval file") }
        return try JSONDecoder().decode([String: Receipt].self, from: Data(contentsOf: receiptsURL))
    }

    private func ensureDirectories() throws {
        for url in [root, bundles] {
            if !FileManager.default.fileExists(atPath: url.path) {
                try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            }
            try checkDirectory(url)
        }
    }

    private func checkDirectory(_ url: URL) throws {
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        guard attributes[.type] as? FileAttributeType == .typeDirectory,
              (attributes[.ownerAccountID] as? NSNumber)?.uint32Value == geteuid(),
              let mode = attributes[.posixPermissions] as? NSNumber, mode.intValue & 0o022 == 0 else {
            throw failure("Extension storage must be a directory owned by you and not writable by other users")
        }
    }

    private func failure(_ message: String) -> GusttyNativeExtensionError {
        .init(code: "extension_install_required", message: message)
    }
}

/// Shared by Prepared copies crossing task boundaries; release is idempotent.
private final class GusttyExtensionInstallationLease: @unchecked Sendable {
    private let mutex = NSLock()
    private var descriptor: Int32

    private init(_ descriptor: Int32) { self.descriptor = descriptor }
    deinit { release() }

    static func acquire(root: URL) throws -> GusttyExtensionInstallationLease? {
        let path = root.appendingPathComponent(".extension-install.lock").path
        let descriptor = open(path, O_CREAT | O_RDWR | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard descriptor >= 0 else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }
        var keep = false
        defer { if !keep { close(descriptor) } }
        var info = stat()
        guard fstat(descriptor, &info) == 0, info.st_uid == geteuid(),
              info.st_mode & S_IFMT == S_IFREG, info.st_mode & 0o022 == 0 else {
            throw GusttyNativeExtensionError(code: "extension_install_required", message: "Invalid extension installation lock")
        }
        guard flock(descriptor, LOCK_EX | LOCK_NB) == 0 else {
            if errno == EWOULDBLOCK { return nil }
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
        }
        keep = true
        return .init(descriptor)
    }

    func release() {
        mutex.lock()
        defer { mutex.unlock() }
        if descriptor >= 0 { close(descriptor); descriptor = -1 }
    }
}
