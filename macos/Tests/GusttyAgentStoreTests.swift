import Combine
import Foundation
import Testing
import XCTest
@testable import Ghostty

@MainActor
struct GusttyAgentStoreTests {
    private final class Terminal: GusttyTerminalHandle {
        let id: UUID
        let ownerID = UUID()
        var windowID: UUID? = UUID()
        private var live = true
        var lifecycleReads = 0
        var isAlive: Bool {
            get { lifecycleReads += 1; return live }
            set { live = newValue }
        }
        var attached = true
        var focusSucceeds = true
        var focusCount = 0
        var focused = false
        var invalidations = 0
        func invalidateRestoration() { invalidations += 1 }

        init(id: UUID = UUID()) { self.id = id }

        var info: GusttyTerminalInfo? {
            guard isAlive, attached else { return nil }
            return .init(id: id, tabID: ownerID, title: "Fixture", tabTitle: "Tab",
                         workingDirectory: nil, isFocused: focused, windowID: windowID)
        }

        func focus() async -> Bool {
            focusCount += 1
            focused = focusSucceeds && isAlive
            return focused
        }
    }

    private func add(_ store: GusttyAgentStore, _ terminal: Terminal, name: String = "Demo") async throws -> GusttyAgentInfo {
        let result = await store.execute(.init(command: "agents.add-fixture", terminalID: terminal.id, name: name))
        return try #require(result.agent)
    }

    @Test func lifecycleBurstsReconcileOnceAndLaterChangesStillArrive() async throws {
        let registry = GusttyTerminalRegistry(), terminal = Terminal()
        registry.register(terminal)
        let store = GusttyAgentStore(terminals: registry)
        let agent = try await add(store, terminal)
        terminal.lifecycleReads = 0
        registry.changes.send()
        try await Task.sleep(for: .milliseconds(20))
        let singleUpdateReads = terminal.lifecycleReads
        try #require(singleUpdateReads > 0)

        terminal.lifecycleReads = 0
        let destination = UUID()
        terminal.windowID = destination
        for _ in 0..<100 { registry.changes.send() }
        #expect(terminal.lifecycleReads == 0, "Reconciliation waits for native ownership changes to settle")
        try await Task.sleep(for: .milliseconds(20))
        #expect(terminal.lifecycleReads == singleUpdateReads, "A burst must do the work of one lifecycle update")
        #expect(store.agents.count == 1 && store.agents.first?.id == agent.id)
        #expect(store.agents.first?.windowID == destination && terminal.focusCount == 0)

        registry.remove(terminal.id, ownerID: terminal.ownerID)
        try await Task.sleep(for: .milliseconds(20))
        #expect(store.agents.isEmpty, "A completed batch must not suppress later changes")
    }

    @Test func synchronousQueryConsumesPendingReconciliation() async throws {
        let registry = GusttyTerminalRegistry(), terminal = Terminal()
        registry.register(terminal)
        let store = GusttyAgentStore(terminals: registry)
        let agent = try await add(store, terminal)
        terminal.windowID = UUID()
        for _ in 0..<10 { registry.changes.send() }
        let listed = await store.execute(.init(command: "agents.list"))
        #expect(listed.agents?.first?.id == agent.id && listed.agents?.first?.windowID == terminal.windowID)
        let readsAfterQuery = terminal.lifecycleReads
        try await Task.sleep(for: .milliseconds(20))
        #expect(terminal.lifecycleReads == readsAfterQuery, "The queued update is already reflected in the query")
    }

    @Test func windowOverviewAndToastsFollowNativeTabMovesWithoutChangingAgentIdentity() async throws {
        let registry = GusttyTerminalRegistry(), first = Terminal(), sibling = Terminal(), other = Terminal()
        sibling.windowID = first.windowID
        for terminal in [first, sibling, other] { registry.register(terminal) }
        let store = GusttyAgentStore(terminals: registry)
        let a = try await add(store, first), b = try await add(store, sibling), c = try await add(store, other)
        #expect(store.agents(in: first.windowID).map(\.id) == [a.id, b.id])
        #expect(store.agents(in: other.windowID).map(\.id) == [c.id])
        #expect(store.agents(in: nil).isEmpty)
        _ = await store.execute(.init(command: "agents.report", agentID: b.id, status: "blocked"))
        #expect(store.toasts(in: first.windowID).map(\.agentID) == [b.id])
        #expect(store.toasts(in: other.windowID).isEmpty)
        sibling.windowID = other.windowID
        registry.changes.send()
        let moved = await store.execute(.init(command: "agents.inspect", agentID: b.id))
        #expect(moved.agent?.id == b.id && moved.agent?.tabID == b.tabID && moved.agent?.status == .blocked)
        #expect(store.agents(in: first.windowID).map(\.id) == [a.id])
        #expect(store.agents(in: other.windowID).map(\.id) == [b.id, c.id])
        #expect(store.toasts(in: first.windowID).isEmpty && store.toasts(in: other.windowID).map(\.agentID) == [b.id])
        #expect(first.focusCount == 0 && sibling.focusCount == 0 && other.focusCount == 0)
    }

