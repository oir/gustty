import AppKit

/// Links only the published header and production loader, never the app module.
@main
struct NativeExtensionProbe {
    struct Failure: Error { let message: String }

    static func require(_ condition: @autoclosure () throws -> Bool, _ message: String) throws {
        if try !condition() { throw Failure(message: message) }
    }

    static func cast<T>(_ value: Any?, to type: T.Type) throws -> T {
        guard let result = value as? T else { throw Failure(message: "Unexpected fixture value; expected \(type)") }
        return result
    }

    @MainActor
    static func main() throws {
        let url = URL(fileURLWithPath: CommandLine.arguments[1])
        let installation = GusttyExtensionInstallation(root: url.deletingLastPathComponent().appendingPathComponent("installed"))
        let loader = GusttyNativeExtensionLoader(installation: installation)
        let name = url.deletingPathExtension().lastPathComponent
        do {
            _ = try loader.load(name)
            throw Failure(message: "Unapproved extension loaded")
        } catch is GusttyNativeExtensionError {} catch is CocoaError {}
        let prepared = try installation.prepare(url)
        defer { prepared.discard() }
        let stagedNames = try installation.installedNames()
        try require(stagedNames.isEmpty, "Staging must not authorize loading")
        try installation.install(prepared)
        let unloaded = try loader.inspect(name)
        try require(unloaded.loaded == nil && unloaded.actions == nil && !unloaded.restartRequired, "Inspection leaves unopened code unloaded")
        try require(unloaded.installed.version == "1.0.0" && unloaded.installed.build == "1", "Installed bundle versions")
        do {
            _ = try loader.load(name, expectedIdentifier: "example.some-other-extension")
            throw Failure(message: "Restoration loaded a different extension at the saved name")
        } catch let error as GusttyNativeExtensionError {
            try require(error.message.contains("saved pane"), "Restoration identity must be checked before loading")
        }
        // Opening the installation must not depend on the original build.
        try FileManager.default.removeItem(at: url)
        let discovered = try loader.inspect(name, load: true)
        try require(discovered.loaded == discovered.installed && !discovered.restartRequired && discovered.loadError == nil, "Explicit discovery loads approved code")
        try require(discovered.actions?.map(\.keybindingAction) == ["extension:session-tasks:add_task", "extension:session-tasks:add_task_and_return"], "Discoverable action selectors")
        let module = try loader.load(name)
        try require(module.identifier == "example.gustty.session-tasks", "Extension identity")
        try require(module.title == "Extension Tasks", "Extension title")
        let again = try loader.load(name)
        try require(again === module, "One shared module per bundle")
        try verifyRestoration(module)
        let commandView = module.instance.makeView(context: Context())
        func invoke(_ json: String) throws -> [String: Any] {
            let output = try module.invoke(json, in: commandView)
            return try cast(JSONSerialization.jsonObject(with: Data(output.utf8)), to: [String: Any].self)
        }
        let initial = try invoke(#"{"action":"list"}"#)
        try require((initial["tasks"] as? [Any])?.isEmpty == true, "Independent empty model")
        let added = try invoke(#"{"action":"add","title":"From an external native bundle"}"#)
        let task = try cast(added["task"], to: [String: Any].self)
        let id = try cast(task["id"], to: String.self)
        let completed = try invoke("{\"action\":\"set-complete\",\"id\":\"\(id)\",\"complete\":true}")
        try require((completed["task"] as? [String: Any])?["isComplete"] as? Bool == true, "Command mutation")
        let listed = try cast(JSONSerialization.jsonObject(with: Data(loader.load(name).invoke(#"{"action":"list"}"#, in: commandView).utf8)), to: [String: Any].self)
        try require((listed["tasks"] as? [[String: Any]])?.first?["id"] as? String == id, "State shared by repeated loads")
        let invalid = try invoke(#"{"action":"add","title":"\n"}"#)
        try require(invalid["ok"] as? Bool == false, "Extension validates its own commands")
        do {
            _ = try module.invoke("[]", in: commandView)
            throw Failure(message: "Host accepted a non-object command")
        } catch is GusttyNativeExtensionError {}

        try verifyActions(module)
        try verifyViewCommandsAndLifecycle(module)
        try verifyTerminalContext(module)

        // An approved update replaces disk contents, while the old image and
        // catalog remain resident. Even an unchanged version needs a restart
        // when the fingerprint changes; inspection must not replace that code.
        let update = url.deletingLastPathComponent().appendingPathComponent(name + ".gustty")
        try FileManager.default.copyItem(at: module.bundle.bundleURL, to: update)
        let resource = update.appendingPathComponent("Contents/inspection-fixture")
        try Data("Updated resource, same advertised version".utf8).write(to: resource)
        let replacement = try installation.prepare(update)
        defer { replacement.discard() }
        try installation.install(replacement)
        let pending = try loader.inspect(name, load: true)
        try require(pending.restartRequired && pending.loaded == discovered.loaded, "Update keeps the captured loaded version")
        try require(pending.installed.version == pending.loaded?.version && pending.installed.fingerprint != pending.loaded?.fingerprint,
                    "Fingerprints detect updates even with unchanged version labels")
        try require(pending.actions == discovered.actions && pending.loadError == nil, "Pending update reports the resident catalog without loading new code")
        do {
            _ = try loader.load(name)
            throw Failure(message: "Updated native code loaded without restarting")
        } catch let error as GusttyNativeExtensionError {
            try require(error.message.contains("Restart"), "Loading an update requires restarting")
        }
        try require(module.invoke(#"{"action":"list"}"#, in: commandView).contains("tasks"), "Existing module still handles commands after installing an update")

        let invalidBundle = url.deletingLastPathComponent().appendingPathComponent("unsupported.gustty")
        try FileManager.default.copyItem(at: module.bundle.bundleURL, to: invalidBundle)
        let manifest = invalidBundle.appendingPathComponent("Contents/Info.plist")
        var info = try cast(PropertyListSerialization.propertyList(from: Data(contentsOf: manifest), format: nil), to: [String: Any].self)
        for version in [1, 2, 4] {
            info["GusttyUtilityAPIVersion"] = version
            try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0).write(to: manifest)
            do {
                _ = try installation.prepare(invalidBundle)
                throw Failure(message: "Host accepted an unsupported API")
            } catch is GusttyNativeExtensionError {}
        }

        // Replace the scratch binary's inode; never mutate pages mapped as code.
        var changed = try Data(contentsOf: module.bundle.executableURL!)
        changed.append(0)
        try changed.write(to: module.bundle.executableURL!, options: .atomic)
        do {
            _ = try loader.load(name)
            throw Failure(message: "Host reloaded changed native code")
        } catch let error as GusttyNativeExtensionError {
            try require(error.message.contains("changed since approval"), "Changed installed bundles must be denied")
        }
        do {
            _ = try loader.inspect(name)
            throw Failure(message: "Inspection accepted tampered installed code")
        } catch let error as GusttyNativeExtensionError {
            try require(error.message.contains("changed since approval"), "Inspection rechecks approval even with a cached module")
        }
        print("Native extension probe: approval, identity, SDK version, per-view restoration, actions, commands and lifecycle, shared state and tampering detection passed")
    }

    @MainActor
    private class Context: NSObject, GusttyUtilityContextV3 {
        let paneID = UUID()
        let initialWorkingDirectory: String?
        var theme: any GusttyThemeV3 = Theme()
        init(directory: String? = nil) { initialWorkingDirectory = directory }
        func focusContent() {}
        func contentFocusChanged(_ focused: Bool) {}
        // Deliberately omits optional restoration and return callbacks.
    }

    private final class Theme: NSObject, GusttyThemeV3 {
        let background = NSColor.black
        let foreground = NSColor.white
        let palette = Array(repeating: NSColor.green, count: 256)
    }

    @MainActor
    private final class ReturnContext: Context {
        var returned = 0
        func backToTerminal() { returned += 1 }
    }

    @MainActor
    static func verifyActions(_ module: GusttyNativeExtension) throws {
        try require(module.actions == [.init(id: "add_task", title: "Add Task"),
                                       .init(id: "add_task_and_return", title: "Add Task and Return to Terminal")], "Published action catalog")
        let first = module.instance.makeView!(context: Context(), restorationState: Data(#"{"version":1,"draft":"First action draft"}"#.utf8))
        let second = module.instance.makeView!(context: Context(), restorationState: Data(#"{"version":1,"draft":"Second action draft"}"#.utf8))
        let savedFirst = try snapshot(module, first)
        try require(module.instance.responds(to: #selector(GusttyUtilityExtensionV3.themeDidChange(_:in:))), "Sample opts into theme changes")
        module.instance.themeDidChange?(Theme(), in: first)
        try require(snapshot(module, first) == savedFirst, "Theme callback preserves the view's draft")
        try require(!module.performAction("unknown", in: second), "Undeclared actions cannot be invoked")
        try require(module.performAction("add_task", in: second), "Action dispatched")
        try require(snapshot(module, first) == savedFirst, "Other pane's draft is untouched")
        let state = try cast(JSONSerialization.jsonObject(with: module.restorationState(for: second)!.state), to: [String: Any].self)
        try require(state["draft"] as? String == "", "Action clears only its view's draft")
        let result = try cast(JSONSerialization.jsonObject(with: Data(module.invoke(#"{"action":"list"}"#, in: first).utf8)), to: [String: Any].self)
        try require((result["tasks"] as? [[String: Any]])?.last?["title"] as? String == "Second action draft", "UI action updates shared command model")
        try require(module.performAction("add_task", in: second), "Empty draft is handled without falling through")
        let unchanged = try cast(JSONSerialization.jsonObject(with: Data(module.invoke(#"{"action":"list"}"#, in: first).utf8)), to: [String: Any].self)
        try require((unchanged["tasks"] as? [Any])?.count == (result["tasks"] as? [Any])?.count, "Invalid input adds no task")
        let firstContext = ReturnContext(), secondContext = ReturnContext()
        let returningFirst = module.instance.makeView!(context: firstContext, restorationState: Data(#"{"version":1,"draft":"Keep"}"#.utf8))
        let returningSecond = module.instance.makeView!(context: secondContext, restorationState: Data(#"{"version":1,"draft":"Save and return"}"#.utf8))
        try require(module.performAction("add_task_and_return", in: returningSecond), "Return action dispatched")
        try require(firstContext.returned == 0 && secondContext.returned == 1, "Only the action's view returns")
        try require(module.performAction("add_task_and_return", in: returningSecond), "Invalid draft still handles shortcut")
        try require(secondContext.returned == 1, "Invalid draft stays open")
        try require(module.restorationState(for: returningFirst) != nil, "Other view survives")
        try require(module.performAction("add_task_and_return", in: first), "Optional return callback may be absent")
    }

    @MainActor
    static func snapshot(_ module: GusttyNativeExtension, _ view: NSView) throws -> Data {
        guard let state = module.restorationState(for: view)?.state else { throw Failure(message: "Missing snapshot") }
        // JSON object key order is unspecified, so compare content rather than
        // depending on JSONEncoder's dictionary ordering across allocations.
        let object = try JSONSerialization.jsonObject(with: state)
        return try JSONSerialization.data(withJSONObject: object, options: .sortedKeys)
    }

    @MainActor
    static func verifyViewCommandsAndLifecycle(_ module: GusttyNativeExtension) throws {
        let first = module.instance.makeView(context: Context())
        let second = module.instance.makeView!(context: Context(), restorationState: Data(#"{"version":1,"draft":"Restored"}"#.utf8))
        let original = try snapshot(module, first)
        _ = try module.invoke(#"{"action":"set-draft","draft":"Targeted draft"}"#, in: second)
        let result = try module.invoke(#"{"action":"get-draft"}"#, in: second)
        let output = try cast(JSONSerialization.jsonObject(with: Data(result.utf8)), to: [String: Any].self)
        try require(output["draft"] as? String == "Targeted draft", "Command changes its exact target view")
        try require(snapshot(module, first) == original, "Command preserves other panes")
        try require(module.instance.hasUnsavedChanges?(in: first) == false, "Fresh draft is clean")
        try require(module.instance.hasUnsavedChanges?(in: second) == true, "Per-view draft is dirty")
        let saved = try snapshot(module, second)
        module.instance.viewWillClose?(second)
        try require(snapshot(module, second) == saved, "Cleanup preserves final restoration snapshot")
    }

    @MainActor
    static func verifyTerminalContext(_ module: GusttyNativeExtension) throws {
        let firstContext = Context(directory: "/tmp/first repo"), secondContext = Context(directory: "/tmp/第二")
        let unknownContext = Context()
        let first = module.instance.makeView(context: firstContext)
        let second = module.instance.makeView!(context: secondContext, restorationState: Data(#"{"version":1,"draft":"Restored"}"#.utf8))
        for (view, context) in [(first, firstContext), (second, secondContext),
                                 (module.instance.makeView(context: unknownContext), unknownContext)] {
            let output = try module.invoke(#"{"action":"get-context"}"#, in: view)
            let result = try cast(JSONSerialization.jsonObject(with: Data(output.utf8)), to: [String: Any].self)
            try require(result["initialWorkingDirectory"] as? String == context.initialWorkingDirectory, "Per-view directory crosses the SDK boundary")
            try require(result["paneID"] as? String == context.paneID.uuidString, "Per-view identity crosses the SDK boundary")
        }
    }

    @MainActor
    static func verifyRestoration(_ module: GusttyNativeExtension) throws {
        _ = NSApplication.shared
        try require(module.supportsRestoration, "The sample opts into restoration")
        let context = Context()
        let first = module.instance.makeView!(context: context, restorationState: Data(#"{"version":1,"draft":"First draft"}"#.utf8))
        let second = module.instance.makeView!(context: context, restorationState: Data(#"{"version":1,"draft":"Second draft"}"#.utf8))
        let saved = module.restorationState(for: first)!
        try require(saved.state != module.restorationState(for: second)?.state, "Independent per-view drafts")
        let decoded = try JSONDecoder().decode(GusttyExtensionRestoration.self, from: JSONEncoder().encode(saved))
        // A new principal instance models the next process, with no shared data.
        let fresh = type(of: module.instance).createExtension()
        let restored = fresh.makeView!(context: context, restorationState: decoded.state)
        let result = try cast(JSONSerialization.jsonObject(with: fresh.restorationState!(for: restored)!), to: [String: Any].self)
        try require(result["draft"] as? String == "First draft", "Draft survives a new module instance")
        for invalid in [#"{"version":99,"draft":"Ignore me"}"#, #"{"version":1,"draft":123}"#, "broken"] {
            let view = fresh.makeView!(context: context, restorationState: Data(invalid.utf8))
            let state = try cast(JSONSerialization.jsonObject(with: fresh.restorationState!(for: view)!), to: [String: Any].self)
            try require(state["draft"] as? String == "", "Unrecognized payloads start with a fresh view")
        }
    }
}
