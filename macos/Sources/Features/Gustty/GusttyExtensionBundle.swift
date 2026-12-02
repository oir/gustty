import CryptoKit
import Foundation

/// Inspection does not load a bundle or instantiate its principal class.
struct GusttyExtensionBundle: Codable, Equatable, Sendable {
    let name: String
    let identifier: String
    let fingerprint: String
    var apiVersion: Int = 3
    var version: String?
    var build: String?

    static func inspect(_ url: URL) throws -> Self {
        let name = url.deletingPathExtension().lastPathComponent
        guard url.pathExtension == "gustty", GusttyExtensionName.isValid(name), !GusttyExtensionName.isReserved(name) else {
            throw failure("Name the bundle with 1–64 lowercase letters, digits, underscores or hyphens, starting with a letter (for example session-tasks.gustty). The command names list, inspect and invoke are reserved")
        }
        let manager = FileManager.default
        var hasher = SHA256(), bytes = 0, entries = 0
        func visit(_ directory: URL, relative: String) throws {
            guard try manager.attributesOfItem(atPath: directory.path)[.type] as? FileAttributeType == .typeDirectory else {
                throw failure("Extensions must contain regular directories and files, without symbolic links")
            }
            for file in try manager.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil).sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
                entries += 1
                guard entries <= 4096 else { throw failure("The extension contains too many files") }
                let path = relative + file.lastPathComponent
                let attributes = try manager.attributesOfItem(atPath: file.path)
                if attributes[.type] as? FileAttributeType == .typeDirectory {
                    hasher.update(data: Data("d:\(path)\0".utf8))
                    try visit(file, relative: path + "/")
                } else {
                    guard attributes[.type] as? FileAttributeType == .typeRegular,
                          let size = attributes[.size] as? NSNumber, size.intValue >= 0,
                          size.intValue <= 128 * 1024 * 1024 - bytes else {
                        throw failure("Extensions must contain regular files only and be at most 128 MiB")
                    }
                    let data = try Data(contentsOf: file)
                    bytes += data.count
                    guard data.count == size.intValue, bytes <= 128 * 1024 * 1024 else { throw failure("The bundle changed while being inspected") }
                    hasher.update(data: Data("f:\(path)\0\(data.count):".utf8))
                    hasher.update(data: data)
                }
            }
        }
        try visit(url, relative: "")
        let manifestURL = url.appendingPathComponent("Contents/Info.plist")
        let manifest = try Data(contentsOf: manifestURL)
        guard manifest.count <= 65_536,
              let info = try PropertyListSerialization.propertyList(from: manifest, format: nil) as? [String: Any],
              let identifier = info["CFBundleIdentifier"] as? String, !identifier.isEmpty, identifier.utf8.count <= 255,
              identifier.rangeOfCharacter(from: .controlCharacters) == nil,
              let version = info["GusttyUtilityAPIVersion"] as? Int, version == 3,
              let executable = info["CFBundleExecutable"] as? String, !executable.isEmpty,
              ![".", ".."].contains(executable), !executable.contains("/"), !executable.contains("\0"),
              manager.isExecutableFile(atPath: url.appendingPathComponent("Contents/MacOS").appendingPathComponent(executable).path) else {
            throw failure("Choose a compiled utility bundle with GusttyUtilityAPIVersion = 3 and a valid executable. Rebuild older extensions with the current SDK")
        }
        func versionString(_ key: String) throws -> String? {
            guard let value = info[key] else { return nil }
            guard let text = value as? String, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  text.utf8.count <= 100, text.rangeOfCharacter(from: .controlCharacters) == nil else {
                throw failure("\(key) must be a nonempty string of at most 100 UTF-8 bytes without control characters")
            }
            return text
        }
        return try .init(name: name, identifier: identifier,
                         fingerprint: hasher.finalize().map { String(format: "%02x", $0) }.joined(),
                         version: versionString("CFBundleShortVersionString"), build: versionString("CFBundleVersion"))
    }

    private static func failure(_ message: String) -> GusttyNativeExtensionError {
        .init(code: "extension_invalid", message: message)
    }
}
