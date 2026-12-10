import AppKit
import Combine
import Foundation
import Testing
import UserNotifications
@testable import Ghostty

@MainActor
struct GusttyAgentNotificationTests {
    private final class Client: GusttyNotificationClient {
        var allowed = true
        var authorizations = 0
        var authorizationOptions: [UNAuthorizationOptions] = []
        var requests: [UNNotificationRequest] = []
        var removed: [String] = []
        var permission: CheckedContinuation<Bool, Never>?
        var delivery: CheckedContinuation<Void, Never>?
        var waitForPermission = false
        var waitForDelivery = false
        func authorize(options: UNAuthorizationOptions) async throws -> Bool {
            authorizations += 1
            authorizationOptions.append(options)
            if waitForPermission { return await withCheckedContinuation { permission = $0 } }
            return allowed
        }
        func deliver(_ request: UNNotificationRequest) async throws {
            requests.append(request)
            if waitForDelivery { await withCheckedContinuation { delivery = $0 } }
        }
        func remove(_ identifiers: [String]) { removed += identifiers }
    }

    private final class Terminal: GusttyTerminalHandle {
        let id = UUID(), ownerID = UUID()
        var windowID: UUID? = UUID()
        var isAlive = true
        var focused = false
        var focusCount = 0
        var title = "Review changes | project"
        var info: GusttyTerminalInfo? {
            guard isAlive else { return nil }
            return .init(id: id, tabID: ownerID, title: title, tabTitle: "Other tab",
                         workingDirectory: "/tmp/project", isFocused: focused, windowID: windowID)
        }
        func focus() async -> Bool { focusCount += 1; focused = true; return true }
    }

