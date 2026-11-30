import AppKit
import UserNotifications

extension GusttyAgentNotificationSettings.Sound {
    var notificationSound: UNNotificationSound? {
        switch self {
        case .off: nil
        case .default: .default
        // Refer to the installed macOS sound; never copy or bundle Apple audio.
        case .tink: .init(named: .init(rawValue: "Tink"))
        }
    }
}

@MainActor
protocol GusttyAgentNotificationClient: AnyObject {
    func authorize(options: UNAuthorizationOptions) async throws -> Bool
    func deliver(_ request: UNNotificationRequest) async throws
    func remove(_ identifiers: [String])
}

/// One native alert per enabled status transition. Tokens protect newer requests
/// from old authorization, delivery and dismissal callbacks.
@MainActor
final class GusttyAgentNotifications {
    nonisolated static let category = "gustty.agent"
    nonisolated static let showAction = "gustty.agent.show"
    static var notificationCategory: UNNotificationCategory {
        .init(identifier: category, actions: [.init(identifier: showAction, title: "Show Agent")],
              intentIdentifiers: [], options: [.customDismissAction])
    }

    struct Notice {
        let agentID: UUID
        let request: UNNotificationRequest
        let soundOnly: Bool
    }
    private let client: any GusttyAgentNotificationClient
    private var notices: [UUID: Notice] = [:]
    private var tasks: [String: Task<Void, Never>] = [:]
    private var authorization: (id: UUID, options: UNAuthorizationOptions, task: Task<Bool, Never>)?

    init(client: any GusttyAgentNotificationClient) { self.client = client }

    deinit { for task in tasks.values { task.cancel() }; authorization?.task.cancel() }

    static func system() -> GusttyAgentNotifications {
        let bundle = Bundle.main.bundleIdentifier ?? ""
        // Isolated desktop tests record delivery without asking for OS permission
        // or adding fixture alerts to the person's Notification Center.
        if bundle.hasPrefix("local.gustty.i1tests.") || bundle.hasPrefix("local.gustty.restorationtests.") {
            return .init(client: GusttyRecordedNotificationClient())
        }
        return .init(client: GusttySystemNotificationClient())
    }

    static func isForegroundWindow(_ id: UUID) -> Bool {
        guard NSApp.isActive, let window = NSApp.keyWindow, window.isOnActiveSpace,
              let controller = window.windowController as? TerminalController else { return false }
        return controller.gusttyWindowID == id
    }

    func show(agentID: UUID, presentation: GusttyAgentPresentation, status: GusttyAgentStatus,
              sound: GusttyAgentNotificationSettings.Sound, soundOnly: Bool = false,
              canDeliver: @escaping @MainActor () -> Bool) {
        remove(agentID)
        let content = UNMutableNotificationContent()
        if !soundOnly {
            content.title = presentation.title
            content.subtitle = presentation.project ?? ""
            content.body = status == .done ? "Done" : (status == .error ? "Error" : "Needs input")
        }
        content.sound = sound.notificationSound
        content.categoryIdentifier = Self.category
        content.threadIdentifier = "gustty-agent-\(agentID)"
        // A toast's audio request has no alert text. Never add a badge, prompt
        // content or full working-directory path to either type of request.
        let request = UNNotificationRequest(identifier: "gustty-agent-\(UUID())", content: content, trigger: nil)
        notices[agentID] = .init(agentID: agentID, request: request, soundOnly: soundOnly)
        let permission = authorizationTask(options: sound == .off ? [.alert] : [.alert, .sound]), client = client
        tasks[request.identifier] = Task { @MainActor [weak self] in
            defer { self?.tasks.removeValue(forKey: request.identifier) }
            let allowed = await permission.value
            guard let self, self.agentID(for: request.identifier) == agentID else { return }
            guard allowed, !Task.isCancelled, canDeliver() else { self.remove(agentID); return }
            do {
                // Reloading can mute a pending request while permission is open.
                guard let current = self.notices[agentID] else { return }
                try await client.deliver(current.request)
            } catch {
                if self.agentID(for: request.identifier) == agentID { self.remove(agentID) }
                AppDelegate.logger.warning("Could not deliver agent notification: \(error, privacy: .public)")
            }
            // add() can complete after focus/resolution cancelled this run.
            if self.agentID(for: request.identifier) != agentID || !canDeliver() {
                client.remove([request.identifier])
            }
        }
    }

