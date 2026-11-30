import Foundation

/// Sidebar sections are presentation only; provider status and CLI order stay intact.
enum GusttyAgentGroup: String, CaseIterable {
    case needsInput = "needs-input"
    case error, done, working, idle, other

    var title: String {
        switch self {
        case .needsInput: return "Needs input"
        case .error: return "Error"
        case .done: return "Done"
        case .working: return "Working"
        case .idle: return "Idle"
        case .other: return "Other"
        }
    }

    static func containing(_ agent: GusttyAgentInfo) -> Self {
        switch agent.status {
        case .blocked: return .needsInput
        case .error: return .error
        case .idle: return .idle
        case .done: return agent.hasUnseenCompletion ? .done : .idle
        case .working: return .working
        // Restored, interrupted and stale reports must not imply known idle activity.
        case .unknown: return .other
        }
    }
}

enum GusttyAgentGrouping {
    enum Navigation {
        case next, previous
        case nextAttention(sort: GusttyAppearance.AgentSort)
    }

    struct Section: Identifiable {
        /// nil is the original flat list, with no section heading.
        let id: GusttyAgentGroup?
        let agents: [GusttyAgentInfo]
    }

    static func sections(_ agents: [GusttyAgentInfo], sort: GusttyAppearance.AgentSort,
                         arrivalOrder: [UUID] = []) -> [Section] {
        guard !agents.isEmpty else { return [] }
        if sort == .fixed { return [Section(id: nil, agents: agents)] }
        let byID = Dictionary(uniqueKeysWithValues: agents.map { ($0.id, $0) })
        let recorded = Set(arrivalOrder)
        let ordered = arrivalOrder.compactMap { byID[$0] } + agents.filter { !recorded.contains($0.id) }
        let groups = Dictionary(grouping: ordered, by: GusttyAgentGroup.containing)
        return GusttyAgentGroup.allCases.compactMap { group in
            guard let members = groups[group] else { return nil }
            // New arrivals lead each group; repeated reports keep their place.
            return Section(id: group, agents: members)
        }
    }

    static func isIdle(_ agent: GusttyAgentInfo, sort: GusttyAppearance.AgentSort) -> Bool {
        sort == .priority && GusttyAgentGroup.containing(agent) == .idle
    }

    static func statusText(_ agent: GusttyAgentInfo, sort: GusttyAppearance.AgentSort) -> String {
        agent.statusDetail ?? (isIdle(agent, sort: sort) ? "Idle" : agent.status.label)
    }

    /// General traversal follows registration order, independent of activity.
    /// Attention traversal follows sidebar order, with all rows as the cursor.
    /// Both include collapsed sections and skip the current pane.
    static func agent(in agents: [GusttyAgentInfo], navigation: Navigation,
                      after terminalID: UUID?, arrivalOrder: [UUID] = []) -> GusttyAgentInfo? {
        var ordered = agents
        var needingAttention = false
        switch navigation {
        case .next: break
        case .previous: ordered.reverse()
        case .nextAttention(let sort):
            ordered = sections(agents, sort: sort, arrivalOrder: arrivalOrder).flatMap(\.agents)
            needingAttention = true
        }
        let start = terminalID.flatMap { id in ordered.firstIndex { $0.terminalID == id } }.map { $0 + 1 } ?? 0
        return (ordered.dropFirst(start) + ordered.prefix(start)).first {
            (!needingAttention || $0.needsAttention) && $0.terminalID != terminalID
        }
    }
}
