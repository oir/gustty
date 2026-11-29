import AppKit
import Combine
import Darwin

struct GusttyForegroundUtilityInfo: Codable, Sendable {
    let id: UUID
    let terminalID: UUID
    let kind: GusttyUtilityKind?
    let isActive: Bool
}

@MainActor
protocol GusttyForegroundUtilityHost: AnyObject {
    var gusttyForegroundUtility: GusttyForegroundUtilitySession? { get }
    var gusttyTheme: GusttyTheme { get }
    var gusttyWorkingDirectory: String? { get }
    func presentUtility(_ session: GusttyForegroundUtilitySession)
    func dismissUtility(_ session: GusttyForegroundUtilitySession, restoreFocus: Bool)
    func focusUtility(_ session: GusttyForegroundUtilitySession) async -> Bool
    func confirmDiscardChanges(title: String) async -> Bool
}

@MainActor
final class GusttyForegroundUtilitySession: ObservableObject {
    let id: UUID
    let terminalID: UUID
    let kind: GusttyUtilityKind
    let pane: GusttyUtilityPane
    @Published private(set) var theme: GusttyTheme
    weak var host: (any GusttyForegroundUtilityHost)?
    weak var focusContainer: NSView?
    var backToTerminal: (() -> Void)?

    var hasUnsavedChanges: Bool { (pane as? GusttyNativeExtensionPane)?.hasUnsavedChanges ?? false }

    var backToTerminalHandler: (() -> Void)? {
        guard host?.gusttyForegroundUtility === self,
              GusttyUtilityPane.hasFocus(in: focusContainer ?? pane) else { return nil }
        return backToTerminal
    }

    init(id: UUID, terminalID: UUID, kind: GusttyUtilityKind, host: any GusttyForegroundUtilityHost) {
        self.id = id
        self.terminalID = terminalID
        self.kind = kind
        self.host = host
        theme = host.gusttyTheme
        pane = kind.makePane(id: terminalID)
    }

    init(id: UUID, terminalID: UUID, module: GusttyNativeExtension, host: any GusttyForegroundUtilityHost,
         restorationState: Data? = nil) {
        self.id = id
        self.terminalID = terminalID
        kind = .nativeExtension
        self.host = host
        let theme = host.gusttyTheme
        self.theme = theme
        pane = GusttyNativeExtensionPane(module: module, id: terminalID,
            initialWorkingDirectory: host.gusttyWorkingDirectory, theme: theme, restorationState: restorationState)
    }

    func updateTheme(_ theme: GusttyTheme) {
        guard !self.theme.hasSameColors(as: theme) else { return }
        self.theme = theme
        (pane as? GusttyNativeExtensionPane)?.updateTheme(theme)
    }

    var info: GusttyForegroundUtilityInfo { .init(id: id, terminalID: terminalID, kind: kind, isActive: true) }
}

/// Owns foreground utility runs, while the existing terminal owns its shell,
/// surface, split membership and restoration. Unsaved views survive client exit.
@MainActor
final class GusttyForegroundUtilityStore {
    static let shared = GusttyForegroundUtilityStore(terminals: .shared, panes: .shared, resolve: { id in
        TerminalController.all
            .compactMap { $0.surfaceTree.first { $0.id == id } }.first
    })

    private final class Run {
        let session: GusttyForegroundUtilitySession
        let monitor: DispatchSourceProcess?
        let handle: Handle

        init(session: GusttyForegroundUtilitySession, process: Int32?, handle: Handle) {
            self.session = session
            self.handle = handle
            monitor = process.map { DispatchSource.makeProcessSource(identifier: $0, eventMask: .exit, queue: .main) }
        }

        deinit { monitor?.cancel() }
    }

    private let terminals: GusttyTerminalRegistry
    private let panes: GusttyPaneRegistry
    private let extensions: () throws -> [String]
    private let loadExtension: (String, String?) throws -> GusttyNativeExtension
    private let inspectExtension: (String, Bool) throws -> GusttyExtensionInspection
    private let resolve: (UUID) -> (any GusttyForegroundUtilityHost)?
    private var runs: [UUID: Run] = [:]
    private var pendingDismissals: Set<UUID> = []
    private var lifecycle: AnyCancellable?
    private var reconciliation: Task<Void, Never>?

