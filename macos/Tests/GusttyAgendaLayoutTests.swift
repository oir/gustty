import AppKit
import SwiftUI
import Testing
@testable import Ghostty

@MainActor
struct GusttyAgendaLayoutTests {
    @Test func agendaFitsItsAllocatedHeightInsteadOfExpandingTheWindow() {
        let pane = GusttyAgendaPane()
        let host = NSHostingView(rootView: VStack(spacing: 0) {
            Text("Agenda").padding(12)
            GusttyUtilityPaneView(pane: pane)
        }.frame(maxWidth: .infinity, maxHeight: .infinity))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 520, height: 600),
                              styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.contentView = host

        // Neither a full day of events nor its expanded notes should impose
        // their ideal height on a window or a vertically stacked pane.
        for selected in [false, true] {
            if selected, let event = pane.state.info.events.last { pane.state.select(event.id) }
            for height in [600.0, 280.0, 220.0] {
                window.setContentSize(NSSize(width: 520, height: height))
                host.layoutSubtreeIfNeeded()
                #expect(abs(host.bounds.height - height) < 1)
                #expect(pane.frame.height > 0 && pane.frame.maxY <= host.bounds.maxY)
                #expect(pane.frame.minY >= host.bounds.minY)
            }
        }
    }
}
