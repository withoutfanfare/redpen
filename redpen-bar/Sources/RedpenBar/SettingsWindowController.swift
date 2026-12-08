import AppKit
import SwiftUI

// A menu-bar-only (accessory, LSUIElement) app cannot reliably open SwiftUI's
// `Settings` scene: `SettingsLink` and the `showSettingsWindow:` selector both
// silently fail on macOS 15/26. We own a plain NSWindow instead and front it
// ourselves, which works regardless of that plumbing and keeps the app dock-icon
// free. To add more settings later, extend `SettingsView`.
@MainActor
final class SettingsWindowController {
    static let shared = SettingsWindowController()
    private(set) var window: NSWindow?

    func show(reviewStore: ReviewStore) {
        // Rebuild the content each open so settings reload from config.sh (the
        // file may have been edited by hand, or by redpen, since last time).
        let hosting = NSHostingController(
            rootView: SettingsView(store: SettingsStore(reviewStore: reviewStore)))
        // Without this, the hosting view keeps re-marking the window as needing
        // another Update-Constraints pass and AppKit aborts with an uncaught
        // NSGenericException ("more Update Constraints passes than there are
        // views"). Size the SwiftUI content once instead of letting it drive the
        // window's constraints on every pass.
        hosting.sizingOptions = []

        if let win = window {
            win.contentViewController = hosting
        } else {
            let win = NSWindow(contentViewController: hosting)
            win.title = "redpen-bar Settings"
            win.styleMask = [.titled, .closable]
            win.isReleasedWhenClosed = false   // reuse across opens
            window = win
        }
        window?.setContentSize(SettingsView.windowSize)
        window?.center()
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }
}
