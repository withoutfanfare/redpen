import Testing
import os
import Foundation
import RedpenBarCore
@testable import RedpenBar

@MainActor
struct RecoveryTests {
    @Test func queueFolderChangeRequiresRelocation() throws {
        let fixture = try StoreFixture()
        defer { fixture.remove() }
        let store = SettingsStore(reviewStore: nil, home: fixture.home, configPath: fixture.config)
        store.setQueueDir(fixture.root.appendingPathComponent("new-queue"))
        #expect(store.settings.queueDir.path == fixture.queueDir.path)
    }
}

private actor CallCounter {
    private(set) var count = 0
    func next() -> Int { count += 1; return count }
}

extension RecoveryTests {
    @Test func healthRequestedDuringACheckRunsAgain() async throws {
        let fixture = try StoreFixture()
        defer { fixture.remove() }
        let calls = CallCounter()
        let store = ReviewStore(home: fixture.home, configPath: fixture.config, runCommand: { _ in
            let first = await calls.next() == 1
            if first { try? await Task.sleep(nanoseconds: 200_000_000) }
            return RedpenCommandResult(succeeded: true, detail: "", output: first
                ? "{\"status\":\"intervention_required\",\"summary\":\"Capture needs attention\",\"details\":[]}"
                : "{\"status\":\"ready_idle\",\"summary\":\"Ready\",\"details\":[]}")
        })
        async let running: Void = store.refreshHealth()
        try await Task.sleep(nanoseconds: 50_000_000)
        await store.refreshHealth()
        await running
        #expect(await calls.count == 2)
        #expect(store.health?.needsAttention == false)
    }

    @Test func actualCaptureRejectionProducesFailedStoreNotice() async throws {
        let fixture = try StoreFixture()
        defer { fixture.remove() }
        // A folder that is not a Git checkout is a rejection the real CLI makes.
        let repository = fixture.root.appendingPathComponent("not-a-checkout")
        try FileManager.default.createDirectory(at: repository, withIntermediateDirectories: true)
        let executable = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("redpen")
        let environment = ["HOME=\(fixture.home.path)", "REVIEW_CONFIG=\(fixture.config.path)", executable.path]
        let store = ReviewStore(home: fixture.home, configPath: fixture.config, runCommand: { arguments in
            await RedpenCommandRunner.run(executable: URL(fileURLWithPath: "/usr/bin/env"), arguments: environment + arguments)
        })
        await store.captureNow(project: repository.path)
        #expect(store.commandNotice?.ok == false)
        #expect(store.commandNotice?.text.contains("Review now failed") == true)
        #expect(store.commandNotice?.text.contains("Git checkout") == true)
    }

    @Test func hookDiagnosticsExplainReadinessAndDismissPreservesFailedJobs() async throws {
        let fixture = try StoreFixture()
        defer { fixture.remove() }
        let log = fixture.queueDir.appendingPathComponent("logs/hook-errors.log")
        try "capture failed: producer cap\n".write(to: log, atomically: true, encoding: .utf8)
        let failed = fixture.queueDir.appendingPathComponent("failed/job.md")
        try FileManager.default.createDirectory(at: failed.deletingLastPathComponent(), withIntermediateDirectories: true)
        try "---\nrepo: /repo\nbranch: feature\n---\n".write(to: failed, atomically: true, encoding: .utf8)
        let store = ReviewStore(home: fixture.home, configPath: fixture.config, runCommand: { _ in
            RedpenCommandResult(succeeded: true, detail: "", output: "{\"status\":\"ready_idle\",\"summary\":\"Ready for your next change\",\"details\":[]}")
        })
        await store.refresh()
        await store.refreshHealth()
        #expect(store.health?.needsAttention == true)
        #expect(store.health?.details.contains(where: { $0.contains("producer cap") }) == true)
        #expect(store.signals.hookErrorCount == 1)
        await store.clearHookErrors()
        #expect(store.signals.hookErrorCount == 0)
        #expect(store.signals.failedCount == 1)
        #expect(store.warningCount > 0)
        #expect(FileManager.default.fileExists(atPath: failed.path))
        #expect(!FileManager.default.fileExists(atPath: log.path))
    }

