import AppKit

/// Keeps the hidden tabs of a native tab group at the visible tab's frame.
///
/// AppKit gives a hidden tab its group's frame only when the tab is next shown.
/// A tab hidden while its window is resized therefore keeps the old size. On
/// macOS 27.2.1 AppKit also ends a tab drag when the tab bar moves to a sibling
/// tab whose window has a different size, so the dragged tab becomes a separate
/// window as soon as it leaves the tab bar.
@MainActor
final class GusttyTabGroupFrames: NSObject {
    static let shared = GusttyTabGroupFrames()

    /// A resize reports many sizes while it animates. Hidden tabs follow once
    /// the frame has been still for this long.
    static let settleDelay: TimeInterval = 0.1

    private let pending = NSHashTable<NSWindowTabGroup>.weakObjects()

    /// Call when the frame of any tab in the group changes.
    func scheduleSynchronization(of group: NSWindowTabGroup?) {
        guard let group, group.windows.count > 1 else { return }
        pending.add(group)
        NSObject.cancelPreviousPerformRequests(withTarget: self, selector: #selector(synchronizePending), object: nil)
        // Only the default mode, so a resize by hand is applied when it ends.
        perform(#selector(synchronizePending), with: nil, afterDelay: Self.settleDelay, inModes: [.default])
    }

    @objc private func synchronizePending() {
        let groups = pending.allObjects
        pending.removeAllObjects()
        groups.forEach(Self.synchronize)
    }

    /// Gives every hidden tab the visible tab's frame. Fullscreen keeps AppKit's
    /// own arrangement.
    static func synchronize(_ group: NSWindowTabGroup) {
        guard let visible = group.selectedWindow, !isFullscreen(visible) else { return }
        let frame = visible.frame
        for tab in group.windows where tab !== visible && tab.frame.size != frame.size && !isFullscreen(tab) {
            tab.setFrame(frame, display: false)
        }
    }

    private static func isFullscreen(_ window: NSWindow) -> Bool {
        window.styleMask.contains(.fullScreen)
            || (window.windowController as? BaseTerminalController)?.fullscreenStyle?.isFullscreen == true
    }
}
