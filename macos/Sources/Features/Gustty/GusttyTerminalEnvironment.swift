import Foundation

/// Agent context belongs to a terminal's child processes, never to a new GUI
/// app or a newly created pane. Clear it before libghostty snapshots the app
/// environment and again from explicit surface overrides inherited on splits.
enum GusttyTerminalEnvironment {
    static let agentVariables = ["GUSTTY_AGENT_ID", "GUSTTY_AGENT_TOKEN", "GUSTTY_AGENT_PROTOCOL", "GUSTTY_AGENT_EXECUTABLE",
                                 "CODEX_THREAD_ID", "CLAUDECODE", "GUSTTY_RESUME_TOKEN"]

    static func prepare(_ configuration: inout Ghostty.SurfaceConfiguration, terminalID: UUID,
                        agentCommands: GusttyAgentCommands = .init()) {
        for name in agentVariables { configuration.environmentVariables.removeValue(forKey: name) }
        configuration.environmentVariables["GUSTTY_TERMINAL_ID"] = terminalID.uuidString
        configuration.environmentVariables["GUSTTY_SOCKET"] = GusttyControlSocket.appPath
        configuration.environmentVariables["GUSTTY_CLI"] = Bundle.main.executablePath
        // Always replace inherited registrations, including with an empty
        // value. New panes use the current config after a reload or restore.
        configuration.environmentVariables[GusttyAgentCommands.environmentKey] = agentCommands.environmentValue
        configuration.environmentVariables["GUSTTY_RESUME_TOKEN"] = configuration.gusttyResumeToken?.uuidString
    }
}
