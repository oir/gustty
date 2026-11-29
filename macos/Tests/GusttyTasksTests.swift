import Foundation
import Testing
@testable import Ghostty

@MainActor
struct GusttyTasksTests {
    @Test func sharedTasksKeepIdentityAndExplicitCompletionIsIdempotent() throws {
        let store = GusttyTasksStore()
        let first = try store.add("  Review changes  ")
        let second = try store.add("Review changes")
        #expect(first.title == "Review changes" && !first.isComplete && first.id != second.id)
        #expect(try store.setComplete(first.id, true).isComplete)
        let completed = store.tasks
        #expect(try store.setComplete(first.id, true).isComplete)
        #expect(store.tasks == completed)
        #expect(try !store.setComplete(first.id, false).isComplete)
        #expect(store.tasks.map(\.id) == [first.id, second.id])
        #expect(GusttyTasksStore().tasks.isEmpty)
    }

    @Test func invalidTitlesAndUnknownIDsDoNotMutateTheList() throws {
        let store = GusttyTasksStore()
        let first = try store.add("Keep this task")
        for title in ["", " \n ", "embedded\nnewline", "tab\there", "null\0here", String(repeating: "x", count: 201)] {
            #expect(throws: GusttyTasksStore.StoreError.self) { try store.add(title) }
        }
        #expect(throws: GusttyTasksStore.StoreError.self) { try store.setComplete(UUID(), true) }
        #expect(store.tasks == [first])
        #expect(try store.add(String(repeating: "é", count: 200)).title.count == 200)
    }

    @Test func sessionCapacityRejectsOverflowWithoutDroppingTasks() throws {
        let store = GusttyTasksStore()
        for index in 0..<1_000 { try store.add("Task \(index)") }
        let before = store.tasks
        #expect(store.execute(.init(command: "tasks.add", name: "Overflow")).error?.code == "task_limit")
        #expect(store.tasks == before)
    }

    @Test func commandsShareTheUIModelAndReturnNoFocusTarget() throws {
        let store = GusttyTasksStore()
        let added = store.execute(.init(command: "tasks.add", name: "From CLI"))
        let task = try #require(added.task)
        #expect(added.ok && added.pane == nil && added.terminal == nil)
        #expect(store.tasks == [task])
        try store.setComplete(task.id, true)
        #expect(store.execute(.init(command: "tasks.list")).tasks?.first?.isComplete == true)
        #expect(store.execute(.init(command: "tasks.reopen", taskID: task.id)).task?.isComplete == false)
        #expect(store.execute(.init(command: "tasks.complete", taskID: task.id)).task?.isComplete == true)
    }

    @Test func malformedRequestsCannotChangeTaskData() {
        let store = GusttyTasksStore()
        for request in [GusttyControlRequest(version: 2, command: "tasks.add", name: "Task"),
                        .init(command: "tasks.list", name: "extra"), .init(command: "tasks.list", taskID: UUID()),
                        .init(command: "tasks.add"), .init(command: "tasks.add", name: "Task", taskID: UUID()),
                        .init(command: "tasks.add", name: "Task", paneID: UUID()),
                        .init(command: "tasks.add", name: "Task", date: "2026-11-13"),
                        .init(command: "tasks.add", name: "Task", eventID: UUID()),
                        .init(command: "tasks.add", windowID: UUID(), name: "Task"),
                        .init(command: "tasks.complete"), .init(command: "tasks.complete", name: "extra", taskID: UUID()),
                        .init(command: "tasks.reopen", terminalID: UUID(), taskID: UUID()),
                        .init(command: "tasks.delete", taskID: UUID())] {
            #expect(!store.execute(request).ok)
            #expect(store.tasks.isEmpty)
        }
    }

    @Test func cliAndWireAddressTasksAndUtilityKindsExplicitly() throws {
        let id = UUID()
        for (args, command) in [(["tasks", "list"], "tasks.list"),
                               (["tasks", "add", "Review changes"], "tasks.add"),
                               (["tasks", "complete", id.uuidString], "tasks.complete"),
                               (["tasks", "reopen", id.uuidString], "tasks.reopen"),
                               (["panes", "add-tasks", id.uuidString], "panes.add-tasks"),
                               (["panes", "split-tasks", id.uuidString, "down"], "panes.split-tasks")] {
            let request = try GusttyCLI.parse(args, environment: [:]).request
            #expect(request.command == command)
            let decoded = try JSONDecoder().decode(GusttyControlRequest.self, from: JSONEncoder().encode(request))
            #expect(decoded.command == request.command && decoded.taskID == request.taskID)
        }
        for args in [["tasks", "list", "extra"], ["tasks", "add"], ["tasks", "complete", "bad-id"],
                     ["tasks", "reopen"], ["panes", "split-tasks", id.uuidString, "diagonal"]] {
            #expect(throws: (any Error).self) { try GusttyCLI.parse(args, environment: [:]) }
        }
        let response = GusttyTasksStore().execute(.init(command: "tasks.add", name: "Task"))
        #expect(try JSONDecoder().decode(GusttyControlResponse.self, from: response.encoded()).task == response.task)
        #expect(GusttyUtilityKind.addCommand("panes.add-tasks") == .tasks)
        #expect(GusttyUtilityKind.splitCommand("panes.split-agenda") == .agenda)
        #expect(GusttyUtilityKind.addCommand("panes.add-unknown") == nil)
    }

    @Test func taskArgumentsAreRejectedByOtherEndpoints() async {
        let id = UUID(), terminals = GusttyTerminalRegistry()
        let panes = GusttyPaneRegistry(terminals: terminals)
        #expect(await terminals.execute(.init(command: "list", taskID: id)).error?.code == "invalid_request")
        #expect(await panes.execute(.init(command: "panes.list", taskID: id)).error?.code == "invalid_request")
        #expect(await panes.executeAgenda(.init(command: "agenda.list", taskID: id)).error?.code == "invalid_request")
        #expect(gusttyValidationFailure(.init(command: "panes.split-tasks", paneID: id,
                                                              direction: "right", taskID: id))?.error?.code == "invalid_request")
    }
}
