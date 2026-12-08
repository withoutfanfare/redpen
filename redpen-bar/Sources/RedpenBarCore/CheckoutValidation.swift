import Foundation
import Darwin

/// Capture-time identity prevents a replacement repository at the same path
/// from receiving old findings. Linked worktrees share the common Git directory.
public enum CheckoutValidation {
    public static func failure(for review: Review) -> String? {
        validate(review, recapturing: false)
    }

    /// Recapture reads today's explicitly recorded checkout; it does not apply
    /// the old findings, so legacy reports can acquire the missing identity.
    public static func captureFailure(for review: Review) -> String? {
        validate(review, recapturing: true)
    }

    private static func validate(_ review: Review, recapturing: Bool) -> String? {
        let target = review.cwd
        guard target.hasPrefix("/"), review.project.hasPrefix("/"),
              let top = git(target, ["rev-parse", "--show-toplevel"]),
              canonical(top) == canonical(target),
              let common = git(target, ["rev-parse", "--path-format=absolute", "--git-common-dir"]),
              let actualIdentity = identity(common) else {
            return "Checkout unavailable: \(target). Restore the recorded checkout and try again."
        }
        if let expected = review.repoIdentity, !expected.isEmpty {
            guard restartStable(expected) == restartStable(actualIdentity) else {
                return "Checkout unavailable: repository identity does not match the captured review. Select the intended project and capture a new review."
            }
        } else if recapturing {
            guard let expectedCommon = git(review.project, ["rev-parse", "--path-format=absolute", "--git-common-dir"]),
                  identity(expectedCommon) == actualIdentity else {
                return "Checkout unavailable: repository identity does not match \(review.project). Select the intended project and capture a new review."
            }
        } else {
            return "Checkout unavailable: this older review has no recorded repository identity. Use Review now to capture a new review before handing off."
        }

        // --short turns a branch into heads/<name> when a tag shares its name;
        // capture records the plain name, as git branch --show-current gives it.
        let branch = git(target, ["symbolic-ref", "--quiet", "HEAD"]).map {
            $0.hasPrefix("refs/heads/") ? String($0.dropFirst("refs/heads/".count)) : $0
        }
        if review.branch == "HEAD" || review.branch.isEmpty {
            guard branch == nil else {
                return "Checkout unavailable: expected a detached HEAD in \(target). Restore it before trying again."
            }
            if recapturing && review.capturedHead == nil { return nil }
            guard let head = review.capturedHead, validCommit(head),
                  git(target, ["rev-parse", "--verify", "HEAD"]) == head else {
                return "Checkout unavailable: detached HEAD no longer matches the captured commit. Select the intended project and capture a new review."
            }
        } else {
            // Work is often merged before its review is read; the findings still
            // apply once the reviewed commit reaches the review's base branch.
            // Only the base qualifies, because a branch started from the reviewed
            // one also contains the commit. A review of uncommitted work saw
            // changes no commit records, and recapture reviews whatever is checked
            // out, so both stay strict.
            // shortcut: squash or rebase merges drop the reviewed commit, and a reverted merge still passes; the prompt has the agent verify findings against current code.
            let contains = { (ref: String) in
                review.capturedHead.map {
                    validCommit($0) && git(target, ["merge-base", "--is-ancestor", $0, ref]) != nil
                } == true
            }
            let merged = {
                !recapturing && review.committedOnly && branch != nil && branch == review.baseBranch
                    && contains("HEAD")
            }
            // Git refuses to check out a branch another worktree holds; an unreadable list counts as held.
            let heldElsewhere = { (base: String) -> Bool in
                guard let list = git(target, ["worktree", "list", "--porcelain"]) else { return true }
                let ref = "refs/heads/\(base)"
                return list.components(separatedBy: "\n\n").contains { entry in
                    let lines = entry.split(separator: "\n").map(String.init)
                    guard let path = lines.first(where: { $0.hasPrefix("worktree ") }).map({ String($0.dropFirst("worktree ".count)) }),
                          canonical(path) != canonical(target) else { return false }
                    if lines.contains("branch \(ref)") { return true }
                    // A paused rebase lists its worktree as detached but still reserves the branch.
                    return lines.contains("detached") && ["rebase-merge", "rebase-apply"].contains { dir in
                        git(path, ["rev-parse", "--path-format=absolute", "--git-path", "\(dir)/head-name"])
                            .flatMap { try? String(contentsOfFile: $0, encoding: .utf8) }?
                            .trimmingCharacters(in: .whitespacesAndNewlines) == ref
                    }
                }
            }
            guard branch == review.branch || merged() else {
                // Only offer the base when it could clear the block: validation reads
                // this checkout, Git will not check out a base another worktree holds,
                // and rebasing or squashing drops the reviewed commit.
                if !recapturing && review.committedOnly, let base = review.baseBranch, base != review.branch,
                   !heldElsewhere(base) {
                    if contains("refs/heads/\(base)") {
                        return "Checkout unavailable: expected branch \(review.branch) in \(target). Restore that branch, or check out \(base) there, before trying again."
                    }
                    // A squash merge leaves the branch holding the commit, so merging again may duplicate work.
                    // A missing base fails contains() just as an unmerged one does; there is nothing to merge into.
                    if contains("refs/heads/\(review.branch)"),
                       git(target, ["rev-parse", "--verify", "--quiet", "refs/heads/\(base)"]) != nil {
                        return "Checkout unavailable: expected branch \(review.branch) in \(target). Restore that branch, or, if it is not merged yet, merge it into \(base) and check out \(base) there, before trying again."
                    }
                }
                if recapturing {
                    return "Checkout unavailable: expected branch \(review.branch) in \(target). Restore that branch before capturing again."
                }
                return "Checkout unavailable: expected branch \(review.branch) in \(target). Restore that branch, or capture a new review."
            }
            if recapturing && review.capturedHead == nil { return nil }
            // The branch may advance after review, but its repository must still
            // contain the captured commit if its directory was reused in place.
            guard let head = review.capturedHead, validCommit(head),
                  git(target, ["cat-file", "-e", "\(head)^{commit}"]) != nil else {
                return "Checkout unavailable: the captured commit is missing. Select the intended project and capture a new review."
            }
        }
        return nil
    }

