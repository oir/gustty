import Foundation

/// One launcher/terminal can host several independent Codex conversations.
/// Ordering, pending questions and expiry belong to each conversation; the row
/// summarizes them without changing which history Gustty will restore.
struct GusttyCodexState: GusttyAgentState {
    private struct Conversation {
        var state: GusttyCodexConversationState
        var kind: GusttyCodexEvent.ConversationKind?
        var wasPrimary = false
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
            conversations[id] = .init(state: initialState, wasPrimary: true)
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
    private var primary: Conversation? { sessionID.flatMap { conversations[$0] } }

    /// A resume picker may select history without emitting SessionStart. Seed
    /// that main identity before the first hook, which could belong to /btw.
    mutating func seedSession(_ id: String) {
        guard sessionID == nil else { return }
        sessionID = id
        conversations[id] = .init(state: .init(tracking: id), wasPrimary: true)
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
        if let kind = event.conversationKind { conversation.kind = kind }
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
            conversation.wasPrimary = true
            conversation.retiredAt = nil
            conversation.superseded = false
        }
        conversations[event.sessionID] = conversation
        return true
    }

    private func shouldSelect(_ event: GusttyCodexEvent, conversation: Conversation) -> Bool {
        guard ["SessionStart", "UserPromptSubmit"].contains(event.name), event.emittedAt > selectedAt else { return false }
        if event.sessionID == sessionID { return true }
        guard conversation.kind != .side else { return false }
        if conversation.kind == .ephemeral {
            // An ephemeral root is usable, but a temporary fork cannot replace
            // an existing main or a main whose startup hooks haven't arrived.
            return sessionID == nil && event.source == "startup"
        }
        if event.name == "SessionStart" {
            if event.source == nil || ["startup", "new", "clear", "resume"].contains(event.source) { return true }
            if event.source == "fork" { return conversation.kind == .persistent || sessionID == nil }
        }
        if event.name == "UserPromptSubmit", conversation.kind == .persistent { return true }
        // Preserve older hook payloads, but don't interpret an ambiguous second
        // fork as a replacement for a main conversation we've already observed.
        return sessionID == nil || (primary?.state.lastEvent == 0 && event.name == "UserPromptSubmit")
    }

    private var relevantConversations: [String: Conversation] {
        conversations.filter { id, conversation in
            let state = conversation.state
            guard !state.sessionEnded else { return false }
            if id == sessionID { return true }
            return !conversation.superseded && !state.reportsExpired && (!conversation.wasPrimary || state.hasUnfinishedWork)
        }
    }

    private var summary: (status: GusttyAgentStatus, detail: String?) {
        let live = relevantConversations.sorted { lhs, rhs in
            if lhs.key == sessionID { return true }
            if rhs.key == sessionID { return false }
            return lhs.key < rhs.key
        }.map(\.value.state)
        guard !live.isEmpty else {
            let state = primary?.state ?? initialState
            return (state.status, state.detail)
        }
        let selected = live.first { $0.status == .blocked }
            ?? live.first { $0.status == .working }
            ?? live.first { $0.status == .unknown && $0.hasUnfinishedWork }
            ?? live.first { $0.sessionID == sessionID && $0.turnInterrupted }
            ?? live.first { $0.status == .done }
            ?? live[0]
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
        conversations = conversations.filter { id, conversation in
            let retired = conversation.state.sessionEnded || conversation.superseded
                || reclaimInactive && (!conversation.state.hasUnfinishedWork || conversation.state.reportsExpired)
            let lastSeen = max(conversation.state.lastEvent, conversation.retiredAt ?? 0)
            return id == sessionID || !retired || now - lastSeen < 30
        }
    }
}
