import Foundation
import Testing
import UserNotifications
@testable import Ghostty

@MainActor
struct GusttyExtensionNotificationTests {
    private final class Client: GusttyNotificationClient {
        var requests: [UNNotificationRequest] = []
        var removed: [String] = []
        var allowed = true
        var waitForPermission = false
        var waitForDelivery = false
        var permission: CheckedContinuation<Bool, Never>?
        var delivery: CheckedContinuation<Void, Never>?
        func authorize(options: UNAuthorizationOptions) async throws -> Bool {
            if waitForPermission { return await withCheckedContinuation { permission = $0 } }
            return allowed
        }
        func deliver(_ request: UNNotificationRequest) async throws {
            requests.append(request)
            if waitForDelivery { await withCheckedContinuation { delivery = $0 } }
        }
        func remove(_ identifiers: [String]) { removed += identifiers }
    }

    private final class Terminal: GusttyTerminalHandle {
        let id = UUID()
        var ownerID = UUID(), windowID = UUID()
        var isAlive = true
        var info: GusttyTerminalInfo? {
            .init(id: id, tabID: ownerID, title: "Shell", tabTitle: "Tab", workingDirectory: nil,
                  isFocused: true, windowID: windowID)
        }
        func focus() async -> Bool { Issue.record("Notification must focus the extension, not reveal its terminal"); return false }
    }

    @MainActor private final class Fixture {
        let terminals = GusttyTerminalRegistry(), terminal = Terminal(), client = Client()
        let native: GusttyNotifications
        let sessionID = UUID()
        var current = true, foreground = true
        var clock: TimeInterval = 100
        var focusCount = 0
        var duringFocus: (() -> Void)?
        lazy var store = GusttyExtensionNotifications(terminals: terminals, notifications: native,
            now: { [weak self] in self?.clock ?? 100 }, isForegroundWindow: { [weak self] _ in self?.foreground == true })
        var source: GusttyExtensionNotifications.Source {
            .init(id: sessionID, terminalID: terminal.id, title: "Example Extension",
                  isCurrent: { [weak self] in self?.current == true }, focus: { [weak self] in
                      guard let self else { return false }
                      self.focusCount += 1
                      self.duringFocus?()
                      return true
                  })
        }
        init() {
            native = .init(client: client, source: .nativeExtension)
            terminals.register(terminal)
        }
        @discardableResult func show(_ title: String = "Build complete") -> Bool {
            store.show(source: source, title: title, message: "All checks passed.")
        }
        func settle() async throws { try await Task.sleep(for: .milliseconds(30)) }
        func wait(until ready: () -> Bool) async throws {
            for _ in 0..<100 where !ready() { try await Task.sleep(for: .milliseconds(10)) }
            try #require(ready())
        }
    }

    @Test(arguments: [true, false]) func routesWithoutSuppressingFocusedViews(foreground: Bool) async throws {
        let f = Fixture()
        f.foreground = foreground
        #expect(f.show())
        try await f.settle()
        let notice = try #require(f.store.notices.first)
        #expect(notice.isToast == foreground)
        #expect(f.focusCount == 0)
        if foreground {
            #expect(f.store.toasts(in: f.terminal.windowID).count == 1 && f.client.requests.isEmpty)
            #expect(await f.store.focus(notice.id))
        } else {
            let request = try #require(f.client.requests.first)
            #expect(request.content.title == "Example Extension" && request.content.subtitle == "Build complete")
            #expect(request.content.body == "All checks passed." && request.content.sound == nil)
            #expect(request.content.categoryIdentifier == GusttyNotifications.Source.nativeExtension.category)
            #expect(f.store.nativePresentationOptions(for: request.identifier) == [.banner, .list])
            await f.store.respondToNativeNotification(request.identifier, action: GusttyNotifications.Source.nativeExtension.showAction)
        }
        #expect(f.focusCount == 1 && f.store.notices.isEmpty)
    }

    @Test func validatesPlainTextWithoutReplacingAGoodNotification() {
        let f = Fixture()
        #expect(f.show())
        let original = f.store.notices.first?.id
        for title in [" ", "Title\nextra", "Title\r\nextra", "Title\textra", "\u{1B}[31mTitle",
                      "Bell\u{7}", "C1\u{85}", String(repeating: "x", count: 121)] {
            #expect(!f.store.show(source: f.source, title: title, message: ""))
        }
        for message in [String(repeating: "x", count: 1001), "Bell\u{7}", "\u{1B}[31mMessage", "C1\u{85}"] {
            #expect(!f.store.show(source: f.source, title: "Title", message: message))
        }
        #expect(f.store.notices.first?.id == original)
        #expect(f.store.show(source: f.source, title: "テスト", message: "First\nSecond\tColumn"))
        #expect(f.store.show(source: f.source, title: "Windows line endings", message: "First\r\nSecond"))
        #expect(f.store.notices.first?.message == "First\r\nSecond")
        for text in ["👩‍💻 🏳️‍🌈", "می\u{200C}روم", "\u{200F}سلام\u{200E}", "soft\u{AD}hyphen"] {
            #expect(f.store.show(source: f.source, title: text, message: text))
            #expect(f.store.notices.first?.title == text && f.store.notices.first?.message == text)
        }
    }

