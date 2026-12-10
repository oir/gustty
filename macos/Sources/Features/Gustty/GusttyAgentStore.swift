import AppKit
import Combine
import Darwin
import Foundation
import UserNotifications

/// Explicit lifecycle reports and references to resumable provider sessions.
/// Fixture registration never launches a process or infers status from output.
@MainActor
final class GusttyAgentStore: ObservableObject {
    static let shared = GusttyAgentStore(terminals: .shared, notifications: .system(),
                                         isForegroundWindow: GusttyNotifications.isForegroundWindow)

    @Published private(set) var agents: [GusttyAgentInfo] = [] {
        didSet { recordGroupArrivals(from: oldValue) }
    }
    @Published private(set) var toasts: [Toast] = []
    private let terminals: GusttyTerminalRegistry
    private let notifications: GusttyNotifications?
    private let isForegroundWindow: (UUID) -> Bool
    private var notificationSettings = GusttyAgentNotificationSettings()
    private var lifecycle: AnyCancellable?
    private var focus: AnyCancellable?
    private var presentation: AnyCancellable?
    private var desktop: AnyCancellable?
    private var expiry: AnyCancellable?
    private var toastExpiry: Task<Void, Never>?
    private var reconciliation: Task<Void, Never>?
    private var runs: [UUID: AgentRun] = [:]
    private var sessionTitles: [UUID: String] = [:]
    private var resumeQueue = GusttyAgentResumeQueue()
    private var customResumeQueue = GusttyResumeQueue<GusttyCustomAgentResume>()
    private var agentNavigationInProgress = false
    // Presentation history only: agents itself stays in registration order.
    private var groupArrivalOrder: [UUID] = []
    private let now: () -> TimeInterval

    struct Toast: Identifiable, Equatable {
        let id = UUID()
        let agentID: UUID
        let status: GusttyAgentStatus
        // Persistent toasts ignore this temporary deadline.
        let expiresAt: TimeInterval
    }

    private final class AgentRun {
        var state: any GusttyAgentState
        let monitor: DispatchSourceProcess
        let processID: Int32
        var resumeContext: GusttyAgentResume.Context?
        var resumeSessionID: String?
        var unstartedLaunchID: UUID?
        var lastStatus: GusttyAgentStatus?
        var codexResumeHistory: [String: GusttyAgentResume] = [:]
        var sessionDiscovery: Task<Void, Never>?
        var lastHookReceivedAt: TimeInterval?
        var lastHookEvent: String?
        var customLaunch: GusttyCustomAgent.Launch?
        var customResume: GusttyCustomAgentResume?
        var agentToken: UUID?

        var resumeReference: GusttyAgentResume? {
            guard let context = resumeContext else { return nil }
            if let launchID = unstartedLaunchID { return .init(context: context, launchID: launchID) }
            return resumeSessionID.map { .init(context: context, sessionID: $0, lastStatus: lastStatus) }
        }

        init(processID: Int32, source: String, resuming session: GusttyAgentResume?) {
            self.processID = processID
            state = source == "claude" ? GusttyClaudeState(resuming: session) : GusttyCodexState(resuming: session)
            lastStatus = session?.lastStatus
            monitor = DispatchSource.makeProcessSource(identifier: processID, eventMask: .exit, queue: .main)
        }

        init(processID: Int32, custom launch: GusttyCustomAgent.Launch, resuming session: GusttyCustomAgentResume?) {
            self.processID = processID
            customLaunch = launch
            customResume = session
            agentToken = UUID()
            state = GusttyCustomAgentState(restored: session != nil)
            monitor = DispatchSource.makeProcessSource(identifier: processID, eventMask: .exit, queue: .main)
        }

        deinit { monitor.cancel(); sessionDiscovery?.cancel() }
    }

