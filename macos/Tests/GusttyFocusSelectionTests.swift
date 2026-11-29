import Foundation
import Testing
@testable import Ghostty

@MainActor
struct GusttyFocusSelectionTests {
    @Test func detachmentAndReattachmentKeepTheSelectionRevision() {
        let state = GusttyFocusSelection(), input = NSObject()
        state.didSelect(input)
        let revision = state.revision
        state.didSelect(nil)
        state.didSelect(input)
        #expect(state.revision == revision)
    }

    @Test func anotherInputSupersedesEvenIfItDetachesBeforeRestoration() {
        let state = GusttyFocusSelection(), first = NSObject(), second = NSObject()
        state.didSelect(first)
        let revision = state.revision
        state.didSelect(second)
        state.didSelect(nil)
        #expect(state.revision != revision)
        let secondRevision = state.revision
        state.didSelect(first)
        #expect(state.revision != secondRevision)
        #expect(state.revision != revision)
    }

    @Test func explicitRequestSupersedesBeforeTheInputIsAttached() {
        let state = GusttyFocusSelection(), input = NSObject()
        state.didSelect(input)
        let revision = state.revision
        state.supersedeRestoration()
        #expect(state.revision != revision)
        let requested = state.revision
        state.didSelect(input)
        #expect(state.revision == requested)
    }

    @Test func windowsAreIndependentAndRemovedInputsAreNotRetained() {
        let first = GusttyFocusSelection(), other = GusttyFocusSelection()
        weak var input: NSObject?
        do {
            let view = NSObject()
            input = view
            first.didSelect(view)
        }
        #expect(input == nil)
        let revision = first.revision
        other.supersedeRestoration()
        #expect(first.revision == revision)
    }
}
