import Foundation

public struct ProjectGroup: Identifiable, Equatable {
    public let id: String
    public let project: String
    public let reviews: [Review]

    /// Summed high/medium finding counts across the group's reviews, for the
    /// header row's chips.
    public var rollup: (high: Int, medium: Int) {
        reviews.reduce(into: (high: 0, medium: 0)) { acc, r in
            guard let f = r.findings else { return }
            acc.high += f.high
            acc.medium += f.medium
        }
    }
}

public enum ReviewGrouping {
    public static func byProject(_ reviews: [Review]) -> [ProjectGroup] {
        let byKey = Dictionary(grouping: reviews, by: { $0.project })
        // Reviews within a group are newest-first; groups are ordered by their
        // newest review (so the group first here is the most recently active),
        // with the project key as a stable tie-break.
        return byKey.map { key, value in
            let sorted = value.sorted {
                ($0.created ?? .distantPast) > ($1.created ?? .distantPast)
            }
            return ProjectGroup(id: key, project: key, reviews: sorted)
        }.sorted { a, b in
            let ac = a.reviews.first?.created ?? .distantPast
            let bc = b.reviews.first?.created ?? .distantPast
            if ac != bc { return ac > bc }
            return a.project < b.project
        }
    }

    /// Whether any unsent waiting reviews can be safely consolidated without
    /// crossing a branch, worktree or captured identity boundary. Missing legacy
    /// worktree metadata and an empty value describe the same checkout bucket.
    public static func canConsolidate(_ reviews: [Review], sentPaths: Set<String>) -> Bool {
        struct Bucket: Hashable {
            let branch: String
            let worktree: String
            let repoIdentity: String
            let capturedHead: String
        }

        var counts: [Bucket: Int] = [:]
        for review in reviews
        where review.stage == .waitingForYou && !review.clean && review.verificationAttention == nil
            && !sentPaths.contains(review.url.path) {
            let bucket = Bucket(branch: review.branch, worktree: review.worktree ?? "",
                                repoIdentity: review.repoIdentity ?? "", capturedHead: review.capturedHead ?? "")
            counts[bucket, default: 0] += 1
            if counts[bucket] == 2 { return true }
        }
        return false
    }
}
