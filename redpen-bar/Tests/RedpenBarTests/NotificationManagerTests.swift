import Testing
import Foundation
import RedpenBarCore
@testable import RedpenBar

struct NotificationManagerTests {
    private final class Posted { var titles: [String] = [] }

    private func make(_ suite: String = "redpen-notify-\(UUID().uuidString)") -> (NotificationManager, Posted, String) {
        let posted = Posted()
        let manager = NotificationManager(defaults: UserDefaults(suiteName: suite)!,
                                          post: { _, title, _ in posted.titles.append(title) })
        return (manager, posted, suite)
    }

    @Test func captureErrorNotifiesOnceUntilCleared() {
        let (manager, posted, suite) = make()
        defer { UserDefaults().removePersistentDomain(forName: suite) }
        manager.syncSignals(ReviewSignals(hookErrorCount: 1))
        manager.syncSignals(ReviewSignals(hookErrorCount: 5))   // same lasting problem, more log lines
        #expect(posted.titles.count == 1)
        manager.syncSignals(ReviewSignals(hookErrorCount: 0))
        manager.syncSignals(ReviewSignals(hookErrorCount: 1))
        #expect(posted.titles.count == 2)
    }

    @Test func failedReviewNotifiesOnlyWhenTheCountRises() {
        let (manager, posted, suite) = make()
        defer { UserDefaults().removePersistentDomain(forName: suite) }
        manager.syncSignals(ReviewSignals(failedCount: 1))
        manager.syncSignals(ReviewSignals(failedCount: 1))
        #expect(posted.titles == ["A review failed"])
    }

    @Test func reviewBackFromUndoIsNotAnnouncedAgain() throws {
        let fixture = try StoreFixture()
        defer { fixture.remove() }
        let review = Review.from(url: try fixture.writeReview("a.md", worktree: "/repo"), stage: .waitingForYou, now: Date())
        let (manager, posted, suite) = make()
        defer { UserDefaults().removePersistentDomain(forName: suite) }
        manager.syncWaiting([])
        manager.syncWaiting([review])
        manager.syncWaiting([])          // archived
        manager.syncWaiting([review])    // undone
        #expect(posted.titles.count == 1)
    }

    @Test func archivedReviewSurvivesPruningSoUndoIsNotAnnounced() throws {
        let fixture = try StoreFixture()
        defer { fixture.remove() }
        let url = try fixture.writeReview("a.md", worktree: "/repo")
        let review = Review.from(url: url, stage: .waitingForYou, now: Date())
        let suite = "redpen-notify-\(UUID().uuidString)"
        defer { UserDefaults().removePersistentDomain(forName: suite) }
        // Over 500 remembered ids makes the next sync prune to existing files,
        // so the review is already seen and archived before that first sync.
        UserDefaults(suiteName: suite)!.set([review.id] + (0...500).map { "/gone/\($0).md" }, forKey: "seenWaitingIDs")
        let (manager, posted, _) = make(suite)
        let archived = url.deletingLastPathComponent().appendingPathComponent("implemented")
        try FileManager.default.createDirectory(at: archived, withIntermediateDirectories: true)
        try FileManager.default.moveItem(at: url, to: archived.appendingPathComponent("a.md"))
        manager.syncWaiting([])          // archived, and pruned
        try FileManager.default.moveItem(at: archived.appendingPathComponent("a.md"), to: url)
        manager.syncWaiting([review])    // undone
        #expect(posted.titles.isEmpty)
    }

    @Test func waitingReviewIsNotAnnouncedAgainAfterRelaunch() throws {
        let fixture = try StoreFixture()
        defer { fixture.remove() }
        let review = Review.from(url: try fixture.writeReview("a.md", worktree: "/repo"), stage: .waitingForYou, now: Date())
        let (first, posted, suite) = make()
        defer { UserDefaults().removePersistentDomain(forName: suite) }
        first.syncWaiting([])
        first.syncWaiting([review])
        #expect(posted.titles.count == 1)
        let (relaunched, postedAgain, _) = make(suite)
        relaunched.syncWaiting([review])
        #expect(postedAgain.titles.isEmpty)
    }
}
