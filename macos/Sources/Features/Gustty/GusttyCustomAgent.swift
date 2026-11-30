import Foundation

/// Experimental harness contract, independent of the local socket transport.
/// A future upstream OSC bridge can feed the same status/restoration model.
enum GusttyCustomAgent {
    static let version = 1
    static let maximumReportBytes = 65_536

    struct Launch: Codable, Equatable, Sendable {
        let app: String
        let executable: String

        var isValid: Bool {
            !app.isEmpty && app.utf8.count <= 64
                && app.utf8.allSatisfy { (97...122).contains($0) || (48...57).contains($0) || [45, 46, 95].contains($0) }
                && validPath(executable)
        }
    }

    struct Command: Codable, Equatable, Sendable {
        let argv: [String]
        let cwd: String

        func isValid(for launch: Launch) -> Bool {
            argv.first == launch.executable && argv.count <= 256 && validPath(cwd)
                && argv.allSatisfy { $0.utf8.count <= 8192 && !$0.utf8.contains(0) }
                && argv.reduce(0, { $0 + $1.utf8.count + 1 }) <= 32_768
        }
    }

    struct ResumeUpdate: Codable, Equatable, Sendable {
        var clear: Bool?
        var argv: [String]?
        var cwd: String?

        var command: Command? {
            guard let argv, let cwd else { return nil }
            return Command(argv: argv, cwd: cwd)
        }

        func isValid(for launch: Launch) -> Bool {
            if clear == true { return argv == nil && cwd == nil }
            return command?.isValid(for: launch) == true
        }
    }

    enum State: String, Codable, Sendable {
        case idle, working, blocked, done, error, clear

        var status: GusttyAgentStatus {
            switch self {
            case .idle: .idle
            case .working: .working
            case .blocked: .blocked
            case .done: .done
            case .error: .error
            case .clear: .unknown
            }
        }
    }

    enum Kind: String, Codable, Sendable { case permission, question, auth }

    struct Report: Codable, Equatable, Sendable {
        var version: Int = GusttyCustomAgent.version
        let sequence: Int
        var state: State?
        var msg: String?
        var kind: Kind?
        var progress: Int?
        var resume: ResumeUpdate?

        var isValid: Bool {
            version == GusttyCustomAgent.version && sequence > 0 && sequence <= 9_007_199_254_740_991
                && (state != nil || resume != nil)
                && (msg == nil || (state != nil && state != .clear && validText(msg!, limit: 512)))
                && (kind == nil || state == .blocked)
                && (progress == nil || ((state == .working || state == .blocked) && (0...100).contains(progress!)))
        }

        var detail: String? {
            let message = msg ?? kind.map {
                switch $0 {
                case .permission: "Needs permission"
                case .question: "Needs input"
                case .auth: "Needs authentication"
                }
            }
            guard let progress else { return message }
            return [message, "\(progress)%"].compactMap { $0 }.joined(separator: " · ")
        }
    }

    static func validText(_ text: String, limit: Int) -> Bool {
        !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && text.count <= limit
            && text.rangeOfCharacter(from: .controlCharacters) == nil
    }

    static func validPath(_ path: String) -> Bool {
        path.hasPrefix("/") && path.utf8.count <= 4096 && path.rangeOfCharacter(from: .controlCharacters) == nil
    }
}

struct GusttyCustomAgentState: GusttyAgentState {
    private(set) var sequence = 0
    private(set) var status: GusttyAgentStatus = .unknown
    private(set) var detail: String? = "Waiting for report"

    init(restored: Bool = false) {
        if restored { detail = "Restored" }
    }

    mutating func apply(_ report: GusttyCustomAgent.Report) -> Bool {
        guard report.isValid, report.sequence > sequence else { return false }
        sequence = report.sequence
        if let state = report.state {
            status = state.status
            detail = report.detail
        }
        return true
    }

    // Silence is normal while working or waiting for a person. The tracked
    // process, rather than a heartbeat, owns this row's lifetime.
    mutating func expire(now: TimeInterval) {}
}

struct GusttyCustomAgentResume: Codable, Equatable, Sendable, GusttyResumable {
    var version: Int = GusttyCustomAgent.version
    let launch: GusttyCustomAgent.Launch
    let name: String
    let command: GusttyCustomAgent.Command

    var isValid: Bool {
        version == GusttyCustomAgent.version && launch.isValid
            && GusttyCustomAgent.validText(name, limit: 80) && command.isValid(for: launch)
    }

    var identity: String {
        // JSON preserves argument boundaries, including empty strings. Neither
        // the display name nor a report credential identifies a saved session.
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return launch.app + ":" + ((try? encoder.encode(command).base64EncodedString()) ?? "")
    }
}
