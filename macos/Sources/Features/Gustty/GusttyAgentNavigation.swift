import AppKit

@MainActor
extension AppDelegate {
    /// App-owned menu action; no new libghostty binding is required.
    func setupGusttyAgentNavigation() {
        guard GusttyWindowController.isEnabled, let menu = NSApp.windowsMenu else { return }
        let previous = menu.items.firstIndex { $0.action == #selector(BaseTerminalController.splitMoveFocusNext(_:)) }
        let actions = [
            ("Focus Previous Agent", #selector(focusPreviousAgent(_:)), "gustty-focus-previous-agent"),
            ("Focus Next Agent", #selector(focusNextAgent(_:)), "gustty-focus-next-agent"),
            ("Focus Next Agent Needing Attention", #selector(focusNextAgentNeedingAttention(_:)), "gustty-focus-next-attention"),
            ("Back to Terminal", #selector(backToTerminal(_:)), "gustty-back-to-terminal")
        ]
        for (offset, (title, action, identifier)) in actions.enumerated() {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
            item.target = self
            item.identifier = .init(identifier)
            menu.insertItem(item, at: (previous.map { $0 + 1 } ?? 0) + offset)
        }
        syncGusttyKeybindings(ghostty.config)
    }

    private var gusttyAgentNavigationController: TerminalController? {
        guard GusttyWindowController.isEnabled, NSApp.modalWindow == nil,
              let window = NSApp.keyWindow, window.attachedSheet == nil,
              window.tabGroup?.isOverviewVisible != true,
              let controller = window.windowController as? TerminalController else { return nil }
        return controller
    }

    private var gusttyAgentNavigationContext: (windowID: UUID, terminalID: UUID?, sort: GusttyAppearance.AgentSort)? {
        guard let controller = gusttyAgentNavigationController,
              let windowID = GusttyWindowController.shared.windowID(for: controller) else { return nil }
        let terminalID = controller.gusttyLayout?.focusedID ?? controller.focusedSurface?.id
        return (windowID, terminalID, controller.ghostty.config.gustty.appearance.agentSort)
    }

    var canFocusNextAgent: Bool {
        // A disabled menu shortcut falls through to terminal input. Consume
        // the command even with no eligible agents; the store then does nothing.
        guard let controller = gusttyAgentNavigationController else { return false }
        return controller.focusedSurface?.keySequence.isEmpty != false && controller.focusedSurface?.keyTables.isEmpty != false
    }

    private var gusttyBackToTerminalHandler: (() -> Void)? {
        guard canFocusNextAgent, let controller = gusttyAgentNavigationController else { return nil }
        return controller.surfaceTree.compactMap { $0.gusttyForegroundUtility?.backToTerminalHandler }.first
    }

    var canGoBackToTerminal: Bool { gusttyBackToTerminalHandler != nil }

    @objc func backToTerminal(_ sender: Any?) { gusttyBackToTerminalHandler?() }

    func handleGusttyKeybinding(_ event: NSEvent) -> Bool {
        var perform: (() -> Void)?
        return gusttyKeybindingEvents.handle(event, matches: { event in
            guard canFocusNextAgent, let controller = gusttyAgentNavigationController,
                  let action = controller.ghostty.config.gustty.keybindings.action(for: event) else { return false }
            switch action {
            case .focusNextAgent:
                perform = { self.focusNextAgent(nil) }
            case .focusPreviousAgent:
                perform = { self.focusPreviousAgent(nil) }
            case .focusNextAttention:
                perform = { self.focusNextAgentNeedingAttention(nil) }
            case .backToTerminal:
                perform = gusttyBackToTerminalHandler
            case .extensionAction(let name, let id):
                perform = controller.surfaceTree.compactMap {
                    ($0.gusttyForegroundUtility?.pane as? GusttyNativeExtensionPane)?.actionHandler(name: name, id: id)
                }.first
            }
            return perform != nil
        }, perform: { perform?() })
    }

    @objc func focusNextAgent(_ sender: Any?) {
        focusGusttyAgent(.next)
    }

    @objc func focusPreviousAgent(_ sender: Any?) {
        focusGusttyAgent(.previous)
    }

    @objc func focusNextAgentNeedingAttention(_ sender: Any?) {
        guard let context = gusttyAgentNavigationContext else { return }
        focusGusttyAgent(.nextAttention(sort: context.sort))
    }

    private func focusGusttyAgent(_ navigation: GusttyAgentGrouping.Navigation) {
        guard let context = gusttyAgentNavigationContext else { return }
        Task { @MainActor in
            let result = await GusttyAgentStore.shared.focusAgent(
                in: context.windowID, navigation: navigation, after: context.terminalID)
            if !result.ok {
                Ghostty.logger.warning("Could not focus agent: \(result.error?.code ?? "unknown", privacy: .public)")
                NSSound.beep()
            }
        }
    }
}
