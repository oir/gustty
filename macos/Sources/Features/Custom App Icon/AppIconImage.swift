import SwiftUI

extension View {
    /// Returns the current Gustty icon, including a user-supplied override.
    func appIconImage() -> Image {
        // Either a picture Gustty set for the woodblock print or a custom
        // image, or the bundle's icon as macOS draws it.
        if let nsImage = NSApp.applicationIconImage {
            return Image(nsImage: nsImage)
        }

        // Fall back to a static representation
        return Image("GusttyImage")
    }
}
