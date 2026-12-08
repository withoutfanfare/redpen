import Testing
import Foundation
@testable import RedpenBarCore

struct ReviewTests {
    private func write(_ s: String, _ name: String) -> URL {
        let dir = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent(UUID().uuidString)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let u = dir.appendingPathComponent(name)
        try? s.write(to: u, atomically: true, encoding: .utf8)
        return u
    }

    @Test func fromFrontmatter() {
        let u = write("""
        ---
        repo: example-app
        branch: test-redpen
        created: 2026-07-03T06:17:20Z
        high_stakes: false
        findings_high: 3
        findings_medium: 2
        findings_low: 0
        ---
        """, "example-app-test-redpen-20260703-071720.md")
        let r = Review.from(url: u, stage: .waitingForYou, now: Date())
        #expect(r.project == "example-app")
        #expect(r.branch == "test-redpen")
        #expect(r.findings == FindingCounts(high: 3, medium: 2, low: 0))
        #expect(!r.highStakes)
        #expect(r.stage == .waitingForYou)
    }

    @Test func slugFallbackWhenNoFrontmatter() {
        let u = write("no header\n", "myproj-develop-20260701-090000.md")
        let r = Review.from(url: u, stage: .queued, now: Date())
        #expect(r.findings == nil)
        #expect(r.project == "myproj")
        #expect(r.created != nil)
    }

    @Test func slugFallbackHyphenatedRepo() {
        let u = write("no header\n", "redpen-bar-main-20260703-071720.md")
        let r = Review.from(url: u, stage: .queued, now: Date())
        #expect(r.project == "redpen-bar")
        #expect(r.created != nil)
    }

    @Test func partialFindingsBlockYieldsNil() {
        let u = write("""
        ---
        findings_high: 3
        ---
        """, "proj-branch-20260703-071720.md")
        let r = Review.from(url: u, stage: .queued, now: Date())
        #expect(r.findings == nil)
    }

    @Test func cwdPrefersWorktreeThenRepo() {
        let withWorktree = Review(id: "1", project: "/repo", branch: "b", created: nil,
                                  findings: nil, highStakes: false,
                                  url: URL(fileURLWithPath: "/x.md"), stage: .waitingForYou,
                                  worktree: "/wt")
        #expect(withWorktree.cwd == "/wt")

        let noWorktree = Review(id: "2", project: "/repo", branch: "b", created: nil,
                                findings: nil, highStakes: false,
                                url: URL(fileURLWithPath: "/x.md"), stage: .waitingForYou)
        #expect(noWorktree.cwd == "/repo")
    }

    @Test func resolvedCwdFallsBackToSiblingWorktreeWhenRepoIsStale() throws {
        let root = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent(UUID().uuidString)
        let repo = root.appendingPathComponent("example-app")
        let worktree = root.appendingPathComponent("example-app-worktrees/feature-x")
        try FileManager.default.createDirectory(at: worktree, withIntermediateDirectories: true)

        let review = Review(id: "1", project: repo.path, branch: "feature-x", created: nil,
                            findings: nil, highStakes: false,
                            url: URL(fileURLWithPath: "/x.md"), stage: .waitingForYou)
        #expect(review.resolvedCwd() == worktree.path)
    }

    @Test func runnerErrorReadsReasonUnderHeading() {
        let body = """
        ---
        repo: example-app
        ---

        ## Runner error
        routine review failed (exit=124) — see run-routine.log
        """
        #expect(Review.runnerError(inBody: body) == "routine review failed (exit=124) — see run-routine.log")
    }

    @Test func runnerErrorSkipsEntryMetadataFromCurrentEngine() {
        let body = """
        ## Runner error
        Entry: captured-job.md
        routine review failed (exit=124)
        diagnostic: /queue/failed/captured-job.log
        """
        #expect(Review.runnerError(inBody: body) == "routine review failed (exit=124)")
    }

    @Test func headlineIsFirstFindingTitle() {
        let body = """
        Risk: medium — touches uploads
        Medium [both] — app/Trade.php:280 — Cleanup ignores the result — and deletes anyway
          Failure: something
        Low [claude] — app/Other.php:1 — Minor thing
        """
        #expect(Review.headline(inBody: body) == "Cleanup ignores the result — and deletes anyway")
        #expect(Review.headline(inBody: "## Critical findings requiring reproduction\nNone.") == nil)
    }

    @Test func daysWaitingCountsWholeDays() {
        let now = Date()
        let r = Review(id: "x", project: "p", branch: "b", created: now.addingTimeInterval(-8.5 * 86_400),
                       findings: nil, highStakes: false, url: URL(fileURLWithPath: "/x"), stage: .waitingForYou)
        #expect(r.daysWaiting(now: now) == 8)
    }

    @Test func runnerErrorNilWhenNoHeading() {
        #expect(Review.runnerError(inBody: "just a normal report\nwith findings") == nil)
    }

    @Test func failureReasonOnlyForFailedStage() {
        let u = write("## Runner error\nroutine review missing valid VERDICT line\n",
                      "proj-develop-20260710-113652.md")
        let failed = Review.from(url: u, stage: .failed, now: Date())
        #expect(failed.failureReason == "routine review missing valid VERDICT line")
        let queued = Review.from(url: u, stage: .queued, now: Date())
        #expect(queued.failureReason == nil)
    }
}

extension ReviewTests {
    @Test func verifierAttentionUsesTheEngineDecisionIncludingOlderReports() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("review.md")
        func read(_ metadata: String, _ body: String) throws -> Review {
            try "---\n\(metadata)\n---\n\(body)".write(to: file, atomically: true, encoding: .utf8)
            return Review.from(url: file, stage: .waitingForYou, now: Date())
        }

        let dropped = "## Dropped by verification\n- App.swift:2 — the guard already covers this case."
        let low = "Low [routine] — App.swift:4 — Rename a label\n"
        for remaining in ["", low] {
            let review = try read("verification: completed\nwaiting_reason: disputed_high", remaining + dropped)
            #expect(review.verificationAttention == .disputedHigh)
            #expect(review.decisionText == dropped)
        }
        let oldReason = "Verification dropped a high-severity finding, so this review is waiting for you rather than archived. Check the dropped list below."
        let old = try read("verification: completed", oldReason + "\n" + low)
        #expect(old.verificationAttention == .disputedHigh)
        #expect(old.decisionText?.hasPrefix(oldReason) == true)
        #expect(try read("verification: failed", low).verificationAttention == .unchecked)
        #expect(try read("verification: skipped", low).verificationAttention == .unchecked)
        #expect(try read("verification: completed", low + dropped).verificationAttention == nil)
        #expect(try read("repo: legacy", low).verificationAttention == nil)
    }
}
