import Foundation
import Testing
@testable import Ghostty

@MainActor
struct GusttyPaneRegistryTests {
    private final class Utility: GusttyUtilityHandle {
        let id: UUID
        let terminals: GusttyTerminalRegistry
        var attached = true
        var focused = false
        var acceptsFocus = true
        var focusCount = 0

        init(terminal: Terminal, terminals: GusttyTerminalRegistry) {
            id = terminal.id
            self.terminals = terminals
        }

        var info: GusttyPaneInfo? {
            guard attached, let terminal = terminals.info(for: id) else { return nil }
            return .init(id: id, tabID: terminal.tabID, windowID: terminal.windowID, kind: .nativeExtension,
                         title: "Extension", isFocused: focused)
        }
        func focus() async -> Bool {
            focusCount += 1
            focused = acceptsFocus
            return focused
        }
    }

    private final class Terminal: GusttyTerminalHandle {
        let id = UUID()
        let ownerID = UUID()
        let windowID = UUID()
        var focused = false
        var focusCount = 0
        var isAlive: Bool { true }
        var info: GusttyTerminalInfo? {
            .init(id: id, tabID: ownerID, title: "Shell", tabTitle: "Shell", workingDirectory: nil,
                  isFocused: focused, windowID: windowID)
        }
        func focus() async -> Bool { focusCount += 1; focused = true; return true }
    }

    @Test func queriesOverlayExtensionOnItsTerminalIdentity() async throws {
        let terminals = GusttyTerminalRegistry()
        let panes = GusttyPaneRegistry(terminals: terminals)
        let covered = Terminal(), plain = Terminal()
        for terminal in [covered, plain] { terminals.register(terminal) }
        let utility = Utility(terminal: covered, terminals: terminals)
        panes.registerForeground(utility)
        let before = await terminals.execute(.list)
        let listed = try #require(await panes.execute(.list).panes)
        #expect(listed.count == 2 && Set(listed.map(\.id)) == [covered.id, plain.id])
        for (terminal, kind) in [(covered, GusttyPaneInfo.Kind.nativeExtension), (plain, .terminal)] {
            let info = try #require(await panes.execute(.inspect(terminal.id)).pane)
            #expect(info.kind == kind && info.id == terminal.id)
            #expect(info.tabID == terminal.ownerID && info.windowID == terminal.windowID)
            #expect(!info.isFocused)
            #expect(listed.first { $0.id == terminal.id } == info)
        }
        let after = await terminals.execute(.list)
        #expect(before.terminals == after.terminals && after.terminals?.count == 2)
        #expect(covered.focusCount == 0 && plain.focusCount == 0 && utility.focusCount == 0)
    }

    @Test func focusPrefersExtensionAndDoesNotFallBackOnFailure() async {
        let terminals = GusttyTerminalRegistry()
        let panes = GusttyPaneRegistry(terminals: terminals)
        let terminal = Terminal()
        terminals.register(terminal)
        let utility = Utility(terminal: terminal, terminals: terminals)
        panes.registerForeground(utility)
        let selected = await panes.execute(.focus(terminal.id))
        #expect(selected.pane?.isFocused == true && selected.pane?.kind == .nativeExtension)
        #expect(terminal.focusCount == 0)
        utility.acceptsFocus = false
        let failed = await panes.execute(.focus(terminal.id))
        #expect(failed.error?.code == "focus_failed")
        #expect(terminal.focusCount == 0)
        panes.removeForeground(utility)
        let selectedTerminal = await panes.execute(.focus(terminal.id))
        #expect(selectedTerminal.pane?.kind == .terminal && selectedTerminal.pane?.isFocused == true)
        #expect(terminal.focusCount == 1 && utility.focusCount == 2)
    }

    @Test func removingExtensionRevealsItsShellAndPreservesOtherPanes() async throws {
        let terminals = GusttyTerminalRegistry()
        let panes = GusttyPaneRegistry(terminals: terminals)
        let first = Terminal(), second = Terminal()
        for terminal in [first, second] { terminals.register(terminal) }
        let removed = Utility(terminal: first, terminals: terminals)
        let kept = Utility(terminal: second, terminals: terminals)
        for utility in [removed, kept] { panes.registerForeground(utility) }
        panes.removeForeground(removed)
        let listed = try #require(await panes.execute(.list).panes)
        #expect(listed.count == 2)
        #expect(listed.first { $0.id == first.id }?.kind == .terminal)
        #expect(listed.first { $0.id == second.id }?.kind == .nativeExtension)
        #expect(terminals.isAlive(first.id) && terminals.isAlive(second.id))
        #expect(first.focusCount == 0 && second.focusCount == 0)
    }

    @Test func temporaryDetachmentFallsBackAndRemovedTerminalsDisappear() async throws {
        let terminals = GusttyTerminalRegistry()
        let panes = GusttyPaneRegistry(terminals: terminals)
        let terminal = Terminal()
        terminals.register(terminal)
        let utility = Utility(terminal: terminal, terminals: terminals)
        panes.registerForeground(utility)
        utility.attached = false
        #expect(await panes.execute(.inspect(terminal.id)).pane?.kind == .terminal)
        let detached = try #require(await panes.execute(.list).panes)
        #expect(detached.count == 1 && detached.first?.kind == .terminal)
        utility.attached = true
        #expect(await panes.execute(.inspect(terminal.id)).pane?.kind == .nativeExtension)
        terminals.remove(terminal.id, ownerID: terminal.ownerID)
        #expect(await panes.execute(.list).panes == [])
        for command in [GusttyControlCommand.Pane.inspect(terminal.id), .focus(terminal.id)] {
            #expect(await panes.execute(command).error?.code == "pane_not_found")
        }
    }

