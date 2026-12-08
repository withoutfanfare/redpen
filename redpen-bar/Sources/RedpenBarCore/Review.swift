import Foundation

public enum Stage: String, CaseIterable, Sendable {
    case waitingForYou, inProgress, queued, deferred, failed, implemented
}

public struct FindingCounts: Equatable, Sendable {
    public let high: Int
    public let medium: Int
    public let low: Int
    public init(high: Int, medium: Int, low: Int) {
        self.high = high; self.medium = medium; self.low = low
    }
    public var isEmpty: Bool { high == 0 && medium == 0 && low == 0 }
}

public enum VerificationAttention: Equatable, Sendable {
    case disputedHigh, unchecked

    public var label: String {
        switch self {
        case .disputedHigh: return "Check a disputed high-severity finding"
        case .unchecked: return "Findings haven’t been double-checked"
        }
    }

    static let legacyDispute = "Verification dropped a high-severity finding, so this review is waiting for you rather than archived. Check the dropped list below."
}

public struct Review: Identifiable, Equatable, Sendable {
    public let id: String
    public let project: String
    public let branch: String
    public let created: Date?
    public let eligibleAfter: Date?
    public let findings: FindingCounts?
    public let highStakes: Bool
    public let clean: Bool
    public let url: URL
    public let stage: Stage
    public let worktree: String?
    public let withheldFiles: [String]
    public let routineReviewer: String?
    public let routineFallback: Bool
    public let securityReviewed: Bool
    public let disposition: String?
    public let repoIdentity: String?
    public let capturedHead: String?
    /// Capture saw no uncommitted work, so `capturedHead` holds everything reviewed.
    public let committedOnly: Bool
    /// The branch the review diffed against, e.g. `develop` from `origin/develop@<commit>`.
    public let baseBranch: String?
    /// The top-ranked finding's title, so a row says what the review is about.
    public let failureReason: String?
    public let headline: String?
    public let verificationAttention: VerificationAttention?

    public init(id: String, project: String, branch: String, created: Date?,
                findings: FindingCounts?, highStakes: Bool, clean: Bool = false,
                url: URL, stage: Stage,
                worktree: String? = nil, withheldFiles: [String] = [], routineReviewer: String? = nil,
                routineFallback: Bool = false, securityReviewed: Bool = false, disposition: String? = nil,
                repoIdentity: String? = nil, capturedHead: String? = nil, headline: String? = nil,
                verificationAttention: VerificationAttention? = nil, failureReason: String? = nil,
                eligibleAfter: Date? = nil, committedOnly: Bool = false, baseBranch: String? = nil) {
        self.id = id; self.project = project; self.branch = branch
        self.created = created; self.findings = findings; self.highStakes = highStakes; self.clean = clean
        self.url = url; self.stage = stage; self.worktree = worktree
        self.withheldFiles = withheldFiles; self.routineReviewer = routineReviewer
        self.routineFallback = routineFallback; self.securityReviewed = securityReviewed
        self.disposition = disposition
        self.repoIdentity = repoIdentity; self.capturedHead = capturedHead
        self.committedOnly = committedOnly; self.baseBranch = baseBranch
        self.failureReason = failureReason
        self.headline = headline
        self.verificationAttention = verificationAttention
        self.eligibleAfter = eligibleAfter
    }
}

public extension Review {
    static func from(url: URL, stage: Stage, now: Date, text: String? = nil) -> Review {
        let text = text ?? ReviewFile.text(at: url) ?? ""
        let fm = Frontmatter.parse(text)
        let slug = slugParts(url.deletingPathExtension().lastPathComponent)

        let project = fm["repo"] ?? slug.project
        let branch = fm["branch"] ?? slug.branch
        let created = fm["created"].flatMap(parseISO) ?? slug.created
        let highStakes = (fm["high_stakes"] ?? "false") == "true"
        let clean = fm["clean"] == "true" && !["findings_high", "findings_medium", "findings_low"].contains {
            (Int(fm[$0] ?? "0") ?? 0) > 0
        }
        let worktree = fm["worktree"]

        var findings: FindingCounts?
        if let h = fm["findings_high"], let m = fm["findings_medium"], let l = fm["findings_low"],
           let hi = Int(h), let me = Int(m), let lo = Int(l) {
            findings = FindingCounts(high: hi, medium: me, low: lo)
        }

        let attention: VerificationAttention?
        if fm["verification"] == "failed" || fm["verification"] == "skipped" {
            attention = .unchecked
        } else if fm["waiting_reason"] == "disputed_high" || (fm["waiting_reason"] == nil
                    && fm["verification"] == "completed" && text.components(separatedBy: "\n").contains(VerificationAttention.legacyDispute)) {
            attention = .disputedHigh
        } else {
            attention = nil
        }

        return Review(id: url.path, project: project, branch: branch, created: created,
                      findings: findings, highStakes: highStakes, clean: clean, url: url, stage: stage,
                      worktree: worktree,
                      withheldFiles: (fm["withheld_files"].flatMap { $0.data(using: .utf8) }
                        .flatMap { try? JSONDecoder().decode([String].self, from: $0) }) ?? [],
                      routineReviewer: fm["routine_reviewer"], routineFallback: fm["routine_fallback"] == "true",
                      securityReviewed: fm["security_review"] == "completed",
                      disposition: (fm["archive_reason"] == "clean" && !clean ? "archived" : fm["archive_reason"]) ?? (clean ? "clean" : stage == .implemented
                        ? (["expired", "superseded", "dismissed"].contains(url.deletingLastPathComponent().lastPathComponent)
                            ? url.deletingLastPathComponent().lastPathComponent : "archived") : nil),
                      repoIdentity: fm["repo_identity"].flatMap { $0.isEmpty ? nil : $0 },
                      capturedHead: fm["captured_head"].flatMap { $0.isEmpty ? nil : $0 },
                      headline: stage == .waitingForYou ? Review.headline(inBody: text) : nil,
                      verificationAttention: attention, failureReason: stage == .failed ? runnerError(inBody: text) : nil,
                      eligibleAfter: fm["eligible_after"].flatMap(Int.init).map { Date(timeIntervalSince1970: Double($0)) },
                      committedOnly: fm["committed_only"] == "true",
                      // Capture writes origin/<branch>@<commit>, or <branch>@<commit> for a repository with no origin.
                      baseBranch: fm["base"].flatMap { base in
                          guard let at = base.lastIndex(of: "@") else { return nil }
                          let ref = base[..<at]
                          return ref.hasPrefix("origin/") ? String(ref.dropFirst("origin/".count)) : (ref.isEmpty ? nil : String(ref))
                      })
    }

