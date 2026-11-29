import Foundation

/// Shell observations contain no command definitions, arguments or credentials.
struct GusttyShellIntegrationContext: Codable, Equatable, Sendable {
    enum Shell: String, Codable, Sendable { case zsh, bash, fish, unknown }
    enum Wrapper: String, Codable, Sendable { case active, alias, customFunction = "custom_function", missing, unknown }

    let shell: Shell
    let searchPath: String
    let codex: Wrapper
    let claude: Wrapper
    let codexDisabled: Bool
    let claudeDisabled: Bool

    var isValid: Bool {
        searchPath.utf8.count <= 32_768 && searchPath.rangeOfCharacter(from: .controlCharacters) == nil
    }

    static func capture(_ environment: [String: String]) -> Self? {
        let shell = environment["GUSTTY_INTEGRATION_SHELL"].flatMap(Shell.init(rawValue:)) ?? .unknown
        let value = Self(shell: shell, searchPath: environment["PATH"] ?? "",
                         codex: Wrapper(rawValue: environment["GUSTTY_CODEX_WRAPPER"] ?? "") ?? .unknown,
                         claude: Wrapper(rawValue: environment["GUSTTY_CLAUDE_WRAPPER"] ?? "") ?? .unknown,
                         codexDisabled: environment["GUSTTY_DISABLE_CODEX_INTEGRATION"] == "1",
                         claudeDisabled: environment["GUSTTY_DISABLE_CLAUDE_INTEGRATION"] == "1")
        return value.isValid ? value : nil
    }
}

struct GusttyHookObservation: Codable, Sendable {
    let agentID: UUID
    let terminalID: UUID
    let provider: GusttyAgentResume.Provider
    let status: GusttyAgentStatus
    let receivedAt: TimeInterval?
    let event: String?
}

struct GusttyIntegrationSnapshot: Codable, Sendable {
    let terminalID: UUID?
    let terminalAvailable: Bool
    let shell: GusttyShellIntegrationContext?
    let shellUpdatedAt: TimeInterval?
    let hooks: [GusttyHookObservation]
    var workingDirectory: String?
    var versionChecks: GusttyProviderVersionChecks?
}

struct GusttyIntegrationCheck: Codable, Sendable, Identifiable {
    enum State: String, Codable, Sendable { case passed, attention, unknown, disabled }
    let id: String
    let state: State
    let message: String
    var guidance: String?
}

struct GusttyProviderHealth: Codable, Sendable, Identifiable {
    let provider: GusttyAgentResume.Provider
    let executable: String?
    let version: String?
    let checks: [GusttyIntegrationCheck]
    let hooks: [GusttyHookObservation]

    var id: String { provider.rawValue }
    var title: String { provider == .codex ? "Codex" : "Claude Code" }
}

struct GusttyIntegrationHealth: Codable, Sendable {
    let checkedAt: TimeInterval
    let connection: GusttyIntegrationCheck
    let snapshot: GusttyIntegrationSnapshot?
    let providers: [GusttyProviderHealth]

    /// Version subprocesses run only on demand, off the app's main thread.
    static func collect(searchPath: String?, context: GusttyShellIntegrationContext?,
                        snapshot: GusttyIntegrationSnapshot?, connection: GusttyIntegrationCheck,
                        workingDirectory: String? = nil,
                        now: TimeInterval = Date().timeIntervalSince1970) -> Self {
        let providers = [GusttyAgentResume.Provider.codex, .claude].map { provider in
            providerHealth(provider, searchPath: searchPath, context: context, snapshot: snapshot,
                           workingDirectory: workingDirectory, now: now)
        }
        return .init(checkedAt: now, connection: connection, snapshot: snapshot, providers: providers)
    }

