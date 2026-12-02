import Foundation

enum GusttyUtilityKind: String, Codable, Sendable {
    case nativeExtension = "extension"

    var title: String { "Native Utility" }
    var symbol: String { "puzzlepiece.extension" }
    var paneKind: GusttyPaneInfo.Kind { .nativeExtension }
}

struct GusttyUtilityDefinition: Codable, Equatable, Sendable {
    let name: String
    let kind: GusttyUtilityKind
}
