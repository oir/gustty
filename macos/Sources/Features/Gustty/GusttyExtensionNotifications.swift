import Combine
import Foundation
import UserNotifications

/// One outstanding notification per live extension view. Focus is an extension
/// policy decision, not acknowledgment: confirmations may be useful while typing.
@MainActor
final class GusttyExtensionNotifications: ObservableObject {
    static let shared = GusttyExtensionNotifications(terminals: .shared,
        notifications: .system(source: .nativeExtension), isForegroundWindow: GusttyNotifications.isForegroundWindow)

    struct Source {
        let id: UUID
        let terminalID: UUID
        let title: String
        let isCurrent: () -> Bool
        let focus: () async -> Bool
    }

    struct Notice: Identifiable {
        let id = UUID()
        let source: Source
        let title: String
        let message: String
        let isToast: Bool
        let expiresAt: TimeInterval
    }

    @Published private(set) var notices: [Notice] = []
    private(set) var settings = GusttyExtensionNotificationSettings()
    private let terminals: GusttyTerminalRegistry
    private let notifications: GusttyNotifications?
    private let now: () -> TimeInterval
    private let isForegroundWindow: (UUID) -> Bool
    private var lifecycle: AnyCancellable?
    private var reconciliation: Task<Void, Never>?
    private var expiry: Task<Void, Never>?

    init(terminals: GusttyTerminalRegistry, notifications: GusttyNotifications? = nil,
         now: @escaping () -> TimeInterval = { Date().timeIntervalSince1970 },
         isForegroundWindow: @escaping (UUID) -> Bool = { _ in true }) {
        self.terminals = terminals
        self.notifications = notifications
        self.now = now
        self.isForegroundWindow = isForegroundWindow
        lifecycle = terminals.changes.sink { [weak self] in
            guard let self, self.reconciliation == nil else { return }
            // Detaching/reparenting a tab can briefly unregister its terminal.
            self.reconciliation = Task { @MainActor [weak self] in
                guard let self else { return }
                self.reconciliation = nil
                self.refresh()
                self.objectWillChange.send()
            }
        }
    }

    deinit { expiry?.cancel(); reconciliation?.cancel() }

    @discardableResult
    func show(source: Source, title: String, message: String) -> Bool {
        guard settings.policy != .off, source.isCurrent(), terminals.isAlive(source.terminalID),
              let windowID = terminals.info(for: source.terminalID)?.windowID,
              Self.valid(title: title, message: message) else { return false }
        remove(source.id)
        let notice = Notice(source: source, title: title, message: message,
                            isToast: isForegroundWindow(windowID), expiresAt: now() + 8)
        notices.append(notice)
        scheduleExpiry()
        if !notice.isToast || settings.sound != .off {
            notifications?.show(ownerID: source.id, title: source.title, subtitle: title, body: message,
                                sound: settings.sound, soundOnly: notice.isToast) { [weak self] in
                self?.canDeliver(notice.id) == true
            }
        }
        return true
    }

    private static func valid(title: String, message: String) -> Bool {
        // Format characters include emoji joiners and writing-system marks.
        // Reject Unicode Cc controls, preserving ordinary multilingual text.
        return !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && title.count <= 120 &&
            message.count <= 1000 && title.unicodeScalars.allSatisfy { $0.properties.generalCategory != .control } &&
            message.unicodeScalars.allSatisfy {
                $0.properties.generalCategory != .control || $0 == "\n" || $0 == "\r" || $0 == "\t"
            }
    }

    func toasts(in windowID: UUID?) -> [Notice] {
        guard let windowID else { return [] }
        return Array(notices.filter {
            $0.isToast && $0.source.isCurrent() && terminals.info(for: $0.source.terminalID)?.windowID == windowID
        }.suffix(3))
    }

    func configure(_ settings: GusttyExtensionNotificationSettings) {
        guard self.settings != settings else { return }
        self.settings = settings
        refresh()
        if settings.sound == .off { notifications?.muteSounds(for: Set(notices.map { $0.source.id })) }
    }

    func refresh() {
        for notice in notices where settings.policy == .off || !notice.source.isCurrent() ||
            !terminals.isAlive(notice.source.terminalID) ||
            (notice.isToast && settings.policy == .temporary && notice.expiresAt <= now()) {
            remove(notice.source.id)
        }
        scheduleExpiry()
    }

    /// Called by the context on dismissal and before viewWillClose. Session IDs
    /// prevent callbacks from a closed view affecting its replacement.
    func remove(_ sourceID: UUID) {
        notices.removeAll { $0.source.id == sourceID }
        notifications?.remove(sourceID)
        scheduleExpiry()
    }

    func dismiss(_ noticeID: UUID) {
        guard let notice = notices.first(where: { $0.id == noticeID }) else { return }
        remove(notice.source.id)
    }

    @discardableResult
    func focus(_ noticeID: UUID) async -> Bool {
        guard let notice = notices.first(where: { $0.id == noticeID }), notice.source.isCurrent(),
              terminals.isAlive(notice.source.terminalID) else { return false }
        let focused = await notice.source.focus()
        // Focusing can yield. A new notification from that view must survive.
        if focused { dismiss(noticeID) }
        return focused
    }

    private func canDeliver(_ noticeID: UUID) -> Bool {
        guard settings.policy != .off, let notice = notices.first(where: { $0.id == noticeID }),
              notice.source.isCurrent(), terminals.isAlive(notice.source.terminalID),
              let windowID = terminals.info(for: notice.source.terminalID)?.windowID else { return false }
        if !notice.isToast { return true }
        return settings.sound != .off && isForegroundWindow(windowID) &&
            (settings.policy == .persistent || notice.expiresAt > now()) &&
            toasts(in: windowID).contains { $0.id == noticeID }
    }

    func nativePresentationOptions(for identifier: String) -> UNNotificationPresentationOptions {
        guard let native = notifications?.notice(for: identifier),
              let notice = notices.first(where: { $0.source.id == native.ownerID }), canDeliver(notice.id) else { return [] }
        if native.soundOnly { return [.sound] }
        return native.request.content.sound == nil ? [.banner, .list] : [.banner, .list, .sound]
    }

    func respondToNativeNotification(_ identifier: String, action: String) async {
        guard let sourceID = notifications?.ownerID(for: identifier),
              let notice = notices.first(where: { $0.source.id == sourceID }) else { return }
        switch action {
        case UNNotificationDefaultActionIdentifier, GusttyNotifications.Source.nativeExtension.showAction:
            _ = await focus(notice.id)
        case UNNotificationDismissActionIdentifier: dismiss(notice.id)
        default: break
        }
    }

    private func scheduleExpiry() {
        expiry?.cancel()
        expiry = nil
        guard settings.policy == .temporary, let deadline = notices.filter(\.isToast).map(\.expiresAt).min() else { return }
        let delay = max(0, deadline - now())
        expiry = Task { @MainActor [weak self] in
            do { try await Task.sleep(for: .seconds(delay)) } catch { return }
            self?.refresh()
        }
    }
}
