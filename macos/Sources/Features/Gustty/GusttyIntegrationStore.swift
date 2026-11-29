import Combine
import Foundation

/// In-memory observations belong to live terminals, never to saved app state.
@MainActor
final class GusttyIntegrationStore {
    static let shared = GusttyIntegrationStore(terminals: .shared, agents: .shared)
    var controlAvailable = false
    var controlDiagnostic: String?
    var versionChecks = GusttyProviderVersionChecks()
    private let terminals: GusttyTerminalRegistry
    private let agents: GusttyAgentStore
    private let now: () -> TimeInterval
    private struct Observation {
        let context: GusttyShellIntegrationContext
        let updatedAt: TimeInterval
        let observedAt: TimeInterval
    }
    private var contexts: [UUID: Observation] = [:]
    private var lifecycle: AnyCancellable?
    private var cleanup: Task<Void, Never>?

    init(terminals: GusttyTerminalRegistry, agents: GusttyAgentStore,
         now: @escaping () -> TimeInterval = { Date().timeIntervalSince1970 }) {
        self.terminals = terminals
        self.agents = agents
        self.now = now
        lifecycle = terminals.changes.sink { [weak self] in self?.scheduleCleanup() }
    }

    deinit { cleanup?.cancel() }

    func connectionCheck(terminalAvailable: Bool) -> GusttyIntegrationCheck {
        .init(id: "connection", state: controlAvailable ? .passed : .attention,
              message: controlAvailable ? "Gustty's local control is available." : "Gustty's local control is unavailable.",
              guidance: controlDiagnostic ?? (terminalAvailable ? nil : "Open a terminal to check its shell context."))
    }

    private func scheduleCleanup() {
        guard cleanup == nil else { return }
        // Native moves can remove and re-register the same surface in one turn.
        // Match the agent store's deferred lifecycle reconciliation.
        cleanup = Task { @MainActor [weak self] in
            guard !Task.isCancelled, let self else { return }
            self.cleanup = nil
            self.contexts = self.contexts.filter { self.terminals.isAlive($0.key) }
        }
    }

    func snapshot(for terminalID: UUID?) -> GusttyIntegrationSnapshot {
        let available = terminalID.map(terminals.isAlive) ?? false
        let observation = terminalID.flatMap { available ? contexts[$0] : nil }
        let hooks = terminalID.flatMap { available ? agents.integrationHooks(in: $0) : nil } ?? []
        return .init(terminalID: terminalID, terminalAvailable: available, shell: observation?.context,
                     shellUpdatedAt: observation?.updatedAt, hooks: hooks,
                     workingDirectory: terminalID.flatMap { terminals.info(for: $0)?.workingDirectory },
                     versionChecks: versionChecks)
    }

    func execute(_ command: GusttyControlCommand.Integration) -> GusttyControlResponse {
        switch command {
        case .snapshot(let terminal): return .init(ok: true, integrationSnapshot: snapshot(for: terminal))
        case .report(let terminal, let context, let observedAt):
            guard terminals.isAlive(terminal) else { return .failure("terminal_not_found", "No live terminal with that ID") }
            let received = now()
            let observed = min(observedAt ?? received, received)
            let previous = contexts[terminal]
            // A delayed background retry must not replace a newer observation,
            // even when that newer report repeated the previous context.
            if let previous, previous.observedAt > observed { return .init(ok: true) }
            let updated = previous?.context == context ? previous!.updatedAt : received
            contexts[terminal] = .init(context: context, updatedAt: updated, observedAt: observed)
            return .init(ok: true)
        }
    }
}
