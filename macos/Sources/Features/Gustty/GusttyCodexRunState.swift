import Foundation

/// One launcher/terminal can host several independent Codex conversations.
/// Ordering, pending questions and expiry belong to each conversation; the row
/// summarizes them without changing which history Gustty will restore.
struct GusttyCodexState: GusttyAgentState {
    private struct Conversation {
        var state: GusttyCodexConversationState
        var kind: GusttyCodexEvent.ConversationKind?
        var selectedAt: TimeInterval?
        var forkStarted = false
        var completedAt: TimeInterval?
        var retiredAt: TimeInterval?
        var superseded = false
    }

    private var conversations: [String: Conversation] = [:]
    private(set) var sessionID: String?
    private var selectedAt: TimeInterval = 0
    private var initialState = GusttyCodexConversationState()
    static let maximumConversations = 64

    init(resuming session: GusttyAgentResume? = nil) {
        initialState = .init(resuming: session)
        if let id = session?.sessionID {
            sessionID = id
            conversations[id] = .init(state: initialState, selectedAt: 0)
        }
    }

    var primaryStatus: GusttyAgentStatus { primary?.state.status ?? .unknown }
    var primaryIsRestorable: Bool { primary?.kind != .ephemeral && primary?.kind != .side }
    var lastEvent: TimeInterval { conversations.values.map(\.state.lastEvent).max() ?? 0 }
    var status: GusttyAgentStatus { summary.status }
    var detail: String? { summary.detail }
    var blockedConversations: Set<String> {
        Set(relevantConversations.filter { $0.value.state.status == .blocked }.keys)
    }
    var trackedSessionIDs: Set<String> { Set(conversations.keys) }
    private var primary: Conversation? { sessionID.flatMap { conversations[$0] } }

    /// A resume picker may select history without emitting SessionStart. Seed
    /// that main identity before the first hook, which could belong to /btw.
    @discardableResult
    mutating func seedSession(_ id: String) -> Bool {
        guard sessionID == nil else { return sessionID == id && primaryIsRestorable }
        var conversation = conversations[id] ?? .init(state: .init(tracking: id))
        guard conversation.kind != .side, conversation.kind != .ephemeral, !conversation.state.sessionEnded else { return false }
        conversation.selectedAt = conversation.state.lastEvent
        conversation.retiredAt = nil
        conversation.superseded = false
        sessionID = id
        selectedAt = max(selectedAt, conversation.state.lastEvent)
        conversations[id] = conversation
        return true
    }

    mutating func apply(_ event: GusttyCodexEvent, now: TimeInterval) -> Bool {
        expire(now: now)
        if conversations[event.sessionID] == nil, conversations.count >= Self.maximumConversations {
            prune(now: now, reclaimInactive: true)
        }
        let existing = conversations[event.sessionID]
        if existing == nil {
            guard ["SessionStart", "UserPromptSubmit"].contains(event.name),
                  conversations.count < Self.maximumConversations else { return false }
        }
        var conversation = existing ?? .init(state: .init())
        guard conversation.state.apply(event, now: now) else { return false }
        if event.name == "UserPromptSubmit" { conversation.superseded = false }
        if event.name == "SessionStart", event.source == "fork" { conversation.forkStarted = true }
        if ["SessionStart", "UserPromptSubmit"].contains(event.name), let kind = event.conversationKind {
            // A null path is weaker evidence than a verified persistent/side
            // header. A later null must not erase that classification.
            if kind != .ephemeral || conversation.kind == nil { conversation.kind = kind }
        }
        if event.name == "Stop", conversation.state.status == .done { conversation.completedAt = event.emittedAt }
        if conversation.state.status != .done { conversation.completedAt = nil }
        conversations[event.sessionID] = conversation
        if sessionID == event.sessionID, conversation.kind == .side || conversation.kind == .ephemeral {
            restorePreviousMain(excluding: event.sessionID, at: event.emittedAt)
        }
        if shouldSelect(event, conversation: conversation) {
            if let previous = sessionID, previous != event.sessionID {
                conversations[previous]?.retiredAt = now
                // /new, /clear and /resume supersede the old ended turn's
                // unanswered questions. An ordinary fork may keep them open.
                if event.name == "SessionStart", event.source != "fork", conversations[previous]?.state.turnEnded == true {
                    conversations[previous]?.superseded = true
                }
            }
            sessionID = event.sessionID
            selectedAt = event.emittedAt
            conversation.selectedAt = event.emittedAt
            conversation.retiredAt = nil
            conversation.superseded = false
        }
        conversations[event.sessionID] = conversation
        return true
    }

