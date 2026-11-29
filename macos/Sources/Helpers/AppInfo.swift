import Foundation

enum AppInfo {
    /// Match the name macOS uses for this build's Dock tile and application menu.
    static let displayName = Bundle.main.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String
        ?? Bundle.main.object(forInfoDictionaryKey: "CFBundleName") as? String
        ?? "Gustty"

    static let terminalTitlePlaceholder = "💨"
    static let defaultTerminalTitle = "\(terminalTitlePlaceholder) \(displayName)"
}

/// True if we appear to be running in Xcode.
func isRunningInXcode() -> Bool {
    ProcessInfo.processInfo.environment["__XCODE_BUILT_PRODUCTS_DIR_PATHS"] != nil
}
