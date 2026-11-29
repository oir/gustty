import Combine
import Foundation
import Testing
import XCTest
@testable import Ghostty

@MainActor
struct GusttyAgentPresentationTests {
    private final class Terminal: GusttyTerminalHandle {
        let id: UUID
        let ownerID: UUID
        var windowID = UUID()
        var isAlive = true
        var focusCount = 0
        let changed = PassthroughSubject<Void, Never>()
        var title = "" { willSet { changed.send() } }
        var directory: String? { willSet { changed.send() } }
        var presentationChanges: AnyPublisher<Void, Never> { changed.eraseToAnyPublisher() }

        init(id: UUID = UUID(), tabID: UUID = UUID()) {
            self.id = id
            ownerID = tabID
        }

        var info: GusttyTerminalInfo? {
            .init(id: id, tabID: ownerID, title: title, tabTitle: "Shared tab",
                  workingDirectory: directory, isFocused: false, windowID: windowID)
        }

        func focus() async -> Bool { focusCount += 1; return true }
    }

    private func agent(_ terminal: Terminal, name: String = "Codex") -> GusttyAgentInfo {
        .init(id: UUID(), terminalID: terminal.id, tabID: terminal.ownerID,
              windowID: terminal.windowID, name: name, source: "codex", status: .working)
    }

    @Test func usefulPaneTitlesKeepTaskTextAndRemoveOnlyKnownFolderSuffix() {
        let terminal = Terminal()
        terminal.directory = "/work/gustty"
        let cases = [
            ("🔔 Fix tab restoration | gustty", "Fix tab restoration"),
            ("✳️ Résoudre le problème", "Résoudre le problème"),
            ("修复标签恢复", "修复标签恢复"),
            ("Fix @mentions", "Fix @mentions"),
            ("Fix file:// URL handling", "Fix file:// URL handling"),
            ("  Fix\n tab   restoration  ", "Fix tab restoration"),
            ("Fix tab restoration | another project", "Fix tab restoration | another project")
        ]
        for (raw, expected) in cases {
            terminal.title = raw
            let row = GusttyAgentPresentation(agent: agent(terminal), terminal: terminal.info)
            #expect(row.title == expected)
            #expect(row.project == "gustty")
        }
    }

    @Test func genericTitlesAndShellPromptsFallBackToRegisteredName() {
        let terminal = Terminal()
        for title in ["", "👻", "Codex", "OpenAI Codex (v0.169.0)", "claude --resume latest",
                      "Claude Code", "zsh", "~/work/gustty", "✳ /tmp/gustty", "C:\\work\\gustty",
                      "file:///work/gustty", "person@host:~/work", "23",
                      "[ ! ] Action Required", "[ . ] Action Required | project"] {
            terminal.title = title
            let row = GusttyAgentPresentation(agent: agent(terminal, name: "Claude Code"), terminal: terminal.info)
            #expect(row.title == "Claude Code", "Unexpected title: \(title)")
        }
        #expect(GusttyAgentPresentation(agent: agent(terminal), terminal: nil).title == "Codex")
    }

    @Test func renamedSessionsCanUseAppNamesAndContextualProgramNames() {
        let terminal = Terminal()
        terminal.directory = "/work/project"
        for (raw, expected) in [
            ("gustty", "gustty"),
            ("Ghostty", "Ghostty"),
            ("📁 gustty | project", "gustty"),
            ("Codex | project", "Codex"),
            ("fish | project", "fish"),
            ("23 | project", "23"),
            ("Action Required | project", "Action Required"),
            ("📁 Action Required | project", "Action Required"),
            ("⠋ Action Required | project", "Action Required"),
            ("🔔 Review Action Required handling", "Review Action Required handling"),
            ("[ ! ] Action Required tests", "Action Required tests")
        ] {
            terminal.title = raw
            let row = GusttyAgentPresentation(agent: agent(terminal, name: "Fallback"), terminal: terminal.info)
            #expect(row.title == expected, "Unexpected fallback for renamed session: \(raw)")
        }
    }

