import AppKit
import Combine
import GhosttyKit

/// A stable leaf identity around the original view. Rebuilding a split never
/// creates a replacement terminal surface or starts a replacement process.
final class GusttyPane: Identifiable, Codable {
    let id: UUID
    let terminal: Ghostty.SurfaceView?
    let utility: GusttyUtilityPane?

    init(_ terminal: Ghostty.SurfaceView) {
        id = terminal.id
        self.terminal = terminal
        utility = nil
    }

    init(_ utility: GusttyUtilityPane) {
        id = utility.id
        terminal = nil
        self.utility = utility
    }

    // SplitTree supports Codable leaves, but mixed-layout restoration is not
    // enabled yet. Never silently restore a utility as a shell.
    required init(from decoder: Decoder) throws {
        throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath,
                                               debugDescription: "Mixed pane restoration is not supported"))
    }

    func encode(to encoder: Encoder) throws {
        throw EncodingError.invalidValue(id, .init(codingPath: encoder.codingPath,
                                                   debugDescription: "Mixed pane restoration is not supported"))
    }
}

/// The authoritative layout after a tab first hosts a utility. surfaceTree is
/// then a terminal-only projection for Ghostty's process, registry, and bell
/// services. Quick Terminal and ordinary terminal-only tabs retain their path.
@MainActor
final class GusttyPaneLayout: ObservableObject {
    typealias Tree = SplitTree<GusttyPane>
    @Published private(set) var tree: Tree {
        didSet {
            // Mixed-pane creation and removal aren't undoable yet. Layout-edit
            // snapshots can only restore the same live leaves, so discard this
            // tab's undo AND redo entries after any membership change (including
            // process exits and native transfers). Geometry-only edits keep them.
            if Set(oldValue.map(ObjectIdentifier.init)) != Set(tree.map(ObjectIdentifier.init)) {
                controller?.undoManager?.removeAllActions(withTarget: self)
            }
        }
    }
    @Published private(set) var focusedID: UUID?
    private(set) var projecting = false
    private weak var controller: TerminalController?

    init(controller: TerminalController, utility: GusttyUtilityPane? = nil) {
        self.controller = controller
        if let utility {
            tree = Tree(view: GusttyPane(utility))
            focusedID = utility.id
        } else {
            tree = controller.surfaceTree.projectingLeaves { GusttyPane($0) }
            focusedID = controller.focusedSurface?.id ?? tree.first?.id
        }
    }

    func pane(_ id: UUID) -> GusttyPane? { tree.first { $0.id == id } }

    func synchronize() {
        guard let controller else { return }
        projecting = true
        controller.surfaceTree = tree.projectingLeaves { $0.terminal }
        projecting = false
        let utilities = tree.compactMap(\.utility)
        let registry = GusttyPaneRegistry.shared
        registry.removeAll(ownerID: controller.gusttyTabID, except: Set(utilities.map(\.id)))
        for utility in utilities {
            utility.layout = self
            if let handle = registry.utilities[utility.id] as? GusttyNativeUtilityHandle,
               handle.pane === utility, handle.ownerID == controller.gusttyTabID { continue }
            registry.register(utility.makeHandle(controller: controller))
        }
        controller.window?.isRestorable = false
        (controller.window as? TerminalWindow)?.surfaceIsZoomed = tree.isZoomed
        controller.invalidateRestorableState()
    }

    /// Existing terminal removal paths (process exit and moving a surface to a
    /// different tab) still own their lifecycle. Keep utilities when the last
    /// terminal leaves, instead of treating an empty projection as an empty tab.
    func terminalsDidChange(to terminals: SplitTree<Ghostty.SurfaceView>) {
        guard !projecting else { return }
        let removed = tree.filter { pane in pane.terminal.map { !terminals.contains($0) } ?? false }
        for pane in removed {
            if let node = tree.find(id: pane.id) { tree = tree.removing(node) }
        }
        // This also handles terminal transfers into the tab through existing
        // AppKit operations. Already-owned leaves keep their exact identity.
        for terminal in terminals where pane(terminal.id) == nil {
            let leaf = GusttyPane(terminal)
            if let target = tree.first {
                tree = (try? tree.inserting(view: leaf, at: target, direction: .right)) ?? tree
            } else {
                tree = Tree(view: leaf)
            }
        }
        if let focusedID, pane(focusedID) == nil { self.focusedID = tree.first?.id }
        synchronize()
        if tree.isEmpty { controller?.closeTabImmediately() }
    }