    @Test func staleRemovalKeepsReplacementExtension() async {
        let terminals = GusttyTerminalRegistry()
        let panes = GusttyPaneRegistry(terminals: terminals)
        let terminal = Terminal()
        terminals.register(terminal)
        let previous = Utility(terminal: terminal, terminals: terminals)
        let replacement = Utility(terminal: terminal, terminals: terminals)
        panes.registerForeground(previous)
        panes.registerForeground(replacement)
        panes.removeForeground(previous)
        let focused = await panes.execute(.focus(terminal.id))
        #expect(focused.pane?.kind == .nativeExtension)
        #expect(previous.focusCount == 0 && replacement.focusCount == 1 && terminal.focusCount == 0)
        panes.removeForeground(replacement)
        #expect(panes.foregroundInfo(for: terminal.id) == nil)
        #expect(await panes.execute(.inspect(terminal.id)).pane?.kind == .terminal)
    }

    @Test func malformedCommandsHaveNoSideEffectsAndOldEndpointsRejectPaneArguments() async {
        let terminals = GusttyTerminalRegistry()
        let panes = GusttyPaneRegistry(terminals: terminals)
        let terminal = Terminal()
        terminals.register(terminal)
        let utility = Utility(terminal: terminal, terminals: terminals)
        panes.registerForeground(utility)
        let unsupported = await panes.execute(.init(version: 2, command: "panes.focus", paneID: utility.id))
        #expect(unsupported.error?.code == "unsupported_version")
        for request in [GusttyControlRequest(command: "panes.list", paneID: utility.id),
                        .init(command: "panes.focus"),
                        .init(command: "panes.focus", terminalID: UUID(), paneID: utility.id),
                        .init(command: "panes.focus", windowID: UUID(), paneID: utility.id),
                        .init(command: "panes.focus", name: "extra", paneID: utility.id),
                        .init(command: "panes.focus", processID: 12, paneID: utility.id)] {
            let response = await panes.execute(request)
            #expect(response.error?.code == "invalid_request")
        }
        let unknown = await panes.execute(.init(command: "panes.unknown", paneID: utility.id))
        #expect(unknown.error?.code == "unknown_command")
        let missing = await panes.execute(.init(command: "panes.focus", paneID: UUID()))
        #expect(missing.error?.code == "pane_not_found")
        let terminalRequest = await terminals.execute(.init(command: "list", paneID: utility.id))
        #expect(terminalRequest.error?.code == "invalid_request")
        let agents = GusttyAgentStore(terminals: terminals)
        let agentRequest = await agents.execute(.init(command: "agents.list", paneID: utility.id))
        #expect(agentRequest.error?.code == "invalid_request")
        #expect(utility.focusCount == 0 && terminal.focusCount == 0)
    }

    @Test func commandLineRequiresExplicitPaneOrWindowIdentity() throws {
        let id = UUID()
        for command in ["inspect", "focus", "close"] {
            let invocation = try GusttyCLI.parse(["panes", command, id.uuidString], environment: [:])
            #expect(invocation.request.command == "panes.\(command)")
            #expect(invocation.request.paneID == id && invocation.request.terminalID == nil)
        }
        for args in [["panes", "focus"], ["panes", "list", "extra"], ["panes", "close", "bad"],
                     ["panes", "split-terminal"], ["panes", "split-terminal", "bad", "right"], ["panes", "split-terminal", id.uuidString]] {
            #expect(throws: (any Error).self) { try GusttyCLI.parse(args, environment: [:]) }
        }
    }

    @Test func protocolKeepsPaneKindsAndAcceptsEarlierRequests() throws {
        let pane = GusttyPaneInfo(id: UUID(), tabID: UUID(), windowID: nil, kind: .nativeExtension, title: "Extension", isFocused: false)
        let response = GusttyControlResponse(ok: true, panes: [pane], pane: pane)
        let decoded = try JSONDecoder().decode(GusttyControlResponse.self, from: response.encoded())
        #expect(decoded.panes == [pane] && decoded.pane == pane)
        let previous = try JSONDecoder().decode(GusttyControlRequest.self, from: Data(#"{"version":1,"command":"list"}"#.utf8))
        #expect(previous.paneID == nil)
    }

    @Test func layoutCommandsRequireExplicitIdentityAndSplitDirection() throws {
        let id = UUID()
        for command in ["split-terminal"] {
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
        for args in [["panes", "split-terminal", id.uuidString], ["panes", "split-terminal", id.uuidString, "sideways"],
                     ["panes", "zoom"], ["panes", "equalize", id.uuidString, "extra"]] {
            #expect(throws: (any Error).self) { try GusttyCLI.parse(args, environment: [:]) }
        }
    }

    @Test func malformedLayoutRequestsAndForeignDirectionAreRejected() async {
        let id = UUID()
        for request in [GusttyControlRequest(version: 2, command: "panes.zoom", paneID: id),
                        .init(command: "panes.zoom"), .init(command: "panes.split-terminal", paneID: id),
                        .init(command: "panes.split-terminal", paneID: id, direction: "sideways"),
                        .init(command: "panes.zoom", paneID: id, direction: "right"),
                        .init(command: "panes.equalize", windowID: UUID(), paneID: id),
                        .init(command: "panes.split-terminal", terminalID: UUID(), paneID: id, direction: "right")] {
            #expect(gusttyValidationFailure(request)?.ok == false)
        }
        let terminals = GusttyTerminalRegistry()
        let panes = GusttyPaneRegistry(terminals: terminals)
        let terminal = Terminal()
        terminals.register(terminal)
        let utility = Utility(terminal: terminal, terminals: terminals)
        panes.registerForeground(utility)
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
                     ["panes", "split-terminal", id.uuidString, "--no-focus", "right"]] {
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
