import AppKit
import GhosttyKit
import Testing
@testable import Ghostty

@MainActor
struct UpdateControllerTests {
    @Test func localBuildDoesNotCreateOrStartAnUpdater() {
        #expect(Bundle.main.object(forInfoDictionaryKey: "SUFeedURL") == nil)
        #expect(Bundle.main.object(forInfoDictionaryKey: "SUPublicEDKey") == nil)
        #expect(!UpdateController.isSupported)

        let controller = UpdateController()
        #expect(controller.updater == nil)
        #expect(!controller.checkForUpdates())
        controller.startUpdater()
        #expect(!controller.checkForUpdates())
        #expect(controller.viewModel.state == .idle)
        #expect(!controller.shouldTerminateWithoutWarning)
    }

    @Test func updateMenuIsHiddenAndItsActionIsDisabled() throws {
        let delegate = try #require(NSApp.delegate as? AppDelegate)
        let menu = try #require(NSApp.mainMenu?.items.first?.submenu)
        let item = try #require(menu.items.first { $0.action == #selector(AppDelegate.checkForUpdates(_:)) })
        #expect(item.isHidden)
        #expect(!delegate.validateMenuItem(item))

        delegate.checkForUpdates(nil)
        #expect(delegate.updateController.updater == nil)
        #expect(delegate.updateViewModel.state == .idle)
    }

    @Test(arguments: ["stable", "tip"])
    func configuredUpdatesRemainUnsupported(channel: String) throws {
        let config = try TemporaryConfig("""
        auto-update = download
        auto-update-channel = \(channel)
        command-palette-entry = title:Check for Updates,action:check_for_updates
        """)
        #expect(config.errors.isEmpty)
        let commands = config.commandPaletteEntries.filter { $0.actionKey == "check_for_updates" }
        #expect(!commands.isEmpty)
        #expect(commands.allSatisfy { !$0.isSupported })

        // Exercise the same action callback used by libghostty keybindings.
        let delegate = try #require(NSApp.delegate as? AppDelegate)
        let app = try #require(delegate.ghostty.app)
        var target = ghostty_target_s()
        target.tag = GHOSTTY_TARGET_APP
        var action = ghostty_action_s()
        action.tag = GHOSTTY_ACTION_CHECK_FOR_UPDATES
        #expect(!Ghostty.App.action(app, target: target, action: action))
        #expect(delegate.updateViewModel.state == .idle)
    }
}
