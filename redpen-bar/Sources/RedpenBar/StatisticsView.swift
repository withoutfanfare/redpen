import AppKit
import SwiftUI

@MainActor
enum StatisticsWindow {
    private static var window: NSWindow?

    @discardableResult
    static func show(store: ReviewStore) -> NSWindow {
        let window = self.window ?? NSWindow()
        if !window.isVisible {
            let hosting = NSHostingController(rootView: StatisticsView(store: store))
            // Match the Settings window: AppKit owns the frame of this accessory app.
            hosting.sizingOptions = []
            window.contentViewController = hosting
            window.title = "RedPen Statistics"
            window.styleMask = [.titled, .closable, .resizable, .miniaturizable]
            window.isReleasedWhenClosed = false
            if self.window == nil {
                window.contentMinSize = NSSize(width: 540, height: 390)
                window.setContentSize(NSSize(width: 680, height: 580))
                window.center()
                self.window = window
            }
        }
        if window.isMiniaturized { window.deminiaturize(nil) }
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        return window
    }
}

struct StatisticsView: View {
    let store: ReviewStore
    @State private var days = 7
    @State private var refreshCount = 0
    @State private var project: String?
    @State private var confirmedOnly = false
    @State private var statistics: ReviewStatistics?
    @State private var loadError: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: Space.l) {
                Picker("Period", selection: $days) {
                    Text("7 days").tag(7)
                    Text("30 days").tag(30)
                }
                .pickerStyle(.segmented).labelsHidden().fixedSize()
                if let statistics {
                    Picker("Project", selection: $project) {
                        Text("All projects").tag(String?.none)
                        ForEach(statistics.projects.compactMap(\.project), id: \.self) { name in
                            Text(verbatim: name).tag(Optional(name))
                        }
                    }
                }
                Spacer()
                Button { refreshCount += 1 } label: { Image(systemName: "arrow.clockwise") }
                    .accessibilityLabel("Refresh statistics").help("Refresh statistics")
            }
            .padding(Space.xl)
            Divider()
            if let statistics, statistics.days == days {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: Space.xl) {
                        overview(statistics.summary(for: project))
                        let rows = statistics.reviews(for: project, confirmedOnly: confirmedOnly)
                        HStack {
                            Text("Reviews").font(.headline)
                            Spacer()
                            Toggle("With confirmed findings", isOn: $confirmedOnly)
                        }
                        if rows.isEmpty {
                            Text(confirmedOnly ? "No reviews with confirmed findings in this period."
                                 : "No reviews or feedback recorded in these \(days) days.").foregroundStyle(.secondary)
                        }
                        // Older records can have neither a report name nor a unique timestamp.
                        ForEach(rows.indices, id: \.self) { index in
                            review(rows[index])
                            Divider()
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(Space.xl)
                }
            } else if let loadError {
                ContentUnavailableView("Statistics unavailable", systemImage: "chart.bar",
                                       description: Text(verbatim: loadError))
            } else {
                ProgressView("Loading statistics…").frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .task(id: [days, refreshCount]) {
            let requestedDays = days
            loadError = nil
            do {
                let result = try await store.statistics(days: requestedDays)
                guard !Task.isCancelled else { return }
                if let project, !result.projects.contains(where: { $0.project == project }) { self.project = nil }
                statistics = result
            } catch {
                guard !Task.isCancelled else { return }
                statistics = nil
                loadError = error.localizedDescription
            }
        }
    }

    @ViewBuilder
    private func overview(_ summary: ReviewStatistics.Summary) -> some View {
        VStack(alignment: .leading, spacing: Space.m) {
            Text("Queue now").font(.headline)
            Text("\(summary.running) running · \(summary.ready) ready · \(summary.deferred) cooling down")
                .monospacedDigit()
            if let oldest = summary.oldestReadyAt {
                Text("Oldest ready since \(fullTime(oldest))").foregroundStyle(.secondary)
            }
            if let next = summary.nextEligibleAt {
                Text("Next eligible from \(fullTime(next))").foregroundStyle(.secondary)
            }
        }
        Divider()
        VStack(alignment: .leading, spacing: Space.m) {
            Text("Last \(days) days").font(.headline)
            LabeledContent("Completed reviews", value: String(summary.completed))
            LabeledContent("Median queue wait", value: sample(summary.queueWaitMedianSecs, count: summary.queueWaitSamples, total: summary.completed))
            LabeledContent("Median review time", value: sample(summary.durationMedianSecs, count: summary.durationSamples, total: summary.completed))
            Divider()
            if summary.feedback.reviewed > 0 {
                LabeledContent("Feedback entries", value: String(summary.feedback.reviewed))
                Text(verbatim: summary.feedback.breakdown).foregroundStyle(.secondary)
            } else {
                Text("No findings have recorded feedback for this period.").foregroundStyle(.secondary)
            }
        }
        Divider()
    }

    private func review(_ row: ReviewStatistics.Row) -> some View {
        VStack(alignment: .leading, spacing: Space.xs) {
            HStack(alignment: .firstTextBaseline) {
                Text(verbatim: [row.project, row.branch].filter { !$0.isEmpty }.joined(separator: " · "))
                    .font(.body.weight(.medium)).textSelection(.enabled)
                Spacer(minLength: Space.m)
                Text(row.outcomeText).foregroundStyle(.secondary)
            }
            if let completed = row.completedAt {
                Text("Completed \(fullTime(completed))").foregroundStyle(.secondary)
            } else if let date = row.feedbackAt {
                Text("Feedback recorded \(fullTime(date)) · Completion time unknown").foregroundStyle(.secondary)
            }
            if let report = row.report {
                Text(verbatim: report).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
            }
            Text("Queue wait \(duration(row.queueWaitSecs))   ·   Review time \(duration(row.durationSecs))")
            Text(verbatim: row.findingsText)
            Text(verbatim: row.feedback.map { "Feedback · " + $0.breakdown } ?? "No recorded feedback")
                .foregroundStyle(.secondary)
        }
        .font(.callout)
        .help(row.report ?? "Report name unavailable")
        .accessibilityElement(children: .combine)
    }

    private func sample(_ seconds: Double?, count: Int, total: Int) -> String {
        "\(duration(seconds)) (\(count) of \(total) reviews)"
    }

    private func duration(_ seconds: Double?) -> String {
        guard let seconds else { return "Unknown" }
        return Duration.seconds(seconds).formatted(.units(allowed: [.days, .hours, .minutes, .seconds],
                                                          width: .abbreviated, maximumUnitCount: 2))
    }
}
