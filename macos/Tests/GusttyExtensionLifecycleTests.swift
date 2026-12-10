import AppKit
import Testing
@testable import Ghostty

@MainActor
struct GusttyExtensionLifecycleTests {
    @Test func notificationContextTargetsItsOwnViewAndStopsAtClose() async throws {
        let fixture = try Fixture()
        let pane = try fixture.open(0)
        _ = try fixture.open(1, restored: true)
        let first = fixture.instance.contexts[0], second = fixture.instance.contexts[1]
        #expect(first.isFocused == false, "An unmounted test view has no keyboard focus")
        #expect(first.notify?(title: "First", message: "Saved") == true)
        #expect(second.notify?(title: "Second", message: "Restored") == true)
        let notice = try #require(fixture.notifications.notices.first)
        #expect(await fixture.notifications.focus(notice.id))
        #expect(fixture.hosts[0].focusCount == 1 && fixture.hosts[1].focusCount == 0)
        #expect(!pane.isClosed && fixture.hosts[0].gusttyForegroundUtility?.pane === pane)
        #expect(fixture.notifications.notices.map(\.title) == ["Second"])
        #expect(first.notify?(title: "Closing", message: "") == true)
        let session = try #require(fixture.hosts[0].gusttyForegroundUtility)
        fixture.store.dismiss(terminal: session.terminalID, token: session.id, restoreFocus: false)
        #expect(fixture.notifications.notices.map(\.title) == ["Second"])
        _ = try fixture.open(0)
        #expect(fixture.instance.contexts[2].notify?(title: "Replacement", message: "") == true)
        first.dismissNotification?()
        #expect(first.notify?(title: "Stale", message: "") == false && first.isFocused == false)
        #expect(fixture.notifications.notices.map(\.title) == ["Second", "Replacement"])
        fixture.store.prepareForTermination()
        #expect(fixture.notifications.notices.isEmpty)
    }

    @Test func clientExitKeepsUnsavedExtensionUntilTheUserConfirmsDismissal() async throws {
        let fixture = try Fixture()
        let pane = try fixture.open(0), terminal = fixture.terminals[0]
        let session = try #require(fixture.hosts[0].gusttyForegroundUtility)
        let draft = #"{"draft":"Keep this after a lost status poll"}"#
        #expect(fixture.store.execute(.invoke(pane: terminal.id, json: draft)).ok)
        fixture.instance.dirtyViews.insert(ObjectIdentifier(fixture.instance.views[0]))
        fixture.store.clientDidExit(terminal: terminal.id, token: session.id)
        #expect(fixture.hosts[0].gusttyForegroundUtility === session && fixture.store.hasUnsavedChanges)
        #expect(!pane.isClosed && fixture.instance.closedViews.isEmpty && fixture.hosts[0].confirmations == 0)
        #expect(pane.restorationState?.state == Data(draft.utf8))
        #expect(fixture.store.execute(.status(terminal: terminal.id, token: session.id)).utilitySession?.isActive == true)
        session.backToTerminal?()
        try await fixture.waitForPrompt()
        fixture.hosts[0].answer(false)
        try await Task.sleep(for: .milliseconds(20))
        #expect(fixture.hosts[0].gusttyForegroundUtility === session && !pane.isClosed)
        session.backToTerminal?()
        try await fixture.waitForPrompt()
        fixture.hosts[0].answer(true)
        for _ in 0..<100 where !pane.isClosed { try await Task.sleep(for: .milliseconds(10)) }
        #expect(pane.isClosed && fixture.instance.closedViews.count == 1 && fixture.hosts[0].restoredFocus)
        #expect(fixture.registry.isAlive(terminal.id))
        let replacement = try fixture.open(0)
        fixture.store.clientDidExit(terminal: terminal.id, token: session.id)
        #expect(!replacement.isClosed && fixture.hosts[0].gusttyForegroundUtility?.pane === replacement)
    }

