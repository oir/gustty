import AppKit

final class GusttyNativeExtensionPane: GusttyUtilityPane {
    static let closeWarning = "Closing will discard unsaved extension changes and terminate any running terminal processes."
    let module: GusttyNativeExtension
    private let context: Context
    private var content: NSView?
    private(set) var isClosed = false
    var restorationStateDidChange: (() -> Void)?
    var backToTerminal: (() -> Void)?
    var notify: ((String, String) -> Bool)?
    var dismissNotification: (() -> Void)?
    override var title: String { module.title }
    override var symbol: String { module.symbol }

    init(module: GusttyNativeExtension, id: UUID, initialWorkingDirectory: String? = nil,
         theme: GusttyTheme = GusttyTheme(), restorationState: Data? = nil) {
        self.module = module
        context = Context(paneID: id, initialWorkingDirectory: initialWorkingDirectory, theme: theme)
        super.init(kind: .nativeExtension, id: id)
        context.pane = self
        setAccessibilityLabel(title)
        let view: NSView
        if let restorationState, module.supportsRestoration,
           let restored = module.instance.makeView?(context: context, restorationState: restorationState) {
            view = restored
        } else {
            view = module.instance.makeView(context: context)
        }
        content = view
        installNativeView(view)
    }

    func updateTheme(_ theme: GusttyTheme) {
        guard !isClosed else { return }
        context.theme = theme
        if let content { module.instance.themeDidChange?(theme, in: content) }
    }

    func actionHandler(name: String, id: String) -> (() -> Void)? {
        guard !isClosed, isFocused, module.name == name, module.actions.contains(where: { $0.id == id }) else { return nil }
        return { [weak self] in
            guard let self, !self.isClosed, let content = self.content else { return }
            self.module.performAction(id, in: content)
        }
    }

    func invoke(_ json: String) throws -> String {
        guard !isClosed, let content else {
            throw GusttyNativeExtensionError(code: "extension_not_found", message: "The extension view has closed")
        }
        return try module.invoke(json, in: content)
    }

    var hasUnsavedChanges: Bool {
        guard !isClosed, let content else { return false }
        return module.instance.hasUnsavedChanges?(in: content) ?? false
    }

    func notifyWillClose() {
        guard !isClosed else { return }
        isClosed = true
        context.pane = nil
        dismissNotification?()
        notify = nil
        dismissNotification = nil
        backToTerminal = nil
        restorationStateDidChange = nil
        if let content { module.instance.viewWillClose?(content) }
    }

    var restorationState: GusttyExtensionRestoration? {
        content.flatMap { module.restorationState(for: $0) }
    }

    private final class Context: NSObject, GusttyUtilityContextV3 {
        weak var pane: GusttyNativeExtensionPane?
        let paneID: UUID
        let initialWorkingDirectory: String?
        var theme: any GusttyThemeV3
        init(paneID: UUID, initialWorkingDirectory: String?, theme: GusttyTheme) {
            self.paneID = paneID
            self.initialWorkingDirectory = initialWorkingDirectory
            self.theme = theme
        }
        func focusContent() { pane?.focusContent() }
        func contentFocusChanged(_ focused: Bool) { pane?.contentFocusChanged(focused) }
        func restorationStateDidChange() { pane?.restorationStateDidChange?() }
        func backToTerminal() { pane?.backToTerminal?() }
        var isFocused: Bool { pane?.isFocused ?? false }
        func notify(title: String, message: String) -> Bool { pane?.notify?(title, message) ?? false }
        func dismissNotification() { pane?.dismissNotification?() }
    }
}
