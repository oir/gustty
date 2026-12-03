import Foundation

/// Match Codex's empty-CODEX_HOME fallback and remember a launcher's custom
/// HOME so discovery/restoration don't use the GUI app's environment instead.
enum GusttyCodexHome {
    static var defaultDirectory: String {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".codex").path
    }

    static func overrideDirectory(environment: [String: String]) -> String? {
        if let directory = environment["CODEX_HOME"], !directory.isEmpty { return directory }
        guard let home = environment["HOME"], !home.isEmpty,
              home != FileManager.default.homeDirectoryForCurrentUser.path else { return nil }
        // NSString preserves relative paths, which capture's validation rejects.
        return (home as NSString).appendingPathComponent(".codex")
    }

    static func directory(environment: [String: String]) -> String {
        directory(configurationDirectory: overrideDirectory(environment: environment))
    }

    static func directory(configurationDirectory: String?) -> String {
        configurationDirectory.flatMap { $0.isEmpty ? nil : $0 } ?? defaultDirectory
    }
}
