import Foundation

public enum ReviewScanner {
    public static func scan(paths: ReviewPaths, now: Date, unreadable: (URL) -> Void = { _ in }) -> [Review] {
        var out = waiting(in: paths.reportDir, now: now, unreadable: unreadable)
        out += mds(in: paths.implementedDir)
            .map { Review.from(url: $0.url, stage: .implemented, now: now, text: $0.text) }
        out += mds(in: paths.queueDir.appendingPathComponent("inbox"))
            .map { Review.from(url: $0.url, stage: .queued, now: now, text: $0.text) }
        out += mds(in: paths.queueDir.appendingPathComponent("processing"))
            .filter { !isScratch($0.url.lastPathComponent) }
            .map { Review.from(url: $0.url, stage: .inProgress, now: now, text: $0.text) }
        out += mds(in: paths.queueDir.appendingPathComponent("failed"))
            .filter { !isScratch($0.url.lastPathComponent) }
            .map { Review.from(url: $0.url, stage: .failed, now: now, text: $0.text) }
        out += mds(in: paths.queueDir.appendingPathComponent("deferred"))
            .map { Review.from(url: $0.url, stage: .deferred, now: now, text: $0.text) }
        for directory in [paths.reportDir.appendingPathComponent("expired"),
                          paths.reportDir.appendingPathComponent("superseded"),
                          paths.queueDir.appendingPathComponent("dismissed")] {
            out += mds(in: directory).map { Review.from(url: $0.url, stage: .implemented, now: now, text: $0.text) }
        }
        return out
    }

    public static func waiting(in directory: URL, now: Date, unreadable: (URL) -> Void = { _ in }) -> [Review] {
        mds(in: directory, unreadable: unreadable).map {
            Review.from(url: $0.url, stage: .waitingForYou, now: now, text: $0.text)
        }
    }

    public static func signals(paths: ReviewPaths, reviews: [Review], now: Date, staleDays: Int = 7) -> ReviewSignals {
        let failedCount = reviews.filter { $0.stage == .failed }.count
        let hookErrorCount = nonEmptyLineCount(paths.queueDir.appendingPathComponent("logs/hook-errors.log"))
        let lastSuccess = lastSuccessDate(paths.queueDir.appendingPathComponent("logs/last-success"))
        let stale = lastSuccess.map { now.timeIntervalSince($0) > Double(staleDays * 86_400) } ?? false
        let latest = reviews.filter { $0.stage == .implemented || $0.stage == .waitingForYou }
            .max { ($0.created ?? .distantPast) < ($1.created ?? .distantPast) }
        return ReviewSignals(failedCount: failedCount, hookErrorCount: hookErrorCount,
                             staleLastSuccess: stale, lastCleanReview: latest?.clean == true ? latest : nil)
    }

    private static func isScratch(_ name: String) -> Bool {
        name.hasSuffix("-routine.md") || name.hasSuffix("-opus.md") || name.hasSuffix("-synthesis.md")
    }

    /// Each readable report with its text, read once: the scan runs on every
    /// click, and a second read per file doubled its cost.
    private static func mds(in dir: URL, unreadable: (URL) -> Void = { _ in }) -> [(url: URL, text: String)] {
        let fm = FileManager.default
        guard let items = try? fm.contentsOfDirectory(
            at: dir, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) else { unreadable(dir); return [] }
        return items.filter { $0.pathExtension == "md" }
            .compactMap { url in
                guard let text = ReviewFile.text(at: url) else { unreadable(url); return nil }
                return (url, text)
            }
    }

    private static func nonEmptyLineCount(_ url: URL) -> Int {
        guard let text = ReviewFile.text(at: url) else { return 0 }
        return text.split(whereSeparator: \.isNewline).count
    }

    private static func lastSuccessDate(_ url: URL) -> Date? {
        guard let text = ReviewFile.text(at: url)?
                .trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return nil }
        return ISO8601DateFormatter().date(from: text)
    }
}

public struct ReviewSignals: Equatable, Sendable {
    public let failedCount: Int
    public let hookErrorCount: Int
    public let staleLastSuccess: Bool
    public let lastCleanReview: Review?

    public init(failedCount: Int = 0, hookErrorCount: Int = 0,
                staleLastSuccess: Bool = false, lastCleanReview: Review? = nil) {
        self.failedCount = failedCount
        self.hookErrorCount = hookErrorCount
        self.staleLastSuccess = staleLastSuccess
        self.lastCleanReview = lastCleanReview
    }

    public var hasWarning: Bool { failedCount > 0 || hookErrorCount > 0 || staleLastSuccess }
}
