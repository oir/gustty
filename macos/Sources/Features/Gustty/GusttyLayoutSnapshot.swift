import AppKit

/// A value-only view of the app's existing tree, including leaves hidden by zoom.
/// Reading a layout never installs a mixed host or takes ownership of surfaces.
struct GusttyLayoutSnapshot: Codable, Equatable, Sendable {
    struct Pane: Codable, Equatable, Sendable {
        let id: UUID
        let kind: GusttyPaneInfo.Kind
        let title: String
        var workingDirectory: String?
        var agentIDs: [UUID] = []
    }

    struct Node: Codable, Equatable, Sendable {
        enum Kind: String, Codable, Sendable { case pane, split }
        /// Describes where the children are, rather than the divider's orientation.
        enum Direction: String, Codable, Sendable {
            case leftRight = "left-right"
            case topBottom = "top-bottom"
        }

        let kind: Kind
        var pane: Pane?
        var direction: Direction?
        /// Fraction allocated to children[0] (left or top), excluding divider pixels.
        var ratio: Double?
        var children: [Node]?
    }

    let tab: GusttyTabInfo
    /// The tab's remembered selection, even when another tab/window has keyboard focus.
    let selectedPaneID: UUID?
    /// Actual keyboard focus in the active app; nil for a background tab/window.
    let focusedPaneID: UUID?
    /// Leaves within the zoomed node. Empty when unzoomed; root always contains every pane.
    let zoomedPaneIDs: [UUID]
    let root: Node?

    init<View>(tree: SplitTree<View>, tab: GusttyTabInfo, selectedPaneID: UUID?, focusedPaneID: UUID?,
               describe: (View) -> Pane) where View.ID == UUID {
        func node(_ source: SplitTree<View>.Node) -> Node {
            switch source {
            case .leaf(let view): return .init(kind: .pane, pane: describe(view))
            case .split(let split):
                return .init(kind: .split, direction: split.direction == .horizontal ? .leftRight : .topBottom,
                             ratio: split.ratio, children: [node(split.left), node(split.right)])
            }
        }
        self.tab = tab
        self.selectedPaneID = selectedPaneID.flatMap { tree.find(id: $0) == nil ? nil : $0 }
        self.focusedPaneID = focusedPaneID.flatMap { tree.find(id: $0) == nil ? nil : $0 }
        zoomedPaneIDs = tree.zoomed?.map(\.id) ?? []
        root = tree.root.map(node)
    }
}

extension GusttyLayoutSnapshot {
    @MainActor
    static func capture(_ controller: TerminalController, tab: GusttyTabInfo) -> Self {
        let agents = Dictionary(grouping: GusttyAgentStore.shared.agents, by: \.terminalID)
        func describe(_ view: Ghostty.SurfaceView) -> Pane {
            if let utility = GusttyPaneRegistry.shared.foregroundInfo(for: view.id) {
                return .init(id: view.id, kind: utility.kind, title: utility.title, workingDirectory: view.pwd,
                             agentIDs: (agents[view.id] ?? []).map(\.id))
            }
            return .init(id: view.id, kind: .terminal, title: view.title, workingDirectory: view.pwd,
                  agentIDs: (agents[view.id] ?? []).map(\.id))
        }
        func focused(_ view: Ghostty.SurfaceView) -> Bool {
            GusttyPaneRegistry.shared.foregroundInfo(for: view.id)?.isFocused
                ?? (NSApp.isActive && controller.window?.isKeyWindow == true && view.isFirstResponder)
        }
        if let layout = controller.gusttyLayout {
            let focusedID = layout.tree.first { pane in
                pane.terminal.map(focused) ?? pane.utility?.isFocused ?? false
            }?.id
            return .init(tree: layout.tree, tab: tab, selectedPaneID: layout.focusedID, focusedPaneID: focusedID) { pane in
                if let view = pane.terminal { return describe(view) }
                // Every GusttyPane is constructed with either a terminal or a utility.
                let utility = pane.utility!
                return .init(id: pane.id, kind: utility.kind.paneKind, title: utility.title)
            }
        }
        return .init(tree: controller.surfaceTree, tab: tab, selectedPaneID: controller.focusedSurface?.id,
                     focusedPaneID: controller.surfaceTree.first(where: focused)?.id, describe: describe)
    }
}
