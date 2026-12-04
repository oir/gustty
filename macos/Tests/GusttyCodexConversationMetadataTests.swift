import Darwin
import Foundation
import Testing
@testable import Ghostty

struct GusttyCodexConversationMetadataTests {
    private let sessionID = "01234567-89ab-4cde-8fab-0123456789ab"

    private func header(source: String? = "user", attached: Bool = false, id: String? = nil) throws -> Data {
        var payload: [String: Any] = ["id": id ?? sessionID, "attached_thread": attached,
                                     "base_instructions": ["text": "private instructions"]]
        if let source { payload["thread_source"] = source }
        return try JSONSerialization.data(withJSONObject: ["type": "session_meta", "payload": payload])
    }

    @Test func classificationUsesOnlyVerifiedSessionMetadata() throws {
        for source in ["user", nil] {
            #expect(GusttyCodexConversationMetadata.kind(header: try header(source: source), sessionID: sessionID) == .persistent)
        }
        #expect(GusttyCodexConversationMetadata.kind(header: try header(source: "tui_side_chat"), sessionID: sessionID) == .side)
        #expect(GusttyCodexConversationMetadata.kind(header: try header(attached: true), sessionID: sessionID) == .side)
        #expect(GusttyCodexConversationMetadata.kind(header: try header(source: "future-feature"), sessionID: sessionID) == nil)
        #expect(GusttyCodexConversationMetadata.kind(header: try header(id: UUID().uuidString), sessionID: sessionID) == nil)
        #expect(GusttyCodexConversationMetadata.kind(header: Data("bad JSON".utf8), sessionID: sessionID) == nil)
        let other = Data(#"{"type":"event_msg","payload":{"id":"01234567-89ab-4cde-8fab-0123456789ab"}}"#.utf8)
        #expect(GusttyCodexConversationMetadata.kind(header: other, sessionID: sessionID) == nil)
    }

    @Test func hookKeepsClassificationWithoutPathsOrTranscriptContent() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("gustty-codex-metadata-\(UUID())")
        let sessions = root.appendingPathComponent("sessions")
        try FileManager.default.createDirectory(at: sessions, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let file = sessions.appendingPathComponent("rollout-test-\(sessionID).jsonl")
        var data = try header(source: "tui_side_chat")
        data.append(Data("\nprivate transcript body\n".utf8))
        try data.write(to: file)
        var payload: [String: Any] = ["hook_event_name": "SessionStart", "session_id": sessionID,
                                     "source": "fork", "transcript_path": file.path]
        let event = try #require(try GusttyCodexEvent.decodeHook(JSONSerialization.data(withJSONObject: payload), now: 1,
                                                                 configurationDirectory: root.path))
        #expect(event.conversationKind == .side)
        let encoder = JSONEncoder()
        encoder.outputFormatting = .withoutEscapingSlashes
        let encoded = try #require(String(data: encoder.encode(event), encoding: .utf8))
        #expect(!encoded.contains("transcript") && !encoded.contains("private") && !encoded.contains(root.path))
        payload["hook_event_name"] = "UserPromptSubmit"
        #expect(try GusttyCodexEvent.decodeHook(JSONSerialization.data(withJSONObject: payload), now: 2,
                                                 configurationDirectory: root.path)?.conversationKind == .side)
        payload["transcript_path"] = NSNull()
        #expect(try GusttyCodexEvent.decodeHook(JSONSerialization.data(withJSONObject: payload), now: 3)?.conversationKind == .ephemeral)
        payload.removeValue(forKey: "transcript_path")
        #expect(try GusttyCodexEvent.decodeHook(JSONSerialization.data(withJSONObject: payload), now: 4)?.conversationKind == nil)
    }

    @Test func nullPathsOnlyClassifyLifecycleHooks() {
        for name in GusttyCodexEvent.names {
            let kind = GusttyCodexConversationMetadata.kind(["hook_event_name": name, "transcript_path": NSNull()],
                                                           configurationDirectory: nil)
            #expect(kind == (["SessionStart", "UserPromptSubmit"].contains(name) ? .ephemeral : nil))
        }
    }

    @Test func symlinkedSessionDirectoriesStillClassifyForks() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("gustty-codex-links-\(UUID())")
        let home = root.appendingPathComponent("home"), storage = root.appendingPathComponent("storage")
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: storage, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        for directory in ["sessions", "archived_sessions"] {
            let linked = home.appendingPathComponent(directory)
            try FileManager.default.createSymbolicLink(at: linked, withDestinationURL: storage)
            let file = linked.appendingPathComponent("rollout-test-\(sessionID).jsonl")
            for source in ["user", "tui_side_chat"] {
                try (header(source: source) + Data("\n".utf8)).write(to: file)
                for path in [file.path, file.resolvingSymlinksInPath().path] {
                    let kind = GusttyCodexConversationMetadata.kind(["hook_event_name": "SessionStart", "session_id": sessionID,
                                                                     "transcript_path": path], configurationDirectory: home.path)
                    #expect(kind == (source == "user" ? .persistent : .side))
                }
            }
        }
    }

    @Test func headerLimitExcludesTheNewline() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("gustty-codex-limit-\(UUID())")
        let sessions = root.appendingPathComponent("sessions")
        try FileManager.default.createDirectory(at: sessions, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let file = sessions.appendingPathComponent("rollout-test-\(sessionID).jsonl")
        let input: [String: Any] = ["hook_event_name": "SessionStart", "session_id": sessionID, "transcript_path": file.path]
        for extra in [0, 1] {
            var data = try header()
            data.append(Data(repeating: 32, count: GusttyCodexConversationMetadata.maximumHeaderBytes + extra - data.count))
            #expect(GusttyCodexConversationMetadata.kind(header: data, sessionID: sessionID) == (extra == 0 ? .persistent : nil))
            try (data + Data("\nprivate body\n".utf8)).write(to: file)
            #expect(GusttyCodexConversationMetadata.kind(input, configurationDirectory: root.path) == (extra == 0 ? .persistent : nil))
        }
    }

    @Test func metadataReadsAreBoundedAndRejectForeignPathsSymlinksAndSpecialFiles() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("gustty-codex-bounds-\(UUID())")
        let home = root.appendingPathComponent("home"), sessions = home.appendingPathComponent("sessions")
        try FileManager.default.createDirectory(at: sessions, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let file = sessions.appendingPathComponent("rollout-test-\(sessionID).jsonl")
        func classify(_ path: URL) -> GusttyCodexEvent.ConversationKind? {
            GusttyCodexConversationMetadata.kind(["hook_event_name": "SessionStart", "session_id": sessionID,
                                                   "transcript_path": path.path], configurationDirectory: home.path)
        }
        try (header() + Data("\n".utf8)).write(to: file)
        #expect(classify(file) == .persistent)
        let foreign = root.appendingPathComponent(file.lastPathComponent)
        try FileManager.default.moveItem(at: file, to: foreign)
        #expect(classify(foreign) == nil)
        try FileManager.default.createSymbolicLink(at: file, withDestinationURL: foreign)
        #expect(classify(file) == nil)
        try FileManager.default.removeItem(at: file)
        #expect(mkfifo(file.path, 0o600) == 0)
        #expect(classify(file) == nil, "Never wait for a writer on an arbitrary FIFO")
        try FileManager.default.removeItem(at: file)
        try Data(repeating: 32, count: GusttyCodexConversationMetadata.maximumHeaderBytes + 1).write(to: file)
        #expect(classify(file) == nil)
        try header().write(to: file)
        #expect(classify(file) == nil, "A partially written first record is not authoritative")
        try Data("not metadata\n".utf8).write(to: file)
        #expect(classify(file) == nil)
    }
}
