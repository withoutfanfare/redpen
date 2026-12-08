import Foundation
import UserNotifications

@MainActor
final class LeaseAlerts: ObservableObject {
    nonisolated static let checkoutKey = "redpenLeaseCheckout"
    @Published private(set) var watched: Set<String>
    @Published private(set) var deliveryProblem: String?
    private let defaults: UserDefaults
    private let key = "watchedLeaseCheckouts"
    private var monitor: Task<Void, Never>?
    private var started = false

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        watched = Set(defaults.stringArray(forKey: key) ?? [])
    }

    func start() {
        started = true
        startIfNeeded()
    }

    func setWatched(_ cwd: String, _ enabled: Bool) {
        if enabled { watched.insert(cwd) } else { watched.remove(cwd) }
        defaults.set(watched.sorted(), forKey: key)
        if watched.isEmpty { deliveryProblem = nil }
        startIfNeeded()
    }

    private func startIfNeeded() {
        guard started, monitor == nil, !watched.isEmpty else { return }
        monitor = Task {
            while !watched.isEmpty {
                await check()
                if !watched.isEmpty { try? await Task.sleep(for: .seconds(30)) }
            }
            monitor = nil
        }
    }

    func check(lease: (String) async -> WorktreeLease = TerminalLauncher.worktreeLease(for:),
               deliver: (String) async throws -> Void = LeaseAlerts.notify) async {
        var problem: String?
        for cwd in watched.sorted() {
            guard await lease(cwd) == .free, watched.contains(cwd) else { continue }
            do {
                try await deliver(cwd)
                setWatched(cwd, false)
            } catch {
                problem = "Couldn’t deliver the lease alert for \(cwd). Check RedPen’s notification settings."
            }
        }
        deliveryProblem = problem
    }

    static func notify(_ cwd: String) async throws {
        let centre = UNUserNotificationCenter.current()
        let status = await centre.notificationSettings().authorizationStatus
        guard status == .authorized || status == .provisional else {
            throw CocoaError(.userCancelled)
        }
        let content = UNMutableNotificationContent()
        content.title = "\(projectDisplayName(cwd)) is free"
        content.body = "Open the waiting reviews for this checkout."
        content.userInfo = [checkoutKey: cwd]
        content.sound = .default
        try await centre.add(UNNotificationRequest(identifier: "lease:" + cwd, content: content, trigger: nil))
    }
}
