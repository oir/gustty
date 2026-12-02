import Combine
import Foundation
import Testing
@testable import Ghostty

@MainActor
struct GusttyControlRouterTests {
    @Test func rejectsInvalidRequestsBeforeLookingUpTargetsOrMutatingStores() async {
        let agents = GusttyAgentStore.shared.agents
        var changes = 0
        let observer = GusttyTerminalRegistry.shared.changes.sink { changes += 1 }
        defer { observer.cancel() }
        for request in [GusttyControlRequest(command: "focus"),
                        .init(command: "windows.create", workingDirectory: "/missing", agentID: UUID()),
                        .init(command: "tabs.close", windowID: UUID(), tabID: UUID()),
                        .init(command: "panes.resize", paneID: UUID(), direction: "left", amount: 0),
                        .init(command: "agents.remove", agentID: UUID(), resumeToken: UUID()),
                        .init(command: "agents.claim-resume", terminalID: UUID(), processID: 42, resumeToken: UUID(), amount: 1)] {
            #expect(await GusttyControlRouter.execute(request).error?.code == "invalid_request")
        }
        #expect(await GusttyControlRouter.execute(.init(version: 2, command: "unknown")).error?.code == "unsupported_version")
        #expect(await GusttyControlRouter.execute(.init(command: "panes.future")).error?.code == "unknown_command")
        #expect(GusttyAgentStore.shared.agents == agents)
        #expect(changes == 0)
    }
}
