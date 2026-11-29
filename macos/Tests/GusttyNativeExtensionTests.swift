import AppKit
import Testing
@testable import Ghostty

struct GusttyNativeExtensionTests {
    @Test func commandsRequireBoundedJSONObjects() {
        #expect(GusttyNativeExtension.isJSONObject(Data(#"{"action":"list"}"#.utf8)))
        for text in ["[]", "null", "true", "42", "broken", "\"text\""] {
            #expect(!GusttyNativeExtension.isJSONObject(Data(text.utf8)))
        }
        let oversized = Data((#"{"value":""# + String(repeating: "a", count: 256 * 1024) + #""}"#).utf8)
        #expect(!GusttyNativeExtension.isJSONObject(oversized))
        #expect(!GusttyNativeExtension.isJSONObject(oversized, limit: 2048))
        #expect(!GusttyNativeExtension.isJSONObject(Data([0xFF, 0xFE, 0x7B, 0x00, 0x7D, 0x00])))
    }

    @Test func invalidExtensionArgumentsAreRejectedAtTheWireBoundary() {
        let terminal = UUID(), token = UUID()
        for command in ["utility.inspect", "utility.inspect-load"] {
            for name in ["../bundle", "/tmp/bundle.gustty", "tasks", "inspect", "", "Invalid Name"] {
                #expect(throws: GusttyControlResponse.Failure.self) {
                    try GusttyControlCommand.parse(.init(command: command, name: name))
                }
            }
        }
        for path in ["/valid/path/tasks.gustty", "relative/Tasks.gustty", "", "/tmp/bad\0bundle", "/" + String(repeating: "a", count: 4096)] {
            #expect(throws: GusttyControlResponse.Failure.self) {
                try GusttyControlCommand.parse(.init(command: "utility.open-extension", terminalID: terminal, processID: 42,
                                                       utilityToken: token, utilityBundlePath: path))
            }
        }
        for json in ["[]", "null", "broken"] {
            #expect(throws: GusttyControlResponse.Failure.self) {
                try GusttyControlCommand.parse(.init(command: "utility.invoke", paneID: terminal, utilityCommand: json))
            }
        }
    }

    @MainActor @Test func missingBundleReturnsLoadError() {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".gustty")
        #expect(throws: (any Error).self) { try GusttyNativeExtensionLoader(installation: .init(root: url)).load("missing") }
    }

    @Test func restorationRecordsValidateIdentityVersionAndPayload() throws {
        let state = Data(#"{"version":1,"draft":"unfinished"}"#.utf8)
        let saved = GusttyExtensionRestoration(name: "fixture", identifier: "example.fixture", state: state)
        let decoded = try JSONDecoder().decode(GusttyExtensionRestoration.self, from: JSONEncoder().encode(saved))
        #expect(decoded.isValid && decoded.state == state)
        var future = saved
        future.version = 2
        #expect(!future.isValid)
        for name in ["../fixture", "tasks", "/tmp/fixture.gustty", ""] {
            #expect(!GusttyExtensionRestoration(name: name, identifier: saved.identifier, state: state).isValid)
        }
        for payload in [Data("[]".utf8), Data("broken".utf8), Data([0xff]),
                        Data((#"{"draft":""# + String(repeating: "a", count: 64 * 1024) + #""}"#).utf8)] {
            #expect(!GusttyExtensionRestoration(name: saved.name, identifier: saved.identifier, state: payload).isValid)
        }
    }

    @Test func actionCatalogRejectsInvalidOrAmbiguousDeclarations() throws {
        #expect(try GusttyExtensionAction.catalog([["id": "add_task", "title": "Add Task"]]) == [.init(id: "add_task", title: "Add Task")])
        for catalog in [
            [["id": "duplicate", "title": "One"], ["id": "duplicate", "title": "Two"]],
            [["id": "../bad", "title": "Bad"]], [["id": "1bad", "title": "Bad"]],
            [["id": "valid"]], [["title": "Missing ID"]], [["id": "valid", "title": " "]],
            [["id": "valid", "title": "Bad\nTitle"]], [["id": "valid", "title": String(repeating: "a", count: 101)]],
            (0..<129).map { ["id": "action_\($0)", "title": "Action"] }
        ] {
            #expect(throws: GusttyNativeExtensionError.self) { try GusttyExtensionAction.catalog(catalog) }
        }
    }

    @MainActor @Test func actionsAreOptionalAndReceiveTheSpecificCreatedView() throws {
        let old = try GusttyNativeExtension(name: "legacy", bundle: .main, instance: MinimalFixtureExtension(), fingerprint: "fixture")
        #expect(old.actions.isEmpty && !old.performAction("add_task", in: NSView()))
        let instance = ActionFixtureExtension()
        let module = try GusttyNativeExtension(name: "fixture", bundle: .main, instance: instance, fingerprint: "fixture")
        let first = GusttyNativeExtensionPane(module: module, id: UUID())
        let second = GusttyNativeExtensionPane(module: module, id: UUID())
        #expect(first.actionHandler(name: "fixture", id: "add_task") == nil, "An unfocused pane cannot claim a shortcut")
        #expect(second.actionHandler(name: "other", id: "add_task") == nil)
        #expect(!module.performAction("undeclared", in: instance.views[0]))
        #expect(instance.calls.isEmpty)
        #expect(module.performAction("add_task", in: instance.views[1]))
        #expect(instance.calls.count == 1 && instance.calls[0] === instance.views[1])
        // Catalogs are fixed for the loaded module, not reevaluated on every key.
        instance.actions = []
        #expect(module.actions.map(\.id) == ["add_task"])
    }

    @MainActor @Test func optionalCallbacksMayBeOmittedAndRestorationSnapshotsEachView() throws {
        let legacy = MinimalFixtureExtension()
        let oldModule = try GusttyNativeExtension(name: "fixture", bundle: .main, instance: legacy, fingerprint: "fixture")
        let oldPane = GusttyNativeExtensionPane(module: oldModule, id: UUID())
        #expect(!oldModule.supportsRestoration && oldPane.restorationState == nil)
        let instance = RestorationFixtureExtension()
        let module = try GusttyNativeExtension(name: "fixture", bundle: .main, instance: instance, fingerprint: "fixture")
        let first = GusttyNativeExtensionPane(module: module, id: UUID(), restorationState: Data(#"{"version":1,"draft":"First"}"#.utf8))
        let second = GusttyNativeExtensionPane(module: module, id: UUID(), restorationState: Data(#"{"version":1,"draft":"Second"}"#.utf8))
        #expect(first.restorationState?.state != second.restorationState?.state)
        let saved = try #require(first.restorationState)
        let restored = GusttyNativeExtensionPane(module: module, id: UUID(), restorationState: saved.state)
        #expect(restored.restorationState?.state == saved.state)
        var invalidations = 0
        restored.restorationStateDidChange = { invalidations += 1 }
        instance.contexts.last?.restorationStateDidChange?()
        #expect(invalidations == 1)
        instance.output = Data("null".utf8)
        #expect(restored.restorationState == nil)
        instance.output = .some(nil)
        #expect(restored.restorationState == nil, "An extension may opt this pane out")
    }
}

@MainActor
class MinimalFixtureExtension: NSObject, GusttyUtilityExtensionV3 {
    static func createExtension() -> any GusttyUtilityExtensionV3 { MinimalFixtureExtension() }
    let apiVersion = 3
    let identifier = "example.fixture"
    let title = "Fixture"
    let symbol = "square"
    func makeView(context: any GusttyUtilityContextV3) -> NSView { NSView() }
    func handleCommand(_ request: Data, in view: NSView) -> Data { Data(#"{"ok":true}"#.utf8) }
}

@MainActor
final class RestorationFixtureExtension: MinimalFixtureExtension {
    private final class View: NSView { var state = Data() }
    var contexts: [any GusttyUtilityContextV3] = []
    var initialTerminalContexts: [(id: UUID, directory: String?)] = []
    var initialThemes: [any GusttyThemeV3] = []
    var views: [NSView] = []
    var themeUpdates: [(NSView, any GusttyThemeV3)] = []
    var commandViews: [NSView] = []
    var closedViews: [NSView] = []
    var dirtyViews: Set<ObjectIdentifier> = []
    var output: Data??
    override func makeView(context: any GusttyUtilityContextV3) -> NSView {
        makeView(context: context, restorationState: Data("{}".utf8))
    }
    func makeView(context: any GusttyUtilityContextV3, restorationState: Data) -> NSView {
        contexts.append(context)
        initialTerminalContexts.append((context.paneID, context.initialWorkingDirectory))
        initialThemes.append(context.theme)
        let view = View()
        view.state = restorationState
        views.append(view)
        return view
    }
    func themeDidChange(_ theme: any GusttyThemeV3, in view: NSView) {
        themeUpdates.append((view, theme))
    }
    func restorationState(for view: NSView) -> Data? {
        if let output { return output }
        return (view as? View)?.state
    }
    override func handleCommand(_ request: Data, in view: NSView) -> Data {
        commandViews.append(view)
        (view as? View)?.state = request
        return request
    }
    func hasUnsavedChanges(in view: NSView) -> Bool { dirtyViews.contains(ObjectIdentifier(view)) }
    func viewWillClose(_ view: NSView) { closedViews.append(view) }
}

@MainActor
final class ActionFixtureExtension: MinimalFixtureExtension {
    var actions = [["id": "add_task", "title": "Add Task"]]
    var views: [NSView] = []
    var calls: [NSView] = []
    override func makeView(context: any GusttyUtilityContextV3) -> NSView {
        let view = NSView()
        views.append(view)
        return view
    }
    func performAction(_ action: String, in view: NSView) { calls.append(view) }
}
