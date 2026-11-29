import Darwin
import Foundation
import Testing
@testable import Ghostty

struct GusttyProviderCLITests {
    @Test func executableLookupPreservesPathOrderAndSkipsNonExecutableFiles() throws {
        try withDirectory { root in
            let first = root.appendingPathComponent("first 'bin'"), second = root.appendingPathComponent("second bin")
            for directory in [first, second] { try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true) }
            for name in ["codex", "claude"] {
                let skipped = try script("exit 0", in: first, name: name)
                try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: skipped.path)
                let selected = try script("exit 0", in: second, name: name)
                let environment = ["PATH": ":\(first.path)::\(second.path):"]
                #expect(try GusttyProviderCLI.findExecutable(name, environment: environment) == selected.path)
                try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: skipped.path)
                #expect(try GusttyProviderCLI.findExecutable(name, environment: environment) == skipped.path)
                #expect(failure { _ = try GusttyProviderCLI.findExecutable(name, environment: [:]) } == "\(name) was not found on PATH")
            }
        }
    }

    @Test func versionProbeUsesOnlyVersionArgumentAndDoesNotReadTerminalInput() throws {
        try withDirectory { root in
            for version in ["codex-cli 0.167.1", "2.1.323 (Claude Code)"] {
                let executable = try script("""
                [ "$#" -eq 1 ] && [ "$1" = --version ] || exit 9
                if read -r unexpected; then exit 8; fi
                printf '%s\\n' \(GusttyProviderCLI.shellQuote(version))
                printf 'ignored diagnostic\\n' >&2
                """, in: root)
                var checked = false
                try GusttyProviderCLI.checkVersion(executable.path, provider: "Fixture", requirement: "fixture version") { output in
                    checked = true
                    return output == version + "\n"
                }
                #expect(checked)
            }
        }
    }

    @Test func unsuccessfulVersionAndLaunchErrorsStayDistinct() throws {
        try withDirectory { root in
            let executable = try script("printf 'valid\\n'\nexit 7", in: root)
            var checked = false
            #expect(failure {
                try GusttyProviderCLI.checkVersion(executable.path, provider: "Fixture", requirement: "fixture version") { _ in
                    checked = true
                    return true
                }
            } == "This adapter requires fixture version")
            #expect(!checked, "A failed version process cannot be accepted by its output")
            _ = try script("printf 'unexpected format\\n'", in: root)
            #expect(failure {
                try GusttyProviderCLI.checkVersion(executable.path, provider: "Fixture", requirement: "fixture version") { $0 == "valid\n" }
            } == "This adapter requires fixture version")
            #expect(failure {
                try GusttyProviderCLI.checkVersion(root.appendingPathComponent("missing").path,
                                                   provider: "Fixture", requirement: "fixture version") { _ in true }
            }.hasPrefix("Could not run "))
        }
    }

    @Test(arguments: [false, true])
    func versionTimeoutKillsAndReapsItsProcess(closeOutput: Bool) throws {
        try withDirectory { root in
            let pidFile = root.appendingPathComponent("pid")
            let executable = try script("""
            printf '%s' "$$" > \(GusttyProviderCLI.shellQuote(pidFile.path))
            \(closeOutput ? "exec 1>&-" : "")
            exec /bin/sleep 10
            """, in: root)
            let start = ProcessInfo.processInfo.systemUptime
            #expect(failure {
                try GusttyProviderCLI.checkVersion(executable.path, provider: "Fixture", requirement: "fixture version", timeout: 0.5) { _ in true }
            } == "Timed out checking the Fixture version")
            #expect(ProcessInfo.processInfo.systemUptime - start < 5)
            let pid = try #require(Int32(String(contentsOf: pidFile, encoding: .utf8)))
            #expect(kill(pid, 0) == -1 && errno == ESRCH, "The timed-out version process must be gone")
        }
    }

    @Test func versionDeadlineIncludesStdoutInheritedByADescendant() throws {
        try withDirectory { root in
            let pidFile = root.appendingPathComponent("descendant-pid")
            let executable = try script("""
            printf 'valid\\n'
            /bin/sleep 4 &
            printf '%s' "$!" > \(GusttyProviderCLI.shellQuote(pidFile.path))
            exit 0
            """, in: root)
            defer {
                if let text = try? String(contentsOf: pidFile, encoding: .utf8), let pid = Int32(text) {
                    kill(pid, SIGKILL)
                }
            }
            let start = ProcessInfo.processInfo.systemUptime
            var checked = false
            #expect(failure {
                try GusttyProviderCLI.checkVersion(executable.path, provider: "Fixture", requirement: "fixture version", timeout: 0.5) { _ in
                    checked = true
                    return true
                }
            } == "Timed out checking the Fixture version")
            #expect(ProcessInfo.processInfo.systemUptime - start < 2)
            #expect(!checked, "Partial output must not be accepted while a descendant still holds stdout open")
        }
    }

    @Test func versionOutputAcceptsTheByteLimitAndRejectsOneByteMore() throws {
        try withDirectory { root in
            let file = root.appendingPathComponent("version-output")
            let executable = try script("exec /bin/cat \(GusttyProviderCLI.shellQuote(file.path))", in: root)
            // Multibyte text also checks that decoding happens after collection.
            let version = String(repeating: "λ", count: 4096)
            try version.write(to: file, atomically: true, encoding: .utf8)
            try GusttyProviderCLI.checkVersion(executable.path, provider: "Fixture", requirement: "fixture version") { $0 == version }
            try (version + "\n").write(to: file, atomically: true, encoding: .utf8)
            var checked = false
            #expect(failure {
                try GusttyProviderCLI.checkVersion(executable.path, provider: "Fixture", requirement: "fixture version") { _ in
                    checked = true
                    return true
                }
            } == "The Fixture version output exceeds the 8192-byte limit")
            #expect(!checked, "Oversized output must not reach the version parser")
        }
    }

    @Test func versionOutputFloodIsRejectedBeforeTheProcessTimeout() throws {
        try withDirectory { root in
            let pidFile = root.appendingPathComponent("pid")
            let executable = try script("""
            printf '%s' "$$" > \(GusttyProviderCLI.shellQuote(pidFile.path))
            while :; do printf '%s' '\(String(repeating: "x", count: 4096))'; done
            """, in: root)
            let start = ProcessInfo.processInfo.systemUptime
            var checked = false
            #expect(failure {
                try GusttyProviderCLI.checkVersion(executable.path, provider: "Fixture", requirement: "fixture version", timeout: 5) { _ in
                    checked = true
                    return true
                }
            } == "The Fixture version output exceeds the 8192-byte limit")
            #expect(ProcessInfo.processInfo.systemUptime - start < 2, "Drain stdout while running instead of waiting on a full pipe")
            #expect(!checked)
            let pid = try #require(Int32(String(contentsOf: pidFile, encoding: .utf8)))
            #expect(kill(pid, 0) == -1 && errno == ESRCH, "The noisy version process must be gone")
        }
    }

    @Test func shellQuotingRoundTripsEmptyAndLiteralShellSyntax() throws {
        let arguments = ["", "two words", "quote's", "$(printf substituted)", "`printf substituted`", "a\nb", "λ"]
        let process = Process(), output = Pipe()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", "printf '%s\\000' " + arguments.map(GusttyProviderCLI.shellQuote).joined(separator: " ")]
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        let values = output.fileHandleForReading.readDataToEndOfFile().split(separator: 0, omittingEmptySubsequences: false)
            .dropLast().compactMap { String(bytes: $0, encoding: .utf8) }
        #expect(process.terminationStatus == 0 && values == arguments)
    }

    @Test func hookInputAcceptsTheLimitAndRejectsOversizedReports() throws {
        try withDirectory { root in
            let file = root.appendingPathComponent("input")
            for size in [0, 1, 8192, 1_048_576, 1_048_577, 2_097_152] {
                let input = Data(repeating: 65, count: size)
                try input.write(to: file)
                let handle = try FileHandle(forReadingFrom: file)
                defer { try? handle.close() }
                let data = try GusttyProviderCLI.readHookInput(handle)
                if size <= 1_048_576 { #expect(data == input) } else { #expect(data == nil) }
            }
        }
    }

    @Test func failedExecReportsTheProvider() throws {
        try withDirectory { root in
            for provider in ["Codex", "Claude Code"] {
                #expect(failure {
                    try GusttyProviderCLI.replaceProcess(root.appendingPathComponent("missing").path,
                                                         arguments: ["two words", ""], provider: provider)
                }.hasPrefix("launch \(provider):"))
            }
        }
    }

    private func withDirectory(_ operation: (URL) throws -> Void) throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("gustty-provider-\(UUID())")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try operation(root)
    }

    private func script(_ body: String, in directory: URL, name: String = "provider 'fixture'") throws -> URL {
        let url = directory.appendingPathComponent(name)
        try ("#!/bin/sh\n" + body + "\n").write(to: url, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: url.path)
        return url
    }

    private func failure(_ operation: () throws -> Void) -> String {
        do { try operation(); Issue.record("Expected an error"); return "" } catch { return String(describing: error) }
    }
}
