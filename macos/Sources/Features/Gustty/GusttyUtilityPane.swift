import AppKit
import SwiftUI

/// Native utility lifetime, sizing, and focus, independent of its content.
class GusttyUtilityPane: NSView {
    let id: UUID
    var foregroundFocus: (() -> Void)?
    let kind: GusttyUtilityKind
    var title: String { kind.title }
    var symbol: String { kind.symbol }

    init(kind: GusttyUtilityKind, id: UUID = UUID()) {
        self.id = id
        self.kind = kind
        super.init(frame: .zero)
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel(title)
        setAccessibilityIdentifier("gustty-\(kind.rawValue)-\(id.uuidString)")
    }

    func install<Content: View>(_ view: Content) {
        let content = NSHostingView(rootView: view)
        // The split or window owns the pane's size. Do not export the utility's
        // ideal content size as AppKit constraints that prevent shrinking.
        content.sizingOptions = []
        installNativeView(content)
    }

    func installNativeView(_ content: NSView) {
        addSubview(content)
        content.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            content.leadingAnchor.constraint(equalTo: leadingAnchor),
            content.trailingAnchor.constraint(equalTo: trailingAnchor),
            content.topAnchor.constraint(equalTo: topAnchor),
            content.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func focusContent() { window?.makeFirstResponder(self) }

    /// Text fields own their native editor. Record the pane without taking
    /// first responder away from that editor.
    func contentFocusChanged(_ focused: Bool) {
        if focused { foregroundFocus?() }
        GusttyTerminalRegistry.shared.focusChanges.send()
    }

    var isFocused: Bool { Self.hasFocus(in: self) }

    static func hasFocus(in container: NSView) -> Bool {
        guard let window = container.window, NSApp.isActive, window.isKeyWindow else { return false }
        if let view = window.firstResponder as? NSView, view === container || view.isDescendant(of: container) { return true }
        if let editor = window.firstResponder as? NSTextView, editor.isFieldEditor,
           let field = editor.delegate as? NSView { return field === container || field.isDescendant(of: container) }
        return false
    }

    override var acceptsFirstResponder: Bool { true }

    override func becomeFirstResponder() -> Bool {
        let accepted = super.becomeFirstResponder()
        if accepted { foregroundFocus?(); GusttyTerminalRegistry.shared.focusChanges.send() }
        return accepted
    }

    override func resignFirstResponder() -> Bool {
        let accepted = super.resignFirstResponder()
        if accepted { GusttyTerminalRegistry.shared.focusChanges.send() }
        return accepted
    }
}

struct GusttyUtilityPaneView: NSViewRepresentable {
    let pane: GusttyUtilityPane
    func makeNSView(context: Context) -> GusttyUtilityPane { pane }
    func updateNSView(_ nsView: GusttyUtilityPane, context: Context) {}
}