    init(terminals: GusttyTerminalRegistry, panes: GusttyPaneRegistry,
         extensions: @escaping () throws -> [String] = { try GusttyExtensionInstallation.shared.installedNames() },
         loadExtension: ((String, String?) throws -> GusttyNativeExtension)? = nil,
         inspectExtension: ((String, Bool) throws -> GusttyExtensionInspection)? = nil,
         resolve: @escaping (UUID) -> (any GusttyForegroundUtilityHost)?) {
        self.terminals = terminals
        self.panes = panes
        self.extensions = extensions
        self.loadExtension = loadExtension ?? { try GusttyNativeExtensionLoader.shared.load($0, expectedIdentifier: $1) }
        self.inspectExtension = inspectExtension ?? { try GusttyNativeExtensionLoader.shared.inspect($0, load: $1) }
        self.resolve = resolve
        lifecycle = terminals.changes.sink { [weak self] in
            guard let self, self.reconciliation == nil else { return }
            self.reconciliation = Task { @MainActor [weak self] in
                guard let self else { return }
                self.reconciliation = nil
                for (id, run) in self.runs where !self.terminals.isAlive(id) {
                    self.dismiss(terminal: id, token: run.session.id, restoreFocus: false)
                }
            }
        }
    }

    deinit { reconciliation?.cancel() }

    func execute(_ command: GusttyControlCommand.Utility) -> GusttyControlResponse {
        switch command {
        case .inspect(let name, let load):
            do {
                let info = try inspectExtension(name, load)
                return .init(ok: info.loadError == nil,
                             error: info.loadError.map { .init(code: $0.code, message: $0.message) }, extensionInfo: info)
            } catch { return commandFailure(error) }
        case .list:
            do {
                let builtins = GusttyUtilityKind.builtins.map { GusttyUtilityDefinition(name: $0.rawValue, kind: $0) }
                return .init(ok: true, utilities: builtins + (try extensions()).map { .init(name: $0, kind: .nativeExtension) })
            } catch { return commandFailure(error) }
        case .status(let terminal, let token):
            let session = runs[terminal]?.session
            return .init(ok: true, utilitySession: session?.id == token ? session?.info
                         : .init(id: token, terminalID: terminal, kind: nil, isActive: false))
        case .open(let terminal, let kind, let process, let token):
            guard GusttyUtilityKind.builtins.contains(kind) else { return .failure("invalid_request", "Native extensions require a bundle path") }
            return open(terminal: terminal, process: process, token: token) { host in
                GusttyForegroundUtilitySession(id: token, terminalID: terminal, kind: kind, host: host)
            }
        case .openNamed(let terminal, let name, let process, let token):
            if let builtin = GusttyUtilityKind(rawValue: name), GusttyUtilityKind.builtins.contains(builtin) {
                return execute(.open(terminal: terminal, kind: builtin, process: process, token: token))
            }
            return open(terminal: terminal, process: process, token: token) { host in
                let module = try loadExtension(name, nil)
                return GusttyForegroundUtilitySession(id: token, terminalID: terminal, module: module, host: host)
            }
        case .invoke(let pane, let json):
            guard let session = runs[pane]?.session, terminals.isAlive(pane),
                  session.host?.gusttyForegroundUtility === session,
                  let native = session.pane as? GusttyNativeExtensionPane else {
                return .failure("extension_not_found", "Choose a pane showing a native extension")
            }
            do { return .init(ok: true, utilityResult: try native.invoke(json)) } catch {
                return commandFailure(error)
            }
        }
    }

    private func open(terminal: UUID, process: Int32, token: UUID,
                      makeSession: (any GusttyForegroundUtilityHost) throws -> GusttyForegroundUtilitySession) -> GusttyControlResponse {
        guard let info = terminals.info(for: terminal), info.windowID != nil, let host = resolve(terminal) else {
            return .failure("terminal_not_found", "Choose a live terminal in a regular Gustty window")
        }
        guard runs[terminal] == nil, host.gusttyForegroundUtility == nil else {
            return .failure("utility_running", "This pane already has a foreground utility")
        }
        guard process > 1, kill(process, 0) == 0 else { return .failure("process_not_found", "The utility command has exited") }
        do {
            let session = try makeSession(host)
            present(session, process: process)
            return .init(ok: true, utilitySession: session.info)
        } catch { return commandFailure(error) }
    }

    /// Recreate an approved extension over a new shell. There is no surviving
    /// CLI waiter or process ID; this run belongs to the restored terminal.
    @discardableResult
    func restore(_ snapshot: GusttyExtensionRestoration, terminal: UUID) throws -> Bool {
        guard snapshot.isValid, terminals.info(for: terminal)?.windowID != nil,
              let host = resolve(terminal), runs[terminal] == nil, host.gusttyForegroundUtility == nil else { return false }
        let module = try loadExtension(snapshot.name, snapshot.identifier)
        guard module.identifier == snapshot.identifier, module.supportsRestoration else { return false }
        let session = GusttyForegroundUtilitySession(id: UUID(), terminalID: terminal, module: module,
                                                     host: host, restorationState: snapshot.state)
        present(session, process: nil)
        return true
    }

