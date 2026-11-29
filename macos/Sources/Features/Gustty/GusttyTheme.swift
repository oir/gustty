import AppKit
import SwiftUI

/// One immutable snapshot shared by native extensions and sidebar status colors.
final class GusttyTheme: NSObject, GusttyThemeV3 {
    let background: NSColor
    let foreground: NSColor
    let palette: [NSColor]

    init(background: NSColor = .windowBackgroundColor, foreground: NSColor = .labelColor,
         palette: [NSColor]? = nil) {
        self.background = background
        self.foreground = foreground
        if let palette {
            precondition(palette.count == 256)
            self.palette = palette
        } else {
            var fallback = Array(repeating: NSColor.labelColor, count: 256)
            fallback[1] = .systemRed
            fallback[2] = .systemGreen
            fallback[3] = .systemOrange
            fallback[4] = .systemBlue
            self.palette = fallback
        }
        super.init()
    }

    func hasSameColors(as other: GusttyTheme) -> Bool {
        background == other.background && foreground == other.foreground && palette == other.palette
    }

    var agentStatusColors: GusttyAgentStatusColors {
        .init(working: Color(nsColor: palette[4]), needsInput: Color(nsColor: palette[3]), done: Color(nsColor: palette[2]))
    }
}
