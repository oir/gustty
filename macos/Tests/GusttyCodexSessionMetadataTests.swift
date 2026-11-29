import Foundation
import Testing
@testable import Ghostty

struct GusttyCodexSessionMetadataTests {
    private let first = "01234567-89ab-4cde-8fab-0123456789ab"
    private let second = "11234567-89ab-4cde-8fab-0123456789ab"

    @Test func onlyAnUnambiguousRolloutInTheConfiguredHomeSuppliesAnID() {
        let home = "/tmp/gustty-codex-metadata"
        let path = home + "/sessions/2026/11/15/rollout-2026-11-15T12-00-00-\(first).jsonl"
        #expect(GusttyCodexSessionMetadata.sessionID(writablePaths: [path, path], configurationDirectory: home) == first)
        for unrelated in ["/tmp/rollout-\(first).jsonl", home + "-other/sessions/rollout-\(first).jsonl",
                          home + "/sessions/\(first).jsonl", home + "/sessions/rollout-invalid.jsonl",
                          home + "/sessions/rollout-\(first).txt", home + "/archived_sessions/rollout-\(first).jsonl"] {
            #expect(GusttyCodexSessionMetadata.sessionID(writablePaths: [unrelated], configurationDirectory: home) == nil)
        }
        let other = path.replacingOccurrences(of: first, with: second)
        #expect(GusttyCodexSessionMetadata.sessionID(writablePaths: [path, other], configurationDirectory: home) == nil)
        #expect(GusttyCodexSessionMetadata.sessionID(writablePaths: [], configurationDirectory: home) == nil)
    }

    @Test func processLookupUsesWritableHandlesWithoutReadingHistoryOrChoosingTheLatestFile() throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("gustty-codex-metadata-\(UUID())")
        let sessions = home.appendingPathComponent("sessions/2026/11/15")
        try FileManager.default.createDirectory(at: sessions, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: home) }
        let firstFile = sessions.appendingPathComponent("rollout-2026-11-15T12-00-00-\(first).jsonl")
        let secondFile = sessions.appendingPathComponent("rollout-2026-11-15T13-00-00-\(second).jsonl")
        // Deliberately not JSON: the implementation must never parse a transcript.
        try Data("fixture".utf8).write(to: firstFile)
        try Data("newer fixture".utf8).write(to: secondFile)
        let reader = try FileHandle(forReadingFrom: firstFile)
        defer { try? reader.close() }
        #expect(GusttyCodexSessionMetadata.sessionID(processID: getpid(), configurationDirectory: home.path) == nil)
        let writer = try FileHandle(forWritingTo: firstFile)
        defer { try? writer.close() }
        #expect(GusttyCodexSessionMetadata.sessionID(processID: getpid(), configurationDirectory: home.path) == first)
        let other = try FileHandle(forWritingTo: secondFile)
        #expect(GusttyCodexSessionMetadata.sessionID(processID: getpid(), configurationDirectory: home.path) == nil)
        try other.close()
        #expect(GusttyCodexSessionMetadata.sessionID(processID: getpid(), configurationDirectory: home.path) == first)
        try writer.close()
        #expect(GusttyCodexSessionMetadata.sessionID(processID: getpid(), configurationDirectory: home.path) == nil)
    }
}
