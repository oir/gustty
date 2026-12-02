import AppKit
import GhosttyKit

/// Pane operations use the existing terminal split tree.
@MainActor
enum GusttyPaneCommands {
    static func execute(_ command: GusttyControlCommand.Layout) async -> GusttyControlResponse {
        guard GusttyWindowController.isEnabled else { return .failure("panes_disabled", "Pane control is disabled in this build") }
        let id = command.paneID
        guard let controller = TerminalController.all.first(where: {
            $0.window?.contentView != nil && $0.surfaceTree.find(id: id) != nil
        }) else { return .failure("pane_not_found", "No live pane with that ID") }
        let focusNewPane = command.focusesNewPane
        let preservedFocus = focusNewPane ? nil : GusttySplitFocus(window: controller.window)
        func inspect(_ targetID: UUID) async -> GusttyControlResponse {
            let preserved = await preservedFocus?.restore() ?? true
            let response = await GusttyPaneRegistry.shared.execute(.inspect(targetID))
            guard preserved else {
                // Include the created ID even on a focus error so clients do not
                // have to retry the mutation to discover what was created.
                return .init(ok: false, error: .init(code: "focus_preservation_failed",
                                                    message: "The split was created, but the original input view could not receive focus"),
                             pane: response.pane)
            }
            return response
        }
        guard let view = controller.surfaceTree.first(where: { $0.id == id }), let surface = view.surface else {
            return .failure("pane_not_found", "No live terminal with that ID")
        }
        var target = view
        switch command {
        case .zoom: controller.ghostty.splitToggleZoom(surface: surface)
        case .equalize: controller.ghostty.splitEqualize(surface: surface)
        case .split(_, let requestedDirection, _):
            let direction: SplitTree<Ghostty.SurfaceView>.NewDirection = switch requestedDirection {
            case .left: .left
            case .up: .up
            case .down: .down
            case .right: .right
            }
            let config = Ghostty.SurfaceConfiguration(from: ghostty_surface_inherited_config(surface, GHOSTTY_SURFACE_CONTEXT_SPLIT))
            guard let added = controller.newSplit(at: view, direction: direction, baseConfig: config, focusNewPane: focusNewPane) else {
                return .failure("split_failed", "The terminal could not be split")
            }
            target = added
        }
        if focusNewPane {
            guard await GusttySurfaceHandle(surface: target, controller: controller).focus() else {
                return .failure("focus_failed", "The terminal could not receive focus")
            }
        }
        return await inspect(target.id)
    }
}
