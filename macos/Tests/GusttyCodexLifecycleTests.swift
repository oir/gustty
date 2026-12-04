import Foundation
import Testing
@testable import Ghostty

struct GusttyCodexLifecycleTests {
    private func event(_ name: String, _ session: String, _ time: Double,
                       source: String? = nil, kind: GusttyCodexEvent.ConversationKind? = nil,
                       tool: String? = nil, outcome: String? = nil) -> GusttyCodexEvent {
        .init(name: name, sessionID: session, turnID: "turn", toolName: tool, toolID: "tool",
              outcome: outcome, source: source, conversationKind: kind, emittedAt: time)
    }

    @Test func changingMainSupersedesTheOldEndedTurnsQuestion() {
        for source in ["new", "clear", "resume"] {
            var state = GusttyCodexState()
            for report in [event("UserPromptSubmit", "old", 100),
                           event("PostToolUse", "old", 101, tool: "request_user_input_async"),
                           event("Stop", "old", 102)] {
                #expect(state.apply(report, now: report.emittedAt) == true)
            }
            #expect(state.status == .blocked)
            #expect(state.apply(event("SessionStart", "new", 103, source: source, kind: .persistent), now: 103) == true)
            #expect(state.sessionID == "new" && state.status == .unknown && state.detail == "Ready")
            #expect(state.apply(event("UserPromptSubmit", "new", 104), now: 104) == true)
            #expect(state.status == .working)
            #expect(state.apply(event("Stop", "new", 105), now: 105) == true)
            #expect(state.status == .done)
            #expect(state.apply(event("PostToolUse", "old", 106, tool: "request_user_input_async"), now: 106) == true)
            #expect(state.status == .done, "Delayed old questions cannot undo an explicit main change")
            state.expire(now: 500)
            #expect(state.apply(event("UserPromptSubmit", "new", 501), now: 501) == true)
            #expect(state.apply(event("Stop", "new", 502), now: 502) == true)
            #expect(state.status == .done)
        }
    }

    @Test func ordinaryForkKeepsFreshQuestionsAndMainChangeKeepsRunningBackgroundWork() {
        var fork = GusttyCodexState()
        for report in [event("UserPromptSubmit", "old", 100),
                       event("PostToolUse", "old", 101, tool: "request_user_input_async"), event("Stop", "old", 102),
                       event("SessionStart", "fork", 103, source: "fork", kind: .persistent),
                       event("UserPromptSubmit", "fork", 104), event("Stop", "fork", 105)] {
            #expect(fork.apply(report, now: report.emittedAt) == true)
        }
        #expect(fork.status == .blocked && fork.sessionID == "fork")
        fork.expire(now: 402)
        #expect(fork.status == .done)

        var running = GusttyCodexState()
        for report in [event("UserPromptSubmit", "old", 100),
                       event("SessionStart", "new", 101, source: "clear", kind: .persistent),
                       event("UserPromptSubmit", "new", 102), event("Stop", "new", 103)] {
            #expect(running.apply(report, now: report.emittedAt) == true)
        }
        #expect(running.status == .working)
        #expect(running.apply(event("PreModelRequest", "old", 350), now: 350) == true)
        running.expire(now: 400)
        #expect(running.status == .working, "Recent background work still contributes after switching main")
        #expect(running.apply(event("Stop", "old", 401), now: 401) == true)
        #expect(running.status == .done)
    }

    @Test func failedRequestsReleaseOtherCompletionsAndRetriesReactivateTheSameTurn() {
        for outcome in ["failed", "cancelled"] {
            var state = GusttyCodexState()
            for report in [event("UserPromptSubmit", "main", 100),
                           event("SessionStart", "side", 101, source: "fork", kind: .side),
                           event("UserPromptSubmit", "side", 102),
                           event("PostModelRequest", "side", 104, outcome: outcome), event("Stop", "main", 105)] {
                #expect(state.apply(report, now: report.emittedAt) == true)
            }
            #expect(state.status == .done && state.sessionID == "main")
            #expect(state.apply(event("PreModelRequest", "side", 103), now: 106) == true)
            #expect(state.status == .done, "A delayed pre-request hook cannot undo the failure")
            #expect(state.apply(event("PreModelRequest", "side", 107), now: 107) == true)
            #expect(state.status == .working, "A retry may use the same turn ID")
            #expect(state.apply(event("PostModelRequest", "side", 108, outcome: "success"), now: 108) == true)
            #expect(state.apply(event("Stop", "side", 109), now: 109) == true)
            #expect(state.status == .done)
        }
    }

