import XCTest

extension GhosttyCustomConfigCase {
    func gusttyLayout(_ binary: URL, _ socket: String, tabID: String) throws -> [String: Any] {
        try XCTUnwrap(gusttyCLI(binary, socket, ["tabs", "layout", tabID])["layout"] as? [String: Any])
    }

    /// Leaves in left-to-right / top-to-bottom tree order, including zoom-hidden panes.
    func gusttyLayoutPanes(_ layout: [String: Any]) throws -> [[String: Any]] {
        func leaves(_ node: [String: Any]) throws -> [[String: Any]] {
            if node["kind"] as? String == "pane" {
                return [try XCTUnwrap(node["pane"] as? [String: Any])]
            }
            XCTAssertEqual(node["kind"] as? String, "split")
            let children = try XCTUnwrap(node["children"] as? [[String: Any]])
            XCTAssertEqual(children.count, 2)
            return try children.flatMap(leaves)
        }
        return try leaves(XCTUnwrap(layout["root"] as? [String: Any]))
    }

    /// Invoke the shipped CLI as a sandbox-inheriting subprocess and retain diagnostics.
    func gusttyCLI(_ binary: URL, _ socket: String, _ args: [String], expectedExit: Int32 = 0) throws -> [String: Any] {
        let process = Process()
        process.executableURL = binary
        process.arguments = ["+gustty", "--socket", socket] + args
        let output = Pipe()
        process.standardOutput = output
        let errorURL = FileManager.default.temporaryDirectory.appendingPathComponent("gustty-cli-\(UUID().uuidString).log")
        try Data().write(to: errorURL)
        let errorFile = try FileHandle(forWritingTo: errorURL)
        defer {
            try? errorFile.close()
            try? FileManager.default.removeItem(at: errorURL)
        }
        process.standardError = errorFile
        try process.run()
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        let stdout = String(data: data, encoding: .utf8) ?? "Invalid UTF-8 output"
        let stderr = try String(contentsOf: errorURL, encoding: .utf8)
        let attachment = XCTAttachment(string: "Exit: \(process.terminationStatus)\nstdout:\n\(stdout)\nstderr:\n\(stderr)")
        attachment.name = "cli-\(args.joined(separator: "-"))"
        attachment.lifetime = .keepAlways
        add(attachment)
        guard process.terminationStatus == expectedExit else {
            throw NSError(domain: "GusttyUITests.CLI", code: Int(process.terminationStatus), userInfo: [
                NSLocalizedDescriptionKey: "CLI \(args.joined(separator: " ")) exited \(process.terminationStatus), " +
                    "expected \(expectedExit). stdout: \(stdout) stderr: \(stderr)"
            ])
        }
        let result = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(result["ok"] as? Bool, expectedExit == 0)
        return result
    }
}
