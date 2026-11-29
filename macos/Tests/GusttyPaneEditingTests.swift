import Foundation
import Testing
@testable import Ghostty

struct GusttyPaneEditingTests {
    private final class Leaf: Codable, Identifiable {
        let id: UUID
        init() { id = UUID() }
    }
    private typealias Tree = SplitTree<Leaf>
    private let bounds = CGRect(x: 0, y: 0, width: 1000, height: 500)

    @MainActor private final class UndoValue {
        var value = 0
        func set(_ value: Int, manager: UndoManager) {
            let old = self.value
            self.value = value
            manager.registerUndo(withTarget: self) { $0.set(old, manager: manager) }
        }
    }

    @MainActor @Test func consecutiveCLIRequestsUndoIndependentlyFromEachOtherAndNativeEvents() {
        let manager = UndoManager(), value = UndoValue()
        value.set(1, manager: manager) // An automatic native event group is open.
        GusttyPaneEditing.withUndoGroup(manager) { value.set(2, manager: manager) }
        GusttyPaneEditing.withUndoGroup(manager) { value.set(3, manager: manager) }
        #expect(manager.groupsByEvent && manager.groupingLevel == 0)
        manager.undo()
        #expect(value.value == 2)
        manager.undo()
        #expect(value.value == 1)
        manager.undo()
        #expect(value.value == 0)
        manager.redo()
        manager.redo()
        manager.redo()
        #expect(value.value == 3)
        manager.removeAllActions()
    }

