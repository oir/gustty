import Darwin
import Foundation

/// Hooks don't distinguish a saved /btw chat from an ordinary /fork. Read only
/// the bounded first session_meta record, retaining its classification alone.
/// No transcript path, instructions, prompts or responses cross the socket.
enum GusttyCodexConversationMetadata {
    static let maximumHeaderBytes = 512 * 1024

    static func kind(_ input: [String: Any], configurationDirectory: String?) -> GusttyCodexEvent.ConversationKind? {
        guard ["SessionStart", "UserPromptSubmit"].contains(input["hook_event_name"] as? String) else { return nil }
        if input["transcript_path"] is NSNull { return .ephemeral }
        guard let path = input["transcript_path"] as? String, let configurationDirectory,
              let session = input["session_id"] as? String, UUID(uuidString: session) != nil,
              let header = readHeader(path: path, sessionID: session, configurationDirectory: configurationDirectory) else { return nil }
        return kind(header: header, sessionID: session)
    }

    static func kind(header: Data, sessionID: String) -> GusttyCodexEvent.ConversationKind? {
        struct Header: Decodable {
            struct Metadata: Decodable {
                let id: String
                let thread_source: String?
                let attached_thread: Bool?
            }
            let type: String
            let payload: Metadata
        }
        guard header.count <= maximumHeaderBytes,
              let record = try? JSONDecoder().decode(Header.self, from: header), record.type == "session_meta",
              record.payload.id.lowercased() == sessionID.lowercased() else { return nil }
        if record.payload.thread_source == "tui_side_chat" || record.payload.attached_thread == true { return .side }
        // Older local rollouts predate thread_source. Unknown feature sources
        // cannot positively identify a user-selected main conversation.
        guard record.payload.thread_source == nil || record.payload.thread_source == "user" else { return nil }
        return .persistent
    }

    private static func readHeader(path: String, sessionID: String, configurationDirectory: String) -> Data? {
        guard path.hasPrefix("/"), configurationDirectory.hasPrefix("/"), !path.contains("\0") else { return nil }
        let file = URL(fileURLWithPath: path).resolvingSymlinksInPath()
        let root = URL(fileURLWithPath: configurationDirectory, isDirectory: true).resolvingSymlinksInPath()
        guard file.lastPathComponent.hasPrefix("rollout-"),
              file.lastPathComponent.lowercased().hasSuffix("-\(sessionID.lowercased()).jsonl"),
              ["sessions", "archived_sessions"].contains(where: {
                  file.path.hasPrefix(root.appendingPathComponent($0, isDirectory: true).resolvingSymlinksInPath().path + "/")
              }) else { return nil }
        let descriptor = open(file.path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK)
        guard descriptor >= 0 else { return nil }
        defer { close(descriptor) }
        var info = stat()
        guard fstat(descriptor, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_uid == getuid() else { return nil }
        var header = Data(), buffer = [UInt8](repeating: 0, count: 4096)
        // The newline is framing, not part of the bounded JSON record.
        while header.count <= maximumHeaderBytes {
            let count = read(descriptor, &buffer, min(buffer.count, maximumHeaderBytes + 1 - header.count))
            guard count > 0 else { return nil }
            if let newline = buffer.prefix(count).firstIndex(of: 10) {
                header.append(contentsOf: buffer.prefix(newline))
                return header
            }
            header.append(contentsOf: buffer.prefix(count))
        }
        return nil
    }
}
