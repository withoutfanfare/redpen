import Testing
import Foundation
@testable import RedpenBarCore

struct BoundedReviewTests {
    @Test func scannerDoesNotFollowReportSymlinks() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let reports = root.appendingPathComponent("reports")
        try FileManager.default.createDirectory(at: reports, withIntermediateDirectories: true)
        let target = root.appendingPathComponent("private.md")
        try "---\nrepo: secret\n---\n".write(to: target, atomically: true, encoding: .utf8)
        try FileManager.default.createSymbolicLink(at: reports.appendingPathComponent("link.md"), withDestinationURL: target)
        let paths = ReviewPaths(reportDir: reports, queueDir: root.appendingPathComponent("queue"))
        #expect(ReviewScanner.scan(paths: paths, now: Date()).isEmpty)
    }
}

extension BoundedReviewTests {
    @Test func metadataAndHistoryDescribeCoverage() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let file = root.appendingPathComponent("report.md")
        try """
        ---
        repo: /repo
        withheld_files: ["secrets.env", "large.json"]
        routine_reviewer: claude
        routine_fallback: true
        security_review: completed
        archive_reason: expired
        ---
        Body text
        """.write(to: file, atomically: true, encoding: .utf8)
        let review = Review.from(url: file, stage: .implemented, now: Date())
        #expect(review.withheldFiles == ["secrets.env", "large.json"])
        #expect(review.routineReviewer == "claude")
        #expect(review.routineFallback)
        #expect(review.securityReviewed)
        #expect(review.disposition == "expired")
        #expect(review.previewText == "Body text")
        #expect(ReviewFile.text(at: file, limit: 2) == nil)
    }

    @Test func halfCutCharacterDoesNotHideTheReport() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("cut-\(UUID().uuidString).md")
        defer { try? FileManager.default.removeItem(at: file) }
        try Data([0x61, 0xE2]).write(to: file)
        #expect(ReviewFile.text(at: file)?.hasPrefix("a") == true)
    }

    @Test func legacyDispatchRecordsRemainReadable() throws {
        let data = Data("{\"path\":\"/r.md\",\"backendID\":\"claude\",\"at\":1}".utf8)
        let record = try JSONDecoder().decode(DispatchRecord.self, from: data)
        #expect(record.delivery == nil)
        #expect(record.displayLabel == "Handed off")
        #expect(DispatchRecord(path: "/r.md", backendID: "claude", at: Date(), delivery: "copy").displayLabel == "Command copied")
    }

    @Test func malformedHealthFailsVisibly() {
        let health = ReviewHealth.from(RedpenCommandResult(succeeded: false, detail: "CLI not installed", output: ""))
        #expect(health.needsAttention)
        #expect(health.details == ["CLI not installed"])
    }
}

extension BoundedReviewTests {
    @Test func windowsLineEndingsKeepTheFrontmatter() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let file = root.appendingPathComponent("report.md")
        try "---\r\nbranch: feat\r\n---\r\nHigh [claude] — a.swift:1 — breaks\r\n".write(to: file, atomically: true, encoding: .utf8)
        let text = try #require(ReviewFile.text(at: file))
        #expect(Frontmatter.parse(text)["branch"] == "feat")
        #expect(!text.contains("\r"))
    }
}