    @Test func staleClicksAndDismissalsCannotAffectReplacement() async throws {
        let f = Fixture()
        f.foreground = false
        #expect(f.show("Old"))
        try await f.settle()
        let first = try #require(f.client.requests.first)
        let toastID = try #require(f.store.notices.first?.id)
        #expect(f.show("New"))
        try await f.settle()
        #expect(f.client.removed.contains(first.identifier))
        await f.store.respondToNativeNotification(first.identifier, action: UNNotificationDefaultActionIdentifier)
        f.store.dismiss(toastID)
        #expect(f.focusCount == 0 && f.store.notices.first?.title == "New")
        f.duringFocus = { [weak f] in f?.show("Arrived during focus") }
        #expect(await f.store.focus(try #require(f.store.notices.first?.id)))
        #expect(f.store.notices.first?.title == "Arrived during focus")
        try await f.settle()
        let request = try #require(f.client.requests.last)
        await f.store.respondToNativeNotification(request.identifier, action: UNNotificationDismissActionIdentifier)
        #expect(f.focusCount == 1 && f.store.notices.isEmpty, "Dismiss must never activate the view")
    }

    @Test func closedViewCannotNotifyOrFocusAndMovingKeepsItsToast() async throws {
        let f = Fixture()
        f.show()
        let id = try #require(f.store.notices.first?.id), oldWindow = f.terminal.windowID
        f.terminals.remove(f.terminal.id, ownerID: f.terminal.ownerID)
        f.terminal.ownerID = UUID()
        f.terminal.windowID = UUID()
        f.terminals.register(f.terminal)
        try await f.settle()
        #expect(f.store.toasts(in: oldWindow).isEmpty)
        #expect(f.store.toasts(in: f.terminal.windowID).first?.id == id)
        f.current = false
        #expect(!f.show())
        #expect(await !f.store.focus(id))
        f.store.refresh()
        #expect(f.store.notices.isEmpty)
        f.current = true
        f.show()
        f.terminals.remove(f.terminal.id, ownerID: f.terminal.ownerID)
        try await f.settle()
        #expect(f.store.notices.isEmpty)
    }

    @Test func preferencesKeepOriginalToastDeadlineAndNeverReplay() async throws {
        let f = Fixture()
        f.store.configure(.init(policy: .persistent, sound: .off))
        f.show()
        f.clock += 9
        f.store.refresh()
        #expect(f.store.notices.count == 1)
        f.store.configure(.init())
        #expect(f.store.notices.isEmpty)
        f.store.configure(.init(policy: .persistent, sound: .default))
        #expect(f.store.notices.isEmpty)
        f.show()
        try await f.settle()
        let sound = try #require(f.client.requests.first)
        #expect(sound.content.body.isEmpty && sound.content.sound != nil)
        #expect(f.store.nativePresentationOptions(for: sound.identifier) == [.sound])
        f.store.configure(.init(policy: .off, sound: .default))
        #expect(f.store.notices.isEmpty && f.client.removed.contains(sound.identifier) && !f.show())
    }

    @Test func closingDuringAuthorizationPreventsLateDelivery() async throws {
        let f = Fixture()
        f.foreground = false
        f.client.waitForPermission = true
        f.show()
        try await f.wait { f.client.permission != nil }
        f.current = false
        f.store.remove(f.sessionID)
        f.client.permission?.resume(returning: true)
        try await f.settle()
        #expect(f.client.requests.isEmpty)
    }

    @Test func closingDuringDeliveryRemovesTheLateNativeRequest() async throws {
        let f = Fixture()
        f.foreground = false
        f.client.waitForDelivery = true
        f.show()
        try await f.wait { f.client.delivery != nil }
        let request = try #require(f.client.requests.first)
        f.store.remove(f.sessionID)
        f.client.removed = []
        f.client.delivery?.resume()
        try await f.settle()
        #expect(f.client.removed == [request.identifier])
        #expect(f.store.nativePresentationOptions(for: request.identifier).isEmpty)
    }

    @Test func mutingWhilePermissionIsPendingDeliversSilently() async throws {
        let f = Fixture()
        f.foreground = false
        f.client.waitForPermission = true
        f.store.configure(.init(policy: .temporary, sound: .tink))
        f.show()
        try await f.wait { f.client.permission != nil }
        f.store.configure(.init())
        f.client.permission?.resume(returning: true)
        try await f.settle()
        #expect(f.client.requests.count == 1 && f.client.requests.first?.content.sound == nil)
    }
}