    @Test func mainFailureRemainsVisibleButDoesNotPinItsReplacement() {
        var state = GusttyCodexState()
        #expect(state.apply(event("UserPromptSubmit", "old", 100), now: 100) == true)
        #expect(state.apply(event("PostModelRequest", "old", 101, outcome: "failed"), now: 101) == true)
        state.expire(now: 500)
        #expect(state.status == .unknown && state.detail == "Model request did not complete")
        #expect(state.apply(event("SessionStart", "new", 501, source: "resume", kind: .persistent), now: 501) == true)
        #expect(state.detail == "Ready")
        #expect(state.apply(event("UserPromptSubmit", "new", 502), now: 502) == true)
        #expect(state.apply(event("Stop", "new", 503), now: 503) == true)
        #expect(state.status == .done)
    }

    @Test func mainFailureSurvivesSideCompletionUntilWorkResumes() {
        for outcome in ["failed", "cancelled"] {
            for recovery in ["PreModelRequest", "UserPromptSubmit"] {
                var state = GusttyCodexState()
                for report in [event("UserPromptSubmit", "main", 100),
                               event("SessionStart", "side", 101, source: "fork", kind: .side),
                               event("UserPromptSubmit", "side", 102),
                               event("PostModelRequest", "main", 103, outcome: outcome)] {
                    #expect(state.apply(report, now: report.emittedAt) == true)
                }
                #expect(state.status == .working, "The side conversation still has work in progress")
                #expect(state.apply(event("Stop", "side", 104), now: 104) == true)
                #expect(state.status == .unknown && state.detail == "Model request did not complete")
                #expect(state.sessionID == "main")
                #expect(state.apply(event(recovery, "main", 105), now: 105) == true)
                #expect(state.status == .working && state.detail == nil)
                #expect(state.apply(event("Stop", "main", 106), now: 106) == true)
                #expect(state.status == .done)
            }
        }
    }

    @Test func interruptAfterMainFailureAllowsNewerSideCompletion() {
        var state = GusttyCodexState()
        for report in [event("UserPromptSubmit", "main", 100),
                       event("SessionStart", "side", 101, source: "fork", kind: .side),
                       event("UserPromptSubmit", "side", 102),
                       event("PostModelRequest", "main", 103, outcome: "failed"),
                       event("Interrupt", "main", 104), event("Stop", "side", 105)] {
            #expect(state.apply(report, now: report.emittedAt) == true)
        }
        #expect(state.status == .done && state.detail == nil && state.sessionID == "main")
    }

    @Test func expiredSideQuestionCanReactivateWithoutASecondSessionStart() {
        var state = GusttyCodexState()
        for report in [event("UserPromptSubmit", "main", 100), event("Stop", "main", 101),
                       event("SessionStart", "side", 102, source: "fork", kind: .side),
                       event("UserPromptSubmit", "side", 103),
                       event("PostToolUse", "side", 104, tool: "request_user_input_async"), event("Stop", "side", 105)] {
            #expect(state.apply(report, now: report.emittedAt) == true)
        }
        state.expire(now: 405)
        #expect(state.status == .done && state.blockedConversations.isEmpty)
        #expect(state.apply(event("PostToolUse", "side", 406, tool: "request_user_input_async"), now: 406) == true)
        #expect(state.status == .blocked && state.blockedConversations == ["side"])
        #expect(state.apply(event("UserPromptSubmit", "side", 407), now: 407) == true)
        #expect(state.status == .working && state.sessionID == "main")
        #expect(state.apply(event("Stop", "side", 408), now: 408) == true)
        #expect(state.status == .done)
    }

    @Test func failedRequestDoesNotEraseAnotherPendingQuestionInTheSameConversation() {
        var state = GusttyCodexState()
        for report in [event("UserPromptSubmit", "main", 100),
                       event("PostToolUse", "main", 101, tool: "request_user_input_async"),
                       event("PostModelRequest", "main", 102, outcome: "failed")] {
            #expect(state.apply(report, now: report.emittedAt) == true)
        }
        #expect(state.status == .blocked)
    }

    @Test func expiredPreviousMainCanReportProgressOrRetryWithoutANewPrompt() {
        var state = GusttyCodexState()
        for report in [event("UserPromptSubmit", "old", 100),
                       event("SessionStart", "new", 101, source: "clear", kind: .persistent),
                       event("UserPromptSubmit", "new", 102), event("Stop", "new", 103)] {
            #expect(state.apply(report, now: report.emittedAt) == true)
        }
        state.expire(now: 400)
        #expect(state.status == .done)
        #expect(state.apply(event("PreModelRequest", "old", 401), now: 401) == true)
        #expect(state.status == .working && state.sessionID == "new")
        #expect(state.apply(event("PostModelRequest", "old", 402, outcome: "failed"), now: 402) == true)
        #expect(state.status == .done)
        state.expire(now: 500)
        #expect(state.apply(event("PreModelRequest", "old", 501), now: 501) == true)
        #expect(state.status == .working)
        #expect(state.apply(event("Stop", "old", 502), now: 502) == true)
        #expect(state.status == .done)
    }
}
