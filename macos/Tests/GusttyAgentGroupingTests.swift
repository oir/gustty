import Foundation
import Testing
@testable import Ghostty

struct GusttyAgentGroupingTests {
    private func agent(_ status: GusttyAgentStatus, unseen: Bool = false, detail: String? = nil) -> GusttyAgentInfo {
        .init(id: UUID(), terminalID: UUID(), tabID: UUID(), windowID: UUID(), name: "Agent", source: "codex",
              status: status, statusDetail: detail, hasUnseenCompletion: unseen)
    }

    @Test func fixedOrderSurvivesActivityChangesAndModeSwitches() {
        var agents = [agent(.done), agent(.working), agent(.blocked), agent(.done, unseen: true), agent(.unknown)]
        let originalIDs = agents.map(\.id)
        let flat = GusttyAgentGrouping.sections(agents, sort: .fixed)
        #expect(flat.count == 1 && flat[0].id == nil)
        #expect(flat[0].agents.map(\.id) == originalIDs)
        _ = GusttyAgentGrouping.sections(agents, sort: .priority)
        agents[0].status = .blocked
        agents[1].status = .done
        agents[1].hasUnseenCompletion = true
        #expect(GusttyAgentGrouping.sections(agents, sort: .fixed).flatMap(\.agents).map(\.id) == originalIDs)
    }

