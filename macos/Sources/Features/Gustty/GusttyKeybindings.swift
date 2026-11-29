import AppKit
import GhosttyKit

/// App actions share Ghostty's trigger parser and matcher, without extending
/// the library's action enum. Compiled snapshots are immutable and clone-safe.
struct GusttyKeybindings {
    enum Action: Equatable {
        case focusNextAgent
        case focusPreviousAgent
        case focusNextAttention
        case backToTerminal
        case extensionAction(name: String, id: String)

        init?(_ value: String) {
            if value == GusttyKeybindings.nextAgentAction { self = .focusNextAgent; return }
            if value == GusttyKeybindings.previousAgentAction { self = .focusPreviousAgent; return }
            if value == GusttyKeybindings.attentionAction { self = .focusNextAttention; return }
            if value == GusttyKeybindings.backToTerminalAction { self = .backToTerminal; return }
            let parts = value.split(separator: ":", omittingEmptySubsequences: false).map(String.init)
            guard parts.count == 3, parts[0] == "extension",
                  GusttyExtensionName.isValid(parts[1]), !GusttyExtensionName.isReserved(parts[1]),
                  GusttyExtensionName.isValid(parts[2]) else { return nil }
            self = .extensionAction(name: parts[1], id: parts[2])
        }
    }

    static let nextAgentAction = "focus_next_agent"
    static let previousAgentAction = "focus_previous_agent"
    static let attentionAction = "focus_next_attention"
    static let backToTerminalAction = "back_to_terminal"
    private static let initial = try? Entry(shortcut: "super+alt+a", action: .focusNextAttention)
    private var entries: [Entry] = initial.map { [$0] } ?? []

    init() {}

    func menuTrigger(for action: Action) -> ghostty_input_trigger_s? {
        entries.last { $0.action == action }?.trigger
    }

    mutating func apply(value: String?) -> String? {
        let expected = "expected SHORTCUT=focus_next_agent, SHORTCUT=focus_previous_agent, SHORTCUT=focus_next_attention, SHORTCUT=back_to_terminal, SHORTCUT=extension:NAME:ACTION, SHORTCUT=unbind, clear, or an empty reset"
        guard let value else { return expected }
        if value.isEmpty { self = Self(); return nil }
        if value == "clear" { entries = []; return nil }
        // The final '=' separates the action, allowing '=' as the shortcut key.
        guard let separator = value.lastIndex(of: "=") else { return expected }
        let rawAction = String(value[value.index(after: separator)...])
        let action = Action(rawAction)
        guard action != nil || rawAction == "unbind" else { return expected }
        let shortcut = String(value[..<separator])
        if ["all:", "global:", "unconsumed:", "performable:"].contains(where: shortcut.hasPrefix) {
            return "only single-key shortcuts are supported; binding flags are not supported"
        }
        do {
            let entry = try Entry(shortcut: shortcut, action: action)
            // Compare native-parsed identities, so aliases and modifier order
            // replace/unbind the same shortcut. Existing snapshots stay intact.
            entries.removeAll { $0.identity == entry.identity }
            if action != nil { entries.append(entry) }
            return nil
        } catch Entry.Failure.notSingleKey {
            return "expected a single-key shortcut without sequences, tables or catch-all"
        } catch {
            return "invalid shortcut; use Ghostty key and modifier names"
        }
    }

    @MainActor
    func matches(_ event: NSEvent) -> Bool { action(for: event) != nil }

    @MainActor
    func action(for event: NSEvent) -> Action? {
        guard event.type == .keyDown else { return nil }
        var key = event.ghosttyKeyEvent(GHOSTTY_ACTION_PRESS)
        let unshifted = key.unshifted_codepoint
        key.unshifted_codepoint = 0
        // The public API only reports whether a binding matches. Query our
        // single-entry configs in Ghostty's getEvent order: physical key,
        // produced Unicode text, then unshifted codepoint. This preserves
        // precedence even when those keys belong to different app actions.
        func match() -> Action? {
            entries.first { ghostty_config_key_is_binding($0.native.config, key) }?.action
        }
        if let action = match() { return action }
        return (event.characters ?? "").withCString {
            key.text = $0
            if let action = match() { return action }
            key.unshifted_codepoint = unshifted
            return match()
        }
    }

