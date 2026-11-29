import Darwin
import Foundation
import Testing
@testable import Ghostty

struct GusttyControlEndpointTests {
    @Test(arguments: ["file", "directory", "symlink"])
    func unavailablePrimaryUsesAStablePrivateFallback(blocker: String) async throws {
        let root = URL(fileURLWithPath: "/tmp/ge-\(UUID())", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        let primary = root.appendingPathComponent("blocked")
        switch blocker {
        case "file": try Data("keep".utf8).write(to: primary)
        case "directory":
            try FileManager.default.createDirectory(at: primary, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o755])
        default: try FileManager.default.createSymbolicLink(at: primary, withDestinationURL: root)
        }
        let selection = GusttyControlEndpoint.resolve(bundleID: "example.gustty.test", directory: primary.path, temporaryDirectory: root.path)
        #expect(selection.path.hasPrefix(root.path + "/gustty/"))
        #expect(selection.diagnostic?.contains("private fallback") == true)
        #expect(selection.path.utf8.count < 104)
        let again = GusttyControlEndpoint.resolve(bundleID: "example.gustty.test", directory: primary.path, temporaryDirectory: root.path)
        #expect(again.path == selection.path)
        #expect(GusttyControlEndpoint.resolve(bundleID: "example.gustty.other", directory: primary.path, temporaryDirectory: root.path).path != selection.path)
        let server = try GusttyControlServer(path: selection.path) { _ in .init(ok: true) }
        defer { server.stop() }
        #expect(try await Task.detached { try GusttyControlSocket.request(.init(command: "list"), path: selection.path) }.value.ok)
        // A conflict must not be removed, chmodded or followed.
        if blocker == "file" { #expect(try String(contentsOf: primary, encoding: .utf8) == "keep") }
        if blocker == "directory" {
            #expect((try FileManager.default.attributesOfItem(atPath: primary.path)[.posixPermissions] as? NSNumber)?.intValue == 0o755)
        }
        if blocker == "symlink" { #expect(try FileManager.default.destinationOfSymbolicLink(atPath: primary.path) == root.path) }
    }

    @Test func defaultLocationRemainsPreferredAndExplicitPathsDoNotFallback() throws {
        let root = "/tmp/ge-\(UUID())"
        defer { try? FileManager.default.removeItem(atPath: root) }
        let selection = GusttyControlEndpoint.resolve(bundleID: "example", directory: root, temporaryDirectory: nil)
        #expect(selection.path == "\(root)/example.sock" && selection.diagnostic == nil)
        let explicit = GusttyControlEndpoint.resolve(environment: ["GUSTTY_APP_SOCKET": "/invalid/explicit.sock"],
                                                     directory: root, temporaryDirectory: nil)
        #expect(explicit.path == "/invalid/explicit.sock" && explicit.diagnostic == nil)
    }

    @Test func unusableFallbackIsReportedWithoutTouchingUnsafeDirectories() throws {
        let root = "/tmp/ge-\(UUID())"
        defer { try? FileManager.default.removeItem(atPath: root) }
        try FileManager.default.createDirectory(atPath: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o755])
        let selection = GusttyControlEndpoint.resolve(bundleID: "example", directory: root, temporaryDirectory: root)
        #expect(selection.path == "\(root)/example.sock")
        #expect(selection.diagnostic?.contains("Private fallback unavailable") == true)
        #expect(!FileManager.default.fileExists(atPath: root + "/gustty"))
        #expect(throws: (any Error).self) { try GusttyControlServer(path: selection.path) { _ in .init(ok: true) } }
    }

    @Test func macOSTemporaryDirectoryIgnoresEnvironmentOverrides() throws {
        let root = try #require(GusttyControlEndpoint.userTemporaryDirectory)
        #expect(root.hasPrefix("/"))
        try GusttyControlSocket.checkDirectory((root as NSString).standardizingPath)
    }

    @MainActor @Test func integrationHealthIncludesFallbackAndFailureDiagnostics() {
        let terminals = GusttyTerminalRegistry()
        let store = GusttyIntegrationStore(terminals: terminals, agents: GusttyAgentStore(terminals: terminals))
        store.controlDiagnostic = "Could not bind the control socket"
        #expect(store.connectionCheck(terminalAvailable: true).state == .attention)
        #expect(store.connectionCheck(terminalAvailable: true).guidance == store.controlDiagnostic)
        store.controlAvailable = true
        store.controlDiagnostic = "Using the private fallback: /private/example.sock"
        #expect(store.connectionCheck(terminalAvailable: true).state == .passed)
        #expect(store.connectionCheck(terminalAvailable: true).guidance == store.controlDiagnostic)
    }
}
