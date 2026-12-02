import Foundation
import Testing
@testable import Ghostty

struct GusttyExtensionInstallationTests {
    @Test func cleanupDoesNotCreateStorageAndSkipsAnActiveInstaller() throws {
        let fixture = try Fixture()
        #expect(try fixture.store.cleanupStaging().recoveryCopies.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: fixture.store.root.path))
        let prepared = try fixture.store.prepare(fixture.source)
        let anotherApp = GusttyExtensionInstallation(root: fixture.store.root)
        #expect(try anotherApp.cleanupStaging().recoveryCopies.isEmpty)
        #expect(FileManager.default.fileExists(atPath: prepared.bundle.path))
        #expect(throws: (any Error).self) { try anotherApp.prepare(fixture.source) }
        prepared.discard()
        #expect(!FileManager.default.fileExists(atPath: prepared.staging.path))
        let next = try anotherApp.prepare(fixture.source)
        next.discard()
    }

    @Test func cleanupRemovesAbandonedStagingButKeepsInstalledCodeAndRecoveryCopies() throws {
        let fixture = try Fixture()
        let installed = try fixture.store.prepare(fixture.source)
        try fixture.store.install(installed)
        installed.discard()
        let receipts = try Data(contentsOf: fixture.store.root.appendingPathComponent("ExtensionApprovals.json"))
        // Dropping the owner releases its lease, as process exit would do.
        func abandon(recovery: Bool) throws -> URL {
            let prepared = try fixture.store.prepare(fixture.source)
            if recovery {
                try FileManager.default.copyItem(at: fixture.source, to: prepared.staging.appendingPathComponent("previous.gustty"))
            }
            return prepared.staging
        }
        let abandoned = try abandon(recovery: false)
        let recovery = try abandon(recovery: true).appendingPathComponent("previous.gustty")
        let report = try fixture.store.cleanupStaging()
        #expect(report.failures.isEmpty)
        #expect(report.recoveryCopies.map { $0.resolvingSymlinksInPath() } == [recovery.resolvingSymlinksInPath()])
        #expect(!FileManager.default.fileExists(atPath: abandoned.path))
        #expect(try GusttyExtensionBundle.inspect(recovery).fingerprint == installed.metadata.fingerprint)
        #expect(try fixture.store.approvedBundle(named: "session-tasks").1.fingerprint == installed.metadata.fingerprint)
        #expect(try Data(contentsOf: fixture.store.root.appendingPathComponent("ExtensionApprovals.json")) == receipts)
        #expect(try fixture.store.cleanupStaging().recoveryCopies.map { $0.resolvingSymlinksInPath() } == [recovery.resolvingSymlinksInPath()],
                "Recovery copies survive subsequent launches")
    }

    @Test func cleanupDoesNotFollowLinksOrRemoveUnrelatedFiles() throws {
        let fixture = try Fixture()
        let prepared = try fixture.store.prepare(fixture.source)
        prepared.discard()
        let unrelated = fixture.store.root.appendingPathComponent(".extension-install-not-a-uuid")
        let file = fixture.store.root.appendingPathComponent(".extension-install-\(UUID())")
        let link = fixture.store.root.appendingPathComponent(".extension-install-\(UUID())")
        try FileManager.default.createDirectory(at: unrelated, withIntermediateDirectories: false)
        try Data("keep".utf8).write(to: file)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: fixture.source)
        let report = try fixture.store.cleanupStaging()
        #expect(report.failures.count == 2)
        #expect(report.recoveryCopies.isEmpty)
        #expect(FileManager.default.fileExists(atPath: unrelated.path))
        #expect(try String(contentsOf: file, encoding: .utf8) == "keep")
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: link.path) == fixture.source.path)
        #expect(try String(contentsOf: fixture.executable, encoding: .utf8) == "fixture executable")
    }

    @Test func failedRollbackReportsAndPreservesThePreviousCopy() throws {
        let fixture = try Fixture()
        let first = try fixture.store.prepare(fixture.source)
        try fixture.store.install(first)
        first.discard()
        try Data("updated resource".utf8).write(to: fixture.source.appendingPathComponent("Contents/Resources/value"))
        let update = try fixture.store.prepare(fixture.source)
        let recovery = update.staging.appendingPathComponent("previous.gustty", isDirectory: true)
        do {
            try fixture.store.install(update, manager: FailingUpdateAndRollbackFileManager())
            Issue.record("The failed update unexpectedly succeeded")
        } catch {
            #expect(error.localizedDescription.contains("could not be restored"))
            #expect(error.localizedDescription.contains(recovery.path))
        }
        update.discard()
        #expect(try GusttyExtensionBundle.inspect(recovery).fingerprint == first.metadata.fingerprint)
        #expect(try fixture.store.cleanupStaging().recoveryCopies.map { $0.resolvingSymlinksInPath() } == [recovery.resolvingSymlinksInPath()])
    }

    @MainActor @Test func inspectionChecksApprovalWithoutExecutingTheBundle() throws {
        let fixture = try Fixture()
        let loader = GusttyNativeExtensionLoader(installation: fixture.store)
        #expect(throws: (any Error).self) { try loader.inspect("session-tasks") }
        let prepared = try fixture.store.prepare(fixture.source)
        defer { prepared.discard() }
        try fixture.store.install(prepared)
        // The fixture executable is plain text, so success proves inspection
        // did not try to load native code. No version fields are required.
        let report = try loader.inspect("session-tasks")
        #expect(report.installed == prepared.metadata && report.installed.apiVersion == 3)
        #expect(report.installed.version == nil && report.installed.build == nil)
        #expect(report.loaded == nil && report.actions == nil && report.loadError == nil && !report.restartRequired)
        let encoded = try JSONEncoder().encode(report)
        #expect(try JSONDecoder().decode(GusttyExtensionInspection.self, from: encoded).actions == nil)
        try Data("approved update".utf8).write(to: fixture.source.appendingPathComponent("Contents/Resources/value"))
        let updated = try fixture.store.prepare(fixture.source)
        defer { updated.discard() }
        try fixture.store.install(updated)
        let fresh = try loader.inspect("session-tasks")
        #expect(fresh.installed.fingerprint != report.installed.fingerprint && !fresh.restartRequired)
        #expect(fresh.loaded == nil && fresh.actions == nil, "Updating code never loaded by this process needs no restart")
        let installed = fixture.store.bundles.appendingPathComponent("session-tasks.gustty/Contents/Resources/value")
        try Data("unapproved edit".utf8).write(to: installed)
        #expect(throws: (any Error).self) { try loader.inspect("session-tasks") }
        #expect(throws: (any Error).self) { try loader.inspect("session-tasks", load: true) }
    }

    @Test func extensionVersionMetadataIsOptionalBoundedAndPreserved() throws {
        let fixture = try Fixture()
        let manifest = fixture.source.appendingPathComponent("Contents/Info.plist")
        var info = try #require(PropertyListSerialization.propertyList(from: Data(contentsOf: manifest), format: nil) as? [String: Any])
        info["CFBundleShortVersionString"] = "2.1-beta"
        info["CFBundleVersion"] = "42"
        try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0).write(to: manifest)
        let metadata = try GusttyExtensionBundle.inspect(fixture.source)
        #expect(metadata.version == "2.1-beta" && metadata.build == "42")
        for key in ["CFBundleShortVersionString", "CFBundleVersion"] {
            let original = info[key]
            let invalidValues: [Any] = ["", "\n", String(repeating: "x", count: 101), 42]
            for invalid in invalidValues {
                info[key] = invalid
                try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0).write(to: manifest)
                #expect(throws: GusttyNativeExtensionError.self) { try GusttyExtensionBundle.inspect(fixture.source) }
            }
            info[key] = original
        }
    }

    @Test func stagingDoesNotApproveAndSourceEditsDoNotChangeTheSnapshot() throws {
        let fixture = try Fixture()
        let prepared = try fixture.store.prepare(fixture.source)
        defer { prepared.discard() }
        #expect(try fixture.store.installedNames().isEmpty)
        #expect(throws: (any Error).self) { try fixture.store.approvedBundle(named: "session-tasks") }
        try Data("changed source".utf8).write(to: fixture.executable)
        try fixture.store.install(prepared)
        let (installed, metadata) = try fixture.store.approvedBundle(named: "session-tasks")
        #expect(metadata.fingerprint == prepared.metadata.fingerprint)
        #expect(installed.deletingLastPathComponent() == fixture.store.bundles)
        #expect(try String(contentsOf: installed.appendingPathComponent("Contents/MacOS/fixture"), encoding: .utf8) == "fixture executable")
        #expect(try fixture.store.installedNames() == ["session-tasks"])
    }

    @Test func copiedButUnapprovedBundleCannotLoad() throws {
        let fixture = try Fixture()
        let prepared = try fixture.store.prepare(fixture.source)
        prepared.discard()
        try FileManager.default.copyItem(at: fixture.source, to: fixture.store.bundles.appendingPathComponent("session-tasks.gustty"))
        #expect(try fixture.store.installedNames().isEmpty)
        #expect(throws: (any Error).self) { try fixture.store.approvedBundle(named: "session-tasks") }
    }

    @Test func changedExecutableManifestOrResourceInvalidatesApproval() throws {
        for relative in ["Contents/MacOS/fixture", "Contents/Info.plist", "Contents/Resources/value"] {
            let fixture = try Fixture()
            let prepared = try fixture.store.prepare(fixture.source)
            defer { prepared.discard() }
            try fixture.store.install(prepared)
            let (installed, _) = try fixture.store.approvedBundle(named: "session-tasks")
            try Data("changed".utf8).write(to: installed.appendingPathComponent(relative), options: .atomic)
            #expect(throws: (any Error).self) { try fixture.store.approvedBundle(named: "session-tasks") }
        }
    }

    @Test func anApprovedUpdateReplacesTheSnapshotAndPreservesItsName() throws {
        let fixture = try Fixture()
        let first = try fixture.store.prepare(fixture.source)
        defer { first.discard() }
        try fixture.store.install(first)
        try Data("updated resource".utf8).write(to: fixture.source.appendingPathComponent("Contents/Resources/value"))
        let second = try fixture.store.prepare(fixture.source)
        defer { second.discard() }
        #expect(second.replacing)
        #expect(try fixture.store.approvedBundle(named: "session-tasks").1.fingerprint == first.metadata.fingerprint)
        try fixture.store.install(second)
        #expect(try fixture.store.approvedBundle(named: "session-tasks").1.fingerprint == second.metadata.fingerprint)
        #expect(first.metadata.fingerprint != second.metadata.fingerprint)
        let attributes = try FileManager.default.attributesOfItem(atPath: fixture.store.root.appendingPathComponent("ExtensionApprovals.json").path)
        #expect((attributes[.posixPermissions] as? NSNumber)?.intValue == 0o600)
    }

    @Test func receiptPermissionFailureLeavesTheApprovedInstallationUntouched() throws {
        let fixture = try Fixture()
        let first = try fixture.store.prepare(fixture.source)
        defer { first.discard() }
        try fixture.store.install(first)
        let receipts = fixture.store.root.appendingPathComponent("ExtensionApprovals.json")
        let originalReceipts = try Data(contentsOf: receipts)
        try Data("updated resource".utf8).write(to: fixture.source.appendingPathComponent("Contents/Resources/value"))
        let update = try fixture.store.prepare(fixture.source)
        defer { update.discard() }
        let manager = FailingPermissionsFileManager()
        #expect(throws: (any Error).self) { try fixture.store.install(update, manager: manager) }
        #expect(manager.failedPath == update.staging.appendingPathComponent("ExtensionApprovals.json").path)
        #expect(try Data(contentsOf: receipts) == originalReceipts)
        #expect(try fixture.store.approvedBundle(named: "session-tasks").1.fingerprint == first.metadata.fingerprint)
        #expect(FileManager.default.fileExists(atPath: update.bundle.path))
        #expect(!FileManager.default.fileExists(atPath: update.staging.appendingPathComponent("previous.gustty").path))
    }

    @Test(arguments: [false, true])
    func failedReceiptPublicationRollsBackTheBundleAndKeepsPreviousApproval(replacing: Bool) throws {
        let fixture = try Fixture()
        let receipts = fixture.store.root.appendingPathComponent("ExtensionApprovals.json")
        var originalFingerprint: String?
        if replacing {
            let first = try fixture.store.prepare(fixture.source)
            defer { first.discard() }
            try fixture.store.install(first)
            originalFingerprint = first.metadata.fingerprint
        }
        let originalReceipts = try replacing ? Data(contentsOf: receipts) : nil
        try Data("updated resource".utf8).write(to: fixture.source.appendingPathComponent("Contents/Resources/value"))
        let update = try fixture.store.prepare(fixture.source)
        defer { update.discard() }
        // Staging and Extensions remain writable, so the bundle swap succeeds.
        // Only publishing the final approval in root is denied by the filesystem.
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: fixture.store.root.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: fixture.store.root.path) }
        #expect(throws: (any Error).self) { try fixture.store.install(update) }
        #expect(!FileManager.default.fileExists(atPath: update.bundle.path), "Exercise failure after moving the new bundle")
        if replacing {
            #expect(try Data(contentsOf: receipts) == originalReceipts)
            #expect(try fixture.store.approvedBundle(named: "session-tasks").1.fingerprint == originalFingerprint)
        } else {
            #expect(!FileManager.default.fileExists(atPath: receipts.path))
            #expect(!FileManager.default.fileExists(atPath: fixture.store.bundles.appendingPathComponent("session-tasks.gustty").path))
            #expect(try fixture.store.installedNames().isEmpty)
        }
        #expect(!FileManager.default.fileExists(atPath: update.staging.appendingPathComponent("previous.gustty").path))
    }

    @Test func changedStagingCannotBeApprovedAndLeavesPreviousInstallationUsable() throws {
        let fixture = try Fixture()
        let first = try fixture.store.prepare(fixture.source)
        defer { first.discard() }
        try fixture.store.install(first)
        let second = try fixture.store.prepare(fixture.source)
        defer { second.discard() }
        try Data("unreviewed".utf8).write(to: second.bundle.appendingPathComponent("Contents/Resources/value"))
        #expect(throws: (any Error).self) { try fixture.store.install(second) }
        #expect(try fixture.store.approvedBundle(named: "session-tasks").1.fingerprint == first.metadata.fingerprint)
    }

    @Test func bundleLinksAndStorageLinksAreRejected() throws {
        let fixture = try Fixture()
        let link = fixture.source.appendingPathComponent("Contents/Resources/link")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: fixture.executable)
        #expect(throws: (any Error).self) { try fixture.store.prepare(fixture.source) }
        try FileManager.default.removeItem(at: link)
        let sourceLink = fixture.root.appendingPathComponent("linked.gustty")
        try FileManager.default.createSymbolicLink(at: sourceLink, withDestinationURL: fixture.source)
        #expect(throws: (any Error).self) { try fixture.store.prepare(sourceLink) }
        try FileManager.default.createSymbolicLink(at: fixture.store.root, withDestinationURL: fixture.source)
        #expect(throws: (any Error).self) { try fixture.store.prepare(fixture.source) }
    }

    @Test func namespaceRejectsCommandsTraversalAndDuplicateIdentifiers() throws {
        for name in ["../outside", "Upper", "two words", "-flag", "", "work\n", String(repeating: "a", count: 65)] {
            #expect(!GusttyExtensionName.isValid(name))
        }
        for name in ["tasks", "agenda"] { #expect(!GusttyExtensionName.isReserved(name)) }
        for name in ["inspect", "invoke", "list"] { #expect(GusttyExtensionName.isReserved(name)) }
        let fixture = try Fixture()
        let first = try fixture.store.prepare(fixture.source)
        defer { first.discard() }
        try fixture.store.install(first)
        let duplicate = fixture.root.appendingPathComponent("different-name.gustty")
        try FileManager.default.copyItem(at: fixture.source, to: duplicate)
        #expect(throws: (any Error).self) { try fixture.store.prepare(duplicate) }
    }

    @Test func incompatibleAPIVersionsAreRejectedDuringInspection() throws {
        for version in [1, 2, 4] {
            let fixture = try Fixture()
            let manifest = fixture.source.appendingPathComponent("Contents/Info.plist")
            var info = try #require(PropertyListSerialization.propertyList(from: Data(contentsOf: manifest), format: nil) as? [String: Any])
            info["GusttyUtilityAPIVersion"] = version
            try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0).write(to: manifest)
            do {
                let prepared = try fixture.store.prepare(fixture.source)
                prepared.discard()
                Issue.record("An incompatible SDK was accepted")
            } catch let error as GusttyNativeExtensionError {
                #expect(error.code == "extension_invalid" && error.message.contains("GusttyUtilityAPIVersion = 3"))
            }
            #expect(try fixture.store.installedNames().isEmpty)
        }
    }

    @Test func malformedApprovalFileFailsClosed() throws {
        let fixture = try Fixture()
        let prepared = try fixture.store.prepare(fixture.source)
        defer { prepared.discard() }
        try fixture.store.install(prepared)
        try Data("broken".utf8).write(to: fixture.store.root.appendingPathComponent("ExtensionApprovals.json"))
        #expect(throws: (any Error).self) { try fixture.store.approvedBundle(named: "session-tasks") }
    }

    private final class FailingPermissionsFileManager: FileManager, @unchecked Sendable {
        var failedPath: String?
        override func setAttributes(_ attributes: [FileAttributeKey: Any], ofItemAtPath path: String) throws {
            failedPath = path
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(EPERM))
        }
    }

    private final class FailingUpdateAndRollbackFileManager: FileManager, @unchecked Sendable {
        override func moveItem(at source: URL, to destination: URL) throws {
            if source.deletingLastPathComponent().lastPathComponent.hasPrefix(".extension-install-") {
                throw NSError(domain: NSPOSIXErrorDomain, code: Int(EIO))
            }
            try super.moveItem(at: source, to: destination)
        }
    }

    private final class Fixture {
        let root: URL
        let store: GusttyExtensionInstallation
        var source: URL { root.appendingPathComponent("session-tasks.gustty") }
        var executable: URL { source.appendingPathComponent("Contents/MacOS/fixture") }
        init() throws {
            root = FileManager.default.temporaryDirectory.appendingPathComponent("gustty-install-tests-\(UUID())")
            store = .init(root: root.appendingPathComponent("managed"))
            try FileManager.default.createDirectory(at: source.appendingPathComponent("Contents/MacOS"), withIntermediateDirectories: true)
            try FileManager.default.createDirectory(at: source.appendingPathComponent("Contents/Resources"), withIntermediateDirectories: false)
            let info: [String: Any] = ["CFBundleIdentifier": "example.gustty.test", "CFBundleExecutable": "fixture", "GusttyUtilityAPIVersion": 3]
            try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
                .write(to: source.appendingPathComponent("Contents/Info.plist"))
            try Data("fixture executable".utf8).write(to: executable)
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: executable.path)
            try Data("resource".utf8).write(to: source.appendingPathComponent("Contents/Resources/value"))
        }
        deinit { try? FileManager.default.removeItem(at: root) }
    }
}