    @Test func hookDiagnosticReadsAndDismissalDoNotFollowLinksOrRecurse() async throws {
        let fixture = try StoreFixture()
        defer { fixture.remove() }
        let log = fixture.queueDir.appendingPathComponent("logs/hook-errors.log")
        let outside = fixture.root.appendingPathComponent("outside.txt")
        try "outside diagnostic target".write(to: outside, atomically: true, encoding: .utf8)
        try FileManager.default.createSymbolicLink(at: log, withDestinationURL: outside)
        let store = ReviewStore(home: fixture.home, configPath: fixture.config, runCommand: { _ in
            RedpenCommandResult(succeeded: true, detail: "", output: "{\"status\":\"ready_idle\",\"summary\":\"Ready\",\"details\":[]}")
        })
        await store.refresh()
        await store.refreshHealth()
        #expect(store.hasHookDiagnostics)
        #expect(store.signals.hookErrorCount == 0)
        #expect(!store.hookErrorDetails.joined().contains("outside diagnostic target"))
        #expect(store.healthSummary == "Capture needs attention")
        await store.clearHookErrors()
        #expect(try String(contentsOf: outside, encoding: .utf8) == "outside diagnostic target")
        #expect(store.warningCount == 0)
        try FileManager.default.createDirectory(at: log, withIntermediateDirectories: true)
        let child = log.appendingPathComponent("keep.txt")
        try "keep".write(to: child, atomically: true, encoding: .utf8)
        await store.clearHookErrors()
        #expect(store.commandNotice?.ok == false)
        #expect(try String(contentsOf: child, encoding: .utf8) == "keep")
        #expect(store.hasHookDiagnostics)
    }

    @Test func retryDismissAndCaptureUseCLIWithVisibleOutcomes() async throws {
        let fixture = try StoreFixture()
        defer { fixture.remove() }
        let gate = RunnerGate()
        let store = ReviewStore(home: fixture.home, configPath: fixture.config, runCommand: { await gate.wait($0) })
        let failed = Review(id: "a", project: "/repo", branch: "feature", created: nil, findings: nil,
            highStakes: false, url: fixture.queueDir.appendingPathComponent("failed/job.md"), stage: .failed)
        let retry = Task { await store.retryFailed(failed) }
        #expect(await waitUntil { gate.isWaiting })
        #expect(store.isWorking)
        #expect(gate.calls.last == ["retry", "job.md"])
        gate.resume(RedpenCommandResult(succeeded: false, detail: "expired input", output: "Recapture this project"))
        await retry.value
        #expect(store.commandNotice?.ok == false)
        #expect(store.commandNotice?.text.contains("Recapture") == true)
        let dismiss = Task { await store.dismissFailed(failed) }
        #expect(await waitUntil { gate.isWaiting })
        #expect(gate.calls.last == ["dismiss", "job.md"])
        gate.resume(RedpenCommandResult(succeeded: true, detail: "Dismissed", output: ""))
        await dismiss.value
        #expect(store.commandNotice?.ok == true)
        let capture = Task { await store.captureNow(project: "/repo with spaces") }
        #expect(await waitUntil { gate.isWaiting })
        #expect(gate.calls.last == ["capture", "--project", "/repo with spaces", "--now"])
        gate.resume(RedpenCommandResult(succeeded: true, detail: "Queued", output: ""))
        await capture.value
        #expect(!store.isWorking)
    }

    @Test func dismissAllRechecksTheWaitingGroupAndRestoresOnlyItsBatch() async throws {
        let fixture = try StoreFixture()
        defer { fixture.remove() }
        let first = try fixture.writeReview("first.md", worktree: "/gone/a")
        let second = try fixture.writeReview("second.md", worktree: "/gone/b")
        let sent = try fixture.writeReview("sent.md", worktree: "/gone/c")
        let other = try fixture.writeReview("other.md", worktree: "/other", project: "/other")
        let store = ReviewStore(home: fixture.home, configPath: fixture.config)
        await store.refresh()
        let group = try #require(store.groups(for: .waitingForYou).first { $0.project == "/repo" })
        let late = try fixture.writeReview("new.md", worktree: "/gone/d")
        var log = DispatchLog()
        log.add(path: sent.path, backendID: "test", at: Date(), delivery: "terminal")
        log.add(path: second.path, backendID: "test", at: Date(), delivery: "copy")
        try log.save(at: fixture.queueDir.appendingPathComponent("dispatched.json"))

        let lock = try #require(ConsolidationLock.acquire(in: fixture.queueDir))
        let busy = await store.dismissAll(in: group)
        lock.release()
        #expect(!busy.ok)
        #expect(await store.dismissAll(in: group).text == "2 reviews dismissed")
        #expect(Set(store.reviews(in: .waitingForYou).map(\.url)) == [sent, other, late])
        try "replacement".write(to: first, atomically: true, encoding: .utf8)
        let partial = await store.undoArchive()
        #expect(!partial.ok && partial.undo)
        #expect(partial.text == "Review restored")
        #expect(store.dispatchRecords[second.path]?.delivery == "copy")
        #expect(try String(contentsOf: first, encoding: .utf8) == "replacement")
        try FileManager.default.removeItem(at: first)
        #expect(await store.undoArchive().ok)
        #expect(!store.canUndoArchive)
        #expect(Set(store.reviews(in: .waitingForYou).map(\.url)) == [first, second, sent, other, late])
    }