    init(terminals: GusttyTerminalRegistry, now: @escaping () -> TimeInterval = { Date().timeIntervalSince1970 },
         notifications: GusttyNotifications? = nil, isForegroundWindow: @escaping (UUID) -> Bool = { _ in true }) {
        self.terminals = terminals
        self.now = now
        self.notifications = notifications
        self.isForegroundWindow = isForegroundWindow
        lifecycle = terminals.changes.sink { [weak self] in
            // Cope with temporary detach/re-attach during a native surface move,
            // and do not publish into a SwiftUI update that changed a split tree.
            self?.scheduleReconciliation()
        }
        focus = terminals.focusChanges.sink { [weak self] in
            // Let AppKit finish changing its first responder before reading it.
            Task { @MainActor [weak self] in self?.refreshAttention() }
        }
        presentation = terminals.presentationChanges.sink { [weak self] terminalID in
            guard let self, let agent = self.agents.first(where: { $0.terminalID == terminalID }) else { return }
            // @Published emits before the property is set. Remember the outgoing
            // title too, so a rename immediately followed by a warning is retained
            // even when no row is rendered. Publish only on the next actor turn.
            self.rememberTitle(for: agent)
            Task { @MainActor [weak self] in
                guard let self, self.agents.contains(where: { $0.id == agent.id }) else { return }
                self.rememberTitle(for: agent)
                self.objectWillChange.send()
            }
        }
        if notifications != nil {
            desktop = NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.activeSpaceDidChangeNotification)
                .sink { [weak self] _ in
                    Task { @MainActor [weak self] in self?.refreshAttention() }
                }
        }
    }

    deinit { toastExpiry?.cancel(); reconciliation?.cancel() }

    private func scheduleReconciliation() {
        guard reconciliation == nil else { return }
        reconciliation = Task { @MainActor [weak self] in
            guard !Task.isCancelled, let self else { return }
            self.reconciliation = nil
            self.reconcile()
        }
    }

    private func reconcile() {
        // A synchronous CLI query also consumes any queued lifecycle update.
        reconciliation?.cancel()
        reconciliation = nil
        let live = agents.compactMap { agent -> GusttyAgentInfo? in
            guard terminals.isAlive(agent.terminalID) else { return nil }
            var agent = agent
            if let info = terminals.info(for: agent.terminalID) {
                // Quick Terminal has no native tab group and is outside this overview.
                guard let windowID = info.windowID else { return nil }
                agent.tabID = info.tabID
                agent.windowID = windowID
            }
            return agent
        }
        if agents != live { agents = live }
        runs = runs.filter { id, _ in live.contains { $0.id == id } }
        sessionTitles = sessionTitles.filter { id, _ in live.contains { $0.id == id } }
        for agent in live { rememberTitle(for: agent) }
        refreshReports()
        refreshAttention()
    }

    /// Called by the timer even when no CLI client is polling.
    func refreshReports() {
        for (id, run) in runs {
            run.state.expire(now: now())
            // Forgetting a stale secondary report is not a new completion.
            update(id, from: run.state, notify: false)
        }
        if runs.isEmpty { expiry = nil }
    }

    private func update(_ id: UUID, from state: any GusttyAgentState, newAttention: Bool = false, notify: Bool = true) {
        guard let index = agents.firstIndex(where: { $0.id == id }) else { return }
        setStatus(at: index, status: state.status, detail: state.detail, newAttention: newAttention, notify: notify)
    }

    private func setStatus(at index: Int, status: GusttyAgentStatus, detail: String? = nil,
                           newAttention: Bool = false, notify: Bool = true) {
        var agent = agents[index]
        let previous = agent.status
        let focused = terminals.info(for: agent.terminalID)?.isFocused == true
        agent.status = status
        agent.statusDetail = detail
        if previous != status {
            agent.hasUnseenCompletion = status == .done && !focused && notify
        }
        if agents[index] != agent { agents[index] = agent }
        // A newly blocked conversation can replace the alert even when another
        // conversation already has the row blocked. Polling, dismissal, focus
        // changes and repeated reports of the same wait do not re-notify.
        let changed = previous != status || status == .blocked && newAttention
        if changed {
            notifications?.remove(agent.id)
            toasts.removeAll { $0.agentID == agent.id }
        }
        if changed, notify, !focused, notificationSettings.policy(for: status) != .off {
            let sound = notificationSettings.sound(for: status)
            if isForegroundWindow(agent.windowID) {
                toasts.append(Toast(agentID: agent.id, status: status, expiresAt: now() + 8))
                scheduleToastExpiry()
                if sound != .off {
                    notifications?.show(ownerID: agent.id, title: "", subtitle: "", body: "",
                                        sound: sound, soundOnly: true) { [weak self] in
                        self?.shouldPlayToastSound(agent.id) == true
                    }
                }
            } else {
                let presentation = presentation(for: agent)
                notifications?.show(ownerID: agent.id, title: presentation.title, subtitle: presentation.project ?? "",
                                    body: status == .done ? "Done" : (status == .error ? "Error" : "Needs input"),
                                    sound: sound) { [weak self] in
                    self?.shouldNotifyNatively(agent.id) == true
                }
            }
        }
        refreshAttention()
    }

    func agents(in windowID: UUID?) -> [GusttyAgentInfo] {
        guard let windowID else { return [] }
        return agents.filter { $0.windowID == windowID }
    }

    private func recordGroupArrivals(from previous: [GusttyAgentInfo]) {
        let previousGroups = Dictionary(uniqueKeysWithValues: previous.map { ($0.id, GusttyAgentGroup.containing($0)) })
        let arrivals = agents.filter { previousGroups[$0.id] != GusttyAgentGroup.containing($0) }.map(\.id)
        let arrived = Set(arrivals), live = Set(agents.map(\.id))
        groupArrivalOrder = Array(arrivals.reversed()) + groupArrivalOrder.filter { live.contains($0) && !arrived.contains($0) }
    }

    func sections(in windowID: UUID?, sort: GusttyAppearance.AgentSort) -> [GusttyAgentGrouping.Section] {
        GusttyAgentGrouping.sections(agents(in: windowID), sort: sort, arrivalOrder: groupArrivalOrder)
    }

    /// Replace OSC alerts only while hooks supply a known state. OSC carries no
    /// event category, so an explicit opt-out must still suppress that fallback.
    func handlesNotifications(for terminalID: UUID) -> Bool {
        guard terminals.isAlive(terminalID), let agent = agents.first(where: { $0.terminalID == terminalID }),
              let run = runs[agent.id] else { return false }
        if notificationSettings.needsInput == .off || notificationSettings.done == .off { return true }
        guard run.lastHookReceivedAt != nil else { return false }
        // Evaluate expiry at delivery time, even before the periodic refresh.
        var state = run.state
        state.expire(now: now())
        return state.status != .unknown
    }

    func presentation(for agent: GusttyAgentInfo) -> GusttyAgentPresentation {
        .init(agent: agent, terminal: terminals.info(for: agent.terminalID), previousTitle: sessionTitles[agent.id])
    }

    private func rememberTitle(for agent: GusttyAgentInfo) {
        if let title = GusttyAgentPresentation(agent: agent, terminal: terminals.info(for: agent.terminalID)).sessionTitle {
            sessionTitles[agent.id] = title
        }
    }

    func attentionCount(in windowID: UUID) -> Int { agents(in: windowID).filter(\.needsAttention).count }

    func toasts(in windowID: UUID?) -> [Toast] {
        let ids = Set(agents(in: windowID).map(\.id))
        // Bound the visible stack per native window, keeping older persistent
        // alerts queued until a slot is available rather than discarding them.
        return Array(toasts.filter { ids.contains($0.agentID) }.suffix(3))
    }

    func configureNotifications(_ settings: GusttyAgentNotificationSettings) {
        guard notificationSettings != settings else { return }
        notificationSettings = settings
        refreshAttention()
        notifications?.muteSounds(for: Set(agents.filter { settings.sound(for: $0.status) == .off }.map(\.id)))
        // Use original deadlines when temporary/persistent changes; never replay
        // dismissed or expired events, or reset their age during configuration reload.
        scheduleToastExpiry()
    }

    /// Focus means the actual terminal is first responder in the active app's
    /// key window. Seeing its row or an adjacent split is not acknowledgment.
    func refreshAttention() {
        let focused = Set(agents.filter { terminals.info(for: $0.terminalID)?.isFocused == true }.map(\.id))
        for index in agents.indices where agents[index].hasUnseenCompletion && focused.contains(agents[index].id) {
            agents[index].hasUnseenCompletion = false
        }
        let eligible = Dictionary(uniqueKeysWithValues: agents.filter {
            notificationSettings.policy(for: $0.status) != .off && !focused.contains($0.id)
        }.map { ($0.id, $0.status) })
        let remaining = toasts.filter {
            eligible[$0.agentID] == $0.status &&
                (notificationSettings.policy(for: $0.status) == .persistent || $0.expiresAt > now())
        }
        if remaining != toasts {
            toasts = remaining
            scheduleToastExpiry()
        }
        notifications?.retain(Set(eligible.keys), toastIDs: Set(remaining.map(\.agentID)))
    }

    func dismissToast(_ id: UUID) {
        guard let toast = toasts.first(where: { $0.id == id }) else { return }
        toasts.removeAll { $0.id == id }
        notifications?.remove(toast.agentID)
        scheduleToastExpiry()
    }

    private func shouldNotifyNatively(_ id: UUID) -> Bool {
        guard let agent = agents.first(where: { $0.id == id }),
              notificationSettings.policy(for: agent.status) != .off,
              let terminal = terminals.info(for: agent.terminalID), !terminal.isFocused else { return false }
        return !isForegroundWindow(terminal.windowID ?? agent.windowID)
    }

    private func shouldPlayToastSound(_ id: UUID) -> Bool {
        guard let agent = agents.first(where: { $0.id == id }),
              notificationSettings.sound(for: agent.status) != .off,
              notificationSettings.policy(for: agent.status) != .off,
              let terminal = terminals.info(for: agent.terminalID), !terminal.isFocused,
              isForegroundWindow(terminal.windowID ?? agent.windowID) else { return false }
        return toasts(in: terminal.windowID ?? agent.windowID).contains { $0.agentID == id }
    }

    func nativePresentationOptions(for identifier: String) -> UNNotificationPresentationOptions {
        guard let notice = notifications?.notice(for: identifier) else { return [] }
        if notice.soundOnly { return shouldPlayToastSound(notice.ownerID) ? [.sound] : [] }
        guard shouldNotifyNatively(notice.ownerID) else { return [] }
        return notice.request.content.sound == nil ? [.banner, .list] : [.banner, .list, .sound]
    }

    func respondToNativeNotification(_ identifier: String, action: String) async {
        guard let id = notifications?.ownerID(for: identifier) else { return }
        switch action {
        case UNNotificationDefaultActionIdentifier, GusttyNotifications.Source.agent.showAction:
            _ = await focus(id)
        case UNNotificationDismissActionIdentifier:
            notifications?.remove(id)
        default: break
        }
    }

    private func scheduleToastExpiry() {
        toastExpiry?.cancel()
        toastExpiry = nil
        guard let deadline = toasts.filter({ notificationSettings.policy(for: $0.status) == .temporary })
            .map(\.expiresAt).min() else { return }
        let delay = max(0, deadline - now())
        toastExpiry = Task { @MainActor [weak self] in
            do { try await Task.sleep(for: .seconds(delay)) } catch { return }
            self?.refreshAttention()
        }
    }

    private func removeRun(_ id: UUID) {
        if let terminalID = agents.first(where: { $0.id == id })?.terminalID { terminals.invalidateRestoration(terminalID) }
        runs.removeValue(forKey: id)
        sessionTitles.removeValue(forKey: id)
        agents.removeAll { $0.id == id }
        if runs.isEmpty { expiry = nil }
        refreshAttention()
    }

    func execute(_ command: GusttyControlCommand.Agent) async -> GusttyControlResponse {
        switch command {
        case .claimResume, .focus: break
        default: reconcile()
        }
        switch command {
        case .list: return .init(ok: true, agents: agents)
        case .register(let registration): return register(registration)
        case .inspect(let id): return inspect(id)
        case .report(let id, let status): return report(id, status: status)
        case .customReport(let id, let token, let report): return reportCustom(id, token: token, report: report)
        case .remove(let id): return remove(id)
        case .focus(let id): return await focus(id)
        case .codexEvent(let id, let event): return reportCodex(id, event: event)
        case .claudeEvent(let id, let event): return reportClaude(id, event: event)
        case .claimResume(let terminal, let token, let process):
            return claimResume(terminalID: terminal, token: token, processID: process)
        }
    }

    private func register(_ registration: GusttyControlCommand.Agent.Registration) -> GusttyControlResponse {
        let terminalID = registration.terminalID, name = registration.name
        let source: String
        switch registration.launch {
        case .fixture: source = "fixture"
        case .provider(let provider, _, _): source = provider.rawValue
        case .custom: source = "custom"
        }
        guard let terminal = terminals.info(for: terminalID) else {
            return .failure("terminal_not_found", "No live terminal with that ID")
        }
        guard let windowID = terminal.windowID else {
            return .failure("terminal_without_window", "Choose a terminal in a regular window")
        }
        guard !agents.contains(where: { $0.terminalID == terminalID }) else {
            return .failure("agent_exists", "This terminal already has an agent entry")
        }
        let run: AgentRun?
        if case .provider(_, let pid, let context) = registration.launch {
            guard kill(pid, 0) == 0 else {
                return .failure("process_not_found", "Agent launcher process is not running")
            }
            let pending = resumeQueue.session(for: terminalID)
            let resuming = pending?.context.provider.rawValue == source ? pending : nil
            run = AgentRun(processID: pid, source: source, resuming: resuming)
            run?.resumeContext = context
            // Keep the identity while awaiting the first accepted event.
            // Resume may not report SessionStart; no old attention is replayed.
            run?.resumeSessionID = resuming?.sessionID
            run?.unstartedLaunchID = resuming?.launchID
                ?? (resuming == nil && context?.canRelaunchWithoutSession == true ? UUID() : nil)
        } else if case .custom(let launch, let pid, let token) = registration.launch {
            guard kill(pid, 0) == 0 else { return .failure("process_not_found", "Agent launcher process is not running") }
            var resuming: GusttyCustomAgentResume?
            if let token {
                guard let pending = customResumeQueue.claim(token, terminalID: terminalID, processID: pid),
                      pending.launch == launch, pending.name == name else {
                    return .failure("resume_not_found", "No matching custom harness session for this launcher")
                }
                resuming = pending
            }
            run = AgentRun(processID: pid, custom: launch, resuming: resuming)
        } else { run = nil }
        resumeQueue.remove(terminalID: terminalID)
        customResumeQueue.remove(terminalID: terminalID)
        let agent = GusttyAgentInfo(id: UUID(), terminalID: terminalID, tabID: terminal.tabID,
                                    windowID: windowID, name: name, source: source,
                                    status: run?.state.status ?? .unknown, statusDetail: run?.state.detail)
        rememberTitle(for: agent)
        agents.append(agent)
        if let run {
            runs[agent.id] = run
            run.monitor.setEventHandler { [weak self] in
                Task { @MainActor [weak self] in self?.removeRun(agent.id) }
            }
            run.monitor.resume()
            // Registration may be the only report before quit. Save the
            // unused launch even when Codex hasn't delivered a startup hook.
            if resumeSession(for: terminalID) != nil || customResumeSession(for: terminalID) != nil {
                terminals.invalidateRestoration(terminalID)
            }
            discoverCodexSession(agent.id, run: run)
            if expiry == nil {
                expiry = Timer.publish(every: 5, on: .main, in: .common).autoconnect().sink { [weak self] _ in
                    self?.refreshReports()
                }
            }
        }
        return .init(ok: true, agent: agent, agentToken: run?.agentToken)
    }

    private func reportCustom(_ id: UUID, token: UUID, report: GusttyCustomAgent.Report) -> GusttyControlResponse {
        guard let index = agents.firstIndex(where: { $0.id == id }), let run = runs[id],
              let launch = run.customLaunch, var state = run.state as? GusttyCustomAgentState else { return agentNotFound }
        guard run.agentToken == token else { return .failure("invalid_agent_token", "Report belongs to a different harness launch") }
        guard kill(run.processID, 0) == 0 else { return .failure("process_not_found", "Harness process has exited") }
        if let resume = report.resume, !resume.isValid(for: launch) {
            return .failure("invalid_resume", "Resume must use the launched executable, an argument list, and an absolute working directory")
        }
        let agent = agents[index]
        let saved = report.resume?.command.map { GusttyCustomAgentResume(launch: launch, name: agent.name, command: $0) }
        if let saved, customSessionExists(saved.identity, excluding: agent.terminalID) {
            return .failure("duplicate_resume", "Another pane already owns this custom harness session")
        }
        guard state.apply(report) else { return .failure("stale_report", "Report sequence must increase for this launch") }
        run.state = state
        if report.state != nil {
            run.lastHookReceivedAt = now()
            update(id, from: state)
        }
        if report.resume != nil {
            run.customResume = saved
            terminals.invalidateRestoration(agent.terminalID)
        }
        return .init(ok: true, agent: agents[index])
    }

    private func inspect(_ id: UUID) -> GusttyControlResponse {
        guard let agent = agents.first(where: { $0.id == id }) else { return agentNotFound }
        return .init(ok: true, agent: agent)
    }

    private func report(_ id: UUID, status: GusttyAgentStatus) -> GusttyControlResponse {
        guard let index = agents.firstIndex(where: { $0.id == id }) else { return agentNotFound }
        guard agents[index].source == "fixture" else { return .failure("provider_managed", "Real agent status comes from provider hooks") }
        setStatus(at: index, status: status)
        return .init(ok: true, agent: agents[index])
    }

    private func remove(_ id: UUID) -> GusttyControlResponse {
        guard let index = agents.firstIndex(where: { $0.id == id }) else { return agentNotFound }
        let removed = agents.remove(at: index)
        terminals.invalidateRestoration(removed.terminalID)
        runs.removeValue(forKey: id)
        sessionTitles.removeValue(forKey: id)
        if runs.isEmpty { expiry = nil }
        refreshAttention()
        return .init(ok: true, agent: removed)
    }

    func focus(_ id: UUID) async -> GusttyControlResponse {
        reconcile()
        guard let agent = agents.first(where: { $0.id == id }) else { return agentNotFound }
        let result = await terminals.execute(.focus(agent.terminalID))
        reconcile()
        guard result.ok else { return result }
        guard let focused = agents.first(where: { $0.id == id }) else { return agentNotFound }
        return .init(ok: true, terminal: result.terminal, agent: focused)
    }

    func navigationTarget(in windowID: UUID, navigation: GusttyAgentGrouping.Navigation,
                          after terminalID: UUID?) -> GusttyAgentInfo? {
        reconcile()
        guard !agentNavigationInProgress else { return nil }
        let available = agents(in: windowID).filter { terminals.info(for: $0.terminalID)?.windowID == windowID }
        return GusttyAgentGrouping.agent(in: available, navigation: navigation, after: terminalID,
                                         arrivalOrder: groupArrivalOrder)
    }

    func focusAgent(in windowID: UUID, navigation: GusttyAgentGrouping.Navigation,
                    after terminalID: UUID?) async -> GusttyControlResponse {
        guard let next = navigationTarget(in: windowID, navigation: navigation, after: terminalID) else {
            return .init(ok: true)
        }
        agentNavigationInProgress = true
        defer { agentNavigationInProgress = false }
        return await focus(next.id)
    }

    private var agentNotFound: GusttyControlResponse { .failure("agent_not_found", "No agent entry with that ID") }

    private func reportCodex(_ id: UUID, event: GusttyCodexEvent) -> GusttyControlResponse {
        guard let run = runs[id], var state = run.state as? GusttyCodexState else {
            return .failure("agent_not_found", "No live Codex run with that ID")
        }
        if let selected = run.resumeSessionID { state.seedSession(selected) }
        let previousPrimary = state.sessionID
        if let previousPrimary, let reference = run.resumeReference { run.codexResumeHistory[previousPrimary] = reference }
        let previousAttention = state.blockedConversations
        guard state.apply(event, now: now()) else {
            return .failure("stale_event", "Ignored unsupported, stale, or unrelated Codex event")
        }
        run.state = state
        run.lastHookReceivedAt = now()
        run.lastHookEvent = event.name
        if state.sessionID != previousPrimary, state.sessionID != event.sessionID {
            // Later classification can disqualify an initially ambiguous main.
            // Restore the earlier reference, including its cwd/unused launch.
            let previous = state.sessionID.flatMap { run.codexResumeHistory[$0] }
            run.resumeSessionID = previous?.sessionID
            run.unstartedLaunchID = previous?.launchID
            run.lastStatus = state.primaryStatus == .unknown ? previous?.lastStatus : state.primaryStatus
            if let previous { run.resumeContext = previous.context }
            if sessionTitles.removeValue(forKey: id) != nil { objectWillChange.send() }
            if let terminalID = agents.first(where: { $0.id == id })?.terminalID { terminals.invalidateRestoration(terminalID) }
            if state.sessionID == nil { discoverCodexSession(id, run: run) }
        }
        let retained = state.trackedSessionIDs
        run.codexResumeHistory = run.codexResumeHistory.filter { retained.contains($0.key) }
        if state.sessionID == event.sessionID {
            recordResumeState(run, agentID: id, sessionID: event.sessionID, event: event.name,
                              source: event.source, directory: event.workingDirectory,
                              activity: state.primaryStatus, restorable: state.primaryIsRestorable)
        }
        update(id, from: state, newAttention: !state.blockedConversations.isSubset(of: previousAttention))
        return .init(ok: true, agent: agents.first { $0.id == id })
    }

    private func reportClaude(_ id: UUID, event: GusttyClaudeEvent) -> GusttyControlResponse {
        guard let run = runs[id], var state = run.state as? GusttyClaudeState else {
            return .failure("agent_not_found", "No live Claude run with that ID")
        }
        guard state.apply(event, now: now()) else {
            return .failure("stale_event", "Ignored unsupported, stale, or unrelated Claude event")
        }
        run.state = state
        run.lastHookReceivedAt = now()
        run.lastHookEvent = event.name
        recordResumeState(run, agentID: id, sessionID: event.sessionID, event: event.name,
                          source: event.source, directory: event.workingDirectory)
        update(id, from: state)
        return .init(ok: true, agent: agents.first { $0.id == id })
    }

    func integrationHooks(in terminalID: UUID) -> [GusttyHookObservation] {
        agents.compactMap { agent in
            guard agent.terminalID == terminalID, let run = runs[agent.id],
                  let provider = GusttyAgentResume.Provider(rawValue: agent.source) else { return nil }
            return .init(agentID: agent.id, terminalID: terminalID, provider: provider, status: run.state.status,
                         receivedAt: run.lastHookReceivedAt, event: run.lastHookEvent)
        }
    }

    private func recordResumeState(_ run: AgentRun, agentID: UUID, sessionID: String, event: String,
                                   source: String?, directory: String?, activity: GusttyAgentStatus? = nil,
                                   restorable: Bool = true) {
        let previous = run.resumeSessionID
        let previousLaunch = run.unstartedLaunchID
        let previousDirectory = run.resumeContext?.workingDirectory
        let previousStatus = run.lastStatus
        if event == "SessionEnd" || (previous != nil && previous != sessionID && ["SessionStart", "UserPromptSubmit"].contains(event)) {
            if sessionTitles.removeValue(forKey: agentID) != nil { objectWillChange.send() }
        }
        if event == "SessionEnd" || (event == "SessionStart" && previous != sessionID) { run.lastStatus = nil }
        // Unknown (including expiry/interruption) doesn't erase the last known
        // activity. A startup report for the same session isn't new activity.
        let status = activity ?? run.state.status
        if status != .unknown { run.lastStatus = status }
        if event == "SessionEnd" { run.resumeSessionID = nil }
        // An unused Codex launch has no conversation to resume yet. Once a
        // prompt starts, or a startup hook selects history, keep that exact ID.
        let selectsHistory = source.map { !["startup", "new", "clear"].contains($0) } ?? false
        if event != "SessionStart" || selectsHistory { run.unstartedLaunchID = nil }
        if ["SessionStart", "UserPromptSubmit"].contains(event) { run.resumeSessionID = sessionID }
        if !restorable {
            run.resumeSessionID = nil
            run.unstartedLaunchID = nil
            run.lastStatus = nil
        }
        run.sessionDiscovery?.cancel()
        if ["SessionStart", "UserPromptSubmit"].contains(event), let directory,
           GusttyAgentResume.Context.validDirectory(directory) { run.resumeContext?.workingDirectory = directory }
        if previous != run.resumeSessionID || previousLaunch != run.unstartedLaunchID
            || previousDirectory != run.resumeContext?.workingDirectory || previousStatus != run.lastStatus,
           let terminalID = agents.first(where: { $0.id == agentID })?.terminalID {
            terminals.invalidateRestoration(terminalID)
        }
    }

    private func needsCodexSession(_ id: UUID, processID: Int32) -> Bool {
        guard let run = runs[id], let state = run.state as? GusttyCodexState else { return false }
        return run.processID == processID && state.sessionID == nil
            && run.resumeContext != nil && run.resumeSessionID == nil && run.unstartedLaunchID == nil
    }

    /// A picker or `resume --last` may not emit SessionStart. Observe the selected
    /// rollout in this launcher process, without trying to reimplement the picker.
    private func discoverCodexSession(_ id: UUID, run: AgentRun) {
        let pid = run.processID
        guard needsCodexSession(id, processID: pid), let context = run.resumeContext else { return }
        let directory = GusttyCodexHome.directory(configurationDirectory: context.configurationDirectory)
        run.sessionDiscovery = Task { [weak self] in
            var delay: UInt64 = 250_000_000
            while !Task.isCancelled, self?.needsCodexSession(id, processID: pid) == true {
                let sessionID = await Task.detached(priority: .utility) {
                    GusttyCodexSessionMetadata.sessionID(processID: pid, configurationDirectory: directory)
                }.value
                guard !Task.isCancelled, self?.needsCodexSession(id, processID: pid) == true else { return }
                if let sessionID, let self, let run = self.runs[id], var state = run.state as? GusttyCodexState,
                   state.seedSession(sessionID), let terminalID = self.agents.first(where: { $0.id == id })?.terminalID {
                    run.resumeSessionID = sessionID
                    run.state = state
                    self.terminals.invalidateRestoration(terminalID)
                    return
                }
                // Quick retries cover exec/startup; a slow picker is checked at
                // most once every five seconds. Exit, a main hook or successful
                // seeding stops discovery; accepted side hooks leave it running.
                do { try await Task.sleep(nanoseconds: delay) } catch { return }
                delay = min(delay * 2, 5_000_000_000)
            }
        }
    }

    func resumeSession(for terminalID: UUID) -> GusttyAgentResume? {
        if let agent = agents.first(where: { $0.terminalID == terminalID }), let run = runs[agent.id],
           let context = run.resumeContext, kill(run.processID, 0) == 0 {
            // A quit can race the background startup probe. The bounded metadata
            // check also runs when encoding an otherwise unresolved reference.
            if needsCodexSession(agent.id, processID: run.processID) {
                let directory = GusttyCodexHome.directory(configurationDirectory: context.configurationDirectory)
                if let id = GusttyCodexSessionMetadata.sessionID(processID: run.processID, configurationDirectory: directory),
                   var state = run.state as? GusttyCodexState, state.seedSession(id) {
                    run.resumeSessionID = id
                    run.state = state
                    run.sessionDiscovery?.cancel()
                }
            }
            guard let session = run.resumeReference else { return nil }
            return session.isValid ? session : nil
        }
        return resumeQueue.session(for: terminalID)
    }

    func prepareResume(_ session: GusttyAgentResume, terminalID: UUID) -> UUID? {
        guard !agents.contains(where: { resumeSession(for: $0.terminalID)?.identity == session.identity }) else { return nil }
        return resumeQueue.enqueue(session, terminalID: terminalID)
    }

    func customResumeSession(for terminalID: UUID) -> GusttyCustomAgentResume? {
        if let agent = agents.first(where: { $0.terminalID == terminalID }), let run = runs[agent.id] {
            return kill(run.processID, 0) == 0 ? run.customResume : nil
        }
        return customResumeQueue.session(for: terminalID)
    }

    private func customSessionExists(_ identity: String, excluding terminalID: UUID) -> Bool {
        agents.contains { $0.terminalID != terminalID && customResumeSession(for: $0.terminalID)?.identity == identity }
            || customResumeQueue.contains(identity: identity, excluding: terminalID)
    }

    func prepareCustomResume(_ session: GusttyCustomAgentResume, terminalID: UUID) -> UUID? {
        guard !agents.contains(where: { customResumeSession(for: $0.terminalID)?.identity == session.identity }) else { return nil }
        return customResumeQueue.enqueue(session, terminalID: terminalID)
    }

    private func claimResume(terminalID: UUID, token: UUID, processID pid: Int32) -> GusttyControlResponse {
        // Shell startup can race the window controller's registration.
        guard terminals.info(for: terminalID)?.windowID != nil else { return .failure("terminal_not_ready", "The restored pane is not ready") }
        guard kill(pid, 0) == 0 else { return .failure("process_not_found", "Resume launcher is not running") }
        if let session = resumeQueue.claim(token, terminalID: terminalID, processID: pid) {
            terminals.invalidateRestoration(terminalID)
            return .init(ok: true, resume: session)
        }
        if let session = customResumeQueue.claim(token, terminalID: terminalID, processID: pid) {
            terminals.invalidateRestoration(terminalID)
            return .init(ok: true, customResume: session)
        }
        return .failure("resume_not_found", "No pending session for this pane")
    }
}
