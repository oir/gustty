import Foundation
import Testing
@testable import Ghostty

struct GusttyLayoutSnapshotTests {
    private final class Leaf: Codable, Identifiable {
        let id: UUID
        let kind: GusttyPaneInfo.Kind
        init(_ kind: GusttyPaneInfo.Kind) { id = UUID(); self.kind = kind }
    }
    private typealias Tree = SplitTree<Leaf>
    private let tab = GusttyTabInfo(id: UUID(), windowID: UUID(), title: "Layout", isSelected: false)

    @Test func nestedTreePreservesSpatialOrderMetadataAndZoom() throws {
        let left = Leaf(.terminal), top = Leaf(.nativeExtension), bottom = Leaf(.terminal), agentID = UUID()
        let column = Tree.Node.split(.init(direction: .vertical, ratio: 0.3,
                                          left: .leaf(view: top), right: .leaf(view: bottom)))
        let tree = Tree(root: .split(.init(direction: .horizontal, ratio: 0.6,
                                          left: .leaf(view: left), right: column)), zoomed: column)
        let snapshot = GusttyLayoutSnapshot(tree: tree, tab: tab, selectedPaneID: bottom.id, focusedPaneID: nil) {
            .init(id: $0.id, kind: $0.kind, title: $0.kind.rawValue,
                  workingDirectory: $0 === left ? "/tmp/project" : nil, agentIDs: $0 === left ? [agentID] : [])
        }
        #expect(snapshot.tab == tab && snapshot.selectedPaneID == bottom.id && snapshot.focusedPaneID == nil)
        #expect(snapshot.zoomedPaneIDs == [top.id, bottom.id])
        let root = try #require(snapshot.root)
        #expect(root.kind == .split && root.direction == .leftRight && root.ratio == 0.6)
        let children = try #require(root.children)
        #expect(children.count == 2)
        #expect(children[0].pane?.id == left.id && children[0].pane?.workingDirectory == "/tmp/project")
        #expect(children[0].pane?.agentIDs == [agentID])
        #expect(children[1].direction == .topBottom && children[1].ratio == 0.3)
        #expect(children[1].children?.compactMap { $0.pane?.id } == [top.id, bottom.id])
        #expect(children[1].children?.compactMap { $0.pane?.kind } == [.nativeExtension, .terminal])
        let response = GusttyControlResponse(ok: true, layout: snapshot)
        let encoded = try response.encoded()
        let decoded = try JSONDecoder().decode(GusttyControlResponse.self, from: encoded)
        #expect(decoded.layout == snapshot)
        let json = try #require(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        let wireLayout = try #require(json["layout"] as? [String: Any])
        #expect(wireLayout["focusedPaneID"] == nil)
        #expect((wireLayout["root"] as? [String: Any])?["direction"] as? String == "left-right")
        #expect(tree.zoomed == column && tree.count == 3)
    }

    @Test func snapshotsFollowResizeRemovalAndSingleLeafWithoutChangingTheTree() throws {
        let a = Leaf(.terminal), b = Leaf(.terminal)
        let original = try Tree(view: a).inserting(view: b, at: a, direction: .down)
        func snapshot(_ tree: Tree) -> GusttyLayoutSnapshot {
            .init(tree: tree, tab: tab, selectedPaneID: a.id, focusedPaneID: a.id) {
                .init(id: $0.id, kind: $0.kind, title: "Shell")
            }
        }
        let root = try #require(original.root)
        let resized = try original.replacing(node: root, with: root.resizing(to: 0.7))
        #expect(snapshot(original).root?.ratio == 0.5)
        #expect(snapshot(resized).root?.ratio == 0.7)
        let single = resized.removing(try #require(resized.find(id: b.id)))
        #expect(snapshot(single).root?.pane?.id == a.id)
        #expect(snapshot(single).root?.children == nil && snapshot(single).root?.direction == nil)
        #expect(snapshot(single).focusedPaneID == a.id && snapshot(single).zoomedPaneIDs.isEmpty)
        let empty = snapshot(Tree())
        #expect(empty.root == nil && empty.selectedPaneID == nil && empty.focusedPaneID == nil)
    }

    @Test func layoutQueryRequiresOnlyAnExplicitTabAndValidProtocol() throws {
        let parsed = try GusttyCLI.parse(["tabs", "layout", tab.id.uuidString], environment: [:]).request
        #expect(parsed.command == "tabs.layout" && parsed.tabID == tab.id)
        #expect(gusttyValidationFailure(parsed) == nil)
        for args in [["tabs", "layout"], ["tabs", "layout", "bad"], ["tabs", "layout", tab.id.uuidString, "extra"]] {
            #expect(throws: (any Error).self) { try GusttyCLI.parse(args, environment: [:]) }
        }
        for request in [GusttyControlRequest(command: "tabs.layout"),
                        .init(command: "tabs.layout", windowID: UUID(), tabID: tab.id),
                        .init(command: "tabs.layout", tabID: tab.id, workingDirectory: "/tmp"),
                        .init(command: "tabs.layout", tabID: tab.id, paneID: UUID())] {
            #expect(gusttyValidationFailure(request)?.error?.code == "invalid_request")
        }
        #expect(gusttyValidationFailure(.init(version: 2, command: "tabs.layout", tabID: tab.id))?
            .error?.code == "unsupported_version")
    }
}
