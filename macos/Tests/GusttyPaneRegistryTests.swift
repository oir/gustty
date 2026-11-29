import Foundation
import Testing
@testable import Ghostty

@MainActor
struct GusttyPaneRegistryTests {
    private final class Utility: GusttyUtilityHandle {
        let id: UUID
        let ownerID: UUID
        let windowID = UUID()
        var live = true
        var attached = true
        var focused = false
        var acceptsFocus = true
        var focusCount = 0
        var closeCount = 0

        init(id: UUID = UUID(), ownerID: UUID = UUID()) {
            self.id = id
            self.ownerID = ownerID
        }

        var info: GusttyPaneInfo? {
            guard live, attached else { return nil }
            return .init(id: id, tabID: ownerID, windowID: windowID, kind: .agenda,
                         title: "Agenda", isFocused: focused)
        }
        func focus() async -> Bool {
            focusCount += 1
            focused = acceptsFocus
            return focused
        }
        func close() -> Bool { closeCount += 1; live = false; return true }
    }

    private final class Terminal: GusttyTerminalHandle {
        let id = UUID()
        let ownerID = UUID()
        var focused = false
        var focusCount = 0
        var isAlive: Bool { true }
        var info: GusttyTerminalInfo? {
            .init(id: id, tabID: ownerID, title: "Shell", tabTitle: "Shell", workingDirectory: nil, isFocused: focused)
        }
        func focus() async -> Bool { focusCount += 1; focused = true; return true }
    }

    @Test func queriesShareTerminalIDsWithoutRegisteringUtilityAsTerminal() async throws {
        let terminals = GusttyTerminalRegistry()
        let panes = GusttyPaneRegistry(terminals: terminals)
        let terminal = Terminal(), utility = Utility()
        terminals.register(terminal)
        panes.register(utility)
        let before = await terminals.execute(.init(command: "list"))
        let listed = await panes.execute(.init(command: "panes.list"))
        #expect(Set(try #require(listed.panes).map(\.id)) == [terminal.id, utility.id])
        for (id, kind) in [(terminal.id, GusttyPaneInfo.Kind.terminal), (utility.id, .agenda)] {
            let info = await panes.execute(.init(command: "panes.inspect", paneID: id))
            #expect(info.pane?.kind == kind)
            #expect(info.pane?.isFocused == false)
        }
        let after = await terminals.execute(.init(command: "list"))
        #expect(before.terminals == after.terminals)
        #expect(after.terminals?.count == 1)
        #expect(terminal.focusCount == 0 && utility.focusCount == 0)
    }

    @Test func focusTargetsOneContentKindAndNeverFallsBack() async {
        let terminals = GusttyTerminalRegistry()
        let panes = GusttyPaneRegistry(terminals: terminals)
        let terminal = Terminal(), utility = Utility()
        terminals.register(terminal)
        panes.register(utility)
        let selected = await panes.execute(.init(command: "panes.focus", paneID: utility.id))
        #expect(selected.pane?.isFocused == true && selected.pane?.id == utility.id)
        #expect(terminal.focusCount == 0)
        utility.acceptsFocus = false
        let failed = await panes.execute(.init(command: "panes.focus", paneID: utility.id))
        #expect(failed.error?.code == "focus_failed")
        #expect(terminal.focusCount == 0)
        let selectedTerminal = await panes.execute(.init(command: "panes.focus", paneID: terminal.id))
        #expect(selectedTerminal.pane?.id == terminal.id && selectedTerminal.pane?.isFocused == true)
        #expect(terminal.focusCount == 1 && utility.focusCount == 2)
    }

    @Test func closingUtilityPreservesTerminalsAndRejectsLateRequests() async {
        let terminals = GusttyTerminalRegistry()
        let panes = GusttyPaneRegistry(terminals: terminals)
        let terminal = Terminal(), utility = Utility()
        terminals.register(terminal)
        panes.register(utility)
        let terminalClose = await panes.execute(.init(command: "panes.close", paneID: terminal.id))
        #expect(terminalClose.error?.code == "unsupported_operation")
        let close = await panes.execute(.init(command: "panes.close", paneID: utility.id))
        #expect(close.ok && utility.closeCount == 1)
        for command in ["panes.focus", "panes.inspect", "panes.close"] {
            let late = await panes.execute(.init(command: command, paneID: utility.id))
            #expect(late.error?.code == "pane_not_found")
        }
        #expect(terminals.isAlive(terminal.id))
        #expect(utility.closeCount == 1 && terminal.focusCount == 0)
    }

