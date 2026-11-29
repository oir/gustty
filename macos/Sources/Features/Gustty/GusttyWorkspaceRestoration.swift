import Foundation

/// Decode-only compatibility with the former spaces model. New launches save
/// only native windows; keep this type name for existing secure-coding archives.
struct GusttyWorkspaceRestoration: Codable {
    struct Space: Codable, Equatable {
        let id: UUID
        let name: String
        let workingDirectory: String?
        var tabIDs: [UUID] = []
    }

    static let coderKey = "Gustty.workspace"
    var version = 1
    let spaces: [Space]
    let selectedID: UUID
    let groups: [UUID: [TabGroup]]
    let lastSelectedTabs: [UUID: UUID]
    /// AppKit omits ordered-out windows. Keep their existing terminal archives
    /// opaque until native window restoration finishes, then decode only gaps.
    var hiddenTerminals: [UUID: Data]?

    func missingHiddenTerminals(restoredTabIDs: Set<UUID>) -> [(id: UUID, data: Data)] {
        spaces.filter { $0.id != selectedID }.flatMap(\.tabIDs).compactMap { id in
            guard !restoredTabIDs.contains(id), let data = hiddenTerminals?[id] else { return nil }
            return (id, data)
        }
    }

    struct TabGroup: Codable {
        let tabIDs: [UUID]
        let selectedTabID: UUID
        let frame: CGRect
    }

    /// Each old native group becomes a visible window. Missing/closed tabs do
    /// not reappear just because their IDs were retained in a space definition.
    func migrationGroups(restoredTabIDs: Set<UUID>) -> [TabGroup] {
        guard isValid else { return [] }
        return spaces.flatMap { groups[$0.id] ?? [] }.compactMap { group in
            let ids = group.tabIDs.filter { restoredTabIDs.contains($0) }
            guard let first = ids.first else { return nil }
            return .init(tabIDs: ids, selectedTabID: ids.contains(group.selectedTabID) ? group.selectedTabID : first,
                         frame: group.frame)
        }
    }

    var isValid: Bool {
        guard version == 1, !spaces.isEmpty,
              Set(spaces.map(\.id)).count == spaces.count,
              Set(spaces.map { $0.name.lowercased() }).count == spaces.count,
              spaces.contains(where: { $0.id == selectedID }),
              spaces.allSatisfy({ Self.validDefinition($0) }) else { return false }
        let ids = spaces.flatMap(\.tabIDs)
        guard Set(ids).count == ids.count else { return false }
        let hiddenIDs = Set(spaces.filter { $0.id != selectedID }.flatMap(\.tabIDs))
        guard Set(hiddenTerminals?.keys.map { $0 } ?? []).isSubset(of: hiddenIDs) else { return false }
        for (spaceID, savedGroups) in groups {
            guard let space = spaces.first(where: { $0.id == spaceID }) else { return false }
            let grouped = savedGroups.flatMap(\.tabIDs)
            guard Set(grouped).count == grouped.count, Set(grouped).isSubset(of: Set(space.tabIDs)) else { return false }
            for group in savedGroups {
                guard group.tabIDs.contains(group.selectedTabID),
                      group.frame.width > 0, group.frame.height > 0,
                      [group.frame.minX, group.frame.minY, group.frame.width, group.frame.height].allSatisfy(\.isFinite)
                else { return false }
            }
        }
        return lastSelectedTabs.allSatisfy { id, tabID in spaces.first(where: { $0.id == id })?.tabIDs.contains(tabID) == true }
    }

    static func validDefinition(_ space: Space) -> Bool {
        !space.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && space.name.count <= 80 && space.name.rangeOfCharacter(from: .controlCharacters) == nil
            && (space.workingDirectory.map { $0.hasPrefix("/") } ?? true)
    }
}

/// Stable tab identity. Older records also contain a space, which is ignored.
struct GusttyWindowRestoration: Codable {
    let tabID: UUID
}
