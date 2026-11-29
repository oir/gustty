import Foundation

/// A native utility's lifetime and focus, independent of terminal processes.
@MainActor
protocol GusttyUtilityHandle: AnyObject {
    var id: UUID { get }
    var ownerID: UUID { get }
    var info: GusttyPaneInfo? { get }
    func focus() async -> Bool
    func close() -> Bool
}

/// One query surface for terminals and native utility panes. Terminal identities
/// and focus still belong to the existing registry; a utility never registers a PTY.
@MainActor
final class GusttyPaneRegistry {
    static let shared = GusttyPaneRegistry(terminals: .shared)
    private let terminals: GusttyTerminalRegistry
    private(set) var utilities: [UUID: any GusttyUtilityHandle] = [:]
    private var foregroundUtilities: [UUID: any GusttyUtilityHandle] = [:]

    init(terminals: GusttyTerminalRegistry) { self.terminals = terminals }

    func register(_ utility: any GusttyUtilityHandle) { utilities[utility.id] = utility }

    func registerForeground(_ utility: any GusttyUtilityHandle) { foregroundUtilities[utility.id] = utility }

    func removeForeground(_ utility: any GusttyUtilityHandle) {
        if foregroundUtilities[utility.id] === utility { foregroundUtilities.removeValue(forKey: utility.id) }
    }

    func utility(for id: UUID) -> (any GusttyUtilityHandle)? { foregroundUtilities[id] ?? utilities[id] }

    func foregroundInfo(for id: UUID) -> GusttyPaneInfo? { foregroundUtilities[id]?.info }

    func removeAll(ownerID: UUID, except retainedIDs: Set<UUID> = []) {
        for (id, utility) in utilities where utility.ownerID == ownerID && !retainedIDs.contains(id) {
            utilities.removeValue(forKey: id)
        }
    }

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
            let panes = (response.terminals ?? []).filter { !ids.contains($0.id) }.map(pane)
                + utilities.values.compactMap(\.info) + foreground
            return .init(ok: true, panes: panes.sorted { $0.id.uuidString < $1.id.uuidString })
        case .inspect(let target), .focus(let target): id = target
        }
        if foregroundUtilities[id]?.info == nil, let terminal = terminals.info(for: id) {
            if case .inspect = command { return .init(ok: true, pane: pane(terminal)) }
            let response = await terminals.execute(.focus(id))
            guard response.ok, let focused = response.terminal else { return response }
            return .init(ok: true, pane: pane(focused))
        }
        guard let utility = utility(for: id), let info = utility.info else {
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

    func closeUtility(_ id: UUID) -> GusttyControlResponse {
        if terminals.info(for: id) != nil {
            return .failure("unsupported_operation", "Terminal closure requires a native window controller")
        }
        guard let utility = utilities[id], utility.info != nil else { return .failure("pane_not_found", "No live pane with that ID") }
        guard utility.close() else { return .failure("close_failed", "The utility pane could not close") }
        utilities.removeValue(forKey: id)
        return .init(ok: true)
    }
}
