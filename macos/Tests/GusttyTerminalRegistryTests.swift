import Foundation
import Testing
@testable import Ghostty

@MainActor
struct GusttyTerminalRegistryTests {
    private final class Terminal: GusttyTerminalHandle {
        let id: UUID
        let ownerID: UUID
        var live = true
        var attached = true
        var focused = false
        var focusCount = 0
        var canReveal = true
        func revealTerminal() -> Bool { canReveal }
        var isAlive: Bool { live }

        init(id: UUID = UUID(), ownerID: UUID = UUID()) {
            self.id = id
            self.ownerID = ownerID
        }

        var info: GusttyTerminalInfo? {
            guard live, attached else { return nil }
            return .init(id: id, tabID: ownerID, title: "fixture", tabTitle: "tab",
                         workingDirectory: "/tmp", isFocused: focused)
        }

        func focus() async -> Bool {
            focusCount += 1
            focused = live
            return focused
        }
    }

    @Test func queriesKeepIDsAndDoNotFocus() async {
        let registry = GusttyTerminalRegistry()
        let terminals = [Terminal(), Terminal()]
        terminals.forEach { registry.register($0) }
        let first = await registry.execute(.init(command: "list"))
        let second = await registry.execute(.init(command: "list"))
        #expect(first.terminals == second.terminals)
        #expect(Set(first.terminals!.map(\.id)) == Set(terminals.map(\.id)))
        let inspected = await registry.execute(.init(command: "inspect", terminalID: terminals[0].id))
        #expect(inspected.terminal == terminals[0].info)
        #expect(terminals.allSatisfy { $0.focusCount == 0 })
    }

    @Test func focusIsExplicitAndUnknownIDsDoNothing() async {
        let registry = GusttyTerminalRegistry()
        let first = Terminal(), second = Terminal()
        registry.register(first)
        registry.register(second)
        let missing = await registry.execute(.init(command: "focus", terminalID: UUID()))
        #expect(missing.error?.code == "terminal_not_found")
        #expect(first.focusCount == 0 && second.focusCount == 0)
        let response = await registry.execute(.init(command: "focus", terminalID: second.id))
        #expect(response.ok && response.terminal?.isFocused == true)
        #expect(first.focusCount == 0 && second.focusCount == 1)
    }

    @Test func terminalFocusCannotDiscardUnsavedExtensionChanges() async {
        let registry = GusttyTerminalRegistry(), terminal = Terminal()
        registry.register(terminal)
        terminal.canReveal = false
        let response = await registry.execute(.init(command: "focus", terminalID: terminal.id))
        #expect(response.error?.code == "unsaved_extension_changes")
        #expect(terminal.focusCount == 0)
        terminal.canReveal = true
        #expect(await registry.execute(.init(command: "focus", terminalID: terminal.id)).ok)
        #expect(terminal.focusCount == 1)
    }

    @Test func removedOrDeadTerminalsCannotBeFocused() async {
        let registry = GusttyTerminalRegistry()
        let closed = Terminal(), dead = Terminal()
        registry.register(closed)
        registry.register(dead)
        registry.remove(closed.id, ownerID: closed.ownerID)
        dead.live = false
        for terminal in [closed, dead] {
            let response = await registry.execute(.init(command: "focus", terminalID: terminal.id))
            #expect(response.error?.code == "terminal_not_found")
            #expect(terminal.focusCount == 0)
        }
    }

    @Test func movingSurfacePreservesIDAndOldOwnerCannotRemoveIt() async {
        let registry = GusttyTerminalRegistry()
        let old = Terminal()
        let moved = Terminal(id: old.id)
        registry.register(old)
        registry.register(moved)
        registry.remove(old.id, ownerID: old.ownerID)
        registry.removeAll(ownerID: old.ownerID)
        let response = await registry.execute(.init(command: "inspect", terminalID: old.id))
        #expect(response.terminal?.id == old.id)
        #expect(response.terminal?.tabID == moved.ownerID)
    }

    @Test func invalidRequestsHaveNoSideEffects() async {
        let registry = GusttyTerminalRegistry()
        let terminal = Terminal()
        registry.register(terminal)
        for request in [GusttyControlRequest(version: 2, command: "focus", terminalID: terminal.id),
                        .init(command: "focus"), .init(command: "close", terminalID: terminal.id),
                        .init(command: "list", terminalID: terminal.id)] {
            let response = await registry.execute(request)
            #expect(!response.ok)
        }
        #expect(terminal.focusCount == 0)
    }

    @Test func temporarilyDetachedTerminalIsNotForgotten() async {
        let registry = GusttyTerminalRegistry()
        let terminal = Terminal()
        registry.register(terminal)
        terminal.attached = false
        let detached = await registry.execute(.init(command: "list"))
        #expect(detached.terminals?.isEmpty == true)
        terminal.attached = true
        let attached = await registry.execute(.init(command: "list"))
        #expect(attached.terminals?.map(\.id) == [terminal.id])
    }
}
