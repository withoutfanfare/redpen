import SwiftUI
import AppKit
import UserNotifications

// A menu-bar-only app must NOT quit when its last window closes — otherwise
// closing the Settings window would terminate the whole app. AppKit's default is
// to terminate, so we override it.
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, UNUserNotificationCenterDelegate {
    static let store = ReviewStore()
    private var waitingWindow: NSWindow?

    func applicationWillFinishLaunching(_ notification: Notification) {
        UNUserNotificationCenter.current().delegate = self
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        let event = NSAppleEventManager.shared().currentAppleEvent
        guard notification.userInfo?[NSApplication.launchIsDefaultUserInfoKey] as? Bool == true,
              notification.userInfo?[NSApplication.launchUserNotificationUserInfoKey] == nil,
              event?.paramDescriptor(forKeyword: keyAELaunchedAsLogInItem) == nil,
              event?.paramDescriptor(forKeyword: keyAEPropData)?.enumCodeValue != keyAELaunchedAsLogInItem else { return }
        Task { await showWaitingReviews(for: nil, store: Self.store) }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        let pid = NSAppleEventManager.shared().currentAppleEvent?.attributeDescriptor(forKeyword: keySenderPIDAttr)?.int32Value
        var path = [CChar](repeating: 0, count: Int(MAXPATHLEN))
        if let pid { _ = proc_pidpath(pid, &path, UInt32(path.count)) }
        let sender = String(cString: path)
        Task { await handleReopen(from: sender, store: Self.store) }
        return false
    }

    func handleReopen(from senderPath: String, store: ReviewStore) async {
        // The notification daemon sends a second reopen after the delegate has selected the checkout.
        guard senderPath != "/usr/sbin/usernoted" else { return }
        await showWaitingReviews(for: nil, store: store)
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        guard response.actionIdentifier == UNNotificationDefaultActionIdentifier else { return }
        let request = response.notification.request
        let checkout = request.content.userInfo[LeaseAlerts.checkoutKey] as? String
        await showWaitingReviews(for: checkout, reportID: request.identifier, store: Self.store)
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        notification.request.content.userInfo[LeaseAlerts.checkoutKey] == nil ? [] : [.banner, .list, .sound]
    }

    @discardableResult
    func showWaitingReviews(for checkout: String?, reportID: String? = nil, store: ReviewStore) async -> NSWindow {
        await store.refresh()
        let cwd = checkout ?? reportID.flatMap { id in
            store.waitingForYou().first { $0.id == id }?.resolvedCwd()
        }
        let view = MenuContentView(checkout: cwd, waitingWindow: true) { [weak self] in
            Task { await self?.showWaitingReviews(for: nil, store: store) }
        }
        let hosting = NSHostingController(rootView: view.environmentObject(store))
        hosting.sizingOptions = []
        let window = waitingWindow ?? NSWindow()
        let frame = window.frame
        window.contentViewController = hosting
        if waitingWindow == nil {
            window.styleMask = [.titled, .closable, .resizable, .miniaturizable]
            window.isReleasedWhenClosed = false
            window.contentMinSize = NSSize(width: Metrics.panelWidth, height: 240)
            window.setContentSize(NSSize(width: Metrics.panelWidth, height: 360))
            window.center()
            window.setFrameAutosaveName("RedPen Waiting Reviews")
            waitingWindow = window
        } else {
            window.setFrame(frame, display: true)
        }
        window.title = cwd.map { "Waiting reviews · " + projectDisplayName($0) } ?? "Waiting reviews"
        if window.isMiniaturized { window.deminiaturize(nil) }
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        return window
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }
}

@main
struct RedpenBarApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var store = AppDelegate.store
    private let notifier = NotificationManager()

    var body: some Scene {
        MenuBarExtra {
            MenuContentView(openAllWaiting: { Task { await appDelegate.showWaitingReviews(for: nil, store: store) } })
                .environmentObject(store)
        } label: {
            // Monochrome, like every other menu bar item: the glyph changes
            // shape for attention rather than colour.
            HStack {
                let n = store.waitingCount
                Image(systemName: store.warningCount > 0 ? "exclamationmark.triangle" : "pencil.line")
                if n > 0 { Text("\(n)").monospacedDigit() }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(store.menuBarAccessibilityLabel)
            .onAppear {
                notifier.requestAuthorization()
                store.start()
            }
            // dropFirst: the value before the first scan is empty, and syncing
            // it would forget what was already notified.
            .onReceive(store.$reviews.dropFirst()) { reviews in
                if store.unreadableReports.isEmpty { notifier.syncWaiting(reviews) }
            }
            .onReceive(store.$signals.dropFirst()) { notifier.syncSignals($0) }
        }
        .menuBarExtraStyle(.window)
    }
}