    private func authorizationTask(options: UNAuthorizationOptions) -> Task<Bool, Never> {
        if let authorization, authorization.options.isSuperset(of: options) { return authorization.task }
        let previous = authorization?.task
        let options = (authorization?.options ?? []).union(options)
        let id = UUID(), client = client
        let task = Task { @MainActor [weak self] in
            defer { if self?.authorization?.id == id { self?.authorization = nil } }
            // A sound-enabled event can join an alert-only permission request.
            // Serialize the upgrade, and let the rest of the burst share it.
            if let previous { _ = await previous.value }
            guard !Task.isCancelled else { return false }
            do { return try await client.authorize(options: options) } catch {
                AppDelegate.logger.warning("Could not authorize agent notifications: \(error, privacy: .public)")
                return false
            }
        }
        authorization = (id, options, task)
        return task
    }

    func agentID(for identifier: String) -> UUID? {
        notice(for: identifier)?.agentID
    }

    func notice(for identifier: String) -> Notice? {
        notices.values.first { $0.request.identifier == identifier }
    }

    func retain(_ ids: Set<UUID>, toastIDs: Set<UUID>) {
        for (id, notice) in notices where !ids.contains(id) || (notice.soundOnly && !toastIDs.contains(id)) { remove(id) }
    }

    /// Muting does not replay or add audio to earlier silent events.
    func muteSounds(for ids: Set<UUID>) {
        for id in ids {
            guard let notice = notices[id] else { continue }
            if notice.soundOnly { remove(id); continue }
            guard notice.request.content.sound != nil,
                  let content = notice.request.content.mutableCopy() as? UNMutableNotificationContent else { continue }
            content.sound = nil
            let request = UNNotificationRequest(identifier: notice.request.identifier, content: content, trigger: nil)
            notices[id] = .init(agentID: id, request: request, soundOnly: false)
        }
    }

    func remove(_ id: UUID) {
        guard let notice = notices.removeValue(forKey: id) else { return }
        tasks.removeValue(forKey: notice.request.identifier)?.cancel()
        client.remove([notice.request.identifier])
    }
}

@MainActor
private final class GusttySystemNotificationClient: GusttyAgentNotificationClient {
    private let center = UNUserNotificationCenter.current()
    func authorize(options: UNAuthorizationOptions) async throws -> Bool { try await center.requestAuthorization(options: options) }
    func deliver(_ request: UNNotificationRequest) async throws { try await center.add(request) }
    func remove(_ identifiers: [String]) {
        center.removePendingNotificationRequests(withIdentifiers: identifiers)
        center.removeDeliveredNotifications(withIdentifiers: identifiers)
    }
}

/// Only constructed for the runner's isolated app identities.
@MainActor
private final class GusttyRecordedNotificationClient: GusttyAgentNotificationClient {
    private var events: [[String: String]] = []
    func authorize(options: UNAuthorizationOptions) async throws -> Bool { true }
    func deliver(_ request: UNNotificationRequest) async throws {
        record(["action": "deliver", "id": request.identifier, "title": request.content.title,
                "subtitle": request.content.subtitle, "body": request.content.body,
                "sound": GusttyAgentNotificationSettings.Sound.allCases.first {
                    $0.notificationSound == request.content.sound
                }?.rawValue ?? "unknown",
                "kind": request.content.body.isEmpty ? "sound-only" : "notification"])
    }
    func remove(_ identifiers: [String]) { for id in identifiers { record(["action": "remove", "id": id]) } }
    private func record(_ event: [String: String]) {
        guard let path = ProcessInfo.processInfo.environment["GUSTTY_TEST_NOTIFICATION_LOG"] else { return }
        events.append(event)
        do { try JSONSerialization.data(withJSONObject: events).write(to: URL(fileURLWithPath: path), options: .atomic) } catch {
            AppDelegate.logger.error("Could not record isolated notification: \(error, privacy: .public)")
        }
    }
}
