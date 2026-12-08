import Testing
import Foundation
import RedpenBarCore
@testable import RedpenBar

@MainActor
struct ReviewStoreCommandTests {
    private let backend = Backend(id: "claude", name: "Claude", prefix: "claude -p")

    // MARK: Tidy

    @Test func tidyReturnsImmediatelyReportsBusyThenRefreshes() async throws {
        let fixture = try StoreFixture()
        defer { fixture.remove() }
        let gate = RunnerGate()
        let store = ReviewStore(home: fixture.home, configPath: fixture.config,
                                runCommand: { await gate.wait($0) })
        var refreshes = 0
        store.refreshHook = { refreshes += 1 }

        store.runTidy()
        #expect(store.isTidying)                       // control returned; busy is visible
        #expect(store.tidyNotice == nil)
        #expect(await waitUntil { gate.isWaiting })
        #expect(gate.calls == [["tidy"]])
        #expect(refreshes == 0)                        // no refresh until the child is done

        gate.resume(RedpenCommandResult(succeeded: true, detail: "redpen exited with status 0",
                                        output: "archived 1 · deleted 0 · plumbing cleared 2 · capped 0\n"))
        #expect(await waitUntil { !store.isTidying })
        #expect(store.tidyNotice == TidyNotice(text: "archived 1 · deleted 0 · plumbing cleared 2 · capped 0", ok: true))
        #expect(refreshes == 1)                        // exactly one rescan, after completion

        // A failing tidy says so, truthfully.
        store.runTidy()
        #expect(await waitUntil { gate.isWaiting })
        gate.resume(RedpenCommandResult(succeeded: false, detail: "redpen exited with status 1",
                                        output: "redpen: tidy: failed to archive a.md (left in place)\narchived 0 · deleted 0 · plumbing cleared 0 · capped 0\n"))
        #expect(await waitUntil { !store.isTidying })
        #expect(store.tidyNotice?.ok == false)
        #expect(store.tidyNotice?.text.hasPrefix("Tidy failed") == true)
        #expect(refreshes == 2)
    }

    // MARK: Handoff

    private func waitingReviews(_ store: ReviewStore) async -> [Review] {
        await store.refresh()
        return store.reviews(in: .waitingForYou)
    }

