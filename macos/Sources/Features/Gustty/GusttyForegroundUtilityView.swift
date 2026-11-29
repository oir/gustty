import AppKit
import SwiftUI

private struct GusttyForegroundUtilityView: View {
    @ObservedObject var session: GusttyForegroundUtilitySession

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Label(session.pane.title, systemImage: session.pane.symbol)
                Spacer(minLength: 0)
                Button {
                    session.backToTerminal?()
                } label: { Label("Back to Terminal", systemImage: "terminal") }
                .accessibilityIdentifier("gustty-utility-back")
            }
            .padding(12)
            Divider()
            GusttyUtilityPaneView(pane: session.pane)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .foregroundStyle(Color(nsColor: session.theme.foreground))
        .background(Color(nsColor: session.theme.background))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("gustty-foreground-utility-\(session.terminalID)")
    }
}

extension Ghostty.SurfaceView: GusttyForegroundUtilityHost {
    var gusttyTheme: GusttyTheme { derivedConfig.gusttyTheme }
    var gusttyWorkingDirectory: String? {
        // An empty report explicitly means unknown (e.g. a remote shell), so
        // only fall back when no report has arrived, including during restore.
        guard let directory = pwd ?? gusttyLaunchWorkingDirectory, !directory.isEmpty else { return nil }
        return directory
    }

    func confirmDiscardChanges(title: String) async -> Bool {
        guard let controller = BaseTerminalController.controller(owning: self),
              let window, window.attachedSheet == nil else { return false }
        let response = await controller.confirmCloseAsync(
            messageText: "Discard Changes in \(title)?",
            informativeText: "This extension has unsaved changes. Returning to the terminal will discard them.",
            confirmButtonTitle: "Discard Changes")
        return [.OK, .alertFirstButtonReturn].contains(response)
    }

    func restoreGusttyExtensionIfNeeded() {
        guard let snapshot = gusttyPendingExtensionRestoration else { return }
        gusttyPendingExtensionRestoration = nil
        guard GusttyWindowController.isEnabled,
              let controller = BaseTerminalController.controller(owning: self) as? TerminalController,
              controller.ghostty.config.windowSaveState != "never" else { return }
        do {
            try GusttyForegroundUtilityStore.shared.restore(snapshot, terminal: id)
        } catch {
            // Restoration is best effort. Approval failures leave the shell
            // usable and do not present an install prompt or log private state.
            NSLog("Gustty: could not restore extension %@: %@", snapshot.name, error.localizedDescription)
        }
    }

    func presentUtility(_ session: GusttyForegroundUtilitySession) {
        let shouldFocus = isFirstResponder && window?.isKeyWindow == true && NSApp.isActive
        gusttyForegroundUtility = session
        let host = NSHostingView(rootView: GusttyForegroundUtilityView(session: session))
        host.sizingOptions = []
        host.frame = bounds
        host.autoresizingMask = [.width, .height]
        gusttyForegroundHost = host
        session.focusContainer = host
        addSubview(host)
        session.pane.foregroundFocus = { [weak self] in self?.utilityDidFocus() }
        // The terminal itself remains mounted, including while its native
        // scrollback viewport moves. The utility follows that exact viewport.
        if shouldFocus {
            Task { @MainActor [weak self, weak session] in
                for _ in 0..<100 {
                    guard let self, let session, self.gusttyForegroundUtility === session,
                          self.isFirstResponder, self.window?.isKeyWindow == true, NSApp.isActive else { return }
                    if session.pane.window === self.window {
                        self.window?.makeFirstResponder(session.pane)
                        return
                    }
                    try? await Task.sleep(for: .milliseconds(10))
                }
            }
        }
    }

    private func utilityDidFocus() {
        guard let controller = BaseTerminalController.controller(owning: self) as? TerminalController else { return }
        controller.rememberFocusedSurface(to: self)
        controller.gusttyLayout?.didFocus(id)
        controller.syncFocusToSurfaceTree()
        GusttyTerminalRegistry.shared.focusChanges.send()
    }

    func dismissUtility(_ session: GusttyForegroundUtilitySession, restoreFocus: Bool) {
        guard gusttyForegroundUtility === session else { return }
        let restore = restoreFocus || session.pane.isFocused
        gusttyForegroundUtility = nil
        gusttyForegroundHost?.removeFromSuperview()
        gusttyForegroundHost = nil
        if restore, let window, window.isKeyWindow, NSApp.isActive {
            window.makeFirstResponder(self)
        }
    }

    func focusUtility(_ session: GusttyForegroundUtilitySession) async -> Bool {
        guard gusttyForegroundUtility === session,
              let controller = BaseTerminalController.controller(owning: self) as? TerminalController,
              let window = controller.window else { return false }
        if let layout = controller.gusttyLayout, let zoomed = layout.tree.zoomed,
           !zoomed.contains(where: { $0.id == id }) { return await layout.focus(id) }
        if controller.gusttyLayout == nil, let zoomed = controller.surfaceTree.zoomed,
           !zoomed.contains(where: { $0 === self }) {
            controller.surfaceTree = .init(root: controller.surfaceTree.root, zoomed: nil)
        }
        GusttySplitFocus.supersede(in: window)
        if window.isMiniaturized { window.deminiaturize(nil) }
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        for _ in 0..<100 {
            guard gusttyForegroundUtility === session, controller.surfaceTree.contains(self) else { return false }
            if session.pane.isFocused { return true }
            if session.pane.window === window {
                window.makeFirstResponder(session.pane)
                if session.pane.isFocused { return true }
            }
            do { try await Task.sleep(for: .milliseconds(10)) } catch { return false }
        }
        return false
    }
}
