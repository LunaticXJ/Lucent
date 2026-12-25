import AppKit

// The Dock hosts this plug-in independently of the application's lifetime.
@MainActor @objc(LucentDockTile)
final class LucentDockTile: NSObject, @preconcurrency NSDockTilePlugIn {
    private weak var tile: NSDockTile?
    private let plugin = Bundle(for: LucentDockTile.self)
    private var host: Bundle? {
        Bundle(url: plugin.bundleURL.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent())
    }

    func setDockTile(_ dockTile: NSDockTile?) {
        let center = DistributedNotificationCenter.default()
        center.removeObserver(self)
        tile = dockTile
        guard let dockTile, let host, let id = host.bundleIdentifier else { return }
        center.addObserver(self, selector: #selector(receive(_:)),
                           name: Notification.Name(id + ".dockIconChanged"), object: nil,
                           suspensionBehavior: .deliverImmediately)
        let choice = UserDefaults(suiteName: id)?.string(forKey: "lucent.appearance.macAppIcon")
            ?? "AppIconOriginal"
        update(dockTile, choice: choice)
        // Reconcile with the sandboxed app when the tile is first pinned while running.
        center.postNotificationName(Notification.Name(id + ".dockIconRequested"), object: nil,
                                    userInfo: nil, deliverImmediately: true)
    }

    @objc private func receive(_ notification: Notification) {
        guard let choice = notification.object as? String, let tile else { return }
        update(tile, choice: choice)
    }

    private func update(_ tile: NSDockTile, choice: String) {
        let name = ["AppIconGraphiteRose", "AppIconMintFold"].contains(choice) ? choice : "AppIconOriginal"
        guard let url = plugin.url(forResource: name, withExtension: "icns"),
              let image = NSImage(contentsOf: url) else { return }
        let view = NSImageView(frame: NSRect(origin: .zero, size: tile.size))
        view.autoresizingMask = [.width, .height]
        view.imageScaling = .scaleProportionallyUpOrDown
        view.image = image
        tile.contentView = view
        tile.display()
    }
}