    @Test func ownerCleanupAndTemporaryDetachmentPreserveOtherPanes() async {
        let panes = GusttyPaneRegistry(terminals: GusttyTerminalRegistry())
        let first = Utility(), second = Utility()
        panes.register(first)
        panes.register(second)
        first.attached = false
        let detached = await panes.execute(.init(command: "panes.inspect", paneID: first.id))
        #expect(detached.error?.code == "pane_not_found")
        first.attached = true
        let returned = await panes.execute(.init(command: "panes.inspect", paneID: first.id))
        #expect(returned.pane?.id == first.id)
        panes.removeAll(ownerID: first.ownerID)
        let remaining = await panes.execute(.init(command: "panes.list"))
        #expect(remaining.panes?.map(\.id) == [second.id])
    }

    @Test func membershipCleanupRetainsExistingHandlesAndRespectsNewOwners() {
        let panes = GusttyPaneRegistry(terminals: GusttyTerminalRegistry())
        let kept = Utility(), other = Utility()
        let removed = Utility(ownerID: kept.ownerID)
        for utility in [kept, removed, other] { panes.register(utility) }
        for _ in 0..<100 {
            panes.removeAll(ownerID: kept.ownerID, except: [kept.id, removed.id])
            #expect(panes.utilities[kept.id] === kept && panes.utilities[removed.id] === removed)
        }
        panes.removeAll(ownerID: kept.ownerID, except: [kept.id])
        #expect(panes.utilities[removed.id] == nil && panes.utilities[kept.id] === kept)
        #expect(panes.utilities[other.id] === other)

        let moved = Utility(id: kept.id)
        panes.register(moved)
        panes.removeAll(ownerID: kept.ownerID)
        #expect(panes.utilities[kept.id] === moved, "The previous owner cannot discard a transferred pane")
        panes.removeAll(ownerID: moved.ownerID)
        #expect(panes.utilities[kept.id] == nil)
    }

    @Test func malformedCommandsHaveNoSideEffectsAndOldEndpointsRejectPaneArguments() async {
        let terminals = GusttyTerminalRegistry()
        let panes = GusttyPaneRegistry(terminals: terminals)
        let utility = Utility()
        panes.register(utility)
        for request in [GusttyControlRequest(version: 2, command: "panes.close", paneID: utility.id),
                        .init(command: "panes.list", paneID: utility.id), .init(command: "panes.focus"),
                        .init(command: "panes.close", terminalID: UUID(), paneID: utility.id),
                        .init(command: "panes.close", windowID: UUID(), paneID: utility.id),
                        .init(command: "panes.close", name: "extra", paneID: utility.id),
                        .init(command: "panes.close", processID: 12, paneID: utility.id),
                        .init(command: "panes.unknown", paneID: utility.id),
                        .init(command: "panes.close", paneID: UUID())] {
            let response = await panes.execute(request)
            #expect(!response.ok)
        }
        let terminalRequest = await terminals.execute(.init(command: "list", paneID: utility.id))
        #expect(terminalRequest.error?.code == "invalid_request")
        let agents = GusttyAgentStore(terminals: terminals)
        let agentRequest = await agents.execute(.init(command: "agents.list", paneID: utility.id))
        #expect(agentRequest.error?.code == "invalid_request")
        #expect(utility.focusCount == 0 && utility.closeCount == 0)
    }

    @Test func commandLineRequiresExplicitPaneOrWindowIdentity() throws {
        let id = UUID()
        for command in ["inspect", "focus", "close"] {
            let invocation = try GusttyCLI.parse(["panes", command, id.uuidString], environment: [:])
            #expect(invocation.request.command == "panes.\(command)")
            #expect(invocation.request.paneID == id && invocation.request.terminalID == nil)
        }
        let create = try GusttyCLI.parse(["panes", "add-agenda", id.uuidString], environment: [:])
        #expect(create.request.windowID == id && create.request.paneID == nil)
        for args in [["panes", "focus"], ["panes", "list", "extra"], ["panes", "close", "bad"],
                     ["panes", "add-agenda"], ["panes", "add-agenda", "bad"], ["panes", "split", id.uuidString]] {
            #expect(throws: (any Error).self) { try GusttyCLI.parse(args, environment: [:]) }
        }
    }

