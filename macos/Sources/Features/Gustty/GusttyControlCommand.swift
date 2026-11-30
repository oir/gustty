import Foundation

/// Validated application commands. Only the wire boundary handles optional
/// fields; domain operations receive explicit targets and typed arguments.
enum GusttyControlCommand {
    enum Direction: String, CaseIterable { case left, right, up, down }

    enum Terminal {
        case list, inspect(UUID), focus(UUID)
    }

    enum Window {
        case list, inspect(UUID), focus(UUID), create(directory: String?, focus: Bool = true)
        case tabs(window: UUID?), inspectTab(UUID), layout(UUID), focusTab(UUID)
        case createTab(window: UUID, directory: String?, utility: GusttyUtilityKind?, focus: Bool = true)

        var windowID: UUID? {
            switch self {
            case .inspect(let id), .focus(let id), .createTab(let id, _, _, _): id
            case .tabs(let id): id
            default: nil
            }
        }
        var directory: String? {
            switch self {
            case .create(let directory, _), .createTab(_, let directory, _, _): directory
            default: nil
            }
        }
        var utility: GusttyUtilityKind? {
            if case .createTab(_, _, let utility, _) = self { return utility }
            return nil
        }
        var focusesTarget: Bool {
            switch self {
            case .create(_, let focus), .createTab(_, _, _, let focus): focus
            default: true
            }
        }
    }

    enum Pane {
        case list, inspect(UUID), focus(UUID)
    }

    enum Close {
        case pane(UUID), tab(UUID), window(UUID)

        var paneID: UUID? {
            if case .pane(let id) = self { return id }
            return nil
        }
    }

    enum Layout {
        case split(UUID, Direction, utility: GusttyUtilityKind?, focus: Bool)
        case zoom(UUID), equalize(UUID)

        var paneID: UUID {
            switch self {
            case .split(let id, _, _, _), .zoom(let id), .equalize(let id): id
            }
        }

        var focusesNewPane: Bool {
            if case .split(_, _, _, let focus) = self { return focus }
            return true
        }

        var utility: GusttyUtilityKind? {
            if case .split(_, _, let utility, _) = self { return utility }
            return nil
        }
    }

    enum Edit {
        case resize(UUID, Direction, UInt16)
        case swap(UUID, UUID)
        case move(UUID, UUID, Direction)

        var paneID: UUID {
            switch self {
            case .resize(let id, _, _), .swap(let id, _), .move(let id, _, _): id
            }
        }
        var targetPaneID: UUID? {
            switch self {
            case .resize: nil
            case .swap(_, let id), .move(_, let id, _): id
            }
        }
        var actionName: String {
            switch self {
            case .resize: "Resize Split"
            case .swap: "Swap Panes"
            case .move: "Move Pane"
            }
        }
    }

    enum Agent {
        enum Launch {
            case fixture
            case provider(GusttyAgentResume.Provider, process: Int32, resume: GusttyAgentResume.Context?)
            case custom(GusttyCustomAgent.Launch, process: Int32, resumeToken: UUID?)
        }
        struct Registration {
            let terminalID: UUID
            let name: String
            let launch: Launch
        }
        case list, register(Registration), inspect(UUID), focus(UUID), remove(UUID)
        case report(UUID, GusttyAgentStatus)
        case customReport(UUID, token: UUID, GusttyCustomAgent.Report)
        case codexEvent(UUID, GusttyCodexEvent), claudeEvent(UUID, GusttyClaudeEvent)
        case claimResume(terminal: UUID, token: UUID, process: Int32)
    }

    enum Agenda {
        case list(date: String?), inspect(UUID), date(UUID, String), open(UUID, UUID)
    }

    enum Tasks {
        case list, add(String), setComplete(UUID, Bool)
    }

    enum Utility {
        case list
        case inspect(name: String, load: Bool)
        case open(terminal: UUID, kind: GusttyUtilityKind, process: Int32, token: UUID)
        case openNamed(terminal: UUID, name: String, process: Int32, token: UUID)
        case invoke(pane: UUID, json: String)
        case status(terminal: UUID, token: UUID)
    }

    enum Integration {
        case snapshot(UUID?)
        case report(UUID, GusttyShellIntegrationContext, observedAt: TimeInterval? = nil)
    }

    case terminal(Terminal), window(Window), pane(Pane), close(Close)
    case layout(Layout), edit(Edit), agent(Agent), agenda(Agenda), tasks(Tasks), utility(Utility)
    case integration(Integration)

}
