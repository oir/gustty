import SwiftUI

/// Editing state belongs to the pane, even if SwiftUI rebuilds its controls
/// while the hosting view is reparented into another native window.
@MainActor
final class GusttyTasksState: ObservableObject {
    @Published var draft = ""
    @Published var error: String?
}

final class GusttyTasksPane: GusttyUtilityPane {
    let state = GusttyTasksState()

    init(store: GusttyTasksStore? = nil, id: UUID = UUID()) {
        super.init(kind: .tasks, id: id)
        install(GusttyTasksView(store: store ?? .shared, state: state, focus: { [weak self] in self?.focusContent() },
                                focusChanged: { [weak self] in self?.contentFocusChanged($0) }))
    }
}
