import AppKit
import Testing
@testable import Ghostty

/// Non-view leaves exercise the same tree used for terminal/utility identities.
struct PaneSplitTreeTests {
    private final class Pane: Codable, Identifiable {
        let id: UUID
        let terminal: Bool
        init(terminal: Bool) { id = UUID(); self.terminal = terminal }
    }

    @Test func projectionKeepsSurvivingTopologyRatiosAndIdentities() throws {
        let a = Pane(terminal: true), b = Pane(terminal: true), utility = Pane(terminal: false)
        typealias Tree = SplitTree<Pane>
        let terminals = Tree.Node.split(.init(direction: .vertical, ratio: 0.3,
                                              left: .leaf(view: a), right: .leaf(view: b)))
        let tree = Tree(root: .split(.init(direction: .horizontal, ratio: 0.7,
                                           left: terminals, right: .leaf(view: utility))), zoomed: nil)
        let projected = tree.projectingLeaves { $0.terminal ? $0 : nil }
        #expect(projected.root == terminals)
        #expect(projected.first === a && projected.root?.rightmostLeaf() === b)
        #expect(tree.count == 3 && projected.count == 2)
        #expect(projected.find(id: utility.id) == nil)
    }

    @Test func removingLastTerminalDoesNotEmptyUtilityLayout() throws {
        let terminal = Pane(terminal: true), utility = Pane(terminal: false)
        let tree = try SplitTree(view: terminal).inserting(view: utility, at: terminal, direction: .right)
        let remaining = tree.removing(try #require(tree.find(id: terminal.id)))
        #expect(!remaining.isEmpty && remaining.first === utility)
        #expect(remaining.projectingLeaves { $0.terminal ? $0 : nil }.isEmpty)
        #expect(tree.count == 2)
    }

    @Test func nonViewLeavesShareNavigationResizeAndZoom() throws {
        let terminal = Pane(terminal: true), utility = Pane(terminal: false)
        let tree = try SplitTree(view: terminal).inserting(view: utility, at: terminal, direction: .right)
        let terminalNode = try #require(tree.find(id: terminal.id))
        let utilityNode = try #require(tree.find(id: utility.id))
        #expect(tree.focusTarget(for: .spatial(.right), from: terminalNode) === utility)
        #expect(tree.focusTarget(for: .previous, from: utilityNode) === terminal)
        #expect(tree.viewBounds { _ in CGSize(width: 200, height: 300) } == CGSize(width: 400, height: 300))
        let resized = try tree.resizing(node: terminalNode, by: 40, in: .right,
                                       with: CGRect(x: 0, y: 0, width: 400, height: 300))
        #expect(resized.root != tree.root)
        #expect(resized.first === terminal && resized.root?.rightmostLeaf() === utility)
        let zoomed = SplitTree(root: resized.root, zoomed: utilityNode)
        #expect(zoomed.isZoomed && zoomed.count == 2)
        #expect(zoomed.projectingLeaves { $0.terminal ? $0 : nil }.zoomed == nil)
    }
}