    private static func providerHealth(_ provider: GusttyAgentResume.Provider, searchPath: String?,
                                       context: GusttyShellIntegrationContext?, snapshot: GusttyIntegrationSnapshot?,
                                       workingDirectory: String?,
                                       now: TimeInterval) -> GusttyProviderHealth {
        let name = provider.rawValue
        var executable: String?, version: String?
        var checks: [GusttyIntegrationCheck] = []
        let checkVersion = (snapshot?.versionChecks ?? .init()).isEnabled(for: provider)
        if let searchPath = resolvedSearchPath(searchPath, workingDirectory: workingDirectory) {
            // Do not replay or retain a terminal's full environment.
            let environment = ["PATH": searchPath, "HOME": NSHomeDirectory(), "DISABLE_UPDATES": "1", "DISABLE_AUTOUPDATER": "1"]
            executable = try? GusttyProviderCLI.findExecutable(name, environment: environment)
            if let executable {
                checks.append(.init(id: "executable", state: .passed, message: "Found on the terminal's PATH."))
                if checkVersion {
                    do {
                        try GusttyProviderCLI.checkVersion(executable, provider: name, requirement: "a successful --version response",
                                                           environment: environment) { output in
                            if provider == .codex {
                                version = GusttyCodexCLI.versionString(output)
                            } else {
                                let text = output.trimmingCharacters(in: .whitespacesAndNewlines)
                                let pattern = #"^\d+\.\d+\.\d+ \(Claude Code\)$"#
                                if text.utf8.count <= 256, text.range(of: pattern, options: .regularExpression) != nil { version = text }
                            }
                            return true
                        }
                        let supported = version.map { provider == .codex ? GusttyCodexCLI.supportsVersion($0) : GusttyClaudeCLI.supportsVersion($0) } ?? false
                        checks.append(.init(id: "version", state: supported ? .passed : .attention,
                                            message: supported ? "Supported version." : "Version is unsupported or could not be recognized.",
                                            guidance: supported ? nil : "Requires \(provider == .codex ? "codex-cli 0.167.1" : "Claude Code 2.1.323") or newer."))
                    } catch {
                        checks.append(.init(id: "version", state: .unknown, message: "Version check failed or timed out.",
                                            guidance: "Run command \(name) --version in this terminal to inspect it."))
                    }
                }
            } else {
                checks.append(.init(id: "executable", state: .unknown, message: "Not found on the terminal's PATH.",
                                    guidance: "If you use \(name), install it or update this shell's PATH, then refresh."))
            }
        } else {
            checks.append(.init(id: "executable", state: .unknown,
                                message: searchPath == nil ? "No terminal PATH has been reported." : "Relative PATH entries need a known terminal directory.",
                                guidance: "Open a new integrated terminal, or run the check from that terminal."))
        }
        if !checkVersion {
            checks.append(.init(id: "version", state: .disabled, message: "Compatibility assumed by configuration.",
                                guidance: "gustty-\(name)-version-check = false; the version probe is skipped."))
        }
        checks.append(wrapperCheck(provider, context: context))
        let hooks = snapshot?.hooks.filter { $0.provider == provider } ?? []
        let received = hooks.compactMap(\.receivedAt).max()
        if let received {
            let recent = now - received < 300
            checks.append(.init(id: "hooks", state: recent ? .passed : .unknown,
                                message: recent ? "A running session has delivered accepted hooks." : "Hooks were received earlier; no recent report.",
                                guidance: recent ? nil : "Long operations can be quiet. Fresh activity will confirm reporting again."))
        } else {
            checks.append(.init(id: "hooks", state: .unknown,
                                message: hooks.isEmpty ? "No tracked session in this terminal." : "Registered launch; awaiting the first accepted hook.",
                                guidance: "Hooks are supplied per tracked launch. Review /hooks if requested; login/trust or idle startup may need interaction."))
        }
        return .init(provider: provider, executable: executable, version: version, checks: checks, hooks: hooks)
    }

    /// Never resolve a terminal's relative PATH against the application's cwd.
    static func resolvedSearchPath(_ path: String?, workingDirectory: String?) -> String? {
        guard let path else { return nil }
        var directories: [String] = []
        for entry in path.split(separator: ":", omittingEmptySubsequences: false) {
            if entry.hasPrefix("/") {
                directories.append(String(entry))
            } else {
                guard let workingDirectory, workingDirectory.hasPrefix("/") else { return nil }
                directories.append(URL(fileURLWithPath: workingDirectory)
                    .appendingPathComponent(entry.isEmpty ? "." : String(entry)).standardizedFileURL.path)
            }
        }
        return directories.joined(separator: ":")
    }

    static func wrapperCheck(_ provider: GusttyAgentResume.Provider, context: GusttyShellIntegrationContext?) -> GusttyIntegrationCheck {
        guard let context else {
            return .init(id: "wrapper", state: .unknown, message: "Shell wrapper has not been reported.",
                         guidance: "Use Ghostty shell integration in zsh, bash or fish; other shells can use agents run-\(provider.rawValue).")
        }
        let disabled = provider == .codex ? context.codexDisabled : context.claudeDisabled
        if disabled {
            return .init(id: "wrapper", state: .disabled, message: "Automatic tracking is disabled for this provider.",
                         guidance: "GUSTTY_DISABLE_\(provider.rawValue.uppercased())_INTEGRATION=1 is set. Explicit launchers still work.")
        }
        let wrapper = provider == .codex ? context.codex : context.claude
        switch wrapper {
        case .active: return .init(id: "wrapper", state: .passed, message: "Gustty's wrapper was active at the last shell observation.")
        case .alias, .customFunction:
            return .init(id: "wrapper", state: .unknown, message: wrapper == .alias ? "A shell alias customizes this command." : "An existing shell function customizes this command.",
                         guidance: "Gustty preserves your customization. Check where it forwards, or use agents run-\(provider.rawValue). Hook activity confirms actual tracking.")
        case .missing, .unknown:
            return .init(id: "wrapper", state: .attention, message: "Gustty's automatic wrapper is not confirmed in this shell.",
                         guidance: "Open a new integrated terminal after updating Gustty, or use agents run-\(provider.rawValue).")
        }
    }
}
