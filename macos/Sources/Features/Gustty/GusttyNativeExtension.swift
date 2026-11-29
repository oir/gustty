import AppKit

struct GusttyNativeExtensionError: Error, LocalizedError, Codable, Sendable {
    let code: String
    let message: String
    var errorDescription: String? { message }
}

/// A deliberately small native bundle host. Loaded code stays resident until
/// app exit; replacing a loaded bundle requires restarting Gustty.
@MainActor
final class GusttyNativeExtensionLoader {
    static let shared = GusttyNativeExtensionLoader()
    private var loaded: [URL: GusttyNativeExtension] = [:]
    private var resident: [URL: GusttyExtensionBundle] = [:]
    private var loadErrors: [URL: GusttyNativeExtensionError] = [:]
    private let installation: GusttyExtensionInstallation

    init(installation: GusttyExtensionInstallation = .shared) { self.installation = installation }

    func load(_ name: String, expectedIdentifier: String? = nil) throws -> GusttyNativeExtension {
        // This is the only native loading entry point, including for callers
        // which bypass the CLI and send requests directly to the socket.
        let (url, metadata) = try installation.approvedBundle(named: name)
        let identifier = metadata.identifier, fingerprint = metadata.fingerprint
        // Restoration records never authorize code or select arbitrary paths.
        // Reject a different extension at the saved name before loading code.
        if let expectedIdentifier, identifier != expectedIdentifier {
            throw failure("The installed extension no longer matches the saved pane")
        }
        guard let bundle = Bundle(url: url) else { throw failure("Invalid installed bundle") }
        if let previous = resident[url], previous.fingerprint != fingerprint {
            throw failure("This utility was rebuilt. Restart Gustty to load the new version")
        }
        if let existing = loaded[url] {
            return existing
        }
        if let error = loadErrors[url] { throw error }
        guard !resident.contains(where: { $0.key != url && $0.value.identifier == identifier }) else {
            throw failure("A utility with this identifier is already loaded from another path. Restart Gustty to change it")
        }
        try bundle.loadAndReturnError()
        // Even a failed handshake leaves executable code registered with the
        // runtime. Never try to replace that image in this process.
        resident[url] = metadata
        do {
            guard let type = bundle.principalClass as? any GusttyUtilityExtensionV3.Type else {
                throw failure("The bundle's principal class must implement GusttyUtilityExtensionV3")
            }
            let instance = type.createExtension()
            guard instance.apiVersion == 3, instance.identifier == identifier,
                  !instance.title.isEmpty, instance.title.count <= 100,
                  instance.title.rangeOfCharacter(from: .controlCharacters) == nil else {
                throw failure("The utility's API version, identifier or title does not match its bundle")
            }
            let result = try GusttyNativeExtension(name: name, bundle: bundle, instance: instance, fingerprint: fingerprint)
            loaded[url] = result
            return result
        } catch {
            let error = error as? GusttyNativeExtensionError ?? failure(error.localizedDescription)
            loadErrors[url] = error
            throw error
        }
    }

    /// Metadata-only by default. Explicit loading discovers the runtime catalog
    /// without creating a view, invoking an action, or changing terminal focus.
    func inspect(_ name: String, load: Bool = false) throws -> GusttyExtensionInspection {
        let (url, metadata) = try installation.approvedBundle(named: name)
        var attemptedError: GusttyNativeExtensionError?
        let previous = resident[url] ?? resident.values.first { $0.identifier == metadata.identifier }
        if load, previous == nil {
            do { _ = try self.load(name) } catch {
                attemptedError = error as? GusttyNativeExtensionError ?? failure(error.localizedDescription)
            }
        }
        let active = resident[url].map { (key: url, value: $0) }
            ?? resident.first { $0.value.identifier == metadata.identifier }
        let module = active.flatMap { loaded[$0.key] }
        return .init(installed: metadata, loaded: active?.value,
            restartRequired: active.map { $0.key != url || $0.value.fingerprint != metadata.fingerprint } ?? false,
            actions: module.map { module in module.actions.map {
                .init(id: $0.id, title: $0.title, keybindingAction: "extension:\(module.name):\($0.id)")
            } }, loadError: attemptedError ?? active.flatMap { loadErrors[$0.key] })
    }

    private func failure(_ message: String) -> GusttyNativeExtensionError {
        .init(code: "extension_load_failed", message: message)
    }
}

