import Foundation
import RedpenBarCore

struct ReviewStatistics: Decodable {
    struct Feedback: Decodable {
        let reviewed, confirmed, invalid, intentional, noise: Int

        var breakdown: String {
            "\(confirmed) confirmed · \(invalid) invalid · \(intentional) intentional · \(noise) noise"
        }
    }

    struct Summary: Decodable {
        let project: String?
        let completed, running, ready, deferred: Int
        let queueWaitMedianSecs, durationMedianSecs: Double?
        let queueWaitSamples, durationSamples: Int
        let oldestReadyAt, nextEligibleAt: Date?
        let feedback: Feedback
    }

    struct Row: Decodable {
        let report: String?
        let project, branch: String
        let completedAt, feedbackAt: Date?
        let queueWaitSecs, durationSecs: Double?
        let findingsHigh, findingsMedium, findingsLow: Int?
        let outcome: String?
        let feedback: Feedback?

        var outcomeText: String {
            switch outcome {
            case "clean": return "Clean"
            case "findings": return "Findings"
            case "needs_attention": return "Needs attention"
            default: return "Outcome unknown"
            }
        }

        var findingsText: String {
            guard let findingsHigh, let findingsMedium, let findingsLow else { return "Findings unknown" }
            return "\(findingsHigh) high · \(findingsMedium) medium · \(findingsLow) low"
        }
    }

    let days: Int
    let all: Summary
    let projects: [Summary]
    let reviews: [Row]

    func summary(for project: String?) -> Summary {
        projects.first { $0.project == project } ?? all
    }

    func reviews(for project: String?, confirmedOnly: Bool) -> [Row] {
        reviews.filter { row in
            (project == nil || row.project == project) && (!confirmedOnly || (row.feedback?.confirmed ?? 0) > 0)
        }
    }

    static func decode(_ result: RedpenCommandResult, days: Int) throws -> Self {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        decoder.dateDecodingStrategy = .iso8601
        guard result.succeeded else {
            throw LoadError(detail: result.conciseOutput ?? result.detail)
        }
        guard let statistics = try? decoder.decode(Self.self, from: Data(result.output.utf8)),
              statistics.days == days else {
            throw LoadError(detail: "RedPen returned unreadable statistics for this period.")
        }
        return statistics
    }

    struct LoadError: LocalizedError {
        let detail: String
        var errorDescription: String? { detail }
    }
}
