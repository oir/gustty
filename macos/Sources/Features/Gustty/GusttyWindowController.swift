import AppKit
import Combine
import GhosttyKit

/// Observes native window groups; AppKit owns tab order, selection and lifetime.
@MainActor
final class GusttyWindowController: ObservableObject {
    static let shared = GusttyWindowController()
    static var isEnabled: Bool {
        #if DEBUG || GUSTTY_LOCAL_BUILD
        true
        #else
        false
        #endif
    }
    static var showsSidebar: Bool {
        isEnabled && ProcessInfo.processInfo.environment["GUSTTY_DISABLE_SIDEBAR"] != "1"
    }

    @Published private(set) var windows: [GusttyWindowInfo] = []
    @Published private(set) var tabs: [GusttyTabInfo] = []
    @Published private var collapsedAgentGroups: [UUID: Set<GusttyAgentGroup>] = [:]
    private(set) var controllers: [UUID: TerminalController] = [:]
    private let groupIDs = NSMapTable<NSWindowTabGroup, NSUUID>.weakToStrongObjects()
    private var groupObservations: [ObjectIdentifier: [NSKeyValueObservation]] = [:]
    private var titleObservations: [UUID: NSKeyValueObservation] = [:]
    private var refreshPending = false
    private var commandInProgress = false

    func register(_ controller: TerminalController) {
        guard Self.isEnabled else { return }
        controllers[controller.gusttyTabID] = controller
        titleObservations[controller.gusttyTabID] = controller.window?.observe(\.title) { [weak self] _, _ in
            Task { @MainActor in self?.scheduleRefresh() }
        }
        scheduleRefresh()
    }

    func unregister(_ controller: TerminalController) {
        controllers.removeValue(forKey: controller.gusttyTabID)
        titleObservations.removeValue(forKey: controller.gusttyTabID)
        scheduleRefresh()
    }

    func windowID(for controller: BaseTerminalController) -> UUID? {
        guard Self.isEnabled, controllers[controller.gusttyTabID] === controller,
              let window = controller.window else { return nil }
        guard let group = window.tabGroup else { return controller.gusttyTabID }
        if let id = groupIDs.object(forKey: group) { return id as UUID }
        let id = UUID()
        groupIDs.setObject(id as NSUUID, forKey: group)
        return id
    }

    func windowID(containing tabID: UUID) -> UUID? { tabs.first { $0.id == tabID }?.windowID }
    func title(of tabID: UUID) -> String { tabs.first { $0.id == tabID }?.title ?? "Terminal" }

    func isAgentGroupCollapsed(_ group: GusttyAgentGroup, in windowID: UUID?) -> Bool {
        guard let windowID else { return false }
        return collapsedAgentGroups[windowID]?.contains(group) == true
    }

    func toggleAgentGroup(_ group: GusttyAgentGroup, in windowID: UUID?) {
        guard let windowID else { return }
        collapsedAgentGroups[windowID, default: []].formSymmetricDifference([group])
    }

    func scheduleRefresh() {
        guard Self.isEnabled, !refreshPending else { return }
        refreshPending = true
        // Native dragging/closing can briefly detach a tab. Read after AppKit
        // completes the operation, outside any SwiftUI view update.
        DispatchQueue.main.async { [weak self] in
            self?.refreshPending = false
            self?.refresh()
        }
    }

    func refresh() {
        var nextWindows: [GusttyWindowInfo] = []
        var nextTabs: [GusttyTabInfo] = []
        var visited: Set<UUID> = []
        var groups: [ObjectIdentifier: NSWindowTabGroup] = [:]
        for controller in controllers.values.sorted(by: { $0.gusttyTabID.uuidString < $1.gusttyTabID.uuidString }) {
            guard let window = controller.window, window.contentView != nil,
                  let id = windowID(for: controller), visited.insert(id).inserted else { continue }
            let group = window.tabGroup
            if let group { groups[ObjectIdentifier(group)] = group }
            let members = (group?.windows ?? [window]).compactMap { $0.windowController as? TerminalController }
                .filter { controllers[$0.gusttyTabID] === $0 && $0.window?.contentView != nil }
            guard let first = members.first else { continue }
            let selected = members.first { $0.window === group?.selectedWindow } ?? first
            let selectedWindow = selected.window ?? window
            nextWindows.append(.init(id: id, title: selectedWindow.title, tabIDs: members.map(\.gusttyTabID),
                                     selectedTabID: selected.gusttyTabID, isKey: selectedWindow.isKeyWindow,
                                     isMinimized: selectedWindow.isMiniaturized,
                                     isFullscreen: selected.fullscreenStyle?.isFullscreen == true))
            nextTabs += members.map {
                .init(id: $0.gusttyTabID, windowID: id, title: $0.window?.title ?? "Terminal", isSelected: $0 === selected)
            }
        }
        groupObservations = groupObservations.filter { groups[$0.key] != nil }
        for (id, group) in groups where groupObservations[id] == nil {
            groupObservations[id] = [
                group.observe(\.windows) { [weak self] _, _ in Task { @MainActor in self?.scheduleRefresh() } },
                group.observe(\.selectedWindow) { [weak self] _, _ in Task { @MainActor in self?.scheduleRefresh() } },
            ]
        }
        let changed = nextWindows != windows || nextTabs != tabs
        if nextWindows != windows { windows = nextWindows }
        if nextTabs != tabs { tabs = nextTabs }
        let liveWindows = Set(nextWindows.map(\.id))
        if collapsedAgentGroups.keys.contains(where: { !liveWindows.contains($0) }) {
            collapsedAgentGroups = collapsedAgentGroups.filter { liveWindows.contains($0.key) }
        }
        if changed { GusttyTerminalRegistry.shared.changes.send() }
    }

