import Foundation

@MainActor
protocol GusttyAgendaHandle: GusttyUtilityHandle {
    var agenda: GusttyAgendaState? { get }
}

extension GusttyPaneRegistry {
    func executeAgenda(_ command: GusttyControlCommand.Agenda, store: GusttyAgendaStore? = nil) async -> GusttyControlResponse {
        let store = store ?? .shared
        let id: UUID
        var date: String?, eventID: UUID?
        switch command {
        case .list(let date):
            guard let info = store.info(for: date ?? store.today) else { return invalidDate }
            return .init(ok: true, agenda: info)
        case .inspect(let pane): id = pane
        case .date(let pane, let day):
            guard store.date(day) != nil else { return invalidDate }
            id = pane
            date = day
        case .open(let pane, let event):
            id = pane
            eventID = event
        }
        guard let handle = utility(for: id), handle.info != nil, let state = (handle as? any GusttyAgendaHandle)?.agenda else {
            return .failure("agenda_not_found", "No live agenda pane with that ID")
        }
        if let day = date, !state.showDate(day) { return invalidDate }
        if let eventID {
            // Validate before activation. Invalid IDs never select a different
            // event, reveal a window, or change keyboard focus.
            guard state.store.event(eventID) != nil else { return .failure("event_not_found", "No sample event with that ID") }
            guard await handle.focus(), let info = handle.info, info.isFocused else {
                return .failure("focus_failed", "The agenda pane could not receive focus")
            }
            guard utility(for: id) === handle, handle.info != nil else { return .failure("agenda_not_found", "The agenda pane closed") }
            state.select(eventID)
        }
        return .init(ok: true, pane: handle.info, agenda: state.info)
    }

    private var invalidDate: GusttyControlResponse {
        .failure("invalid_date", "Use a valid date in YYYY-MM-DD format")
    }
}
