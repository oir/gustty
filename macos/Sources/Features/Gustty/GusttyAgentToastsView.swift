import SwiftUI

/// An in-window overlay: status changes never activate a window or take focus.
/// Only the key window draws toasts for agents in its own native tab group.
struct GusttyAgentToastsView: View {
    @ObservedObject var store: GusttyAgentStore
    @ObservedObject var windows: GusttyWindowController = .shared
    let tabID: UUID
    @Environment(\.controlActiveState) private var activeState
    @State private var errorMessage: String?

    var body: some View {
        VStack(alignment: .trailing, spacing: 8) {
            if activeState == .key {
                ForEach(store.toasts(in: windows.windowID(containing: tabID))) { toast in
                    if let agent = store.agents.first(where: { $0.id == toast.agentID }) {
                        let presentation = store.presentation(for: agent)
                        let statusText = toast.status == .done ? "finished" : (toast.status == .error ? "reported an error" : "needs input")
                        HStack(alignment: .top, spacing: 8) {
                            Button { visit(agent.id) } label: {
                                HStack(alignment: .top, spacing: 10) {
                                    Image(systemName: toast.status == .done ? "checkmark.circle.fill" : "exclamationmark.circle.fill")
                                        .foregroundColor(toast.status == .done ? .green : .orange)
                                    VStack(alignment: .leading, spacing: 4) {
                                        Text("\(presentation.title) \(statusText)")
                                            .fontWeight(.medium).lineLimit(1)
                                        if let project = presentation.project {
                                            Text(project).font(.caption).foregroundColor(.secondary).lineLimit(1)
                                        }
                                    }
                                    Spacer(minLength: 0)
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .backport.pointerStyle(.link)
                            .help("Show agent terminal")
                            .accessibilityLabel([presentation.title, presentation.project, statusText, "Show terminal"]
                                .compactMap { $0 }.joined(separator: ". "))
                            .accessibilityIdentifier("gustty-toast-\(agent.id.uuidString)")
                            Button { store.dismissToast(toast.id) } label: {
                                Image(systemName: "xmark").font(.caption).padding(3)
                            }
                            .buttonStyle(.borderless)
                            .help("Dismiss notification")
                            .accessibilityLabel("Dismiss notification")
                            .accessibilityIdentifier("gustty-dismiss-toast-\(agent.id.uuidString)")
                        }
                        .padding(12)
                        .frame(width: 300)
                        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10))
                        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Color.primary.opacity(0.12)))
                        .shadow(color: .black.opacity(0.15), radius: 6, y: 2)
                    }
                }
            }
        }
        .padding(12)
        .alert("Could Not Focus Agent", isPresented: Binding(
            get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } }
        )) { Button("OK") { errorMessage = nil } } message: { Text(errorMessage ?? "") }
    }

    private func visit(_ id: UUID) {
        Task { @MainActor in
            let result = await store.focus(id)
            if !result.ok { errorMessage = result.error?.message }
        }
    }
}