    private func shouldSelect(_ event: GusttyCodexEvent, conversation: Conversation) -> Bool {
        guard ["SessionStart", "UserPromptSubmit"].contains(event.name), event.emittedAt > selectedAt else { return false }
        guard conversation.kind != .side else { return false }
        if conversation.kind == .ephemeral {
            // An ephemeral root is usable, but a temporary fork cannot replace
            // an existing main or a main whose startup hooks haven't arrived.
            return sessionID == nil && event.source == "startup"
        }
        if event.sessionID == sessionID { return true }
        if event.name == "SessionStart" {
            if event.source == nil || ["startup", "new", "clear", "resume"].contains(event.source) { return true }
            if event.source == "fork" { return conversation.kind == .persistent || sessionID == nil }
            if event.source == "compact" { return false }
        }
        if event.name == "UserPromptSubmit", conversation.kind == .persistent { return true }
        // Preserve older hook payloads, but don't interpret an ambiguous second
        // fork as a replacement for a main conversation we've already observed.
        return !conversation.forkStarted && (sessionID == nil || (primary?.state.lastEvent == 0 && event.name == "UserPromptSubmit"))
    }

    private mutating func restorePreviousMain(excluding id: String, at time: TimeInterval) {
        let fallback = previousMain(excluding: id)
        // An ephemeral root can still summarize its own work. A verified side
        // can never be the main, even when there is no earlier selection.
        guard fallback != nil || conversations[id]?.kind == .side else { return }
        sessionID = fallback
        selectedAt = max(selectedAt, time)
        if let fallback {
            conversations[fallback]?.retiredAt = nil
            conversations[fallback]?.superseded = false
        }
    }

    private func previousMain(excluding id: String?) -> String? {
        conversations.filter { key, value in
            key != id && value.selectedAt != nil && value.kind != .side && value.kind != .ephemeral && !value.state.sessionEnded
        }.max { ($0.value.selectedAt ?? 0) < ($1.value.selectedAt ?? 0) }?.key
    }

    private var relevantConversations: [String: Conversation] {
        conversations.filter { id, conversation in
            let state = conversation.state
            guard !state.sessionEnded else { return false }
            if id == sessionID { return true }
            return !conversation.superseded && !state.reportsExpired
        }
    }

    private var summary: (status: GusttyAgentStatus, detail: String?) {
        let live = relevantConversations.sorted { lhs, rhs in
            if lhs.key == sessionID { return rhs.key != sessionID }
            if rhs.key == sessionID { return false }
            return lhs.key < rhs.key
        }.map(\.value)
        let main = primary?.state ?? initialState
        let completion = live.filter {
            $0.state.status == .done && ($0.state.sessionID == sessionID || ($0.completedAt ?? 0) > max(main.lastEvent, selectedAt))
        }.max { ($0.completedAt ?? 0) < ($1.completedAt ?? 0) }?.state
        let selected = live.first { $0.state.status == .blocked }?.state
            ?? live.first { $0.state.status == .working }?.state
            ?? live.first { $0.state.status == .unknown && $0.state.hasUnfinishedWork }?.state
            // Once other work settles, keep the current main's failure visible.
            // It is not ongoing work and must not pin a replacement main.
            ?? (main.hasModelFailure ? main : nil)
            ?? completion
            ?? primary?.state
            ?? live.first?.state
            ?? initialState
        // Closing/hiding a side chat need not emit SessionEnd, so these records
        // describe observed work, not the number of open TUI panes.
        return (selected.status, selected.detail)
    }

    mutating func expire(now: TimeInterval) {
        for id in conversations.keys { conversations[id]?.state.expire(now: now) }
        prune(now: now)
    }

    private mutating func prune(now: TimeInterval, reclaimInactive: Bool = false) {
        // Keep closed identities through the hook freshness window so delayed
        // tools cannot revive them. Codex can keep subscriptions open after a
        // main change or unsubscribe a side without SessionEnd. At capacity,
        // reclaim inactive histories and expired secondary reports, but keep
        // them when space permits so same-turn progress/retries still work.
        // Keep one fallback while the current selection is unclassified.
        let fallback = primary?.kind == nil ? previousMain(excluding: sessionID) : nil
        conversations = conversations.filter { id, conversation in
            let retired = conversation.state.sessionEnded || conversation.superseded
                || reclaimInactive && (!conversation.state.hasUnfinishedWork || conversation.state.reportsExpired)
            let lastSeen = max(conversation.state.lastEvent, conversation.retiredAt ?? 0)
            return id == sessionID || id == fallback || !retired || now - lastSeen < 30
        }
    }
}
