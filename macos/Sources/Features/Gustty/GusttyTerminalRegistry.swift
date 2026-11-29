import Combine
import Foundation

/// Handles expose live state without giving the registry ownership of terminals.
@MainActor
protocol GusttyTerminalHandle: AnyObject {
    var id: UUID { get }
    var ownerID: UUID { get }
    var isAlive: Bool { get }
    var info: GusttyTerminalInfo? { get }
    var presentationChanges: AnyPublisher<Void, Never> { get }
    func focus() async -> Bool
    func invalidateRestoration()
    func revealTerminal() -> Bool
}

extension GusttyTerminalHandle {
    func invalidateRestoration() {}
    func revealTerminal() -> Bool { true }
    var presentationChanges: AnyPublisher<Void, Never> { Empty().eraseToAnyPublisher() }
}

/// Shared command implementation for the CLI and future workspace UI.
/// Entries leave the registry when removed from their owner's split tree, even
/// when the undo manager still retains the closed surface.
@MainActor
final class GusttyTerminalRegistry {
    static let shared = GusttyTerminalRegistry()
    private var entries: [UUID: any GusttyTerminalHandle] = [:]
    private var presentationObservers: [UUID: AnyCancellable] = [:]
    let changes = PassthroughSubject<Void, Never>()
    let focusChanges = PassthroughSubject<Void, Never>()
    let presentationChanges = PassthroughSubject<UUID, Never>()

    func isAlive(_ id: UUID) -> Bool { entries[id]?.isAlive == true }
    func invalidateRestoration(_ id: UUID) { entries[id]?.invalidateRestoration() }

    func info(for id: UUID) -> GusttyTerminalInfo? {
        guard isAlive(id) else { return nil }
        return entries[id]?.info
    }

    func register(_ terminal: any GusttyTerminalHandle) {
        entries[terminal.id] = terminal
        let id = terminal.id
        presentationObservers[id] = terminal.presentationChanges.sink { [weak self] in
            self?.presentationChanges.send(id)
        }
        changes.send()
    }

    func remove(_ id: UUID, ownerID: UUID) {
        // A split can move to another controller before its old owner removes it.
        guard entries[id]?.ownerID == ownerID else { return }
        entries.removeValue(forKey: id)
        presentationObservers.removeValue(forKey: id)
        changes.send()
    }

    func removeAll(ownerID: UUID) {
        let count = entries.count
        entries = entries.filter { $0.value.ownerID != ownerID }
        presentationObservers = presentationObservers.filter { entries[$0.key] != nil }
        if count != entries.count { changes.send() }
    }

    func execute(_ command: GusttyControlCommand.Terminal) async -> GusttyControlResponse {
        let count = entries.count
        entries = entries.filter { $0.value.isAlive }
        presentationObservers = presentationObservers.filter { entries[$0.key] != nil }
        if count != entries.count { changes.send() }
        let id: UUID
        switch command {
        case .list:
            let terminals = entries.values.compactMap(\.info).sorted { $0.id.uuidString < $1.id.uuidString }
            return .init(ok: true, terminals: terminals)
        case .inspect(let target), .focus(let target): id = target
        }
        guard let target = entries[id], let info = target.info else {
            return .failure("terminal_not_found", "No live terminal with ID \(id.uuidString)")
        }
        if case .inspect = command { return .init(ok: true, terminal: info) }
        guard target.revealTerminal() else {
            return .failure("unsaved_extension_changes", "The extension has unsaved changes. Save in the extension, or use Back to Terminal to confirm discarding changes.")
        }
        guard await target.focus(), let focused = target.info, focused.isFocused else {
            return .failure("focus_failed", "The terminal could not receive focus")
        }
        focusChanges.send()
        return .init(ok: true, terminal: focused)
    }
}
