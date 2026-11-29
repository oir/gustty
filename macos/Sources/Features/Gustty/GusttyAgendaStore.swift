import Combine
import Foundation

/// Fictional, local wall-clock events. These values never come from an account.
struct GusttyAgendaEvent: Codable, Equatable, Identifiable, Sendable {
    let id: UUID
    let date: String
    let startTime: String
    let endTime: String
    let title: String
    let location: String
    let notes: String
}

struct GusttyAgendaInfo: Codable, Equatable, Sendable {
    var sampleData = true
    let timeZone: String
    let today: String
    let date: String
    let events: [GusttyAgendaEvent]
    var selectedEventID: UUID?
}

/// One immutable catalog per app session; each pane owns its navigation state.
/// Anchor sample dates and time zone once, so an overnight session stays coherent.
@MainActor
final class GusttyAgendaStore {
    static let shared = GusttyAgendaStore()
    let today: String
    let timeZone: TimeZone
    private(set) var events: [GusttyAgendaEvent] = []
    private let formatter: DateFormatter
    private let calendar: Calendar

    private struct Sample {
        let offset: Int
        let start: String
        let end: String
        let title: String
        let location: String
        let notes: String
    }

    init(now: Date = Date(), timeZone: TimeZone = .current) {
        self.timeZone = timeZone
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        self.calendar = calendar
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = calendar
        formatter.timeZone = timeZone
        formatter.dateFormat = "yyyy-MM-dd"
        formatter.isLenient = false
        self.formatter = formatter
        today = formatter.string(from: now)
        let samples: [Sample] = [
            .init(offset: -1, start: "09:30", end: "10:00", title: "Plan the week", location: "Notebook",
                  notes: "Choose a few priorities and leave room for the unexpected."),
            .init(offset: 0, start: "09:00", end: "09:30", title: "Morning planning", location: "Notebook",
                  notes: "Pick one task to finish before lunch."),
            .init(offset: 0, start: "10:00", end: "10:45", title: "Project review", location: "Studio",
                  notes: "Walk through the prototype and collect questions for the next iteration."),
            .init(offset: 0, start: "12:00", end: "13:00", title: "Lunch break", location: "Away from the desk",
                  notes: "Make some room between meetings."),
            .init(offset: 0, start: "14:00", end: "15:30", title: "Focus time", location: "Desk",
                  notes: "A quiet block for making progress on one thing. Notifications can wait."),
            .init(offset: 0, start: "16:00", end: "16:30", title: "Design notes", location: "Notebook",
                  notes: "Write down what worked, what surprised you, and what to try next."),
            .init(offset: 0, start: "17:00", end: "17:15", title: "Wrap up", location: "Desk",
                  notes: "Leave a short note for tomorrow and close the day."),
            .init(offset: 1, start: "11:00", end: "11:45", title: "Prototype walkthrough", location: "Studio",
                  notes: "Try the workflow from start to finish and record rough edges."),
            .init(offset: 1, start: "14:00", end: "15:00", title: "Reading time", location: "Library",
                  notes: "A little time to explore an idea outside the current project."),
        ]
        events = samples.enumerated().compactMap { index, sample in
            guard let day = day(offset: sample.offset, from: today) else { return nil }
            return GusttyAgendaEvent(
                id: UUID(uuidString: String(format: "00000000-0000-4000-8000-%012d", index + 1))!,
                date: day, startTime: sample.start, endTime: sample.end,
                title: sample.title, location: sample.location, notes: sample.notes)
        }
    }

    func date(_ day: String) -> Date? {
        guard day.utf8.count == 10, let value = formatter.date(from: day),
              formatter.string(from: value) == day else { return nil }
        return value
    }

    func day(offset: Int, from day: String) -> String? {
        guard let value = date(day), let next = calendar.date(byAdding: .day, value: offset, to: value) else { return nil }
        let result = formatter.string(from: next)
        return date(result) != nil ? result : nil
    }

    func label(for day: String) -> String {
        guard let value = date(day) else { return day }
        let label = DateFormatter()
        label.calendar = calendar
        label.timeZone = timeZone
        label.setLocalizedDateFormatFromTemplate("EEEE MMMM d yyyy")
        return label.string(from: value)
    }

    func event(_ id: UUID) -> GusttyAgendaEvent? { events.first { $0.id == id } }

    func info(for day: String) -> GusttyAgendaInfo? {
        guard date(day) != nil else { return nil }
        return .init(timeZone: timeZone.identifier, today: today, date: day,
                     events: events.filter { $0.date == day }.sorted { ($0.startTime, $0.id.uuidString) < ($1.startTime, $1.id.uuidString) })
    }
}

@MainActor
final class GusttyAgendaState: ObservableObject {
    let store: GusttyAgendaStore
    @Published private(set) var day: String
    @Published private(set) var selectedEventID: UUID?

    init(store: GusttyAgendaStore) {
        self.store = store
        day = store.today
    }

    var info: GusttyAgendaInfo {
        var result = store.info(for: day)!
        result.selectedEventID = selectedEventID
        return result
    }

    @discardableResult func showDate(_ day: String) -> Bool {
        guard store.date(day) != nil else { return false }
        if self.day != day { selectedEventID = nil; self.day = day }
        return true
    }

    @discardableResult func select(_ id: UUID) -> Bool {
        guard let event = store.event(id) else { return false }
        day = event.date
        selectedEventID = id
        return true
    }
}
