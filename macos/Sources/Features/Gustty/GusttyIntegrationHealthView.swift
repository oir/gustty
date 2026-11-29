import SwiftUI

@MainActor
extension AppDelegate {
    func setupGusttyIntegrationHealth() {
        guard GusttyWindowController.isEnabled, let menu = NSApp.helpMenu else { return }
        let item = NSMenuItem(title: "Check Focused Pane Integrations…", action: #selector(checkGusttyIntegrations(_:)), keyEquivalent: "")
        item.target = self
        item.identifier = .init("gustty-check-integrations")
        menu.addItem(item)
    }

    private var gusttyIntegrationHealthController: TerminalController? {
        guard GusttyWindowController.isEnabled, NSApp.modalWindow == nil,
              let window = NSApp.keyWindow, window.attachedSheet == nil,
              window.tabGroup?.isOverviewVisible != true else { return nil }
        return window.windowController as? TerminalController
    }

    var canCheckGusttyIntegrations: Bool { gusttyIntegrationHealthController != nil }

    @objc func checkGusttyIntegrations(_ sender: Any?) {
        guard let controller = gusttyIntegrationHealthController, let window = controller.window,
              let windowID = GusttyWindowController.shared.windowID(for: controller) else { return }
        let terminalID = controller.gusttyLayout?.focusedID ?? controller.focusedSurface?.id
        let sheet = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 620, height: 580),
                             styleMask: [.titled], backing: .buffered, defer: false)
        sheet.contentView = NSHostingView(rootView: GusttyIntegrationHealthView(
            windowID: windowID, initialTerminalID: terminalID, close: { [weak window, weak sheet] in
                guard let window, let sheet else { return }
                window.endSheet(sheet)
            }))
        window.beginSheet(sheet) { _ in sheet.orderOut(nil) }
    }
}

/// Opening and refreshing diagnostics never sends text to a terminal.
struct GusttyIntegrationHealthView: View {
    let windowID: UUID?
    let initialTerminalID: UUID?
    let close: () -> Void
    @State private var terminals: [GusttyTerminalInfo] = []
    @State private var selected: UUID?
    @State private var report: GusttyIntegrationHealth?
    @State private var refreshID = UUID()
    @State private var busy = false

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Pane Integration Health").font(.title2.bold())
                Text("Checks apply to the selected pane. Your focused pane is selected initially.")
                    .font(.caption).foregroundColor(.secondary)
            }
            if !terminals.isEmpty {
                Picker("Pane", selection: $selected) {
                    ForEach(terminals, id: \.id) { terminal in
                        Text("\(terminal.title) · \(terminal.id.uuidString.prefix(6))").tag(Optional(terminal.id))
                    }
                }
                .disabled(busy)
                .onChange(of: selected) { _ in
                    if !busy, report?.snapshot?.terminalID != selected { refreshID = UUID() }
                }
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    if let report {
                        checkRow(report.connection)
                        if let shell = report.snapshot?.shell {
                            Text("Shell: \(shell.shell.rawValue). Wrapper observations update at shell prompts.")
                                .font(.caption).foregroundColor(.secondary)
                        }
                        ForEach(report.providers) { provider in
                            GroupBox {
                                VStack(alignment: .leading, spacing: 8) {
                                    if let executable = provider.executable {
                                        Text(executable).font(.caption).textSelection(.enabled)
                                    }
                                    if let version = provider.version { Text(version).font(.caption) }
                                    ForEach(provider.checks) { checkRow($0) }
                                    ForEach(provider.hooks, id: \.agentID) { hook in
                                        if let received = hook.receivedAt {
                                            Text("Last accepted hook: \(hook.event ?? "event") · \(Date(timeIntervalSince1970: received), style: .relative) ago")
                                                .font(.caption).foregroundColor(.secondary)
                                        }
                                    }
                                }.frame(maxWidth: .infinity, alignment: .leading)
                            } label: { Text(provider.title).font(.headline) }
                        }
                        Text("Checked \(Date(timeIntervalSince1970: report.checkedAt), style: .time). Waiting for activity does not by itself mean hooks are broken.")
                            .font(.caption).foregroundColor(.secondary)
                    } else if busy {
                        ProgressView("Checking integrations…")
                    }
                }.frame(maxWidth: .infinity, alignment: .leading)
            }
            Text("Checks use --version and accepted hook metadata. They do not start agents, send prompts or change settings.")
                .font(.caption).foregroundColor(.secondary)
            HStack {
                Button("Refresh") { refreshID = UUID() }.disabled(busy)
                    .accessibilityIdentifier("gustty-integration-refresh")
                if busy { ProgressView().controlSize(.small) }
                Spacer()
                Button("Close", action: close).keyboardShortcut(.cancelAction)
            }
        }
        .padding(20)
        .frame(width: 620, height: 580)
        .task(id: refreshID) { await refresh() }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("gustty-integration-health")
    }

    private func checkRow(_ check: GusttyIntegrationCheck) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: check.state == .passed ? "checkmark.circle.fill" : check.state == .attention ? "exclamationmark.circle" : "info.circle")
                .foregroundColor(check.state == .passed ? .green : check.state == .attention ? .orange : .secondary)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(check.message)
                if let guidance = check.guidance { Text(guidance).font(.caption).foregroundColor(.secondary) }
            }
        }.font(.callout)
    }

    @MainActor private func refresh() async {
        busy = true
        let response = await GusttyTerminalRegistry.shared.execute(.list)
        terminals = (response.terminals ?? []).filter { windowID == nil || $0.windowID == windowID }
        if !terminals.contains(where: { $0.id == selected }) {
            selected = terminals.first(where: { $0.id == initialTerminalID })?.id
                ?? terminals.first(where: \.isFocused)?.id ?? terminals.first?.id
        }
        let store = GusttyIntegrationStore.shared
        let snapshot = store.snapshot(for: selected)
        let connection = GusttyIntegrationCheck(id: "connection", state: store.controlAvailable ? .passed : .attention,
            message: store.controlAvailable ? "Gustty's local control is available." : "Gustty's local control is unavailable.",
            guidance: snapshot.terminalAvailable ? nil : "Open a terminal to check its shell context.")
        let result = await Task.detached {
            GusttyIntegrationHealth.collect(searchPath: snapshot.shell?.searchPath, context: snapshot.shell,
                                               snapshot: snapshot, connection: connection,
                                               workingDirectory: snapshot.workingDirectory)
        }.value
        guard !Task.isCancelled else { return }
        report = result
        busy = false
    }
}
