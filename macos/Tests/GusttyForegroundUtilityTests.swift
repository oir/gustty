import AppKit
import Testing
@testable import Ghostty

@MainActor
struct GusttyForegroundUtilityTests {
    @Test func statusPollingRecoversFromTransientFailuresWithoutReopening() throws {
        let terminal = UUID(), token = UUID()
        for active in [true, false] {
            var attempts = 0, pauses = 0
            let response = try GusttyForegroundUtilityCLI.pollStatus(pause: { pauses += 1 }, request: {
                attempts += 1
                if attempts < 3 { throw GusttyControlSocket.SocketError(message: "Connection dropped") }
                return .init(ok: true, utilitySession: .init(id: token, terminalID: terminal, kind: .nativeExtension, isActive: active))
            })
            #expect(response.utilitySession?.isActive == active && response.utilitySession?.id == token)
            #expect(attempts == 3 && pauses == 2)
        }
    }

    @Test func statusPollingStopsAfterPersistentFailureAndDoesNotRetryServerRejections() throws {
        var attempts = 0, pauses = 0
        #expect(throws: GusttyControlSocket.SocketError.self) {
            try GusttyForegroundUtilityCLI.pollStatus(pause: { pauses += 1 }, request: {
                attempts += 1
                throw GusttyControlSocket.SocketError(message: "Server unavailable")
            })
        }
        #expect(attempts == 3 && pauses == 2)
        let response = try GusttyForegroundUtilityCLI.pollStatus(pause: { Issue.record("Do not retry a server rejection") }, request: {
            .failure("invalid_request", "Invalid session")
        })
        #expect(response.error?.code == "invalid_request")
    }

    @Test func inspectionReturnsDiagnosticsWithoutRequiringATerminal() throws {
        let terminals = GusttyTerminalRegistry()
        let metadata = GusttyExtensionBundle(name: "fixture", identifier: "example.fixture", fingerprint: "loaded")
        let failure = GusttyNativeExtensionError(code: "extension_load_failed", message: "Invalid action catalog")
        let info = GusttyExtensionInspection(installed: metadata, loaded: metadata,
                                              restartRequired: false, actions: nil, loadError: failure)
        var requests: [Bool] = []
        let store = GusttyForegroundUtilityStore(terminals: terminals, panes: GusttyPaneRegistry(terminals: terminals),
            inspectExtension: { name, load in
                #expect(name == "fixture")
                requests.append(load)
                return info
            }, resolve: { _ in Issue.record("Inspection must not resolve a terminal"); return nil })
        for load in [false, true] {
            let response = store.execute(.inspect(name: "fixture", load: load))
            #expect(!response.ok && response.error?.code == failure.code)
            let decoded = try JSONDecoder().decode(GusttyControlResponse.self, from: response.encoded())
            #expect(decoded.extensionInfo?.loaded == metadata && decoded.extensionInfo?.actions == nil)
            #expect(decoded.extensionInfo?.loadError?.message == failure.message)
        }
        #expect(requests == [false, true])
    }

    private final class Host: GusttyForegroundUtilityHost {
        var gusttyWorkingDirectory: String?
        var gusttyTheme = GusttyTheme()
        var gusttyForegroundUtility: GusttyForegroundUtilitySession?
        var dismissed = 0
        var restoredFocus = false
        func confirmDiscardChanges(title: String) async -> Bool { false }
        func presentUtility(_ session: GusttyForegroundUtilitySession) { gusttyForegroundUtility = session }
        func dismissUtility(_ session: GusttyForegroundUtilitySession, restoreFocus: Bool) {
            guard gusttyForegroundUtility === session else { return }
            gusttyForegroundUtility = nil
            dismissed += 1
            restoredFocus = restoreFocus
        }
        func focusUtility(_ session: GusttyForegroundUtilitySession) async -> Bool { gusttyForegroundUtility === session }
    }

    private final class Terminal: GusttyTerminalHandle {
        let id = UUID()
        var ownerID = UUID()
        let windowID = UUID()
        var isAlive = true
        var invalidations = 0
        func invalidateRestoration() { invalidations += 1 }
        var info: GusttyTerminalInfo? {
            guard isAlive else { return nil }
            return .init(id: id, tabID: ownerID, title: "Original shell", tabTitle: "Tab", workingDirectory: "/tmp/project",
                         isFocused: false, windowID: windowID)
        }
        func focus() async -> Bool { true }
    }

    private func fixtureStore(terminals: GusttyTerminalRegistry, panes: GusttyPaneRegistry, host: Host) throws -> GusttyForegroundUtilityStore {
        let module = try GusttyNativeExtension(name: "fixture", bundle: .main,
                                              instance: RestorationFixtureExtension(), fingerprint: "fixture")
        return GusttyForegroundUtilityStore(terminals: terminals, panes: panes,
            loadExtension: { _, _ in module }, resolve: { _ in host })
    }

    @Test func foregroundUtilityKeepsOnePaneAndRestoresOriginalTerminal() async throws {
        let terminals = GusttyTerminalRegistry(), host = Host(), terminal = Terminal()
        let panes = GusttyPaneRegistry(terminals: terminals)
        terminals.register(terminal)
        let store = try fixtureStore(terminals: terminals, panes: panes, host: host)
        let token = UUID()
        let opened = store.execute(.openNamed(terminal: terminal.id, name: "fixture", process: getpid(), token: token))
        #expect(opened.ok && opened.utilitySession?.isActive == true)
        #expect(host.gusttyForegroundUtility?.pane.id == terminal.id)
        let listed = await panes.execute(.list)
        #expect(listed.panes?.count == 1 && listed.panes?.first?.kind == .nativeExtension)
        #expect(terminals.info(for: terminal.id)?.title == "Original shell")
        #expect(store.execute(.openNamed(terminal: terminal.id, name: "fixture", process: getpid(), token: UUID())).error?.code == "utility_running")
        store.dismiss(terminal: terminal.id, token: UUID(), restoreFocus: true)
        #expect(host.gusttyForegroundUtility != nil, "A stale client must not dismiss a newer run")
        host.gusttyForegroundUtility?.backToTerminal?()
        #expect(host.gusttyForegroundUtility == nil && host.dismissed == 1)
        #expect(host.restoredFocus)
        #expect(store.execute(.status(terminal: terminal.id, token: token)).utilitySession?.isActive == false)
        #expect(await panes.execute(.inspect(terminal.id)).pane?.kind == .terminal)
        #expect(terminals.isAlive(terminal.id))
    }

    @Test func foregroundExtensionFollowsTerminalOwnership() async throws {
        let terminals = GusttyTerminalRegistry(), host = Host(), terminal = Terminal()
        let panes = GusttyPaneRegistry(terminals: terminals)
        terminals.register(terminal)
        let store = try fixtureStore(terminals: terminals, panes: panes, host: host)
        let token = UUID()
        #expect(store.execute(.openNamed(terminal: terminal.id, name: "fixture", process: getpid(), token: token)).ok)
        defer { store.dismiss(terminal: terminal.id, token: token, restoreFocus: false) }
        let oldOwner = terminal.ownerID
        terminal.ownerID = UUID()
        terminals.register(terminal)
        terminals.remove(terminal.id, ownerID: oldOwner)
        await Task.yield()
        #expect(host.gusttyForegroundUtility != nil)
        let inspected = try #require(await panes.execute(.inspect(terminal.id)).pane)
        #expect(inspected.tabID == terminal.ownerID && inspected.kind == .nativeExtension)
        let listed = try #require(await panes.execute(.list).panes)
        #expect(listed == [inspected], "The moved extension must keep covering its terminal in pane listings")
        terminals.remove(terminal.id, ownerID: terminal.ownerID)
        for _ in 0..<100 where host.gusttyForegroundUtility != nil { try await Task.sleep(for: .milliseconds(10)) }
        #expect(host.gusttyForegroundUtility == nil)
    }

    @Test func invalidTargetsAndExitedProcessesNeverPresentUtility() throws {
        let terminals = GusttyTerminalRegistry(), terminal = Terminal(), host = Host()
        let panes = GusttyPaneRegistry(terminals: terminals)
        let store = try fixtureStore(terminals: terminals, panes: panes, host: host)
        #expect(store.execute(.openNamed(terminal: terminal.id, name: "fixture", process: getpid(), token: UUID())).error?.code == "terminal_not_found")
        terminals.register(terminal)
        #expect(store.execute(.openNamed(terminal: terminal.id, name: "fixture", process: -1, token: UUID())).error?.code == "process_not_found")
        #expect(host.gusttyForegroundUtility == nil)
    }

    @Test func clientProcessExitReturnsPaneToTerminal() async throws {
        let terminals = GusttyTerminalRegistry(), terminal = Terminal(), host = Host()
        let panes = GusttyPaneRegistry(terminals: terminals)
        terminals.register(terminal)
        let store = try fixtureStore(terminals: terminals, panes: panes, host: host)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sleep")
        process.arguments = ["30"]
        try process.run()
        defer { if process.isRunning { process.terminate() }; process.waitUntilExit() }
        #expect(store.execute(.openNamed(terminal: terminal.id, name: "fixture", process: process.processIdentifier, token: UUID())).ok)
        process.terminate()
        for _ in 0..<200 where host.gusttyForegroundUtility != nil { try await Task.sleep(for: .milliseconds(10)) }
        #expect(host.gusttyForegroundUtility == nil)
        #expect(terminals.isAlive(terminal.id))
    }

    @Test func namedLaunchesResolveInTheLoaderAndListingNeverLoadsCode() {
        let terminals = GusttyTerminalRegistry(), terminal = Terminal(), host = Host()
        let panes = GusttyPaneRegistry(terminals: terminals)
        terminals.register(terminal)
        var names = ["work"]
        var loads: [String] = []
        let store = GusttyForegroundUtilityStore(terminals: terminals, panes: panes, extensions: { names }, loadExtension: { name, _ in
            loads.append(name)
            throw GusttyNativeExtensionError(code: "fixture_load", message: "Fixture does not execute native code")
        }, resolve: { _ in host })
        #expect(store.execute(.list).utilities?.map(\.name) == ["work"])
        #expect(loads.isEmpty)
        let token = UUID()
        #expect(store.execute(.openNamed(terminal: terminal.id, name: "work", process: getpid(), token: token)).error?.code == "fixture_load")
        #expect(loads == ["work"])
        #expect(host.gusttyForegroundUtility == nil)
        names = []
        #expect(store.execute(.list).utilities?.map(\.name) == [])
        #expect(store.execute(.openNamed(terminal: terminal.id, name: "tasks", process: getpid(), token: token)).error?.code == "fixture_load")
        #expect(loads == ["work", "tasks"])
        store.dismiss(terminal: terminal.id, token: token, restoreFocus: false)
    }

    @Test func restoredExtensionBelongsToTerminalWithoutCLIWaiter() async throws {
        let terminals = GusttyTerminalRegistry(), terminal = Terminal(), host = Host()
        let panes = GusttyPaneRegistry(terminals: terminals)
        terminals.register(terminal)
        let instance = RestorationFixtureExtension()
        let module = try GusttyNativeExtension(name: "fixture", bundle: .main, instance: instance, fingerprint: "fixture")
        var loads = 0
        let store = GusttyForegroundUtilityStore(terminals: terminals, panes: panes, loadExtension: { name, expected in
            #expect(name == "fixture" && expected == "example.fixture")
            loads += 1
            return module
        }, resolve: { _ in host })
        let saved = GusttyExtensionRestoration(name: "fixture", identifier: instance.identifier,
                                                state: Data(#"{"version":1,"draft":"Keep me"}"#.utf8))
        #expect(try store.restore(saved, terminal: terminal.id))
        let session = try #require(host.gusttyForegroundUtility)
        #expect(session.pane.restorationState?.state == saved.state)
        #expect(await panes.execute(.inspect(terminal.id)).pane?.kind == .nativeExtension)
        #expect(await session.host?.focusUtility(session) == true)
        #expect(store.execute(.invoke(pane: terminal.id, json: "{}")).ok)
        #expect(try !store.restore(saved, terminal: terminal.id))
        #expect(loads == 1, "Repeated restoration must not replace an active utility")
        #expect(terminal.invalidations == 1)
        instance.contexts.last?.restorationStateDidChange?()
        #expect(terminal.invalidations == 2)
        store.dismiss(terminal: terminal.id, token: UUID(), restoreFocus: false)
        #expect(host.gusttyForegroundUtility === session)
        store.dismiss(terminal: terminal.id, token: session.id, restoreFocus: true)
        #expect(terminal.invalidations == 3)
        #expect(await panes.execute(.inspect(terminal.id)).pane?.kind == .terminal)
        #expect(terminals.isAlive(terminal.id))
        #expect(try store.restore(saved, terminal: terminal.id))
        terminals.remove(terminal.id, ownerID: terminal.ownerID)
        for _ in 0..<100 where host.gusttyForegroundUtility != nil { try await Task.sleep(for: .milliseconds(10)) }
        #expect(host.gusttyForegroundUtility == nil, "Closing the terminal must remove a restored run")
    }

    @Test func extensionReturnTargetsItsOwnSessionAndIgnoresStaleContexts() throws {
        let terminals = GusttyTerminalRegistry(), first = Terminal(), second = Terminal()
        let firstHost = Host(), secondHost = Host(), panes = GusttyPaneRegistry(terminals: terminals)
        terminals.register(first)
        terminals.register(second)
        let instance = RestorationFixtureExtension()
        let module = try GusttyNativeExtension(name: "fixture", bundle: .main, instance: instance, fingerprint: "fixture")
        let store = GusttyForegroundUtilityStore(terminals: terminals, panes: panes,
            loadExtension: { _, _ in module }, resolve: { $0 == first.id ? firstHost : secondHost })
        let firstToken = UUID(), secondToken = UUID()
        #expect(store.execute(.openNamed(terminal: first.id, name: "fixture", process: getpid(), token: firstToken)).ok)
        #expect(store.execute(.openNamed(terminal: second.id, name: "fixture", process: getpid(), token: secondToken)).ok)
        let oldSession = try #require(secondHost.gusttyForegroundUtility)
        #expect(oldSession.backToTerminalHandler == nil, "An unfocused utility cannot claim a shortcut")
        let oldContext = instance.contexts[1]
        oldContext.backToTerminal?()
        #expect(secondHost.gusttyForegroundUtility == nil && secondHost.restoredFocus)
        #expect(firstHost.gusttyForegroundUtility != nil && terminals.isAlive(second.id))
        #expect(store.execute(.status(terminal: second.id, token: secondToken)).utilitySession?.isActive == false)
        let snapshot = GusttyExtensionRestoration(name: "fixture", identifier: instance.identifier,
                                                   state: Data(#"{"version":1}"#.utf8))
        #expect(try store.restore(snapshot, terminal: second.id))
        let restored = try #require(secondHost.gusttyForegroundUtility)
        oldContext.backToTerminal?()
        oldSession.backToTerminal?()
        #expect(secondHost.gusttyForegroundUtility === restored, "Stale contexts and captured shortcuts cannot end a newer run")
        instance.contexts.last?.backToTerminal?()
        #expect(secondHost.gusttyForegroundUtility == nil && secondHost.dismissed == 2)
        #expect(second.invalidations == 4 && terminals.isAlive(second.id))
        instance.contexts[0].backToTerminal?()
        #expect(firstHost.gusttyForegroundUtility == nil && terminals.isAlive(first.id))
    }

    @Test func themeSnapshotsReachFreshAndRestoredViewsAndRefreshInPlace() throws {
        let instance = RestorationFixtureExtension()
        let module = try GusttyNativeExtension(name: "fixture", bundle: .main, instance: instance, fingerprint: "fixture")
        let host = Host()
        host.gusttyTheme = GusttyTheme(background: .black, foreground: .white)
        let first = GusttyForegroundUtilitySession(id: UUID(), terminalID: UUID(), module: module, host: host)
        let state = Data(#"{"version":1,"draft":"Keep this draft"}"#.utf8)
        let second = GusttyForegroundUtilitySession(id: UUID(), terminalID: UUID(), module: module, host: host, restorationState: state)
        #expect(instance.initialThemes.count == 2 && instance.initialThemes.allSatisfy { $0 === host.gusttyTheme })
        let originalView = instance.views[0], snapshot = instance.contexts[0].theme
        var palette = first.theme.palette
        palette[255] = .magenta
        let updated = GusttyTheme(background: .white, foreground: .black, palette: palette)
        first.updateTheme(updated)
        #expect(instance.contexts[0].theme === updated && instance.contexts[1].theme === snapshot)
        #expect(snapshot.background == .black && snapshot.palette[255] != .magenta, "Retained snapshots stay immutable")
        #expect(instance.views.count == 2 && instance.themeUpdates.count == 1, "Update views in place, even without focus")
        #expect(instance.themeUpdates[0].0 === originalView && instance.themeUpdates[0].1 === updated)
        first.updateTheme(GusttyTheme(background: .white, foreground: .black, palette: palette))
        #expect(instance.themeUpdates.count == 1, "An unrelated configuration reload must not announce identical colors")
        second.updateTheme(updated)
        #expect(instance.themeUpdates.last?.0 === instance.views[1])
        #expect(second.pane.restorationState?.state == state)
        let paletteOnly = GusttyTheme(background: .white, foreground: .black)
        second.updateTheme(paletteOnly)
        #expect(instance.themeUpdates.count == 3 && instance.contexts[1].theme === paletteOnly)
    }

    @Test func failedRestorationLeavesShellAndDoesNotLoadInvalidRecords() throws {
        let terminals = GusttyTerminalRegistry(), terminal = Terminal(), host = Host()
        let panes = GusttyPaneRegistry(terminals: terminals)
        terminals.register(terminal)
        var loads = 0
        let store = GusttyForegroundUtilityStore(terminals: terminals, panes: panes, loadExtension: { _, _ in
            loads += 1
            throw GusttyNativeExtensionError(code: "extension_unapproved", message: "Fixture approval failure")
        }, resolve: { _ in host })
        let saved = GusttyExtensionRestoration(name: "fixture", identifier: "example.fixture", state: Data("{}".utf8))
        var invalid = saved
        invalid.version = 99
        #expect(try !store.restore(invalid, terminal: terminal.id))
        #expect(try !store.restore(saved, terminal: UUID()))
        #expect(loads == 0)
        #expect(throws: GusttyNativeExtensionError.self) { try store.restore(saved, terminal: terminal.id) }
        #expect(loads == 1 && host.gusttyForegroundUtility == nil)
        #expect(terminals.isAlive(terminal.id))
    }
}
