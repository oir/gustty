import SwiftUI

@MainActor
struct SessionTasksView: View {
    @ObservedObject var store: TasksModel
    @ObservedObject var state: TasksDraft
    var theme: any GusttyThemeV3
    let focus: () -> Void
    let focusChanged: (Bool) -> Void
    @FocusState private var editing: Bool

    private var foreground: Color { Color(nsColor: theme.foreground) }
    private var secondary: Color { foreground.opacity(0.65) }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text("Extension tasks").font(.title3.weight(.semibold))
                        .accessibilityIdentifier("gustty-extension-tasks-heading")
                    Spacer(minLength: 0)
                    Text("\(store.tasks.filter { !$0.isComplete }.count) open")
                        .font(.caption).foregroundColor(secondary)
                }
                .onTapGesture(perform: focus)
                Text("Shared across extension panes · Cleared when Gustty quits")
                    .font(.caption).foregroundColor(secondary)
                    .fixedSize(horizontal: false, vertical: true)
                HStack {
                    TextField("Add a task", text: $state.draft)
                        .textFieldStyle(.plain)
                        .padding(8)
                        .background(foreground.opacity(0.05), in: RoundedRectangle(cornerRadius: 6))
                        .overlay(RoundedRectangle(cornerRadius: 6).stroke(foreground.opacity(0.15)))
                        .focused($editing)
                        .onSubmit(addTask)
                        .onChange(of: editing, perform: focusChanged)
                        .accessibilityIdentifier("gustty-extension-tasks-draft")
                    Button("Add", action: addTask)
                        .disabled(state.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        .accessibilityIdentifier("gustty-extension-tasks-add")
                }
                if let error = state.error {
                    Text(error).font(.caption).foregroundColor(Color(nsColor: theme.palette[1]))
                        .accessibilityIdentifier("gustty-extension-tasks-error")
                }
            }
            .padding(20)
            foreground.opacity(0.15).frame(height: 1)
            ScrollView {
                VStack(alignment: .leading, spacing: 8) {
                    if store.tasks.isEmpty {
                        Text("No tasks yet").font(.headline).foregroundColor(secondary)
                            .padding(.vertical, 20)
                            .accessibilityIdentifier("gustty-extension-tasks-empty")
                    }
                    ForEach(store.tasks) { task in
                        SessionTaskRow(task: task, foreground: foreground, completedColor: Color(nsColor: theme.palette[2])) {
                            focus()
                            do { try store.setComplete(task.id, !task.isComplete); state.error = nil } catch { state.error = error.localizedDescription }
                        }
                    }
                }
                .padding(20)
                .frame(maxWidth: .infinity, alignment: .topLeading)
            }
            .accessibilityIdentifier("gustty-extension-tasks-list")
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .foregroundColor(foreground)
        .tint(Color(nsColor: theme.palette[4]))
        .background(Color(nsColor: theme.background))
    }

    private func addTask() {
        if state.addTask(to: store) { editing = true }
    }
}

private struct SessionTaskRow: View {
    let task: TaskItem
    let foreground: Color
    let completedColor: Color
    let toggle: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: toggle) {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: task.isComplete ? "checkmark.circle.fill" : "circle")
                    .foregroundColor(task.isComplete ? completedColor : foreground.opacity(0.65))
                Text(task.title)
                    .strikethrough(task.isComplete)
                    .foregroundColor(task.isComplete ? foreground.opacity(0.65) : foreground)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(12)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .background(foreground.opacity(hovering ? 0.1 : 0.04), in: RoundedRectangle(cornerRadius: 8))
        .onHover { hovering = $0 }
        .help(task.isComplete ? "Reopen task" : "Complete task")
        .accessibilityLabel(task.title)
        .accessibilityValue(task.isComplete ? "Complete" : "Open")
        .accessibilityIdentifier("gustty-extension-task-\(task.id)")
    }
}
