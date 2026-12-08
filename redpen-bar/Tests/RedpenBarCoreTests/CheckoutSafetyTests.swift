import Testing
import Foundation
import Darwin
@testable import RedpenBarCore

struct CheckoutSafetyTests {
    @Test func missingExplicitCheckoutNeverFallsBack() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let review = Review(id: "r", project: root.path, branch: "feature", created: nil, findings: nil,
                            highStakes: false, url: root.appendingPathComponent("r.md"), stage: .waitingForYou,
                            worktree: root.appendingPathComponent("missing").path)
        #expect(review.resolvedCwd() == review.worktree)
        var delivered = false
        var saved = false
        let result = await HandoffCoordinator.run(reviews: [review], existing: DispatchLog(), backendID: "claude",
            prefix: "claude -p", implementedDir: root.path, now: Date(),
            deliver: { batches in delivered = true; return batches.map { _ in .copied } },
            save: { _ in saved = true })
        #expect(result.status == .failed)
        #expect(!delivered)
        #expect(!saved)
    }
}

extension CheckoutSafetyTests {
    @Test func realGitCheckoutRejectsWrongBranchAndDifferentRepository() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let repo = root.appendingPathComponent("repo")
        let other = root.appendingPathComponent("other")
        for path in [repo, other] {
            try git(root, ["init", "-b", "feature", path.path])
            try git(path, ["-c", "user.name=Test", "-c", "user.email=test@example.invalid", "commit", "--allow-empty", "-m", "fixture"])
        }
        var identity = stat()
        #expect(lstat(repo.appendingPathComponent(".git").path, &identity) == 0)
        let capturedHead = try git(repo, ["rev-parse", "HEAD"])
        func run(target: URL, branch: String) async -> HandoffCoordinationResult {
            let review = Review(id: "r", project: repo.path, branch: branch, created: nil, findings: nil,
                highStakes: false, url: root.appendingPathComponent("r.md"), stage: .waitingForYou, worktree: target.path,
                repoIdentity: "\(identity.st_dev):\(identity.st_ino)", capturedHead: capturedHead)
            return await HandoffCoordinator.run(reviews: [review], existing: DispatchLog(), backendID: "claude", prefix: "claude -p",
                implementedDir: root.path, now: Date(), deliver: { $0.map { _ in .copied } }, save: { _ in })
        }
        #expect(await run(target: repo, branch: "feature").status == .delivered)
        #expect(await run(target: repo, branch: "old-branch").status == .failed)
        #expect(await run(target: other, branch: "feature").status == .failed)
        let worktree = root.appendingPathComponent("worktree")
        try git(repo, ["worktree", "add", "-b", "reviewed", worktree.path])
        #expect(await run(target: worktree, branch: "reviewed").status == .delivered)
        try git(worktree, ["switch", "-c", "reused"])
        #expect(await run(target: worktree, branch: "reviewed").status == .failed)
    }

    @discardableResult private func git(_ cwd: URL, _ arguments: [String]) throws -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        process.arguments = ["-C", cwd.path] + arguments
        let output = Pipe()
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        try process.run()
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        #expect(process.terminationStatus == 0)
        return String(decoding: data, as: UTF8.self).trimmingCharacters(in: .newlines)
    }
}