    private func present(_ session: GusttyForegroundUtilitySession, process: Int32?) {
        let terminal = session.terminalID, token = session.id
        let backToTerminal: () -> Void = { [weak self] in
            self?.requestDismiss(terminal: terminal, token: token)
        }
        session.backToTerminal = backToTerminal
        let handle = Handle(session: session, terminals: terminals, done: backToTerminal)
        let run = Run(session: session, process: process, handle: handle)
        runs[terminal] = run
        panes.registerForeground(handle)
        run.monitor?.setEventHandler { [weak self] in self?.clientDidExit(terminal: terminal, token: token) }
        run.monitor?.resume()
        if let native = session.pane as? GusttyNativeExtensionPane {
            native.backToTerminal = backToTerminal
            native.restorationStateDidChange = { [weak self, weak session] in
                guard let self, let session, self.runs[terminal]?.session === session else { return }
                self.terminals.invalidateRestoration(terminal)
            }
        }
        session.host?.presentUtility(session)
        terminals.invalidateRestoration(terminal)
    }

    private func commandFailure(_ error: Error) -> GusttyControlResponse {
        if let failure = error as? GusttyNativeExtensionError { return .failure(failure.code, failure.message) }
        return .failure("extension_load_failed", error.localizedDescription)
    }

    func clientDidExit(terminal: UUID, token: UUID) {
        guard let run = runs[terminal], run.session.id == token else { return }
        run.monitor?.cancel()
        // The shell can outlive its CLI waiter. Keep drafts mounted, just like
        // restored extensions, until the user saves or explicitly dismisses them.
        if terminals.isAlive(terminal), run.session.hasUnsavedChanges { return }
        dismiss(terminal: terminal, token: token, restoreFocus: false)
    }

    func dismiss(terminal: UUID, token: UUID, restoreFocus: Bool) {
        guard let run = runs[terminal], run.session.id == token else { return }
        runs.removeValue(forKey: terminal)
        pendingDismissals.remove(token)
        panes.removeForeground(run.handle)
        (run.session.pane as? GusttyNativeExtensionPane)?.notifyWillClose()
        run.session.host?.dismissUtility(run.session, restoreFocus: restoreFocus)
        terminals.invalidateRestoration(terminal)
    }

    /// User dismissal may be cancelled. Forced terminal exit calls dismiss
    /// directly; a late confirmation must never close a replacement session.
    func requestDismiss(terminal: UUID, token: UUID) {
        guard let run = runs[terminal], run.session.id == token, !pendingDismissals.contains(token) else { return }
        guard run.session.hasUnsavedChanges else {
            dismiss(terminal: terminal, token: token, restoreFocus: true)
            return
        }
        pendingDismissals.insert(token)
        Task { @MainActor [weak self] in
            guard let self else { return }
            defer { self.pendingDismissals.remove(token) }
            guard await run.session.host?.confirmDiscardChanges(title: run.session.pane.title) == true else { return }
            self.dismiss(terminal: terminal, token: token, restoreFocus: true)
        }
    }

    var hasUnsavedChanges: Bool { runs.values.contains { $0.session.hasUnsavedChanges } }

    /// Preserve the mounted views and restoration snapshots during app shutdown.
    func prepareForTermination() {
        for run in Array(runs.values) {
            (run.session.pane as? GusttyNativeExtensionPane)?.notifyWillClose()
        }
    }

    private final class Handle: GusttyAgendaHandle {
        let session: GusttyForegroundUtilitySession
        let terminals: GusttyTerminalRegistry
        let done: () -> Void
        var id: UUID { session.terminalID }
        var ownerID: UUID { terminals.info(for: id)?.tabID ?? id }
        var agenda: GusttyAgendaState? { (session.pane as? GusttyAgendaPane)?.state }

        init(session: GusttyForegroundUtilitySession, terminals: GusttyTerminalRegistry, done: @escaping () -> Void) {
            self.session = session
            self.terminals = terminals
            self.done = done
        }

        var info: GusttyPaneInfo? {
            guard session.host?.gusttyForegroundUtility === session, let terminal = terminals.info(for: id) else { return nil }
            return .init(id: id, tabID: terminal.tabID, windowID: terminal.windowID, kind: session.kind.paneKind,
                         title: session.pane.title, isFocused: session.pane.isFocused)
        }

        func focus() async -> Bool { await session.host?.focusUtility(session) ?? false }
        func close() -> Bool { done(); return true }
    }
}
