import Foundation
import Testing
@testable import Ghostty

struct GusttyWindowCommandsTests {
    @Test func cliTargetsNativeWindowsAndTabsExplicitly() throws {
        let id = UUID()
        for command in ["windows", "tabs"] {
            let list = try GusttyCLI.parse([command, "list"], environment: [:]).request
            #expect(list.command == "\(command).list")
            #expect(gusttyValidationFailure(list) == nil)
            for action in ["inspect", "focus"] {
                let request = try GusttyCLI.parse([command, action, id.uuidString], environment: [:]).request
                #expect(command == "windows" ? request.windowID == id : request.tabID == id)
                #expect(gusttyValidationFailure(request) == nil)
            }
        }
        for args in [["windows", "create", "--directory", "/tmp/my project"],
                     ["tabs", "create", id.uuidString, "--directory", "/tmp/my project"]] {
            let request = try GusttyCLI.parse(args, environment: [:]).request
            #expect(request.workingDirectory == "/tmp/my project")
            #expect(gusttyValidationFailure(request) == nil)
        }
        let list = try GusttyCLI.parse(["tabs", "list", id.uuidString], environment: [:]).request
        #expect(list.windowID == id && list.tabID == nil)
        for kind in GusttyUtilityKind.builtins {
            #expect(gusttyValidationFailure(.init(command: kind.addCommand, windowID: id)) == nil)
        }
    }

    @Test func retiredSpacesAndAmbiguousTargetsAreRejected() throws {
        for args in [["spaces", "list"], ["spaces", "create", "Main"], ["spaces", "select", UUID().uuidString],
                     ["tabs", "create"], ["windows", "focus"], ["windows", "inspect", "bad-id"],
                     ["windows", "create", "name"], ["tabs", "list", "bad-id"],
                     ["tabs", "create", UUID().uuidString, "--bad", "/tmp"]] {
            #expect(throws: (any Error).self) { try GusttyCLI.parse(args, environment: [:]) }
        }
        let invalid: [GusttyControlRequest] = [
            .init(command: "windows.list", windowID: UUID()),
            .init(command: "windows.create", tabID: UUID()),
            .init(command: "windows.focus"),
            .init(command: "tabs.focus", windowID: UUID(), tabID: UUID()),
            .init(command: "tabs.create", tabID: UUID()),
            .init(command: "tabs.inspect", tabID: UUID(), workingDirectory: "/tmp"),
            .init(command: "windows.create", terminalID: UUID()),
            .init(command: "windows.list", resumeToken: UUID()),
            .init(command: "panes.add-agenda", windowID: UUID(), workingDirectory: "/tmp"),
        ]
        for request in invalid { #expect(gusttyValidationFailure(request)?.error?.code == "invalid_request") }
        #expect(gusttyValidationFailure(.init(command: "spaces.list"))?.error?.code == "unknown_command")
        #expect(gusttyValidationFailure(.init(version: 2, command: "windows.list"))?.error?.code == "unsupported_version")
    }

    @Test(arguments: ["windows", "tabs"])
    func creationFocusIsExplicitAndOptionsAreUnambiguous(_ group: String) throws {
        let id = UUID()
        let prefix = group == "windows" ? [group, "create"] : [group, "create", id.uuidString]
        for options in [[], ["--directory", "/tmp/my project"], ["--no-focus"],
                        ["--directory", "/tmp/my project", "--no-focus"],
                        ["--no-focus", "--directory", "/tmp/my project"]] {
            let request = try GusttyCLI.parse(prefix + options, environment: [:]).request
            let noFocus = options.contains("--no-focus")
            #expect(request.command == "\(group).\(noFocus ? "create-no-focus" : "create")")
            let decoded = try JSONDecoder().decode(GusttyControlRequest.self, from: JSONEncoder().encode(request))
            guard case .window(let command) = try GusttyControlCommand.parse(decoded) else {
                Issue.record("Expected window command"); continue
            }
            #expect(command.focusesTarget == !noFocus)
            #expect(command.directory == (options.contains("--directory") ? "/tmp/my project" : nil))
            if group == "windows" {
                guard case .create = command else { Issue.record("Expected window creation"); continue }
                #expect(command.windowID == nil)
            } else {
                guard case .createTab(_, _, nil, _) = command else { Issue.record("Expected terminal tab creation"); continue }
                #expect(command.windowID == id)
            }
        }
        for options in [["--no-focus", "--no-focus"], ["--directory"], ["--directory", "--no-focus"],
                        ["--directory", "/tmp", "--directory", "/tmp"], ["--no-focus", "extra"],
                        ["--bad"], ["--no-focus=true"]] {
            #expect(throws: (any Error).self) {
                try GusttyCLI.parse(prefix + options, environment: [:])
            }
        }
    }

    @Test func protocolDescribesWindowTabPaneHierarchy() throws {
        let id = UUID(), tab = UUID()
        let response = GusttyControlResponse(ok: true,
            windows: [.init(id: id, title: "Shell", tabIDs: [tab], selectedTabID: tab,
                            isKey: true, isMinimized: false, isFullscreen: true)],
            tabs: [.init(id: tab, windowID: id, title: "Shell", isSelected: true)])
        let decoded = try JSONDecoder().decode(GusttyControlResponse.self, from: response.encoded())
        #expect(decoded.windows == response.windows && decoded.tabs == response.tabs)
        let old = try JSONDecoder().decode(GusttyControlRequest.self, from: Data(#"{"version":1,"command":"list"}"#.utf8))
        #expect(old.windowID == nil && old.tabID == nil)
    }
}
