import Foundation

/// The built-in utility catalog. Terminal controllers only own utility panes;
/// constructing content and its presentation belongs here.
enum GusttyUtilityKind: String, Codable, CaseIterable, Identifiable, Sendable {
    case agenda, tasks
    case nativeExtension = "extension"

    // Installed native bundles are opened by name, not as built-in menu items.
    static let builtins: [Self] = [.agenda, .tasks]

    /// Keep the daily-use sidebar focused on terminals unless utilities are requested.
    static let sidebarItems: [Self] = {
        let setting = ProcessInfo.processInfo.environment["GUSTTY_SHOW_UTILITIES"]
        #if DEBUG
        return setting == "0" ? [] : builtins
        #else
        return setting == "1" ? builtins : []
        #endif
    }()

    var id: String { rawValue }
    var title: String {
        switch self {
        case .agenda: "Agenda"
        case .tasks: "Tasks"
        case .nativeExtension: "Native Utility"
        }
    }
    var symbol: String {
        switch self {
        case .agenda: "calendar"
        case .tasks: "checklist"
        case .nativeExtension: "puzzlepiece.extension"
        }
    }
    var paneKind: GusttyPaneInfo.Kind {
        switch self {
        case .agenda: .agenda
        case .tasks: .tasks
        case .nativeExtension: .nativeExtension
        }
    }
    var addCommand: String { "panes.add-\(rawValue)" }
    var splitCommand: String { "panes.split-\(rawValue)" }

    static func addCommand(_ command: String) -> Self? { builtins.first { $0.addCommand == command } }
    static func splitCommand(_ command: String) -> Self? { builtins.first { $0.splitCommand == command } }
}

struct GusttyUtilityDefinition: Codable, Equatable, Sendable {
    let name: String
    let kind: GusttyUtilityKind
}
