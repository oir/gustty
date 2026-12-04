import Foundation
import Testing
@testable import Ghostty

struct GusttyCodexConversationsTests {
    private func event(_ name: String, _ session: String, _ time: Double, turn: String = "turn",
                       source: String? = nil, kind: GusttyCodexEvent.ConversationKind? = nil,
                       tool: String? = nil, toolID: String? = nil) -> GusttyCodexEvent {
        .init(name: name, sessionID: session, turnID: turn, toolName: tool, toolID: toolID,
              source: source, conversationKind: kind, emittedAt: time)
    }

    @Test func sideConversationDoesNotReplaceMainAndClosingItKeepsMainHooksWorking() {
        let kinds: [GusttyCodexEvent.ConversationKind?] = [.ephemeral, .side, nil]
        for kind in kinds {
            var state = GusttyCodexState()
            let reports = [
                event("SessionStart", "main", 100, source: "startup", kind: .persistent),
                event("UserPromptSubmit", "main", 101),
                event("SessionStart", "side", 102, source: "fork", kind: kind),
                event("UserPromptSubmit", "side", 103),
                event("PreModelRequest", "main", 104),
                event("Stop", "side", 105),
                event("SessionEnd", "side", 106),
                event("UserPromptSubmit", "main", 107, turn: "next"),
                event("Stop", "main", 108, turn: "next")
            ]
            for report in reports {
                #expect(state.apply(report, now: report.emittedAt) == true)
                #expect(state.sessionID == "main")
                if (101...107).contains(report.emittedAt) { #expect(state.status == .working) }
            }
            #expect(state.status == .done && state.detail == nil)
            #expect(state.apply(event("PostToolUse", "side", 109), now: 109) == false)
            #expect(state.apply(event("SessionStart", "side", 104, source: "fork", kind: kind), now: 109) == false)
        }
    }

    @Test func attentionIsAggregatedAndQuestionsOnlyResolveWithinTheirConversation() {
        var state = GusttyCodexState()
        for report in [event("UserPromptSubmit", "main", 100),
                       event("SessionStart", "side", 101, source: "fork", kind: .ephemeral),
                       event("UserPromptSubmit", "side", 102)] {
            #expect(state.apply(report, now: report.emittedAt) == true)
        }
        #expect(state.status == .working)
        #expect(state.apply(event("PermissionRequest", "main", 103), now: 103) == true)
        #expect(state.status == .blocked)
        #expect(state.apply(event("PreModelRequest", "side", 104), now: 104) == true)
        #expect(state.status == .blocked, "A different conversation cannot resolve the approval")
        #expect(state.apply(event("PreToolUse", "side", 105, tool: "request_user_input_async", toolID: "question"), now: 105) == true)
        #expect(state.apply(event("PreModelRequest", "main", 106), now: 106) == true)
        #expect(state.status == .blocked)
        #expect(state.apply(event("Stop", "main", 107), now: 107) == true)
        #expect(state.apply(event("Stop", "side", 108), now: 108) == true)
        #expect(state.status == .blocked && state.primaryStatus == .done)
        #expect(state.apply(event("UserPromptSubmit", "side", 109), now: 109) == true)
        #expect(state.status == .working)
        #expect(state.apply(event("Stop", "side", 110), now: 110) == true)
        #expect(state.status == .done)
        #expect(state.apply(event("SessionEnd", "side", 111), now: 111) == true)
        #expect(state.status == .done && state.detail == nil)
    }

    @Test func delayedHooksAndExpiryAreIndependentBetweenConversations() {
        var state = GusttyCodexState()
        #expect(state.apply(event("UserPromptSubmit", "main", 100), now: 100) == true)
        #expect(state.apply(event("PermissionRequest", "main", 101), now: 101) == true)
        #expect(state.apply(event("SessionStart", "side", 102, source: "fork", kind: .ephemeral), now: 102) == true)
        #expect(state.apply(event("UserPromptSubmit", "side", 104), now: 104) == true)
        #expect(state.apply(event("PreModelRequest", "main", 103), now: 104) == true)
        #expect(state.status == .working)
        #expect(state.apply(event("UserPromptSubmit", "side", 400, turn: "next"), now: 400) == true)
        state.expire(now: 404)
        #expect(state.primaryStatus == .unknown && state.status == .working)
        #expect(state.apply(event("Stop", "side", 405, turn: "next"), now: 405) == true)
        #expect(state.status == .unknown, "A finished side turn cannot prove that a stale main turn finished")
        #expect(state.apply(event("Stop", "main", 406), now: 406) == true)
        #expect(state.status == .done)
    }

    @Test func explicitMainChangesStillWorkAndBackgroundCompactionDoesNotSelectHistory() {
        for source in ["startup", "clear", "resume", "fork"] {
            var state = GusttyCodexState()
            #expect(state.apply(event("UserPromptSubmit", "old", 100), now: 100) == true)
            #expect(state.apply(event("Stop", "old", 101), now: 101) == true)
            #expect(state.apply(event("SessionStart", "new", 102, source: source, kind: .persistent), now: 102) == true)
            #expect(state.sessionID == "new" && state.detail == "Ready")
            #expect(state.apply(event("UserPromptSubmit", "new", 103), now: 103) == true)
            #expect(state.apply(event("SessionStart", "old", 104, source: "compact", kind: .persistent), now: 104) == true)
            #expect(state.sessionID == "new" && state.status == .working)
            #expect(state.apply(event("SessionEnd", "old", 105), now: 105) == true)
            #expect(state.sessionID == "new" && state.status == .working)
        }
    }

    @Test func mainCanKeepWorkingAfterAnOrdinaryForkSelectsAnotherConversation() {
        var state = GusttyCodexState()
        #expect(state.apply(event("UserPromptSubmit", "old", 100), now: 100) == true)
        #expect(state.apply(event("SessionStart", "new", 101, source: "fork", kind: .persistent), now: 101) == true)
        #expect(state.apply(event("UserPromptSubmit", "new", 102), now: 102) == true)
        #expect(state.apply(event("Stop", "new", 103), now: 103) == true)
        #expect(state.sessionID == "new" && state.status == .working)
        #expect(state.apply(event("Stop", "old", 104), now: 104) == true)
        #expect(state.status == .done)
        #expect(state.apply(event("UserPromptSubmit", "old", 105, turn: "next", kind: .persistent), now: 105) == true)
        #expect(state.sessionID == "old" && state.status == .working)
    }

    @Test func sideFirstHooksDoNotStealDiscoveredOrRestoredHistory() {
        var state = GusttyCodexState()
        state.seedSession("main")
        #expect(state.apply(event("SessionStart", "side", 100, source: "fork", kind: .ephemeral), now: 100) == true)
        #expect(state.apply(event("UserPromptSubmit", "side", 101), now: 101) == true)
        #expect(state.sessionID == "main")
        #expect(state.apply(event("SessionEnd", "side", 102), now: 102) == true)
        #expect(state.sessionID == "main")
        #expect(state.apply(event("UserPromptSubmit", "main", 103), now: 103) == true)
        #expect(state.status == .working)

        var unknown = GusttyCodexState()
        #expect(unknown.apply(event("SessionStart", "side", 100, source: "fork", kind: .ephemeral), now: 100) == true)
        #expect(unknown.sessionID == nil, "Discovery of the real main must remain possible")
        unknown.seedSession("main")
        #expect(unknown.sessionID == "main")
    }

    @Test func repeatedSideChatsArePrunedAndClosedToolsCannotRecreateThem() {
        var state = GusttyCodexState()
        #expect(state.apply(event("UserPromptSubmit", "main", 100), now: 100) == true)
        for index in 0..<(GusttyCodexState.maximumConversations * 2) {
            let time = 101 + Double(index) * 31, session = "side-\(index)"
            #expect(state.apply(event("SessionStart", session, time, source: "fork", kind: .ephemeral), now: time) == true)
            #expect(state.apply(event("UserPromptSubmit", session, time + 1), now: time + 1) == true)
            #expect(state.apply(event("SessionEnd", session, time + 2), now: time + 2) == true)
            #expect(state.apply(event("PreModelRequest", session, time + 3), now: time + 3) == false)
        }
        #expect(state.sessionID == "main")
    }

    @Test func repeatedMainChangesDoNotExhaustTrackingWhileCodexRetainsOldSubscriptions() {
        var state = GusttyCodexState()
        for index in 0..<(GusttyCodexState.maximumConversations * 2) {
            let time = 100 + Double(index) * 31, session = "main-\(index)"
            #expect(state.apply(event("SessionStart", session, time, source: "clear", kind: .persistent), now: time) == true)
            #expect(state.apply(event("UserPromptSubmit", session, time + 1), now: time + 1) == true)
            #expect(state.apply(event("Stop", session, time + 2), now: time + 2) == true)
            #expect(state.sessionID == session && state.status == .done)
        }
    }

    @Test func sideInterruptWithoutSessionEndDoesNotMaskMainCompletion() {
        var state = GusttyCodexState()
        for report in [event("UserPromptSubmit", "main", 100),
                       event("SessionStart", "side", 101, source: "fork", kind: .ephemeral),
                       event("UserPromptSubmit", "side", 102),
                       event("PreToolUse", "side", 103, tool: "request_user_input_async", toolID: "question"),
                       event("Interrupt", "side", 104)] {
            #expect(state.apply(report, now: report.emittedAt) == true)
        }
        #expect(state.status == .working)
        #expect(state.apply(event("Stop", "main", 105), now: 105) == true)
        #expect(state.status == .done)
        #expect(state.apply(event("UserPromptSubmit", "side", 106, turn: "next"), now: 106) == true)
        #expect(state.sessionID == "main" && state.status == .working)
        #expect(state.apply(event("Stop", "side", 107, turn: "next"), now: 107) == true)
        #expect(state.apply(event("UserPromptSubmit", "main", 108, turn: "next"), now: 108) == true)
        #expect(state.apply(event("Interrupt", "main", 109, turn: "next"), now: 109) == true)
        #expect(state.status == .unknown && state.detail == "Interrupted")
    }

    @Test func expiredSideQuestionStopsMaskingMainAndCanBeReclaimed() {
        var state = GusttyCodexState()
        for report in [event("UserPromptSubmit", "main", 100), event("Stop", "main", 101),
                       event("SessionStart", "side", 102, source: "fork", kind: .side),
                       event("UserPromptSubmit", "side", 103),
                       event("PreToolUse", "side", 104, tool: "request_user_input_async", toolID: "question"),
                       event("Stop", "side", 105)] {
            #expect(state.apply(report, now: report.emittedAt) == true)
        }
        state.expire(now: 404)
        #expect(state.status == .blocked)
        state.expire(now: 405)
        #expect(state.status == .done)
        for index in 0..<(GusttyCodexState.maximumConversations * 2) {
            let time = 406 + Double(index) * 31, session = "side-\(index)"
            #expect(state.apply(event("UserPromptSubmit", session, time, kind: .side), now: time) == true)
            #expect(state.apply(event("Stop", session, time + 1), now: time + 1) == true)
            #expect(state.status == .done)
        }
        #expect(state.apply(event("UserPromptSubmit", "side", 5000, turn: "reply"), now: 5000) == true)
        #expect(state.apply(event("Stop", "side", 5001, turn: "reply"), now: 5001) == true)
        #expect(state.status == .done)
    }
}
