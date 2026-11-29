import AppKit
import GhosttyKit
import Testing
@testable import Ghostty

@MainActor
struct GusttyKeybindingTests {
    private func key(_ character: String, code: UInt16, mods: NSEvent.ModifierFlags, type: NSEvent.EventType = .keyDown) throws -> NSEvent {
        try #require(NSEvent.keyEvent(with: type, location: .zero, modifierFlags: mods, timestamp: 1,
            windowNumber: 0, context: nil, characters: character, charactersIgnoringModifiers: character,
            isARepeat: false, keyCode: code))
    }

    @Test func nativeTriggerNamesAliasesAndAlternateBindingsMatchWithoutChangingSnapshots() throws {
        var bindings = GusttyKeybindings()
        let original = bindings
        let defaultKey = try key("a", code: 0, mods: [.command, .option])
        let customKey = try key("j", code: 38, mods: [.command, .shift])
        #expect(bindings.matches(defaultKey))
        #expect(!bindings.matches(customKey))
        #expect(bindings.apply(value: "cmd+shift+j=focus_next_attention") == nil)
        #expect(bindings.matches(customKey) && bindings.matches(defaultKey))
        #expect(!original.matches(customKey) && original.matches(defaultKey), "Config clones must keep immutable bindings")
        #expect(!bindings.matches(try key("j", code: 38, mods: [.command])))
        #expect(bindings.apply(value: "ctrl+f1=focus_next_attention") == nil)
        #expect(bindings.matches(try key("", code: 122, mods: [.control])), "Function keys need no menu equivalent")
    }

    @Test func unbindClearResetAndInvalidEntriesPreserveNativeSemantics() throws {
        var bindings = GusttyKeybindings()
        let defaultKey = try key("a", code: 0, mods: [.command, .option])
        let customKey = try key("j", code: 38, mods: [.control])
        for invalid in [nil, "bad-key=focus_next_attention", "ctrl+j=unknown", "all:ctrl+j=focus_next_attention",
                        "global:ctrl+j=focus_next_attention", "performable:ctrl+j=focus_next_attention",
                        "unconsumed:ctrl+j=focus_next_attention", "ctrl+j>ctrl+k=focus_next_attention",
                        "table/ctrl+j=focus_next_attention", "catch_all=focus_next_attention"] {
            #expect(bindings.apply(value: invalid) != nil)
            #expect(bindings.matches(defaultKey), "An invalid binding must not discard good entries")
        }
        #expect(bindings.apply(value: "super+alt+a=unbind") == nil)
        #expect(!bindings.matches(defaultKey))
        #expect(bindings.apply(value: "ctrl+j=focus_next_attention") == nil)
        #expect(bindings.matches(customKey))
        #expect(bindings.apply(value: "clear") == nil)
        #expect(!bindings.matches(customKey) && !bindings.matches(defaultKey) && bindings.menuTrigger(for: .focusNextAttention) == nil)
        #expect(bindings.apply(value: "") == nil)
        #expect(bindings.matches(defaultKey) && !bindings.matches(customKey))
    }

    @Test func extensionActionsReplaceAliasesAndKeepMenuAndSnapshotsSeparate() throws {
        var bindings = GusttyKeybindings()
        let event = try key("a", code: 0, mods: [.command, .option])
        let original = bindings
        #expect(bindings.apply(value: "opt+cmd+a=extension:session-tasks:add_task") == nil)
        #expect(bindings.action(for: event) == .extensionAction(name: "session-tasks", id: "add_task"))
        #expect(bindings.menuTrigger(for: .focusNextAttention) == nil, "The attention menu must not advertise an extension shortcut")
        #expect(original.action(for: event) == .focusNextAttention)
        #expect(bindings.apply(value: "ctrl+f1=extension:future-extension:refresh") == nil,
                "Configuration does not require loading or installing the extension")
        #expect(bindings.action(for: try key("", code: 122, mods: [.control])) == .extensionAction(name: "future-extension", id: "refresh"))
        #expect(bindings.apply(value: "command+option+a=unbind") == nil)
        #expect(bindings.action(for: event) == nil)
        #expect(bindings.apply(value: "") == nil)
        #expect(bindings.action(for: event) == .focusNextAttention)
        #expect(!bindings.matches(try key("", code: 122, mods: [.control])))
        #expect(bindings.apply(value: "clear") == nil)
        #expect(!bindings.matches(event))
    }

    @Test func physicalKeysPrecedeProducedUnicodeRegardlessOfActionOrder() throws {
        var bindings = GusttyKeybindings()
        let event = try key("j", code: 38, mods: [.control])
        #expect(bindings.apply(value: "ctrl+j=extension:sample:unicode") == nil)
        #expect(bindings.apply(value: "ctrl+KeyJ=focus_next_attention") == nil)
        #expect(bindings.action(for: event) == .focusNextAttention)
        #expect(bindings.apply(value: "ctrl+j=extension:sample:updated") == nil)
        #expect(bindings.action(for: event) == .focusNextAttention)
        #expect(bindings.apply(value: "control+key_j=unbind") == nil)
        #expect(bindings.action(for: event) == .extensionAction(name: "sample", id: "updated"))
        // The supplied text and native unshifted 'j' differ. Text must win even
        // when the unshifted binding was declared earlier.
        #expect(bindings.apply(value: "ctrl+λ=extension:sample:produced") == nil)
        #expect(bindings.action(for: try key("λ", code: 38, mods: [.control])) == .extensionAction(name: "sample", id: "produced"))
    }

    @Test func malformedExtensionActionsLeavePreviousBindingsIntact() throws {
        var bindings = GusttyKeybindings()
        #expect(bindings.apply(value: "ctrl+j=extension:sample:add_task") == nil)
        for action in ["extension", "extension:sample", "extension::add", "extension:sample:",
                       "extension:sample:add:extra", "extension:../sample:add", "extension:tasks:add",
                       "extension:Sample:add", "extension:sample:bad id", "extension:sample:1bad",
                       "extension:sample:" + String(repeating: "a", count: 65)] {
            #expect(bindings.apply(value: "ctrl+j=" + action) != nil)
            #expect(bindings.action(for: try key("j", code: 38, mods: [.control])) == .extensionAction(name: "sample", id: "add_task"))
        }
    }

    @Test func includesLayersAndThemeReplayKeepBindingsAndExactDiagnostics() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("gustty-binding-tests-\(UUID())")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        func file(_ name: String, _ text: String) throws -> URL {
            let url = root.appendingPathComponent(name)
            try Data(text.utf8).write(to: url)
            return url
        }
        let dark = try file("dark", "background = 112233\n")
        let light = try file("light", "background = eeeeee\n")
        let base = try file("ghostty", "gustty-keybind = super+alt+a=unbind\nconfig-file = child\n")
        try file("child", "gustty-keybind = ctrl+j=focus_next_attention\n")
        let overlay = try file("gustty", """
        theme = dark:\(dark.path),light:\(light.path)
        gustty-keybind = clear
        gustty-keybind = "ctrl+k=focus_next_attention"
        gustty-keybind = global:ctrl+k=focus_next_attention
        gustty-keybind-typo = ctrl+a=focus_next_attention
        keybind = ctrl+l=focus_next_attention
        """)
        let arguments = try file("args", "gustty-keybind = ctrl+j=extension:sample:refresh\n")
        let native = try #require(ghostty_config_new())
        try GusttyConfigLoader.load(into: native, overrides: overlay,
            loadInherited: { ghostty_config_load_file($0, base.path) },
            loadArguments: { ghostty_config_load_file($0, arguments.path) })
        let config = Ghostty.Config(config: native, finalize: true)
        let bindings = config.gustty.keybindings
        #expect(!bindings.matches(try key("a", code: 0, mods: [.command, .option])))
        #expect(bindings.action(for: try key("j", code: 38, mods: [.control])) == .extensionAction(name: "sample", id: "refresh"))
        #expect(bindings.matches(try key("k", code: 40, mods: [.control])))
        #expect(config.errors.count == 3)
        #expect(config.errors.contains { $0.contains("\(overlay.path):4:gustty-keybind: only single-key") })
        #expect(config.errors.contains { $0.contains("gustty-keybind-typo: unknown field") })
        #expect(config.errors.contains { $0.contains("keybind:") && !$0.contains("gustty-keybind") })
        let clone = Ghostty.Config(clone: native, gustty: config.gustty)
        #expect(clone.gustty.keybindings.matches(try key("k", code: 40, mods: [.control])))
    }

    @Test func nextAgentBindingsKeepActionsMenusAndResetsIndependent() throws {
        var bindings = GusttyKeybindings()
        let nextKey = try key("j", code: 38, mods: [.command, .option])
        let previousKey = try key("k", code: 40, mods: [.command, .option])
        let attentionKey = try key("a", code: 0, mods: [.command, .option])
        #expect(bindings.menuTrigger(for: .focusNextAgent) == nil, "Traversal has no default shortcut")
        #expect(bindings.menuTrigger(for: .focusPreviousAgent) == nil)
        #expect(bindings.apply(value: "super+alt+j=focus_next_agent") == nil)
        #expect(bindings.apply(value: "super+alt+k=focus_previous_agent") == nil)
        let snapshot = bindings
        #expect(bindings.action(for: nextKey) == .focusNextAgent)
        #expect(bindings.action(for: previousKey) == .focusPreviousAgent)
        #expect(bindings.action(for: attentionKey) == .focusNextAttention)
        #expect(bindings.menuTrigger(for: .focusNextAgent) != nil)
        #expect(bindings.menuTrigger(for: .focusPreviousAgent) != nil)
        #expect(bindings.menuTrigger(for: .focusNextAttention) != nil)
        #expect(bindings.apply(value: "opt+cmd+j=focus_next_attention") == nil)
        #expect(bindings.action(for: nextKey) == .focusNextAttention)
        #expect(bindings.action(for: previousKey) == .focusPreviousAgent)
        #expect(bindings.menuTrigger(for: .focusNextAgent) == nil)
        #expect(snapshot.action(for: nextKey) == .focusNextAgent)
        #expect(bindings.apply(value: "cmd+opt+j=unbind") == nil)
        #expect(bindings.action(for: nextKey) == nil)
        #expect(bindings.apply(value: "ctrl+f1=focus_next_agent") == nil)
        #expect(bindings.action(for: try key("", code: 122, mods: [.control])) == .focusNextAgent)
        #expect(bindings.apply(value: "") == nil)
        #expect(bindings.menuTrigger(for: .focusNextAgent) == nil)
        #expect(bindings.menuTrigger(for: .focusPreviousAgent) == nil)
        #expect(bindings.action(for: previousKey) == nil)
        #expect(bindings.action(for: attentionKey) == .focusNextAttention)
    }

    @Test func backToTerminalBindingSupportsMenusOverridesAndReset() throws {
        var bindings = GusttyKeybindings()
        let event = try key("\r", code: 36, mods: [.command, .shift])
        #expect(bindings.menuTrigger(for: .backToTerminal) == nil)
        #expect(bindings.apply(value: "super+shift+enter=back_to_terminal") == nil)
        #expect(bindings.action(for: event) == .backToTerminal)
        #expect(bindings.menuTrigger(for: .backToTerminal) != nil)
        #expect(bindings.apply(value: "cmd+shift+enter=unbind") == nil)
        #expect(bindings.action(for: event) == nil)
        #expect(bindings.apply(value: "ctrl+j=back_to_terminal") == nil)
        #expect(bindings.apply(value: "") == nil)
        #expect(bindings.menuTrigger(for: .backToTerminal) == nil)
    }

    @Test(arguments: [GusttyKeybindings.attentionAction, GusttyKeybindings.nextAgentAction,
                     GusttyKeybindings.previousAgentAction, GusttyKeybindings.backToTerminalAction])
    func menuShortcutUsesTheSameConfigSnapshotAsDispatch(action: String) throws {
        var app = GusttyConfig()
        let path = "/fixture/config"
        let appWithBinding = GusttyConfig(diagnostics: ["\(path):1:gustty-keybind: unknown field"], readFile: { _ in
            "gustty-keybind = ctrl+j=\(action)"
        })
        let config = Ghostty.Config(config: ghostty_config_new(), gustty: appWithBinding)
        let trigger = try #require(config.keybindTrigger(for: action))
        // Check the flags used by AppKit, not unused upper bits in the C value.
        #expect(Ghostty.eventModifierFlags(mods: trigger.mods) == [.control])
        #expect(config.gustty.keybindings.matches(try key("j", code: 38, mods: [.control])))
        app = GusttyConfig(diagnostics: ["\(path):1:gustty-keybind: unknown field"], readFile: { _ in "gustty-keybind = clear" })
        let cleared = Ghostty.Config(config: ghostty_config_new(), gustty: app)
        #expect(cleared.keybindTrigger(for: action) == nil)
    }

    @Test func consumedReleasesFollowPhysicalKeysAcrossFocusAndModifierChanges() throws {
        var events = GusttyKeybindingEvents()
        var bindings = GusttyKeybindings()
        #expect(bindings.apply(value: "ctrl+j=focus_next_attention") == nil)
        let press = try key("j", code: 38, mods: [.control])
        let release = try key("j", code: 38, mods: [], type: .keyUp)
        var visits = 0
        func handle(_ event: NSEvent, matches: (NSEvent) -> Bool) -> Bool {
            events.handle(event, matches: matches, perform: { visits += 1 })
        }
        #expect(handle(press, matches: bindings.matches))
        let repeated = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 2,
            windowNumber: 0, context: nil, characters: "j", charactersIgnoringModifiers: "j", isARepeat: true, keyCode: 38))
        #expect(handle(repeated, matches: { _ in false }), "A dismissed utility's repeat cannot reach the shell")
        #expect(handle(release, matches: { _ in false }),
                "The release is consumed even in another pane after Control is released")
        #expect(visits == 1)
        #expect(!handle(release, matches: { _ in false }))
        #expect(handle(press, matches: bindings.matches))
        let plainPress = try key("j", code: 38, mods: [])
        #expect(!handle(plainPress, matches: bindings.matches))
        #expect(!handle(release, matches: { _ in false }),
                "A lost release must not interfere with a later ordinary keystroke")
        #expect(visits == 2)
    }
}
