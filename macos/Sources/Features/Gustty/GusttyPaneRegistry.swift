import Foundation

/// A foreground extension's identity and focus within an existing terminal pane.
@MainActor
protocol GusttyUtilityHandle: AnyObject {
    var id: UUID { get }
    var info: GusttyPaneInfo? { get }
    func focus() async -> Bool
}

/// One query surface for terminals and the extensions covering them.
/// Terminal identities and lifetimes still belong to the terminal registry.
@MainActor
final class GusttyPaneRegistry {
    static let shared = GusttyPaneRegistry(terminals: .shared)
    private let terminals: GusttyTerminalRegistry
    private var foregroundUtilities: [UUID: any GusttyUtilityHandle] = [:]

    init(terminals: GusttyTerminalRegistry) { self.terminals = terminals }

    func registerForeground(_ utility: any GusttyUtilityHandle) { foregroundUtilities[utility.id] = utility }

    func removeForeground(_ utility: any GusttyUtilityHandle) {
        if foregroundUtilities[utility.id] === utility { foregroundUtilities.removeValue(forKey: utility.id) }
    }

    func foregroundInfo(for id: UUID) -> GusttyPaneInfo? { foregroundUtilities[id]?.info }

    private func pane(_ terminal: GusttyTerminalInfo) -> GusttyPaneInfo {
        .init(id: terminal.id, tabID: terminal.tabID, windowID: terminal.windowID,
              kind: .terminal, title: terminal.title, isFocused: terminal.isFocused)
    }

    func execute(_ command: GusttyControlCommand.Pane) async -> GusttyControlResponse {
        let id: UUID
        switch command {
        case .list:
            let response = await terminals.execute(.list)
            let foreground = foregroundUtilities.values.compactMap(\.info)
            let ids = Set(foreground.map(\.id))
            let panes = (response.terminals ?? []).filter { !ids.contains($0.id) }.map(pane) + foreground
            return .init(ok: true, panes: panes.sorted { $0.id.uuidString < $1.id.uuidString })
        case .inspect(let target), .focus(let target): id = target
        }
        if foregroundUtilities[id]?.info == nil, let terminal = terminals.info(for: id) {
            if case .inspect = command { return .init(ok: true, pane: pane(terminal)) }
            let response = await terminals.execute(.focus(id))
            guard response.ok, let focused = response.terminal else { return response }
            return .init(ok: true, pane: pane(focused))
        }
        guard let utility = foregroundUtilities[id], let info = utility.info else {
            return .failure("pane_not_found", "No live pane with that ID")
        }
        switch command {
        case .inspect: return .init(ok: true, pane: info)
        default:
            guard await utility.focus(), let focused = utility.info, focused.isFocused else {
                return .failure("focus_failed", "The utility pane could not receive focus")
            }
            terminals.focusChanges.send()
            return .init(ok: true, pane: focused)
        }
    }
}
