import Testing
import Foundation
@testable import RedpenBarCore

struct ReviewGroupingTests {
    private func review(_ project: String, _ minutes: Int,
                        findings: FindingCounts? = nil) -> Review {
        Review(id: "\(project)-\(minutes)", project: project, branch: "b",
               created: Date(timeIntervalSince1970: TimeInterval(minutes * 60)),
               findings: findings, highStakes: false,
               url: URL(fileURLWithPath: "/tmp/\(project)-\(minutes).md"), stage: .waitingForYou)
    }

    private func consolidationReview(_ id: String, branch: String = "feature",
                                     worktree: String? = nil,
                                     stage: Stage = .waitingForYou,
                                     clean: Bool = false, repoIdentity: String? = nil, capturedHead: String? = nil) -> Review {
        Review(id: id, project: "/repo", branch: branch, created: nil, findings: nil,
               highStakes: false, clean: clean, url: URL(fileURLWithPath: id), stage: stage,
               worktree: worktree, repoIdentity: repoIdentity, capturedHead: capturedHead)
    }

    @Test func groupsOrderedByNewestReviewFirst() {
        // alpha's newest is minute 20, beta's is minute 10, so alpha sorts first
        // even though beta was passed first.
        let groups = ReviewGrouping.byProject([
            review("beta", 10), review("alpha", 5), review("alpha", 20),
        ])
        #expect(groups.map(\.project) == ["alpha", "beta"])
        #expect(groups[0].reviews.map(\.id) == ["alpha-20", "alpha-5"])
    }

    @Test func mostRecentlyActiveProjectSortsFirst() {
        // beta has the single most recent review, so its group leads.
        let groups = ReviewGrouping.byProject([
            review("alpha", 5), review("alpha", 30), review("beta", 40),
        ])
        #expect(groups.map(\.project) == ["beta", "alpha"])
    }

    @Test func rollupSumsHighAndMediumAcrossGroup() {
        let groups = ReviewGrouping.byProject([
            review("alpha", 5, findings: FindingCounts(high: 2, medium: 1, low: 9)),
            review("alpha", 20, findings: FindingCounts(high: 1, medium: 3, low: 0)),
            review("alpha", 10, findings: nil),
        ])
        #expect(groups.count == 1)
        #expect(groups[0].rollup.high == 3)
        #expect(groups[0].rollup.medium == 4)
    }

    @Test func consolidationNeedsTwoUnsentReviewsInTheSameCheckout() {
        let reviews = [
            consolidationReview("/reviews/a.md", worktree: "/worktrees/a"),
            consolidationReview("/reviews/b.md", worktree: "/worktrees/a"),
        ]

        #expect(ReviewGrouping.canConsolidate(reviews, sentPaths: []) == true)
        #expect(ReviewGrouping.canConsolidate(reviews, sentPaths: ["/reviews/a.md"]) == false)
        #expect(ReviewGrouping.canConsolidate(
            reviews + [consolidationReview("/reviews/c.md", worktree: "/worktrees/a")],
            sentPaths: ["/reviews/a.md"]
        ) == true)
    }

    @Test func consolidationDoesNotCrossBranchesOrWorktrees() {
        #expect(ReviewGrouping.canConsolidate([
            consolidationReview("/reviews/a.md", branch: "one", worktree: "/worktrees/a"),
            consolidationReview("/reviews/b.md", branch: "two", worktree: "/worktrees/a"),
        ], sentPaths: []) == false)

        #expect(ReviewGrouping.canConsolidate([
            consolidationReview("/reviews/a.md", worktree: "/worktrees/a"),
            consolidationReview("/reviews/b.md", worktree: "/worktrees/b"),
        ], sentPaths: []) == false)
    }

    @Test func consolidationKeepsRecordedRepositoryAndCommitBoundaries() {
        let original = consolidationReview("/reviews/a.md", repoIdentity: "1:2", capturedHead: "aaa")
        let same = consolidationReview("/reviews/b.md", repoIdentity: "1:2", capturedHead: "aaa")
        let replaced = consolidationReview("/reviews/c.md", repoIdentity: "1:3", capturedHead: "aaa")
        let advanced = consolidationReview("/reviews/d.md", repoIdentity: "1:2", capturedHead: "bbb")
        let legacy = consolidationReview("/reviews/e.md")
        #expect(ReviewGrouping.canConsolidate([original, same], sentPaths: []))
        #expect(!ReviewGrouping.canConsolidate([original, replaced], sentPaths: []))
        #expect(!ReviewGrouping.canConsolidate([original, advanced], sentPaths: []))
        #expect(!ReviewGrouping.canConsolidate([original, legacy], sentPaths: []))
    }

    @Test func consolidationTreatsMissingAndEmptyWorktreesAsTheSameCheckout() {
        let reviews = [
            consolidationReview("/reviews/a.md", worktree: nil),
            consolidationReview("/reviews/b.md", worktree: ""),
        ]

        #expect(ReviewGrouping.canConsolidate(reviews, sentPaths: []) == true)
    }

    @Test func consolidationIgnoresReviewsOutsideTheWaitingStage() {
        let reviews = [
            consolidationReview("/reviews/a.md"),
            consolidationReview("/reviews/b.md", stage: .implemented),
        ]

        #expect(ReviewGrouping.canConsolidate(reviews, sentPaths: []) == false)
    }

    @Test func consolidationIgnoresExplicitlyCleanReviews() {
        let reviews = [
            consolidationReview("/reviews/a.md"),
            consolidationReview("/reviews/b.md", clean: true),
        ]

        #expect(ReviewGrouping.canConsolidate(reviews, sentPaths: []) == false)
    }
}
