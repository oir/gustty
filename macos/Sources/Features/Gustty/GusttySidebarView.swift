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

/// Agent overview for the native window.
struct GusttySidebarView: View {
    @ObservedObject var ghostty: Ghostty.App
    @ObservedObject var controller: TerminalController

    private var tabID: UUID { controller.gusttyTabID }
    private var colors: GusttySidebarColors { controller.gusttySidebarColors }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            ScrollView {
                GusttyAgentsView(store: .shared, tabID: tabID, appearance: ghostty.gusttyConfiguration.appearance,
                                  colors: colors)
            }
        }
        .padding(12)
        .frame(width: ghostty.gusttyConfiguration.appearance.sidebarWidth)
        .frame(maxHeight: .infinity, alignment: .top)
        .background(colors.background)
        .overlay(alignment: .trailing) { colors.foreground.opacity(0.15).frame(width: 1) }
    }
}
