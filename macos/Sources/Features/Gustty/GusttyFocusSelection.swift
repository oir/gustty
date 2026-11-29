import Foundation

/// Tracks input selection independently of temporary view detachment. The
/// selected input is weak so focus history never retains a removed pane.
@MainActor
final class GusttyFocusSelection {
    private(set) var revision: UInt64 = 0
    private weak var input: AnyObject?

    func didSelect(_ input: AnyObject?) {
        guard let input, self.input !== input else { return }
        self.input = input
        supersedeRestoration()
    }

    /// Explicit requests take precedence even before their view is attached.
    func supersedeRestoration() { revision &+= 1 }
}

@MainActor
protocol GusttyFocusTrackingWindow: AnyObject {
    var gusttyFocusSelection: GusttyFocusSelection { get }
}
