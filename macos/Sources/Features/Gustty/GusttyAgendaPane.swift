import SwiftUI

/// Native agenda content, with per-pane navigation and a shared sample catalog.
final class GusttyAgendaPane: GusttyUtilityPane {
    let state = GusttyAgendaState(store: .shared)

    init(id: UUID = UUID()) {
        super.init(kind: .agenda, id: id)
        install(GusttyAgendaView(state: state) { [weak self] in self?.focusContent() })
    }

    override func makeHandle(controller: TerminalController) -> any GusttyUtilityHandle {
        GusttyNativeAgendaHandle(pane: self, controller: controller)
    }
}

@MainActor
private final class GusttyNativeAgendaHandle: GusttyNativeUtilityHandle, GusttyAgendaHandle {
    var agenda: GusttyAgendaState? { (pane as? GusttyAgendaPane)?.state }
}
