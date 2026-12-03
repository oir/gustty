import Foundation
import Testing
@testable import Ghostty

@MainActor
struct GusttyCodexConcurrentStoreTests {
    @MainActor private final class Terminal: GusttyTerminalHandle {
        let id = UUID(), ownerID = UUID(), windowID = UUID()
        let isAlive = true
        var invalidations = 0
        var info: GusttyTerminalInfo? {
            .init(id: id, tabID: ownerID, title: "Codex", tabTitle: "Tab", workingDirectory: "/tmp/main",
                  isFocused: false, windowID: windowID)
        }
        func focus() async -> Bool { true }
        func invalidateRestoration() { invalidations += 1 }
    }

    @MainActor private final class Fixture {
        let registry = GusttyTerminalRegistry(), terminal = Terminal()
        let main = UUID().uuidString.lowercased(), side = UUID().uuidString.lowercased()
        var context = GusttyAgentResume.Context(provider: .codex, workingDirectory: "/tmp/main", options: [], configurationDirectory: nil)
        var clock: TimeInterval = 100
        lazy var store = GusttyAgentStore(terminals: registry, now: { [weak self] in self?.clock ?? 100 })
        var agentID = UUID()

        func register(restoring: Bool = false) async throws {
            registry.register(terminal)
            if restoring {
                #expect(store.prepareResume(.init(context: context, sessionID: main, lastStatus: .done), terminalID: terminal.id) != nil)
            }
            let result = await store.execute(.init(command: "agents.register-codex", terminalID: terminal.id,
                                                   name: "Codex", processID: getpid(), resumeContext: context))
            agentID = try #require(result.agent?.id)
        }

        @discardableResult
        func report(_ name: String, session: String, source: String? = nil,
                    kind: GusttyCodexEvent.ConversationKind? = nil, directory: String? = nil) async -> GusttyControlResponse {
            clock += 1
            return await store.execute(.init(command: "agents.codex-event", agentID: agentID,
                codexEvent: .init(name: name, sessionID: session, turnID: "turn", source: source,
                                  workingDirectory: directory, conversationKind: kind, emittedAt: clock)))
        }
    }