    @discardableResult
    func split(at id: UUID, utility: GusttyUtilityKind?, direction: Tree.NewDirection,
               config: Ghostty.SurfaceConfiguration? = nil, focusNewPane: Bool = true) -> GusttyPane? {
        guard let controller, let target = pane(id) else { return nil }
        let added: GusttyPane
        if let utility {
            added = GusttyPane(utility.makePane())
        } else {
            guard let app = controller.ghostty.app else { return nil }
            var base = config
            if base == nil, let surface = target.terminal?.surface {
                base = Ghostty.SurfaceConfiguration(from: ghostty_surface_inherited_config(surface, GHOSTTY_SURFACE_CONTEXT_SPLIT))
            }
            added = GusttyPane(Ghostty.SurfaceView(app, baseConfig: base))
        }
        guard let updated = try? tree.inserting(view: added, at: target, direction: direction) else { return nil }
        tree = Tree(root: updated.root, zoomed: focusNewPane ? nil : tree.zoomed)
        synchronize()
        if focusNewPane { requestFocus(added.id) }
        return added
    }

    func didFocus(_ id: UUID) {
        guard let pane = pane(id), let controller else { return }
        focusedID = id
        if pane.utility != nil {
            controller.focusedSurface = nil
            controller.focusedSurfaceDidChange(to: nil)
        }
        controller.syncFocusToSurfaceTree()
        GusttyTerminalRegistry.shared.focusChanges.send()
    }

    func requestFocus(_ id: UUID) {
        guard pane(id) != nil else { return }
        GusttySplitFocus.supersede(in: controller?.window)
        Task { @MainActor [weak self] in _ = await self?.focus(id) }
    }

    func focus(_ id: UUID) async -> Bool {
        guard let pane = pane(id), let controller, let window = controller.window,
              window.contentView != nil else { return false }
        GusttySplitFocus.supersede(in: window)
        focusedID = id
        if tree.zoomed != nil && tree.zoomed != tree.find(id: id) {
            tree = Tree(root: tree.root, zoomed: nil)
            synchronize()
        }
        if window.isMiniaturized { window.deminiaturize(nil) }
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        for _ in 0..<100 {
            guard self.pane(id) === pane, focusedID == id, window.contentView != nil else { return false }
            if let view = pane.terminal, view.window === window {
                if let session = view.gusttyForegroundUtility { return await view.focusUtility(session) }
                Ghostty.moveFocus(to: view)
                if view.isFirstResponder && window.isKeyWindow && NSApp.isActive { return true }
            } else if let view = pane.utility, view.window === window {
                window.makeFirstResponder(view)
                if window.firstResponder === view && window.isKeyWindow && NSApp.isActive { return true }
            }
            do { try await Task.sleep(for: .milliseconds(10)) } catch { return false }
        }
        return false
    }

    func close(_ id: UUID) {
        guard let pane = pane(id), let node = tree.find(id: id), let controller else { return }
        if let surface = pane.terminal?.surface {
            controller.ghostty.requestClose(surface: surface)
            return
        }
        let next = focusedID == id ? tree.focusTarget(for: .previous, from: node)?.id : focusedID
        tree = tree.removing(node)
        focusedID = next.flatMap { self.pane($0)?.id } ?? tree.first?.id
        synchronize()
        if tree.isEmpty { controller.closeTabImmediately() } else if let focusedID { requestFocus(focusedID) }
    }

    func toggleZoom(_ id: UUID) {
        guard let node = tree.find(id: id), tree.isSplit else { return }
        tree = Tree(root: tree.root, zoomed: tree.zoomed == node ? nil : node)
        synchronize()
        requestFocus(id)
    }

    func equalize() { tree = tree.equalized(); synchronize() }

    /// Membership edits cannot reuse layout-only undo snapshots. The transfer
    /// coordinator updates the destination first, then retires the old owner.
    func replaceForTransfer(_ updated: Tree) {
        tree = updated
        if let focusedID, pane(focusedID) == nil { self.focusedID = tree.first?.id }
        synchronize()
        controller?.rememberFocusedSurface(to: focusedID.flatMap { pane($0)?.terminal })
        if tree.isEmpty { controller?.window?.close() }
    }

    /// Rearrange the existing leaves, including their terminal surfaces and input views.
    func replaceForEditing(_ updated: Tree, action: String) {
        guard let controller else { return }
        let previous = tree
        let preservedFocus = GusttySplitFocus(window: controller.window)
        tree = updated
        synchronize()
        Task { @MainActor in _ = await preservedFocus.restore() }
        controller.undoManager?.setActionName(action)
        controller.undoManager?.registerUndo(withTarget: self, expiresAfter: controller.undoExpiration) { target in
            target.replaceForEditing(previous, action: action)
        }
    }

