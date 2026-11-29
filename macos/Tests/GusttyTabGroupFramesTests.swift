import AppKit
import Testing
@testable import Ghostty

/// Uses plain windows that are never shown: only the frames of a native tab
/// group matter here.
@MainActor
struct GusttyTabGroupFramesTests {
    private let visibleFrame = NSRect(x: 40, y: 60, width: 720, height: 520)
    private let hiddenFrame = NSRect(x: 80, y: 80, width: 600, height: 400)

    /// The first window is the visible tab. AppKit gives every tab the group's
    /// frame when it joins, so differing frames are set afterwards.
    private func group(tabs count: Int) throws -> (NSWindowTabGroup, [NSWindow]) {
        let windows = (0..<count).map { _ in
            let window = NSWindow(contentRect: visibleFrame, styleMask: [.titled, .resizable], backing: .buffered,
                                  defer: false)
            window.isReleasedWhenClosed = false
            return window
        }
        for tab in windows.dropFirst() { windows[0].addTabbedWindow(tab, ordered: .above) }
        let group = try #require(windows[0].tabGroup)
        group.selectedWindow = windows[0]
        #expect(group.windows.count == count)
        windows[0].setFrame(visibleFrame, display: false)
        for tab in windows.dropFirst() { tab.setFrame(hiddenFrame, display: false) }
        return (group, windows)
    }

    @Test func hiddenTabsTakeTheVisibleTabsFrame() throws {
        let (group, tabs) = try group(tabs: 3)
        defer { tabs.forEach { $0.close() } }
        #expect(tabs.map(\.frame) == [visibleFrame, hiddenFrame, hiddenFrame])

        GusttyTabGroupFrames.synchronize(group)

        #expect(tabs.map(\.frame) == [visibleFrame, visibleFrame, visibleFrame])
    }

    @Test func scheduledSynchronizationWaitsUntilTheFrameSettles() async throws {
        let (group, tabs) = try group(tabs: 2)
        defer { tabs.forEach { $0.close() } }
        var frame = visibleFrame
        for width in [760.0, 800.0, 840.0] {
            frame.size.width = width
            tabs[0].setFrame(frame, display: false)
            GusttyTabGroupFrames.shared.scheduleSynchronization(of: group)
        }
        #expect(tabs[1].frame == hiddenFrame)

        // Suspend instead of running the loop here: other suites share the main actor.
        for _ in 0..<100 where tabs[1].frame != frame { try await Task.sleep(for: .milliseconds(20)) }

        #expect(tabs.map(\.frame) == [frame, frame])
    }
}
