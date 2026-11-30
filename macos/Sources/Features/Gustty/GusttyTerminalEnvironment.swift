import Foundation

/// Agent context belongs to a terminal's child processes, never to a new GUI
/// app or a newly created pane. Clear it before libghostty snapshots the app
/// environment and again from explicit surface overrides inherited on splits.
enum GusttyTerminalEnvironment {
    static let agentVariables = ["GUSTTY_AGENT_ID", "GUSTTY_AGENT_TOKEN", "GUSTTY_AGENT_PROTOCOL", "GUSTTY_AGENT_EXECUTABLE",
                                 "CODEX_THREAD_ID", "CLAUDECODE", "GUSTTY_RESUME_TOKEN"]

    static func prepare(_ configuration: inout Ghostty.SurfaceConfiguration, terminalID: UUID) {
        for name in agentVariables { configuration.environmentVariables.removeValue(forKey: name) }
        configuration.environmentVariables["GUSTTY_TERMINAL_ID"] = terminalID.uuidString
        configuration.environmentVariables["GUSTTY_SOCKET"] = GusttyControlSocket.appPath
        configuration.environmentVariables["GUSTTY_CLI"] = Bundle.main.executablePath
        configuration.environmentVariables["GUSTTY_RESUME_TOKEN"] = configuration.gusttyResumeToken?.uuidString
    }
}