    @Test func archiveUndoAndCollisionKeepReviewSafe() async throws {
        let fixture = try StoreFixture()
        defer { fixture.remove() }
        let original = try fixture.writeReview("a.md", worktree: "/wt")
        let store = ReviewStore(home: fixture.home, configPath: fixture.config,
            runCommand: { _ in RedpenCommandResult(succeeded: true, detail: "stub", output: "") })
        await store.refresh()
        let review = try #require(store.reviews.first)
        #expect(await store.archive(review).text == "Review dismissed")
        #expect(store.waitingCount == 0)
        #expect(store.reviews(in: .implemented).first?.disposition == "archived")
        #expect(!FileManager.default.fileExists(atPath: original.path))
        #expect(store.canUndoArchive)
        try "replacement".write(to: original, atomically: true, encoding: .utf8)
        #expect(await !store.undoArchive().ok)
        #expect(try String(contentsOf: original, encoding: .utf8) == "replacement")
        try FileManager.default.removeItem(at: original)
        #expect(await store.undoArchive().ok)
        #expect(!store.canUndoArchive)
        #expect(FileManager.default.fileExists(atPath: original.path))
        #expect(await !store.archive(review).text.isEmpty)
    }

    @Test func invalidSettingsLeaveConfigUntouchedAndExposeErrors() throws {
        let fixture = try StoreFixture()
        defer { fixture.remove() }
        let store = SettingsStore(reviewStore: nil, home: fixture.home, configPath: fixture.config)
        let before = fixture.configText()
        store.setBaseBranch("bad..branch")
        #expect(store.configError != nil)
        #expect(fixture.configText() == before)
        store.setHandoffPrefix(id: "claude", "claude\nother-command")
        #expect(store.configError != nil)
        #expect(fixture.configText() == before)
        store.setBaseBranch("develop")
        #expect(store.configError == nil)
        #expect(fixture.configText().contains("develop"))
    }

    @Test func healthUsesInjectedRunnerAndKeepsDiagnostics() async throws {
        let fixture = try StoreFixture()
        defer { fixture.remove() }
        let gate = RunnerGate()
        let store = ReviewStore(home: fixture.home, configPath: fixture.config, runCommand: { await gate.wait($0) })
        let refresh = Task { await store.refreshHealth() }
        #expect(await waitUntil { gate.isWaiting })
        #expect(gate.calls == [["health", "--json"]])
        gate.resume(RedpenCommandResult(succeeded: true, detail: "", output:
            "{\"status\":\"setup_incomplete\",\"summary\":\"Watcher missing\",\"details\":[\"Run install\"]}"))
        await refresh.value
        #expect(store.health?.needsAttention == true)
        #expect(store.health?.details == ["Run install"])
    }
}

extension RecoveryTests {
    @Test func reviewRecaptureValidatesRecordedCheckoutBeforeInvokingCLI() async throws {
        let fixture = try StoreFixture()
        defer { fixture.remove() }
        let gate = RunnerGate()
        let failure = OSAllocatedUnfairLock<String?>(initialState: "Checkout unavailable: expected reviewed branch")
        let store = ReviewStore(home: fixture.home, configPath: fixture.config,
            runCommand: { await gate.wait($0) }, validateCapture: { _ in failure.withLock { $0 } })
        let review = Review(id: "a", project: "/main/repo", branch: "feature", created: nil, findings: nil,
            highStakes: false, url: fixture.reportDir.appendingPathComponent("a.md"), stage: .waitingForYou,
            worktree: "/linked/checkout")
        await store.captureNow(review: review)
        #expect(gate.calls.isEmpty)
        #expect(store.commandNotice?.ok == false)
        failure.withLock { $0 = nil }
        let capture = Task { await store.captureNow(review: review) }
        #expect(await waitUntil { gate.isWaiting })
        #expect(gate.calls.last == ["capture", "--project", "/linked/checkout", "--now"])
        gate.resume(RedpenCommandResult(succeeded: true, detail: "Queued", output: ""))
        await capture.value
    }
}