    func resize(_ node: Tree.Node, ratio: Double) {
        guard let updated = try? tree.replacing(node: node, with: node.resizing(to: ratio)) else { return }
        tree = updated
        synchronize()
    }

    func focusTarget(from id: UUID, direction: Ghostty.SplitFocusDirection) -> GusttyPane? {
        guard let node = tree.find(id: id) else { return nil }
        let target: Tree.FocusDirection
        switch direction {
        case .previous: target = .previous
        case .next: target = .next
        case .up: target = .spatial(.up)
        case .down: target = .spatial(.down)
        case .left: target = .spatial(.left)
        case .right: target = .spatial(.right)
        }
        return tree.focusTarget(for: target, from: node)
    }

    func moveFocus(from id: UUID, direction: Ghostty.SplitFocusDirection) {
        guard let target = focusTarget(from: id, direction: direction) else { return }
        if tree.isZoomed && controller?.ghostty.config.splitPreserveZoom.contains(.navigation) == true {
            tree = Tree(root: tree.root, zoomed: tree.find(id: target.id))
            synchronize()
        }
        requestFocus(target.id)
    }

    func resize(from id: UUID, direction: Ghostty.SplitResizeDirection, amount: UInt16) {
        guard let node = tree.find(id: id) else { return }
        let direction: Tree.Spatial.Direction = switch direction {
        case .left: .left
        case .right: .right
        case .up: .up
        case .down: .down
        }
        let size = tree.viewBounds { ($0.terminal?.bounds ?? $0.utility?.bounds ?? .zero).size }
        if let updated = try? tree.resizing(node: node, by: amount, in: direction, with: CGRect(origin: .zero, size: size)) {
            tree = updated
            synchronize()
        }
    }

    func drop(_ drop: TerminalSplitOperation.Drop) {
        guard let target = pane(drop.destination.id), let controller,
              let sourceController = BaseTerminalController.controller(owning: drop.payload),
              let sourceNode = sourceController.surfaceTree.find(id: drop.payload.id) else { return }
        let source = pane(drop.payload.id) ?? GusttyPane(drop.payload)
        let direction: Tree.NewDirection = switch drop.zone {
        case .top: .up
        case .bottom: .down
        case .left: .left
        case .right: .right
        }
        let remaining = tree.find(id: source.id).map { tree.removing($0) } ?? tree
        guard let updated = try? remaining.inserting(view: source, at: target, direction: direction) else { return }
        if sourceController !== controller {
            sourceController.replaceSurfaceTree(sourceController.surfaceTree.removing(sourceNode))
        }
        tree = updated
        synchronize()
        requestFocus(source.id)
    }

    static func execute(_ command: GusttyControlCommand.Layout) async -> GusttyControlResponse {
        guard GusttyWindowController.isEnabled else { return .failure("panes_disabled", "Utility panes are disabled in this build") }
        let id = command.paneID
        guard let controller = TerminalController.all.first(where: {
            $0.window?.contentView != nil && ($0.gusttyLayout?.pane(id) != nil || $0.surfaceTree.find(id: id) != nil)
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
        // Terminal-only commands retain Ghostty's existing undo and restoration
        // path. A tab needs the mixed host only when a utility is introduced.
        if controller.gusttyLayout == nil && command.utility == nil {
            guard let view = controller.surfaceTree.first(where: { $0.id == id }), let surface = view.surface else {
                return .failure("pane_not_found", "No live terminal with that ID")
            }
            var target = view
            switch command {
            case .zoom: controller.ghostty.splitToggleZoom(surface: surface)
            case .equalize: controller.ghostty.splitEqualize(surface: surface)
            case .split(_, let requestedDirection, _, _):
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
        let layout = controller.ensureGusttyLayout()
        var targetID = id
        switch command {
        case .zoom: layout.toggleZoom(id)
        case .equalize: layout.equalize()
        case .split(_, let requestedDirection, _, _):
            let direction: Tree.NewDirection = switch requestedDirection {
            case .left: .left
            case .up: .up
            case .down: .down
            case .right: .right
            }
            guard let added = layout.split(at: id, utility: command.utility,
                                           direction: direction, focusNewPane: focusNewPane) else {
                return .failure("split_failed", "The pane could not be split")
            }
            targetID = added.id
        }
        if focusNewPane {
            guard await layout.focus(targetID) else { return .failure("focus_failed", "The pane could not receive focus") }
        }
        return await inspect(targetID)
    }
}
