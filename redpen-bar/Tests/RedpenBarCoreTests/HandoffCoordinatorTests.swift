import Testing
import Foundation
@testable import RedpenBarCore

struct HandoffCoordinatorTests {
    private func review(_ path: String, worktree: String) -> Review {
        Review(id: path, project: "/repo", branch: "b", created: nil, findings: nil,
               highStakes: false, url: URL(fileURLWithPath: path),
               stage: .waitingForYou, worktree: worktree)
    }
    private var reviewA: Review { review("/reviews/a.md", worktree: "/wt/one") }
    private var reviewB: Review { review("/reviews/b.md", worktree: "/wt/two") }
    private let now = Date(timeIntervalSince1970: 1)

    private func run(_ reviews: [Review], existing: DispatchLog = DispatchLog(),
                     deliver: @escaping ([HandoffBatch]) -> [DeliveryConfirmation],
                     save: @escaping (DispatchLog) throws -> Void) async -> HandoffCoordinationResult {
        await HandoffCoordinator.run(reviews: reviews, existing: existing, backendID: "claude",
                               prefix: "claude -p", implementedDir: "/reviews/implemented",
                               now: now, validate: { _ in nil }, deliver: deliver, save: save)
    }

    @Test func failedDeliveryRecordsNothing() async {
        var saved: DispatchLog?
        let result = await run([reviewA],
                         deliver: { batches in batches.map { _ in .failed("clipboard failed") } },
                         save: { saved = $0 })
        #expect(result.status == .failed)
        #expect(result.deliveredPaths.isEmpty)
        #expect(result.failedPaths == [reviewA.url.path])
        #expect(saved == nil)
        #expect(result.log.records.isEmpty)
    }

    @Test func partialDeliveryRecordsOnlyConfirmedGroup() async {
        var saved: DispatchLog?
        let result = await run([reviewA, reviewB],
                         deliver: { batches in
                             batches.map { $0.cwd == "/wt/one" ? .opened("Terminal") : .failed("failed") }
                         },
                         save: { saved = $0 })
        #expect(result.status == .partial)
        #expect(Set(saved?.records.keys.map { $0 } ?? []) == [reviewA.url.path])
        #expect(result.deliveredPaths == [reviewA.url.path])
        #expect(result.recordedPaths == [reviewA.url.path])
        #expect(result.failedPaths == [reviewB.url.path])
        #expect(result.log.records[reviewA.url.path]?.backendID == "claude")
        #expect(result.log.records[reviewA.url.path]?.at == now)
    }

    @Test func saveFailureReportsDeliveredButUnrecorded() async {
        enum SaveFailure: Error { case failed }
        let result = await run([reviewA],
                         deliver: { batches in batches.map { _ in .copied } },
                         save: { _ in throw SaveFailure.failed })
        #expect(result.status == .deliveredButUnrecorded)
        #expect(result.deliveredPaths == [reviewA.url.path])
        #expect(result.recordedPaths.isEmpty)
        #expect(result.log.records.isEmpty)   // on-disk truth: nothing recorded
    }

    @Test func fullDeliveryRecordsEveryPathAfterDelivery() async {
        var order: [String] = []
        var saved: DispatchLog?
        let result = await run([reviewA, reviewB],
                         deliver: { batches in order.append("deliver"); return batches.map { _ in .opened("Terminal") } },
                         save: { order.append("save"); saved = $0 })
        #expect(result.status == .delivered)
        #expect(order == ["deliver", "save"])   // record only after delivery
        #expect(Set(saved?.records.keys.map { $0 } ?? []) == [reviewA.url.path, reviewB.url.path])
        #expect(result.recordedPaths.count == 2)
    }

    @Test func alreadyRecordedReviewsAreNeitherDeliveredNorSaved() async {
        var existing = DispatchLog()
        existing.add(path: reviewA.url.path, backendID: "claude", at: now)
        var delivered = false
        var saved = false
        let result = await run([reviewA], existing: existing,
                         deliver: { batches in delivered = true; return batches.map { _ in .opened("Terminal") } },
                         save: { _ in saved = true })
        #expect(result.status == .alreadyHandedOff)
        #expect(!delivered)
        #expect(!saved)
    }

    @Test func copiedReviewsCanBeHandedOffAgain() async {
        var existing = DispatchLog()
        existing.add(path: reviewA.url.path, backendID: "claude", at: now, delivery: "copy")
        var delivered = false
        let result = await run([reviewA], existing: existing,
                         deliver: { batches in delivered = true; return batches.map { _ in .opened("Terminal") } },
                         save: { _ in })
        #expect(result.status == .delivered)
        #expect(delivered)
    }

    @Test func degradedDeliveryStillCountsAsDelivered() async {
        var saved: DispatchLog?
        let result = await run([reviewA],
                         deliver: { batches in batches.map { _ in .fallbackCopy("Terminal") } },
                         save: { saved = $0 })
        #expect(result.status == .delivered)
        #expect(saved?.records[reviewA.url.path] != nil)
    }

    @Test func missingDeliveryResultsAreTreatedAsFailed() async {
        var saved: DispatchLog?
        let result = await run([reviewA, reviewB],
                         deliver: { _ in [.opened("Terminal")] },   // only one result for two batches
                         save: { saved = $0 })
        #expect(result.status == .partial)
        #expect(result.failedPaths == [reviewB.url.path])
        #expect(Set(saved?.records.keys.map { $0 } ?? []) == [reviewA.url.path])
    }
}