struct GusttyExtensionInspection: Codable, Sendable {
    struct Action: Codable, Equatable, Sendable {
        let id: String
        let title: String
        let keybindingAction: String
    }
    let installed: GusttyExtensionBundle
    /// Captured when code became resident, including a failed SDK handshake.
    let loaded: GusttyExtensionBundle?
    let restartRequired: Bool
    /// nil means no usable catalog is loaded; [] means no configurable actions.
    let actions: [Action]?
    let loadError: GusttyNativeExtensionError?
}

@MainActor
final class GusttyNativeExtension {
    let name: String
    let bundle: Bundle
    let instance: any GusttyUtilityExtensionV3
    let fingerprint: String
    let actions: [GusttyExtensionAction]
    var identifier: String { instance.identifier }
    var title: String { instance.title }
    var symbol: String { instance.symbol }

    init(name: String, bundle: Bundle, instance: any GusttyUtilityExtensionV3, fingerprint: String) throws {
        if instance.performAction(_:in:) != nil, let catalog = instance.actions {
            actions = try GusttyExtensionAction.catalog(catalog)
        } else {
            actions = []
        }
        self.name = name
        self.bundle = bundle
        self.instance = instance
        self.fingerprint = fingerprint
    }

    @discardableResult
    func performAction(_ id: String, in view: NSView) -> Bool {
        guard actions.contains(where: { $0.id == id }), let perform = instance.performAction(_:in:) else { return false }
        perform(id, view)
        return true
    }

    var supportsRestoration: Bool {
        instance.restorationState(for:) != nil && instance.makeView(context:restorationState:) != nil
    }

    func restorationState(for view: NSView) -> GusttyExtensionRestoration? {
        guard supportsRestoration, let state = instance.restorationState?(for: view) ?? nil else { return nil }
        let snapshot = GusttyExtensionRestoration(name: name, identifier: identifier, state: state)
        return snapshot.isValid ? snapshot : nil
    }

    func invoke(_ json: String, in view: NSView) throws -> String {
        let request = Data(json.utf8)
        guard Self.isJSONObject(request, limit: 2048) else {
            throw GusttyNativeExtensionError(code: "invalid_request", message: "Use a JSON command object of at most 2 KiB")
        }
        let response = instance.handleCommand(request, in: view)
        guard Self.isJSONObject(response), let result = String(data: response, encoding: .utf8) else {
            throw GusttyNativeExtensionError(code: "invalid_extension_response", message: "The utility returned an invalid JSON object")
        }
        return result
    }

    nonisolated static func isJSONObject(_ data: Data, limit: Int = 256 * 1024) -> Bool {
        data.count <= limit && !data.contains(0) && String(data: data, encoding: .utf8) != nil
            && (try? JSONSerialization.jsonObject(with: data)) is [String: Any]
    }
}

/// An optional terminal-leaf attachment, not an installation/approval record.
/// The envelope and the extension's JSON payload have independent versions.
struct GusttyExtensionRestoration: Codable, Sendable {
    var version = 1
    let name: String
    let identifier: String
    let state: Data

    var isValid: Bool {
        version == 1 && GusttyExtensionName.isValid(name) && !GusttyExtensionName.isReserved(name)
            && !identifier.isEmpty && identifier.utf8.count <= 255
            && identifier.rangeOfCharacter(from: .controlCharacters) == nil
            && GusttyNativeExtension.isJSONObject(state, limit: 64 * 1024)
    }
}

/// A stable catalog shared by all views of one loaded extension.
struct GusttyExtensionAction: Equatable {
    let id: String
    let title: String

    static func catalog(_ entries: [[String: String]]) throws -> [Self] {
        var ids = Set<String>()
        guard entries.count <= 128 else { throw invalidCatalog }
        return try entries.map { entry in
            guard let id = entry["id"], GusttyExtensionName.isValid(id), ids.insert(id).inserted,
                  let title = entry["title"], !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  title.count <= 100, title.rangeOfCharacter(from: .controlCharacters) == nil else { throw invalidCatalog }
            return Self(id: id, title: title)
        }
    }

    private static var invalidCatalog: GusttyNativeExtensionError {
        .init(code: "extension_load_failed", message: "The extension must declare at most 128 actions with unique valid IDs and nonempty titles of at most 100 characters")
    }
}