    @Test func resizeUsesNearestMatchingDividerAndNativeLimits() throws {
        let a = Leaf(), b = Leaf(), c = Leaf()
        let tree = try Tree(view: a).inserting(view: b, at: a, direction: .right)
            .inserting(view: c, at: b, direction: .down)
        let resized = try GusttyPaneEditing.applying(.init(command: "panes.resize", paneID: c.id, direction: "left", amount: 100),
                                                      to: tree, bounds: bounds)
        guard case .split(let root) = resized.root, case .split(let column) = root.right else {
            Issue.record("Expected nested layout"); return
        }
        #expect(abs(root.ratio - 0.4) < 0.001 && column.ratio == 0.5)
        #expect(Array(resized).map(\.id) == [a.id, b.id, c.id])
        let clamped = try GusttyPaneEditing.applying(.init(command: "panes.resize", paneID: c.id, direction: "down", amount: 65535),
                                                      to: resized, bounds: bounds)
        guard case .split(let outer) = clamped.root, case .split(let inner) = outer.right else { return }
        #expect(outer.ratio == root.ratio && inner.ratio == 0.9)
        #expect(throws: (any Error).self) {
            try GusttyPaneEditing.applying(.init(command: "panes.resize", paneID: a.id, direction: "up", amount: 10),
                                           to: tree, bounds: bounds)
        }
    }

    @Test func swapKeepsObjectsRatiosAndZoomedIdentity() throws {
        let a = Leaf(), b = Leaf(), c = Leaf()
        let original = try Tree(view: a).inserting(view: b, at: a, direction: .right)
            .inserting(view: c, at: b, direction: .down)
        let root = try #require(original.root)
        let tree = Tree(root: root.resizing(to: 0.7), zoomed: original.find(id: a.id))
        let swapped = try GusttyPaneEditing.applying(.init(command: "panes.swap", paneID: a.id, targetPaneID: c.id),
                                                      to: tree, bounds: bounds)
        #expect(Array(swapped).map(\.id) == [c.id, b.id, a.id])
        #expect(swapped.first === c && swapped.zoomed == tree.zoomed)
        guard case .split(let split) = swapped.root else { return }
        #expect(split.ratio == 0.7)
        let again = try GusttyPaneEditing.applying(.init(command: "panes.swap", paneID: a.id, targetPaneID: c.id),
                                                    to: swapped, bounds: bounds)
        #expect(again.root == tree.root && again.zoomed == tree.zoomed)
    }

    @Test func movingRetainsEveryLeafAndBuildsTheRequestedSplit() throws {
        for direction in ["left", "right", "up", "down"] {
            let a = Leaf(), b = Leaf(), c = Leaf()
            let original = try Tree(view: a).inserting(view: b, at: a, direction: .right)
                .inserting(view: c, at: b, direction: .down)
            let tree = Tree(root: original.root, zoomed: original.find(id: b.id))
            let moved = try GusttyPaneEditing.applying(.init(command: "panes.move", paneID: c.id,
                direction: direction, targetPaneID: a.id), to: tree, bounds: bounds)
            #expect(Set(moved.map(\.id)) == Set(tree.map(\.id)) && moved.count == 3)
            #expect(moved.zoomed == tree.zoomed)
            guard case .split(let outer) = moved.root, case .split(let inner) = outer.left else {
                Issue.record("Expected source beside destination"); continue
            }
            #expect(inner.direction == (["left", "right"].contains(direction) ? .horizontal : .vertical))
            #expect(Tree.Node.split(inner).map(\.id) == (["left", "up"].contains(direction) ? [c.id, a.id] : [a.id, c.id]))
        }
    }

    @Test func missingDestinationsAndSinglePaneResizeCannotMutateTheTree() {
        let a = Leaf(), tree = Tree(view: Leaf())
        for request in [GusttyControlRequest(command: "panes.swap", paneID: tree.first?.id, targetPaneID: a.id),
                        .init(command: "panes.move", paneID: a.id, direction: "down", targetPaneID: tree.first?.id),
                        .init(command: "panes.resize", paneID: tree.first?.id, direction: "right", amount: 10)] {
            #expect(throws: (any Error).self) { try GusttyPaneEditing.applying(request, to: tree, bounds: bounds) }
        }
        #expect(tree.count == 1)
    }

    @Test func transferKeepsExactLeavesAndUnrelatedGeometryInBothTrees() throws {
        for direction in GusttyControlCommand.Direction.allCases {
            let a = Leaf(), b = Leaf(), c = Leaf(), d = Leaf(), e = Leaf()
            let source = try Tree(view: a).inserting(view: b, at: a, direction: .right)
                .inserting(view: c, at: b, direction: .down)
            let destination = try Tree(view: d).inserting(view: e, at: d, direction: .down)
            let result = try GusttyPaneTransfer.applying(b.id, from: source, to: destination, beside: e.id, direction: direction)
            #expect(result.source.map(\.id) == [a.id, c.id])
            #expect(result.source.first === a && result.source[1] === c)
            #expect(result.destination.first(where: { $0.id == b.id }) === b)
            #expect(Set(result.source.map(\.id)).isDisjoint(with: result.destination.map(\.id)))
            #expect(result.source.count + result.destination.count == 5)
            guard case .split(let root) = result.destination.root, case .split(let added) = root.right else {
                Issue.record("Expected new split beside the destination"); continue
            }
            #expect(root.direction == .vertical && root.ratio == 0.5 && root.left == .leaf(view: d))
            #expect(added.direction == ([.left, .right].contains(direction) ? .horizontal : .vertical))
            #expect(Tree.Node.split(added).map(\.id) == ([.left, .up].contains(direction) ? [b.id, e.id] : [e.id, b.id]))
            #expect(source.count == 3 && destination.count == 2)
        }
    }

    @Test func transferHandlesEmptySourcesAndOnlyRetainsValidZoom() throws {
        let a = Leaf(), b = Leaf(), c = Leaf(), d = Leaf()
        let source = try Tree(view: a).inserting(view: b, at: a, direction: .right)
        let destination = try Tree(view: c).inserting(view: d, at: c, direction: .right)
        for zoomed in [a, b] {
            let result = try GusttyPaneTransfer.applying(a.id, from: Tree(root: source.root, zoomed: source.find(id: zoomed.id)),
                to: Tree(root: destination.root, zoomed: destination.find(id: c.id)), beside: d.id, direction: .down)
            #expect(result.source.count == 1 && result.source.zoomed == nil)
            #expect(result.destination.zoomed == destination.find(id: c.id))
        }
        let result = try GusttyPaneTransfer.applying(a.id, from: Tree(view: a), to: destination, beside: c.id, direction: .up)
        #expect(result.source.isEmpty && result.source.zoomed == nil)
        #expect(result.destination.first === a)
    }

    @Test func transferRejectsMissingTargetsAndOverlappingOwnersWithoutChangingEitherTree() throws {
        let a = Leaf(), b = Leaf(), source = Tree(view: Leaf()), destination = Tree(view: Leaf())
        for (id, target) in [(a.id, destination.first!.id), (source.first!.id, b.id)] {
            #expect(throws: (any Error).self) {
                try GusttyPaneTransfer.applying(id, from: source, to: destination, beside: target, direction: .right)
            }
        }
        #expect(throws: (any Error).self) {
            try GusttyPaneTransfer.applying(a.id, from: Tree(view: a), to: Tree(view: a), beside: a.id, direction: .left)
        }
        #expect(source.count == 1 && destination.count == 1)
    }

    @Test func parserAndWireValidationRequireExplicitEditingArguments() throws {
        let a = UUID(), b = UUID()
        for args in [["panes", "resize", a.uuidString, "right", "50"], ["panes", "swap", a.uuidString, b.uuidString],
                     ["panes", "move", a.uuidString, b.uuidString, "up"]] {
            let request = try GusttyCLI.parse(args, environment: [:]).request
            #expect(gusttyValidationFailure(request) == nil)
            let decoded = try JSONDecoder().decode(GusttyControlRequest.self, from: JSONEncoder().encode(request))
            #expect(decoded.targetPaneID == request.targetPaneID && decoded.amount == request.amount)
            #expect(gusttyValidationFailure(decoded) == nil)
        }
        for args in [["panes", "resize", a.uuidString, "right", "0"], ["panes", "resize", a.uuidString, "up", "65536"],
                     ["panes", "resize", a.uuidString, "up", "-2"], ["panes", "resize", a.uuidString, "up", "1.5"],
                     ["panes", "swap", a.uuidString, a.uuidString], ["panes", "move", a.uuidString, b.uuidString, "sideways"],
                     ["panes", "swap", a.uuidString, b.uuidString, "extra"], ["panes", "resize"]] {
            #expect(throws: (any Error).self) { try GusttyCLI.parse(args, environment: [:]) }
        }
        for request in [GusttyControlRequest(command: "panes.resize", paneID: a, direction: "right"),
                        .init(command: "panes.resize", paneID: a, direction: "right", targetPaneID: b, amount: 4),
                        .init(command: "panes.swap", paneID: a, direction: "left", targetPaneID: b),
                        .init(command: "panes.move", paneID: a, direction: "left", targetPaneID: a),
                        .init(command: "panes.move", tabID: UUID(), paneID: a, direction: "left", targetPaneID: b)] {
            #expect(gusttyValidationFailure(request)?.error?.code == "invalid_request")
        }
        #expect(gusttyValidationFailure(.init(version: 2, command: "panes.swap"))?.error?.code == "unsupported_version")
    }
}