    private struct Entry {
        enum Failure: Error { case notSingleKey }
        let native: NativeConfig
        let trigger: ghostty_input_trigger_s
        let action: Action?

        struct Identity: Equatable {
            let physical: Bool
            let key: UInt32
            let modifiers: UInt32
        }

        var identity: Identity {
            // Only the defined public modifier bits participate; the C value
            // may contain padding above Ghostty's packed modifier structure.
            let mask = [GHOSTTY_MODS_SHIFT, GHOSTTY_MODS_CTRL, GHOSTTY_MODS_ALT, GHOSTTY_MODS_SUPER,
                        GHOSTTY_MODS_CAPS, GHOSTTY_MODS_NUM, GHOSTTY_MODS_SHIFT_RIGHT, GHOSTTY_MODS_CTRL_RIGHT,
                        GHOSTTY_MODS_ALT_RIGHT, GHOSTTY_MODS_SUPER_RIGHT].reduce(UInt32(0)) { $0 | $1.rawValue }
            let physical = trigger.tag == GHOSTTY_TRIGGER_PHYSICAL
            return .init(physical: physical, key: physical ? trigger.key.physical.rawValue : trigger.key.unicode,
                         modifiers: trigger.mods.rawValue & mask)
        }

        init(shortcut: String, action: Action?) throws {
            native = try NativeConfig(["keybind = clear", "keybind = \(shortcut)=ignore"])
            guard let trigger = native.trigger else { throw Failure.notSingleKey }
            self.trigger = trigger
            self.action = action
        }
    }

    private final class NativeConfig {
        let config: ghostty_config_t

        init(_ lines: [String]) throws {
            guard let config = ghostty_config_new() else { throw CocoaError(.coderInvalidValue) }
            self.config = config
            let directory = FileManager.default.temporaryDirectory.appendingPathComponent("gustty-keybindings-\(UUID())")
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false,
                                                   attributes: [.posixPermissions: 0o700])
            defer { try? FileManager.default.removeItem(at: directory) }
            let file = directory.appendingPathComponent("bindings")
            try Data((lines.joined(separator: "\n") + "\n").utf8).write(to: file)
            ghostty_config_load_file(config, file.path)
            guard ghostty_config_diagnostics_count(config) == 0 else { throw CocoaError(.coderInvalidValue) }
        }

        deinit { ghostty_config_free(config) }

        var trigger: ghostty_input_trigger_s? {
            let trigger = ghostty_config_trigger(config, "ignore", 6)
            switch trigger.tag {
            case GHOSTTY_TRIGGER_PHYSICAL:
                return trigger.key.physical == GHOSTTY_KEY_UNIDENTIFIED ? nil : trigger
            case GHOSTTY_TRIGGER_UNICODE: return trigger
            default: return nil
            }
        }
    }
}

/// Consume a handled press's release even when navigation changes the target
/// pane or the user releases its modifiers first (including Kitty key events).
struct GusttyKeybindingEvents {
    private var consumedKeys: Set<UInt16> = []

    mutating func handle(_ event: NSEvent, matches: (NSEvent) -> Bool, perform: () -> Void) -> Bool {
        if event.type == .keyUp { return consumedKeys.remove(event.keyCode) != nil }
        guard event.type == .keyDown else { return false }
        // A missing release outside the app must not swallow a later ordinary
        // press/release of the same physical key.
        if !event.isARepeat { consumedKeys.remove(event.keyCode) }
        // Dismissing a utility can remove the binding's target while its key
        // remains held. Don't leak autorepeat into the newly revealed shell.
        guard matches(event) else { return event.isARepeat && consumedKeys.contains(event.keyCode) }
        consumedKeys.insert(event.keyCode)
        perform()
        return true
    }
}
