import SwiftUI

@MainActor
struct GusttyAgendaView: View {
    @ObservedObject var state: GusttyAgendaState
    let focus: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text("Sample data")
                        .font(.caption.weight(.medium))
                        .padding(.horizontal, 8).padding(.vertical, 4)
                        .background(Color.accentColor.opacity(0.12), in: Capsule())
                        .help("Fictional events shared by all agenda panes")
                        .accessibilityIdentifier("gustty-agenda-sample")
                    Spacer(minLength: 0)
                    Text(state.store.timeZone.identifier).font(.caption).foregroundColor(.secondary).lineLimit(1)
                }
                Text(state.store.label(for: state.day))
                    .font(.title3.weight(.semibold))
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("gustty-agenda-heading")
                    .accessibilityValue(state.day)
                HStack(spacing: 12) {
                    dayButton("Previous day", symbol: "chevron.left", offset: -1, identifier: "gustty-agenda-previous")
                    Button("Today") { focus(); state.showDate(state.store.today) }
                        .accessibilityIdentifier("gustty-agenda-today")
                    dayButton("Next day", symbol: "chevron.right", offset: 1, identifier: "gustty-agenda-next")
                    Spacer(minLength: 0)
                    Text(state.info.events.count == 1 ? "1 event" : "\(state.info.events.count) events")
                        .font(.caption).foregroundColor(.secondary)
                }
            }
            .padding(20)
            Divider()
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 10) {
                        Color.clear.frame(height: 0).id("agenda-top")
                        if state.info.events.isEmpty {
                            VStack(alignment: .leading, spacing: 8) {
                                Text("No sample events").font(.headline)
                                    .accessibilityIdentifier("gustty-agenda-empty")
                                Text("Try Today or the days on either side.").foregroundColor(.secondary)
                            }
                            .padding(.vertical, 20)
                        }
                        ForEach(state.info.events) { event in
                            GusttyAgendaEventRow(event: event, selected: state.selectedEventID == event.id) {
                                focus()
                                state.select(event.id)
                            }
                            .id(event.id)
                        }
                    }
                    .padding(.horizontal, 20).padding(.bottom, 20)
                    .frame(maxWidth: .infinity, alignment: .topLeading)
                }
                .accessibilityIdentifier("gustty-agenda-events")
                .onChange(of: state.day) { _ in proxy.scrollTo("agenda-top", anchor: .top) }
                .onChange(of: state.selectedEventID) { id in
                    if let id { proxy.scrollTo(id, anchor: .center) }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Color(nsColor: .textBackgroundColor))
        .contentShape(Rectangle())
        .simultaneousGesture(TapGesture().onEnded { focus() })
    }

    private func dayButton(_ title: String, symbol: String, offset: Int, identifier: String) -> some View {
        Button {
            if let day = state.store.day(offset: offset, from: state.day) { focus(); state.showDate(day) }
        } label: { Image(systemName: symbol) }
        .disabled(state.store.day(offset: offset, from: state.day) == nil)
        .help(title).accessibilityLabel(title).accessibilityIdentifier(identifier)
    }
}

private struct GusttyAgendaEventRow: View {
    let event: GusttyAgendaEvent
    let selected: Bool
    let select: () -> Void
    @State private var hovering = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button(action: select) {
                HStack(alignment: .top, spacing: 12) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(event.startTime).fontWeight(.medium)
                        Text(event.endTime).foregroundColor(.secondary)
                    }
                    .font(.callout.monospacedDigit())
                    VStack(alignment: .leading, spacing: 4) {
                        Text(event.title).fontWeight(.medium)
                        Text(event.location).font(.callout).foregroundColor(.secondary)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    Image(systemName: selected ? "chevron.down" : "chevron.right")
                        .font(.caption).foregroundColor(.secondary)
                }
                .padding(12)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .onHover { hovering = $0 }
            .accessibilityLabel("\(event.title), \(event.startTime) to \(event.endTime)")
            .accessibilityValue(selected ? "Selected" : "")
            .accessibilityIdentifier("gustty-agenda-event-\(event.id)")
            if selected {
                Text(event.notes)
                    .font(.callout).foregroundColor(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding([.horizontal, .bottom], 12)
                    .accessibilityIdentifier("gustty-agenda-detail")
            }
        }
        .background(selected ? Color.accentColor.opacity(0.14) : Color.secondary.opacity(hovering ? 0.1 : 0.04))
        .clipShape(RoundedRectangle(cornerRadius: 8))
    }
}
