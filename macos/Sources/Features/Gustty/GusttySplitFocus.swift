import AppKit

/// Split-tree identity changes briefly detach existing NSViews. Keep the same
/// input view through that reattachment, without activating a window or tab.
@MainActor
struct GusttySplitFocus {
    private weak var window: NSWindow?
    private weak var responder: NSView?
    private weak var input: NSView?
    private weak var utility: GusttyUtilityPane?
    private var inputIdentifier: String?
    private var inputClass: ObjectIdentifier?
    private var inputPosition: Int?
    private var selectedRange: NSRange?
    private weak var selection: GusttyFocusSelection?
    private var revision: UInt64 = 0
    private let isAppActive: @MainActor () -> Bool

    init(window: NSWindow?, isAppActive: @escaping @MainActor () -> Bool = { NSApp.isActive }) {
        self.isAppActive = isAppActive
        guard isAppActive(), let window, window.isKeyWindow, let input = Self.input(in: window) else { return }
        self.window = window
        responder = window.firstResponder as? NSView
        self.input = input
        inputIdentifier = input.accessibilityIdentifier()
        inputClass = ObjectIdentifier(type(of: input))
        if let editor = window.firstResponder as? NSTextView, editor.isFieldEditor {
            selectedRange = editor.selectedRange()
        }
        // A utility keeps its NSView identity while SwiftUI can rebuild the
        // controls below it. Native control ordinals also work when a SwiftUI
        // accessibility ID is only exposed on a virtual accessibility element.
        var ancestor: NSView? = input
        while let view = ancestor {
            if let pane = view as? GusttyUtilityPane {
                utility = pane
                inputPosition = matchingInputs(in: pane).firstIndex { $0 === input }
                break
            }
            ancestor = view.superview
        }
        selection = (window as? any GusttyFocusTrackingWindow)?.gusttyFocusSelection
        selection?.didSelect(input)
        revision = selection?.revision ?? 0
    }

    /// The field editor is shared by multiple controls. Its delegate identifies
    /// the actual input; the window/content view are only detachment fallbacks.
    private static func input(for responder: NSResponder?) -> NSView? {
        if let editor = responder as? NSTextView, editor.isFieldEditor { return editor.delegate as? NSView }
        return responder as? NSView
    }

    private static func input(in window: NSWindow) -> NSView? {
        let view = input(for: window.firstResponder)
        return view === window.contentView ? nil : view
    }

    static func didSelect(in window: NSWindow) {
        (window as? any GusttyFocusTrackingWindow)?.gusttyFocusSelection.didSelect(input(in: window))
    }

    static func supersede(in window: NSWindow?) {
        (window as? any GusttyFocusTrackingWindow)?.gusttyFocusSelection.supersedeRestoration()
    }

    func containsInput(in pane: NSView) -> Bool {
        guard let input else { return false }
        return input === pane || input.isDescendant(of: pane)
    }

    private func matchingInputs(in view: NSView) -> [NSView] {
        let own = ObjectIdentifier(type(of: view)) == inputClass ? [view] : []
        return own + view.subviews.flatMap { matchingInputs(in: $0) }
    }

    private func replacement(in pane: NSView) -> NSView? {
        let controls = matchingInputs(in: pane)
        if let inputIdentifier, !inputIdentifier.isEmpty,
           let identified = controls.first(where: { $0.accessibilityIdentifier() == inputIdentifier }) { return identified }
        guard let inputPosition, controls.indices.contains(inputPosition) else { return nil }
        return controls[inputPosition]
    }

    private func restoreControl(_ target: NSView, in window: NSWindow) -> Bool {
        guard window.makeFirstResponder(target) else { return false }
        if let selectedRange, let editor = window.firstResponder as? NSTextView,
           editor.isFieldEditor, Self.input(for: editor) === target {
            let length = (editor.string as NSString).length
            let location = min(selectedRange.location, length)
            editor.setSelectedRange(NSRange(location: location, length: min(selectedRange.length, length - location)))
        }
        return true
    }

    /// A field editor belongs to its old window. After following a transferred
    /// utility, ask its actual control for an editor in the destination instead.
    /// A newer input selection takes precedence over the original control.
    func restoreMovedInput(in pane: NSView) async -> Bool {
        guard let destination = pane.window else { return false }
        // Let SwiftUI finish replacing controls and settling first responder
        // before capturing the destination's focus revision. During this wait,
        // a different input/app/window always wins over following the old field.
        do { try await Task.sleep(for: .milliseconds(10)) } catch { return false }
        guard isAppActive(), destination.isKeyWindow, destination.firstResponder === pane else { return true }
        let selection = (destination as? any GusttyFocusTrackingWindow)?.gusttyFocusSelection
        let revision = selection?.revision
        for _ in 0..<100 {
            do { try await Task.sleep(for: .milliseconds(10)) } catch { return false }
            guard isAppActive(), destination.isKeyWindow, destination.contentView != nil,
                  selection?.revision == revision, destination.firstResponder === pane else { return true }
            // NSHostingView can recreate its NSTextField during reparenting.
            // Scope control recovery to this exact pane, never another copy.
            let target = containsInput(in: pane) ? input : replacement(in: pane)
            guard let target, target.window === destination else { continue }
            if target === pane { return true }
            return restoreControl(target, in: destination)
        }
        return false
    }

    func restore() async -> Bool {
        guard let window, input != nil || utility != nil else { return true }
        // Give SwiftUI the next runloop to publish the new tree before checking
        // the original view. A synchronous check would see its old attachment.
        for _ in 0..<100 {
            do { try await Task.sleep(for: .milliseconds(10)) } catch { return false }
            // A person switching apps/tabs/windows while the command completes
            // must win over the captured focus. Never bring this window forward.
            guard isAppActive(), window.isKeyWindow, window.contentView != nil else { return true }
            if let selection, selection.revision != revision { return true }
            // Also check the current owner of a reused field editor, which can
            // change without AppKit replacing the first-responder object.
            if let responder, let owner = Self.input(for: responder), owner !== input { return true }
            if let current = Self.input(in: window), current !== input { return true }
            if let utility, utility.window === window, input?.window !== window,
               let replacement = replacement(in: utility), replacement.window === window {
                return restoreControl(replacement, in: window)
            }
            if let responder, responder.window === window {
                return window.firstResponder === responder || window.makeFirstResponder(responder)
            }
        }
        return false
    }
}
