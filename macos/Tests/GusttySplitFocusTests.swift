import AppKit
import Testing
@testable import Ghostty

/// Exercise the real window responder methods without showing/activating a
/// window. Only the key-window/application-active gates are supplied by tests.
@MainActor
struct GusttySplitFocusTests {
    private final class Window: TerminalWindow {
        var key = true
        override var isKeyWindow: Bool { key }
    }

    private final class QuickWindow: QuickTerminalWindow {
        override var isKeyWindow: Bool { true }
    }

    private final class Input: NSView, NSTextViewDelegate {
        override var acceptsFirstResponder: Bool { true }
    }

    private func window() -> Window {
        let window = Window(contentRect: NSRect(x: 0, y: 0, width: 400, height: 300),
                            styleMask: .borderless, backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.contentView = NSView(frame: window.frame)
        return window
    }

    private func input(in window: NSWindow) -> Input {
        let input = Input(frame: NSRect(x: 0, y: 0, width: 100, height: 100))
        window.contentView?.addSubview(input)
        return input
    }

    @Test func newerSameWindowSelectionWins() async throws {
        let window = window(), original = input(in: window), selected = input(in: window)
        defer { window.close() }
        try #require(window.makeFirstResponder(original))
        let capture = GusttySplitFocus(window: window, isAppActive: { true })
        try #require(window.makeFirstResponder(selected))
        #expect(await capture.restore())
        #expect(window.firstResponder === selected)
    }

    @Test func movedInputRestoresTheControlInItsNewWindow() async throws {
        let source = window(), destination = window()
        defer { source.close(); destination.close() }
        let pane = input(in: source), field = Input(frame: pane.bounds)
        pane.addSubview(field)
        try #require(source.makeFirstResponder(field))
        let capture = GusttySplitFocus(window: source, isAppActive: { true })
        #expect(capture.containsInput(in: pane))
        #expect(!capture.containsInput(in: destination.contentView!))
        try #require(source.makeFirstResponder(nil))
        pane.removeFromSuperview()
        destination.contentView?.addSubview(pane)
        try #require(destination.makeFirstResponder(pane))
        #expect(await capture.restoreMovedInput(in: pane))
        #expect(destination.firstResponder === field)
    }

    @Test func followingAMovedPaneDoesNotOverwriteANewerSelection() async throws {
        let source = window(), destination = window()
        defer { source.close(); destination.close() }
        let pane = input(in: source), field = Input(frame: pane.bounds), other = input(in: destination)
        pane.addSubview(field)
        try #require(source.makeFirstResponder(field))
        let capture = GusttySplitFocus(window: source, isAppActive: { true })
        try #require(source.makeFirstResponder(nil))
        pane.removeFromSuperview()
        destination.contentView?.addSubview(pane)
        try #require(destination.makeFirstResponder(other))
        #expect(await capture.restoreMovedInput(in: pane))
        #expect(destination.firstResponder === other)
        destination.key = false
        try #require(destination.makeFirstResponder(pane))
        #expect(await capture.restoreMovedInput(in: pane))
        #expect(destination.firstResponder === pane)
    }

    @Test func rebuiltFieldWithoutANativeAccessibilityIDKeepsItsSelection() async throws {
        let source = window(), destination = window()
        defer { source.close(); destination.close() }
        let pane = GusttyUtilityPane(kind: .nativeExtension)
        source.contentView?.addSubview(pane)
        pane.addSubview(NSTextField(string: "Another control of the same type"))
        let field = NSTextField(string: "Moved draft")
        pane.addSubview(field)
        try #require(source.makeFirstResponder(field))
        let editor = try #require(source.firstResponder as? NSTextView)
        editor.setSelectedRange(NSRange(location: 3, length: 4))
        let capture = GusttySplitFocus(window: source, isAppActive: { true })
        try #require(source.makeFirstResponder(nil))
        field.removeFromSuperview()
        pane.removeFromSuperview()
        destination.contentView?.addSubview(pane)
        let replacement = NSTextField(string: "Moved draft")
        pane.addSubview(replacement)
        try #require(destination.makeFirstResponder(pane))
        #expect(await capture.restoreMovedInput(in: pane))
        let newEditor = try #require(destination.firstResponder as? NSTextView)
        #expect(newEditor.delegate === replacement)
        #expect(newEditor.selectedRange() == NSRange(location: 3, length: 4))
    }

    @Test func utilityControlRebuildInTheSameWindowKeepsItsSelection() async throws {
        let window = window(), pane = GusttyUtilityPane(kind: .nativeExtension)
        defer { window.close() }
        window.contentView?.addSubview(pane)
        let original = NSTextField(string: "Draft")
        pane.addSubview(original)
        try #require(window.makeFirstResponder(original))
        let editor = try #require(window.firstResponder as? NSTextView)
        editor.setSelectedRange(NSRange(location: 5, length: 0))
        let capture = GusttySplitFocus(window: window, isAppActive: { true })
        try #require(window.makeFirstResponder(nil))
        original.removeFromSuperview()
        let replacement = NSTextField(string: "Draft")
        pane.addSubview(replacement)
        #expect(await capture.restore())
        let restored = try #require(window.firstResponder as? NSTextView)
        #expect(restored.delegate === replacement)
        #expect(restored.selectedRange() == NSRange(location: 5, length: 0))
    }

    @Test func selectionMadeWhileRestorationWaitsWinsAfterDetachment() async throws {
        let window = window(), original = input(in: window), selected = input(in: window)
        defer { window.close() }
        try #require(window.makeFirstResponder(original))
        let capture = GusttySplitFocus(window: window, isAppActive: { true })
        try #require(window.makeFirstResponder(nil))
        original.removeFromSuperview()
        let pending = Task { await capture.restore() }
        // Selection must be observed while the captured view is still detached.
        await Task.yield()
        try #require(window.makeFirstResponder(selected))
        try #require(window.makeFirstResponder(nil))
        selected.removeFromSuperview()
        window.contentView?.addSubview(original)
        #expect(await pending.value)
        #expect(window.firstResponder !== original)
    }

    @Test func ordinaryReattachmentRestoresTheOriginalInput() async throws {
        let window = window(), original = input(in: window)
        defer { window.close() }
        try #require(window.makeFirstResponder(original))
        let capture = GusttySplitFocus(window: window, isAppActive: { true })
        try #require(window.makeFirstResponder(nil))
        original.removeFromSuperview()
        let pending = Task { await capture.restore() }
        await Task.yield()
        window.contentView?.addSubview(original)
        #expect(await pending.value)
        #expect(window.firstResponder === original)
    }

    @Test func explicitFocusRequestCancelsAllOlderCaptures() async throws {
        let window = window(), original = input(in: window)
        defer { window.close() }
        try #require(window.makeFirstResponder(original))
        let first = GusttySplitFocus(window: window, isAppActive: { true })
        let second = GusttySplitFocus(window: window, isAppActive: { true })
        try #require(window.makeFirstResponder(nil))
        GusttySplitFocus.supersede(in: window)
        #expect(await first.restore())
        #expect(await second.restore())
        #expect(window.firstResponder !== original)
    }

    @Test func reusedFieldEditorKeepsItsNewOwner() async throws {
        let window = window(), first = input(in: window), second = input(in: window)
        defer { window.close() }
        let editor = NSTextView(frame: first.frame)
        editor.isFieldEditor = true
        window.contentView?.addSubview(editor)
        editor.delegate = first
        try #require(window.makeFirstResponder(editor))
        let capture = GusttySplitFocus(window: window, isAppActive: { true })
        // A field editor can stay first responder while its delegate changes.
        editor.delegate = second
        try #require(window.makeFirstResponder(nil))
        #expect(await capture.restore())
        #expect(window.firstResponder !== editor)
    }

    @Test func switchingAwayAndBackCancelsRestoration() async throws {
        let window = window(), original = input(in: window)
        defer { window.close() }
        try #require(window.makeFirstResponder(original))
        let capture = GusttySplitFocus(window: window, isAppActive: { true })
        try #require(window.makeFirstResponder(nil))
        window.resignKey()
        // The test window reports key again, modelling a return before polling.
        #expect(await capture.restore())
        #expect(window.firstResponder !== original)
    }

    @Test func inactiveWindowAndTaskCancellationDoNotReclaimInput() async throws {
        let window = window(), original = input(in: window)
        defer { window.close() }
        try #require(window.makeFirstResponder(original))
        var active = true
        let capture = GusttySplitFocus(window: window, isAppActive: { active })
        try #require(window.makeFirstResponder(nil))
        active = false
        #expect(await capture.restore())
        #expect(window.firstResponder !== original)
        active = true
        window.key = false
        #expect(await capture.restore())
        #expect(window.firstResponder !== original)
        window.key = true
        let pending = Task { await capture.restore() }
        pending.cancel()
        #expect(await pending.value == false)
        #expect(window.firstResponder !== original)
    }

    @Test func quickTerminalAlsoKeepsANewerSelection() async throws {
        let window = QuickWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 300),
                                 styleMask: .borderless, backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.contentView = NSView(frame: window.frame)
        let original = input(in: window), selected = input(in: window)
        try #require(window.makeFirstResponder(original))
        let capture = GusttySplitFocus(window: window, isAppActive: { true })
        try #require(window.makeFirstResponder(selected))
        #expect(await capture.restore())
        #expect(window.firstResponder === selected)
    }
}
