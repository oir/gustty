import AppKit

/// Explicit edits of the existing split trees. No surface is recreated.
enum GusttyPaneEditing {
    /// Socket requests are not AppKit input events, so automatic event grouping
    /// can merge several commands. Keep each synchronous edit in its own group.
    @MainActor
    static func withUndoGroup(_ manager: UndoManager?, operation: () throws -> Void) rethrows {
        guard let manager else { try operation(); return }
        let automatic = manager.groupsByEvent
        if automatic && manager.groupingLevel == 1 { manager.endUndoGrouping() }
        manager.groupsByEvent = false
        manager.beginUndoGrouping()
        defer { manager.endUndoGrouping(); manager.groupsByEvent = automatic }
        try operation()
    }

    static func applying<Leaf>(_ command: GusttyControlCommand.Edit, to tree: SplitTree<Leaf>, bounds: CGRect) throws -> SplitTree<Leaf>
    where Leaf.ID == UUID {
        guard let source = tree.first(where: { $0.id == command.paneID }),
              let node = tree.find(id: source.id) else { throw SplitTree<Leaf>.SplitError.viewNotFound }
        if case .resize(_, let requestedDirection, let amount) = command {
            guard bounds.width > 0, bounds.height > 0 else {
                throw SplitTree<Leaf>.SplitError.viewNotFound
            }
            let direction: SplitTree<Leaf>.Spatial.Direction = switch requestedDirection {
            case .left: .left
            case .up: .up
            case .down: .down
            case .right: .right
            }
            return try tree.resizing(node: node, by: amount, in: direction, with: bounds)
        }
        guard let targetID = command.targetPaneID, let target = tree.first(where: { $0.id == targetID }),
              source !== target else { throw SplitTree<Leaf>.SplitError.viewNotFound }
        let updated: SplitTree<Leaf>
        if case .swap = command {
            updated = tree.projectingLeaves { $0 === source ? target : ($0 === target ? source : $0) }
        } else if case .move(_, _, let requestedDirection) = command {
            let direction: SplitTree<Leaf>.NewDirection = switch requestedDirection {
            case .left: .left
            case .up: .up
            case .down: .down
            case .right: .right
            }
            updated = try tree.removing(node).inserting(view: source, at: target, direction: direction)
        } else { throw SplitTree<Leaf>.SplitError.viewNotFound }
        // Zoom follows the existing leaf identity, including after a swap.
        return .init(root: updated.root, zoomed: tree.zoomed)
    }

    @MainActor
    static func execute(_ command: GusttyControlCommand.Edit) async -> GusttyControlResponse {
        func owner(_ id: UUID) -> TerminalController? {
            return TerminalController.all.first {
                $0.window?.contentView != nil && ($0.gusttyLayout?.pane(id) != nil || $0.surfaceTree.find(id: id) != nil)
            }
        }
        guard let controller = owner(command.paneID) else { return .failure("pane_not_found", "No live source pane with that ID") }
        if let targetID = command.targetPaneID {
            guard let target = owner(targetID) else { return .failure("pane_not_found", "No live target pane with that ID") }
            if target !== controller {
                guard case .move(_, _, let direction) = command else {
                    return .failure("different_tabs", "Swap requires panes in the same tab")
                }
                return await GusttyPaneTransfer.execute(command.paneID, from: controller, to: target,
                                                         beside: targetID, direction: direction)
            }
        }
        guard controller.window?.attachedSheet == nil else { return .failure("busy", "Dismiss this tab's dialog before editing its layout") }
        if let undo = controller.undoManager, undo.groupingLevel > 0 && (!undo.groupsByEvent || undo.groupingLevel > 1) {
            return .failure("busy", "Another undoable operation is still completing")
        }
        let preservedFocus = GusttySplitFocus(window: controller.window)
        let action = command.actionName
        do {
            try withUndoGroup(controller.undoManager) {
                if let layout = controller.gusttyLayout {
                    let size = layout.tree.viewBounds { ($0.terminal?.bounds ?? $0.utility?.bounds ?? .zero).size }
                    let tree = try applying(command, to: layout.tree, bounds: CGRect(origin: .zero, size: size))
                    layout.replaceForEditing(tree, action: action)
                } else {
                    let tree = try applying(command, to: controller.surfaceTree,
                                           bounds: CGRect(origin: .zero, size: controller.surfaceTree.viewBounds()))
                    controller.replaceSurfaceTree(tree, undoAction: action)
                }
            }
        } catch {
            return .failure("layout_edit_failed", "No divider in that direction, or the pane layout is unavailable")
        }
        let preserved = await preservedFocus.restore()
        GusttyWindowController.shared.refresh()
        let tab = GusttyWindowController.shared.tabs.first { $0.id == controller.gusttyTabID }
        let layout = tab.map { GusttyLayoutSnapshot.capture(controller, tab: $0) }
        guard preserved else {
            return .init(ok: false, error: .init(code: "focus_preservation_failed",
                message: "The layout changed, but the original input view could not receive focus"), layout: layout)
        }
        return .init(ok: true, layout: layout)
    }
}
