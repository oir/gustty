import Foundation
import Testing
@testable import Ghostty

struct GusttyCodexSelectionTests {
    private func event(_ name: String, _ session: String, _ time: Double,
                       source: String? = nil, kind: GusttyCodexEvent.ConversationKind? = nil) -> GusttyCodexEvent {
        .init(name: name, sessionID: session, turnID: "turn", source: source, conversationKind: kind, emittedAt: time)
    }

    @Test func unclassifiedForkCannotStealSeededHistoryButVerifiedForkCan() {
        for resolvedKind in [GusttyCodexEvent.ConversationKind.side, .ephemeral, .persistent] {
            var state = GusttyCodexState()
            #expect(state.seedSession("main") == true)
            #expect(state.apply(event("SessionStart", "fork", 100, source: "fork"), now: 100) == true)
            #expect(state.apply(event("UserPromptSubmit", "fork", 101), now: 101) == true)
            #expect(state.sessionID == "main" && state.status == .working)
            #expect(state.apply(event("UserPromptSubmit", "fork", 102, kind: resolvedKind), now: 102) == true)
            #expect(state.sessionID == (resolvedKind == .persistent ? "fork" : "main"))
        }
    }

    @Test func laterSideClassificationRestoresThePreviousMainEvenAfterPruning() {
        var state = GusttyCodexState()
        for report in [event("UserPromptSubmit", "main", 100, kind: .persistent), event("Stop", "main", 101),
                       event("SessionStart", "ambiguous", 102, source: "resume")] {
            #expect(state.apply(report, now: report.emittedAt) == true)
        }
        state.expire(now: 150)
        #expect(state.sessionID == "ambiguous")
        #expect(state.apply(event("UserPromptSubmit", "ambiguous", 151, kind: .side), now: 151) == true)
        #expect(state.sessionID == "main" && state.primaryIsRestorable && state.status == .working)
        #expect(state.apply(event("Stop", "ambiguous", 152), now: 152) == true)
        #expect(state.status == .done)
    }

    @Test func seedingRejectsKnownSideAndEphemeralConversationsWithoutErasingTheirWaits() {
        for kind in [GusttyCodexEvent.ConversationKind.side, .ephemeral] {
            var state = GusttyCodexState()
            for report in [event("SessionStart", "side", 100, source: "fork", kind: kind),
                           event("UserPromptSubmit", "side", 101), event("PermissionRequest", "side", 102)] {
                #expect(state.apply(report, now: report.emittedAt) == true)
            }
            #expect(state.seedSession("side") == false)
            #expect(state.sessionID == nil && state.status == .blocked && state.lastEvent == 102)
            #expect(state.seedSession("main") == true)
            #expect(state.status == .blocked)
            #expect(state.apply(event("PreModelRequest", "side", 103), now: 103) == true)
            #expect(state.status == .working && state.sessionID == "main")
        }
    }

    @Test func seedingAnExistingEligibleConversationKeepsItsTurnAndOrdering() {
        var state = GusttyCodexState()
        for report in [event("UserPromptSubmit", "candidate", 100, kind: .side),
                       event("PermissionRequest", "candidate", 101),
                       event("SessionStart", "candidate", 102, source: "compact", kind: .persistent)] {
            #expect(state.apply(report, now: report.emittedAt) == true)
        }
        #expect(state.sessionID == nil)
        #expect(state.seedSession("candidate") == true)
        #expect(state.status == .blocked && state.lastEvent == 102 && state.primaryIsRestorable)
        #expect(state.apply(event("PreModelRequest", "candidate", 103), now: 103) == true)
        #expect(state.status == .working)
        #expect(state.apply(event("Stop", "candidate", 104), now: 104) == true)
        #expect(state.status == .done)
    }

    @Test func persistentClassificationSurvivesNullPathsAndNonLifecycleMetadata() {
        var state = GusttyCodexState()
        #expect(state.apply(event("SessionStart", "main", 100, source: "startup", kind: .persistent), now: 100) == true)
        #expect(state.apply(event("UserPromptSubmit", "main", 101, kind: .ephemeral), now: 101) == true)
        #expect(state.primaryIsRestorable)
        #expect(state.apply(event("PreModelRequest", "main", 102, kind: .side), now: 102) == true)
        #expect(state.primaryIsRestorable && state.sessionID == "main")
    }

    @Test func onlyNewSideCompletionsOutrankTheMainLatestActivity() {
        var state = GusttyCodexState()
        for report in [event("UserPromptSubmit", "main", 100), event("Interrupt", "main", 101),
                       event("UserPromptSubmit", "side", 102, kind: .side), event("Stop", "side", 103)] {
            #expect(state.apply(report, now: report.emittedAt) == true)
        }
        #expect(state.status == .done, "A later side completion must not be hidden by an earlier main interrupt")
        #expect(state.apply(event("SessionStart", "new", 104, source: "clear", kind: .persistent), now: 104) == true)
        #expect(state.status == .unknown && state.detail == "Ready")
        #expect(state.apply(event("SessionStart", "side", 105, source: "compact", kind: .side), now: 105) == true)
        #expect(state.status == .unknown && state.detail == "Ready", "Compaction does not make an old completion new")
        #expect(state.apply(event("UserPromptSubmit", "new", 106), now: 106) == true)
        #expect(state.apply(event("Interrupt", "new", 107), now: 107) == true)
        #expect(state.status == .unknown && state.detail == "Interrupted")
        #expect(state.apply(event("SessionEnd", "new", 108), now: 108) == true)
        #expect(state.status == .unknown && state.detail == "Session ended")
        #expect(state.apply(event("UserPromptSubmit", "side", 109), now: 109) == true)
        #expect(state.apply(event("Stop", "side", 110), now: 110) == true)
        #expect(state.status == .done)
    }

    @Test func aFormerMainCanFinishBackgroundWorkAfterTheNewMainIsInterrupted() {
        var state = GusttyCodexState()
        for report in [event("UserPromptSubmit", "old", 100),
                       event("SessionStart", "new", 101, source: "fork", kind: .persistent),
                       event("UserPromptSubmit", "new", 102), event("Interrupt", "new", 103)] {
            #expect(state.apply(report, now: report.emittedAt) == true)
        }
        #expect(state.status == .working && state.sessionID == "new")
        #expect(state.apply(event("Stop", "old", 104), now: 104) == true)
        #expect(state.status == .done && state.sessionID == "new")
    }
}
