import Darwin
import Foundation
import Testing
@testable import Ghostty

struct GusttyTerminalEnvironmentTests {
    @Test func newTerminalsUseCurrentRegistrationsInsteadOfInheritedOnes() {
        var configuration = Ghostty.SurfaceConfiguration()
        configuration.environmentVariables["GUSTTY_AGENT_COMMANDS"] = "old-program"
        configuration.environmentVariables["GUSTTY_DISABLE_CUSTOM_AGENT_INTEGRATION"] = "1"
        var commands = GusttyAgentCommands()
        #expect(commands.apply(value: "my-program") == nil)
        #expect(commands.apply(value: "other-program") == nil)
        GusttyTerminalEnvironment.prepare(&configuration, terminalID: UUID(), agentCommands: commands)
        #expect(configuration.environmentVariables["GUSTTY_AGENT_COMMANDS"] == "my-program:other-program")
        #expect(configuration.environmentVariables["GUSTTY_DISABLE_CUSTOM_AGENT_INTEGRATION"] == "1")
        GusttyTerminalEnvironment.prepare(&configuration, terminalID: UUID())
        #expect(configuration.environmentVariables["GUSTTY_AGENT_COMMANDS"] == "")
    }

    @Test func appStartupRemovesInheritedAgentContext() {
        for name in GusttyTerminalEnvironment.agentVariables {
            #expect(getenv(name) == nil, "New GUI apps must not export \(name), even with an empty value")
        }
    }

    @Test(arguments: ["", "parent-agent"])
    func newPaneRemovesAgentContextAndKeepsUnrelatedOverrides(value: String) {
        var configuration = Ghostty.SurfaceConfiguration()
        for name in GusttyTerminalEnvironment.agentVariables { configuration.environmentVariables[name] = value }
        configuration.environmentVariables["GUSTTY_TERMINAL_ID"] = "parent-terminal"
        configuration.environmentVariables["GUSTTY_SOCKET"] = "/tmp/parent.sock"
        configuration.environmentVariables["KEEP_ME"] = "child setting"
        let terminalID = UUID()
        GusttyTerminalEnvironment.prepare(&configuration, terminalID: terminalID)
        for name in GusttyTerminalEnvironment.agentVariables {
            #expect(configuration.environmentVariables[name] == nil)
        }
        #expect(configuration.environmentVariables["GUSTTY_TERMINAL_ID"] == terminalID.uuidString)
        #expect(configuration.environmentVariables["GUSTTY_SOCKET"] == GusttyControlSocket.appPath)
        #expect(configuration.environmentVariables["GUSTTY_CLI"] == Bundle.main.executablePath)
        #expect(configuration.environmentVariables["KEEP_ME"] == "child setting")
    }

    @Test func restoredPaneExportsOnlyItsOwnResumeToken() {
        var configuration = Ghostty.SurfaceConfiguration()
        configuration.environmentVariables["GUSTTY_RESUME_TOKEN"] = "parent-token"
        let token = UUID()
        configuration.gusttyResumeToken = token
        GusttyTerminalEnvironment.prepare(&configuration, terminalID: UUID())
        #expect(configuration.environmentVariables["GUSTTY_RESUME_TOKEN"] == token.uuidString)
        #expect(configuration.environmentVariables["GUSTTY_AGENT_ID"] == nil)
    }
}
