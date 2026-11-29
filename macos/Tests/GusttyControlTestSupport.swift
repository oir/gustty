import Foundation
@testable import Ghostty

/// Existing model regressions exercise the same wire parser as the socket,
/// then run against their isolated store rather than the application's globals.
func gusttyValidationFailure(_ request: GusttyControlRequest) -> GusttyControlResponse? {
    do { _ = try GusttyControlCommand.parse(request); return nil } catch let error as GusttyControlResponse.Failure { return .init(ok: false, error: error) } catch { return .failure("invalid_request", "Invalid test request") }
}

@MainActor
private func gusttyTestResponse(_ request: GusttyControlRequest,
                                operation: (GusttyControlCommand) async -> GusttyControlResponse) async -> GusttyControlResponse {
    do { return await operation(try .parse(request)) } catch let error as GusttyControlResponse.Failure { return .init(ok: false, error: error) } catch { return .failure("invalid_request", "Invalid test request") }
}

extension GusttyTerminalRegistry {
    func execute(_ request: GusttyControlRequest) async -> GusttyControlResponse {
        await gusttyTestResponse(request) {
            guard case .terminal(let command) = $0 else { return .failure("unknown_command", "Expected terminal command") }
            return await execute(command)
        }
    }
}

extension GusttyAgentStore {
    func execute(_ request: GusttyControlRequest) async -> GusttyControlResponse {
        await gusttyTestResponse(request) {
            guard case .agent(let command) = $0 else { return .failure("unknown_command", "Expected agent command") }
            return await execute(command)
        }
    }
}

extension GusttyPaneRegistry {
    func execute(_ request: GusttyControlRequest) async -> GusttyControlResponse {
        await gusttyTestResponse(request) {
            if case .close(.pane(let id)) = $0 { return closeUtility(id) }
            guard case .pane(let command) = $0 else { return .failure("unknown_command", "Expected pane command") }
            return await execute(command)
        }
    }

    func executeAgenda(_ request: GusttyControlRequest, store: GusttyAgendaStore? = nil) async -> GusttyControlResponse {
        await gusttyTestResponse(request) {
            guard case .agenda(let command) = $0 else { return .failure("unknown_command", "Expected agenda command") }
            return await executeAgenda(command, store: store)
        }
    }
}

extension GusttyTasksStore {
    func execute(_ request: GusttyControlRequest) -> GusttyControlResponse {
        do {
            guard case .tasks(let command) = try GusttyControlCommand.parse(request) else {
                return .failure("unknown_command", "Expected task command")
            }
            return execute(command)
        } catch let error as GusttyControlResponse.Failure { return .init(ok: false, error: error) } catch { return .failure("invalid_request", "Invalid test request") }
    }
}

extension GusttyPaneEditing {
    static func applying<Leaf>(_ request: GusttyControlRequest, to tree: SplitTree<Leaf>, bounds: CGRect) throws -> SplitTree<Leaf>
    where Leaf.ID == UUID {
        guard case .edit(let command) = try GusttyControlCommand.parse(request) else {
            throw GusttyControlResponse.Failure(code: "unknown_command", message: "Expected editing command")
        }
        return try applying(command, to: tree, bounds: bounds)
    }
}