    @Test func folderContextIsShortAndMissingContextIsOmitted() {
        let terminal = Terminal()
        let cases: [(String?, String?)] = [(nil, nil), ("", nil), ("/work/project/", "project"),
                                         ("/work/project/src", "src"), ("/", "/"), ("/home/tester", "~")]
        for (directory, expected) in cases {
            terminal.directory = directory
            let row = GusttyAgentPresentation(agent: agent(terminal), terminal: terminal.info, homeDirectory: "/home/tester")
            #expect(row.project == expected)
            #expect(row.directory == directory)
        }
    }

    @Test func backgroundPaneMetadataUpdatesWithoutChangingAgentStatusOrFocus() async throws {
        let registry = GusttyTerminalRegistry(), first = Terminal()
        let second = Terminal(tabID: first.ownerID)
        second.windowID = first.windowID
        first.title = "Fix restoration"
        first.directory = "/work/gustty"
        second.title = "Review tests"
        second.directory = "/work/another-project"
        registry.register(first)
        registry.register(second)
        let store = GusttyAgentStore(terminals: registry)
        let a = try #require(await store.execute(.init(command: "agents.add-fixture", terminalID: first.id, name: "First")).agent)
        let b = try #require(await store.execute(.init(command: "agents.add-fixture", terminalID: second.id, name: "Second")).agent)
        _ = await store.execute(.init(command: "agents.report", agentID: a.id, status: "blocked"))
        let before = store.agents, toasts = store.toasts
        #expect(store.presentation(for: a).title == "Fix restoration")
        #expect(store.presentation(for: b).title == "Review tests")
        let changed = XCTestExpectation(description: "Background pane title and folder reach the view")
        let subscription = store.objectWillChange.sink {
            let row = store.presentation(for: a)
            if row.title == "Review restoration" && row.project == "worktree" { changed.fulfill() }
        }
        first.title = "Review restoration"
        first.directory = "/work/worktree"
        #expect(await XCTWaiter.fulfillment(of: [changed], timeout: 2) == .completed)
        subscription.cancel()
        #expect(store.presentation(for: b).title == "Review tests")
        #expect(store.presentation(for: b).project == "another-project")
        #expect(store.agents == before && store.toasts == toasts)
        #expect(first.focusCount == 0 && second.focusCount == 0)
    }

    @Test func permissionTitlesKeepIndependentNamesAndRenamesWithoutRendering() async throws {
        let registry = GusttyTerminalRegistry(), first = Terminal(), second = Terminal()
        first.title = "Review authentication | project"
        first.directory = "/work/project"
        second.title = "Fix restoration"
        for terminal in [first, second] { registry.register(terminal) }
        let store = GusttyAgentStore(terminals: registry, now: { 100 })
        let a = try #require(await store.execute(.init(command: "agents.add-fixture", terminalID: first.id, name: "Codex")).agent)
        let b = try #require(await store.execute(.init(command: "agents.add-fixture", terminalID: second.id, name: "Claude Code")).agent)
        // The title can arrive before the hook, even while the row is hidden.
        first.title = "[ ! ] Action Required"
        second.title = "[ . ] Action Required"
        _ = await store.execute(.init(command: "agents.report", agentID: a.id, status: "blocked"))
        _ = await store.execute(.init(command: "agents.report", agentID: b.id, status: "blocked"))
        let before = store.agents, toasts = store.toasts
        #expect(store.presentation(for: a).title == "Review authentication")
        #expect(store.presentation(for: b).title == "Fix restoration")
        for title in ["[ . ] Action Required", "[ ! ] Action Required | project", "⚠️ Action Required | project"] {
            first.title = title
            #expect(store.presentation(for: a).title == "Review authentication")
        }
        // A real rename while blocked must still win. No view reads or yields
        // between the rename and the next warning title should be necessary.
        first.title = "gustty | project"
        first.title = "[ . ] Action Required"
        #expect(store.presentation(for: a).title == "gustty")
        #expect(store.presentation(for: b).title == "Fix restoration")
        #expect(store.agents == before && store.toasts == toasts)
        #expect(first.focusCount == 0 && second.focusCount == 0)
        _ = await store.execute(.init(command: "agents.report", agentID: a.id, status: "working"))
        #expect(store.presentation(for: a).title == "gustty", "Hooks and terminal titles may arrive in either order")
    }

