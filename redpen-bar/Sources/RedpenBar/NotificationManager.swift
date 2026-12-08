import Foundation
import UserNotifications
import RedpenBarCore

final class NotificationManager {
    private let key = "seenWaitingIDs"
    private let failedKey = "seenFailedCount"
    private let hookKey = "seenHookErrorCount"
    private var seen: Set<String>
    private var seenFailedCount: Int
    private var seenHookErrorCount: Int
    private let defaults: UserDefaults
    private let post: (_ id: String, _ title: String, _ body: String) -> Void

    /// `defaults` and `post` are seams for tests: the real notification
    /// centre is unavailable outside an app bundle.
    init(defaults: UserDefaults = .standard,
         post: @escaping (_ id: String, _ title: String, _ body: String) -> Void = NotificationManager.deliver) {
        self.defaults = defaults
        self.post = post
        seen = Set(defaults.stringArray(forKey: key) ?? [])
        seenFailedCount = defaults.integer(forKey: failedKey)
        seenHookErrorCount = defaults.integer(forKey: hookKey)
    }

    func requestAuthorization() {
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
    }

    func syncWaiting(_ reviews: [Review]) {
        let current = reviews.filter { $0.stage == .waitingForYou }
        let currentIDs = Set(current.map(\.id))
        let fresh = current.filter { !seen.contains($0.id) }
        if defaults.object(forKey: key) != nil {
            for r in fresh { notify(r) }
        }
        // Keep reviews that left the list: Undo Archive, or a report that was
        // unreadable for one scan, brings the same review back, not a new one.
        // Ids are report paths, so the set is pruned to files that still exist,
        // here or archived in implemented/ where Undo Archive restores from.
        seen.formUnion(currentIDs)
        if seen.count > 500 { seen = seen.filter(Self.reportStillExists).union(currentIDs) }
        defaults.set(Array(seen), forKey: key)
    }

    func syncSignals(_ signals: ReviewSignals) {
        if signals.failedCount > seenFailedCount {
            notify(title: "A review failed", body: "Open RedPen to retry or dismiss it.")
        }
        // The hook logs a line every turn while a problem lasts, so only the
        // first error after a clear run notifies.
        if seenHookErrorCount == 0 && signals.hookErrorCount > 0 {
            notify(title: "A change couldn’t be captured", body: "Open RedPen for details.")
        }
        seenFailedCount = signals.failedCount
        seenHookErrorCount = signals.hookErrorCount
        defaults.set(seenFailedCount, forKey: failedKey)
        defaults.set(seenHookErrorCount, forKey: hookKey)
    }

    private func notify(_ r: Review) {
        var body = "Review ready"
        if let f = r.findings, !f.isEmpty {
            let total = f.high + f.medium + f.low
            body = "Review ready · \(total) finding\(total == 1 ? "" : "s")"
                + (f.high > 0 ? ", \(f.high) high" : "")
        }
        post(r.id, "\(URL(fileURLWithPath: r.project).lastPathComponent) · \(r.branch)", body)
    }

    static func reportStillExists(_ path: String) -> Bool {
        let url = URL(fileURLWithPath: path)
        let archived = url.deletingLastPathComponent().appendingPathComponent("implemented")
            .appendingPathComponent(url.lastPathComponent)
        return FileManager.default.fileExists(atPath: path) || FileManager.default.fileExists(atPath: archived.path)
    }

    private func notify(title: String, body: String) { post(title, title, body) }

    static func deliver(id: String, title: String, body: String) {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        UNUserNotificationCenter.current().add(
            UNNotificationRequest(identifier: id, content: content, trigger: nil))
    }
}
