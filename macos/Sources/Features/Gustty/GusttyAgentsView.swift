import SwiftUI

/// All tabs in this native window remain represented; updates never take focus.
struct GusttyAgentsView: View {
    @ObservedObject var store: GusttyAgentStore
    @ObservedObject var windows: GusttyWindowController = .shared
    let tabID: UUID
    var appearance = GusttyAppearance()
    let colors: GusttySidebarColors
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var focusedTerminalID: UUID?
    @State private var busy = false
    @State private var errorMessage: String?

    private var windowID: UUID? { windows.windowID(containing: tabID) }

    private var visibleAgents: [GusttyAgentInfo] { store.agents(in: windowID) }

    private var isCompact: Bool { appearance.agentDensity == .compact }
    private var rowSpacing: CGFloat {
        switch appearance.agentDensity {
        case .comfortable: 8
        case .tight: 4
        case .compact: 2
        }
    }
    private var compactStatusWidth: CGFloat {
        // Sidebar and row padding, plus any visible icons and their gaps.
        let available = appearance.sidebarWidth - 40
            - (appearance.agentIcon == .none ? 0 : 22)
            - (appearance.statusDisplay == .text ? 0 : 18)
        return max(0, available - 6) * 0.48
    }

    var body: some View {
        VStack(alignment: .leading, spacing: rowSpacing) {
            HStack {
                Text("Agents").font(.headline)
                Spacer(minLength: 4)
                if !visibleAgents.isEmpty && visibleAgents.allSatisfy({ $0.source == "fixture" }) {
                    Text("Simulated").font(.caption).foregroundColor(colors.secondary)
                }
            }
            if visibleAgents.isEmpty {
                Text("No agents in this window")
                    .font(.caption).foregroundColor(colors.secondary)
                    .accessibilityIdentifier("gustty-agents-empty")
            }
            ForEach(store.sections(in: windowID, sort: appearance.agentSort)) { section in
                // Keep one layout child per section as activity moves rows and
                // inserts/removes headings. The section owns its full height.
                VStack(alignment: .leading, spacing: rowSpacing) {
                    if let group = section.id { groupHeader(group, count: section.agents.count) }
                    if section.id.map({ !windows.isAgentGroupCollapsed($0, in: windowID) }) ?? true {
                        ForEach(section.agents) { agent in agentRow(agent) }
                    }
                }
            }
        }
        .foregroundStyle(colors.foreground)
        .disabled(busy)
        .onAppear { refreshFocus() }
        .onReceive(GusttyTerminalRegistry.shared.focusChanges
            .merge(with: GusttyTerminalRegistry.shared.changes)
            .receive(on: RunLoop.main)) { refreshFocus() }
        .alert("Could Not Focus Agent", isPresented: Binding(
            get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } }
        )) { Button("OK") { errorMessage = nil } } message: { Text(errorMessage ?? "") }
    }

    private func groupHeader(_ group: GusttyAgentGroup, count: Int) -> some View {
        let collapsed = windows.isAgentGroupCollapsed(group, in: windowID)
        return Button { windows.toggleAgentGroup(group, in: windowID) } label: {
            HStack(spacing: 6) {
                Image(systemName: collapsed ? "chevron.right" : "chevron.down")
                    .font(.system(size: 9, weight: .semibold))
                    .frame(width: 10)
                Text(group.title).fontWeight(.semibold)
                Spacer(minLength: 2)
                Text(String(count)).monospacedDigit()
            }
            .font(.caption)
            .foregroundColor(colors.secondary)
            .padding(.horizontal, 8)
            .padding(.vertical, appearance.agentDensity == .comfortable ? 6 : 4)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(AgentButtonStyle(foreground: colors.foreground))
        .focusable(false)
        .accessibilityLabel(group.title)
        .accessibilityValue("\(count) \(count == 1 ? "agent" : "agents"), \(collapsed ? "Collapsed" : "Expanded")")
        .accessibilityHint(collapsed ? "Show agents in this section" : "Hide agents in this section")
        .accessibilityIdentifier("gustty-agent-group-\(group.rawValue)")
    }

    private func agentRow(_ agent: GusttyAgentInfo) -> some View {
        let presentation = store.presentation(for: agent)
        let title = appearance.agentLabel == .title ? presentation.title
            : (agent.source == "fixture" ? agent.name : agent.sourceLabel)
        let project = appearance.showFolder ? presentation.project : nil
        let tabTitle = windows.title(of: agent.tabID)
        let statusText = GusttyAgentGrouping.statusText(agent, sort: appearance.agentSort)
        let idle = GusttyAgentGrouping.isIdle(agent, sort: appearance.agentSort)
        let showStatus = appearance.statusDisplay != .icons
        let selected = agent.terminalID == focusedTerminalID
        return Button { focus(agent.id) } label: {
            HStack(alignment: isCompact ? .center : .top, spacing: isCompact ? 6 : 8) {
                if appearance.agentIcon != .none {
                    providerIcon(agent.source)
                        .padding(.top, isCompact ? 0 : 2)
                        .accessibilityHidden(true)
                }
                if isCompact {
                    agentTitle(agent, title: title, project: project, idle: idle)
                    Spacer(minLength: 0)
                    if showStatus {
                        Text(statusText).font(.caption).lineLimit(1)
                            .foregroundColor(idle ? colors.secondary : color(agent.status))
                            .frame(maxWidth: compactStatusWidth, alignment: .trailing)
                            .fixedSize(horizontal: true, vertical: false)
                            .layoutPriority(1)
                    }
                } else {
                    VStack(alignment: .leading, spacing: 3) {
                        agentTitle(agent, title: title, project: nil, idle: idle)
                        agentMetadata(project: project, status: statusText, color: idle ? colors.secondary : color(agent.status))
                    }
                    Spacer(minLength: 0)
                }
                if appearance.statusDisplay != .text {
                    statusIndicator(agent)
                        .foregroundColor(idle ? colors.secondary : color(agent.status))
                        .padding(.top, isCompact ? 0 : 3)
                        .accessibilityHidden(true)
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, appearance.agentDensity == .comfortable ? 8 : 6)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(AgentButtonStyle(foreground: colors.foreground, selected: selected,
                                     markerInset: isCompact ? 5 : 8))
        .focusable(false)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityLabel(title)
        .accessibilityValue([idle ? "Idle" : agent.status.label, project, agent.sourceLabel]
            .compactMap { $0 }.joined(separator: ", ")
            + (agent.hasUnseenCompletion ? ", Unseen completion" : ""))
        .accessibilityHint("Show agent terminal. \(agent.statusDetail ?? "")")
        .accessibilityIdentifier("gustty-agent-\(agent.id.uuidString)")
        .help([presentation.title, statusText, agent.sourceLabel, presentation.directory, tabTitle,
               agent.hasUnseenCompletion ? "Unseen completion" : nil]
            .compactMap { $0 }.joined(separator: " · "))
    }

    private func agentTitle(_ agent: GusttyAgentInfo, title: String, project: String?, idle: Bool) -> some View {
        HStack(spacing: 4) {
            // One Text keeps the title first and truncates the trailing folder as
            // the sidebar narrows. The tooltip and accessibility keep full values.
            (Text(title).fontWeight(.medium).foregroundColor(idle ? colors.secondary : colors.foreground)
             + Text(project.map { " · \($0)" } ?? "").font(.caption).foregroundColor(colors.secondary))
                .lineLimit(1)
                .truncationMode(.tail)
            if agent.hasUnseenCompletion,
               appearance.agentSort == .fixed || appearance.statusDisplay == .text {
                Circle().fill(colors.status.done).frame(width: 6, height: 6)
                    .accessibilityHidden(true)
            }
            if agent.source == "fixture", visibleAgents.contains(where: { $0.source != "fixture" }) {
                Text("Simulated").font(.caption2).foregroundColor(colors.secondary)
                    .fixedSize()
            }
        }
    }

    private func agentMetadata(project: String?, status: String, color: Color) -> some View {
        HStack(spacing: 4) {
            if appearance.statusDisplay != .icons {
                Text(status).foregroundColor(color).layoutPriority(1)
            }
            if let project {
                if appearance.statusDisplay != .icons { Text("·").foregroundColor(colors.secondary) }
                Text(project).foregroundColor(colors.secondary)
            } else if appearance.statusDisplay == .icons {
                // Keep two-line row height stable when folders are hidden or unknown.
                Text(" ").accessibilityHidden(true)
            }
        }
        .font(.caption)
        .lineLimit(1)
    }

    private func refreshFocus() {
        // Read after AppKit's responder change, rather than the controller's
        // remembered surface (which can sit behind a utility or search field).
        // Inactive windows keep their responder; the button style dims it.
        guard let controller = windows.controllers[tabID],
              let surface = controller.window?.firstResponder as? Ghostty.SurfaceView,
              controller.surfaceTree.contains(surface), surface.gusttyForegroundUtility == nil else {
            focusedTerminalID = nil
            return
        }
        focusedTerminalID = surface.id
    }

    private func focus(_ id: UUID) {
        busy = true
        Task { @MainActor in
            let result = await store.focus(id)
            busy = false
            if !result.ok { errorMessage = result.error?.message }
        }
    }

    private func providerIcon(_ source: String) -> some View {
        let mono = appearance.agentIcon == .mono
        return Group {
            switch source {
            case "codex":
                Image(mono ? "GusttyCodexMono" : "GusttyCodexColor")
                    .renderingMode(mono ? .template : .original).resizable()
            case "claude":
                Image(mono ? "GusttyClaudeMono" : "GusttyClaudeColor")
                    .renderingMode(mono ? .template : .original).resizable()
            default: Image(systemName: "terminal").resizable().foregroundColor(colors.secondary)
            }
        }
        .scaledToFit()
        .frame(width: 16, height: 16)
    }

    private func color(_ status: GusttyAgentStatus) -> Color {
        switch status {
        case .unknown, .idle: return colors.secondary
        case .working: return colors.status.working
        case .blocked, .error: return colors.status.needsInput
        case .done: return colors.status.done
        }
    }

    private func statusIndicator(_ agent: GusttyAgentInfo) -> some View {
        Group {
            if agent.status == .working && !reduceMotion {
                WorkingSpinner(color: colors.status.working)
            } else {
                Image(systemName: statusSymbol(agent))
                    .font(.system(size: 12))
            }
        }
        .frame(width: 12, height: 12)
    }

    private func statusSymbol(_ agent: GusttyAgentInfo) -> String {
        switch agent.status {
        case .working: return "arrow.triangle.2.circlepath"
        case .blocked: return "exclamationmark.circle.fill"
        case .done: return "checkmark.circle"
        case .idle: return "circle"
        case .error: return "xmark.circle.fill"
        case .unknown:
            switch agent.statusDetail {
            case "Interrupted": return "pause.circle"
            case "Restored": return "bookmark.circle"
            default: return "questionmark.circle"
            }
        }
    }

    /// A common clock keeps staggered/newly visible rows in phase. Timeline
    /// updates stay inside each indicator rather than publishing through the list.
    private struct WorkingSpinner: View {
        let color: Color

        var body: some View {
            TimelineView(.animation) { context in
                let phase = context.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 0.9) / 0.9
                ZStack {
                    Circle().stroke(color.opacity(0.24), lineWidth: 1.6)
                    Circle().trim(from: 0, to: 0.25)
                        .stroke(color, style: StrokeStyle(lineWidth: 1.6, lineCap: .round))
                        .rotationEffect(.degrees(phase * 360 - 90))
                }
            }
            .frame(width: 12, height: 12)
        }
    }

    private struct AgentButtonStyle: ButtonStyle {
        let foreground: Color
        var selected = false
        var markerInset: CGFloat = 8
        @Environment(\.isEnabled) private var isEnabled
        @Environment(\.controlActiveState) private var activeState
        @State private var isHovered = false

        func makeBody(configuration: Configuration) -> some View {
            configuration.label
                .foregroundStyle(foreground)
                .background(
                    RoundedRectangle(cornerRadius: 6)
                        .fill(backgroundColor(isPressed: configuration.isPressed))
                )
                .overlay(alignment: .leading) {
                    if selected {
                        Rectangle()
                            .fill(foreground.opacity(activeState == .inactive ? 0.28 : 0.65))
                            .frame(width: 3)
                            .padding(.vertical, markerInset)
                            .allowsHitTesting(false)
                            .accessibilityHidden(true)
                    }
                }
                .onHover { isHovered = $0 }
                .backport.pointerStyle(.link)
        }

        private func backgroundColor(isPressed: Bool) -> Color {
            guard isEnabled else { return .clear }
            if isPressed { return foreground.opacity(0.2) }
            return isHovered ? foreground.opacity(0.1) : .clear
        }
    }
}