    @Test func customHarnessReportsAndRestorationStayWithTheirLaunch() async throws {
        let registry = GusttyTerminalRegistry(), terminal = Terminal(), other = Terminal()
        registry.register(terminal)
        registry.register(other)
        let store = GusttyAgentStore(terminals: registry)
        let launch = GusttyCustomAgent.Launch(app: "my-harness", executable: "/opt/harness")
        let registration = await store.execute(.init(command: "agents.register-custom", terminalID: terminal.id,
            name: "My Harness", processID: getpid(), customLaunch: launch))
        let agent = try #require(registration.agent), token = try #require(registration.agentToken)
        #expect(agent.source == "custom" && agent.sourceLabel == "My Harness")
        #expect(store.customResumeSession(for: terminal.id) == nil)
        #expect(await store.execute(.init(command: "agents.inspect", agentID: agent.id)).agentToken == nil)
        #expect(!(await store.execute(.init(command: "agents.report", agentID: agent.id, status: "done"))).ok)
        let resume = GusttyCustomAgent.ResumeUpdate(argv: [launch.executable, "resume", "exact-session"], cwd: "/tmp")
        func report(_ value: GusttyCustomAgent.Report, credential: UUID? = nil) async -> GusttyControlResponse {
            await store.execute(.init(command: "agents.custom-report", agentID: agent.id,
                customReport: value, agentToken: credential ?? token))
        }
        #expect(!(await report(.init(sequence: 1, state: .done), credential: UUID())).ok)
        #expect(await report(.init(sequence: 1, state: .blocked, kind: .question, resume: resume)).ok)
        #expect(store.agents.first?.status == .blocked && store.agents.first?.needsAttention == true)
        #expect(!(await report(.init(sequence: 1, state: .done))).ok)
        #expect(!(await report(.init(sequence: 2, state: .working,
            resume: .init(argv: ["/bin/sh"], cwd: "/tmp")))).ok)
        #expect(store.agents.first?.status == .blocked, "Reject the whole malformed report")
        #expect(await report(.init(sequence: 2, state: .done)).ok)
        let saved = try #require(store.customResumeSession(for: terminal.id))
        #expect(saved.command == resume.command && terminal.invalidations > 0)
        #expect(store.prepareCustomResume(saved, terminalID: other.id) == nil)
        #expect(await report(.init(sequence: 3, resume: .init(clear: true))).ok)
        #expect(store.customResumeSession(for: terminal.id) == nil)
        #expect(store.agents.first?.status == .done)
        #expect(await report(.init(sequence: 4, resume: resume)).ok)
        _ = await store.execute(.init(command: "agents.remove", agentID: agent.id))
        #expect(store.customResumeSession(for: terminal.id) == nil)
        let restoreToken = try #require(store.prepareCustomResume(saved, terminalID: terminal.id))
        let claim = await store.execute(.init(command: "agents.claim-resume", terminalID: terminal.id,
            processID: getpid(), resumeToken: restoreToken))
        #expect(claim.customResume == saved && claim.resume == nil)
        let restored = await store.execute(.init(command: "agents.register-custom", terminalID: terminal.id,
            name: saved.name, processID: getpid(), resumeToken: restoreToken, customLaunch: launch))
        #expect(restored.ok && restored.agentToken != token && restored.agent?.statusDetail == "Restored")
        #expect(store.customResumeSession(for: terminal.id) == saved)
        #expect(store.resumeSession(for: terminal.id) == nil)
        #expect(!(await report(.init(sequence: 5, state: .done))).ok, "Old launch cannot report into the restored run")
    }

    @Test func customHarnessExitRemovesItsRowAndResumeCommand() async throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sleep")
        process.arguments = ["30"]
        try process.run()
        defer { if process.isRunning { process.terminate() } }
        let registry = GusttyTerminalRegistry(), terminal = Terminal()
        registry.register(terminal)
        let store = GusttyAgentStore(terminals: registry)
        let launch = GusttyCustomAgent.Launch(app: "fixture", executable: "/bin/sleep")
        let registered = await store.execute(.init(command: "agents.register-custom", terminalID: terminal.id,
            name: "Fixture", processID: process.processIdentifier, customLaunch: launch))
        let agent = try #require(registered.agent), token = try #require(registered.agentToken)
        #expect(await store.execute(.init(command: "agents.custom-report", agentID: agent.id,
            customReport: .init(sequence: 1, state: .working, resume: .init(argv: ["/bin/sleep", "30"], cwd: "/tmp")),
            agentToken: token)).ok)
        #expect(store.customResumeSession(for: terminal.id) != nil)
        process.terminate()
        for _ in 0..<100 where !store.agents.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
        #expect(store.agents.isEmpty && store.customResumeSession(for: terminal.id) == nil)
        #expect(!(await store.execute(.init(command: "agents.custom-report", agentID: agent.id,
            customReport: .init(sequence: 2, state: .done), agentToken: token))).ok)
    }

    @Test func onlyCurrentProviderSessionsAreRestorable() async throws {
        for provider in [GusttyAgentResume.Provider.codex, .claude] {
            let registry = GusttyTerminalRegistry(), terminal = Terminal()
            registry.register(terminal)
            let store = GusttyAgentStore(terminals: registry, now: { 100 })
            let context = GusttyAgentResume.Context(provider: provider, workingDirectory: "/tmp/start", options: [], configurationDirectory: nil)
            let registered = await store.execute(.init(command: "agents.register-\(provider.rawValue)", terminalID: terminal.id,
                                                       name: "Agent", processID: getpid(), resumeContext: context))
            let agent = try #require(registered.agent)
            #expect(store.resumeSession(for: terminal.id) == nil)
            let sessionID = UUID().uuidString
            func event(_ name: String, at time: TimeInterval) async -> GusttyControlResponse {
                if provider == .codex {
                    return await store.execute(.init(command: "agents.codex-event", agentID: agent.id,
                        codexEvent: .init(name: name, sessionID: sessionID, workingDirectory: "/tmp/worktree", emittedAt: time)))
                }
                return await store.execute(.init(command: "agents.claude-event", agentID: agent.id,
                    claudeEvent: .init(name: name, sessionID: sessionID, workingDirectory: "/tmp/worktree", emittedAt: time)))
            }
            #expect(await event("SessionStart", at: 98).ok)
            let saved = try #require(store.resumeSession(for: terminal.id))
            #expect(saved.sessionID == sessionID && saved.context.workingDirectory == "/tmp/worktree")
            #expect(terminal.invalidations > 0)
            #expect(store.prepareResume(saved, terminalID: UUID()) == nil, "Do not reopen an already live session")
            #expect(await event("SessionEnd", at: 99).ok)
            #expect(store.resumeSession(for: terminal.id) == nil)
            _ = await store.execute(.init(command: "agents.remove", agentID: agent.id))
            #expect(store.resumeSession(for: terminal.id) == nil && terminal.focusCount == 0)
        }
    }

    @Test func resumeClaimWaitsForRegistrationAndSurvivesResponseRetry() async throws {
        let registry = GusttyTerminalRegistry(), terminal = Terminal()
        let store = GusttyAgentStore(terminals: registry, now: { 100 })
        let session = GusttyAgentResume(context: .init(provider: .codex, workingDirectory: "/tmp", options: [], configurationDirectory: nil),
                                        sessionID: UUID().uuidString)
        let sessionID = try #require(session.sessionID)
        let token = try #require(store.prepareResume(session, terminalID: terminal.id))
        let claim = GusttyControlRequest(command: "agents.claim-resume", terminalID: terminal.id, processID: getpid(), resumeToken: token)
        #expect(await store.execute(claim).error?.code == "terminal_not_ready")
        registry.register(terminal)
        #expect(await store.execute(claim).resume == session)
        #expect(await store.execute(claim).resume == session)
        #expect(store.resumeSession(for: terminal.id) == session)
        let registered = await store.execute(.init(command: "agents.register-codex", terminalID: terminal.id,
                                                   name: "Codex", processID: getpid(), resumeContext: session.context))
        #expect(registered.ok)
        #expect(registered.agent?.status == .unknown && registered.agent?.statusDetail == "Restored")
        #expect(store.resumeSession(for: terminal.id) == session, "Do not lose the reference while waiting for hooks")
        #expect(await store.execute(claim).error?.code == "resume_not_found")
        let id = try #require(registered.agent?.id)
        // Real resumed Codex may first report a new prompt, without SessionStart.
        let working = await store.execute(.init(command: "agents.codex-event", agentID: id,
            codexEvent: .init(name: "UserPromptSubmit", sessionID: sessionID, turnID: "fresh", emittedAt: 98)))
        #expect(working.agent?.status == .working && working.agent?.statusDetail == nil)
        let done = await store.execute(.init(command: "agents.codex-event", agentID: id,
            codexEvent: .init(name: "Stop", sessionID: sessionID, turnID: "fresh", emittedAt: 99)))
        #expect(done.agent?.status == .done && done.agent?.statusDetail == nil)
        #expect(store.toasts.count == 1 && store.toasts.first?.status == .done && store.toasts.first?.agentID == id)
        #expect(terminal.focusCount == 0)
    }

    @Test func rememberedStatusSurvivesStartupAndRepeatedRestorationWithoutAttention() async throws {
        let cases: [(GusttyAgentStatus?, GusttyAgentStatus, String?)] = [
            (nil, .unknown, "Restored"), (.unknown, .unknown, "Restored"),
            (.working, .unknown, "Interrupted"), (.blocked, .unknown, "Interrupted"), (.done, .done, nil)
        ]
        for provider in [GusttyAgentResume.Provider.codex, .claude] {
            for (previous, expected, detail) in cases {
                var session = GusttyAgentResume(
                    context: .init(provider: provider, workingDirectory: "/tmp", options: [], configurationDirectory: nil),
                    sessionID: UUID().uuidString, lastStatus: previous)
                let sessionID = try #require(session.sessionID)
                for restart in 0..<2 {
                    session = try JSONDecoder().decode(GusttyAgentResume.self, from: JSONEncoder().encode(session))
                    let registry = GusttyTerminalRegistry(), terminal = Terminal()
                    registry.register(terminal)
                    let store = GusttyAgentStore(terminals: registry, now: { 100 })
                    #expect(store.prepareResume(session, terminalID: terminal.id) != nil)
                    let registered = await store.execute(.init(command: "agents.register-\(provider.rawValue)", terminalID: terminal.id,
                                                               name: "Agent", processID: getpid(), resumeContext: session.context))
                    let id = try #require(registered.agent?.id)
                    func event(_ name: String, at time: TimeInterval) async -> GusttyControlResponse {
                        if provider == .codex {
                            return await store.execute(.init(command: "agents.codex-event", agentID: id,
                                codexEvent: .init(name: name, sessionID: sessionID, turnID: "fresh", source: "resume", emittedAt: time)))
                        }
                        return await store.execute(.init(command: "agents.claude-event", agentID: id,
                            claudeEvent: .init(name: name, sessionID: sessionID, promptID: "fresh", source: "resume", emittedAt: time)))
                    }
                    // Cover both providers with and without an initial startup report.
                    if restart == 0 { #expect(await event("SessionStart", at: 97).ok) }
                    #expect(await event("Stop", at: 98).error?.code == "stale_event", "No old turn was restored")
                    store.refreshReports()
                    let agent = try #require(store.agents.first)
                    #expect(agent.status == expected && agent.statusDetail == detail)
                    #expect(!agent.hasUnseenCompletion && store.attentionCount(in: agent.windowID) == 0)
                    #expect(store.toasts.isEmpty && terminal.focusCount == 0)
                    session = try #require(store.resumeSession(for: terminal.id))
                    #expect(session.lastStatus == previous, "Another restart must retain the summary")
                    if restart == 1 {
                        #expect(await event("UserPromptSubmit", at: 99).agent?.status == .working)
                        #expect(store.agents.first?.statusDetail == nil)
                        #expect(await event("Stop", at: 100).agent?.status == .done)
                        #expect(store.agents.first?.hasUnseenCompletion == true, "Only new completion creates attention")
                        #expect(store.toasts.count == 1 && store.toasts.first?.status == .done && store.toasts.first?.agentID == id)
                        #expect(terminal.focusCount == 0)
                    }
                }
            }
        }
    }

    @Test func acceptedActivityInvalidatesSavedStatusAndNewSessionsClearIt() async throws {
        for provider in [GusttyAgentResume.Provider.codex, .claude] {
            let registry = GusttyTerminalRegistry(), terminal = Terminal()
            registry.register(terminal)
            var clock: TimeInterval = 100
            let store = GusttyAgentStore(terminals: registry, now: { clock })
            let context = GusttyAgentResume.Context(provider: provider, workingDirectory: "/tmp", options: [], configurationDirectory: nil)
            let registered = await store.execute(.init(command: "agents.register-\(provider.rawValue)", terminalID: terminal.id,
                                                       name: "Agent", processID: getpid(), resumeContext: context))
            let id = try #require(registered.agent?.id)
            var sessionID = UUID().uuidString, turnID = "first"
            func event(_ name: String) async -> GusttyControlResponse {
                clock += 1
                if provider == .codex {
                    return await store.execute(.init(command: "agents.codex-event", agentID: id,
                        codexEvent: .init(name: name, sessionID: sessionID, turnID: turnID, source: "clear", emittedAt: clock)))
                }
                return await store.execute(.init(command: "agents.claude-event", agentID: id,
                    claudeEvent: .init(name: name, sessionID: sessionID, promptID: turnID, source: "clear", emittedAt: clock)))
            }
            #expect(await event("SessionStart").ok)
            #expect(store.resumeSession(for: terminal.id)?.lastStatus == nil)
            for (name, expected) in [("UserPromptSubmit", GusttyAgentStatus.working), ("PermissionRequest", .blocked)] {
                let invalidations = terminal.invalidations
                #expect(await event(name).ok)
                #expect(store.resumeSession(for: terminal.id)?.lastStatus == expected)
                #expect(terminal.invalidations > invalidations, "AppKit must discard its cached archive")
            }
            clock += 301
            store.refreshReports()
            #expect(store.agents.first?.status == .unknown)
            #expect(store.resumeSession(for: terminal.id)?.lastStatus == .blocked, "Expiry doesn't erase the last known activity")
            turnID = "second"
            #expect(await event("UserPromptSubmit").ok)
            let invalidations = terminal.invalidations
            #expect(await event("Stop").ok)
            #expect(store.resumeSession(for: terminal.id)?.lastStatus == .done)
            #expect(terminal.invalidations > invalidations)
            sessionID = UUID().uuidString
            #expect(await event("SessionStart").ok)
            #expect(store.resumeSession(for: terminal.id)?.sessionID == sessionID)
            #expect(store.resumeSession(for: terminal.id)?.lastStatus == nil)
            #expect(store.agents.first?.statusDetail == "Ready")
            #expect(await event("SessionEnd").ok)
            #expect(store.resumeSession(for: terminal.id) == nil)
        }
    }

    @Test func unusedCodexLaunchIsSavedBeforeHooksAndBecomesExactHistoryOnFirstPrompt() async throws {
        let context = try #require(GusttyAgentResume.Context.capture(
            provider: .codex, arguments: ["--model", "example"], directory: "/tmp", environment: [:]))
        var saved: GusttyAgentResume?
        for restart in 0..<3 {
            let registry = GusttyTerminalRegistry(), terminal = Terminal()
            registry.register(terminal)
            let store = GusttyAgentStore(terminals: registry, now: { 100 })
            if let saved { #expect(store.prepareResume(saved, terminalID: terminal.id) != nil) }
            let registered = await store.execute(.init(command: "agents.register-codex", terminalID: terminal.id,
                                                       name: "Codex", processID: getpid(), resumeContext: context))
            let id = try #require(registered.agent?.id)
            let snapshot = try #require(store.resumeSession(for: terminal.id))
            #expect(snapshot.launchID != nil && snapshot.sessionID == nil && snapshot.lastStatus == nil)
            #expect(snapshot.arguments == ["--model", "example"] && terminal.invalidations > 0)
            if let saved { #expect(snapshot == saved) }
            saved = try JSONDecoder().decode(GusttyAgentResume.self, from: JSONEncoder().encode(snapshot))
            let sessionID = UUID().uuidString
            if restart > 0 {
                #expect(await store.execute(.init(command: "agents.codex-event", agentID: id,
                    codexEvent: .init(name: "SessionStart", sessionID: sessionID, source: "startup", emittedAt: 98))).ok)
                #expect(store.resumeSession(for: terminal.id) == saved, "Startup alone need not create provider history")
            }
            if restart == 2 {
                let invalidations = terminal.invalidations
                #expect(await store.execute(.init(command: "agents.codex-event", agentID: id,
                    codexEvent: .init(name: "UserPromptSubmit", sessionID: sessionID, turnID: "first", emittedAt: 99))).ok)
                let active = try #require(store.resumeSession(for: terminal.id))
                #expect(active.launchID == nil && active.sessionID == sessionID && active.lastStatus == .working)
                #expect(active.arguments == ["--model", "example", "resume", sessionID])
                #expect(terminal.invalidations > invalidations)
            }
            #expect(terminal.focusCount == 0 && store.toasts.isEmpty)
        }
    }

    @Test func unusedLaunchEndsCleanlyAndSelectingExistingHistoryDoesNotRestartItBlank() async throws {
        let context = try #require(GusttyAgentResume.Context.capture(
            provider: .codex, arguments: [], directory: "/tmp", environment: [:]))
        for action in ["remove", "SessionEnd", "resume", "fork", "select"] {
            let registry = GusttyTerminalRegistry(), terminal = Terminal()
            registry.register(terminal)
            let store = GusttyAgentStore(terminals: registry, now: { 100 })
            let registered = await store.execute(.init(command: "agents.register-codex", terminalID: terminal.id,
                                                       name: "Codex", processID: getpid(), resumeContext: context))
            let id = try #require(registered.agent?.id), sessionID = UUID().uuidString
            #expect(store.resumeSession(for: terminal.id)?.launchID != nil)
            if action == "remove" {
                #expect(await store.execute(.init(command: "agents.remove", agentID: id)).ok)
                #expect(store.resumeSession(for: terminal.id) == nil)
                continue
            }
            #expect(await store.execute(.init(command: "agents.codex-event", agentID: id,
                codexEvent: .init(name: "SessionStart", sessionID: sessionID, source: action, emittedAt: 98))).ok)
            if action == "SessionEnd" {
                #expect(await store.execute(.init(command: "agents.codex-event", agentID: id,
                    codexEvent: .init(name: "SessionEnd", sessionID: sessionID, emittedAt: 99))).ok)
                #expect(store.resumeSession(for: terminal.id) == nil)
            } else {
                #expect(store.resumeSession(for: terminal.id)?.arguments == ["resume", sessionID])
                #expect(store.resumeSession(for: terminal.id)?.launchID == nil)
            }
        }
    }

    @Test func resumedCodexWithoutHooksSavesItsSelectedHistoryAndLaterHooksRemainAuthoritative() async throws {
        for waitForDiscovery in [false, true] {
            let home = FileManager.default.temporaryDirectory.appendingPathComponent("gustty-selected-\(UUID())")
            let sessions = home.appendingPathComponent("sessions/2026/11/15")
            try FileManager.default.createDirectory(at: sessions, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: home) }
            let registry = GusttyTerminalRegistry(), terminal = Terminal()
            registry.register(terminal)
            let store = GusttyAgentStore(terminals: registry, now: { 100 })
            let context = try #require(GusttyAgentResume.Context.capture(
                provider: .codex, arguments: ["resume", "--last"], directory: "/tmp",
                environment: ["CODEX_HOME": home.path]))
            let registered = await store.execute(.init(command: "agents.register-codex", terminalID: terminal.id,
                                                       name: "Codex", processID: getpid(), resumeContext: context))
            let agent = try #require(registered.agent)
            #expect(store.resumeSession(for: terminal.id) == nil)
            let selected = UUID().uuidString.lowercased()
            let file = sessions.appendingPathComponent("rollout-2026-11-15T12-00-00-\(selected).jsonl")
            try Data().write(to: file)
            let writer = try FileHandle(forWritingTo: file)
            defer { try? writer.close() }
            if waitForDiscovery {
                // Startup invalidation must happen without a hook or save query.
                for _ in 0..<200 where terminal.invalidations == 0 { try await Task.sleep(for: .milliseconds(10)) }
                #expect(terminal.invalidations > 0)
            }
            // The other branch exercises a quit racing the background probe.
            let saved = try #require(store.resumeSession(for: terminal.id))
            #expect(saved.sessionID == selected && saved.arguments == ["resume", selected])
            #expect(saved.launchID == nil && saved.lastStatus == nil)
            #expect(store.agents.first?.status == .unknown && store.toasts.isEmpty && terminal.focusCount == 0)
            let reported = UUID().uuidString
            #expect(await store.execute(.init(command: "agents.codex-event", agentID: agent.id,
                codexEvent: .init(name: "UserPromptSubmit", sessionID: reported, turnID: "new", emittedAt: 99))).ok)
            #expect(store.resumeSession(for: terminal.id)?.sessionID == reported)
            #expect(await store.execute(.init(command: "agents.codex-event", agentID: agent.id,
                codexEvent: .init(name: "SessionEnd", sessionID: reported, emittedAt: 100))).ok)
            #expect(store.resumeSession(for: terminal.id) == nil, "An open handle must not revive a session that ended")
        }
    }

    @Test func explicitReportsAndQueriesPreserveIdentityAndFocus() async throws {
        let registry = GusttyTerminalRegistry(), terminal = Terminal()
        registry.register(terminal)
        let store = GusttyAgentStore(terminals: registry)
        let agent = try await add(store, terminal, name: " Demo ")
        #expect(agent.name == "Demo" && agent.source == "fixture" && agent.status == .unknown)
        for status in GusttyAgentStatus.allCases {
            let reported = await store.execute(.init(command: "agents.report", agentID: agent.id, status: status.rawValue))
            #expect(reported.agent?.status == status)
            #expect(reported.agent?.id == agent.id && reported.agent?.terminalID == terminal.id)
            let inspected = await store.execute(.init(command: "agents.inspect", agentID: agent.id))
            let listed = await store.execute(.init(command: "agents.list"))
            #expect(inspected.agent == reported.agent && listed.agents == [reported.agent!])
        }
        #expect(terminal.focusCount == 0)
    }

    @Test func distinctAgentsFocusOnlyTheirBoundTerminalAndReportFailure() async throws {
        let registry = GusttyTerminalRegistry(), first = Terminal(), second = Terminal()
        [first, second].forEach { registry.register($0) }
        let store = GusttyAgentStore(terminals: registry)
        let a = try await add(store, first), b = try await add(store, second)
        #expect(a.id != b.id && a.windowID != b.windowID)
        let result = await store.execute(.init(command: "agents.focus", agentID: b.id))
        #expect(result.ok && result.terminal?.id == second.id && result.agent?.id == b.id)
        #expect(first.focusCount == 0 && second.focusCount == 1)
        first.focusSucceeds = false
        let failed = await store.execute(.init(command: "agents.focus", agentID: a.id))
        #expect(failed.error?.code == "focus_failed")
        #expect(store.agents.first?.status == .unknown)
    }

    @Test func duplicateOrInvalidRegistrationDoesNotReplaceAnAgent() async throws {
        let registry = GusttyTerminalRegistry(), terminal = Terminal(), quick = Terminal()
        quick.windowID = nil
        [terminal, quick].forEach { registry.register($0) }
        let store = GusttyAgentStore(terminals: registry)
        let agent = try await add(store, terminal)
        let duplicate = await store.execute(.init(command: "agents.add-fixture", terminalID: terminal.id, name: "Other"))
        #expect(duplicate.error?.code == "agent_exists")
        let unsupported = await store.execute(.init(command: "agents.add-fixture", terminalID: quick.id, name: "Quick"))
        #expect(unsupported.error?.code == "terminal_without_window")
        let missing = await store.execute(.init(command: "agents.add-fixture", terminalID: UUID(), name: "Missing"))
        #expect(missing.error?.code == "terminal_not_found")
        for name in ["", "  ", "Bad\nName", String(repeating: "x", count: 81)] {
            let result = await store.execute(.init(command: "agents.add-fixture", terminalID: terminal.id, name: name))
            #expect(result.error?.code == "invalid_name")
        }
        #expect(store.agents == [agent] && terminal.focusCount == 0)
    }

    @Test func invalidReportsAndForeignFieldsDoNotMutateOrFocus() async throws {
        let registry = GusttyTerminalRegistry(), terminal = Terminal()
        registry.register(terminal)
        let store = GusttyAgentStore(terminals: registry)
        let agent = try await add(store, terminal)
        for request in [GusttyControlRequest(version: 2, command: "agents.focus", agentID: agent.id),
                        .init(command: "agents.report", agentID: agent.id, status: "invalid"),
                        .init(command: "agents.report", agentID: agent.id),
                        .init(command: "agents.report", agentID: UUID(), status: "working"),
                        .init(command: "agents.list", agentID: agent.id),
                        .init(command: "agents.focus", windowID: UUID(), agentID: agent.id),
                        .init(command: "agents.focus", terminalID: terminal.id, agentID: agent.id),
                        .init(command: "agents.focus", agentID: agent.id, status: "done"),
                        .init(command: "agents.launch", agentID: agent.id)] {
            let result = await store.execute(request)
            #expect(!result.ok)
        }
        let foreign = await registry.execute(.init(command: "focus", terminalID: terminal.id, agentID: agent.id))
        #expect(foreign.error?.code == "invalid_request")
        #expect(store.agents == [agent] && terminal.focusCount == 0)
    }

    @Test func closingTerminalPublishesRemovalWithoutAQueryAndRejectsLateReports() async throws {
        let registry = GusttyTerminalRegistry(), terminal = Terminal()
        registry.register(terminal)
        let store = GusttyAgentStore(terminals: registry)
        let agent = try await add(store, terminal)
        // The undo manager may retain a live surface, but registry removal wins.
        let removed = XCTestExpectation(description: "Removed from overview")
        let observation = store.$agents.dropFirst().sink { if $0.isEmpty { removed.fulfill() } }
        registry.remove(terminal.id, ownerID: terminal.ownerID)
        let waited = await XCTWaiter.fulfillment(of: [removed], timeout: 2)
        #expect(waited == .completed)
        withExtendedLifetime(observation) {}
        #expect(store.agents.isEmpty)
        let late = await store.execute(.init(command: "agents.report", agentID: agent.id, status: "done"))
        #expect(late.error?.code == "agent_not_found" && terminal.focusCount == 0)
    }

    @Test func movingAndTemporarilyDetachedTerminalsRetainAgentIdentity() async throws {
        let registry = GusttyTerminalRegistry(), old = Terminal()
        registry.register(old)
        let store = GusttyAgentStore(terminals: registry)
        let agent = try await add(store, old)
        old.attached = false
        let detached = await store.execute(.init(command: "agents.list"))
        #expect(detached.agents == [agent])
        let moved = Terminal(id: old.id)
        registry.register(moved)
        registry.removeAll(ownerID: old.ownerID)
        let result = await store.execute(.init(command: "agents.inspect", agentID: agent.id))
        #expect(result.agent?.id == agent.id && result.agent?.tabID == moved.ownerID)
        #expect(result.agent?.windowID == moved.windowID)
        moved.isAlive = false
        let closed = await store.execute(.init(command: "agents.list"))
        #expect(closed.agents?.isEmpty == true)
    }

    @Test func explicitRemovalLeavesTheTerminalUsable() async throws {
        let registry = GusttyTerminalRegistry(), terminal = Terminal()
        registry.register(terminal)
        let store = GusttyAgentStore(terminals: registry)
        let agent = try await add(store, terminal)
        let removed = await store.execute(.init(command: "agents.remove", agentID: agent.id))
        #expect(removed.agent == agent && store.agents.isEmpty)
        let focused = await registry.execute(.init(command: "focus", terminalID: terminal.id))
        #expect(focused.ok)
    }

    @Test func duplicateReportDoesNotPublishAnotherChange() async throws {
        let registry = GusttyTerminalRegistry(), terminal = Terminal()
        registry.register(terminal)
        let store = GusttyAgentStore(terminals: registry)
        let agent = try await add(store, terminal)
        var updates = 0
        let observation = store.$agents.dropFirst().sink { _ in updates += 1 }
        for _ in 0..<2 {
            _ = await store.execute(.init(command: "agents.report", agentID: agent.id, status: "working"))
        }
        #expect(updates == 1)
        withExtendedLifetime(observation) {}
    }

    @discardableResult
    private func report(_ store: GusttyAgentStore, _ id: UUID, _ status: GusttyAgentStatus) async -> GusttyControlResponse {
        await store.execute(.init(command: "agents.report", agentID: id, status: status.rawValue))
    }

    @Test func completionIsQuietAndOnlyActualTerminalFocusMarksItSeen() async throws {
        let registry = GusttyTerminalRegistry(), terminal = Terminal(), other = Terminal()
        [terminal, other].forEach { registry.register($0) }
        other.focused = true
        let store = GusttyAgentStore(terminals: registry)
        store.configureNotifications(.init(done: .off))
        let agent = try await add(store, terminal)
        await report(store, agent.id, .working)
        let completed = await report(store, agent.id, .done)
        #expect(completed.agent?.hasUnseenCompletion == true)
        #expect(store.toasts.isEmpty && store.attentionCount(in: agent.windowID) == 1)
        store.refreshAttention()
        let duplicate = await report(store, agent.id, .done)
        #expect(duplicate.agent?.hasUnseenCompletion == true)
        #expect(terminal.focusCount == 0 && other.focusCount == 0)

        // Native focus events must work without a CLI query or agents.focus.
        let seen = XCTestExpectation(description: "Focused completion seen")
        let observation = store.$agents.dropFirst().sink {
            if $0.first?.hasUnseenCompletion == false { seen.fulfill() }
        }
        other.focused = false
        terminal.focused = true
        registry.focusChanges.send()
        let waited = await XCTWaiter.fulfillment(of: [seen], timeout: 2)
        #expect(waited == .completed)
        withExtendedLifetime(observation) {}
        #expect(store.agents.first?.status == .done && store.attentionCount(in: agent.windowID) == 0)
        terminal.focused = false
        let late = await report(store, agent.id, .done)
        #expect(late.agent?.hasUnseenCompletion == false, "A repeated completion is not new work")
    }

    @Test func focusedCompletionAndNewWorkDoNotLeaveUnreadBadges() async throws {
        let registry = GusttyTerminalRegistry(), terminal = Terminal()
        registry.register(terminal)
        terminal.focused = true
        let store = GusttyAgentStore(terminals: registry)
        let agent = try await add(store, terminal)
        await report(store, agent.id, .working)
        let watched = await report(store, agent.id, .done)
        #expect(watched.agent?.hasUnseenCompletion == false && store.toasts.isEmpty)
        terminal.focused = false // Also represents the app becoming inactive.
        await report(store, agent.id, .working)
        let unwatched = await report(store, agent.id, .done)
        #expect(unwatched.agent?.hasUnseenCompletion == true)
        let next = await report(store, agent.id, .working)
        #expect(next.agent?.hasUnseenCompletion == false && store.attentionCount(in: agent.windowID) == 0)
        #expect(store.toasts.isEmpty && terminal.focusCount == 0)
    }

    @Test func blockedToastsDoNotRepeatAfterDismissalOrExpireUntilAnotherTransition() async throws {
        let registry = GusttyTerminalRegistry(), terminal = Terminal()
        registry.register(terminal)
        var clock: TimeInterval = 100
        let store = GusttyAgentStore(terminals: registry, now: { clock })
        store.configureNotifications(.init(needsInput: .temporary))
        let agent = try await add(store, terminal)
        await report(store, agent.id, .blocked)
        let first = try #require(store.toasts.first)
        clock = 103
        await report(store, agent.id, .blocked)
        #expect(store.toasts == [first], "Duplicate reports must not extend the deadline")
        store.dismissToast(first.id)
        await report(store, agent.id, .blocked)
        #expect(store.toasts.isEmpty && store.attentionCount(in: agent.windowID) == 1)
        await report(store, agent.id, .working)
        await report(store, agent.id, .blocked)
        let second = try #require(store.toasts.first)
        #expect(second.id != first.id)
        clock = second.expiresAt
        store.refreshAttention()
        #expect(store.toasts.isEmpty && store.agents.first?.status == .blocked)
        await report(store, agent.id, .blocked)
        #expect(store.toasts.isEmpty && terminal.focusCount == 0)
    }

    @Test func focusingOrResumingBlockedAgentClearsToastWithoutClearingItsStatus() async throws {
        let registry = GusttyTerminalRegistry(), terminal = Terminal()
        registry.register(terminal)
        let store = GusttyAgentStore(terminals: registry)
        store.configureNotifications(.init(done: .off))
        let agent = try await add(store, terminal)
        terminal.focused = true
        await report(store, agent.id, .blocked)
        #expect(store.toasts.isEmpty, "The focused terminal does not notify")
        terminal.focused = false
        await report(store, agent.id, .blocked)
        #expect(store.toasts.isEmpty, "Leaving an already-blocked agent does not notify")
        await report(store, agent.id, .working)
        await report(store, agent.id, .blocked)
        #expect(store.toasts.count == 1)
        terminal.focusSucceeds = false
        let failed = await store.execute(.init(command: "agents.focus", agentID: agent.id))
        #expect(!failed.ok && store.toasts.count == 1)
        terminal.focusSucceeds = true
        let visited = await store.execute(.init(command: "agents.focus", agentID: agent.id))
        #expect(visited.ok && store.toasts.isEmpty && store.agents.first?.status == .blocked)
        #expect(store.attentionCount(in: agent.windowID) == 1, "Looking does not answer the question")
        terminal.focused = false
        for resolved in [GusttyAgentStatus.working, .unknown, .done] {
            await report(store, agent.id, .working)
            await report(store, agent.id, .blocked)
            #expect(store.toasts.count == 1)
            await report(store, agent.id, resolved)
            #expect(store.toasts.isEmpty)
        }
    }

    @Test func toastExpiresWithoutReportsOrPollingAndKeepsBlockedBadge() async throws {
        let registry = GusttyTerminalRegistry(), terminal = Terminal()
        registry.register(terminal)
        let store = GusttyAgentStore(terminals: registry)
        store.configureNotifications(.init(needsInput: .temporary))
        let agent = try await add(store, terminal)
        await report(store, agent.id, .blocked)
        #expect(store.toasts.count == 1)
        let expired = XCTestExpectation(description: "Toast expires on its own")
        let observation = store.$toasts.dropFirst().sink { if $0.isEmpty { expired.fulfill() } }
        let waited = await XCTWaiter.fulfillment(of: [expired], timeout: 10)
        #expect(waited == .completed)
        withExtendedLifetime(observation) {}
        #expect(store.agents.first?.status == .blocked && store.attentionCount(in: agent.windowID) == 1)
        #expect(terminal.focusCount == 0)
    }

    @Test func toastBurstsAreBoundedAndRemovalClearsAttention() async throws {
        let registry = GusttyTerminalRegistry(), windowID = UUID()
        let terminals = (0..<4).map { _ in Terminal() }
        for terminal in terminals { terminal.windowID = windowID; registry.register(terminal) }
        let store = GusttyAgentStore(terminals: registry)
        var ids: [UUID] = []
        for terminal in terminals {
            let agent = try await add(store, terminal)
            ids.append(agent.id)
            await report(store, agent.id, .blocked)
        }
        #expect(store.toasts(in: windowID).map(\.agentID) == Array(ids.suffix(3)))
        #expect(store.attentionCount(in: windowID) == 4)
        _ = await store.execute(.init(command: "agents.remove", agentID: ids[1]))
        #expect(!store.toasts.contains { $0.agentID == ids[1] } && store.attentionCount(in: windowID) == 3)
        terminals[2].isAlive = false
        _ = await store.execute(.init(command: "agents.list"))
        #expect(!store.toasts.contains { $0.agentID == ids[2] } && store.attentionCount(in: windowID) == 2)
    }

    @Test func prioritySectionsPutNewArrivalsFirstAndPreserveFixedNavigation() async throws {
        let registry = GusttyTerminalRegistry(), windowID = UUID()
        let terminals = (0..<3).map { _ in Terminal() }
        let store = GusttyAgentStore(terminals: registry)
        var ids: [UUID] = []
        for terminal in terminals {
            terminal.windowID = windowID
            registry.register(terminal)
            ids.append(try await add(store, terminal).id)
        }
        func order(_ sort: GusttyAppearance.AgentSort = .priority) -> [UUID] {
            store.sections(in: windowID, sort: sort).flatMap(\.agents).map(\.id)
        }
        #expect(order() == Array(ids.reversed()), "New registrations enter Other at the top")
        for status in [GusttyAgentStatus.working, .blocked, .done, .unknown] {
            for index in [1, 0, 2] { await report(store, ids[index], status) }
            #expect(order() == [ids[2], ids[0], ids[1]])
            await report(store, ids[1], status)
            #expect(order() == [ids[2], ids[0], ids[1]], "Repeated reports do not promote a row")
            #expect(order(.fixed) == ids)
            #expect(order() == [ids[2], ids[0], ids[1]], "Changing the sort mode retains arrival history")
            #expect(store.agents.map(\.id) == ids, "CLI order stays fixed")
            #expect(store.navigationTarget(in: windowID, navigation: .next, after: terminals[0].id)?.id == ids[1])
            #expect(store.navigationTarget(in: windowID, navigation: .previous, after: terminals[0].id)?.id == ids[2])
            if status == .blocked || status == .done {
                #expect(store.navigationTarget(in: windowID, navigation: .nextAttention(sort: .priority), after: nil)?.id == ids[2])
                #expect(store.navigationTarget(in: windowID, navigation: .nextAttention(sort: .priority), after: terminals[2].id)?.id == ids[0])
            }
        }
        _ = await store.execute(.init(command: "agents.remove", agentID: ids[2]))
        #expect(order() == [ids[0], ids[1]])
        terminals[0].windowID = UUID()
        _ = await store.execute(.init(command: "agents.list"))
        #expect(order() == [ids[1]])
        terminals[0].windowID = windowID
        _ = await store.execute(.init(command: "agents.list"))
        #expect(order() == [ids[0], ids[1]], "Tab movement preserves status-group arrival history")
    }

    @Test func acknowledgedCompletionsEnterIdleAtTopWithoutReorderingRepeatedVisits() async throws {
        let registry = GusttyTerminalRegistry(), windowID = UUID()
        let terminals = (0..<3).map { _ in Terminal() }
        let store = GusttyAgentStore(terminals: registry)
        var ids: [UUID] = []
        for terminal in terminals {
            terminal.windowID = windowID
            registry.register(terminal)
            let agent = try await add(store, terminal)
            ids.append(agent.id)
            await report(store, agent.id, .done)
        }
        func idle() -> [UUID] {
            store.sections(in: windowID, sort: .priority).first { $0.id == .idle }?.agents.map(\.id) ?? []
        }
        #expect(await store.focus(ids[0]).ok)
        terminals[0].focused = false
        #expect(idle() == [ids[0]])
        terminals[2].focusSucceeds = false
        #expect(!(await store.focus(ids[2])).ok)
        #expect(idle() == [ids[0]], "Failed focus must not acknowledge or promote an agent")
        terminals[2].focusSucceeds = true
        #expect(await store.focus(ids[2]).ok)
        terminals[2].focused = false
        #expect(idle() == [ids[2], ids[0]])
        #expect(await store.focus(ids[1]).ok)
        terminals[1].focused = false
        #expect(idle() == [ids[1], ids[2], ids[0]])
        #expect(await store.focus(ids[0]).ok)
        await report(store, ids[0], .done)
        #expect(idle() == [ids[1], ids[2], ids[0]], "Already-idle visits and repeated Done reports retain their place")
        await report(store, ids[0], .working)
        await report(store, ids[0], .done)
        #expect(idle() == [ids[0], ids[1], ids[2]], "A new completion in the focused pane enters Idle at the top")
        #expect(store.agents.map(\.id) == ids)
    }

    @Test func attentionNavigationAcknowledgesOnlySuccessfulVisitsAndKeepsQuestionsEligible() async throws {
        let registry = GusttyTerminalRegistry(), current = Terminal(), done = Terminal(), blocked = Terminal()
        let windowID = try #require(current.windowID)
        for terminal in [current, done, blocked] {
            terminal.windowID = windowID
            registry.register(terminal)
        }
        current.focused = true
        let store = GusttyAgentStore(terminals: registry)
        let finished = try await add(store, done)
        let waiting = try await add(store, blocked)
        await report(store, finished.id, .done)
        await report(store, waiting.id, .blocked)
        done.focusSucceeds = false
        let failed = await store.focusAgent(in: windowID, navigation: .nextAttention(sort: .fixed), after: current.id)
        #expect(!failed.ok && store.agents.first { $0.id == finished.id }?.hasUnseenCompletion == true)
        #expect(blocked.focusCount == 0, "A failed focus must not silently visit another agent")
        done.focusSucceeds = true
        current.focused = false
        let visited = await store.focusAgent(in: windowID, navigation: .nextAttention(sort: .fixed), after: current.id)
        #expect(visited.agent?.id == finished.id && visited.agent?.hasUnseenCompletion == false)
        done.focused = false
        let question = await store.focusAgent(in: windowID, navigation: .nextAttention(sort: .priority), after: done.id)
        #expect(question.agent?.id == waiting.id && question.agent?.status == .blocked)
        let unchanged = await store.focusAgent(in: windowID, navigation: .nextAttention(sort: .priority), after: blocked.id)
        #expect(unchanged.ok && unchanged.agent == nil && blocked.focusCount == 1)
    }

    @Test func allAgentNavigationVisitsQuietPanesAndAcknowledgesOnlySuccessfulFocus() async throws {
        let registry = GusttyTerminalRegistry(), working = Terminal(), done = Terminal(), restored = Terminal()
        let windowID = try #require(working.windowID)
        for terminal in [working, done, restored] {
            terminal.windowID = windowID
            registry.register(terminal)
        }
        let store = GusttyAgentStore(terminals: registry)
        let active = try await add(store, working)
        let finished = try await add(store, done)
        let unknown = try await add(store, restored)
        await report(store, active.id, .working)
        await report(store, finished.id, .done)

        done.focusSucceeds = false
        let failed = await store.focusAgent(in: windowID, navigation: .next, after: working.id)
        #expect(!failed.ok && store.agents.first { $0.id == finished.id }?.hasUnseenCompletion == true)
        #expect(restored.focusCount == 0)
        done.focusSucceeds = true
        let visit = await store.focusAgent(in: windowID, navigation: .next, after: working.id)
        #expect(visit.agent?.id == finished.id && visit.agent?.hasUnseenCompletion == false)
        done.focused = false
        let quiet = await store.focusAgent(in: windowID, navigation: .next, after: done.id)
        #expect(quiet.agent?.id == unknown.id)
        restored.focused = false
        let wrapped = await store.focusAgent(in: windowID, navigation: .next, after: restored.id)
        #expect(wrapped.agent?.id == active.id && wrapped.agent?.status == .working)
        #expect(await store.focusAgent(in: windowID, navigation: .nextAttention(sort: .fixed), after: working.id).agent == nil)
        #expect(working.focusCount == 1, "Attention navigation still skips quiet agents")
        working.focused = false
        let previous = await store.focusAgent(in: windowID, navigation: .previous, after: working.id)
        #expect(previous.agent?.id == unknown.id, "Previous wraps from the first registered agent to the last")
        restored.focused = false
        let backToDone = await store.focusAgent(in: windowID, navigation: .previous, after: restored.id)
        #expect(backToDone.agent?.id == finished.id && backToDone.agent?.hasUnseenCompletion == false)
        for navigation in [GusttyAgentGrouping.Navigation.next, .previous] {
            let empty = await store.focusAgent(in: UUID(), navigation: navigation, after: nil)
            #expect(empty.ok && empty.agent == nil)
        }
    }

    @Test(arguments: [GusttyAgentGrouping.Navigation.next, .previous, .nextAttention(sort: .priority)])
    func agentNavigationReconcilesMovedClosedAndDetachedTerminals(navigation: GusttyAgentGrouping.Navigation) async throws {
        let registry = GusttyTerminalRegistry(), moved = Terminal(), closed = Terminal(), detached = Terminal()
        let windowID = UUID()
        for terminal in [moved, closed, detached] {
            terminal.windowID = windowID
            registry.register(terminal)
        }
        let store = GusttyAgentStore(terminals: registry)
        for terminal in [moved, closed, detached] {
            let agent = try await add(store, terminal)
            await report(store, agent.id, .blocked)
        }
        moved.windowID = UUID()
        closed.isAlive = false
        detached.attached = false
        let result = await store.focusAgent(in: windowID, navigation: navigation, after: nil)
        #expect(result.ok && result.agent == nil)
        #expect([moved, closed, detached].allSatisfy { $0.focusCount == 0 })
        detached.attached = true
        #expect(store.navigationTarget(in: windowID, navigation: navigation, after: nil)?.terminalID == detached.id)
    }

    @Test func cliAndProtocolPreserveAgentIDsAndRejectMalformedCommands() throws {
        let id = UUID()
        let create = try GusttyCLI.parse(["agents", "add-fixture", id.uuidString, "Codex demo"], environment: [:])
        #expect(create.request.terminalID == id && create.request.name == "Codex demo")
        for command in ["inspect", "focus", "remove"] {
            let invocation = try GusttyCLI.parse(["agents", command, id.uuidString], environment: [:])
            #expect(invocation.request.agentID == id && invocation.request.terminalID == nil)
        }
        let report = try GusttyCLI.parse(["agents", "report", id.uuidString, "blocked"], environment: [:])
        #expect(report.request.agentID == id && report.request.status == "blocked")
        for args in [["agents", "list", "extra"], ["agents", "add-fixture", "bad", "Name"],
                     ["agents", "report", id.uuidString, "invented"], ["agents", "focus"],
                     ["agents", "remove", "bad"], ["agents", "report", id.uuidString]] {
            #expect(throws: (any Error).self) { try GusttyCLI.parse(args, environment: [:]) }
        }
        let agent = GusttyAgentInfo(id: id, terminalID: UUID(), tabID: UUID(), windowID: UUID(),
                                    name: "Demo", source: "fixture", status: .done, hasUnseenCompletion: true)
        let data = try GusttyControlResponse(ok: true, agents: [agent]).encoded()
        #expect(try JSONDecoder().decode(GusttyControlResponse.self, from: data).agents == [agent])
    }
}
