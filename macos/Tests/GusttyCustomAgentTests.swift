import Foundation
import Testing
@testable import Ghostty

struct GusttyCustomAgentTests {
    private let launch = GusttyCustomAgent.Launch(app: "my-harness", executable: "/opt/harness")

    @Test func reportsFollowExplicitStateAndRejectLateDelivery() {
        var state = GusttyCustomAgentState()
        func apply(_ report: GusttyCustomAgent.Report) -> Bool { state.apply(report) }
        #expect(state.status == .unknown)
        #expect(apply(.init(sequence: 1, state: .idle)))
        #expect(state.status == .idle)
        #expect(apply(.init(sequence: 3, state: .blocked, kind: .question)))
        #expect(state.detail == "Needs input")
        #expect(!apply(.init(sequence: 2, state: .done)))
        #expect(!apply(.init(sequence: 3, state: .done)))
        state.expire(now: .greatestFiniteMagnitude)
        #expect(state.status == .blocked, "Async questions stay blocked until explicitly answered")
        #expect(apply(.init(sequence: 4, state: .working, msg: "Testing", progress: 40)))
        #expect(state.detail == "Testing · 40%")
        #expect(apply(.init(sequence: 5, state: .done)))
        #expect(state.status == .done && state.detail == nil)
        #expect(apply(.init(sequence: 6, state: .error)))
        #expect(state.status == .error)
        #expect(apply(.init(sequence: 7, resume: .init(clear: true))))
        #expect(state.status == .error, "A resume-only report leaves status intact")
        #expect(apply(.init(sequence: 8, state: .clear)))
        #expect(state.status == .unknown && state.detail == nil)
    }

    @Test func invalidReportsDoNotConsumeASequence() throws {
        let invalid: [GusttyCustomAgent.Report] = [
            .init(version: 2, sequence: 1, state: .working), .init(sequence: 0, state: .working),
            .init(sequence: 1), .init(sequence: 1, msg: "No state"),
            .init(sequence: 1, state: .working, msg: "\u{1b}[2J"),
            .init(sequence: 1, state: .working, msg: "two\nlines"),
            .init(sequence: 1, state: .working, msg: String(repeating: "x", count: 513)),
            .init(sequence: 1, state: .done, kind: .permission),
            .init(sequence: 1, state: .working, progress: -1),
            .init(sequence: 1, state: .working, progress: 101),
            .init(sequence: 1, state: .idle, progress: 0),
            .init(sequence: 1, state: .clear, msg: "Not clear")
        ]
        for report in invalid {
            var state = GusttyCustomAgentState()
            let accepted = state.apply(report)
            let retry = state.apply(.init(sequence: 1, state: .idle))
            #expect(!accepted && retry)
        }
        for json in [#"{"sequence":1,"state":"working"}"#,
                     #"{"version":1,"sequence":1,"state":"invented"}"#,
                     #"{"version":1,"sequence":1,"state":"working","progress":0.5}"#] {
            #expect(throws: (any Error).self) { try JSONDecoder().decode(GusttyCustomAgent.Report.self, from: Data(json.utf8)) }
        }
    }

    @Test func resumeUsesLiteralArgumentsAndOnlyTheLaunchedExecutable() throws {
        let command = GusttyCustomAgent.Command(argv: [launch.executable, "resume", "id ' $(touch /tmp/no)", ""], cwd: "/tmp/project")
        let saved = GusttyCustomAgentResume(launch: launch, name: "My Harness", command: command)
        #expect(saved.isValid)
        let data = try JSONEncoder().encode(saved)
        #expect(try JSONDecoder().decode(GusttyCustomAgentResume.self, from: data) == saved)
        #expect(try #require(String(data: data, encoding: .utf8)).contains("token") == false)
        #expect(GusttyCustomAgent.ResumeUpdate(clear: true).isValid(for: launch))
        for update in [GusttyCustomAgent.ResumeUpdate(), .init(argv: command.argv),
                       .init(clear: true, argv: command.argv, cwd: command.cwd),
                       .init(argv: ["/bin/sh", "-c", "echo no"], cwd: "/tmp"),
                       .init(argv: command.argv, cwd: "relative"),
                       .init(argv: [launch.executable, "a\0b"], cwd: "/tmp"),
                       .init(argv: [launch.executable, String(repeating: "x", count: 8193)], cwd: "/tmp")] {
            #expect(!update.isValid(for: launch))
        }
        let other = GusttyCustomAgentResume(launch: launch, name: saved.name,
            command: .init(argv: [launch.executable, "resume", "id", "' $(touch /tmp/no)", ""], cwd: command.cwd))
        #expect(saved.identity != other.identity, "Argument boundaries are part of session identity")
    }

    @Test func launchParserPreservesHarnessArguments() throws {
        let args = ["--app", "my-harness", "--name", "My Harness", "--", "./harness", "--name", "two words", "", "'$(no)'"]
        let invocation = try GusttyCustomAgentCLI.parseLaunch(args)
        #expect(invocation.app == "my-harness" && invocation.name == "My Harness")
        #expect(invocation.executable == "./harness" && invocation.arguments == ["--name", "two words", "", "'$(no)'"])
        for args in [["--app", "h"], ["--app", "h", "--"], ["--app", "bad app", "--", "h"],
                     ["--app", "h", "--app", "h", "--", "h"], ["--unknown", "h", "--", "h"]] {
            #expect(throws: (any Error).self) { try GusttyCustomAgentCLI.parseLaunch(args) }
        }
    }

    @Test func savedSessionsAreScopedToPaneAndClaimingProcess() throws {
        var queue = GusttyResumeQueue<GusttyCustomAgentResume>()
        let session = GusttyCustomAgentResume(launch: launch, name: "Harness",
            command: .init(argv: [launch.executable, "resume", "session"], cwd: "/tmp"))
        let pane = UUID()
        let enqueued = queue.enqueue(session, terminalID: pane)
        let token = try #require(enqueued)
        #expect(queue.enqueue(session, terminalID: UUID()) == nil)
        #expect(queue.claim(token, terminalID: UUID(), processID: 10) == nil)
        #expect(queue.claim(token, terminalID: pane, processID: 10) == session)
        #expect(queue.claim(token, terminalID: pane, processID: 11) == nil)
        #expect(queue.claim(token, terminalID: pane, processID: 10) == session)
        queue.remove(terminalID: pane)
        #expect(queue.claim(token, terminalID: pane, processID: 10) == nil)
    }
}
