import Foundation

/// App-owned preferences; terminal settings continue to use Ghostty's parser.
struct GusttyAppearance: Equatable {
    enum Icon: String { case color, mono, none }
    enum Label: String { case title, provider }
    enum AgentSort: String { case fixed, priority }
    enum StatusDisplay: String { case icons, text, both }
    enum AgentDensity: String { case comfortable, tight, compact }
    enum NotificationPosition: String { case topRight = "top-right", bottomRight = "bottom-right" }
    /// The bundled app icons. `macos-icon = custom` still takes a user's image.
    enum AppIconStyle: String { case system, light }

    var agentIcon: Icon = .color
    var agentLabel: Label = .title
    var showFolder = true
    var sidebarWidth: Double = 180
    var agentSort: AgentSort = .priority
    var statusDisplay: StatusDisplay = .icons
    var agentDensity: AgentDensity = .comfortable
    var appIcon: AppIconStyle = .system
    var notificationPosition: NotificationPosition = .topRight

    /// Empty values reset to defaults, as they do for Ghostty's scalar settings.
    mutating func apply(key: String, value: String?) -> String? {
        let defaults = Self()
        switch key {
        case "gustty-agent-icon":
            if value == "" { agentIcon = defaults.agentIcon; return nil }
            guard let value, let icon = Icon(rawValue: value) else {
                return "expected color, mono, or none"
            }
            agentIcon = icon
        case "gustty-agent-label":
            if value == "" { agentLabel = defaults.agentLabel; return nil }
            guard let value, let label = Label(rawValue: value) else {
                return "expected title or provider"
            }
            agentLabel = label
        case "gustty-agent-sort":
            if value == "" { agentSort = defaults.agentSort; return nil }
            guard let value, let sort = AgentSort(rawValue: value) else {
                return "expected fixed or priority"
            }
            agentSort = sort
        case "gustty-agent-status-display":
            if value == "" { statusDisplay = defaults.statusDisplay; return nil }
            guard let value, let display = StatusDisplay(rawValue: value) else {
                return "expected icons, text, or both"
            }
            statusDisplay = display
        case "gustty-agent-density":
            if value == "" { agentDensity = defaults.agentDensity; return nil }
            guard let value, let density = AgentDensity(rawValue: value) else {
                return "expected comfortable, tight, or compact"
            }
            agentDensity = density
        case "gustty-agent-show-folder":
            if value == "" { showFolder = defaults.showFolder; return nil }
            switch value {
            case nil, "1", "t", "T", "true": showFolder = true
            case "0", "f", "F", "false": showFolder = false
            default: return "expected true or false"
            }
        case "gustty-sidebar-width":
            if value == "" { sidebarWidth = defaults.sidebarWidth; return nil }
            guard let value, let width = Double(value), width.isFinite, (120...600).contains(width) else {
                return "expected a width from 120 to 600 points"
            }
            sidebarWidth = width
        case "gustty-notification-position":
            if value == "" { notificationPosition = defaults.notificationPosition; return nil }
            guard let value, let position = NotificationPosition(rawValue: value) else {
                return "expected top-right or bottom-right"
            }
            notificationPosition = position
        case "gustty-app-icon":
            if value == "" { appIcon = defaults.appIcon; return nil }
            // The former name still selects the system-rendered bundle icon.
            if value == "flat" { appIcon = .system; return nil }
            guard let value, let style = AppIconStyle(rawValue: value) else {
                return "expected system or light"
            }
            appIcon = style
        default: return "unknown Gustty setting"
        }
        return nil
    }
}