    @Test func priorityGroupsFallBackToRegistrationOrderWithoutArrivalHistory() {
        let agents = [agent(.working), agent(.unknown), agent(.done), agent(.blocked),
                      agent(.working), agent(.done, unseen: true), agent(.blocked)]
        let sections = GusttyAgentGrouping.sections(agents, sort: GusttyAppearance().agentSort)
        #expect(sections.map(\.id) == [.needsInput, .done, .working, .idle, .other])
        #expect(sections.map { $0.agents.map(\.id) } == [
            [agents[3].id, agents[6].id], [agents[5].id], [agents[0].id, agents[4].id], [agents[2].id], [agents[1].id]
        ])
    }

    @Test func acknowledgedCompletionMovesToIdleWithoutChangingProviderState() {
        var finished = agent(.done, unseen: true)
        #expect(GusttyAgentGroup.containing(finished) == .done)
        finished.hasUnseenCompletion = false
        #expect(GusttyAgentGroup.containing(finished) == .idle)
        #expect(GusttyAgentGrouping.statusText(finished, sort: .priority) == "Idle")
        #expect(GusttyAgentGrouping.statusText(finished, sort: .fixed) == "Done")
        #expect(finished.status == .done)
        finished.status = .working
        #expect(GusttyAgentGroup.containing(finished) == .working)
        #expect(!GusttyAgentGrouping.isIdle(finished, sort: .priority))
    }

    @Test func unknownAndRestoredDetailsAreNotClassifiedAsIdle() {
        for detail in [nil, "Restored", "Interrupted", "No recent report", "Waiting for hooks", "Ready"] {
            let unknown = agent(.unknown, detail: detail)
            #expect(GusttyAgentGroup.containing(unknown) == .other)
            #expect(GusttyAgentGrouping.statusText(unknown, sort: .priority) == (detail ?? "Unknown"))
        }
        let blocked = agent(.blocked, detail: "Needs input")
        #expect(GusttyAgentGrouping.statusText(blocked, sort: .priority) == "Needs input")
    }

    @Test func emptyGroupsAreOmittedAndSortValuesValidateAndReset() {
        #expect(GusttyAgentGrouping.sections([], sort: .priority).isEmpty)
        #expect(GusttyAgentGrouping.sections([], sort: .fixed).isEmpty)
        #expect(GusttyAgentGrouping.sections([agent(.working)], sort: .priority).map(\.id) == [.working])
        var appearance = GusttyAppearance()
        #expect(appearance.apply(key: "gustty-agent-sort", value: "priority") == nil)
        for invalid in [nil, "recent", "PRIORITY"] {
            #expect(appearance.apply(key: "gustty-agent-sort", value: invalid) != nil)
            #expect(appearance.agentSort == .priority)
        }
        #expect(appearance.apply(key: "gustty-agent-sort", value: "fixed") == nil)
        #expect(appearance.agentSort == .fixed)
        #expect(appearance.apply(key: "gustty-agent-sort", value: "") == nil)
        #expect(appearance.agentSort == .priority)
    }

    @Test func attentionNavigationFollowsSidebarOrderAndWrapsPastTheCurrentPane() {
        let agents = [agent(.working), agent(.done, unseen: true), agent(.blocked), agent(.done), agent(.blocked)]
        func next(_ sort: GusttyAppearance.AgentSort, after index: Int?) -> UUID? {
            GusttyAgentGrouping.agent(in: agents, navigation: .nextAttention(sort: sort),
                after: index.map { agents[$0].terminalID })?.id
        }
        #expect(next(.fixed, after: nil) == agents[1].id)
        #expect(next(.priority, after: nil) == agents[2].id)
        #expect(next(.fixed, after: 1) == agents[2].id)
        #expect(next(.priority, after: 2) == agents[4].id)
        #expect(next(.priority, after: 4) == agents[1].id)
        #expect(next(.fixed, after: 4) == agents[1].id)
        #expect(next(.fixed, after: 3) == agents[4].id, "Seen Done remains a cursor without being a target")
    }

    @Test func attentionNavigationIgnoresSeenResultsAndRestoredOrWorkingAgents() {
        let quiet = [agent(.done), agent(.working), agent(.unknown, detail: "Restored"),
                     agent(.unknown, detail: "Interrupted")]
        for sort in [GusttyAppearance.AgentSort.fixed, .priority] {
            #expect(GusttyAgentGrouping.agent(in: [], navigation: .nextAttention(sort: sort), after: nil) == nil)
            #expect(GusttyAgentGrouping.agent(in: quiet, navigation: .nextAttention(sort: sort), after: nil) == nil)
            let blocked = agent(.blocked)
            #expect(GusttyAgentGrouping.agent(in: quiet + [blocked], navigation: .nextAttention(sort: sort),
                after: blocked.terminalID) == nil, "Do not keep returning to the only blocked pane")
            #expect(GusttyAgentGrouping.agent(in: [blocked], navigation: .nextAttention(sort: sort), after: UUID())?.id == blocked.id)
        }
    }

    @Test func allAgentNavigationKeepsFixedOrderThroughActivityChangesInBothDirections() {
        for (navigation, order) in [(GusttyAgentGrouping.Navigation.next, [0, 1, 2, 3, 4, 5]),
                                    (.previous, [5, 4, 3, 2, 1, 0])] {
            var agents = [agent(.working), agent(.done, unseen: true), agent(.blocked), agent(.done),
                          agent(.unknown, detail: "Restored"), agent(.unknown, detail: "Interrupted")]
            #expect(GusttyAgentGrouping.agent(in: [], navigation: navigation, after: nil) == nil)
            #expect(GusttyAgentGrouping.agent(in: agents, navigation: navigation, after: nil)?.id == agents[order[0]].id)
            #expect(GusttyAgentGrouping.agent(in: agents, navigation: navigation, after: UUID())?.id == agents[order[0]].id,
                    "An untracked pane starts at the first or last agent according to direction")
            for (offset, index) in order.enumerated() {
                agents[index].hasUnseenCompletion = false
                agents[(index + 1) % agents.count].status = .blocked
                agents[(index + 2) % agents.count].status = .working
                let next = GusttyAgentGrouping.agent(in: agents, navigation: navigation, after: agents[index].terminalID)
                #expect(next?.id == agents[order[(offset + 1) % order.count]].id)
            }
            #expect(GusttyAgentGrouping.agent(in: [agents[0]], navigation: navigation, after: agents[0].terminalID) == nil)
            #expect(GusttyAgentGrouping.agent(in: [agents[0]], navigation: navigation, after: nil)?.id == agents[0].id)
        }
    }
}
