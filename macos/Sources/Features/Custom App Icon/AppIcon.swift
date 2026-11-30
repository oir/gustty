import AppKit

/// The system Gustty icon, a bundled alternative, or an image supplied by the user.
enum AppIcon: Equatable, Codable, Sendable {
    case official
    /// The cream screen, chosen with `gustty-app-icon = light`.
    case light
    /// Save full image data to avoid sandboxing issues
    case custom(_ iconFile: Data)

#if !DOCK_TILE_PLUGIN
    /// A readable custom image comes first, then the bundled alternative.
    /// `nil` means the bundle's own icon.
    init?(config: Ghostty.Config) {
        if config.macosIcon == .custom,
           let data = try? Data(contentsOf: URL(filePath: config.macosCustomIcon, relativeTo: nil)) {
            self = .custom(data)
        } else {
            switch config.gustty.appearance.appIcon {
            case .system: return nil
            case .light: self = .light
            }
        }
    }
#endif

    /// The image for this choice, or `nil` for the bundle's own icon. Bundled
    /// artwork lives in the app, so the Dock plugin passes its containing app.
    func image(in bundle: Bundle) -> NSImage? {
        switch self {
        case .official:
            return nil
        case .light:
            return bundle.image(forResource: "GusttyLightImage")
        case let .custom(file):
            return NSImage(data: file)
        }
    }
}

#if !DOCK_TILE_PLUGIN
/// Making sure that `NSWorkspace.shared.setIcon` executes on only one thread at a time
actor AppIconUpdater {
    func update(icon: AppIcon?) {
        let image = icon?.image(in: .main)
        UserDefaults.ghostty.appIcon = icon
        // Notify DockTilePlugin to update dock icon
        DistributedNotificationCenter.default()
            .postNotificationName(
                .ghosttyIconDidChange,
                object: nil,
                userInfo: nil,
                deliverImmediately: true,
            )

        NSWorkspace.shared.setIcon(
            image,
            forFile: Bundle.main.bundlePath,
        )
        NSWorkspace.shared.noteFileSystemChanged(Bundle.main.bundlePath)

        // Finder's icon can be current while the running Dock tile still has
        // an older image, so set the in-memory icon too. `nil` hands the tile
        // back to macOS, which draws the bundle's layered icon in the user's
        // icon style: Default, Dark, Clear or Tinted.
        DispatchQueue.main.async {
            NSApp.applicationIconImage = image
        }
    }
}
#endif
