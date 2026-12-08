import AppKit
import Testing
import RedpenBarCore
@testable import RedpenBar

@MainActor
struct ProjectWorkflowTests {
    @Test func pausesSurviveRelaunchAndConcurrentProjectChanges() async throws {
        let fixture = try StoreFixture()
        defer { fixture.remove() }
        let first = ReviewStore(home: fixture.home, configPath: fixture.config)
        let second = ReviewStore(home: fixture.home, configPath: fixture.config)
        first.setPaused(true, project: "/Apps/Print")
        second.setPaused(true, project: "/Apps/Print Shop")
        await first.refresh()
        #expect(first.pausedProjects == ["/Apps/Print", "/Apps/Print Shop"])
        first.setPaused(false, project: "/Apps/Print")
        let restarted = ReviewStore(home: fixture.home, configPath: fixture.config)
        await restarted.refresh()
        #expect(restarted.reviews.isEmpty)
        #expect(restarted.pausedProjects == ["/Apps/Print Shop"])
    }

    @Test func historySearchReachesOlderRetainedReports() async throws {
        let fixture = try StoreFixture()
        defer { fixture.remove() }
        let dir = fixture.reportDir.appendingPathComponent("implemented")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        for index in 0...30 {
            let name = String(format: "%02d.md", index)
            let review = try fixture.writeReview(name, worktree: "/checkout", project: index == 0 ? "/Retired App" : "/Other")
            try FileManager.default.moveItem(at: review, to: dir.appendingPathComponent(name))
        }
        try fixture.writeReview("still-waiting.md", worktree: "/checkout", project: "/Retired App")
        let store = ReviewStore(home: fixture.home, configPath: fixture.config)
        await store.refresh()
        #expect(store.history(matching: "").count == 25)
        #expect(!store.history(matching: "").contains { $0.project == "/Retired App" })
        #expect(store.history(matching: " RETIRED ").map(\.project) == ["/Retired App"])
        #expect(store.history(matching: "FEAT").count == 31)
        #expect(store.history(matching: "missing").isEmpty)
    }

    @Test func leaseAlertWaitsForFreeRetriesAndFiresOnce() async throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        LeaseAlerts(defaults: defaults).setWatched("/worktree", true)
        let alerts = LeaseAlerts(defaults: defaults)
        var deliveries: [String] = []
        for status in [WorktreeLease.unknown, .helperMissing, .held(owner: .init(tool: "codex", session: "one", host: "mac"), expiry: "12:00")] {
            await alerts.check(lease: { _ in status }, deliver: { deliveries.append($0) })
        }
        #expect(deliveries.isEmpty)
        await alerts.check(lease: { _ in .free }, deliver: { _ in throw CocoaError(.userCancelled) })
        #expect(alerts.deliveryProblem != nil)
        #expect(alerts.watched == ["/worktree"])
        for _ in 1...2 { await alerts.check(lease: { _ in .free }, deliver: { deliveries.append($0) }) }
        #expect(deliveries == ["/worktree"])
        #expect(LeaseAlerts(defaults: defaults).watched.isEmpty)
        alerts.setWatched("/cancel", true)
        await alerts.check(lease: { path in alerts.setWatched(path, false); return .free }, deliver: { deliveries.append($0) })
        #expect(deliveries == ["/worktree"])
    }

    @Test func waitingSearchRespectsCheckoutAndMatchesProjectBranchOrFinding() async throws {
        let fixture = try StoreFixture()
        defer { fixture.remove() }
        let first = try fixture.writeReview("a.md", worktree: "/one", project: "/Apps/Print",
                                            body: "High [routine] — File:1 — Duplicate invoice")
        let second = try fixture.writeReview("b.md", worktree: "/two", project: "/Apps/Photos")
        let store = ReviewStore(home: fixture.home, configPath: fixture.config)
        await store.refresh()
        #expect(store.waitingForYou(matching: "PRINT").map(\.url) == [first])
        #expect(store.waitingForYou(matching: "invoice").map(\.url) == [first])
        #expect(store.waitingForYou(checkout: "/two", matching: "FEAT").map(\.url) == [second])
        #expect(store.waitingForYou(checkout: "/two", matching: "invoice").isEmpty)
    }

    @Test func leaseNotificationWindowScopesTheWaitingList() async throws {
        let fixture = try StoreFixture()
        defer { fixture.remove() }
        _ = NSApplication.shared
        let store = ReviewStore(home: fixture.home, configPath: fixture.config)
        try fixture.writeReview("one.md", worktree: "/one", project: "/Alpha")
        try fixture.writeReview("two.md", worktree: "/two", project: "/Beta")
        let delegate = AppDelegate()
        let window = await delegate.showWaitingReviews(for: "/one", store: store)
        defer { window.close() }
        #expect(window.isVisible && window.title == "Waiting reviews · one")
        #expect(store.reviews(in: .waitingForYou, checkout: "/one").map(\.project) == ["/Alpha"])
        #expect(window.styleMask.contains(.resizable))
        window.setContentSize(NSSize(width: 575, height: 405))
        let resized = window.frame
        await delegate.handleReopen(from: "/usr/sbin/usernoted", store: store)
        #expect(window.title == "Waiting reviews · one")
        await delegate.handleReopen(from: "/System/Library/CoreServices/Finder.app/Contents/MacOS/Finder", store: store)
        #expect(window.title == "Waiting reviews")
        #expect(window.frame == resized)
        #expect(store.reviews(in: .waitingForYou).count == 2)
        let report = try #require(store.waitingForYou(checkout: "/two").first)
        let notified = await delegate.showWaitingReviews(for: nil, reportID: report.id, store: store)
        #expect(notified === window && notified.title == "Waiting reviews · two")
        try FileManager.default.removeItem(at: report.url)
        let handled = await delegate.showWaitingReviews(for: nil, reportID: report.id, store: store)
        #expect(handled.title == "Waiting reviews")
        let reopened = await delegate.showWaitingReviews(for: "/gone", store: store)
        #expect(reopened === window && window.title == "Waiting reviews · gone")
        #expect(store.reviews(in: .waitingForYou, checkout: "/gone").isEmpty)
    }
}
