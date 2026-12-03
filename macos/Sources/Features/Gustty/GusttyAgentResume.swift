import Foundation

/// A reference to provider-owned history or an unused launch, never a saved prompt.
struct GusttyAgentResume: Codable, Equatable, Sendable, GusttyResumable {
    enum Provider: String, Codable, Sendable { case codex, claude }

    struct Context: Codable, Equatable, Sendable {
        let provider: Provider
        var workingDirectory: String
        let options: [String]
        let configurationDirectory: String?
        let canRelaunchWithoutSession: Bool

        init(provider: Provider, workingDirectory: String, options: [String], configurationDirectory: String?,
             canRelaunchWithoutSession: Bool = false) {
            self.provider = provider
            self.workingDirectory = workingDirectory
            self.options = options
            self.configurationDirectory = configurationDirectory
            self.canRelaunchWithoutSession = canRelaunchWithoutSession
        }

        private enum CodingKeys: String, CodingKey {
            case provider, workingDirectory, options, configurationDirectory, canRelaunchWithoutSession
        }

        init(from decoder: Decoder) throws {
            let values = try decoder.container(keyedBy: CodingKeys.self)
            provider = try values.decode(Provider.self, forKey: .provider)
            workingDirectory = try values.decode(String.self, forKey: .workingDirectory)
            options = try values.decode([String].self, forKey: .options)
            configurationDirectory = try values.decodeIfPresent(String.self, forKey: .configurationDirectory)
            canRelaunchWithoutSession = try values.decodeIfPresent(Bool.self, forKey: .canRelaunchWithoutSession) ?? false
        }

        var isValid: Bool {
            Self.validDirectory(workingDirectory)
                && (!canRelaunchWithoutSession || provider == .codex)
                && (configurationDirectory.map(Self.validDirectory) ?? true)
                && options.count <= 64 && options.reduce(0, { $0 + $1.utf8.count }) <= 8192
                && Self.capture(provider: provider, arguments: options, directory: workingDirectory,
                                environment: [:])?.options == options
        }

        static func validDirectory(_ value: String) -> Bool {
            value.hasPrefix("/") && value.utf8.count <= 4096 && value.rangeOfCharacter(from: .controlCharacters) == nil
        }

        /// Preserve supported launch settings, excluding prompts, attachments,
        /// picker/fork/worktree actions, hook commands, and arbitrary config.
        /// Unknown options disable automatic resume instead of changing intent.
        static func capture(provider: Provider, arguments: [String], directory: String,
                            environment: [String: String]) -> Self? {
            guard validDirectory(directory) else { return nil }
            let values: Set<String> = provider == .codex
                ? ["--model", "--profile", "--sandbox", "--ask-for-approval", "--local-provider", "--enable", "--disable", "--add-dir", "--config", "--cd"]
                : ["--model", "--permission-mode", "--effort", "--agent", "--fallback-model"]
            let aliases = provider == .codex
                ? ["-m": "--model", "-p": "--profile", "-s": "--sandbox", "-a": "--ask-for-approval", "-c": "--config", "-C": "--cd"]
                : ["-m": "--model"]
            let flags: Set<String> = provider == .codex
                ? ["--no-alt-screen", "--no-daemon", "--search", "--oss", "--strict-config", "--approve-for-me"]
                : ["--verbose", "--strict-mcp-config"]
            let discarded: Set<String> = provider == .codex
                ? ["--last", "--all", "--include-non-interactive", "--worktree"]
                : ["--continue", "-c", "--fork-session"]
            var options: [String] = [], cwd = directory, position = 0
            var canRelaunch = provider == .codex
            while position < arguments.count {
                let argument = arguments[position]
                guard argument.utf8.count <= 4096, argument.rangeOfCharacter(from: .controlCharacters) == nil else { return nil }
                if argument == "--" {
                    if position + 1 < arguments.count { canRelaunch = false }
                    break // The remaining text is a prompt, not configuration.
                }
                if discarded.contains(argument) { canRelaunch = false; position += 1; continue }
                if provider == .claude && ["--resume", "-r"].contains(argument) {
                    position += 1
                    if position < arguments.count && !arguments[position].hasPrefix("-") { position += 1 }
                    continue
                }
                if provider == .claude && argument.hasPrefix("--resume=") { position += 1; continue }
                if flags.contains(argument) { options.append(argument); position += 1; continue }
                if !argument.hasPrefix("-") { canRelaunch = false; position += 1; continue }
                let parts = argument.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
                var key = String(parts[0]), value = parts.count == 2 ? String(parts[1]) : nil
                if !key.hasPrefix("--"), key.count > 2, let long = aliases[String(key.prefix(2))] {
                    value = String(argument.dropFirst(2)); key = long
                } else { key = aliases[key] ?? key }
                guard values.contains(key) else { return nil }
                if value == nil {
                    position += 1
                    guard position < arguments.count else { return nil }
                    value = arguments[position]
                }
                guard let value, !value.isEmpty, !value.hasPrefix("-"), value.utf8.count <= 4096,
                      value.rangeOfCharacter(from: .controlCharacters) == nil else { return nil }
                if key == "--config" {
                    let name = value.split(separator: "=", maxSplits: 1).first.map(String.init) ?? ""
                    guard ["model", "model_reasoning_effort", "sandbox_mode", "approval_policy"].contains(name), value.contains("=") else { return nil }
                }
                if key == "--cd" {
                    cwd = URL(fileURLWithPath: value, relativeTo: URL(fileURLWithPath: directory, isDirectory: true)).standardizedFileURL.path
                } else { options += [key, value] }
                position += 1
            }
            // Do not preserve a shell's relative directory option across a cwd change.
            for index in options.indices where options[index] == "--add-dir" && index + 1 < options.count {
                options[index + 1] = URL(fileURLWithPath: options[index + 1], relativeTo: URL(fileURLWithPath: cwd, isDirectory: true)).standardizedFileURL.path
            }
            let configDirectory = provider == .codex
                ? GusttyCodexHome.overrideDirectory(environment: environment)
                : environment["CLAUDE_CONFIG_DIR"].flatMap { $0.isEmpty ? nil : $0 }
            guard configDirectory.map(validDirectory) ?? true,
                  options.count <= 64, options.reduce(0, { $0 + $1.utf8.count }) <= 8192 else { return nil }
            return .init(provider: provider, workingDirectory: cwd, options: options, configurationDirectory: configDirectory,
                         canRelaunchWithoutSession: canRelaunch)
        }
    }

