import Foundation
import Testing
@testable import Ghostty

struct GusttyAgentCommandTests {
    @Test func registrationsAppendDeduplicateAndReset() {
        var commands = GusttyAgentCommands()
        #expect(commands.environmentValue.isEmpty)
        #expect(commands.apply(value: "my-program") == nil)
        #expect(commands.apply(value: "other.agent_v2") == nil)
        #expect(commands.apply(value: "my-program") == nil)
        #expect(commands.names == ["my-program", "other.agent_v2"])
        #expect(commands.environmentValue == "my-program:other.agent_v2")
        #expect(commands.apply(value: "") == nil)
        #expect(commands.names.isEmpty)
    }

    @Test func shellSyntaxPathsAndReservedProvidersAreRejectedWithoutLosingRegistrations() {
        var commands = GusttyAgentCommands()
        #expect(commands.apply(value: "my-program") == nil)
        for value: String? in [nil, "Codex", "codex", "claude", "gustty", "ghostty", "-flag", "_internal", ".hidden", "1name",
                              "/usr/bin/program", "../program", "two words", "name:other", "a;touch nope", "$(nope)",
                              "a\nb", "a\0b", "a'", "a\"", "a\\b", "a*", "éxecutable", String(repeating: "a", count: 65)] {
            #expect(commands.apply(value: value) != nil)
            #expect(commands.names == ["my-program"])
        }
    }

    @Test func commandListIsBoundedButDuplicatesAndResetRemainAvailable() {
        var commands = GusttyAgentCommands()
        for index in 0..<64 { #expect(commands.apply(value: "agent-\(index)") == nil) }
        #expect(commands.apply(value: "overflow") != nil)
        #expect(commands.apply(value: "agent-0") == nil)
        #expect(commands.names.count == 64)
        #expect(commands.apply(value: "") == nil)
        #expect(commands.apply(value: "replacement") == nil)
        #expect(commands.names == ["replacement"])
    }

    @Test func automaticLaunchRequiresExactRegistrationAndAnIndependentForegroundTerminal() {
        let context = ["GUSTTY_TERMINAL_ID": UUID().uuidString, "GUSTTY_AGENT_COMMANDS": "my-program:other-program"]
        #expect(GusttyCustomAgentCLI.shouldTrackAutomatically("my-program", environment: context, foregroundTTY: true))
        #expect(!GusttyCustomAgentCLI.shouldTrackAutomatically("my-program", environment: context, foregroundTTY: false))
        for name in ["my", "program", "another-program", "my-program --arg", "/bin/my-program", "codex"] {
            #expect(!GusttyCustomAgentCLI.shouldTrackAutomatically(name, environment: context, foregroundTTY: true))
        }
        for (key, value) in [("GUSTTY_TERMINAL_ID", ""), ("GUSTTY_TERMINAL_ID", "invalid"), ("GUSTTY_AGENT_COMMANDS", ""),
                             ("GUSTTY_DISABLE_CUSTOM_AGENT_INTEGRATION", "1"), ("GUSTTY_AGENT_ID", "parent"),
                             ("CODEX_THREAD_ID", "parent"), ("CLAUDECODE", "1"),
                             ("GUSTTY_AGENT_COMMANDS", "my-program:" + String(repeating: "a", count: 4160))] {
            var changed = context
            changed[key] = value
            #expect(!GusttyCustomAgentCLI.shouldTrackAutomatically("my-program", environment: changed, foregroundTTY: true))
        }
    }
}