    @Test func clientExitClosesCleanExtensionsAndTerminalRemovalStillClosesDirtyOnes() async throws {
        let fixture = try Fixture()
        let dirty = try fixture.open(0), clean = try fixture.open(1)
        fixture.instance.dirtyViews.insert(ObjectIdentifier(fixture.instance.views[0]))
        for index in 0...1 {
            let session = try #require(fixture.hosts[index].gusttyForegroundUtility)
            fixture.store.clientDidExit(terminal: fixture.terminals[index].id, token: session.id)
        }
        #expect(!dirty.isClosed && clean.isClosed && fixture.instance.closedViews.count == 1)
        let terminal = fixture.terminals[0]
        fixture.registry.remove(terminal.id, ownerID: terminal.ownerID)
        for _ in 0..<100 where !dirty.isClosed { try await Task.sleep(for: .milliseconds(10)) }
        #expect(dirty.isClosed && fixture.instance.closedViews.count == 2)
    }

    @Test func terminalContextIsCapturedBeforeFreshAndRestoredViewsAreCreated() async throws {
        let fixture = try Fixture()
        fixture.hosts[0].gusttyWorkingDirectory = "/tmp/first repo"
        fixture.hosts[1].gusttyWorkingDirectory = "/tmp/第二"
        _ = try fixture.open(0)
        _ = try fixture.open(1, restored: true)
        let contexts = fixture.instance.contexts
        #expect(fixture.instance.initialTerminalContexts.map(\.id) == fixture.terminals.map(\.id))
        #expect(fixture.instance.initialTerminalContexts.map(\.directory) == ["/tmp/first repo", "/tmp/第二"])
        #expect(contexts[0].paneID != fixture.hosts[0].gusttyForegroundUtility?.id)
        #expect(contexts[0].paneID != contexts[1].paneID)
        fixture.hosts[0].gusttyWorkingDirectory = "/tmp/later"
        fixture.terminals[0].ownerID = UUID()
        fixture.registry.register(fixture.terminals[0])
        _ = await fixture.hosts[1].focusUtility(try #require(fixture.hosts[1].gusttyForegroundUtility))
        #expect(contexts[0].paneID == fixture.terminals[0].id)
        #expect(contexts.map(\.initialWorkingDirectory) == ["/tmp/first repo", "/tmp/第二"])
        let token = try #require(fixture.hosts[0].gusttyForegroundUtility?.id)
        fixture.store.dismiss(terminal: contexts[0].paneID, token: token, restoreFocus: false)
        _ = try fixture.open(0)
        #expect(fixture.instance.initialTerminalContexts.last?.directory == "/tmp/later")
        #expect(fixture.instance.contexts.last?.paneID == contexts[0].paneID)
        #expect(contexts[0].initialWorkingDirectory == "/tmp/first repo", "Retained old contexts remain snapshots")
    }

    @Test func unknownTerminalDirectoryRemainsNilForFreshAndRestoredViews() throws {
        let fixture = try Fixture()
        _ = try fixture.open(0)
        _ = try fixture.open(1, restored: true)
        #expect(fixture.instance.initialTerminalContexts.allSatisfy { $0.directory == nil })
        #expect(fixture.instance.contexts.allSatisfy { $0.initialWorkingDirectory == nil })
    }

    @Test func commandsTargetFreshAndRestoredViewsWithoutAffectingTheirNeighbor() throws {
        let fixture = try Fixture()
        let first = try fixture.open(0), second = try fixture.open(1, restored: true)
        let firstView = fixture.instance.views[0], secondView = fixture.instance.views[1]
        let original = first.restorationState?.state
        let json = #"{"draft":"Only the second pane"}"#
        #expect(fixture.store.execute(.invoke(pane: fixture.terminals[1].id, json: json)).ok)
        #expect(fixture.instance.commandViews.count == 1 && fixture.instance.commandViews[0] === secondView)
        #expect(second.restorationState?.state == Data(json.utf8))
        #expect(first.restorationState?.state == original)
        #expect(fixture.instance.views[0] === firstView && fixture.hosts.allSatisfy { $0.focusCount == 0 })
    }

    @Test func cancellingDismissalKeepsTheDraftAndRepeatedRequestsShareOnePrompt() async throws {
        let fixture = try Fixture()
        let pane = try fixture.open(0)
        fixture.instance.dirtyViews.insert(ObjectIdentifier(fixture.instance.views[0]))
        let session = try #require(fixture.hosts[0].gusttyForegroundUtility)
        let saved = pane.restorationState?.state
        fixture.instance.contexts[0].backToTerminal?()
        session.backToTerminal?()
        try await fixture.waitForPrompt()
        #expect(fixture.hosts[0].confirmations == 1 && fixture.store.hasUnsavedChanges)
        fixture.hosts[0].answer(false)
        try await Task.sleep(for: .milliseconds(20))
        #expect(fixture.hosts[0].gusttyForegroundUtility === session)
        #expect(pane.restorationState?.state == saved && !pane.isClosed && fixture.instance.closedViews.isEmpty)
        session.backToTerminal?()
        try await fixture.waitForPrompt()
        fixture.hosts[0].answer(true)
        for _ in 0..<100 where !pane.isClosed { try await Task.sleep(for: .milliseconds(10)) }
        #expect(pane.isClosed && fixture.hosts[0].gusttyForegroundUtility == nil)
        #expect(fixture.instance.closedViews.count == 1 && fixture.registry.isAlive(fixture.terminals[0].id))
        #expect(fixture.hosts[0].restoredFocus && !fixture.store.hasUnsavedChanges)
        fixture.instance.contexts[0].backToTerminal?()
        #expect(fixture.instance.closedViews.count == 1)
    }

    @Test func lateDiscardConfirmationCannotCloseAReplacementSession() async throws {
        let fixture = try Fixture()
        let original = try fixture.open(0)
        fixture.instance.dirtyViews.insert(ObjectIdentifier(fixture.instance.views[0]))
        let session = try #require(fixture.hosts[0].gusttyForegroundUtility)
        session.backToTerminal?()
        try await fixture.waitForPrompt()
        fixture.store.dismiss(terminal: fixture.terminals[0].id, token: session.id, restoreFocus: false)
        let replacement = try fixture.open(0)
        fixture.hosts[0].answer(true)
        try await Task.sleep(for: .milliseconds(20))
        #expect(original.isClosed && !replacement.isClosed)
        #expect(fixture.hosts[0].gusttyForegroundUtility?.pane === replacement)
        #expect(fixture.instance.closedViews.count == 1)
    }

    @Test func movingAPaneDoesNotCloseItButRemovingItsTerminalDoes() async throws {
        let fixture = try Fixture()
        let pane = try fixture.open(0)
        let terminal = fixture.terminals[0], oldOwner = terminal.ownerID
        fixture.registry.remove(terminal.id, ownerID: oldOwner)
        terminal.ownerID = UUID()
        fixture.registry.register(terminal)
        fixture.registry.remove(terminal.id, ownerID: oldOwner)
        try await Task.sleep(for: .milliseconds(20))
        #expect(!pane.isClosed && fixture.instance.closedViews.isEmpty)
        fixture.registry.remove(terminal.id, ownerID: terminal.ownerID)
        for _ in 0..<100 where !pane.isClosed { try await Task.sleep(for: .milliseconds(10)) }
        #expect(pane.isClosed && fixture.instance.closedViews.count == 1)
        #expect(fixture.hosts[0].gusttyForegroundUtility == nil)
    }

    @Test func normalTerminationNotifiesOnceAndKeepsRestorationAvailable() throws {
        let fixture = try Fixture()
        let first = try fixture.open(0), second = try fixture.open(1, restored: true)
        let snapshots = [first.restorationState?.state, second.restorationState?.state]
        let invalidations = fixture.terminals.map(\.invalidations)
        fixture.store.prepareForTermination()
        fixture.store.prepareForTermination()
        #expect(fixture.instance.closedViews.count == 2)
        #expect(first.isClosed && second.isClosed)
        #expect([first.restorationState?.state, second.restorationState?.state] == snapshots)
        #expect(fixture.terminals.map(\.invalidations) == invalidations)
        #expect(fixture.hosts.allSatisfy { $0.gusttyForegroundUtility != nil })
        #expect(throws: GusttyNativeExtensionError.self) { try first.invoke("{}") }
        first.updateTheme(GusttyTheme(background: .white, foreground: .black))
        fixture.instance.contexts[0].restorationStateDidChange?()
        fixture.instance.contexts[0].backToTerminal?()
        #expect(fixture.instance.commandViews.isEmpty && fixture.instance.themeUpdates.isEmpty)
        #expect(fixture.terminals.map(\.invalidations) == invalidations)
    }

    @Test func extensionsWithoutOptionalLifecycleCallbacksCloseNormally() throws {
        let module = try GusttyNativeExtension(name: "minimal", bundle: .main,
                                                instance: MinimalFixtureExtension(), fingerprint: "fixture")
        let pane = GusttyNativeExtensionPane(module: module, id: UUID())
        #expect(!pane.hasUnsavedChanges)
        pane.notifyWillClose()
        pane.notifyWillClose()
        #expect(pane.isClosed)
    }

    @MainActor
    private final class Fixture {
        let registry = GusttyTerminalRegistry()
        let terminals = [Terminal(), Terminal()]
        let hosts = [Host(), Host()]
        let instance = RestorationFixtureExtension()
        let store: GusttyForegroundUtilityStore

        let notifications: GusttyExtensionNotifications

        init() throws {
            notifications = .init(terminals: registry)
            for terminal in terminals { registry.register(terminal) }
            let module = try GusttyNativeExtension(name: "fixture", bundle: .main, instance: instance, fingerprint: "fixture")
            let targets = Dictionary(uniqueKeysWithValues: zip(terminals.map(\.id), hosts))
            store = GusttyForegroundUtilityStore(terminals: registry, panes: GusttyPaneRegistry(terminals: registry),
                notifications: notifications,
                loadExtension: { _, _ in module }, resolve: { targets[$0] })
        }

        func open(_ index: Int, restored: Bool = false) throws -> GusttyNativeExtensionPane {
            if restored {
                let record = GusttyExtensionRestoration(name: "fixture", identifier: instance.identifier,
                                                        state: Data(#"{"draft":"Restored draft"}"#.utf8))
                #expect(try store.restore(record, terminal: terminals[index].id))
            } else {
                #expect(store.execute(.openNamed(terminal: terminals[index].id, name: "fixture", process: getpid(), token: UUID())).ok)
            }
            return try #require(hosts[index].gusttyForegroundUtility?.pane)
        }

        func waitForPrompt() async throws {
            for _ in 0..<100 where hosts[0].pending == nil { try await Task.sleep(for: .milliseconds(10)) }
            #expect(hosts[0].pending != nil)
        }
    }

    private final class Host: GusttyForegroundUtilityHost {
        var gusttyWorkingDirectory: String?
        let gusttyTheme = GusttyTheme()
        var gusttyForegroundUtility: GusttyForegroundUtilitySession?
        var focusCount = 0
        var restoredFocus = false
        var confirmations = 0
        var pending: CheckedContinuation<Bool, Never>?
        func presentUtility(_ session: GusttyForegroundUtilitySession) { gusttyForegroundUtility = session }
        func dismissUtility(_ session: GusttyForegroundUtilitySession, restoreFocus: Bool) {
            if gusttyForegroundUtility === session { gusttyForegroundUtility = nil }
            restoredFocus = restoreFocus
        }
        func focusUtility(_ session: GusttyForegroundUtilitySession) async -> Bool {
            focusCount += 1
            return gusttyForegroundUtility === session
        }
        func confirmDiscardChanges(title: String) async -> Bool {
            confirmations += 1
            return await withCheckedContinuation { pending = $0 }
        }
        func answer(_ discard: Bool) {
            let continuation = pending
            pending = nil
            continuation?.resume(returning: discard)
        }
    }

    private final class Terminal: GusttyTerminalHandle {
        let id = UUID()
        var ownerID = UUID()
        let windowID = UUID()
        let isAlive = true
        var invalidations = 0
        var info: GusttyTerminalInfo? {
            .init(id: id, tabID: ownerID, title: "Shell", tabTitle: "Tab", workingDirectory: "/tmp",
                  isFocused: false, windowID: windowID)
        }
        func invalidateRestoration() { invalidations += 1 }
        func focus() async -> Bool { true }
    }
}
