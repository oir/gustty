import Foundation
import Testing
@testable import Ghostty

struct GusttyCodexHomeTests {
    @Test func hooksCaptureAndDiscoveryResolveTheSameHome() throws {
        let account = FileManager.default.homeDirectoryForCurrentUser.path
        let cases: [([String: String], String?)] = [
            ([:], nil), (["CODEX_HOME": ""], nil), (["HOME": ""], nil), (["HOME": account], nil),
            (["HOME": "/tmp/custom-home"], "/tmp/custom-home/.codex"),
            (["CODEX_HOME": "", "HOME": "/tmp/custom-home"], "/tmp/custom-home/.codex"),
            (["CODEX_HOME": "/tmp/codex", "HOME": "/tmp/custom-home"], "/tmp/codex")
        ]
        for (environment, override) in cases {
            let context = try #require(GusttyAgentResume.Context.capture(
                provider: .codex, arguments: ["resume", "--last"], directory: "/tmp", environment: environment))
            #expect(context.configurationDirectory == override)
            let expected = override ?? GusttyCodexHome.defaultDirectory
            #expect(GusttyCodexHome.directory(environment: environment) == expected)
            #expect(GusttyCodexHome.directory(configurationDirectory: context.configurationDirectory) == expected)
            let session = GusttyAgentResume(context: context, sessionID: UUID().uuidString)
            #expect(try JSONDecoder().decode(GusttyAgentResume.self, from: JSONEncoder().encode(session)) == session)
        }
    }

    @Test func invalidHomeDoesNotBecomeAnAbsoluteRestorationPath() {
        for home in ["relative", "/tmp/bad\nhome"] {
            #expect(GusttyAgentResume.Context.capture(provider: .codex, arguments: [], directory: "/tmp",
                                                       environment: ["HOME": home]) == nil)
        }
        let claude = GusttyAgentResume.Context.capture(provider: .claude, arguments: [], directory: "/tmp",
                                                      environment: ["HOME": "/tmp/custom-home"])
        #expect(claude?.configurationDirectory == nil)
    }
}
