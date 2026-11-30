import Foundation

/// Versioned, one-request/one-response JSON messages for local app control.
struct GusttyControlRequest: Codable, Sendable {
    var version: Int = 1
    let command: String
    var terminalID: UUID?
    var windowID: UUID?
    var tabID: UUID?
    var name: String?
    var workingDirectory: String?
    var agentID: UUID?
    var status: String?
    var processID: Int32?
    var codexEvent: GusttyCodexEvent?
    var claudeEvent: GusttyClaudeEvent?
    var paneID: UUID?
    var direction: String?
    var date: String?
    var eventID: UUID?
    var taskID: UUID?
    var resumeContext: GusttyAgentResume.Context?
    var resumeToken: UUID?
    var targetPaneID: UUID?
    var amount: UInt16?
    var utilityToken: UUID?
    var utilityBundlePath: String?
    var utilityCommand: String?
    var shellContext: GusttyShellIntegrationContext?
    var shellObservedAt: TimeInterval?
    var customLaunch: GusttyCustomAgent.Launch?
    var customReport: GusttyCustomAgent.Report?
    var agentToken: UUID?
}

struct GusttyPaneInfo: Codable, Equatable, Identifiable, Sendable {
    enum Kind: String, Codable, Sendable { case terminal, agenda, tasks, nativeExtension = "extension" }

    let id: UUID
    let tabID: UUID
    let windowID: UUID?
    let kind: Kind
    let title: String
    let isFocused: Bool
}

struct GusttyTerminalInfo: Codable, Equatable, Sendable {
    let id: UUID
    let tabID: UUID
    let title: String
    let tabTitle: String
    let workingDirectory: String?
    let isFocused: Bool
    var windowID: UUID?
}

/// One visible native window, including all of its tabs.
struct GusttyWindowInfo: Codable, Equatable, Identifiable, Sendable {
    let id: UUID
    let title: String
    let tabIDs: [UUID]
    let selectedTabID: UUID
    let isKey: Bool
    let isMinimized: Bool
    let isFullscreen: Bool
}

struct GusttyTabInfo: Codable, Equatable, Identifiable, Sendable {
    let id: UUID
    let windowID: UUID
    let title: String
    let isSelected: Bool
}

enum GusttyAgentStatus: String, Codable, CaseIterable, Sendable {
    case unknown, idle, working, blocked, done, error

    var label: String { rawValue.capitalized }
}

protocol GusttyAgentState {
    var status: GusttyAgentStatus { get }
    var detail: String? { get }
    mutating func expire(now: TimeInterval)
}

struct GusttyAgentInfo: Codable, Equatable, Identifiable, Sendable {
    let id: UUID
    let terminalID: UUID
    var tabID: UUID
    var windowID: UUID
    let name: String
    let source: String
    var status: GusttyAgentStatus
    var statusDetail: String?
    var hasUnseenCompletion: Bool = false

    var sourceLabel: String {
        switch source {
        case "fixture": return "Simulated"
        case "claude": return "Claude Code"
        case "custom": return name
        default: return "Codex"
        }
    }
    var needsAttention: Bool { status == .blocked || status == .error || hasUnseenCompletion }
}

struct GusttyControlResponse: Codable, Sendable {
    enum CloseStatus: String, Codable, Sendable {
        case closed
        case confirmationPending = "confirmation_pending"
    }
    struct Failure: Error, Codable, Sendable {
        let code: String
        let message: String
    }

    var version: Int = 1
    let ok: Bool
    var terminals: [GusttyTerminalInfo]?
    var terminal: GusttyTerminalInfo?
    var error: Failure?
    var windows: [GusttyWindowInfo]?
    var window: GusttyWindowInfo?
    var tabs: [GusttyTabInfo]?
    var tab: GusttyTabInfo?
    var tabID: UUID?
    var agents: [GusttyAgentInfo]?
    var agent: GusttyAgentInfo?
    var panes: [GusttyPaneInfo]?
    var pane: GusttyPaneInfo?
    var agenda: GusttyAgendaInfo?
    var tasks: [GusttyTask]?
    var task: GusttyTask?
    var resume: GusttyAgentResume?
    var customResume: GusttyCustomAgentResume?
    var agentToken: UUID?
    var layout: GusttyLayoutSnapshot?
    var closeStatus: CloseStatus?
    var utilitySession: GusttyForegroundUtilityInfo?
    var utilityResult: String?
    var utilities: [GusttyUtilityDefinition]?
    var extensionInfo: GusttyExtensionInspection?
    var integrationSnapshot: GusttyIntegrationSnapshot?
    var integrationHealth: GusttyIntegrationHealth?

    static func failure(_ code: String, _ message: String) -> Self {
        .init(ok: false, error: .init(code: code, message: message))
    }

    func encoded() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return try encoder.encode(self)
    }
}
