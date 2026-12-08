import Testing
import Foundation
import RedpenBarCore
@testable import RedpenBar

struct TerminalLauncherTests {
    private let batches = [
        HandoffBatch(cwd: "/wt/one", command: "fix-one", reviewPaths: ["/reviews/a.md"]),
        HandoffBatch(cwd: "/wt/two", command: "fix-two", reviewPaths: ["/reviews/b.md"]),
    ]

    @Test(arguments: [Delivery.copy, Delivery.terminal])
    func multipleClipboardCommandsRequireIndividualCheckoutSelection(delivery: Delivery) async {
        let results = await TerminalLauncher.deliver(
            batches: batches, delivery: delivery, terminal: .warp,
            copyCommand: { _ in Issue.record("Ambiguous clipboard write"); return false },
            runInTerminal: { _ in false },
            openTerminal: { _, _ in Issue.record("Nothing to paste"); return false })
        #expect(results == batches.map { _ in .failed("Choose a checkout to copy its command") })
    }

    @Test func warpCopiesAndOpensOnlyTheSelectedCheckout() async {
        var clipboard: [String] = []
        var opened: [String] = []
        let results = await TerminalLauncher.deliver(
            batches: [batches[1]], delivery: .terminal, terminal: .warp,
            copyCommand: { clipboard.append($0); return true },
            runInTerminal: { _ in false }, openTerminal: { _, cwd in opened.append(cwd); return true })
        #expect(clipboard == ["fix-two"] && opened == ["/wt/two"])
        #expect(results == [.openedForPaste("Warp")])
    }

    @Test func warpKeepsAClipboardCopiedDuringOpening() async {
        var changes = 1
        let results = await TerminalLauncher.deliver(
            batches: [batches[0]], delivery: .terminal, terminal: .warp,
            copyCommand: { _ in true }, runInTerminal: { _ in false },
            openTerminal: { _, _ in changes += 1; return true }, clipboardCount: { changes })
        #expect(results == [.failed("The clipboard changed during the hand-off")])
    }

