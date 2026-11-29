import Foundation

/// The socket's application boundary: validate once, then route typed commands.
enum GusttyControlRouter {
    @MainActor
    static func execute(_ request: GusttyControlRequest) async -> GusttyControlResponse {
        let command: GusttyControlCommand
        do {
            command = try .parse(request)
        } catch let error as GusttyControlResponse.Failure {
            return .init(ok: false, error: error)
        } catch {
            return .failure("invalid_request", "Invalid control request")
        }
        return await execute(command)
    }

    @MainActor
    static func execute(_ command: GusttyControlCommand) async -> GusttyControlResponse {
        if let feature = disabledFeature(command) { return .failure("\(feature)_disabled", "Gustty \(feature) control is disabled in this build") }
        switch command {
        case .terminal(let command): return await GusttyTerminalRegistry.shared.execute(command)
        case .window(let command): return await GusttyWindowController.shared.execute(command)
        case .close(let command): return await GusttyCloseCommands.shared.execute(command)
        case .agent(let command): return await GusttyAgentStore.shared.execute(command)
        case .integration(let command): return GusttyIntegrationStore.shared.execute(command)
        case .pane(let command): return await GusttyPaneRegistry.shared.execute(command)
        case .layout(let command): return await GusttyPaneLayout.execute(command)
        case .edit(let command): return await GusttyPaneEditing.execute(command)
        case .agenda(let command): return await GusttyPaneRegistry.shared.executeAgenda(command)
        case .tasks(let command): return GusttyTasksStore.shared.execute(command)
        case .utility(let command): return GusttyForegroundUtilityStore.shared.execute(command)
        }
    }

    @MainActor
    private static func disabledFeature(_ command: GusttyControlCommand) -> String? {
        guard !GusttyWindowController.isEnabled else { return nil }
        switch command {
        case .terminal: return nil
        case .agent: return "agents"
        case .integration: return "integrations"
        case .window(.createTab(_, _, .some, _)), .pane, .layout, .edit, .agenda, .tasks, .utility: return "panes"
        case .window, .close: return "windows"
        }
    }
}