    @Test func handoffRecordsOnlyDeliveredGroupsAndNothingOnFailure() async throws {
        let fixture = try StoreFixture()
        defer { fixture.remove() }
        try fixture.writeReview("a.md", worktree: "/wt/one")
        try fixture.writeReview("b.md", worktree: "/wt/two")
        var confirmations: [DeliveryConfirmation] = []
        var seenBatches: [[HandoffBatch]] = []
        let store = ReviewStore(home: fixture.home, configPath: fixture.config,
                                runCommand: { _ in RedpenCommandResult(succeeded: true, detail: "", output: "") },
                                validateCheckout: { _ in nil },
                                deliver: { batches, _, _ in seenBatches.append(batches); return confirmations })
        let reviews = await waitingReviews(store)
        #expect(reviews.count == 2)
        let logURL = fixture.queueDir.appendingPathComponent("dispatched.json")

        // Total failure: nothing recorded, still retryable.
        confirmations = [.failed("Couldn't copy the command"), .failed("Couldn't copy the command")]
        let failed = await store.handoff(reviews: reviews, backend: backend, delivery: .copy)
        #expect(failed?.text == "one · Couldn't copy the command · retry when ready · two · Couldn't copy the command · retry when ready")
        #expect(store.dispatchRecords.isEmpty)
        #expect(DispatchLog.load(at: logURL).records.isEmpty)

        // Partial terminal delivery: only the confirmed worktree is recorded.
        confirmations = [.opened("Terminal"), .failed("Terminal didn't open and the command couldn't be copied")]
        let partial = await store.handoff(reviews: reviews, backend: backend, delivery: .terminal)
        #expect(partial?.text == "one opened in Terminal · two · Terminal didn't open and the command couldn't be copied · retry when ready")
        let onDisk = DispatchLog.load(at: logURL).records
        #expect(Set(onDisk.keys) == [fixture.reportDir.appendingPathComponent("a.md").path])
        #expect(Set(store.dispatchRecords.keys) == Set(onDisk.keys))
        #expect(seenBatches.last?.map(\.cwd) == ["/wt/one", "/wt/two"])

        // Retry delivers only the still-unsent worktree and records it.
        confirmations = [.opened("Terminal")]
        let retry = await store.retryHandoff(try #require(partial))
        #expect(retry?.text == "two opened in Terminal")
        #expect(seenBatches.last?.map(\.cwd) == ["/wt/two"])
        #expect(DispatchLog.load(at: logURL).records.count == 2)

        // Everything recorded: no delivery attempted at all.
        seenBatches = []
        #expect(await store.handoff(reviews: reviews, backend: backend, delivery: .copy) == .alreadyHandedOff)
        #expect(seenBatches.isEmpty)
    }

    @Test func retryRechecksOnlyFailedTerminalRoutesAndIgnoresReplacedReviews() async throws {
        let fixture = try StoreFixture()
        defer { fixture.remove() }
        try fixture.writeReview("opened.md", worktree: "/one")
        try fixture.writeReview("fallback.md", worktree: "/two")
        try fixture.writeReview("replaced.md", worktree: "/three")
        var attempts: [[String]] = []
        var checked: [String] = []
        let store = ReviewStore(home: fixture.home, configPath: fixture.config,
            validateCheckout: { checked.append($0.cwd); return nil },
            deliver: { batches, delivery, _ in
                #expect(delivery == .terminal)
                attempts.append(batches.map(\.cwd))
                return batches.map { $0.cwd == "/one" || attempts.count > 1 ? .opened("Terminal") : .fallbackCopy("Terminal") }
            })
        let first = await store.handoff(reviews: waitingReviews(store), backend: backend, delivery: .terminal)
        try fixture.writeReview("replaced.md", worktree: "/new")
        checked = []
        let retry = await store.retryHandoff(try #require(first))
        #expect(attempts.last == ["/two"])
        #expect(checked == ["/two"])
        #expect(retry?.retry == nil)
        #expect(await store.retryHandoff(try #require(first)) == nil)
        #expect(attempts.count == 2)
    }

    @Test func handoffReportsDeliveredButUnrecordedWhenLogCannotBeSaved() async throws {
        let fixture = try StoreFixture()
        defer { fixture.remove() }
        try fixture.writeReview("a.md", worktree: "/wt/one")
        // Make dispatched.json unwritable by putting a directory in its place.
        let logURL = fixture.queueDir.appendingPathComponent("dispatched.json")
        try FileManager.default.createDirectory(at: logURL, withIntermediateDirectories: true)
        let store = ReviewStore(home: fixture.home, configPath: fixture.config,
                                runCommand: { _ in RedpenCommandResult(succeeded: true, detail: "", output: "") },
                                validateCheckout: { _ in nil },
                                deliver: { batches, _, _ in batches.map { _ in .copied } })
        let reviews = await waitingReviews(store)
        let outcome = await store.handoff(reviews: reviews, backend: backend, delivery: .copy)
        #expect(outcome?.text == "Paste the copied command for one · couldn’t save the hand-off record")
        #expect(outcome?.ok == false)
        #expect(store.dispatchRecords.isEmpty)   // still shown as unsent, so it can be retried
    }

    /// A copied command may never be pasted, so only a review opened in a
    /// session leaves the menu bar count.
    @Test func onlyReviewsOpenedInASessionLeaveTheCount() async throws {
        let fixture = try StoreFixture()
        defer { fixture.remove() }
        try fixture.writeReview("a.md", worktree: "/wt/one")
        try fixture.writeReview("b.md", worktree: "/wt/two")
        let store = ReviewStore(home: fixture.home, configPath: fixture.config,
                                runCommand: { _ in RedpenCommandResult(succeeded: true, detail: "", output: "") })
        let reviews = await waitingReviews(store)
        #expect(reviews.count == 2)
        var log = DispatchLog()
        log.add(path: reviews[0].url.path, backendID: "claude", at: Date(), delivery: "copy")
        log.add(path: reviews[1].url.path, backendID: "claude", at: Date(), delivery: "terminal")
        try log.save(at: fixture.queueDir.appendingPathComponent("dispatched.json"))
        await store.refresh()
        #expect(store.waitingCount == 1)
        #expect(store.isWithAgent(reviews[0]) == false)
        #expect(store.isWithAgent(reviews[1]) == true)
    }

    @Test func handoffDoesNothingWhileSharedLockIsHeldAndSucceedsAfterRelease() async throws {
        let fixture = try StoreFixture()
        defer { fixture.remove() }
        try fixture.writeReview("a.md", worktree: "/wt/one")
        var deliveries = 0
        let store = ReviewStore(home: fixture.home, configPath: fixture.config,
                                runCommand: { _ in RedpenCommandResult(succeeded: true, detail: "", output: "") },
                                validateCheckout: { _ in nil },
                                deliver: { batches, _, _ in deliveries += 1; return batches.map { _ in .copied } })
        let reviews = await waitingReviews(store)
        #expect(reviews.count == 1)

        // Another process (here: another descriptor) holds the CLI's lock.
        let holder = try #require(ConsolidationLock.acquire(in: fixture.queueDir))
        #expect(await store.handoff(reviews: reviews, backend: backend, delivery: .copy) == .reviewsBusy)
        #expect(deliveries == 0)
        #expect(store.dispatchRecords.isEmpty)

        holder.release()
        #expect(await store.handoff(reviews: reviews, backend: backend, delivery: .copy)?.text == "Paste the copied command for one")
        #expect(deliveries == 1)
        #expect(store.dispatchRecords.count == 1)
    }

    @Test func handoffRefreshesOnlyAfterReleasingTheLock() async throws {
        let fixture = try StoreFixture()
        defer { fixture.remove() }
        try fixture.writeReview("a.md", worktree: "/wt/one")
        var lockFreeDuringRefresh: [Bool] = []
        var lockFreeDuringDelivery: [Bool] = []
        let queueDir = fixture.queueDir
        let store = ReviewStore(home: fixture.home, configPath: fixture.config,
                                runCommand: { _ in RedpenCommandResult(succeeded: true, detail: "", output: "") },
                                validateCheckout: { _ in nil },
                                deliver: { batches, _, _ in
            // While delivering, the store must still hold the lock.
            let probe = ConsolidationLock.acquire(in: queueDir)
            lockFreeDuringDelivery.append(probe != nil); probe?.release()
            return batches.map { _ in .copied }
        })
        let reviews = await waitingReviews(store)
        store.refreshHook = {
            // The refresh that follows a handoff must run after the lock is released.
            let probe = ConsolidationLock.acquire(in: queueDir)
            lockFreeDuringRefresh.append(probe != nil); probe?.release()
        }
        #expect(await store.handoff(reviews: reviews, backend: backend, delivery: .copy)?.text == "Paste the copied command for one")
        #expect(lockFreeDuringDelivery == [false])
        #expect(lockFreeDuringRefresh == [true])
    }
}

extension ReviewStoreCommandTests {
    @Test func handoffAgainIsExplicitAndPersistsActualDeliveryKind() async throws {
        let fixture = try StoreFixture()
        defer { fixture.remove() }
        try fixture.writeReview("a.md", worktree: "/wt/one")
        var count = 0
        let store = ReviewStore(home: fixture.home, configPath: fixture.config,
            runCommand: { _ in RedpenCommandResult(succeeded: true, detail: "stub", output: "") },
            validateCheckout: { _ in nil },
            deliver: { batches, _, _ in count += 1; return batches.map { _ in .copied } })
        await store.refresh()
        let reviews = store.reviews
        #expect(await store.handoff(reviews: reviews, backend: backend, delivery: .copy)?.text == "Paste the copied command for one")
        #expect(store.dispatchRecords.values.first?.delivery == "copy")
        // A copy may never have been pasted, so it stays waiting and can be handed off again.
        #expect(!store.isWithAgent(reviews[0]))
        #expect(await store.handoff(reviews: reviews, backend: backend, delivery: .copy)?.text == "Paste the copied command for one")
        #expect(count == 2)
        #expect(await store.handoff(reviews: reviews, backend: backend, delivery: .copy, again: true)?.text == "Paste the copied command for one")
        #expect(count == 3)
    }

    @Test func handoffValidatesFreshMetadataUnderLock() async throws {
        let fixture = try StoreFixture()
        defer { fixture.remove() }
        try fixture.writeReview("a.md", worktree: "/original")
        var validated: [String] = []
        let store = ReviewStore(home: fixture.home, configPath: fixture.config,
            runCommand: { _ in RedpenCommandResult(succeeded: true, detail: "stub", output: "") },
            validateCheckout: { review in
                let probe = ConsolidationLock.acquire(in: fixture.queueDir)
                #expect(probe == nil)
                probe?.release()
                validated.append(review.cwd)
                return "Checkout unavailable"
            }, deliver: { _ , _, _ in Issue.record("Should not deliver unavailable checkout"); return [] })
        await store.refresh()
        let stale = store.reviews
        try fixture.writeReview("a.md", worktree: "/replacement")
        #expect(await store.handoff(reviews: stale, backend: backend, delivery: .copy)?.text == "replacement · Checkout unavailable · retry when ready")
        #expect(validated == ["/replacement"])
        #expect(store.dispatchRecords.isEmpty)
        #expect(store.commandNotice?.ok == false)
    }
}

extension ReviewStoreCommandTests {
    /// Suspend inside the same open-file path as NSWorkspace, after the script exists.
    /// The main actor must still accept input and the shared lock must stay held.
    @Test(arguments: [true, false])
    func terminalWaitsForOpenAndRejectsASecondSend(openSucceeds: Bool) async throws {
        let fixture = try StoreFixture()
        defer { fixture.remove() }
        let checkout = fixture.root.appendingPathComponent("Search")
        try FileManager.default.createDirectory(at: checkout, withIntermediateDirectories: false)
        let url = try fixture.writeReview("search.md", worktree: checkout.path)
        let gate = RunnerGate()
        var copied: [String] = []
        let store = ReviewStore(home: fixture.home, configPath: fixture.config, validateCheckout: { _ in nil },
            deliver: { batches, _, _ in
                await TerminalLauncher.deliver(batches: batches, delivery: .terminal, terminal: .terminal,
                    copyCommand: { copied.append($0); return true },
                    runInTerminal: { command in
                        await TerminalLauncher.openCommandFile(command, terminal: .terminal) { application, file in
                            let response = await gate.wait([application.path, file.path])
                            if !response.succeeded { throw CocoaError(.fileReadUnknown) }
                            // The stub terminal acknowledges a completed command without launching an agent.
                            try "123\nexit=0\n".write(to: file.appendingPathExtension("status"), atomically: false, encoding: .utf8)
                        }
                    }, openTerminal: { _, _ in false })
            })
        await store.refresh()
        let reviews = store.reviews
        let pending = Task { await store.handoff(reviews: reviews, backend: backend, delivery: .terminal) }
        #expect(await waitUntil { gate.isWaiting })
        guard let call = gate.calls.first, call.count == 2 else { return }
        defer { try? FileManager.default.removeItem(atPath: call[1]) }
        #expect(call[0].hasSuffix("/Terminal.app"))
        #expect(FileManager.default.fileExists(atPath: call[0]))
        #expect(FileManager.default.fileExists(atPath: call[1]))
        #expect(store.isHandingOff && store.waitingCount == 1)
        #expect(DispatchLog.load(at: fixture.queueDir.appendingPathComponent("dispatched.json")).records.isEmpty)
        #expect(ConsolidationLock.acquire(in: fixture.queueDir) == nil)
        #expect(await store.handoff(reviews: reviews, backend: backend, delivery: .terminal, again: true) == .reviewsBusy)
        gate.resume(RedpenCommandResult(succeeded: openSucceeds, detail: "", output: ""))
        _ = await pending.value
        #expect(!store.isHandingOff)
        #expect(gate.calls.count == 1)
        #expect(store.dispatchRecords[url.path]?.delivery == (openSucceeds ? "terminal" : "copy"))
        #expect(store.waitingCount == (openSucceeds ? 0 : 1))
        #expect(copied.count == (openSucceeds ? 0 : 1))
        if !openSucceeds {
            #expect(!FileManager.default.fileExists(atPath: call[1]))
            #expect(store.notice?.text.contains("paste its copied command") == true)
        }
    }

    @Test(arguments: [true, false])
    func mixedCheckoutNoticeNamesTheCopyInEitherOrder(firstOpens: Bool) async throws {
        let fixture = try StoreFixture()
        defer { fixture.remove() }
        try fixture.writeReview("a.md", worktree: "/wt/Export")
        try fixture.writeReview("b.md", worktree: "/wt/Search")
        let opened = firstOpens ? "Export" : "Search"
        let copied = firstOpens ? "Search" : "Export"
        var clipboard: [String] = []
        let store = ReviewStore(home: fixture.home, configPath: fixture.config, validateCheckout: { _ in nil },
            deliver: { batches, _, _ in
                await TerminalLauncher.deliver(batches: batches, delivery: .terminal, terminal: .iterm,
                    copyCommand: { clipboard.append($0); return true }, runInTerminal: { $0.contains("/wt/" + opened) },
                    openTerminal: { _, _ in false })
            })
        let reviews = await waitingReviews(store)
        let notice = await store.handoff(reviews: reviews, backend: backend, delivery: .terminal)
        #expect(notice?.text.contains(opened + " opened in iTerm") == true)
        #expect(notice?.text.contains("couldn’t open " + copied + " · paste its copied command") == true)
        #expect(clipboard.count == 1)
        #expect(clipboard.first?.contains("/wt/" + copied) == true)
        #expect(store.waitingCount == 1)
    }

    @Test func projectTitleCountsOnlyReviewsItWillSend() async throws {
        let fixture = try StoreFixture()
        defer { fixture.remove() }
        try fixture.writeReview("ready.md", worktree: "/wt/Project")
        let disputed = try fixture.writeReview("disputed.md", worktree: "/wt/Project")
        let text = try String(contentsOf: disputed, encoding: .utf8)
            .replacingOccurrences(of: "clean: false", with: "clean: false\nwaiting_reason: disputed_high")
        try text.write(to: disputed, atomically: true, encoding: .utf8)
        let store = ReviewStore(home: fixture.home, configPath: fixture.config, validateCheckout: { _ in nil },
            deliver: { batches, _, _ in batches.map { _ in .opened("iTerm") } })
        let group = try #require(ReviewGrouping.byProject(await waitingReviews(store)).first)
        #expect(group.reviews.count == 2)
        let row = ProjectRow(group: group, handedOff: false, expanded: false, onToggle: {})
        #expect(row.handoffTitle(records: store.dispatchRecords, backend: backend)
                == "Hand Off Review to Claude (1 Disputed Held Back)")
        let sentRow = ProjectRow(group: group, handedOff: true, expanded: false, onToggle: {})
        #expect(sentRow.handoffTitle(records: store.dispatchRecords, backend: backend)
                == "Hand Off Again (1 Disputed Held Back)")
    }

