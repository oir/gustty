import SwiftUI

struct GusttyPaneTreeView: View {
    @ObservedObject var layout: GusttyPaneLayout

    var body: some View {
        if let node = layout.tree.zoomed ?? layout.tree.root {
            GusttyPaneSubtreeView(layout: layout, node: node, isRoot: node == layout.tree.root)
                .id(node.structuralIdentity)
        }
    }
}

private struct GusttyPaneSubtreeView: View {
    @EnvironmentObject var ghostty: Ghostty.App
    @ObservedObject var layout: GusttyPaneLayout
    let node: GusttyPaneLayout.Tree.Node
    var isRoot = false

    var body: some View {
        switch node {
        case .leaf(let pane):
            if let terminal = pane.terminal {
                TerminalSplitLeaf(surfaceView: terminal, isSplit: !isRoot) { action in
                    if case .drop(let drop) = action { layout.drop(drop) }
                }
            } else if let utility = pane.utility {
                VStack(spacing: 0) {
                    HStack(spacing: 8) {
                        Label(utility.title, systemImage: utility.kind.symbol)
                            .lineLimit(1)
                        Spacer(minLength: 0)
                        Menu {
                            Button("Split Terminal Right") { layout.split(at: pane.id, utility: nil, direction: .right) }
                            Button("Split Terminal Below") { layout.split(at: pane.id, utility: nil, direction: .down) }
                            ForEach(GusttyUtilityKind.builtins) { kind in
                                Button("Split \(kind.title) Right") { layout.split(at: pane.id, utility: kind, direction: .right) }
                                Button("Split \(kind.title) Below") { layout.split(at: pane.id, utility: kind, direction: .down) }
                            }
                            Divider()
                            Button("Equalize Splits") { layout.equalize() }
                        } label: { Image(systemName: "rectangle.split.2x1") }
                        .menuStyle(.borderlessButton)
                        .fixedSize()
                        .help("Split Pane")
                        .accessibilityLabel("Split Pane")
                        .accessibilityIdentifier("gustty-utility-split")
                        Button { layout.toggleZoom(pane.id) } label: {
                            Image(systemName: layout.tree.isZoomed ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right")
                        }
                        .buttonStyle(.borderless)
                        .disabled(!layout.tree.isSplit)
                        .help("Zoom Pane")
                        .accessibilityLabel("Zoom Pane")
                        .accessibilityIdentifier("gustty-utility-zoom")
                        Button { layout.close(pane.id) } label: { Image(systemName: "xmark") }
                            .buttonStyle(.borderless)
                            .help("Close Utility Pane")
                            .accessibilityLabel("Close Utility Pane")
                            .accessibilityIdentifier("gustty-close-utility")
                    }
                    .padding(12)
                    .background(layout.focusedID == pane.id ? Color.accentColor.opacity(0.12) : Color.clear)
                    Divider()
                    GusttyUtilityPaneView(pane: utility)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .clipped()
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier("gustty-utility-pane-\(pane.id)")
            }
        case .split(let split):
            SplitView(split.direction == .horizontal ? .horizontal : .vertical,
                      .init(get: { CGFloat(split.ratio) }, set: { layout.resize(node, ratio: $0) }),
                      dividerColor: ghostty.config.splitDividerColor,
                      left: { GusttyPaneSubtreeView(layout: layout, node: split.left) },
                      right: { GusttyPaneSubtreeView(layout: layout, node: split.right) },
                      onEqualize: { layout.equalize() })
        }
    }
}
