import AppKit
import SwiftUI
import Testing
@testable import Ghostty

@MainActor
struct GusttyTasksLayoutTests {
    @Test func longTaskListFitsAShortPaneAndKeepsSharedDataAfterRecreation() throws {
        let store = GusttyTasksStore()
        for index in 0..<20 { try store.add("Task \(index): review the current changes and write down the next step") }
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 420, height: 600),
                              styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        var ids: [UUID] = []
        for _ in 0..<2 {
            let pane = GusttyTasksPane(store: store)
            ids.append(pane.id)
            let host = NSHostingView(rootView: GusttyUtilityPaneView(pane: pane))
            window.contentView = host
            for height in [600.0, 280.0, 220.0] {
                window.setContentSize(NSSize(width: 420, height: height))
                host.layoutSubtreeIfNeeded()
                #expect(abs(host.bounds.height - height) < 1)
                #expect(pane.frame.height > 0 && pane.frame.maxY <= host.bounds.maxY)
                #expect(pane.frame.minY >= host.bounds.minY)
            }
            window.contentView = nil
            #expect(store.tasks.count == 20)
        }
        #expect(ids[0] != ids[1])
    }
}
