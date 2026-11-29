import Foundation
import Testing
@testable import Ghostty

struct GusttyWorkspaceRestorationTests {
    private let frame = CGRect(x: 10, y: 20, width: 900, height: 600)

    @Test func oldGroupsBecomeWindowsInOrderWithoutClosedTabs() throws {
        let a = UUID(), b = UUID(), first = UUID(), second = UUID(), third = UUID(), closed = UUID()
        let state = GusttyWorkspaceRestoration(
            spaces: [.init(id: a, name: "Main", workingDirectory: nil, tabIDs: [first, second]),
                     .init(id: b, name: "Project", workingDirectory: "/tmp/project", tabIDs: [closed, third])],
            selectedID: a,
            groups: [a: [.init(tabIDs: [second, first], selectedTabID: first, frame: frame)],
                     b: [.init(tabIDs: [closed, third], selectedTabID: closed, frame: frame)]],
            lastSelectedTabs: [a: first, b: closed])
        let decoded = try JSONDecoder().decode(GusttyWorkspaceRestoration.self, from: JSONEncoder().encode(state))
        #expect(decoded.isValid)
        let groups = decoded.migrationGroups(restoredTabIDs: [first, second, third])
        #expect(groups.map(\.tabIDs) == [[second, first], [third]])
        #expect(groups.map(\.selectedTabID) == [first, third])
        #expect(groups.allSatisfy { $0.frame == frame })
        #expect(decoded.migrationGroups(restoredTabIDs: []).isEmpty)
    }

    @Test func hiddenArchivesAreOpenedOnlyForMissingHiddenTabs() {
        let a = UUID(), b = UUID(), visible = UUID(), restored = UUID(), missing = UUID()
        let state = GusttyWorkspaceRestoration(
            spaces: [.init(id: a, name: "Main", workingDirectory: nil, tabIDs: [visible]),
                     .init(id: b, name: "Project", workingDirectory: nil, tabIDs: [restored, missing])],
            selectedID: a, groups: [:], lastSelectedTabs: [:],
            hiddenTerminals: [restored: Data([1]), missing: Data([2])])
        #expect(state.isValid)
        let gaps = state.missingHiddenTerminals(restoredTabIDs: [visible, restored])
        #expect(gaps.map(\.id) == [missing] && gaps.map(\.data) == [Data([2])])
        #expect(state.missingHiddenTerminals(restoredTabIDs: [visible, restored, missing]).isEmpty)
    }

    @Test func preservesMultipleNativeWindowsFromOneOldSpace() {
        let space = UUID(), a = UUID(), b = UUID()
        let state = GusttyWorkspaceRestoration(
            spaces: [.init(id: space, name: "Main", workingDirectory: nil, tabIDs: [a, b])], selectedID: space,
            groups: [space: [.init(tabIDs: [a], selectedTabID: a, frame: frame),
                             .init(tabIDs: [b], selectedTabID: b, frame: frame)]], lastSelectedTabs: [:])
        #expect(state.migrationGroups(restoredTabIDs: [a, b]).map(\.tabIDs) == [[a], [b]])
    }

    @Test func malformedOrFutureMetadataCannotInventWindows() {
        let space = UUID(), tab = UUID()
        let valid = GusttyWorkspaceRestoration(
            spaces: [.init(id: space, name: "Main", workingDirectory: nil, tabIDs: [tab])], selectedID: space,
            groups: [space: [.init(tabIDs: [tab], selectedTabID: tab, frame: frame)]], lastSelectedTabs: [:])
        var future = valid
        future.version = 99
        for state in [future,
                      .init(spaces: [], selectedID: space, groups: [:], lastSelectedTabs: [:]),
                      .init(spaces: valid.spaces, selectedID: UUID(), groups: [:], lastSelectedTabs: [:]),
                      .init(spaces: valid.spaces, selectedID: space,
                            groups: [space: [.init(tabIDs: [UUID()], selectedTabID: tab, frame: frame)]], lastSelectedTabs: [:]),
                      .init(spaces: valid.spaces, selectedID: space,
                            groups: [space: [.init(tabIDs: [tab], selectedTabID: tab, frame: .zero)]], lastSelectedTabs: [:]),
                      .init(spaces: valid.spaces, selectedID: space, groups: [:], lastSelectedTabs: [:],
                            hiddenTerminals: [tab: Data([1])])] {
            #expect(!state.isValid)
            #expect(state.migrationGroups(restoredTabIDs: [tab]).isEmpty)
        }
    }

    @Test func newTabMetadataReadsOldMembershipButWritesNoSpace() throws {
        let id = UUID()
        let old: [String: Any] = ["tabID": id.uuidString,
                                  "space": ["id": UUID().uuidString, "name": "Project", "tabIDs": []]]
        let decoded = try JSONDecoder().decode(GusttyWindowRestoration.self, from: JSONSerialization.data(withJSONObject: old))
        #expect(decoded.tabID == id)
        let encoded = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(decoded)) as? [String: Any])
        #expect(Set(encoded.keys) == ["tabID"])
    }

    @Test func secureCodingBridgeStillReadsLegacyWorkspaceType() throws {
        let id = UUID()
        let state = GusttyWorkspaceRestoration(
            spaces: [.init(id: id, name: "Project", workingDirectory: nil)], selectedID: id,
            groups: [:], lastSelectedTabs: [:])
        let coder = NSKeyedArchiver(requiringSecureCoding: true)
        coder.encode(CodableBridge(state), forKey: GusttyWorkspaceRestoration.coderKey)
        coder.finishEncoding()
        let decoder = try NSKeyedUnarchiver(forReadingFrom: coder.encodedData)
        decoder.requiresSecureCoding = true
        defer { decoder.finishDecoding() }
        let restored = try #require(decoder.decodeObject(of: CodableBridge<GusttyWorkspaceRestoration>.self,
                                                         forKey: GusttyWorkspaceRestoration.coderKey)?.value)
        #expect(restored.isValid && restored.selectedID == id)
    }
}
