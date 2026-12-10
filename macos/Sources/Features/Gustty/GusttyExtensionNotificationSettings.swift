/// Extension alerts are independent of agent status and alert preferences.
struct GusttyExtensionNotificationSettings: Equatable {
    typealias Policy = GusttyAgentNotificationSettings.Policy
    typealias Sound = GusttyAgentNotificationSettings.Sound

    var policy: Policy = .temporary
    var sound: Sound = .off

    mutating func apply(key: String, value: String?) -> String? {
        switch key {
        case "gustty-extension-notify":
            guard let policy = value == "" ? Self().policy : value.flatMap(Policy.init(rawValue:)) else {
                return "expected temporary, persistent, or off"
            }
            self.policy = policy
        case "gustty-extension-sound":
            guard let sound = value == "" ? Self().sound : value.flatMap(Sound.init(rawValue:)) else {
                return "expected default, tink, or off"
            }
            self.sound = sound
        default: return "unknown Gustty setting"
        }
        return nil
    }
}
