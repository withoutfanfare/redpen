import Foundation

public struct ReviewPaths: Equatable, Sendable {
    public let reportDir: URL
    public let implementedDir: URL
    public let queueDir: URL

    public static func == (lhs: Self, rhs: Self) -> Bool {
        // Foundation can add a trailing slash once a previously missing folder exists.
        lhs.reportDir.path == rhs.reportDir.path && lhs.queueDir.path == rhs.queueDir.path
    }

    public init(reportDir: URL, queueDir: URL) {
        self.reportDir = reportDir
        self.implementedDir = reportDir.appendingPathComponent("implemented")
        self.queueDir = queueDir
    }
}

public enum ReviewConfig {
    /// The config.sh the app and the CLI share. `REVIEW_CONFIG` in the
    /// environment wins (as it does for the CLI), so the app can be pointed at
    /// disposable state; otherwise the standard per-user location.
    public static func configURL(environment: [String: String] = ProcessInfo.processInfo.environment,
                                 home: URL) -> URL {
        if let override = environment["REVIEW_CONFIG"], !override.isEmpty {
            return URL(fileURLWithPath: override)
        }
        return home.appendingPathComponent("RedPenReviewQueue/config.sh")
    }

    public static func resolve(configPath: URL, home: URL) -> ReviewPaths {
        var report = home.appendingPathComponent("RedPenReviewQueue/reviews")
        var queue = home.appendingPathComponent("RedPenReviewQueue")
        if let text = try? String(contentsOf: configPath, encoding: .utf8) {
            if let v = value(for: "REVIEW_REPORT_DIR", in: text, home: home) { report = v }
            if let v = value(for: "REVIEW_QUEUE_DIR", in: text, home: home) { queue = v }
        }
        return ReviewPaths(reportDir: report, queueDir: queue)
    }

    private static func value(for key: String, in text: String, home: URL) -> URL? {
        ConfigParse.value(for: key, in: text, home: home).map { URL(fileURLWithPath: $0) }
    }
}
