import SwiftUI

struct GusttyAgentStatusColors: Equatable {
    var working: Color = .blue
    var needsInput: Color = .orange
    var done: Color = .green
}

struct GusttySidebarColors: Equatable {
    let background: Color
    let foreground: Color
    let status: GusttyAgentStatusColors

    var secondary: Color { foreground.opacity(0.65) }
}

/// Agent overview for the native window, with optional utility shortcuts.
struct GusttySidebarView: View {
    @ObservedObject var ghostty: Ghostty.App
    @ObservedObject var controller: TerminalController
    @ObservedObject private var windows: GusttyWindowController = .shared
    @State private var errorMessage: String?
    @State private var busy = false

    private var tabID: UUID { controller.gusttyTabID }
    private var colors: GusttySidebarColors { controller.gusttySidebarColors }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            ScrollView {
                GusttyAgentsView(store: .shared, tabID: tabID, appearance: ghostty.gusttyConfiguration.appearance,
                                  colors: colors)
            }
            ForEach(GusttyUtilityKind.sidebarItems) { kind in
                HStack {
                    Button {
                        guard let id = windows.windowID(containing: tabID) else { return }
                        run(.window(.createTab(window: id, directory: nil, utility: kind)))
                    } label: { Label(kind.title, systemImage: kind.symbol) }
                    .buttonStyle(.borderless)
                    .help("Open \(kind.title) in a new tab")
                    .accessibilityIdentifier("gustty-new-\(kind.rawValue)")
                    Spacer(minLength: 0)
                    Button {
                        guard let controller = windows.controllers[tabID],
                              let id = controller.gusttyLayout?.focusedID ?? controller.focusedSurface?.id else { return }
                        run(.layout(.split(id, .right, utility: kind, focus: true)))
                    } label: { Image(systemName: "rectangle.split.2x1") }
                    .buttonStyle(.borderless)
                    .help("Split \(kind.title) beside the focused pane")
                    .accessibilityLabel("Split \(kind.title) Right")
                    .accessibilityIdentifier("gustty-split-\(kind.rawValue)")
                }
                .foregroundStyle(colors.secondary)
            }
        }
        .padding(12)
        .frame(width: ghostty.gusttyConfiguration.appearance.sidebarWidth)
        .frame(maxHeight: .infinity, alignment: .top)
        .background(colors.background)
        .overlay(alignment: .trailing) { colors.foreground.opacity(0.15).frame(width: 1) }
        .disabled(busy)
        .alert("Could Not Open Utility", isPresented: Binding(
            get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } }
        )) { Button("OK") { errorMessage = nil } } message: { Text(errorMessage ?? "") }
    }

    private func run(_ command: GusttyControlCommand) {
        busy = true
        Task { @MainActor in
            let response = await GusttyControlRouter.execute(command)
            busy = false
            if !response.ok { errorMessage = response.error?.message }
        }
    }
}