    @Test func rememberedTitleFollowsMovesButNotAnotherAgentInTheSamePane() async throws {
        let registry = GusttyTerminalRegistry(), original = Terminal()
        original.title = "Review tests"
        registry.register(original)
        let store = GusttyAgentStore(terminals: registry)
        let a = try #require(await store.execute(.init(command: "agents.add-fixture", terminalID: original.id, name: "Codex")).agent)
        let moved = Terminal(id: original.id)
        moved.title = "[ ! ] Action Required"
        registry.register(moved)
        registry.remove(original.id, ownerID: original.ownerID)
        let inspected = await store.execute(.init(command: "agents.inspect", agentID: a.id))
        #expect(inspected.agent?.tabID == moved.ownerID)
        #expect(store.presentation(for: a).title == "Review tests")
        _ = await store.execute(.init(command: "agents.remove", agentID: a.id))
        let b = try #require(await store.execute(.init(command: "agents.add-fixture", terminalID: moved.id, name: "Fresh session")).agent)
        #expect(store.presentation(for: b).title == "Fresh session")
        #expect(original.focusCount == 0 && moved.focusCount == 0)
    }

    @Test func newProviderSessionsDiscardThePreviousRememberedTitle() async throws {
        let registry = GusttyTerminalRegistry(), terminal = Terminal()
        terminal.title = "First conversation"
        registry.register(terminal)
        let store = GusttyAgentStore(terminals: registry, now: { 100 })
        let agent = try #require(await store.execute(.init(command: "agents.register-codex", terminalID: terminal.id,
                                                           name: "Codex", processID: getpid())).agent)
        let firstID = UUID().uuidString, nextID = UUID().uuidString
        func event(_ name: String, sessionID: String, at time: TimeInterval) async -> GusttyControlResponse {
            await store.execute(.init(command: "agents.codex-event", agentID: agent.id,
                codexEvent: .init(name: name, sessionID: sessionID, emittedAt: time)))
        }
        #expect(await event("SessionStart", sessionID: firstID, at: 96).ok)
        terminal.title = "[ ! ] Action Required"
        #expect(store.presentation(for: agent).title == "First conversation")
        let before = store.agents
        var clearedTitle = false
        let subscription = store.objectWillChange.sink {
            if store.presentation(for: agent).title == "Codex" { clearedTitle = true }
        }
        #expect(await event("SessionStart", sessionID: nextID, at: 97).ok)
        #expect(store.presentation(for: agent).title == "Codex")
        #expect(store.agents == before && clearedTitle, "A title-only reset must notify the sidebar")
        subscription.cancel()
        terminal.title = "Second conversation"
        terminal.title = "[ . ] Action Required"
        #expect(store.presentation(for: agent).title == "Second conversation")
        #expect(await event("SessionEnd", sessionID: nextID, at: 98).ok)
        #expect(store.presentation(for: agent).title == "Codex")
        _ = await store.execute(.init(command: "agents.remove", agentID: agent.id))
    }

    @Test func metadataSubscriptionFollowsMovedTerminalAndStopsOnRemoval() {
        let registry = GusttyTerminalRegistry(), original = Terminal()
        registry.register(original)
        var updates: [UUID] = []
        let subscription = registry.presentationChanges.sink { updates.append($0) }
        let moved = Terminal(id: original.id)
        registry.register(moved)
        registry.remove(original.id, ownerID: original.ownerID)
        original.title = "Old owner"
        #expect(updates.isEmpty)
        moved.title = "New owner"
        #expect(updates == [original.id])
        registry.removeAll(ownerID: moved.ownerID)
        moved.title = "Closed"
        #expect(updates == [original.id])
        subscription.cancel()
    }
}