    let context: Context
    let sessionID: String?
    /// Identifies this unused launch across saves, without inventing a provider session ID.
    let launchID: UUID?
    /// Last known activity, not a claim that the old process or turn survived.
    let lastStatus: GusttyAgentStatus?

    init(context: Context, sessionID: String, lastStatus: GusttyAgentStatus? = nil) {
        self.context = context
        self.sessionID = sessionID
        self.launchID = nil
        self.lastStatus = lastStatus
    }

    init(context: Context, launchID: UUID) {
        self.context = context
        self.sessionID = nil
        self.launchID = launchID
        self.lastStatus = nil
    }

    private enum CodingKeys: String, CodingKey { case context, sessionID, launchID, lastStatus }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        context = try values.decode(Context.self, forKey: .context)
        sessionID = try values.decodeIfPresent(String.self, forKey: .sessionID)
        launchID = try values.decodeIfPresent(UUID.self, forKey: .launchID)
        // Old archives and unrecognized status metadata still reopen the session.
        lastStatus = try? values.decode(GusttyAgentStatus.self, forKey: .lastStatus)
    }

    var restoredState: (status: GusttyAgentStatus, detail: String?) {
        switch lastStatus {
        case .done: return (.done, nil)
        case .working, .blocked, .error: return (.unknown, "Interrupted")
        case .unknown, .idle, nil: return (.unknown, "Restored")
        }
    }

    var isValid: Bool {
        guard context.isValid else { return false }
        if let sessionID { return UUID(uuidString: sessionID) != nil && launchID == nil }
        return launchID != nil && context.canRelaunchWithoutSession && lastStatus == nil
    }
    var identity: String {
        context.provider.rawValue + ":" + (sessionID?.lowercased() ?? "launch:\(launchID?.uuidString ?? "")")
    }
    var arguments: [String] {
        guard let sessionID else { return context.options }
        return context.options + (context.provider == .codex ? ["resume", sessionID] : ["--resume", sessionID])
    }
}

protocol GusttyResumable {
    var isValid: Bool { get }
    var identity: String { get }
}

typealias GusttyAgentResumeQueue = GusttyResumeQueue<GusttyAgentResume>

/// One-shot startup requests. A second pane referencing the same conversation
/// must not open a second agent against that history.
struct GusttyResumeQueue<Session: GusttyResumable> {
    struct Entry { let terminalID: UUID; let session: Session }
    private var entries: [UUID: Entry] = [:]
    private var claimed: [UUID: Int32] = [:]

    mutating func enqueue(_ session: Session, terminalID: UUID) -> UUID? {
        guard session.isValid, !entries.values.contains(where: {
            $0.terminalID == terminalID || $0.session.identity == session.identity
        }) else { return nil }
        let token = UUID()
        entries[token] = .init(terminalID: terminalID, session: session)
        return token
    }

    func session(for terminalID: UUID) -> Session? {
        entries.values.first { $0.terminalID == terminalID }?.session
    }

    func contains(identity: String, excluding terminalID: UUID) -> Bool {
        entries.values.contains { $0.terminalID != terminalID && $0.session.identity == identity }
    }

    mutating func claim(_ token: UUID, terminalID: UUID, processID: Int32) -> Session? {
        guard let entry = entries[token], entry.terminalID == terminalID,
              claimed[token] == nil || claimed[token] == processID else { return nil }
        // A socket response can be lost during startup. The same launcher may
        // retry its claim, but a second process cannot consume the request.
        claimed[token] = processID
        return entry.session
    }

    mutating func remove(terminalID: UUID) {
        for token in entries.keys where entries[token]?.terminalID == terminalID {
            entries.removeValue(forKey: token)
            claimed.removeValue(forKey: token)
        }
    }
}