    /// Where an LLM should run to have the code in context: the linked worktree
    /// when present, else the repo path (both come from the review frontmatter;
    /// `project` holds the repo path). Mirrors redpen's own worktree-first choice.
    var cwd: String {
        if let worktree, !worktree.isEmpty { return worktree }
        return project
    }

    var cwdCandidates: [String] {
        unique(((worktree?.isEmpty == false) ? [worktree] : [project, inferredWorktreePath]).compactMap { $0 }.filter { !$0.isEmpty })
    }

    func resolvedCwd(fileManager: FileManager = .default) -> String {
        cwdCandidates.first { path in
            var isDir: ObjCBool = false
            return fileManager.fileExists(atPath: path, isDirectory: &isDir) && isDir.boolValue
        } ?? cwd
    }

    var previewText: String? { ReviewFile.text(at: url).map(Frontmatter.body) }

    /// The engine can keep a report even when the verifier omitted its dropped list.
    /// In that case start at the engine's explanation and retain the report for inspection.
    var decisionText: String? {
        guard verificationAttention == .disputedHigh, let body = previewText else { return nil }
        let lines = body.components(separatedBy: "\n")
        let start = lines.firstIndex { $0.trimmingCharacters(in: .whitespaces) == "## Dropped by verification" }
            ?? lines.firstIndex(of: VerificationAttention.legacyDispute) ?? 0
        return lines[start...].joined(separator: "\n")
    }

    /// Whole days since the review was written; nil when the date is unknown.
    func daysWaiting(now: Date = Date()) -> Int? {
        created.map { Int(now.timeIntervalSince($0) / 86_400) }
    }

    /// The title of the first finding line, which redpen writes as
    /// "Severity [reviewer] — path:line — title", highest severity first.
    static func headline(inBody text: String) -> String? {
        for line in text.split(separator: "\n") {
            guard ["Critical ", "High ", "Medium ", "Low "].contains(where: line.hasPrefix) else { continue }
            let parts = line.components(separatedBy: " — ")
            guard parts.count >= 3 else { continue }
            let title = parts.dropFirst(2).joined(separator: " — ").trimmingCharacters(in: .whitespaces)
            if !title.isEmpty { return title }
        }
        return nil
    }
}

public extension Review {
    /// Pure extraction of the runner-error line, split out so it can be unit
    /// tested without a file on disk.
    static func runnerError(inBody body: String) -> String? {
        let lines = body.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        guard let heading = lines.firstIndex(where: {
            $0.trimmingCharacters(in: .whitespaces) == "## Runner error"
        }) else { return nil }
        for line in lines[(heading + 1)...] {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if !trimmed.isEmpty && !trimmed.hasPrefix("Entry: ") { return trimmed }
        }
        return nil
    }
}

private func unique(_ values: [String]) -> [String] {
    var seen = Set<String>()
    return values.filter { seen.insert($0).inserted }
}

private extension Review {
    var inferredWorktreePath: String? {
        guard !project.isEmpty, !branch.isEmpty else { return nil }
        let repo = URL(fileURLWithPath: project)
        guard repo.pathComponents.count > 1 else { return nil }
        let parent = repo.deletingLastPathComponent()
        let worktreeRoot = parent.appendingPathComponent("\(repo.lastPathComponent)-worktrees")
        return worktreeRoot.appendingPathComponent(branch).path
    }
}

private func parseISO(_ s: String) -> Date? {
    let f = ISO8601DateFormatter()
    return f.date(from: s)
}

private func slugParts(_ name: String) -> (project: String, branch: String, created: Date?) {
    // <repo>-<branch>-<YYYYMMDD>-<HHMMSS>. Best-effort only — used when frontmatter
    // is absent (redpen always writes it, so this is for legacy/foreign files).
    // Anchors on the trailing timestamp and assumes a single-token branch: repo is
    // everything before the last three tokens. A multi-token branch can't be split
    // from the slug alone; the frontmatter 'repo' key is authoritative when present.
    let parts = name.split(separator: "-").map(String.init)
    guard parts.count >= 4,
          let time = parts.last, time.count == 6, Int(time) != nil,
          Int(parts[parts.count - 2]) != nil, parts[parts.count - 2].count == 8
    else { return (name, "", nil) }
    let date = parts[parts.count - 2]
    let project = parts[0..<(parts.count - 3)].joined(separator: "-")
    let f = DateFormatter(); f.dateFormat = "yyyyMMdd-HHmmss"
    f.timeZone = TimeZone(identifier: "UTC")
    return (project, "", f.date(from: "\(date)-\(time)"))
}
