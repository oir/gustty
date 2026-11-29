import Foundation
import Testing
@testable import Ghostty

struct GusttyCloseCommandsTests {
    @Test func closeRequiresOneExplicitTargetAndHasNoForceOption() throws {
        let id = UUID()
        for kind in ["panes", "tabs", "windows"] {
            let request = try GusttyCLI.parse([kind, "close", id.uuidString], environment: [:]).request
            #expect(gusttyValidationFailure(request) == nil)
            for args in [[kind, "close"], [kind, "close", "current"], [kind, "close", id.uuidString, "--force"]] {
                #expect(throws: (any Error).self) { try GusttyCLI.parse(args, environment: [:]) }
            }
        }
        for request in [GusttyControlRequest(command: "panes.close", terminalID: id),
                        .init(command: "panes.close", paneID: id, targetPaneID: UUID()),
                        .init(command: "panes.close", paneID: id, amount: 1),
                        .init(command: "tabs.close", windowID: id, tabID: id),
                        .init(command: "windows.close", windowID: id, workingDirectory: "/tmp"),
                        .init(command: "windows.close", windowID: id, amount: 1)] {
            #expect(gusttyValidationFailure(request)?.error?.code == "invalid_request")
        }
        #expect(gusttyValidationFailure(.init(version: 2, command: "panes.close", paneID: id))?
            .error?.code == "unsupported_version")
    }

    @Test func pendingConfirmationIsDistinctFromCompletedClosureOnTheWire() throws {
        for status in [GusttyControlResponse.CloseStatus.closed, .confirmationPending] {
            let response = GusttyControlResponse(ok: true, closeStatus: status)
            let data = try response.encoded()
            let decoded = try JSONDecoder().decode(GusttyControlResponse.self, from: data)
            #expect(decoded.ok && decoded.closeStatus == status)
            let object = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
            #expect(object["closeStatus"] as? String == status.rawValue)
        }
    }
}
