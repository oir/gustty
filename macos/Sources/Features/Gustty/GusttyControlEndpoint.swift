import CryptoKit
import Darwin
import Foundation

/// Resolve before libghostty captures the GUI environment so every terminal
/// inherits the actual endpoint. CLI defaults use the same deterministic rule.
struct GusttyControlEndpoint {
    let path: String
    var diagnostic: String?

    static func resolve(environment: [String: String] = [:],
                        bundleID: String = Bundle.main.bundleIdentifier ?? "local.gustty.debug",
                        directory: String = GusttyControlSocket.directory,
                        temporaryDirectory: String? = userTemporaryDirectory) -> Self {
        // Explicit test/development paths must fail visibly, never silently move.
        if let path = environment["GUSTTY_APP_SOCKET"] { return .init(path: path) }
        let primary = "\(directory)/\(bundleID).sock"
        do {
            _ = try GusttyControlSocket.address(primary)
            try GusttyControlSocket.prepareDirectory(directory)
            return .init(path: primary)
        } catch {
            let reason = "Default control directory unavailable: \(error)"
            do {
                guard let temporaryDirectory else {
                    throw GusttyControlSocket.SocketError(message: "macOS did not provide a private temporary directory")
                }
                // Read the OS-provided location, not the caller's TMPDIR. Its
                // ownership and permissions protect the fallback from squatting.
                let root = (temporaryDirectory as NSString).standardizingPath
                try GusttyControlSocket.checkDirectory(root)
                let fallbackDirectory = "\(root)/gustty"
                let identity = SHA256.hash(data: Data(bundleID.utf8)).prefix(12).map { String(format: "%02x", $0) }.joined()
                let fallback = "\(fallbackDirectory)/\(identity).sock"
                _ = try GusttyControlSocket.address(fallback)
                try GusttyControlSocket.prepareDirectory(fallbackDirectory)
                return .init(path: fallback, diagnostic: "\(reason)\nUsing the private fallback: \(fallback)")
            } catch {
                return .init(path: primary, diagnostic: "\(reason)\nPrivate fallback unavailable: \(error)")
            }
        }
    }

    static var userTemporaryDirectory: String? {
        let size = confstr(_CS_DARWIN_USER_TEMP_DIR, nil, 0)
        guard size > 0 else { return nil }
        var buffer = [CChar](repeating: 0, count: size)
        guard confstr(_CS_DARWIN_USER_TEMP_DIR, &buffer, buffer.count) == size else { return nil }
        return String(cString: buffer)
    }
}