    @Test func protocolKeepsPaneKindsAndAcceptsEarlierRequests() throws {
        let pane = Utility().info!
        let response = GusttyControlResponse(ok: true, panes: [pane], pane: pane)
        let decoded = try JSONDecoder().decode(GusttyControlResponse.self, from: response.encoded())
        #expect(decoded.panes == [pane] && decoded.pane == pane)
        let previous = try JSONDecoder().decode(GusttyControlRequest.self, from: Data(#"{"version":1,"command":"list"}"#.utf8))
        #expect(previous.paneID == nil)
    }

    @Test func layoutCommandsRequireExplicitIdentityAndSplitDirection() throws {
        let id = UUID()
        for command in ["split-agenda", "split-terminal"] {
            for direction in ["left", "right", "up", "down"] {
                let parsed = try GusttyCLI.parse(["panes", command, id.uuidString, direction], environment: [:]).request
                #expect(parsed.paneID == id && parsed.direction == direction)
                #expect(gusttyValidationFailure(parsed) == nil)
            }
        }
        for command in ["zoom", "equalize"] {
            let parsed = try GusttyCLI.parse(["panes", command, id.uuidString], environment: [:]).request
            #expect(parsed.paneID == id && parsed.direction == nil)
            #expect(gusttyValidationFailure(parsed) == nil)
        }
        for args in [["panes", "split-agenda", id.uuidString], ["panes", "split-terminal", id.uuidString, "sideways"],
                     ["panes", "zoom"], ["panes", "equalize", id.uuidString, "extra"]] {
            #expect(throws: (any Error).self) { try GusttyCLI.parse(args, environment: [:]) }
        }
    }

    @Test func malformedLayoutRequestsAndForeignDirectionAreRejected() async {
        let id = UUID()
        for request in [GusttyControlRequest(version: 2, command: "panes.zoom", paneID: id),
                        .init(command: "panes.zoom"), .init(command: "panes.split-agenda", paneID: id),
                        .init(command: "panes.split-agenda", paneID: id, direction: "sideways"),
                        .init(command: "panes.zoom", paneID: id, direction: "right"),
                        .init(command: "panes.equalize", windowID: UUID(), paneID: id),
                        .init(command: "panes.split-agenda", terminalID: UUID(), paneID: id, direction: "right")] {
            #expect(gusttyValidationFailure(request)?.ok == false)
        }
        let terminals = GusttyTerminalRegistry()
        let panes = GusttyPaneRegistry(terminals: terminals)
        let utility = Utility()
        panes.register(utility)
        let invalidFocus = await panes.execute(.init(command: "panes.focus", paneID: utility.id, direction: "right"))
        let invalidList = await terminals.execute(.init(command: "list", direction: "right"))
        let agents = GusttyAgentStore(terminals: terminals)
        let invalidAgents = await agents.execute(.init(command: "agents.list", direction: "right"))
        #expect(invalidFocus.error?.code == "invalid_request" && utility.focusCount == 0)
        #expect(invalidList.error?.code == "invalid_request" && invalidAgents.error?.code == "invalid_request")
    }

    @Test func terminalSplitCanExplicitlyPreserveFocusWithoutChangingTheDefault() throws {
        let id = UUID()
        for direction in ["left", "right", "up", "down"] {
            let args = ["panes", "split-terminal", id.uuidString, direction]
            let normal = try GusttyCLI.parse(args, environment: [:]).request
            let background = try GusttyCLI.parse(args + ["--no-focus"], environment: [:]).request
            #expect(normal.command == "panes.split-terminal")
            #expect(background.command == "panes.split-terminal-no-focus")
            #expect(background.paneID == id && background.direction == direction)
            #expect(gusttyValidationFailure(background) == nil)
            let wire = try JSONEncoder().encode(background)
            #expect(try JSONDecoder().decode(GusttyControlRequest.self, from: wire).command == "panes.split-terminal-no-focus")
        }
        for args in [["panes", "split-terminal", id.uuidString, "right", "--no-focus", "extra"],
                     ["panes", "split-terminal", id.uuidString, "sideways", "--no-focus"],
                     ["panes", "split-terminal", id.uuidString, "--no-focus"],
                     ["panes", "split-terminal", id.uuidString, "right", "--focus"],
                     ["panes", "split-agenda", id.uuidString, "right", "--no-focus"]] {
            #expect(throws: (any Error).self) { try GusttyCLI.parse(args, environment: [:]) }
        }
        for request in [GusttyControlRequest(command: "panes.split-terminal-no-focus", direction: "right"),
                        .init(command: "panes.split-terminal-no-focus", paneID: id),
                        .init(command: "panes.split-terminal-no-focus", paneID: id, direction: "sideways"),
                        .init(command: "panes.split-terminal-no-focus", tabID: id, paneID: id, direction: "right")] {
            #expect(gusttyValidationFailure(request)?.error?.code == "invalid_request")
        }
        let old = try JSONDecoder().decode(GusttyControlRequest.self,
                                           from: Data(#"{"version":1,"command":"list"}"#.utf8))
        #expect(old.command == "list" && old.paneID == nil)
    }
}
