import Darwin
import Foundation

/// Codex keeps its selected rollout open for writing even before a resumed
/// session sends a hook. Inspect only that process's file metadata, never history
/// contents or a directory's most-recent file. Ambiguous results remain unknown.
enum GusttyCodexSessionMetadata {
    static func sessionID(processID: Int32, configurationDirectory: String) -> String? {
        let stride = MemoryLayout<proc_fdinfo>.stride
        let needed = proc_pidinfo(processID, PROC_PIDLISTFDS, 0, nil, 0)
        guard needed > 0, needed <= stride * 4096 else { return nil }
        var descriptors = [proc_fdinfo](repeating: .init(), count: Int(needed) / stride + 32)
        let bytes = descriptors.withUnsafeMutableBytes {
            proc_pidinfo(processID, PROC_PIDLISTFDS, 0, $0.baseAddress, Int32($0.count))
        }
        guard bytes > 0, bytes < descriptors.count * stride else { return nil }
        var paths: [String] = []
        for descriptor in descriptors.prefix(Int(bytes) / stride) where descriptor.proc_fdtype == PROX_FDTYPE_VNODE {
            var info = vnode_fdinfowithpath()
            let size = Int32(MemoryLayout.size(ofValue: info))
            guard proc_pidfdinfo(processID, descriptor.proc_fd, PROC_PIDFDVNODEPATHINFO, &info, size) == size,
                  info.pfi.fi_openflags & UInt32(FWRITE) != 0 else { continue }
            let path = withUnsafeBytes(of: info.pvip.vip_path) {
                String(bytes: $0.prefix(while: { $0 != 0 }), encoding: .utf8)
            }
            if let path { paths.append(path) }
        }
        return sessionID(writablePaths: paths, configurationDirectory: configurationDirectory)
    }

    static func sessionID(writablePaths: [String], configurationDirectory: String) -> String? {
        let root = URL(fileURLWithPath: configurationDirectory, isDirectory: true)
            .appendingPathComponent("sessions", isDirectory: true).resolvingSymlinksInPath().path + "/"
        let ids = Set(writablePaths.compactMap { path -> String? in
            let file = URL(fileURLWithPath: path)
            guard file.lastPathComponent.hasPrefix("rollout-"),
                  file.pathExtension == "jsonl" else { return nil }
            guard file.resolvingSymlinksInPath().path.hasPrefix(root) else { return nil }
            let name = file.deletingPathExtension().lastPathComponent
            guard name.count > 36, name.dropLast(36).hasSuffix("-"),
                  let id = UUID(uuidString: String(name.suffix(36))) else { return nil }
            return id.uuidString.lowercased()
        })
        return ids.count == 1 ? ids.first : nil
    }
}
