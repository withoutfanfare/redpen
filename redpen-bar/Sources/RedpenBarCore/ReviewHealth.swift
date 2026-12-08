import Foundation

/// The CLI owns service/configuration readiness; the menu presents its bounded,
/// read-only health response rather than independently guessing installation state.
public struct ReviewHealth: Codable, Equatable, Sendable {
    public let status: String
    public let summary: String
    public let details: [String]
    public var needsAttention: Bool { ["setup_incomplete", "intervention_required", "unavailable"].contains(status) }

    public init(status: String, summary: String, details: [String]) {
        self.status = status; self.summary = summary; self.details = details
    }

    public static func from(_ result: RedpenCommandResult) -> ReviewHealth {
        if let data = result.output.data(using: .utf8),
           let health = try? JSONDecoder().decode(ReviewHealth.self, from: data),
           ["setup_incomplete", "ready_idle", "queued", "reviewing", "intervention_required"].contains(health.status) {
            return health
        }
        return ReviewHealth(status: "unavailable", summary: "Health check unavailable",
                            details: [result.conciseOutput ?? result.detail])
    }
}