    /// Focus through the same native tab and pane operations as the sidebar.
    private func focus(_ controller: TerminalController) async -> Bool {
        guard let window = controller.window, window.contentView != nil else { return false }
        if window.isMiniaturized { window.deminiaturize(nil) }
        if let layout = controller.gusttyLayout, let id = layout.focusedID ?? layout.tree.first?.id {
            return await layout.focus(id)
        }
        guard let surface = controller.focusedSurface ?? controller.surfaceTree.first else { return false }
        return await GusttySurfaceHandle(surface: surface, controller: controller).focus()
    }

    func execute(_ command: GusttyControlCommand.Window) async -> GusttyControlResponse {
        guard Self.isEnabled else { return .failure("windows_disabled", "Gustty control is disabled in this build") }
        refresh()
        if case .list = command { return .init(ok: true, windows: windows) }
        if let id = command.windowID, !windows.contains(where: { $0.id == id }) {
            return .failure("window_not_found", "No native window with that ID")
        }
        switch command {
        case .tabs(let windowID):
            return .init(ok: true, tabs: tabs.filter { windowID == nil || $0.windowID == windowID })
        case .inspect(let id): return .init(ok: true, window: windows.first { $0.id == id })
        case .inspectTab(let id), .layout(let id):
            guard let tab = tabs.first(where: { $0.id == id }), let controller = controllers[tab.id] else {
                return .failure("tab_not_found", "No live tab with that ID")
            }
            if case .layout = command { return .init(ok: true, layout: .capture(controller, tab: tab)) }
            return .init(ok: true, tab: tab)
        default: break
        }
        guard !commandInProgress else { return .failure("busy", "Another window command is still completing") }
        commandInProgress = true
        defer { commandInProgress = false; scheduleRefresh() }
        let target: TerminalController
        var preservedFocus: GusttySplitFocus?
        switch command {
        case .focus, .focusTab:
            let selected: UUID? = if case .focusTab(let id) = command { id } else {
                windows.first { $0.id == command.windowID }?.selectedTabID
            }
            guard let id = selected, let controller = controllers[id] else { return .failure("tab_not_found", "No live tab with that ID") }
            target = controller
        default:
            guard let ghostty = (NSApp.delegate as? AppDelegate)?.ghostty else {
                return .failure("app_unavailable", "The terminal app is not ready")
            }
            var base: Ghostty.SurfaceConfiguration?
            if let path = command.directory {
                let directory = await Task.detached { () -> String? in
                    guard path.hasPrefix("/"), !path.utf8.contains(0) else { return nil }
                    var isDirectory: ObjCBool = false
                    guard FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory), isDirectory.boolValue else { return nil }
                    return URL(fileURLWithPath: path).resolvingSymlinksInPath().path
                }.value
                guard let directory else { return .failure("invalid_directory", "Choose an existing absolute directory") }
                base = Ghostty.SurfaceConfiguration()
                base?.workingDirectory = directory
            }
            if !command.focusesTarget { preservedFocus = GusttySplitFocus(window: NSApp.keyWindow) }
            if case .create = command {
                target = TerminalController.newWindow(ghostty, withBaseConfig: base, focusNewWindow: command.focusesTarget)
            } else {
                // Recheck after directory validation, which can suspend.
                refresh()
                guard let info = windows.first(where: { $0.id == command.windowID }),
                      let parent = controllers[info.selectedTabID]?.window else {
                    return .failure("window_not_found", "The target window closed")
                }
                if base == nil, let surface = (parent.windowController as? TerminalController)?.focusedSurface?.surface {
                    base = Ghostty.SurfaceConfiguration(from: ghostty_surface_inherited_config(surface, GHOSTTY_SURFACE_CONTEXT_TAB))
                }
                guard let created = TerminalController.newTab(ghostty, from: parent, withBaseConfig: base,
                                                               utility: command.utility?.makePane(), focusNewTab: command.focusesTarget) else {
                    return .failure("create_failed", "The native tab could not be created")
                }
                target = created
            }
        }
        var focusError: GusttyControlResponse.Failure?
        if command.focusesTarget {
            if !(await focus(target)) {
                focusError = .init(code: "focus_failed", message: "The requested tab could not receive focus")
            }
        } else if let preservedFocus, !(await preservedFocus.restore()) {
            focusError = .init(code: "focus_failed", message: "The previous input could not regain focus")
        }
        // Creation has already happened. Include its identity even if focusing
        // the new tab or restoring the previous input failed; retrying the
        // mutation would create another window/tab.
        refresh()
        if command.focusesTarget, focusError == nil { GusttyTerminalRegistry.shared.focusChanges.send() }
        let tab = tabs.first { $0.id == target.gusttyTabID }
        let utilityID = command.utility == nil ? nil : target.gusttyLayout?.focusedID
        let pane = utilityID.flatMap { GusttyPaneRegistry.shared.utilities[$0]?.info }
        return .init(ok: focusError == nil, error: focusError,
                     window: windows.first { $0.id == tab?.windowID }, tab: tab, tabID: target.gusttyTabID, pane: pane)
    }
}