    @MainActor private final class Fixture {
        let registry = GusttyTerminalRegistry(), terminal = Terminal(), client = Client()
        let notifications: GusttyNotifications
        var foreground = false
        var clock: TimeInterval = 100
        lazy var store = GusttyAgentStore(terminals: registry, now: { [weak self] in self?.clock ?? 100 }, notifications: notifications,
                                           isForegroundWindow: { [weak self] _ in self?.foreground == true })
        // Quiet fixtures exercise explicit opt-out; default-behavior coverage
        // passes unmodified settings below.
        init(settings: GusttyAgentNotificationSettings = .init(needsInputSound: .off, doneSound: .off)) {
            notifications = .init(client: client)
            registry.register(terminal)
            store.configureNotifications(settings)
        }
        func add() async throws -> UUID {
            try #require(await store.execute(.register(.init(terminalID: terminal.id, name: "Codex", launch: .fixture))).agent?.id)
        }
        func addProvider(_ provider: GusttyAgentResume.Provider) async throws -> UUID {
            let registration = GusttyControlCommand.Agent.Registration(terminalID: terminal.id, name: provider.rawValue,
                launch: .provider(provider, process: getpid(), resume: nil))
            return try #require(await store.execute(.register(registration)).agent?.id)
        }
        func hook(_ id: UUID, provider: GusttyAgentResume.Provider, name: String, turn: String = "turn") async -> GusttyControlResponse {
            if provider == .codex {
                return await store.execute(.codexEvent(id, .init(name: name, sessionID: "session", turnID: turn, emittedAt: clock)))
            }
            return await store.execute(.claudeEvent(id, .init(name: name, sessionID: "session", promptID: turn, emittedAt: clock)))
        }
        func report(_ id: UUID, _ status: GusttyAgentStatus) async {
            _ = await store.execute(.report(id, status))
        }
        func codex(_ id: UUID, _ session: String, _ name: String, tool: String? = nil, outcome: String? = nil) async {
            clock += 1
            #expect(await store.execute(.codexEvent(id, .init(name: name, sessionID: session, turnID: "turn",
                toolName: tool, toolID: "tool", outcome: outcome, source: session == "main" ? "startup" : "fork",
                conversationKind: session == "main" ? .persistent : .side, emittedAt: clock))).ok)
        }
        func settle() async throws { try await Task.sleep(for: .milliseconds(30)) }
    }

    @Test func mainApprovalNotifiesWhileSideQuestionAlreadyHasTheRowBlocked() async throws {
        for foreground in [true, false] {
            let f = Fixture(), agent = try await f.addProvider(.codex)
            f.foreground = foreground
            await f.codex(agent, "main", "UserPromptSubmit")
            await f.codex(agent, "side", "SessionStart")
            await f.codex(agent, "side", "UserPromptSubmit")
            await f.codex(agent, "side", "PostToolUse", tool: "request_user_input_async")
            await f.codex(agent, "side", "Stop")
            try await f.settle()
            let oldToast = f.store.toasts.first?.id, oldNative = f.client.requests.first?.identifier
            #expect(f.store.agents.first?.status == .blocked)
            if foreground { #expect(oldToast != nil) } else { #expect(oldNative != nil) }

            await f.codex(agent, "main", "PermissionRequest")
            try await f.settle()
            #expect(f.store.agents.first?.status == .blocked)
            if foreground {
                #expect(f.store.toasts.count == 1 && f.store.toasts.first?.id != oldToast)
                f.store.dismissToast(try #require(f.store.toasts.first?.id))
            } else {
                let oldIdentifier = try #require(oldNative)
                #expect(f.client.requests.count == 2 && f.client.removed.contains(oldIdentifier))
                await f.store.respondToNativeNotification(try #require(f.client.requests.last?.identifier),
                                                         action: UNNotificationDismissActionIdentifier)
            }
            await f.codex(agent, "main", "PermissionRequest")
            await f.codex(agent, "side", "PostToolUse", tool: "request_user_input_async")
            f.store.refreshReports()
            try await f.settle()
            #expect(f.store.toasts.isEmpty && f.client.requests.count == (foreground ? 0 : 2),
                    "Duplicate waits and polling must not re-alert after dismissal")
            await f.codex(agent, "main", "PreModelRequest")
            try await f.settle()
            #expect(f.store.toasts.isEmpty && f.client.requests.count == (foreground ? 0 : 2),
                    "Falling back to an older side question isn't a new request")
            await f.codex(agent, "main", "PermissionRequest")
            try await f.settle()
            #expect(f.store.toasts.count == (foreground ? 1 : 0) && f.client.requests.count == (foreground ? 0 : 3))
            _ = await f.store.execute(.remove(agent))
        }
    }

    @Test func sideCompletionDoesNotNotifyWhileMainRequestHasFailed() async throws {
        for foreground in [true, false] {
            let f = Fixture(), agent = try await f.addProvider(.codex)
            f.foreground = foreground
            await f.codex(agent, "main", "UserPromptSubmit")
            await f.codex(agent, "side", "SessionStart")
            await f.codex(agent, "side", "UserPromptSubmit")
            await f.codex(agent, "main", "PostModelRequest", outcome: "failed")
            await f.codex(agent, "side", "Stop")
            try await f.settle()
            #expect(f.store.agents.first?.status == .unknown)
            #expect(f.store.agents.first?.statusDetail == "Model request did not complete")
            #expect(f.store.agents.first?.hasUnseenCompletion == false)
            #expect(f.store.toasts.isEmpty && f.client.requests.isEmpty)

            await f.codex(agent, "main", "PreModelRequest")
            await f.codex(agent, "main", "Stop")
            try await f.settle()
            #expect(f.store.agents.first?.status == .done && f.store.agents.first?.hasUnseenCompletion == true)
            #expect(f.store.toasts.count == (foreground ? 1 : 0) && f.client.requests.count == (foreground ? 0 : 1))
            _ = await f.store.execute(.remove(agent))
        }
    }

    @Test func expiringSideWaitIsSilentAndLaterMainCompletionStillNotifies() async throws {
        for foreground in [true, false] {
            let f = Fixture(), agent = try await f.addProvider(.codex)
            f.foreground = foreground
            await f.codex(agent, "main", "UserPromptSubmit")
            await f.codex(agent, "side", "SessionStart")
            await f.codex(agent, "side", "UserPromptSubmit")
            await f.codex(agent, "side", "PostToolUse", tool: "request_user_input_async")
            await f.codex(agent, "side", "Stop")
            await f.codex(agent, "main", "Stop")
            try await f.settle()
            #expect(f.store.agents.first?.status == .blocked)
            let requests = f.client.requests.count
            f.clock += 300
            f.store.refreshReports()
            try await f.settle()
            #expect(f.store.agents.first?.status == .done && f.store.agents.first?.hasUnseenCompletion == false)
            #expect(f.store.toasts.isEmpty && f.client.requests.count == requests,
                    "A secondary timeout isn't a provider completion event")
            await f.codex(agent, "main", "UserPromptSubmit")
            await f.codex(agent, "main", "Stop")
            try await f.settle()
            #expect(f.store.agents.first?.hasUnseenCompletion == true)
            #expect(f.store.toasts.count == (foreground ? 1 : 0) && f.client.requests.count == requests + (foreground ? 0 : 1))
            _ = await f.store.execute(.remove(agent))
        }
    }

    @Test func focusedNewConversationWaitDoesNotNotifyWhenFocusLaterLeaves() async throws {
        let f = Fixture(), agent = try await f.addProvider(.codex)
        await f.codex(agent, "main", "UserPromptSubmit")
        await f.codex(agent, "side", "SessionStart")
        await f.codex(agent, "side", "UserPromptSubmit")
        await f.codex(agent, "side", "PermissionRequest")
        try await f.settle()
        #expect(f.client.requests.count == 1)
        f.terminal.focused = true
        await f.codex(agent, "main", "PermissionRequest")
        try await f.settle()
        #expect(f.client.requests.count == 1 && f.store.toasts.isEmpty)
        f.terminal.focused = false
        f.store.refreshAttention()
        f.store.refreshReports()
        await f.codex(agent, "main", "PermissionRequest")
        try await f.settle()
        #expect(f.client.requests.count == 1 && f.store.toasts.isEmpty)
        _ = await f.store.execute(.remove(agent))
    }

    @Test func defaultNotificationsKeepNeedsInputPersistentAndCompletionTemporaryWithTink() async throws {
        let f = Fixture(settings: .init()), agent = try await f.add()
        let tink = UNNotificationSound(named: .init(rawValue: "Tink"))
        #expect(NSSound(named: "Tink") != nil, "Tink is supplied by macOS")
        #expect(Bundle.main.url(forResource: "Tink", withExtension: "aiff") == nil, "Do not bundle Apple's audio")
        f.foreground = true
        f.terminal.focused = true
        await f.report(agent, .blocked)
        #expect(f.store.toasts.isEmpty && f.client.requests.isEmpty)
        f.terminal.focused = false
        await f.report(agent, .working)
        await f.report(agent, .blocked)
        try await f.settle()
        let cue = try #require(f.client.requests.first)
        #expect(f.store.toasts.count == 1 && f.client.requests.count == 1)
        #expect(cue.content.sound != nil && cue.content.body.isEmpty)
        #expect(f.store.nativePresentationOptions(for: cue.identifier) == [.sound])
        f.clock = try #require(f.store.toasts.first).expiresAt + 1
        f.store.refreshAttention()
        #expect(f.store.toasts.count == 1, "Needs input remains visible past the temporary deadline")
        await f.report(agent, .working)
        f.foreground = false
        await f.report(agent, .blocked)
        try await f.settle()
        let native = try #require(f.client.requests.last)
        #expect(f.store.toasts.isEmpty && f.client.requests.count == 2)
        #expect(native.content.sound != nil && native.content.body == "Needs input")
        #expect(f.terminal.focusCount == 0)
        await f.report(agent, .done)
        try await f.settle()
        #expect(f.store.agents.first?.hasUnseenCompletion == true)
        let completion = try #require(f.client.requests.last)
        #expect(f.store.toasts.isEmpty && f.client.requests.count == 3)
        #expect(completion.content.body == "Done" && completion.content.sound == tink)
        #expect(f.store.nativePresentationOptions(for: completion.identifier) == [.banner, .list, .sound])
        await f.report(agent, .working)
        f.foreground = true
        await f.report(agent, .done)
        let toast = try #require(f.store.toasts.first)
        try await f.settle()
        let doneCue = try #require(f.client.requests.last)
        #expect(f.client.requests.count == 4 && doneCue.content.sound == tink && doneCue.content.body.isEmpty)
        #expect(f.store.nativePresentationOptions(for: doneCue.identifier) == [.sound])
        #expect(toast.status == .done)
        f.clock = toast.expiresAt
        f.store.refreshAttention()
        #expect(f.store.toasts.isEmpty && f.client.requests.count == 4)
        #expect(f.store.agents.first?.hasUnseenCompletion == true && f.terminal.focusCount == 0)
    }

    @Test func notificationIsSilentUsesSessionIdentityAndNeverReplaysAsAToast() async throws {
        let f = Fixture(), agent = try await f.add()
        await f.report(agent, .blocked)
        try await f.settle()
        let request = try #require(f.client.requests.first)
        #expect(request.content.title == "Review changes")
        #expect(request.content.subtitle == "project" && request.content.body == "Needs input")
        #expect(request.content.sound == nil && request.content.badge == nil && request.trigger == nil)
        #expect(request.content.categoryIdentifier == GusttyNotifications.Source.agent.category)
        #expect(f.store.nativePresentationOptions(for: request.identifier) == [.banner, .list])
        f.foreground = true
        f.store.refreshAttention()
        await f.report(agent, .blocked)
        #expect(f.store.toasts.isEmpty && f.client.requests.count == 1)
        #expect(f.store.nativePresentationOptions(for: request.identifier).isEmpty)
        f.foreground = false
        await f.store.respondToNativeNotification(request.identifier, action: UNNotificationDismissActionIdentifier)
        await f.report(agent, .blocked)
        #expect(f.notifications.ownerID(for: request.identifier) == nil)
        #expect(f.store.agents.first?.status == .blocked && f.client.requests.count == 1)
    }

    @Test func clickingVisitsOnlyTheLiveAgentAndOldClicksCannotTargetANewerRequest() async throws {
        let f = Fixture(), agent = try await f.add()
        await f.report(agent, .blocked)
        try await f.settle()
        let first = try #require(f.client.requests.first)
        await f.store.respondToNativeNotification(first.identifier, action: UNNotificationDefaultActionIdentifier)
        #expect(f.terminal.focusCount == 1 && f.client.removed.contains(first.identifier))
        #expect(f.store.agents.first?.status == .blocked)
        f.terminal.focused = false
        await f.report(agent, .working)
        await f.report(agent, .blocked)
        try await f.settle()
        let second = try #require(f.client.requests.last)
        #expect(first.identifier != second.identifier)
        await f.store.respondToNativeNotification(first.identifier, action: GusttyNotifications.Source.agent.showAction)
        #expect(f.terminal.focusCount == 1 && f.notifications.ownerID(for: second.identifier) == agent)
        await f.store.respondToNativeNotification(second.identifier, action: GusttyNotifications.Source.agent.showAction)
        #expect(f.terminal.focusCount == 2)
    }

    @Test func resolutionRemovalAndNativeTerminalFocusWithdrawNotifications() async throws {
        for end in ["working", "done", "unknown", "focus", "remove", "exit"] {
            let f = Fixture(), agent = try await f.add()
            await f.report(agent, .blocked)
            try await f.settle()
            let request = try #require(f.client.requests.first)
            switch end {
            case "focus": f.terminal.focused = true; f.registry.focusChanges.send()
            case "remove": _ = await f.store.execute(.remove(agent))
            case "exit": f.terminal.isAlive = false; f.registry.changes.send()
            default: await f.report(agent, GusttyAgentStatus(rawValue: end)!)
            }
            try await f.settle()
            #expect(f.client.removed.contains(request.identifier))
            #expect(f.notifications.ownerID(for: request.identifier) == nil)
        }
    }

    @Test func deniedPermissionDoesNotChangeStatusStealFocusOrRetryTheSameRequest() async throws {
        let f = Fixture(), agent = try await f.add()
        f.client.allowed = false
        await f.report(agent, .blocked)
        try await f.settle()
        await f.report(agent, .blocked)
        #expect(f.client.authorizations == 1 && f.client.requests.isEmpty && f.store.toasts.isEmpty)
        #expect(f.store.agents.first?.status == .blocked && f.terminal.focusCount == 0)
        f.client.allowed = true
        await f.report(agent, .working)
        await f.report(agent, .blocked)
        try await f.settle()
        #expect(f.client.authorizations == 2 && f.client.requests.count == 1)
    }

    @Test func onePermissionRequestCoversABurstAndResolvedRequestsAreNotDeliveredLater() async throws {
        let f = Fixture(), agent = try await f.add(), other = Terminal()
        f.registry.register(other)
        let second = try #require(await f.store.execute(.register(.init(terminalID: other.id, name: "Claude", launch: .fixture))).agent?.id)
        f.client.waitForPermission = true
        await f.report(agent, .blocked)
        await f.report(second, .blocked)
        try await f.settle()
        #expect(f.client.authorizations == 1)
        await f.report(agent, .working)
        f.client.permission?.resume(returning: true)
        f.client.permission = nil
        try await f.settle()
        #expect(f.client.requests.count == 1)
        #expect(f.notifications.ownerID(for: try #require(f.client.requests.first).identifier) == second)
    }

    @Test func focusWhileWaitingForPermissionSuppressesDeliveryAndLateAddsAreRemovedAgain() async throws {
        let f = Fixture(), agent = try await f.add()
        f.client.waitForPermission = true
        await f.report(agent, .blocked)
        try await f.settle()
        f.terminal.focused = true
        f.store.refreshAttention()
        f.client.permission?.resume(returning: true)
        f.client.permission = nil
        try await f.settle()
        #expect(f.client.requests.isEmpty)
        f.client.waitForPermission = false
        f.client.waitForDelivery = true
        f.terminal.focused = false
        await f.report(agent, .working)
        await f.report(agent, .blocked)
        try await f.settle()
        let request = try #require(f.client.requests.first)
        await f.report(agent, .working)
        let removals = f.client.removed.filter { $0 == request.identifier }.count
        f.client.delivery?.resume()
        f.client.delivery = nil
        try await f.settle()
        #expect(f.client.removed.filter { $0 == request.identifier }.count > removals)
    }

    @Test func disabledEventsSuppressBothChannelsAndKeepSidebarAttention() async throws {
        for foreground in [true, false] {
            for status in [GusttyAgentStatus.blocked, .done] {
                let f = Fixture(), agent = try await f.add()
                f.foreground = foreground
                f.store.configureNotifications(.init(needsInput: .off, done: .off, needsInputSound: .tink, doneSound: .tink))
                await f.report(agent, status)
                try await f.settle()
                #expect(f.store.toasts.isEmpty && f.client.requests.isEmpty && f.client.authorizations == 0)
                #expect(f.store.attentionCount(in: try #require(f.terminal.windowID)) == 1)
                #expect(f.store.agents.first?.hasUnseenCompletion == (status == .done))
                #expect(f.terminal.focusCount == 0)
            }
        }
    }

    @Test func fixturesNeverSuppressIndependentTerminalNotifications() async throws {
        let f = Fixture(), other = Terminal()
        f.registry.register(other)
        #expect(!f.store.handlesNotifications(for: f.terminal.id))
        let agent = try await f.add()
        await f.report(agent, .working)
        #expect(!f.store.handlesNotifications(for: f.terminal.id))
        f.store.configureNotifications(.init(needsInput: .off, done: .off))
        #expect(!f.store.handlesNotifications(for: f.terminal.id))
        #expect(!f.store.handlesNotifications(for: other.id))
    }

    @Test(arguments: [GusttyAgentResume.Provider.codex, .claude])
    func providerNotificationsPassThroughUntilHooksSupplyAKnownState(provider: GusttyAgentResume.Provider) async throws {
        let f = Fixture(), agent = try await f.addProvider(provider)
        #expect(!f.store.handlesNotifications(for: f.terminal.id), "Registration alone must not swallow provider alerts")
        #expect(await f.hook(agent, provider: provider, name: "Stop").ok == false)
        #expect(!f.store.handlesNotifications(for: f.terminal.id), "Rejected hooks do not establish notification ownership")
        #expect(await f.hook(agent, provider: provider, name: "SessionStart").ok)
        #expect(!f.store.handlesNotifications(for: f.terminal.id), "A startup hook alone does not report activity")
        f.clock += 1
        #expect(await f.hook(agent, provider: provider, name: "UserPromptSubmit").ok)
        #expect(f.store.handlesNotifications(for: f.terminal.id))
        f.clock += 1
        #expect(await f.hook(agent, provider: provider, name: "Stop").ok)
        #expect(f.store.handlesNotifications(for: f.terminal.id), "A hook-driven Done alert must not be duplicated")
        f.terminal.isAlive = false
        #expect(!f.store.handlesNotifications(for: f.terminal.id))
        f.terminal.isAlive = true
        f.clock += 1
        #expect(await f.hook(agent, provider: provider, name: "SessionEnd").ok)
        #expect(!f.store.handlesNotifications(for: f.terminal.id))
        _ = await f.store.execute(.remove(agent))
        #expect(!f.store.handlesNotifications(for: f.terminal.id))
    }

    @Test(arguments: [GusttyAgentResume.Provider.codex, .claude])
    func staleHooksReleaseNotificationOwnershipAndNewActivityReclaimsIt(provider: GusttyAgentResume.Provider) async throws {
        let f = Fixture(), agent = try await f.addProvider(provider)
        #expect(await f.hook(agent, provider: provider, name: "UserPromptSubmit").ok)
        f.clock += 1
        #expect(await f.hook(agent, provider: provider, name: "PermissionRequest").ok)
        #expect(f.store.handlesNotifications(for: f.terminal.id))
        f.clock += 300
        #expect(!f.store.handlesNotifications(for: f.terminal.id), "Expiry must work before the timer refreshes the sidebar")
        f.store.refreshReports()
        #expect(f.store.agents.first?.status == .unknown && !f.store.handlesNotifications(for: f.terminal.id))
        #expect(await f.hook(agent, provider: provider, name: "Stop", turn: "unrelated").ok == false)
        #expect(!f.store.handlesNotifications(for: f.terminal.id))
        #expect(await f.hook(agent, provider: provider, name: "UserPromptSubmit", turn: "next").ok)
        #expect(f.store.handlesNotifications(for: f.terminal.id))
    }

    @Test(arguments: [GusttyAgentResume.Provider.codex, .claude])
    func terminalFallbackCannotBypassEitherDisabledAgentNotification(provider: GusttyAgentResume.Provider) async throws {
        let f = Fixture(), agent = try await f.addProvider(provider)
        for settings in [GusttyAgentNotificationSettings(needsInput: .off), .init(done: .off), .init(needsInput: .off, done: .off)] {
            f.store.configureNotifications(settings)
            #expect(f.store.handlesNotifications(for: f.terminal.id), "Unclassified OSC alerts must honor explicit opt-outs")
        }
        f.store.configureNotifications(.init())
        #expect(!f.store.handlesNotifications(for: f.terminal.id))
        #expect(await f.hook(agent, provider: provider, name: "UserPromptSubmit").ok)
        f.clock += 300
        f.store.configureNotifications(.init(done: .off))
        #expect(f.store.handlesNotifications(for: f.terminal.id), "Expiry must not bypass a disabled event policy")
        f.store.configureNotifications(.init())
        #expect(!f.store.handlesNotifications(for: f.terminal.id))
    }

    @Test func temporaryAndPersistentToastsRespectExpiryWithoutRepeatingEvents() async throws {
        for status in [GusttyAgentStatus.blocked, .done] {
            for policy in [GusttyAgentNotificationSettings.Policy.temporary, .persistent] {
                let f = Fixture(), agent = try await f.add()
                f.foreground = true
                f.store.configureNotifications(.init(needsInput: policy, done: policy, needsInputSound: .off, doneSound: .off))
                await f.report(agent, status)
                let toast = try #require(f.store.toasts.first)
                #expect(toast.status == status)
                f.clock = toast.expiresAt + 1
                f.store.refreshAttention()
                #expect(f.store.toasts.count == (policy == .persistent ? 1 : 0))
                if policy == .persistent { f.store.dismissToast(toast.id) }
                await f.report(agent, status)
                #expect(f.store.toasts.isEmpty && f.client.requests.isEmpty)
                #expect(f.store.attentionCount(in: try #require(f.terminal.windowID)) == 1)
            }
        }
    }

    @Test func persistentToastsClearOnVisitResolutionDismissalOrExit() async throws {
        for status in [GusttyAgentStatus.blocked, .done] {
            for end in ["focus", "working", "unknown", "dismiss", "remove", "exit"] {
                let f = Fixture(), agent = try await f.add()
                f.foreground = true
                f.store.configureNotifications(.init(needsInput: .persistent, done: .persistent, needsInputSound: .off, doneSound: .off))
                await f.report(agent, status)
                let toast = try #require(f.store.toasts.first)
                switch end {
                case "focus": _ = await f.store.focus(agent)
                case "dismiss": f.store.dismissToast(toast.id)
                case "remove": _ = await f.store.execute(.remove(agent))
                case "exit": f.terminal.isAlive = false; _ = await f.store.execute(.list)
                default: await f.report(agent, GusttyAgentStatus(rawValue: end)!)
                }
                #expect(f.store.toasts.isEmpty)
            }
        }
    }

    @Test func completionUsesNativeRoutingAndSystemTimingForEitherEnabledPolicy() async throws {
        for policy in [GusttyAgentNotificationSettings.Policy.temporary, .persistent] {
            let f = Fixture(), agent = try await f.add()
            f.store.configureNotifications(.init(done: policy, doneSound: .off))
            f.terminal.focused = true
            await f.report(agent, .done)
            #expect(f.client.requests.isEmpty)
            f.terminal.focused = false
            await f.report(agent, .working)
            await f.report(agent, .done)
            try await f.settle()
            let request = try #require(f.client.requests.first)
            #expect(request.content.title == "Review changes" && request.content.body == "Done")
            #expect(request.content.sound == nil && request.content.badge == nil)
            #expect(f.store.nativePresentationOptions(for: request.identifier) == [.banner, .list])
            f.clock += 100
            f.store.refreshAttention()
            await f.report(agent, .done)
            #expect(f.client.requests.count == 1 && !f.client.removed.contains(request.identifier))
            #expect(f.store.toasts.isEmpty && f.store.agents.first?.hasUnseenCompletion == true)
            await f.store.respondToNativeNotification(request.identifier, action: GusttyNotifications.Source.agent.showAction)
            #expect(f.terminal.focusCount == 1 && f.client.removed.contains(request.identifier))
            #expect(f.store.agents.first?.hasUnseenCompletion == false)
            f.terminal.focused = false
            await f.report(agent, .working)
            await f.report(agent, .done)
            try await f.settle()
            let next = try #require(f.client.requests.last)
            f.store.configureNotifications(.init(done: .off))
            #expect(f.client.removed.contains(next.identifier))
            #expect(f.store.nativePresentationOptions(for: next.identifier).isEmpty)
            #expect(f.store.agents.first?.hasUnseenCompletion == true)
        }
    }

    @Test func reloadingPoliciesUsesOriginalToastDeadlinesAndDoesNotReplayOldEvents() async throws {
        for status in [GusttyAgentStatus.blocked, .done] {
            let f = Fixture(), agent = try await f.add()
            f.foreground = true
            f.store.configureNotifications(.init(needsInput: .temporary, done: .temporary, needsInputSound: .off, doneSound: .off))
            await f.report(agent, status)
            let toast = try #require(f.store.toasts.first)
            f.clock += 3
            f.store.configureNotifications(.init(needsInput: .persistent, done: .persistent, needsInputSound: .off, doneSound: .off))
            f.clock = toast.expiresAt + 1
            f.store.refreshAttention()
            #expect(f.store.toasts == [toast])
            f.store.configureNotifications(.init(needsInput: .temporary, done: .temporary, needsInputSound: .off, doneSound: .off))
            #expect(f.store.toasts.isEmpty, "Reloading must not reset an old toast's age")
            f.store.configureNotifications(.init(needsInput: .persistent, done: .persistent, needsInputSound: .off, doneSound: .off))
            await f.report(agent, status)
            #expect(f.store.toasts.isEmpty, "Enabling persistent notifications cannot resurrect an expired event")
            await f.report(agent, .working)
            await f.report(agent, status)
            #expect(f.store.toasts.count == 1)
            f.store.configureNotifications(.init(needsInput: .off, done: .off))
            #expect(f.store.toasts.isEmpty)
            #expect(f.store.attentionCount(in: try #require(f.terminal.windowID)) == 1)
        }
    }

    @Test func disablingAnEventWithdrawsPendingNativeDeliveryWithoutReplayingOnEnable() async throws {
        for status in [GusttyAgentStatus.blocked, .done] {
            let f = Fixture(), agent = try await f.add()
            f.store.configureNotifications(.init(needsInput: .persistent, done: .temporary))
            f.client.waitForPermission = true
            await f.report(agent, status)
            try await f.settle()
            f.store.configureNotifications(.init(needsInput: .off, done: .off))
            f.client.permission?.resume(returning: true)
            f.client.permission = nil
            try await f.settle()
            #expect(f.client.requests.isEmpty)
            f.store.configureNotifications(.init(needsInput: .temporary, done: .persistent))
            await f.report(agent, status)
            try await f.settle()
            #expect(f.client.authorizations == 1 && f.client.requests.isEmpty)
        }
    }

    @Test func persistentToastBurstsQueueOlderAgentsWithinTheirOwnWindow() async throws {
        let f = Fixture(), agent = try await f.add()
        f.foreground = true
        f.store.configureNotifications(.init(needsInput: .persistent, needsInputSound: .off))
        await f.report(agent, .blocked)
        let first = try #require(f.store.toasts.first)
        for _ in 0..<3 {
            let terminal = Terminal()
            terminal.windowID = f.terminal.windowID
            f.registry.register(terminal)
            let other = try #require(await f.store.execute(.register(.init(terminalID: terminal.id, name: "Codex", launch: .fixture))).agent?.id)
            await f.report(other, .blocked)
        }
        #expect(f.store.toasts.count == 4)
        #expect(f.store.toasts(in: f.terminal.windowID).count == 3)
        #expect(!f.store.toasts(in: f.terminal.windowID).contains(first))
        f.store.dismissToast(try #require(f.store.toasts.last).id)
        #expect(f.store.toasts(in: f.terminal.windowID).contains(first))
    }

    @Test func eventSoundsUseTheSelectedToneAndKeepForegroundAudioFreeOfNativeBanners() async throws {
        for foreground in [true, false] {
            for status in [GusttyAgentStatus.blocked, .done] {
                for sound in [GusttyAgentNotificationSettings.Sound.default, .tink] {
                    let expected: UNNotificationSound = sound == .default ? .default : .init(named: .init(rawValue: "Tink"))
                    let f = Fixture(), agent = try await f.add()
                    f.foreground = foreground
                    f.store.configureNotifications(.init(needsInput: .temporary, done: .persistent,
                        needsInputSound: status == .blocked ? sound : .off, doneSound: status == .done ? sound : .off))
                    f.terminal.focused = true
                    await f.report(agent, status)
                    #expect(f.client.authorizations == 0 && f.store.toasts.isEmpty)
                    f.terminal.focused = false
                    await f.report(agent, .working)
                    await f.report(agent, status)
                    try await f.settle()
                    let request = try #require(f.client.requests.first)
                    #expect(request.content.sound == expected && request.content.badge == nil)
                    #expect(f.client.authorizationOptions == [[.alert, .sound]])
                    if foreground {
                        #expect(request.content.title.isEmpty && request.content.subtitle.isEmpty && request.content.body.isEmpty)
                        #expect(f.store.nativePresentationOptions(for: request.identifier) == [.sound])
                        #expect(f.store.toasts.count == 1)
                    } else {
                        #expect(request.content.title == "Review changes")
                        #expect(request.content.body == (status == .done ? "Done" : "Needs input"))
                        #expect(f.store.nativePresentationOptions(for: request.identifier) == [.banner, .list, .sound])
                        #expect(f.store.toasts.isEmpty)
                    }
                    await f.report(agent, status)
                    try await f.settle()
                    #expect(f.client.requests.count == 1, "Repeated reports must not repeat the sound")
                    await f.report(agent, .working)
                    await f.report(agent, status == .done ? .blocked : .done)
                    try await f.settle()
                    #expect(f.client.requests.count == (foreground ? 1 : 2))
                    if !foreground { #expect(f.client.requests.last?.content.sound == nil) }
                }
            }
        }
    }

    @Test func pendingToastAudioIsCancelledWhenItIsNoLongerRelevant() async throws {
        for end in ["focus", "dismiss", "working", "mute", "disable", "expire", "background"] {
            let f = Fixture(), agent = try await f.add()
            f.foreground = true
            f.client.waitForPermission = true
            f.store.configureNotifications(.init(needsInput: .temporary, needsInputSound: .default))
            await f.report(agent, .blocked)
            try await f.settle()
            let toast = try #require(f.store.toasts.first)
            switch end {
            case "focus": _ = await f.store.focus(agent)
            case "dismiss": f.store.dismissToast(toast.id)
            case "mute": f.store.configureNotifications(.init(needsInputSound: .off))
            case "disable": f.store.configureNotifications(.init(needsInput: .off, needsInputSound: .default))
            case "expire": f.clock = toast.expiresAt; f.store.refreshAttention()
            case "background": f.foreground = false; f.store.refreshAttention()
            default: await f.report(agent, .working)
            }
            f.client.permission?.resume(returning: true)
            f.client.permission = nil
            try await f.settle()
            #expect(f.client.requests.isEmpty)
            #expect(f.terminal.focusCount == (end == "focus" ? 1 : 0))
        }
    }

    @Test func deniedSoundPermissionLeavesTheToastAndDoesNotRetryTheSameEvent() async throws {
        let f = Fixture(), agent = try await f.add()
        f.foreground = true
        f.client.allowed = false
        f.store.configureNotifications(.init(needsInputSound: .default))
        await f.report(agent, .blocked)
        try await f.settle()
        await f.report(agent, .blocked)
        #expect(f.client.authorizations == 1 && f.client.requests.isEmpty)
        #expect(f.store.toasts.count == 1 && f.store.agents.first?.status == .blocked)
        #expect(f.terminal.focusCount == 0)
    }

    @Test func mutingDuringNativePermissionKeepsTheAlertButRemovesItsSound() async throws {
        let f = Fixture(), agent = try await f.add()
        f.client.waitForPermission = true
        f.store.configureNotifications(.init(needsInputSound: .default))
        await f.report(agent, .blocked)
        try await f.settle()
        f.store.configureNotifications(.init(needsInputSound: .off))
        f.client.permission?.resume(returning: true)
        f.client.permission = nil
        try await f.settle()
        let request = try #require(f.client.requests.first)
        #expect(request.content.body == "Needs input" && request.content.sound == nil)
        #expect(f.store.nativePresentationOptions(for: request.identifier) == [.banner, .list])
    }

    @Test func soundPermissionUpgradeIsSerializedAndSharedAcrossTheBurst() async throws {
        let f = Fixture(), agent = try await f.add(), other = Terminal(), third = Terminal()
        f.registry.register(other)
        f.registry.register(third)
        let second = try #require(await f.store.execute(.register(.init(terminalID: other.id, name: "Claude", launch: .fixture))).agent?.id)
        let last = try #require(await f.store.execute(.register(.init(terminalID: third.id, name: "Codex", launch: .fixture))).agent?.id)
        f.store.configureNotifications(.init(done: .temporary, needsInputSound: .off, doneSound: .default))
        f.client.waitForPermission = true
        await f.report(agent, .blocked)
        try await f.settle()
        await f.report(second, .done)
        await f.report(last, .done)
        try await f.settle()
        #expect(f.client.authorizationOptions == [[.alert]])
        f.client.waitForPermission = false
        f.client.permission?.resume(returning: true)
        f.client.permission = nil
        try await f.settle()
        #expect(f.client.authorizationOptions == [[.alert], [.alert, .sound]])
        #expect(f.client.requests.count == 3)
        #expect(f.client.requests.filter { $0.content.sound != nil }.count == 2)
    }

    @Test func changingSoundPreferencesNeverAddsAudioToAnOldEvent() async throws {
        let f = Fixture(), agent = try await f.add()
        f.foreground = true
        await f.report(agent, .blocked)
        f.store.configureNotifications(.init(needsInputSound: .default))
        await f.report(agent, .blocked)
        try await f.settle()
        #expect(f.client.requests.isEmpty && f.store.toasts.count == 1)
        await f.report(agent, .working)
        await f.report(agent, .blocked)
        try await f.settle()
        let request = try #require(f.client.requests.first)
        f.store.configureNotifications(.init(needsInputSound: .off))
        #expect(f.client.removed.contains(request.identifier) && f.store.toasts.count == 1)
        f.store.configureNotifications(.init(needsInputSound: .default))
        await f.report(agent, .blocked)
        try await f.settle()
        #expect(f.client.requests.count == 1)
    }
}