    @Test func projectOffersAndSendsACopyAndAnUntouchedReview() async throws {
        let fixture = try StoreFixture()
        defer { fixture.remove() }
        let copied = try fixture.writeReview("copied.md", worktree: "/wt/Project")
        let fresh = try fixture.writeReview("new.md", worktree: "/wt/Project")
        try fixture.writeReview("opened.md", worktree: "/wt/Project")
        var log = DispatchLog()
        log.add(path: copied.path, backendID: backend.id, at: Date(), delivery: "copy")
        log.add(path: fixture.reportDir.appendingPathComponent("opened.md").path,
                backendID: backend.id, at: Date(), delivery: "terminal")
        try log.save(at: fixture.queueDir.appendingPathComponent("dispatched.json"))
        var deliveries: [HandoffBatch] = []
        let store = ReviewStore(home: fixture.home, configPath: fixture.config, validateCheckout: { _ in nil },
            deliver: { batches, _, _ in deliveries += batches; return batches.map { _ in .opened("iTerm") } })
        let all = await waitingReviews(store)
        let waiting = try #require(ReviewGrouping.byProject(all.filter { !store.isWithAgent($0) }).first)
        let sent = try #require(ReviewGrouping.byProject(all.filter { store.isWithAgent($0) }).first)
        let row = ProjectRow(group: waiting, handedOff: false, expanded: false, onToggle: {})
        #expect(row.handoffTitle(records: store.dispatchRecords, backend: backend) == "Hand Off 2 Reviews to Claude")
        #expect(row.accessibilitySummary.contains("2 waiting"))
        let sentRow = ProjectRow(group: sent, handedOff: true, expanded: false, onToggle: {})
        #expect(sentRow.accessibilitySummary.contains("1 handed off"))
        #expect(sentRow.handoffTitle(records: store.dispatchRecords, backend: backend) == "Hand Off All Again")
        _ = await store.handoff(reviews: waiting.reviews, backend: backend, delivery: .terminal)
        #expect(deliveries.count == 1)
        #expect(Set(deliveries.flatMap(\.reviewPaths)) == [copied.path, fresh.path])
        #expect(store.waitingCount == 0)
        _ = await store.handoff(reviews: sent.reviews, backend: backend, delivery: .terminal, again: true)
        #expect(deliveries.last?.reviewPaths == sent.reviews.map { $0.url.path })
    }