extension RecoveryTests {
    @Test func explicitSettingsSaveRejectsInvalidGitComponentsAndShellSyntax() throws {
        let fixture = try StoreFixture()
        defer { fixture.remove() }
        let store = SettingsStore(reviewStore: nil, home: fixture.home, configPath: fixture.config)
        let original = fixture.configText()
        store.setBaseBranch("feature/.hidden")
        #expect(fixture.configText() == original)
        #expect(store.configError != nil)
        store.setHandoffPrefix(id: "claude", "claude '")
        #expect(fixture.configText() == original)
        #expect(store.configError != nil)
    }
}

extension RecoveryTests {
    @Test func archiveUndoPreservesConfirmedDispatchAndExplicitRepeat() async throws {
        let fixture = try StoreFixture()
        defer { fixture.remove() }
        try fixture.writeReview("a.md", worktree: "/wt")
        var deliveries = 0
        let store = ReviewStore(home: fixture.home, configPath: fixture.config,
            runCommand: { _ in RedpenCommandResult(succeeded: true, detail: "stub", output: "") },
            validateCheckout: { _ in nil },
            deliver: { batches, _, _ in deliveries += 1; return batches.map { _ in .opened("Terminal") } })
        await store.refresh()
        let review = try #require(store.reviews.first)
        let backend = Backend(id: "claude", name: "Claude", prefix: "claude -p")
        #expect(await store.handoff(reviews: [review], backend: backend, delivery: .terminal)?.text == "wt opened in Terminal")
        let recorded = try #require(store.dispatchRecords[review.url.path])
        #expect(await store.archive(review).ok)
        await store.refresh()
        #expect(DispatchLog.load(at: fixture.queueDir.appendingPathComponent("dispatched.json")).records[review.url.path] == recorded)
        #expect(await store.undoArchive().ok)
        #expect(store.dispatchRecords[review.url.path] == recorded)
        #expect(await store.handoff(reviews: [review], backend: backend, delivery: .terminal) == .alreadyHandedOff)
        #expect(deliveries == 1)
        #expect(await store.handoff(reviews: [review], backend: backend, delivery: .terminal, again: true)?.text == "wt opened in Terminal")
        #expect(deliveries == 2)
    }

    @Test func undoPersistenceFailureKeepsArchiveAndRecoveryAvailable() async throws {
        let fixture = try StoreFixture()
        defer { fixture.remove() }
        let original = try fixture.writeReview("a.md", worktree: "/wt")
        let logURL = fixture.queueDir.appendingPathComponent("dispatched.json")
        var log = DispatchLog()
        let recordedAt = Date(timeIntervalSince1970: 123)
        log.add(path: original.path, backendID: "codex", at: recordedAt, delivery: "terminal")
        try log.save(at: logURL)
        let store = ReviewStore(home: fixture.home, configPath: fixture.config,
            runCommand: { _ in RedpenCommandResult(succeeded: true, detail: "stub", output: "") })
        await store.refresh()
        let review = try #require(store.reviews.first)
        #expect(await store.archive(review).ok)
        try FileManager.default.removeItem(at: logURL)
        try FileManager.default.createDirectory(at: logURL, withIntermediateDirectories: true)
        #expect(await !store.undoArchive().ok)
        #expect(store.canUndoArchive)
        #expect(!FileManager.default.fileExists(atPath: original.path))
        try FileManager.default.removeItem(at: logURL)
        #expect(await store.undoArchive().ok)
        #expect(store.dispatchRecords[original.path] == log.records[original.path])
        #expect(!store.canUndoArchive)
    }

    @Test func undoDoesNotOverwriteNewerDispatchRecord() async throws {
        let fixture = try StoreFixture()
        defer { fixture.remove() }
        let original = try fixture.writeReview("a.md", worktree: "/wt")
        let logURL = fixture.queueDir.appendingPathComponent("dispatched.json")
        var log = DispatchLog()
        log.add(path: original.path, backendID: "claude", at: Date(timeIntervalSince1970: 1), delivery: "copy")
        try log.save(at: logURL)
        let store = ReviewStore(home: fixture.home, configPath: fixture.config,
            runCommand: { _ in RedpenCommandResult(succeeded: true, detail: "stub", output: "") })
        await store.refresh()
        let review = try #require(store.reviews.first)
        #expect(await store.archive(review).ok)
        log.add(path: original.path, backendID: "codex", at: Date(timeIntervalSince1970: 2), delivery: "terminal")
        try log.save(at: logURL)
        #expect(await store.undoArchive().ok)
        #expect(store.dispatchRecords[original.path] == log.records[original.path])
    }
}
