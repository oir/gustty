import AppKit

/// One-way migration of old hidden-space archives into ordinary native windows.
/// The old snapshot is never written again. Agent references remain inside the
/// existing opaque terminal archives and use the normal resume path.
@MainActor
final class GusttyLegacyRestoration {
    static let shared = GusttyLegacyRestoration()
    private var pending: GusttyWorkspaceRestoration?

    func decode(with coder: NSCoder) {
        let key = GusttyWorkspaceRestoration.coderKey
        guard GusttyWindowController.isEnabled, coder.containsValue(forKey: key),
              let snapshot = coder.decodeObject(of: CodableBridge<GusttyWorkspaceRestoration>.self, forKey: key)?.value,
              snapshot.isValid else { return }
        pending = snapshot
    }

    /// Wait for all native restoration callbacks before decoding missing tabs:
    /// decoding a terminal starts a shell and must not happen twice.
    func finish() {
        guard let snapshot = pending else { return }
        pending = nil
        guard let delegate = NSApp.delegate as? AppDelegate, delegate.ghostty.config.windowSaveState != "never" else { return }
        let registry = GusttyWindowController.shared
        for (_, data) in snapshot.missingHiddenTerminals(restoredTabIDs: Set(registry.controllers.keys)) {
            do {
                let archive = try NSKeyedUnarchiver(forReadingFrom: data)
                archive.requiresSecureCoding = true
                archive.decodingFailurePolicy = .setErrorAndReturn
                defer { archive.finishDecoding() }
                TerminalWindowRestoration.restoreWindow(
                    withIdentifier: .init(String(describing: TerminalWindowRestoration.self)), state: archive
                ) { _, error in
                    if error != nil { AppDelegate.logger.warning("Could not migrate a saved Gustty terminal") }
                }
            } catch {
                AppDelegate.logger.warning("Could not read a saved Gustty terminal archive")
            }
        }
        var shown: Set<UUID> = []
        for group in snapshot.migrationGroups(restoredTabIDs: Set(registry.controllers.keys)) {
            let members = group.tabIDs.compactMap { registry.controllers[$0] }
            let windows = members.compactMap(\.window)
            guard let first = windows.first else { continue }
            if (first.tabGroup?.windows ?? [first]) != windows {
                // Formerly hidden groups arrive as individual windows. Keep
                // every terminal visible even if AppKit rejects a grouping.
                for window in windows { window.tabGroup?.removeWindow(window) }
                first.orderFront(nil)
                for (previous, next) in zip(windows, windows.dropFirst())
                    where !previous.addTabbedWindowSafely(next, ordered: .above) {
                    next.orderFront(nil)
                }
            }
            let selected = members.first { $0.gusttyTabID == group.selectedTabID }?.window ?? first
            if let group = first.tabGroup, group.windows.contains(selected) { group.selectedWindow = selected }
            if !selected.styleMask.contains(.fullScreen) { selected.setFrame(group.frame, display: false) }
            selected.orderFront(nil)
            shown.formUnion(group.tabIDs)
        }
        // An older snapshot may have membership without native group metadata.
        for id in snapshot.spaces.flatMap(\.tabIDs) where !shown.contains(id) {
            registry.controllers[id]?.window?.orderFront(nil)
        }
        if let id = snapshot.lastSelectedTabs[snapshot.selectedID], let controller = registry.controllers[id] {
            controller.showWindowSafely(nil)
        }
        registry.scheduleRefresh()
        NSApp.invalidateRestorableState()
    }
}
