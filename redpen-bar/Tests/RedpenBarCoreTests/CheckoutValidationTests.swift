import Testing
import Foundation
import Darwin
@testable import RedpenBarCore

struct CheckoutValidationTests {
    @Test func stalledGitValidationTimesOut() throws {
        let stub = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: stub) }
        try "#!/bin/sh\nexec /bin/sleep 2\n".write(to: stub, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: stub.path)
        let start = ContinuousClock.now
        #expect(CheckoutValidation.git("/tmp", [], executable: stub, timeout: 0.1) == nil)
        #expect(start.duration(to: .now) < .seconds(1))
    }

    private struct Checkout {
        let root: URL
        let repo: URL

        init() throws {
            root = FileManager.default.temporaryDirectory.appendingPathComponent("redpen-checkout-\(UUID().uuidString)")
            repo = root.appendingPathComponent("repo")
            try FileManager.default.createDirectory(at: repo, withIntermediateDirectories: true)
            try initialise()
        }

        func initialise() throws {
            try git("init", "-b", "feature")
            try git("-c", "user.name=Test", "-c", "user.email=test@example.invalid", "commit", "--allow-empty", "-m", "Initial")
        }

        @discardableResult func git(_ arguments: String...) throws -> String { try git(arguments: arguments) }

        @discardableResult func git(arguments: [String]) throws -> String {
            let process = Process()
            let pipe = Pipe()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
            process.arguments = ["-C", repo.path] + arguments
            process.environment = ProcessInfo.processInfo.environment.filter { !$0.key.hasPrefix("GIT_") }
            process.standardOutput = pipe
            process.standardError = FileHandle.nullDevice
            try process.run()
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            #expect(process.terminationStatus == 0)
            return String(decoding: data, as: UTF8.self).trimmingCharacters(in: .newlines)
        }

        func review(branch: String = "feature", recorded: Bool = true, worktree: String? = nil, deviceShift: Int32 = 0,
                    extra: String = "") throws -> Review {
            var info = stat()
            let common = try git("rev-parse", "--path-format=absolute", "--git-common-dir")
            #expect(lstat(common, &info) == 0)
            let metadata = recorded ? "repo_identity: \(info.st_dev + deviceShift):\(info.st_ino)\ncaptured_head: \(try git("rev-parse", "HEAD"))\n" : ""
            let url = root.appendingPathComponent("review-\(UUID().uuidString).md")
            try "---\nrepo: \(repo.path)\nbranch: \(branch)\n\(worktree.map { "worktree: \($0)\n" } ?? "")\(metadata)\(extra)---\nFinding\n".write(to: url, atomically: true, encoding: .utf8)
            return Review.from(url: url, stage: .waitingForYou, now: Date())
        }

        func remove() { try? FileManager.default.removeItem(at: root) }
    }

    @Test func recordedRepositoryPassesOnItsBranch() throws {
        let checkout = try Checkout()
        defer { checkout.remove() }
        #expect(CheckoutValidation.failure(for: try checkout.review()) == nil)
    }

    @Test func restartRenumberedVolumeStillMatches() throws {
        // macOS gives volumes new device numbers on restart; the inode still
        // identifies the same repository.
        let checkout = try Checkout()
        defer { checkout.remove() }
        #expect(CheckoutValidation.failure(for: try checkout.review(deviceShift: 2)) == nil)
    }

    @Test func samePathSameBranchRepositoryReplacementIsRejected() throws {
        let checkout = try Checkout()
        defer { checkout.remove() }
        let review = try checkout.review()
        try FileManager.default.moveItem(at: checkout.repo, to: checkout.root.appendingPathComponent("original"))
        try FileManager.default.createDirectory(at: checkout.repo, withIntermediateDirectories: true)
        try checkout.initialise()
        #expect(CheckoutValidation.failure(for: review) != nil)
    }

    @Test func detachedCheckoutPassesOnlyAtItsCapturedCommit() throws {
        let checkout = try Checkout()
        defer { checkout.remove() }
        try checkout.git("checkout", "--detach")
        let review = try checkout.review(branch: "HEAD")
        #expect(CheckoutValidation.failure(for: review) == nil)
        #expect(CheckoutValidation.failure(for: try checkout.review(branch: "")) == nil)
        #expect(CheckoutValidation.captureFailure(for: review) == nil)
        try checkout.git("-c", "user.name=Test", "-c", "user.email=test@example.invalid", "commit", "--allow-empty", "-m", "Next")
        #expect(CheckoutValidation.failure(for: review) != nil)
        #expect(CheckoutValidation.captureFailure(for: review) != nil)
    }

    @Test func attachedBranchMayAdvanceOrBeMergedIntoItsBaseButOtherBranchesAreRejected() throws {
        let checkout = try Checkout()
        defer { checkout.remove() }
        let commit = ["-c", "user.name=Test", "-c", "user.email=test@example.invalid", "commit", "--allow-empty", "-m"]
        try checkout.git(arguments: commit + ["Reviewed"])
        let base = "base: origin/develop@\(String(repeating: "a", count: 40))\n"
        let review = try checkout.review(extra: "committed_only: true\n" + base)
        try checkout.git(arguments: commit + ["Next"])
        #expect(CheckoutValidation.failure(for: review) == nil)
        // A branch started from the reviewed one contains its commit but is not where it was merged.
        try checkout.git("switch", "-c", "stacked")
        #expect(CheckoutValidation.failure(for: review) != nil)
        // The base without the reviewed commit must not receive its findings.
        try checkout.git("checkout", "-b", "develop", "HEAD~2")
        #expect(CheckoutValidation.failure(for: review) != nil)
        // Once merged into the base, the findings apply there; recapture still needs the recorded branch.
        try checkout.git(arguments: ["-c", "user.name=Test", "-c", "user.email=test@example.invalid", "merge", "--no-ff", "-m", "Merge", "feature"])
        #expect(CheckoutValidation.failure(for: review) == nil)
        #expect(CheckoutValidation.captureFailure(for: review) != nil)
        // A detached HEAD has no branch to fix on, even at the merge.
        try checkout.git("checkout", "--detach")
        #expect(CheckoutValidation.failure(for: review) != nil)
        // Uncommitted work at capture is not in captured_head, so merging proves nothing.
        try checkout.git("checkout", "develop")
        let dirty = CheckoutValidation.failure(for: try checkout.review(extra: "committed_only: false\n" + base))
        #expect(dirty?.contains("capture a new review") == true && dirty?.contains("merge") == false)
        // Recapture is the action that failed, so its refusal must not suggest it again.
        try checkout.git("checkout", "stacked")
        let recapture = CheckoutValidation.captureFailure(for: review)
        #expect(recapture?.contains("capture a new review") == false && recapture?.contains("before capturing again") == true)
        #expect(CheckoutValidation.failure(for: review)?.contains("check out develop there") == true)
        try checkout.git("checkout", "develop")
        // A repository with no origin records a bare base; branch names may repeat @.
        let sha = String(repeating: "a", count: 40)
        #expect(try checkout.review(extra: "base: develop@\(sha)\n").baseBranch == "develop")
        #expect(try checkout.review(extra: "base: origin/release@@next@\(sha)\n").baseBranch == "release@@next")
        #expect(try checkout.review(extra: "base: unknown\n").baseBranch == nil)
    }

    @Test func refusalOffersOnlyStepsThatCanClearIt() throws {
        let checkout = try Checkout()
        defer { checkout.remove() }
        let commit = ["-c", "user.name=Test", "-c", "user.email=test@example.invalid", "commit", "--allow-empty", "-m"]
        try checkout.git("branch", "develop")
        try checkout.git(arguments: commit + ["Reviewed"])
        let extra = "committed_only: true\nbase: origin/develop@\(String(repeating: "a", count: 40))\n"
        let review = try checkout.review(extra: extra)
        let onBase = try checkout.review(branch: "develop", extra: extra)
        let plain = { (message: String?) in
            message?.contains("Restore that branch, or capture a new review") == true && message?.contains("merge") == false
        }
        // The reviewed branch still holds the commit, so merging it would work.
        try checkout.git("switch", "develop")
        // A squash-merged branch still holds the commit, so the advice is conditional.
        #expect(CheckoutValidation.failure(for: review)?.contains("if it is not merged yet, merge it into develop and check out develop there") == true)
        // A deleted base has nothing to merge into.
        try checkout.git("switch", "-c", "spare")
        try checkout.git("branch", "-D", "develop")
        #expect(plain(CheckoutValidation.failure(for: review)))
        // A base already holding the commit only needs checking out.
        try checkout.git("switch", "-c", "other")
        try checkout.git("branch", "-f", "develop", "feature")
        let contained = CheckoutValidation.failure(for: review)
        #expect(contained?.contains("check out develop there") == true && contained?.contains("merge") == false)
        // A branch is never merged into itself.
        #expect(plain(CheckoutValidation.failure(for: onBase)))
        // Rebased: neither branch holds the reviewed commit any more.
        try checkout.git("branch", "-f", "develop", "other")
        try checkout.git("branch", "-f", "feature", "other")
        #expect(plain(CheckoutValidation.failure(for: review)))
        // Squash-merged and deleted: nothing is left to merge.
        try checkout.git("branch", "-D", "feature")
        #expect(plain(CheckoutValidation.failure(for: review)))
        let noHead = try checkout.review(recorded: false, extra: extra + "repo_identity: \(review.repoIdentity ?? "")\n")
        #expect(plain(CheckoutValidation.failure(for: noHead)))
    }

    @Test func refusalDoesNotOfferABaseAnotherWorktreeHolds() throws {
        let checkout = try Checkout()
        defer { checkout.remove() }
        let commit = ["-c", "user.name=Test", "-c", "user.email=test@example.invalid", "commit", "--allow-empty", "-m"]
        try checkout.git(arguments: commit + ["Reviewed"])
        let review = try checkout.review(extra: "committed_only: true\nbase: origin/develop@\(String(repeating: "a", count: 40))\n")
        try checkout.git("switch", "-c", "other")
        try checkout.git("branch", "develop", "feature")
        #expect(CheckoutValidation.failure(for: review)?.contains("check out develop there") == true)
        // Git refuses to check out develop here while the linked worktree holds it.
        try checkout.git("worktree", "add", checkout.root.appendingPathComponent("linked").path, "develop")
        let message = CheckoutValidation.failure(for: review)
        #expect(message?.contains("Restore that branch, or capture a new review") == true && message?.contains("develop") == false)
    }

    @Test func refusalDoesNotOfferABaseAPausedRebaseHolds() throws {
        let checkout = try Checkout()
        defer { checkout.remove() }
        try checkout.git("-c", "user.name=Test", "-c", "user.email=test@example.invalid", "commit", "--allow-empty", "-m", "Reviewed")
        let review = try checkout.review(extra: "committed_only: true\nbase: origin/develop@\(String(repeating: "a", count: 40))\n")
        try checkout.git("switch", "-c", "other")
        try checkout.git("branch", "develop", "feature")
        let linked = checkout.root.appendingPathComponent("linked")
        try checkout.git("worktree", "add", linked.path, "develop")
        // A break stops the rebase at once; Git then lists the worktree as detached yet still reserves develop.
        try checkout.git("-C", linked.path, "-c", "sequence.editor=printf 'break\\n' >", "rebase", "-i", "other")
        let message = CheckoutValidation.failure(for: review)
        #expect(message?.contains("Restore that branch, or capture a new review") == true && message?.contains("develop") == false)
    }

    @Test func sameNamedTagDoesNotHideTheBranch() throws {
        // git symbolic-ref --short prints heads/feature once a feature tag exists.
        let checkout = try Checkout()
        defer { checkout.remove() }
        try checkout.git("tag", "feature")
        #expect(CheckoutValidation.failure(for: try checkout.review()) == nil)
    }

    @Test func linkedWorktreeRefusalDoesNotOfferMerging() throws {
        let checkout = try Checkout()
        defer { checkout.remove() }
        let linked = checkout.root.appendingPathComponent("linked")
        try checkout.git("worktree", "add", "-b", "linked", linked.path)
        let review = try checkout.review(branch: "linked", worktree: linked.path,
            extra: "committed_only: true\nbase: origin/feature@\(String(repeating: "a", count: 40))\n")
        try checkout.git("-C", linked.path, "switch", "-c", "other")
        let message = CheckoutValidation.failure(for: review)
        #expect(message?.contains("Restore that branch") == true && message?.contains("merge") == false)
        // Once the main checkout lets go of the base, the linked worktree can check it out.
        try checkout.git("switch", "-c", "main")
        #expect(CheckoutValidation.failure(for: review)?.contains("check out feature there") == true)
    }

    @Test func legacyReportRequiresRecaptureBeforeHandoff() throws {
        let checkout = try Checkout()
        defer { checkout.remove() }
        #expect(CheckoutValidation.failure(for: try checkout.review(recorded: false))?.contains("capture") == true)
    }

    @Test func linkedWorktreeUsesRecordedCommonRepositoryIdentity() throws {
        let checkout = try Checkout()
        defer { checkout.remove() }
        let linked = checkout.root.appendingPathComponent("linked")
        try checkout.git("worktree", "add", "-b", "linked", linked.path)
        let review = try checkout.review(branch: "linked", worktree: linked.path)
        #expect(CheckoutValidation.failure(for: review) == nil)
    }

    @Test func detachedHandoffDeliversAndRecordsOnlyAtCapturedCommit() async throws {
        let checkout = try Checkout()
        defer { checkout.remove() }
        try checkout.git("checkout", "--detach")
        let review = try checkout.review(branch: "HEAD")
        var delivered = false
        let result = await HandoffCoordinator.run(reviews: [review], existing: DispatchLog(), backendID: "stub",
            prefix: "stub", implementedDir: checkout.root.appendingPathComponent("implemented").path,
            now: Date(), deliver: { batches in
                delivered = true
                #expect(batches.map(\.cwd) == [checkout.repo.path])
                return [.copied]
            }, save: { _ in })
        #expect(delivered)
        #expect(result.recordedPaths == [review.url.path])
    }

    @Test func legacyRecaptureUsesCurrentExplicitCheckoutAndChecksItsBranch() throws {
        let checkout = try Checkout()
        defer { checkout.remove() }
        let review = try checkout.review(recorded: false)
        #expect(CheckoutValidation.captureFailure(for: review) == nil)
        try checkout.git("checkout", "--detach")
        #expect(CheckoutValidation.captureFailure(for: review) != nil)
        #expect(CheckoutValidation.captureFailure(for: try checkout.review(branch: "", recorded: false)) == nil)
    }

    @Test func blankLegacyMetadataCanBeRecapturedButCannotBeHandedOff() throws {
        let checkout = try Checkout()
        defer { checkout.remove() }
        let original = try checkout.review(recorded: false)
        let text = try String(contentsOf: original.url, encoding: .utf8)
        try text.replacingOccurrences(of: "branch: feature", with: "branch: feature\nrepo_identity: \ncaptured_head: ")
            .write(to: original.url, atomically: true, encoding: .utf8)
        let review = Review.from(url: original.url, stage: .waitingForYou, now: Date())
        #expect(CheckoutValidation.failure(for: review) != nil)
        #expect(CheckoutValidation.captureFailure(for: review) == nil)
    }

    @Test func recordedCommitMustStillExistEvenWhenCommonDirectoryIsRetained() throws {
        let checkout = try Checkout()
        defer { checkout.remove() }
        let review = try checkout.review()
        try checkout.git("checkout", "--orphan", "replacement")
        try checkout.git("-c", "user.name=Test", "-c", "user.email=test@example.invalid", "commit", "--allow-empty", "-m", "Unrelated")
        try checkout.git("branch", "-D", "feature")
        try checkout.git("branch", "-m", "feature")
        try checkout.git("reflog", "expire", "--expire=now", "--all")
        try checkout.git("gc", "--prune=now")
        #expect(CheckoutValidation.failure(for: review) != nil)
    }

    @Test func malformedCapturedCommitIsRejected() throws {
        let checkout = try Checkout()
        defer { checkout.remove() }
        let source = try checkout.review()
        let review = Review(id: source.id, project: source.project, branch: source.branch, created: nil,
            findings: nil, highStakes: false, url: source.url, stage: .waitingForYou,
            repoIdentity: source.repoIdentity, capturedHead: "HEAD")
        #expect(CheckoutValidation.failure(for: review) != nil)
    }

    @Test func mixedRepositoryIdentitiesPreventAllHandoffDelivery() async throws {
        let checkout = try Checkout()
        defer { checkout.remove() }
        let original = try checkout.review()
        try FileManager.default.moveItem(at: checkout.repo, to: checkout.root.appendingPathComponent("original"))
        try FileManager.default.createDirectory(at: checkout.repo, withIntermediateDirectories: true)
        try checkout.initialise()
        let current = try checkout.review()
        let result = await HandoffCoordinator.run(reviews: [original, current], existing: DispatchLog(), backendID: "stub",
            prefix: "stub", implementedDir: checkout.root.appendingPathComponent("implemented").path,
            now: Date(), deliver: { _ in
                Issue.record("Must not deliver any part of a mixed-identity handoff")
                return []
            }, save: { _ in Issue.record("Must not record a failed handoff") })
        #expect(result.deliveredPaths.isEmpty)
        #expect(result.failedPaths.count == 2)
    }

    @Test func missingExplicitWorktreeDoesNotFallBackToRepository() throws {
        let checkout = try Checkout()
        defer { checkout.remove() }
        let review = try checkout.review(worktree: checkout.root.appendingPathComponent("missing").path)
        #expect(CheckoutValidation.failure(for: review) != nil)
        #expect(CheckoutValidation.captureFailure(for: review) != nil)
    }
}
