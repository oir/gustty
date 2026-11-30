/// App-owned alert preferences. Routing is automatic; macOS owns native timing.
struct GusttyAgentNotificationSettings: Equatable {
    enum Policy: String { case temporary, persistent, off }
    enum Sound: String, CaseIterable { case off, `default`, tink }

    var needsInput: Policy = .persistent
    var done: Policy = .temporary
    var needsInputSound: Sound = .default
    var doneSound: Sound = .tink

    func policy(for status: GusttyAgentStatus) -> Policy {
        switch status {
        case .blocked, .error: needsInput
        case .done: done
        default: .off
        }
    }

    func sound(for status: GusttyAgentStatus) -> Sound {
        switch status {
        case .blocked, .error: needsInputSound
        case .done: doneSound
        default: .off
        }
    }

    /// Empty values restore defaults, matching Ghostty's scalar settings.
    mutating func apply(key: String, value: String?) -> String? {
        let status: GusttyAgentStatus
        switch key {
        case "gustty-agent-notify-needs-input", "gustty-agent-sound-needs-input": status = .blocked
        case "gustty-agent-notify-done", "gustty-agent-sound-done": status = .done
        default: return "unknown Gustty setting"
        }
        if key.hasPrefix("gustty-agent-sound-") {
            let sound = value == "" ? Self().sound(for: status) : value.flatMap(Sound.init(rawValue:))
            guard let sound else { return "expected default, tink, or off" }
            switch status {
            case .blocked: needsInputSound = sound
            default: doneSound = sound
            }
            return nil
        }
        let policy = value == "" ? Self().policy(for: status) : value.flatMap(Policy.init(rawValue:))
        guard let policy else { return "expected temporary, persistent, or off" }
        switch status {
        case .blocked: needsInput = policy
        default: done = policy
        }
        return nil
    }
}
