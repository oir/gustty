import AppKit
import Combine

/// An adapter for Ghostty's existing surface identity and focus operation.
@MainActor
final class GusttySurfaceHandle: GusttyTerminalHandle {
    let id: UUID
    let ownerID: UUID
    private weak var surface: Ghostty.SurfaceView?
    private weak var controller: BaseTerminalController?

    init(surface: Ghostty.SurfaceView, controller: BaseTerminalController) {
        id = surface.id
        ownerID = controller.gusttyTabID
        self.surface = surface
        self.controller = controller
    }

    var isAlive: Bool {
        guard let surface, let controller else { return false }
        return controller.surfaceTree.contains(surface)
    }

    var presentationChanges: AnyPublisher<Void, Never> {
        guard let surface else { return Empty().eraseToAnyPublisher() }
        return surface.$title.removeDuplicates().combineLatest(surface.$pwd.removeDuplicates())
            .dropFirst()
            .map { _ in () }
            .eraseToAnyPublisher()
    }

    var info: GusttyTerminalInfo? {
        guard let surface, let controller, controller.surfaceTree.contains(surface),
              surface.surfaceModel != nil, let window = controller.window else { return nil }
        return .init(
            id: id, tabID: ownerID, title: surface.title, tabTitle: window.title,
            workingDirectory: surface.pwd,
            isFocused: surface.gusttyForegroundUtility == nil && NSApp.isActive && window.isKeyWindow
                && window.isOnActiveSpace && surface.isFirstResponder,
            windowID: controller.gusttyWindowID)
    }

    func invalidateRestoration() {
        surface?.invalidateRestorableState()
        controller?.invalidateRestorableState()
        controller?.window?.invalidateRestorableState()
        NSApp.invalidateRestorableState()
    }

    func focus() async -> Bool {
        guard let surface, let controller, controller.surfaceTree.contains(surface),
              let window = controller.window else { return false }
        if let session = surface.gusttyForegroundUtility { return await surface.focusUtility(session) }
        // A no-focus split can add a terminal behind the current zoom. An
        // explicit visit reveals it, just as the mixed-pane focus path does.
        if controller.gusttyLayout == nil, let zoomed = controller.surfaceTree.zoomed,
           !zoomed.contains(where: { $0 === surface }) {
            controller.surfaceTree = .init(root: controller.surfaceTree.root, zoomed: nil)
        }
        if window.isMiniaturized { window.deminiaturize(nil) }
        // Select a hidden native tab before asking Ghostty to focus its pane.
        window.makeKeyAndOrderFront(nil)
        controller.focusSurface(surface)
        // Ghostty transfers focus asynchronously. Report completion, not merely
        // that the request was queued, and never fall back to another terminal.
        for _ in 0..<100 {
            guard controller.surfaceTree.contains(surface) else { return false }
            if info?.isFocused == true { return true }
            do { try await Task.sleep(for: .milliseconds(10)) } catch { return false }
        }
        return false
    }

    func revealTerminal() -> Bool {
        guard let session = surface?.gusttyForegroundUtility else { return true }
        guard !session.hasUnsavedChanges else { return false }
        GusttyForegroundUtilityStore.shared.dismiss(terminal: id, token: session.id, restoreFocus: false)
        return true
    }
}
