import Foundation
import Testing
@testable import Ghostty

@MainActor
struct GusttyAgendaTests {
    private func catalog(_ timestamp: String = "2026-03-08T16:00:00Z", zone: String = "America/New_York") -> GusttyAgendaStore {
        GusttyAgendaStore(now: ISO8601DateFormatter().date(from: timestamp)!, timeZone: TimeZone(identifier: zone)!)
    }

    private final class Pane: GusttyAgendaHandle {
        let id = UUID(), ownerID = UUID()
        let agenda: GusttyAgendaState?
        var live = true
        var focused = false
        var acceptsFocus = true
        var focusCount = 0
        var duringFocus: (() -> Void)?
        init(_ store: GusttyAgendaStore) { agenda = GusttyAgendaState(store: store) }
        var info: GusttyPaneInfo? {
            live ? .init(id: id, tabID: ownerID, windowID: nil, kind: .agenda, title: "Agenda", isFocused: focused) : nil
        }
        func focus() async -> Bool { focusCount += 1; focused = acceptsFocus; duringFocus?(); return focused }
        func close() -> Bool { live = false; return true }
    }

    @Test func sampleCatalogUsesLocalDatesAndCalendarDayNavigation() throws {
        let store = catalog()
        #expect(store.today == "2026-03-08")
        #expect(store.day(offset: -1, from: store.today) == "2026-03-07")
        #expect(store.day(offset: 1, from: store.today) == "2026-03-09")
        #expect(store.day(offset: 1, from: "2026-12-31") == "2027-01-01")
        #expect(store.day(offset: 1, from: "2026-11-01") == "2026-11-02")
        #expect(catalog("2026-01-01T00:30:00Z", zone: "America/Los_Angeles").today == "2025-12-31")
        let info = try #require(store.info(for: store.today))
        #expect(info.sampleData && info.timeZone == "America/New_York")
        #expect(info.events.count == 6 && info.events.map(\.startTime) == info.events.map(\.startTime).sorted())
        #expect(Set(store.events.map(\.id)).count == store.events.count)
        #expect(store.info(for: "2026-03-10")?.events.isEmpty == true)
    }

    @Test func datesRejectNormalizationAndAcceptLeapDays() {
        let store = catalog()
        for invalid in ["2026-02-29", "2026-04-31", "2026-13-01", "2026-00-01", "2026-03-00",
                        "2026-3-08", "26-03-08", "2026-03-08Z", " 2026-03-08", "tomorrow", ""] {
            #expect(store.info(for: invalid) == nil)
            #expect(store.day(offset: 1, from: invalid) == nil)
        }
        #expect(store.day(offset: 1, from: "2028-02-28") == "2028-02-29")
        #expect(store.day(offset: 1, from: "2028-02-29") == "2028-03-01")
    }

    @Test func paneNavigationIsIndependentOverSharedEvents() throws {
        let store = catalog(), first = GusttyAgendaState(store: catalog())
        let left = GusttyAgendaState(store: store), right = GusttyAgendaState(store: store)
        let event = try #require(store.events.last)
        #expect(left.select(event.id))
        #expect(left.day == event.date && left.selectedEventID == event.id)
        #expect(right.day == store.today && right.selectedEventID == nil)
        #expect(left.showDate(event.date) && left.selectedEventID == event.id)
        let before = left.info
        #expect(!left.showDate("2026-02-30") && !left.select(UUID()))
        #expect(left.info == before)
        #expect(left.showDate(store.today) && left.selectedEventID == nil)
        #expect(left.info.events == right.info.events && first.info.events == right.info.events)
    }

    @Test func queriesAndDateChangesPreserveFocusWhileOpenVisitsExplicitPane() async throws {
        let store = catalog(), registry = GusttyPaneRegistry(terminals: GusttyTerminalRegistry())
        let left = Pane(store), right = Pane(store)
        registry.register(left); registry.register(right)
        let listed = await registry.executeAgenda(.init(command: "agenda.list"), store: store)
        #expect(listed.agenda?.events == store.info(for: store.today)?.events)
        #expect(listed.pane == nil)
        let event = try #require(store.events.last)
        let dated = await registry.executeAgenda(.init(command: "agenda.date", paneID: left.id, date: event.date), store: store)
        #expect(dated.ok && dated.agenda?.date == event.date && dated.pane?.isFocused == false)
        let inspected = await registry.executeAgenda(.init(command: "agenda.inspect", paneID: left.id), store: store)
        #expect(inspected.agenda == dated.agenda)
        #expect(left.focusCount == 0 && right.focusCount == 0 && right.agenda?.day == store.today)
        let opened = await registry.executeAgenda(.init(command: "agenda.open", paneID: right.id, eventID: event.id), store: store)
        #expect(opened.ok && opened.pane?.isFocused == true && opened.agenda?.selectedEventID == event.id)
        #expect(right.agenda?.day == event.date && left.agenda?.selectedEventID == nil)
        #expect(left.focusCount == 0 && right.focusCount == 1)
    }

