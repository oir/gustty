import Combine
import Foundation

struct GusttyTask: Codable, Equatable, Identifiable, Sendable {
    let id: UUID
    let title: String
    var isComplete = false
}

/// Shared session data outlives any individual task pane. UI and CLI use the
/// same mutations; data changes never activate a window or move keyboard focus.
@MainActor
final class GusttyTasksStore: ObservableObject {
    static let shared = GusttyTasksStore()
    @Published private(set) var tasks: [GusttyTask] = []

    enum StoreError: Error, LocalizedError {
        case invalidTitle, notFound, full
        var errorDescription: String? {
            switch self {
            case .invalidTitle: "Use a task title of 1–200 characters without control characters."
            case .notFound: "No task with that ID."
            case .full: "This session already has 1,000 tasks."
            }
        }
        var code: String {
            switch self {
            case .invalidTitle: "invalid_title"
            case .notFound: "task_not_found"
            case .full: "task_limit"
            }
        }
    }

    @discardableResult
    func add(_ title: String) throws -> GusttyTask {
        let title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty, title.count <= 200, title.rangeOfCharacter(from: .controlCharacters) == nil else {
            throw StoreError.invalidTitle
        }
        guard tasks.count < 1_000 else { throw StoreError.full }
        let task = GusttyTask(id: UUID(), title: title)
        tasks.append(task)
        return task
    }

    @discardableResult
    func setComplete(_ id: UUID, _ complete: Bool) throws -> GusttyTask {
        guard let index = tasks.firstIndex(where: { $0.id == id }) else { throw StoreError.notFound }
        if tasks[index].isComplete != complete { tasks[index].isComplete = complete }
        return tasks[index]
    }

    func execute(_ command: GusttyControlCommand.Tasks) -> GusttyControlResponse {
        do {
            switch command {
            case .list: return .init(ok: true, tasks: tasks)
            case .add(let title): return .init(ok: true, task: try add(title))
            case .setComplete(let id, let complete): return .init(ok: true, task: try setComplete(id, complete))
            }
        } catch let error as StoreError {
            return .failure(error.code, error.localizedDescription)
        } catch {
            return .failure("task_failed", "The task could not be updated")
        }
    }
}
