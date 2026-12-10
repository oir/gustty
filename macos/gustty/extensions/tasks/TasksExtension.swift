import AppKit
import SwiftUI

/// All task data and presentation live in this separately compiled module.
/// A single instance serves every pane opened from the same bundle.
@MainActor
final class TasksExtension: NSObject, GusttyUtilityExtensionV3 {
    let apiVersion = 3
    let identifier = "example.gustty.session-tasks"
    let title = "Extension Tasks"
    let symbol = "checklist"
    private let model = TasksModel()
    let actions = [["id": "add_task", "title": "Add Task"],
                   ["id": "add_task_and_return", "title": "Add Task and Return to Terminal"]]

    func performAction(_ action: String, in view: NSView) {
        guard let view = view as? TasksHostingView else { return }
        switch action {
        case "add_task": view.draft.addTask(to: model)
        case "add_task_and_return":
            if view.draft.addTask(to: model) { view.context.backToTerminal?() }
        default: break
        }
    }

    static func createExtension() -> any GusttyUtilityExtensionV3 { TasksExtension() }

    func themeDidChange(_ theme: any GusttyThemeV3, in view: NSView) {
        (view as? TasksHostingView)?.rootView.theme = theme
    }

    func makeView(context: any GusttyUtilityContextV3) -> NSView {
        makeView(context: context, restorationState: Data())
    }

    func makeView(context: any GusttyUtilityContextV3, restorationState: Data) -> NSView {
        let draft = TasksDraft()
        if restorationState.count <= 64 * 1024,
           let saved = try? JSONDecoder().decode(SavedDraft.self, from: restorationState), saved.version == 1 {
            draft.draft = saved.draft
        }
        // A context is per pane. Shared task data is deliberately not restored
        // from this snapshot; the sample's task list remains session-only.
        draft.didChange = { context.restorationStateDidChange?() }
        return TasksHostingView(model: model, draft: draft, context: context)
    }

    func restorationState(for view: NSView) -> Data? {
        guard let view = view as? TasksHostingView else { return nil }
        return try? JSONEncoder().encode(SavedDraft(draft: view.draft.draft))
    }

    func hasUnsavedChanges(in view: NSView) -> Bool {
        (view as? TasksHostingView)?.draft.draft.isEmpty == false
    }

    func viewWillClose(_ view: NSView) {
        // Release per-view observers/callbacks; retain the draft for restoration.
        (view as? TasksHostingView)?.draft.didChange = nil
    }

    private struct SavedDraft: Codable {
        var version = 1
        let draft: String
    }

    func handleCommand(_ request: Data, in view: NSView) -> Data {
        do {
            guard let view = view as? TasksHostingView else { throw TasksModel.Failure("Unknown extension view") }
            let input = try JSONDecoder().decode(Command.self, from: request)
            switch input.action {
            case "get-context":
                return try JSONEncoder().encode(Result(ok: true, paneID: view.context.paneID,
                                                       initialWorkingDirectory: view.context.initialWorkingDirectory,
                                                       isFocused: view.context.isFocused))
            case "notify":
                guard let title = input.title, let message = input.message else {
                    throw TasksModel.Failure("Supply a title and message")
                }
                let accepted = view.context.notify?(title: title, message: message) ?? false
                return try JSONEncoder().encode(Result(ok: true, accepted: accepted))
            case "dismiss-notification":
                view.context.dismissNotification?()
                return try JSONEncoder().encode(Result(ok: true))
            case "get-draft": return try JSONEncoder().encode(Result(ok: true, draft: view.draft.draft))
            case "set-draft":
                guard let draft = input.draft else { throw TasksModel.Failure("Supply a draft") }
                view.draft.draft = draft
                return try JSONEncoder().encode(Result(ok: true, draft: draft))
            case "list": return try JSONEncoder().encode(Result(ok: true, tasks: model.tasks))
            case "add":
                guard let title = input.title else { throw TasksModel.Failure("Supply a task title") }
                return try JSONEncoder().encode(Result(ok: true, task: model.add(title)))
            case "set-complete":
                guard let id = input.id, let complete = input.complete else { throw TasksModel.Failure("Supply id and complete") }
                return try JSONEncoder().encode(Result(ok: true, task: model.setComplete(id, complete)))
            default: throw TasksModel.Failure("Use action list, add, set-complete, get-draft, set-draft, get-context, notify or dismiss-notification")
            }
        } catch {
            // The bundle owns command validation and domain errors.
            return (try? JSONEncoder().encode(Result(ok: false, error: error.localizedDescription))) ?? Data(#"{"ok":false}"#.utf8)
        }
    }

    private struct Command: Decodable {
        let action: String
        var title: String?
        var message: String?
        var id: UUID?
        var complete: Bool?
        var draft: String?
    }

    private struct Result: Encodable {
        let ok: Bool
        var tasks: [TaskItem]?
        var task: TaskItem?
        var error: String?
        var draft: String?
        var paneID: UUID?
        var initialWorkingDirectory: String?
        var isFocused: Bool?
        var accepted: Bool?
    }
}

struct TaskItem: Codable, Identifiable {
    let id: UUID
    let title: String
    var isComplete = false
}

@MainActor
final class TasksDraft: ObservableObject {
    @Published var draft = "" { didSet { if draft != oldValue { didChange?() } } }
    @Published var error: String?
    var didChange: (() -> Void)?

    @discardableResult
    func addTask(to model: TasksModel) -> Bool {
        do {
            try model.add(draft)
            draft = ""
            error = nil
            return true
        } catch {
            self.error = error.localizedDescription
            return false
        }
    }
}

@MainActor
private final class TasksHostingView: NSHostingView<SessionTasksView> {
    let draft: TasksDraft
    let context: any GusttyUtilityContextV3

    init(model: TasksModel, draft: TasksDraft, context: any GusttyUtilityContextV3) {
        self.draft = draft
        self.context = context
        super.init(rootView: SessionTasksView(store: model, state: draft, theme: context.theme,
                                            focus: { context.focusContent() },
                                            focusChanged: { context.contentFocusChanged($0) }))
        sizingOptions = []
    }

    @available(*, unavailable)
    required init(rootView: SessionTasksView) { fatalError("Use init(model:draft:context:)") }
    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("Use init(model:draft:context:)") }
}

@MainActor
final class TasksModel: ObservableObject {
    @Published private(set) var tasks: [TaskItem] = []

    struct Failure: Error, LocalizedError {
        let message: String
        init(_ message: String) { self.message = message }
        var errorDescription: String? { message }
    }

    @discardableResult
    func add(_ title: String) throws -> TaskItem {
        let title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty, title.count <= 200, title.rangeOfCharacter(from: .controlCharacters) == nil else {
            throw Failure("Use a task title of 1–200 characters without control characters")
        }
        guard tasks.count < 1000 else { throw Failure("This session already has 1,000 tasks") }
        let task = TaskItem(id: UUID(), title: title)
        tasks.append(task)
        return task
    }

    @discardableResult
    func setComplete(_ id: UUID, _ complete: Bool) throws -> TaskItem {
        guard let index = tasks.firstIndex(where: { $0.id == id }) else { throw Failure("No task with that ID") }
        if tasks[index].isComplete != complete { tasks[index].isComplete = complete }
        return tasks[index]
    }
}