    @Test func largerBatchKeepsTheLeaseAndClipboardFailureReasons() async throws {
        let fixture = try StoreFixture()
        defer { fixture.remove() }
        for name in ["Search", "Export", "Import", "Build"] {
            try fixture.writeReview(name + ".md", worktree: "/wt/" + name)
        }
        var writes = 0
        let store = ReviewStore(home: fixture.home, configPath: fixture.config, validateCheckout: { _ in nil },
            deliver: { batches, _, _ in
                await TerminalLauncher.deliver(batches: batches, delivery: .terminal, terminal: .iterm,
                    copyCommand: { _ in writes += 1; return false }, runInTerminal: { $0.contains("/wt/Search") },
                    openTerminal: { _, _ in false },
                    leaseHolder: { $0.hasSuffix("/Build") ? "In use until 11:33" : nil })
            })
        let notice = await store.handoff(reviews: waitingReviews(store), backend: backend, delivery: .terminal)
        #expect(notice?.text == "1 opened · 3 to retry")
        #expect(notice?.details.count == 4)
        #expect(notice?.details.contains("Build · In use until 11:33 · retry when ready") == true)
        #expect(notice?.details.contains("Export · Choose a checkout to copy its command · retry when ready") == true)
        #expect(notice?.details.contains("Import · Choose a checkout to copy its command · retry when ready") == true)
        #expect(writes == 0)
        #expect(store.waitingCount == 3)
    }
}
