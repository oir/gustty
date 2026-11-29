import AppKit
import Cocoa
import GhosttyKit

if CommandLine.arguments.dropFirst().first == "+gustty" {
    exit(GusttyCLI.run(Array(CommandLine.arguments.dropFirst(2))))
}

#if DEBUG || GUSTTY_LOCAL_BUILD
// A new GUI app owns its endpoint even when launched from another Gustty
// terminal. +gustty commands above retain the caller's endpoint. Consume the
// explicit listener override once so nested app launches cannot inherit it.
let gusttyControlPath = GusttyControlSocket.appPath
unsetenv("GUSTTY_APP_SOCKET")
setenv("GUSTTY_SOCKET", gusttyControlPath, 1)

// +gustty commands retain their caller's agent context. A new GUI app must
// not carry it into independent terminals, even as defined-but-empty values.
for name in GusttyTerminalEnvironment.agentVariables { unsetenv(name) }

// An optimized core prefers GHOSTTY_RESOURCES_DIR over bundle discovery.
// Launching Gustty from another terminal must not load that app's shell
// scripts instead of our agent integration. Set this before ghostty_init
// snapshots the environment, including for the library's CLI actions.
if let resources = Bundle.main.resourceURL?.appendingPathComponent("ghostty", isDirectory: true),
   FileManager.default.fileExists(atPath: resources.appendingPathComponent("shell-integration").path) {
    setenv("GHOSTTY_RESOURCES_DIR", resources.path, 1)
}
#endif

// Initialize Ghostty global state. We do this once right away because the
// CLI APIs require it and it lets us ensure it is done immediately for the
// rest of the app.
if ghostty_init(UInt(CommandLine.argc), CommandLine.unsafeArgv) != GHOSTTY_SUCCESS {
    Ghostty.logger.critical("ghostty_init failed")

    // We also write to stderr if this is executed from the CLI or zig run
    switch Ghostty.launchSource {
    case .cli, .zig_run:
        let stderrHandle = FileHandle.standardError
        stderrHandle.write(
            "Ghostty failed to initialize! If you're executing Ghostty from the command line\n" +
            "then this is usually because an invalid action or multiple actions were specified.\n" +
            "Actions start with the `+` character.\n\n" +
            "View all available actions by running `ghostty +help`.\n")
        exit(1)

    case .app:
        // For the app we exit immediately. We should handle this case more
        // gracefully in the future.
        exit(1)
    }
}

// This will run the CLI action and exit if one was specified. A CLI
// action is a command starting with a `+`, such as `ghostty +boo`.
ghostty_cli_try_action()

_ = NSApplicationMain(CommandLine.argc, CommandLine.unsafeArgv)