    @Test func sideHooksPreserveMainResumeIdentityDirectoryAndLastKnownStatus() async throws {
        for kind in [GusttyCodexEvent.ConversationKind.ephemeral, .side] {
            let fixture = Fixture()
            try await fixture.register()
            let store = fixture.store, main = fixture.main, side = fixture.side
            #expect(await fixture.report("SessionStart", session: main, source: "startup", kind: .persistent).ok)
            #expect(await fixture.report("UserPromptSubmit", session: main).ok)
            let original = try #require(store.resumeSession(for: fixture.terminal.id))
            #expect(original.sessionID == main && original.lastStatus == .working)
            #expect(await fixture.report("SessionStart", session: side, source: "fork", kind: kind, directory: "/tmp/side").ok)
            #expect(await fixture.report("UserPromptSubmit", session: side).ok)
            #expect(await fixture.report("PermissionRequest", session: side).ok)
            #expect(store.agents.count == 1 && store.agents.first?.status == .blocked)
            #expect(store.resumeSession(for: fixture.terminal.id) == original)
            #expect(await fixture.report("Stop", session: main).ok)
            #expect(store.agents.first?.status == .blocked)
            #expect(store.resumeSession(for: fixture.terminal.id)?.lastStatus == .done,
                    "Persist the main's activity, not the aggregated side approval")
            #expect(await fixture.report("SessionEnd", session: side).ok)
            #expect(store.agents.first?.status == .done)
            let saved = try #require(store.resumeSession(for: fixture.terminal.id))
            #expect(saved.sessionID == main && saved.context.workingDirectory == "/tmp/main")
            #expect(saved.arguments == ["resume", main])
            #expect(await fixture.report("UserPromptSubmit", session: main).ok)
            #expect(store.agents.first?.status == .working && store.toasts.isEmpty)
            _ = await store.execute(.init(command: "agents.remove", agentID: fixture.agentID))
        }
    }

    @Test func aFinishedSideTurnDoesNotNotifyDoneWhileMainIsWorking() async throws {
        let fixture = Fixture()
        try await fixture.register()
        #expect(await fixture.report("UserPromptSubmit", session: fixture.main).ok)
        #expect(await fixture.report("SessionStart", session: fixture.side, source: "fork", kind: .ephemeral).ok)
        #expect(await fixture.report("UserPromptSubmit", session: fixture.side).ok)
        #expect(await fixture.report("Stop", session: fixture.side).ok)
        #expect(fixture.store.agents.first?.status == .working)
        #expect(fixture.store.agents.first?.hasUnseenCompletion == false && fixture.store.toasts.isEmpty)
        #expect(await fixture.report("Stop", session: fixture.main).ok)
        let toastID = try #require(fixture.store.toasts.first?.id)
        #expect(fixture.store.toasts.count == 1 && fixture.store.agents.first?.hasUnseenCompletion == true)
        #expect(await fixture.report("SessionEnd", session: fixture.side).ok)
        #expect(fixture.store.toasts.count == 1 && fixture.store.toasts.first?.id == toastID)
        _ = await fixture.store.execute(.init(command: "agents.remove", agentID: fixture.agentID))
    }

    @Test func sideCanBeFirstAfterRestoreAndOrdinaryForkCanStillSelectNewHistory() async throws {
        let fixture = Fixture()
        try await fixture.register(restoring: true)
        #expect(await fixture.report("SessionStart", session: fixture.side, source: "fork", kind: .side).ok)
        #expect(await fixture.report("UserPromptSubmit", session: fixture.side).ok)
        #expect(fixture.store.resumeSession(for: fixture.terminal.id)?.sessionID == fixture.main)
        #expect(await fixture.report("SessionEnd", session: fixture.side).ok)
        #expect(fixture.store.resumeSession(for: fixture.terminal.id)?.sessionID == fixture.main)
        let fork = UUID().uuidString
        #expect(await fixture.report("SessionStart", session: fork, source: "fork", kind: .persistent, directory: "/tmp/fork").ok)
        let saved = try #require(fixture.store.resumeSession(for: fixture.terminal.id))
        #expect(saved.sessionID == fork && saved.context.workingDirectory == "/tmp/fork" && saved.lastStatus == nil)
        #expect(await fixture.report("SessionEnd", session: fixture.main).ok)
        #expect(fixture.store.resumeSession(for: fixture.terminal.id) == saved)
        _ = await fixture.store.execute(.init(command: "agents.remove", agentID: fixture.agentID))
    }

    @Test func ephemeralRootNeverCreatesAnUnresumableSavedReference() async throws {
        let fixture = Fixture()
        try await fixture.register()
        #expect(await fixture.report("SessionStart", session: fixture.main, source: "startup", kind: .ephemeral).ok)
        #expect(await fixture.report("UserPromptSubmit", session: fixture.main).ok)
        #expect(fixture.store.agents.first?.status == .working)
        #expect(fixture.store.resumeSession(for: fixture.terminal.id) == nil)
        _ = await fixture.store.execute(.init(command: "agents.remove", agentID: fixture.agentID))
    }

    @Test func restoredMainSurvivesUnclassifiedForkPromptsAndLaterClassification() async throws {
        for kind in [GusttyCodexEvent.ConversationKind.side, .ephemeral] {
            let fixture = Fixture()
            try await fixture.register(restoring: true)
            let saved = try #require(fixture.store.resumeSession(for: fixture.terminal.id))
            #expect(await fixture.report("SessionStart", session: fixture.side, source: "fork", directory: "/tmp/side").ok)
            #expect(await fixture.report("UserPromptSubmit", session: fixture.side, directory: "/tmp/side").ok)
            #expect(fixture.store.resumeSession(for: fixture.terminal.id) == saved)
            #expect(await fixture.report("UserPromptSubmit", session: fixture.side, kind: kind, directory: "/tmp/side").ok)
            #expect(fixture.store.resumeSession(for: fixture.terminal.id) == saved)
            _ = await fixture.store.execute(.init(command: "agents.remove", agentID: fixture.agentID))
        }
    }

    @Test func lateClassificationRestoresThePreviousMainReference() async throws {
        for kind in [GusttyCodexEvent.ConversationKind.side, .ephemeral] {
            let fixture = Fixture()
            try await fixture.register(restoring: true)
            let saved = try #require(fixture.store.resumeSession(for: fixture.terminal.id))
            // Legacy hooks can omit SessionStart entirely. Initially this looks
            // like the user selected different history in the resume picker.
            #expect(await fixture.report("UserPromptSubmit", session: fixture.side, directory: "/tmp/side").ok)
            #expect(fixture.store.resumeSession(for: fixture.terminal.id)?.sessionID == fixture.side)
            fixture.clock += 40
            let invalidations = fixture.terminal.invalidations
            #expect(await fixture.report("UserPromptSubmit", session: fixture.side, kind: kind, directory: "/tmp/side").ok)
            #expect(fixture.store.resumeSession(for: fixture.terminal.id) == saved)
            #expect(fixture.terminal.invalidations > invalidations)
            #expect(await fixture.report("SessionEnd", session: fixture.side).ok)
            #expect(fixture.store.resumeSession(for: fixture.terminal.id) == saved)
            _ = await fixture.store.execute(.init(command: "agents.remove", agentID: fixture.agentID))
        }
    }

    @Test func nullMetadataCannotDiscardVerifiedPersistentHistory() async throws {
        let fixture = Fixture()
        try await fixture.register()
        #expect(await fixture.report("SessionStart", session: fixture.main, source: "startup", kind: .persistent).ok)
        #expect(await fixture.report("UserPromptSubmit", session: fixture.main, kind: .ephemeral).ok)
        let saved = try #require(fixture.store.resumeSession(for: fixture.terminal.id))
        #expect(await fixture.report("PreModelRequest", session: fixture.main, kind: .ephemeral).ok)
        #expect(fixture.store.resumeSession(for: fixture.terminal.id) == saved)
        _ = await fixture.store.execute(.init(command: "agents.remove", agentID: fixture.agentID))
    }

    @Test func aNewSideCompletionNotifiesButOldSideDoneDoesNotReappearAfterClearOrEnd() async throws {
        let fixture = Fixture()
        try await fixture.register()
        #expect(await fixture.report("UserPromptSubmit", session: fixture.main).ok)
        #expect(await fixture.report("Interrupt", session: fixture.main).ok)
        #expect(await fixture.report("UserPromptSubmit", session: fixture.side, kind: .side).ok)
        #expect(await fixture.report("Stop", session: fixture.side).ok)
        #expect(fixture.store.toasts.count == 1 && fixture.store.toasts.first?.status == .done)
        #expect(fixture.store.agents.first?.hasUnseenCompletion == true)
        let next = UUID().uuidString
        #expect(await fixture.report("SessionStart", session: next, source: "clear", kind: .persistent).ok)
        #expect(fixture.store.agents.first?.statusDetail == "Ready" && fixture.store.toasts.isEmpty)
        #expect(fixture.store.agents.first?.hasUnseenCompletion == false)
        #expect(await fixture.report("SessionStart", session: fixture.side, source: "compact", kind: .side).ok)
        #expect(fixture.store.agents.first?.statusDetail == "Ready" && fixture.store.toasts.isEmpty)
        #expect(await fixture.report("SessionEnd", session: next).ok)
        #expect(fixture.store.agents.first?.statusDetail == "Session ended" && fixture.store.toasts.isEmpty)
        #expect(fixture.store.agents.first?.hasUnseenCompletion == false)
        _ = await fixture.store.execute(.init(command: "agents.remove", agentID: fixture.agentID))
    }

    @Test func discoverySkipsAKnownSideRolloutAndContinuesLookingForTheMain() async throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("gustty-side-discovery-\(UUID())")
        let sessions = home.appendingPathComponent(".codex/sessions")
        try FileManager.default.createDirectory(at: sessions, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: home) }
        let fixture = Fixture()
        fixture.context = try #require(GusttyAgentResume.Context.capture(provider: .codex, arguments: ["resume", "--last"],
            directory: "/tmp/main", environment: ["CODEX_HOME": "", "HOME": home.path]))
        try await fixture.register()
        #expect(await fixture.report("SessionStart", session: fixture.side, source: "fork", kind: .side).ok)
        #expect(await fixture.report("UserPromptSubmit", session: fixture.side).ok)
        #expect(await fixture.report("PermissionRequest", session: fixture.side).ok)
        let sideFile = sessions.appendingPathComponent("rollout-test-\(fixture.side).jsonl")
        try Data().write(to: sideFile)
        let sideWriter = try FileHandle(forWritingTo: sideFile)
        defer { try? sideWriter.close() }
        #expect(fixture.store.resumeSession(for: fixture.terminal.id) == nil, "A synchronous save must reject the known side")
        try await Task.sleep(for: .milliseconds(600))
        #expect(fixture.store.agents.first?.status == .blocked && fixture.store.resumeSession(for: fixture.terminal.id) == nil)
        try sideWriter.close()
        let mainFile = sessions.appendingPathComponent("rollout-test-\(fixture.main).jsonl")
        try Data().write(to: mainFile)
        let mainWriter = try FileHandle(forWritingTo: mainFile)
        defer { try? mainWriter.close() }
        let invalidations = fixture.terminal.invalidations
        for _ in 0..<250 where fixture.terminal.invalidations == invalidations { try await Task.sleep(for: .milliseconds(10)) }
        #expect(fixture.terminal.invalidations > invalidations, "Background discovery must still be polling after rejecting the side")
        let saved = try #require(fixture.store.resumeSession(for: fixture.terminal.id))
        #expect(saved.sessionID == fixture.main && saved.context.configurationDirectory == home.appendingPathComponent(".codex").path)
        #expect(fixture.store.agents.first?.status == .blocked)
        #expect(await fixture.report("PreModelRequest", session: fixture.side).ok)
        #expect(fixture.store.agents.first?.status == .working)
        _ = await fixture.store.execute(.init(command: "agents.remove", agentID: fixture.agentID))
    }
}
