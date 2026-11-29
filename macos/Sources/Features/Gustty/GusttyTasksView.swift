import SwiftUI

@MainActor
struct GusttyTasksView: View {
    @ObservedObject var store: GusttyTasksStore
    @ObservedObject var state: GusttyTasksState
    let focus: () -> Void
    let focusChanged: (Bool) -> Void
    @FocusState private var editing: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text("Session tasks").font(.title3.weight(.semibold))
                        .accessibilityIdentifier("gustty-tasks-heading")
                    Spacer(minLength: 0)
                    Text("\(store.tasks.filter { !$0.isComplete }.count) open")
                        .font(.caption).foregroundColor(.secondary)
                }
                .onTapGesture(perform: focus)
                Text("Shared across panes · Cleared when Gustty quits")
                    .font(.caption).foregroundColor(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                HStack {
                    TextField("Add a task", text: $state.draft)
                        .textFieldStyle(.roundedBorder)
                        .focused($editing)
                        .onSubmit(addTask)
                        .onChange(of: editing, perform: focusChanged)
                        .accessibilityIdentifier("gustty-tasks-draft")
                    Button("Add", action: addTask)
                        .disabled(state.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        .accessibilityIdentifier("gustty-tasks-add")
                }
                if let error = state.error {
                    Text(error).font(.caption).foregroundColor(.red)
                        .accessibilityIdentifier("gustty-tasks-error")
                }
            }
            .padding(20)
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 8) {
                    if store.tasks.isEmpty {
                        Text("No tasks yet").font(.headline).foregroundColor(.secondary)
                            .padding(.vertical, 20)
                            .accessibilityIdentifier("gustty-tasks-empty")
                    }
                    ForEach(store.tasks) { task in
                        GusttyTaskRow(task: task) {
                            focus()
                            do { try store.setComplete(task.id, !task.isComplete); state.error = nil } catch { state.error = error.localizedDescription }
                        }
                    }
                }
                .padding(20)
                .frame(maxWidth: .infinity, alignment: .topLeading)
            }
            .accessibilityIdentifier("gustty-tasks-list")
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Color(nsColor: .textBackgroundColor))
    }

    private func addTask() {
        do {
            try store.add(state.draft)
            state.draft = ""
            state.error = nil
            editing = true
        } catch { state.error = error.localizedDescription }
    }
}

private struct GusttyTaskRow: View {
    let task: GusttyTask
    let toggle: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: toggle) {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: task.isComplete ? "checkmark.circle.fill" : "circle")
                    .foregroundColor(task.isComplete ? .green : .secondary)
                Text(task.title)
                    .strikethrough(task.isComplete)
                    .foregroundColor(task.isComplete ? .secondary : .primary)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(12)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .background(Color.secondary.opacity(hovering ? 0.1 : 0.04), in: RoundedRectangle(cornerRadius: 8))
        .onHover { hovering = $0 }
        .help(task.isComplete ? "Reopen task" : "Complete task")
        .accessibilityLabel(task.title)
        .accessibilityValue(task.isComplete ? "Complete" : "Open")
        .accessibilityIdentifier("gustty-task-\(task.id)")
    }
}
