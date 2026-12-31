import AppKit
import Foundation
import StalkerKit

/// Discovers installed external macOS media players and hands off the active stream URL.
@MainActor
enum ExternalPlayerLauncher {
    static func installedPlayers() -> [ExternalPlayerApp] {
        ExternalPlayerApp.allCases.filter { app in
            NSWorkspace.shared.urlForApplication(withBundleIdentifier: app.bundleIdentifier) != nil
        }
    }

    @discardableResult
    static func open(streamURL: URL, in app: ExternalPlayerApp) -> Bool {
        if let deepLink = app.deepLinkURL(for: streamURL),
           NSWorkspace.shared.open(deepLink) {
            return true
        }
        guard let appURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: app.bundleIdentifier) else {
            return false
        }
        let config = NSWorkspace.OpenConfiguration()
        config.activates = true
        NSWorkspace.shared.open([streamURL], withApplicationAt: appURL, configuration: config)
        return true
    }
}