    @Test func malformedRequestsAndUnknownEventsCannotMutateOrActivate() async {
        let store = catalog(), registry = GusttyPaneRegistry(terminals: GusttyTerminalRegistry()), pane = Pane(catalog())
        registry.register(pane)
        let before = pane.agenda?.info
        for request in [GusttyControlRequest(version: 2, command: "agenda.date", paneID: pane.id, date: store.today),
                        .init(command: "agenda.list", paneID: pane.id),
                        .init(command: "agenda.list", terminalID: UUID()),
                        .init(command: "agenda.list", direction: "right"),
                        .init(command: "agenda.list", eventID: UUID()),
                        .init(command: "agenda.inspect"),
                        .init(command: "agenda.inspect", paneID: pane.id, date: store.today),
                        .init(command: "agenda.date", paneID: pane.id),
                        .init(command: "agenda.date", paneID: pane.id, date: "2026-02-30"),
                        .init(command: "agenda.open", paneID: pane.id),
                        .init(command: "agenda.open", paneID: pane.id, date: store.today, eventID: UUID()),
                        .init(command: "agenda.open", paneID: pane.id, eventID: UUID()),
                        .init(command: "agenda.unknown", paneID: pane.id)] {
            let result = await registry.executeAgenda(request, store: store)
            #expect(!result.ok)
        }
        #expect(pane.agenda?.info == before && pane.focusCount == 0)
    }

    @Test func closedOrRefusingPanesNeverFallBackOrSelectEvents() async throws {
        let store = catalog(), registry = GusttyPaneRegistry(terminals: GusttyTerminalRegistry())
        let pane = Pane(store), other = Pane(store)
        registry.register(pane); registry.register(other)
        let event = try #require(store.events.last)
        pane.acceptsFocus = false
        let failed = await registry.executeAgenda(.init(command: "agenda.open", paneID: pane.id, eventID: event.id), store: store)
        #expect(failed.error?.code == "focus_failed" && pane.agenda?.selectedEventID == nil)
        pane.acceptsFocus = true
        pane.duringFocus = { registry.removeAll(ownerID: pane.ownerID) }
        let closedDuringFocus = await registry.executeAgenda(.init(command: "agenda.open", paneID: pane.id, eventID: event.id), store: store)
        #expect(closedDuringFocus.error?.code == "agenda_not_found" && pane.agenda?.selectedEventID == nil)
        let closed = await registry.executeAgenda(.init(command: "agenda.inspect", paneID: pane.id), store: store)
        #expect(closed.error?.code == "agenda_not_found" && other.focusCount == 0)
        #expect(other.agenda?.info.events == store.info(for: store.today)?.events)
    }

    @Test func commandLineAndWireRoundTripPreserveExplicitTargetsAndDates() throws {
        let id = UUID(), event = UUID()
        for (args, command) in [(["agenda", "list"], "agenda.list"),
                                (["agenda", "list", "2028-02-29"], "agenda.list"),
                                (["agenda", "inspect", id.uuidString], "agenda.inspect"),
                                (["agenda", "date", id.uuidString, "2028-02-29"], "agenda.date"),
                                (["agenda", "open", id.uuidString, event.uuidString], "agenda.open")] {
            let request = try GusttyCLI.parse(args, environment: [:]).request
            #expect(request.command == command)
            if command != "agenda.list" { #expect(request.paneID == id) }
            if command == "agenda.open" { #expect(request.eventID == event) }
            if args.last == "2028-02-29" { #expect(request.date == "2028-02-29") }
            let decoded = try JSONDecoder().decode(GusttyControlRequest.self, from: JSONEncoder().encode(request))
            #expect(decoded.date == request.date && decoded.eventID == request.eventID)
        }
        for args in [["agenda", "list", "2028-02-29", "extra"], ["agenda", "date", id.uuidString],
                     ["agenda", "inspect", "bad"], ["agenda", "open", id.uuidString],
                     ["agenda", "open", id.uuidString, "bad"], ["panes", "add-test", id.uuidString]] {
            #expect(throws: (any Error).self) { try GusttyCLI.parse(args, environment: [:]) }
        }
        let info = catalog().info(for: "2026-03-08")!
        let decoded = try JSONDecoder().decode(GusttyControlResponse.self, from: GusttyControlResponse(ok: true, agenda: info).encoded())
        #expect(decoded.agenda == info)
    }

    @Test func unrelatedEndpointsRejectAgendaFields() async {
        let terminals = GusttyTerminalRegistry(), panes = GusttyPaneRegistry(terminals: GusttyTerminalRegistry())
        let agents = GusttyAgentStore(terminals: terminals)
        for fields in [GusttyControlRequest(command: "", date: "2026-03-08"), .init(command: "", eventID: UUID())] {
            let terminal = await terminals.execute(.init(command: "list", date: fields.date, eventID: fields.eventID))
            let agent = await agents.execute(.init(command: "agents.list", date: fields.date, eventID: fields.eventID))
            let pane = await panes.execute(.init(command: "panes.list", date: fields.date, eventID: fields.eventID))
            let split = gusttyValidationFailure(.init(command: "panes.zoom", paneID: UUID(), date: fields.date, eventID: fields.eventID))
            #expect(terminal.error?.code == "invalid_request" && agent.error?.code == "invalid_request")
            #expect(pane.error?.code == "invalid_request" && split?.error?.code == "invalid_request")
        }
    }
}
