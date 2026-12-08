import Testing
import Foundation
@testable import RedpenBarCore

struct ReviewScannerTests {
    @Test func scansStagesAndExcludesScratch() throws {
        let root = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent(UUID().uuidString)
        let fm = FileManager.default
        let report = root.appendingPathComponent("reviews")
        let queue = root.appendingPathComponent("queue")
        let paths = ReviewPaths(reportDir: report, queueDir: queue)
        for d in [paths.reportDir, paths.implementedDir,
                  paths.queueDir.appendingPathComponent("inbox"),
                  paths.queueDir.appendingPathComponent("deferred"),
                  paths.queueDir.appendingPathComponent("processing"),
                  paths.queueDir.appendingPathComponent("failed")] {
            try fm.createDirectory(at: d, withIntermediateDirectories: true)
        }
        func touch(_ dir: URL, _ name: String) throws {
            try "---\nrepo: P\nbranch: b\n---\n".write(
                to: dir.appendingPathComponent(name), atomically: true, encoding: .utf8)
        }
        try touch(paths.reportDir, "P-b-20260703-070000.md")           // waiting
        try touch(paths.implementedDir, "P-b-20260701-070000.md")      // implemented
        try touch(paths.queueDir.appendingPathComponent("inbox"), "P-b-20260703-080000.md")
        try "---\neligible_after: 1800000000\n---\n".write(
            to: queue.appendingPathComponent("deferred/cooling.md"), atomically: true, encoding: .utf8)
        try touch(paths.queueDir.appendingPathComponent("processing"), "P-b-20260703-081000.md")
        try touch(paths.queueDir.appendingPathComponent("processing"), "P-b-20260703-081000-routine.md")
        try touch(paths.queueDir.appendingPathComponent("failed"), "P-b-20260703-090000.md")
        try touch(paths.queueDir.appendingPathComponent("failed"), "P-b-20260703-090000-routine.md")

        let reviews = ReviewScanner.scan(paths: paths, now: Date())
        func count(_ s: Stage) -> Int { reviews.filter { $0.stage == s }.count }
        #expect(count(.waitingForYou) == 1)
        #expect(count(.implemented) == 1)
        #expect(count(.queued) == 1)
        #expect(count(.deferred) == 1)
        #expect(reviews.first { $0.stage == .deferred }?.eligibleAfter == Date(timeIntervalSince1970: 1_800_000_000))
        #expect(count(.inProgress) == 1, "scratch -routine.md must be excluded")
        #expect(count(.failed) == 1, "scratch -routine.md must be excluded from failed too")
    }

    @Test func scansWarningAndCleanSignals() throws {
        let root = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent(UUID().uuidString)
        let fm = FileManager.default
        let report = root.appendingPathComponent("reviews")
        let queue = root.appendingPathComponent("queue")
        let paths = ReviewPaths(reportDir: report, queueDir: queue)
        for d in [paths.implementedDir,
                  paths.queueDir.appendingPathComponent("failed"),
                  paths.queueDir.appendingPathComponent("logs")] {
            try fm.createDirectory(at: d, withIntermediateDirectories: true)
        }
        try """
        ---
        repo: /tmp/P
        branch: b
        created: 2026-07-01T07:00:00Z
        clean: true
        ---
        """.write(to: paths.implementedDir.appendingPathComponent("P-b-20260701-070000.md"),
                  atomically: true, encoding: .utf8)
        try "---\nrepo: P\nbranch: b\n---\n".write(
            to: paths.queueDir.appendingPathComponent("failed/P-b-20260703-080000.md"),
            atomically: true, encoding: .utf8)
        try "2026-07-01T00:00:00Z\n".write(
            to: paths.queueDir.appendingPathComponent("logs/last-success"),
            atomically: true, encoding: .utf8)
        try "bad hook\n".write(
            to: paths.queueDir.appendingPathComponent("logs/hook-errors.log"),
            atomically: true, encoding: .utf8)

        let now = ISO8601DateFormatter().date(from: "2026-07-10T00:00:00Z")!
        let reviews = ReviewScanner.scan(paths: paths, now: now)
        let signals = ReviewScanner.signals(paths: paths, reviews: reviews, now: now, staleDays: 7)

        #expect(signals.failedCount == 1)
        #expect(signals.hookErrorCount == 1)
        #expect(signals.staleLastSuccess)
        #expect(signals.lastCleanReview?.clean == true)
    }
}
