import AppKit
import Testing
import RedpenBarCore
@testable import RedpenBar

@MainActor
struct StatisticsTests {
    private func result(days: Int) -> RedpenCommandResult {
        let feedback = #"{"reviewed":3,"confirmed":1,"invalid":1,"intentional":0,"noise":1}"#
        let summary = """
        "completed":2,"running":1,"ready":2,"deferred":3,"queue_wait_median_secs":0,
        "queue_wait_samples":1,"duration_samples":0,"next_eligible_at":"2026-11-29T12:45:00Z","feedback":\(feedback)
        """
        let json = """
        {"days":\(days),"all":{\(summary)},"projects":[{"project":"redpen",\(summary)}],
        "reviews":[{"project":"redpen","branch":"develop","report":"example-\(days).md","outcome":"findings",
        "feedback_at":"2026-11-29T11:00:00Z","feedback":\(feedback),"findings_high":1,"findings_medium":0,"findings_low":2},
        {"project":"redpen","branch":"old"},{"project":"another","branch":"develop","outcome":"clean"}]}
        """
        return RedpenCommandResult(succeeded: true, detail: "", output: json)
    }

    @Test func projectAndConfirmedFiltersPreserveUnknownsAndSummaryTotals() async throws {
        let fixture = try StoreFixture()
        defer { fixture.remove() }
        let response = result(days: 30)
        let store = ReviewStore(home: fixture.home, configPath: fixture.config, runCommand: { arguments in
            #expect(arguments == ["stats", "--json", "--days", "30"])
            return response
        })
        let stats = try await store.statistics(days: 30)
        #expect(stats.all.nextEligibleAt != nil)
        #expect(stats.all.durationMedianSecs == nil)
        #expect(stats.all.queueWaitMedianSecs == 0)
        #expect(stats.summary(for: "redpen").completed == 2)
        let project = stats.reviews(for: "redpen", confirmedOnly: false)
        #expect(project.count == 2)
        let legacy = try #require(project.last)
        #expect(legacy.feedback == nil)
        #expect(legacy.outcomeText == "Outcome unknown")
        #expect(legacy.findingsText == "Findings unknown")
        let confirmed = stats.reviews(for: "redpen", confirmedOnly: true)
        #expect(confirmed.map(\.report) == ["example-30.md"])
        #expect(confirmed.first?.feedback?.breakdown == "1 confirmed · 1 invalid · 0 intentional · 1 noise")
        #expect(confirmed.first?.completedAt == nil)
        #expect(confirmed.first?.feedbackAt != nil)
    }

    @Test func unreadableAndWrongPeriodStatisticsDoNotDisplayZeroTotals() {
        let bad = RedpenCommandResult(succeeded: true, detail: "", output: "{}")
        #expect(throws: ReviewStatistics.LoadError.self) { try ReviewStatistics.decode(bad, days: 7) }
        #expect(throws: ReviewStatistics.LoadError.self) { try ReviewStatistics.decode(result(days: 30), days: 7) }
    }

    @Test func statisticsWindowOpensAndRendersTheCLIResponse() async throws {
        _ = NSApplication.shared
        let fixture = try StoreFixture()
        defer { fixture.remove() }
        let week = result(days: 7)
        let month = result(days: 30)
        let store = ReviewStore(home: fixture.home, configPath: fixture.config, runCommand: { arguments in
            #expect([["stats", "--json", "--days", "7"], ["stats", "--json", "--days", "30"]].contains(arguments))
            return arguments.last == "7" ? week : month
        })
        let window = StatisticsWindow.show(store: store)
        defer { window.close() }
        #expect(window.isVisible)
        #expect(window.contentLayoutRect.width >= 540)
        let content = try #require(window.contentView)
        func shows(_ report: String) -> Bool {
            descendants(of: content).contains { $0.accessibilityValue() as? String == report }
        }
        #expect(await waitUntil { shows("example-7.md") })
        let picker = try #require(descendants(of: content).compactMap { $0 as? NSSegmentedControl }.first)
        picker.selectedSegment = 1
        picker.sendAction(picker.action, to: picker.target)
        #expect(await waitUntil { shows("example-30.md") })
    }

    private func descendants(of view: NSView) -> [NSView] {
        [view] + view.subviews.flatMap { descendants(of: $0) }
    }
}
