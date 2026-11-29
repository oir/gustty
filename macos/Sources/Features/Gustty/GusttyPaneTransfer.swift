import AppKit

/// Moves the existing pane between native tab owners. Planning is value-only;
/// both layouts are validated before either controller or registry changes.
enum GusttyPaneTransfer {
    static func applying<Leaf>(_ id: UUID, from source: SplitTree<Leaf>, to destination: SplitTree<Leaf>,
                               beside targetID: UUID, direction: GusttyControlCommand.Direction)
    throws -> (source: SplitTree<Leaf>, destination: SplitTree<Leaf>) where Leaf.ID == UUID {
        guard let pane = source.first(where: { $0.id == id }), let node = source.find(id: id),
              let target = destination.first(where: { $0.id == targetID }),
              Set(source.map(\.id)).isDisjoint(with: destination.map(\.id)) else {
            throw SplitTree<Leaf>.SplitError.viewNotFound
        }
        let direction: SplitTree<Leaf>.NewDirection = switch direction {
        case .left: .left
        case .right: .right
        case .up: .up
        case .down: .down
        }
        let inserted = try destination.inserting(view: pane, at: target, direction: direction)
        return (source.removing(node), .init(root: inserted.root, zoomed: destination.zoomed))
    }

    @MainActor
    private static func tree(_ controller: TerminalController) -> GusttyPaneLayout.Tree {
        controller.gusttyLayout?.tree ?? controller.surfaceTree.projectingLeaves { GusttyPane($0) }
    }

    @MainActor
    private static func install(_ tree: GusttyPaneLayout.Tree, in controller: TerminalController) {
        if controller.gusttyLayout != nil || tree.contains(where: { $0.utility != nil }) {
            controller.ensureGusttyLayout().replaceForTransfer(tree)
        } else {
            controller.surfaceTree = tree.projectingLeaves(\.terminal)
            if controller.focusedSurface.map({ tree.find(id: $0.id) == nil }) == true {
                controller.rememberFocusedSurface(to: tree.first?.terminal)
            }
        }
    }

    @MainActor
    static func execute(_ id: UUID, from source: TerminalController, to destination: TerminalController,
                        beside targetID: UUID, direction: GusttyControlCommand.Direction) async -> GusttyControlResponse {
        for controller in [source, destination] {
            let windows = controller.window?.tabGroup?.windows ?? [controller.window].compactMap { $0 }
            guard !windows.contains(where: { $0.attachedSheet != nil }) else {
                return .failure("busy", "Dismiss this window's dialog before transferring a pane")
            }
            if let undo = controller.undoManager, undo.groupingLevel > 0 && (!undo.groupsByEvent || undo.groupingLevel > 1) {
                return .failure("busy", "Another undoable operation is still completing")
            }
        }
        let original = tree(source)
        guard let pane = original.first(where: { $0.id == id }),
              let view = (pane.terminal as NSView?) ?? pane.utility else {
            return .failure("pane_not_found", "No live source pane with that ID")
        }
        let updated: (source: GusttyPaneLayout.Tree, destination: GusttyPaneLayout.Tree)
        do {
            updated = try applying(id, from: original, to: tree(destination), beside: targetID, direction: direction)
        } catch {
            return .failure("layout_edit_failed", "The source or destination layout is unavailable")
        }
        let preservedFocus = GusttySplitFocus(window: NSApp.keyWindow)
        let followsPane = preservedFocus.containsInput(in: view)

        // Unlike a geometry-only edit, this changes both owners' membership.
        // Old native/mixed snapshots must never reclaim a transferred surface.
        // Other tabs' undo targets remain intact. Transfers aren't undoable yet.
        for controller in [source, destination] {
            controller.undoManager?.removeAllActions(withTarget: controller)
            if let layout = controller.gusttyLayout { controller.undoManager?.removeAllActions(withTarget: layout) }
        }
        // Register the destination before removing the source. Owner-scoped
        // removal then cannot erase the new handle or interrupt agent tracking.
        // Neither install yields to the runloop. An emptied source closes with
        // an empty tree, so closing it cannot retain/terminate the moved process.
        install(updated.destination, in: destination)
        install(updated.source, in: source)

        let preserved: Bool
        if followsPane {
            let focused = await GusttyPaneRegistry.shared.execute(.focus(id))
            if focused.ok {
                // Foreground utilities travel inside their terminal surface,
                // but their native pane owns the destination's input responder.
                let inputPane = (pane.terminal?.gusttyForegroundUtility?.pane as NSView?) ?? view
                preserved = await preservedFocus.restoreMovedInput(in: inputPane)
            } else { preserved = false }
        } else {
            preserved = await preservedFocus.restore()
        }
        GusttyWindowController.shared.refresh()
        let tab = GusttyWindowController.shared.tabs.first { $0.id == destination.gusttyTabID }
        let layout = tab.map { GusttyLayoutSnapshot.capture(destination, tab: $0) }
        guard preserved else {
            return .init(ok: false, error: .init(code: "focus_preservation_failed",
                message: "The pane moved, but its original input view could not receive focus"), layout: layout)
        }
        return .init(ok: true, layout: layout)
    }
}