    @Test func mixedDeliveryCopiesOnlyTheCommandsThatDidNotLaunch() async {
        var clipboard: [String] = []
        let results = await TerminalLauncher.deliver(
            batches: batches, delivery: .terminal, terminal: .iterm,
            copyCommand: { clipboard.append($0); return true },
            runInTerminal: { $0.contains("fix-one") }, openTerminal: { _, _ in false })
        #expect(clipboard == ["fix-two"])
        #expect(results == [.opened("iTerm"),
                            .fallbackCopy("iTerm")])
    }

    @Test func failedCopyLeavesWarpBatchUnsent() async {
        var clipboard: [String] = []
        var openings = 0
        let results = await TerminalLauncher.deliver(
            batches: [batches[0]], delivery: .terminal, terminal: .warp,
            copyCommand: { clipboard.append($0); return false },
            runInTerminal: { _ in false },
            openTerminal: { _, _ in openings += 1; return true })
        #expect(clipboard == ["fix-one"])
        #expect(results.map(\.delivery) == [nil])
        #expect(openings == 0)
    }

    @Test func mixedDeliveryRecordsOnlyTheLaunchedBatchWhenClipboardFails() async {
        let reviews = batches.map { batch in
            Review(id: batch.reviewPaths[0], project: "/repo", branch: "feature",
                   created: nil, findings: nil, highStakes: false,
                   url: URL(fileURLWithPath: batch.reviewPaths[0]), stage: .waitingForYou,
                   worktree: batch.cwd)
        }
        var saved = DispatchLog()
        let result = await HandoffCoordinator.run(
            reviews: reviews, existing: saved, backendID: "claude", prefix: "claude -p",
            implementedDir: "/reviews/implemented", now: Date(), validate: { _ in nil },
            deliver: { pending in
                await TerminalLauncher.deliver(
                    batches: pending, delivery: .terminal, terminal: .terminal,
                    copyCommand: { _ in false }, runInTerminal: { $0.contains("/wt/one") },
                    openTerminal: { _, _ in false })
            }, save: { saved = $0 })
        #expect(result.status == .partial)
        #expect(Set(saved.records.keys) == ["/reviews/a.md"])
        #expect(result.failedPaths == ["/reviews/b.md"])
    }

    @Test func emptyBatchDoesNotClearClipboard() async {
        let results = await TerminalLauncher.deliver(
            batches: [], delivery: .copy, terminal: .terminal,
            copyCommand: { _ in Issue.record("No command should leave the clipboard alone"); return true },
            runInTerminal: { _ in false }, openTerminal: { _, _ in false })
        #expect(results.isEmpty)
    }

    @Test func heldCheckoutStaysUnsentAndTheRestIsDelivered() async {
        var ran: [String] = []
        let results = await TerminalLauncher.deliver(
            batches: batches, delivery: .terminal, terminal: .iterm,
            copyCommand: { _ in Issue.record("A held batch must not be copied"); return false },
            runInTerminal: { ran.append($0); return true }, openTerminal: { _, _ in false },
            leaseHolder: { $0 == "/wt/one" ? "In use by a claude session until 11:33" : nil })
        #expect(ran.count == 1 && ran[0].contains("fix-two"))
        #expect(results == [.failed("In use by a claude session until 11:33"),
                            .opened("iTerm")])
    }

    @Test func copiedCommandIgnoresTheLease() async {
        let results = await TerminalLauncher.deliver(
            batches: [batches[0]], delivery: .copy, terminal: .terminal,
            copyCommand: { _ in true }, runInTerminal: { _ in false }, openTerminal: { _, _ in false },
            leaseHolder: { _ in "In use by a claude session until 11:33" })
        #expect(results.map(\.delivery) == [.copy])
    }

    @Test func leaseNoticeIdentifiesHolderAndRequiresRecognisedClearance() {
        let held = WorktreeLease(status: "Held by claude session 778d on mbpro.local, started 07:52, last seen 11:03, expires 11:33\n")
        #expect(held.summary == "Held by claude session 778d until 11:33")
        #expect(held.handoffNotice == "Held by claude session 778d until 11:33. Use Copy Fix Prompt in that session.")
        #expect(WorktreeLease(status: "Not held: redpen\n") == .free)
        #expect(WorktreeLease(status: "Expired lease from codex session 123") == .free)
        #expect(WorktreeLease(status: "") == .unknown)
        #expect(WorktreeLease(status: "Not a git worktree: /gone").handoffNotice != nil)
        #expect(WorktreeLease.helperMissing.handoffNotice == nil)
    }

    @Test func warpKeepsAClipboardCopiedDuringTheLeaseCheck() async {
        var changes = 1
        let results = await TerminalLauncher.deliver(
            batches: batches, delivery: .terminal, terminal: .warp,
            copyCommand: { _ in Issue.record("A copy made during the lease check must be kept"); return true },
            runInTerminal: { _ in false },
            openTerminal: { _, _ in Issue.record("Nothing to paste, so Warp must not open"); return true },
            leaseHolder: { _ in changes += 1; return nil },
            clipboardCount: { changes })
        #expect(results == [.failed("The clipboard changed during the hand-off"),
                            .failed("The clipboard changed during the hand-off")])
    }

    @Test func failedTerminalLaunchPreservesNewClipboardAndReportsRetry() async {
        var changes = 1
        let results = await TerminalLauncher.deliver(
            batches: batches, delivery: .terminal, terminal: .iterm,
            copyCommand: { _ in Issue.record("The newer clipboard must be kept"); return false },
            runInTerminal: { _ in changes += 1; return false },
            openTerminal: { _, _ in false },
            clipboardCount: { changes })
        #expect(results == [.failed("The clipboard changed during the hand-off"),
                            .failed("The clipboard changed during the hand-off")])
    }

    private func helper(_ body: String) throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("wt-lease-\(UUID().uuidString)")
        try "#!/bin/sh\n\(body)\n".write(to: url, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: url.path)
        return url
    }

    @Test func leaseStatusReadsAPromptHelper() throws {
        let url = try helper("echo \"Held by claude session 1 expires 11:33\"; exit 1")
        defer { try? FileManager.default.removeItem(at: url) }
        #expect(TerminalLauncher.leaseStatus("/wt", executable: url, timeout: 5) == "Held by claude session 1 expires 11:33\n")
    }

    @Test func failedLeaseCommandCannotClearACheckout() throws {
        let url = try helper("echo 'Not held: /wt'; exit 2")
        defer { try? FileManager.default.removeItem(at: url) }
        #expect(TerminalLauncher.leaseStatus("/wt", executable: url) == nil)
    }

    @Test(arguments: ["exit 0", "trap '' TERM; wait"])
    func timedOutLeaseCheckStopsItsChild(leader: String) throws {
        let pidFile = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: pidFile) }
        let url = try helper("sleep 30 & echo $! > \"$2\"; " + leader)
        defer { try? FileManager.default.removeItem(at: url) }
        let start = Date()
        #expect(TerminalLauncher.leaseStatus(pidFile.path, executable: url, timeout: 0.5) == nil)
        #expect(Date().timeIntervalSince(start) < 3)
        let child = try #require(pid_t(String(contentsOf: pidFile, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)))
        defer { if kill(child, 0) == 0 { kill(child, SIGKILL) } }
        let deadline = Date().addingTimeInterval(1)
        while kill(child, 0) == 0 && Date() < deadline { Thread.sleep(forTimeInterval: 0.01) }
        #expect(kill(child, 0) == -1 && errno == ESRCH)
    }

    @Test func earlyStdoutCloseCannotClearAnUnfinishedLeaseCheck() throws {
        let url = try helper("echo 'Not held: /wt'; exec 1>&-; exec sleep 30")
        defer { try? FileManager.default.removeItem(at: url) }
        #expect(TerminalLauncher.leaseStatus("/wt", executable: url, timeout: 0.5) == nil)
    }
}
