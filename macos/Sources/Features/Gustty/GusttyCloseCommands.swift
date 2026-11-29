import AppKit

/// Close requests use native dialogs and return before a person's decision.
/// Pending requests lock the whole native tab group against duplicate closes.
@MainActor
final class GusttyCloseCommands {
    static let shared = GusttyCloseCommands()
    private var pendingTabs: Set<UUID> = []

    func execute(_ command: GusttyControlCommand.Close) async -> GusttyControlResponse {
        guard GusttyWindowController.isEnabled else { return .failure("windows_disabled", "Gustty control is disabled in this build") }
        let windows = GusttyWindowController.shared
        windows.refresh()
        let controller: TerminalController
        switch command {
        case .pane(let id):
            guard let owner = windows.controllers.values.first(where: {
                $0.gusttyLayout?.pane(id) != nil || $0.surfaceTree.find(id: id) != nil
            }) else { return .failure("pane_not_found", "No live pane with that ID") }
            controller = owner
        case .tab(let id):
            guard let owner = windows.controllers[id] else {
                return .failure("tab_not_found", "No live tab with that ID")
            }
            controller = owner
        case .window(let id):
            guard let window = windows.windows.first(where: { $0.id == id }),
                  let owner = windows.controllers[window.selectedTabID] else {
                return .failure("window_not_found", "No native window with that ID")
            }
            controller = owner
        }
        guard let window = controller.window, window.contentView != nil else {
            return .failure("close_failed", "The target has already closed")
        }
        let members = (window.tabGroup?.windows ?? [window]).compactMap { $0.windowController as? TerminalController }
        let ids = Set(members.map(\.gusttyTabID))
        guard pendingTabs.isDisjoint(with: ids), members.allSatisfy({ $0.window?.attachedSheet == nil }) else {
            return .failure("busy", "This window already has a pending close request or dialog")
        }
        if let id = command.paneID, controller.gusttyLayout?.pane(id)?.utility != nil {
            let response = GusttyPaneRegistry.shared.closeUtility(id)
            return response.ok ? .init(ok: true, closeStatus: .closed) : response
        }
        pendingTabs.formUnion(ids)
        let completed: () -> Void = { [weak self] in self?.pendingTabs.subtract(ids) }
        var needsConfirmation: Bool
        if let id = command.paneID, let view = controller.surfaceTree.first(where: { $0.id == id }),
           let node = controller.surfaceTree.find(id: id), controller.gusttyLayout != nil || node != controller.surfaceTree.root {
            needsConfirmation = view.needsConfirmQuit
            if needsConfirmation {
                Task {
                    defer { completed() }
                    let response = await controller.confirmCloseAsync(messageText: "Close Terminal?",
                        informativeText: view.gusttyForegroundUtility?.hasUnsavedChanges == true
                            ? GusttyNativeExtensionPane.closeWarning
                            : "The terminal still has a running process. If you close the terminal the process will be killed.")
                    if [.OK, .alertFirstButtonReturn].contains(response), controller.surfaceTree.contains(view) {
                        controller.closeSurface(view, withConfirmation: false)
                    }
                }
            } else {
                controller.closeSurface(view, withConfirmation: false)
                completed()
            }
        } else if case .window = command {
            needsConfirmation = members.contains { $0.surfaceTree.contains(where: { $0.needsConfirmQuit }) }
            controller.closeWindow(completion: completed)
        } else {
            needsConfirmation = controller.surfaceTree.contains(where: { $0.needsConfirmQuit })
            controller.closeTab(completion: completed)
        }
        return .init(ok: true, closeStatus: needsConfirmation ? .confirmationPending : .closed)
    }
}