    private static func identity(_ path: String) -> String? {
        var info = stat()
        guard lstat(path, &info) == 0, (info.st_mode & S_IFMT) == S_IFDIR else { return nil }
        return "\(info.st_dev):\(info.st_ino)"
    }

    /// macOS renumbers volumes on every restart, so a review captured before a
    /// reboot carries a stale device number. The inode at the checked path
    /// still pins the same repository; only the device part is ignored.
    private static func restartStable(_ identity: String) -> Substring {
        identity.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false).last ?? Substring(identity)
    }

    private static func validCommit(_ value: String) -> Bool {
        (value.count == 40 || value.count == 64) && value.utf8.allSatisfy {
            ($0 >= 48 && $0 <= 57) || ($0 >= 97 && $0 <= 102)
        }
    }

    private static func canonical(_ path: String) -> String {
        URL(fileURLWithPath: path).resolvingSymlinksInPath().standardizedFileURL.path
    }

    static func git(_ path: String, _ arguments: [String],
                    executable: URL = URL(fileURLWithPath: "/usr/bin/git"), timeout: TimeInterval = 5) -> String? {
        let process = Process()
        let output = Pipe()
        process.executableURL = executable
        process.arguments = ["-C", path] + arguments
        // A caller's Git environment must not redirect identity checks.
        process.environment = ProcessInfo.processInfo.environment.filter { !$0.key.hasPrefix("GIT_") }
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        let ended = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in ended.signal() }
        do { try process.run() } catch { return nil }
        guard ended.wait(timeout: .now() + timeout) == .success else {
            if process.isRunning { kill(process.processIdentifier, SIGKILL) }
            return nil
        }
        guard process.terminationStatus == 0 else { return nil }
        // These queries return at most a path or ref. Do not wait for a descendant holding stdout open.
        let fd = output.fileHandleForReading.fileDescriptor
        guard fcntl(fd, F_SETFL, O_NONBLOCK) == 0 else { return nil }
        var buffer = [UInt8](repeating: 0, count: 16_385)
        let count = Darwin.read(fd, &buffer, buffer.count)
        guard count >= 0, count < buffer.count else { return nil }
        return String(decoding: buffer.prefix(count), as: UTF8.self).trimmingCharacters(in: .newlines)
    }
}
