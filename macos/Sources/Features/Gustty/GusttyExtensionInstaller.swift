import AppKit

@MainActor
extension AppDelegate {
    func setupGusttyExtensionInstaller() {
        guard GusttyWindowController.isEnabled, let menu = NSApp.mainMenu?.items.first?.submenu else { return }
        let item = NSMenuItem(title: "Install Extension…", action: #selector(installGusttyExtension(_:)), keyEquivalent: "")
        item.target = self
        item.identifier = .init("gustty-install-extension")
        let index = menu.items.firstIndex { $0.isSeparatorItem } ?? menu.items.count
        menu.insertItem(item, at: index)
        // Unit-test hosts use explicit disposable stores in their tests.
        guard NSClassFromString("XCTestCase") == nil,
              ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil else { return }
        GusttyExtensionInstaller.shared.cleanupAfterLaunch()
    }

    @objc func installGusttyExtension(_ sender: Any?) { GusttyExtensionInstaller.shared.show() }
}

/// The UI owns approval. No CLI or RPC can install or approve an extension.
@MainActor
final class GusttyExtensionInstaller {
    static let shared = GusttyExtensionInstaller()
    private var busy = false

    func cleanupAfterLaunch() {
        guard !busy else { return }
        busy = true
        Task { @MainActor in
            defer { busy = false }
            do {
                let result = try await Task.detached { try GusttyExtensionInstallation.shared.cleanupStaging() }.value
                for failure in result.failures { Ghostty.logger.warning("Extension staging cleanup: \(failure)") }
                guard !result.recoveryCopies.isEmpty else { return }
                let alert = NSAlert()
                alert.messageText = "Extension Recovery Copies Found"
                alert.informativeText = "Previous extension copies were kept after an interrupted or failed update. Review them before deleting them.\n\n"
                    + result.recoveryCopies.map(\.path).joined(separator: "\n\n")
                alert.addButton(withTitle: "OK")
                alert.addButton(withTitle: "Show in Finder")
                if await present(alert) == .alertSecondButtonReturn {
                    NSWorkspace.shared.activateFileViewerSelecting(result.recoveryCopies)
                }
            } catch { Ghostty.logger.warning("Extension staging cleanup: \(error.localizedDescription)") }
        }
    }

    func show() {
        guard !busy else { return }
        busy = true
        Task { @MainActor in
            defer { busy = false }
            let panel = NSOpenPanel()
            panel.title = "Install Extension"
            panel.message = "Choose a compiled .gustty extension bundle."
            panel.prompt = "Choose"
            panel.canChooseDirectories = true
            panel.canChooseFiles = true
            panel.treatsFilePackagesAsDirectories = false
            panel.allowsMultipleSelection = false
            guard await panel.begin() == .OK, let url = panel.url else { return }
            let installation = GusttyExtensionInstallation.shared
            do {
                let prepared = try await Task.detached { try installation.prepare(url) }.value
                defer { prepared.discard() }
                let alert = NSAlert()
                let name = prepared.metadata.name
                alert.messageText = "\(prepared.replacing ? "Update" : "Install") \(name)?"
                alert.informativeText = "This extension runs inside Gustty with access to its data and permissions. Only install code you trust.\n\nSource: \(url.path)\nBundle: \(prepared.metadata.identifier)"
                alert.alertStyle = .warning
                alert.addButton(withTitle: prepared.replacing ? "Update Extension" : "Install Extension")
                alert.addButton(withTitle: "Cancel")
                guard await present(alert) == .alertFirstButtonReturn else { return }
                try await Task.detached { try installation.install(prepared) }.value
                let done = NSAlert()
                done.messageText = "\(name) installed"
                done.informativeText = "Open it from a Gustty terminal:\n\"$GUSTTY_CLI\" +gustty utility \(name)\n\nIf this extension is already open, restart Gustty to use the updated version."
                if let recovery = prepared.recoveryCopy {
                    done.informativeText += "\n\nThe previous copy could not be removed and is kept at:\n\(recovery.path)"
                }
                done.addButton(withTitle: "OK")
                _ = await present(done)
            } catch {
                let alert = NSAlert()
                alert.messageText = "Could Not Install Extension"
                alert.informativeText = error.localizedDescription
                alert.addButton(withTitle: "OK")
                _ = await present(alert)
            }
        }
    }

    private func present(_ alert: NSAlert) async -> NSApplication.ModalResponse {
        if let window = NSApp.keyWindow, window.attachedSheet == nil {
            return await alert.beginSheetModal(for: window)
        }
        return alert.runModal()
    }
}
