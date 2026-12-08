import Foundation
import Combine
import Darwin
import RedpenBarCore

/// The CLI holds this advisory lock while consolidating. Handoffs use the same lock
/// so a report cannot be dispatched after the CLI's final eligibility check.
struct ConsolidationLock {
    let descriptor: Int32

    static func acquire(in queueDir: URL) -> ConsolidationLock? {
        let file = queueDir.appendingPathComponent(".consolidate.lock")
        let descriptor = file.path.withCString {
            Darwin.open($0, O_RDWR | O_CREAT | O_CLOEXEC | O_NOFOLLOW, mode_t(0o600))
        }
        guard descriptor >= 0 else { return nil }

        var opened = stat()
        var onDisk = stat()
        let inspected = file.path.withCString { Darwin.lstat($0, &onDisk) == 0 }
        guard Darwin.fstat(descriptor, &opened) == 0,
              inspected,
              (opened.st_mode & S_IFMT) == S_IFREG,
              (onDisk.st_mode & S_IFMT) == S_IFREG,
              opened.st_dev == onDisk.st_dev,
              opened.st_ino == onDisk.st_ino,
              opened.st_nlink == 1,
              opened.st_uid == Darwin.geteuid(),
              Darwin.fchmod(descriptor, mode_t(0o600)) == 0,
              flock(descriptor, LOCK_EX | LOCK_NB) == 0 else {
            _ = Darwin.close(descriptor)
            return nil
        }
        return ConsolidationLock(descriptor: descriptor)
    }

    func release() {
        _ = flock(descriptor, LOCK_UN)
        _ = Darwin.close(descriptor)
    }
}

/// Outcome of a menu action, for the panel's one-line notice. `undo` marks the
/// archive notice, which offers Undo in place.
struct TidyNotice: Hashable {
    let text: String
    let ok: Bool
    var undo = false
    var details: [String] = []
    var retry: HandoffRetry?
}

struct HandoffRetry: Hashable {
    struct Target: Hashable {
        let checkout: String
        let branch: String
        let record: DispatchRecord?

        init(_ review: Review, log: DispatchLog) {
            checkout = review.resolvedCwd()
            branch = review.branch
            record = log.records[review.url.path]
        }
    }
    let targets: [String: Target]
    let backend: Backend
    let delivery: Delivery
    let terminal: TerminalKind
    let again: Bool
}

/// Something about RedPen itself, not a review, that needs the user's action.
struct HealthAttention: Equatable {
    let title: String
    let lines: [String]
}

@MainActor
final class ReviewStore: ObservableObject {
    typealias CommandRunner = @Sendable (_ arguments: [String]) async -> RedpenCommandResult
    typealias LockAcquirer = (URL) -> ConsolidationLock?
    typealias Deliverer = @MainActor ([HandoffBatch], Delivery, TerminalKind) async -> [DeliveryConfirmation]

    @Published private(set) var reviews: [Review] = []
    @Published private(set) var dispatchRecords: [String: DispatchRecord] = [:]
    @Published private(set) var signals = ReviewSignals()
    @Published private(set) var consolidatingProjects: Set<String> = []
    @Published private(set) var isHandingOff = false
    @Published private(set) var isTidying = false
    @Published private(set) var tidyNotice: TidyNotice?
    @Published private(set) var commandNotice: TidyNotice?
    @Published private(set) var isWorking = false
    @Published private(set) var health: ReviewHealth?
    private typealias ArchivedReview = (source: URL, destination: URL, dispatch: DispatchRecord?)
    @Published private var archivedReviews: [ArchivedReview] = []
    var canUndoArchive: Bool { !archivedReviews.isEmpty }
    private var started = false
    private var checkingHealth = false
    private var healthAgain = false
    private var scanning = false
    private var scanAgain = false
    private var scanGeneration = 0

    let leaseAlerts = LeaseAlerts()
    @Published private(set) var pausedProjects: Set<String> = []
    private var paths: ReviewPaths
    private var watcher: FolderWatcher?
    private let configPath: URL
    private let home: URL
    private let runCommand: CommandRunner
    private let acquireLock: LockAcquirer
    private let deliver: Deliverer
    private let validateCheckout: (Review) -> String?
    private let validateCapture: @Sendable (Review) -> String?
    /// Test seam: called at the start of every `refresh()`.
    var refreshHook: (() -> Void)?

    private var dispatchLogURL: URL { paths.queueDir.appendingPathComponent("dispatched.json") }

    @Published private(set) var handoffSettings: HandoffSettings
    @Published private(set) var hookErrorDetails: [String] = []
    @Published private(set) var captureDiagnostics: [CaptureDiagnostic] = []
    @Published private(set) var unreadableReports: [String] = []

    nonisolated private static func readHandoffSettings(config: URL, home: URL) -> HandoffSettings {
        let text = (try? String(contentsOf: config, encoding: .utf8)) ?? ""
        return HandoffSettings.read(text: text, home: home, available: SettingsStore.availableBackends(home: home))
    }

    /// The installed CLI, run off the main actor.
    static func installedCommandRunner(home: URL) -> CommandRunner {
        let executable = RedpenCommandRunner.installedExecutable(home: home)
        return { arguments in
            await RedpenCommandRunner.run(executable: executable, arguments: arguments)
        }
    }

    init(home: URL = FileManager.default.homeDirectoryForCurrentUser,
         configPath: URL? = nil,
         runCommand: CommandRunner? = nil,
         acquireLock: @escaping LockAcquirer = ConsolidationLock.acquire(in:),
         validateCheckout: @escaping (Review) -> String? = CheckoutValidation.failure(for:),
         validateCapture: @escaping @Sendable (Review) -> String? = { CheckoutValidation.captureFailure(for: $0) },
         deliver: @escaping Deliverer = TerminalLauncher.deliver(batches:delivery:terminal:)) {
        self.home = home
        self.configPath = configPath ?? ReviewConfig.configURL(home: home)
        self.runCommand = runCommand ?? ReviewStore.installedCommandRunner(home: home)
        self.acquireLock = acquireLock
        self.deliver = deliver
        self.validateCheckout = validateCheckout
        self.validateCapture = validateCapture
        self.handoffSettings = Self.readHandoffSettings(config: self.configPath, home: home)
        self.paths = ReviewConfig.resolve(configPath: self.configPath, home: home)
    }

    func start() {
        guard !started else { return }
        started = true
        leaseAlerts.start()
        refreshInBackground()
        startWatching()
        Task { await refreshHealth() }
    }

    private func startWatching() {
        watcher = FolderWatcher(paths: [paths.reportDir, paths.queueDir, configPath.deletingLastPathComponent()]) { [weak self] in
            self?.refreshInBackground()
        }
        watcher?.start()
    }

    func refreshInBackground() {
        guard !scanning else { scanAgain = true; return }
        scanning = true
        Task {
            await refresh()
            scanning = false
            if scanAgain { scanAgain = false; refreshInBackground() }
            if started { await refreshHealth() }
        }
    }

    func statistics(days: Int) async throws -> ReviewStatistics {
        let result = await runCommand(["stats", "--json", "--days", String(days)])
        return try await Task.detached(priority: .utility) {
            try ReviewStatistics.decode(result, days: days)
        }.value
    }

    func refreshHealth() async {
        // A request made mid-check would otherwise be lost, leaving a stale
        // warning on screen until something else changed.
        guard !checkingHealth else { healthAgain = true; return }
        checkingHealth = true
        var reported: ReviewHealth
        repeat {
            healthAgain = false
            reported = ReviewHealth.from(await runCommand(["health", "--json"]))
        } while healthAgain
        checkingHealth = false
        if hasHookDiagnostics {
            health = ReviewHealth(status: "intervention_required", summary: "Capture needs attention",
                details: reported.details + hookErrorDetails.filter { !reported.details.contains($0) })
        } else if signals.failedCount > 0 && !reported.needsAttention {
            health = ReviewHealth(status: "intervention_required", summary: "Review needs attention",
                details: reported.details + ["\(signals.failedCount) failed job(s) remain available to retry or dismiss."])
        } else {
            health = reported
        }
    }

    func refresh() async {
        scanGeneration += 1
        let generation = scanGeneration
        let config = configPath
        let home = home
        refreshHook?()
        let result = await Task.detached(priority: .utility) {
            let snapshot = ReviewConfig.resolve(configPath: config, home: home)
            var unreadable: [String] = []
            let reviews = ReviewScanner.scan(paths: snapshot, now: Date()) { unreadable.append($0.path) }
            let signals = ReviewScanner.signals(paths: snapshot, reviews: reviews, now: Date())
            let log = DispatchLog.load(at: snapshot.queueDir.appendingPathComponent("dispatched.json"))
            let diagnostics = Self.readDiagnostics(at: snapshot.queueDir.appendingPathComponent("logs/hook-errors.log"))
            let paused = try? Self.readPausedProjects(at: snapshot.queueDir.appendingPathComponent("paused-projects.txt"))
            return (reviews: reviews, signals: signals, log: log, diagnostics: diagnostics, paused: paused,
                    settings: Self.readHandoffSettings(config: config, home: home), unreadable: unreadable, paths: snapshot)
        }.value
        guard generation == scanGeneration else { return }
        if result.paths != paths {
            watcher?.stop()
            paths = result.paths
            archivedReviews = []
            if started { startWatching() }
        }
        // A scan cannot distinguish deleted reports from a temporarily unavailable volume.
        // Keep dispatch history; only rows in this snapshot can display its badges.
        dispatchRecords = result.log.records
        (hookErrorDetails, captureDiagnostics) = result.diagnostics
        if let paused = result.paused { pausedProjects = paused }
        handoffSettings = result.settings
        unreadableReports = result.unreadable
        signals = result.signals
        reviews = result.reviews
    }

    /// Build the command(s) for the given reviews, deliver them (clipboard or
    /// terminal), and record only the reviews whose command was confirmed
    /// delivered so the rows show a truthful "sent" badge. A project group can
    /// span multiple git worktrees, so one command is built per distinct
    /// working directory and each is recorded on its own result.
    @discardableResult
    func handoff(reviews: [Review], backend: Backend, delivery: Delivery, again: Bool = false) async -> TidyNotice? {
        await handoff(paths: Set(reviews.map { $0.url.path }), backend: backend, delivery: delivery,
                      terminal: handoffSettings.terminal, again: again, retry: nil)
    }

    @discardableResult
    func retryHandoff(_ notice: TidyNotice) async -> TidyNotice? {
        guard notice == commandNotice, let retry = notice.retry else { return nil }
        return await handoff(paths: Set(retry.targets.keys), backend: retry.backend, delivery: retry.delivery,
                             terminal: retry.terminal, again: retry.again, retry: retry)
    }

    private func handoff(paths requested: Set<String>, backend: Backend, delivery: Delivery,
                         terminal: TerminalKind, again: Bool, retry: HandoffRetry?) async -> TidyNotice? {
        guard !requested.isEmpty else { return nil }
        defer { if started { refreshInBackground() } }
        guard !isHandingOff, consolidatingProjects.isEmpty,
              let lock = acquireLock(paths.queueDir) else {
            var busy = TidyNotice.reviewsBusy
            busy.retry = retry
            commandNotice = busy
            return busy
        }

        isHandingOff = true
        defer { isHandingOff = false }
        var outcome: TidyNotice
        do {
            // Held across rescan -> filter unsent -> deliver -> save, so the CLI
            // cannot consolidate these reports mid-handoff and another window
            // cannot hand them off in between.
            defer { lock.release() }

            // The menu's snapshot can predate a consolidation that moved these
            // reports into superseded/, so rescan under the lock and keep only
            // the reviews still on disk — a command for a removed file is one
            // the agent cannot run.
            let log = DispatchLog.load(at: dispatchLogURL)
            let snapshot = paths
            let scanned = await Task.detached { ReviewScanner.waiting(in: snapshot.reportDir, now: Date()) }.value
            guard paths == snapshot else { return .reviewsBusy }
            let present = scanned.filter {
                requested.contains($0.url.path)
                    && (retry == nil || retry?.targets[$0.url.path] == HandoffRetry.Target($0, log: log))
            }
            guard !present.isEmpty else {
                commandNotice = TidyNotice(text: "Reviews changed · refresh and try again", ok: false)
                return commandNotice
            }

            let logURL = dispatchLogURL
            let result = await HandoffCoordinator.run(
                reviews: present, existing: log, backendID: backend.id,
                prefix: backend.prefix, implementedDir: paths.implementedDir.path, now: Date(),
                again: again, validate: validateCheckout,
                deliver: { batches in await self.deliver(batches, delivery, terminal) },
                save: { try $0.save(at: logURL) })
            if result.status == .deliveredButUnrecorded {
                NSLog("redpen-bar: handoff delivered but the dispatch log could not be saved; the reviews remain retryable")
            }
            outcome = .handoff(result)
            let fallback = Set(result.checkouts.compactMap { checkout -> String? in
                if case .fallbackCopy = checkout.confirmation { return checkout.cwd }
                return nil
            })
            let delivered = Set(result.deliveredPaths)
            let failed = Set(result.failedPaths)
            let retryable = present.filter {
                failed.contains($0.url.path) || (delivered.contains($0.url.path) && fallback.contains($0.resolvedCwd()))
            }
            if !retryable.isEmpty {
                let targets = Dictionary(uniqueKeysWithValues: retryable.map { ($0.url.path, HandoffRetry.Target($0, log: result.log)) })
                outcome.retry = HandoffRetry(targets: targets, backend: backend, delivery: delivery, terminal: terminal, again: again)
            }
        }

        // After the lock is released: refresh may itself take the lock to
        // prune the dispatch log, and must never nest inside our hold.
        await refresh()
        commandNotice = outcome
        return outcome
    }

    /// Consolidate one project through the installed CLI. The CLI owns report
    /// selection and all filesystem changes; the app only prevents duplicate
    /// launches and refreshes its snapshot after the command has completed.
    func consolidate(group: ProjectGroup) async -> RedpenCommandResult? {
        let sentPaths = Set(dispatchRecords.keys)
        guard consolidatingProjects.isEmpty,
              ReviewGrouping.canConsolidate(group.reviews, sentPaths: sentPaths),
              consolidatingProjects.insert(group.project).inserted else { return nil }
        defer { consolidatingProjects.remove(group.project) }
        let result = await runCommand(["consolidate", "--project", group.project])
        if !result.succeeded {
            NSLog("redpen-bar: consolidation failed for \(group.project): \(result.conciseOutput ?? result.detail)")
        }
        await refresh()
        return result
    }

    /// Run `redpen tidy` without blocking the menu. Returns immediately; the
    /// busy flag and the outcome notice are published as the child progresses,
    /// and the reviews are rescanned once it has finished.
    func runTidy() {
        guard !isTidying else { return }
        isTidying = true
        tidyNotice = nil
        Task {
            let result = await runCommand(["tidy"])
            let text = result.conciseOutput ?? result.detail
            tidyNotice = TidyNotice(text: result.succeeded ? text : "Tidy failed · \(text)",
                                    ok: result.succeeded)
            await refresh()
            isTidying = false
        }
    }

    /// The panel shows one notice at a time: the latest command outcome, else Tidy's.
    var notice: TidyNotice? { commandNotice ?? tidyNotice }

    func dismissNotice() {
        commandNotice = nil
        tidyNotice = nil
    }

    /// Lets views report the outcome of their own actions (copies, folder opens)
    /// through the same notice slot as store commands.
    func post(_ text: String, ok: Bool) {
        commandNotice = TidyNotice(text: text, ok: ok)
    }

    func retryFailed(_ review: Review) async {
        guard review.stage == .failed else { return }
        await perform(["retry", review.url.lastPathComponent], action: "Retry")
    }

    func dismissFailed(_ review: Review) async {
        guard review.stage == .failed else { return }
        await perform(["dismiss", review.url.lastPathComponent], action: "Dismiss")
    }

    func captureNow(review: Review) async {
        guard !isWorking else { return }
        isWorking = true
        let validate = validateCapture
        let failure = await Task.detached { validate(review) }.value
        isWorking = false
        if let failure {
            commandNotice = TidyNotice(text: failure, ok: false)
            return
        }
        await captureNow(project: review.cwd)
    }

    func captureNow(project: String) async {
        await perform(["capture", "--project", project, "--now"], action: "Review now")
    }

    private func perform(_ arguments: [String], action: String) async {
        guard !isWorking else { return }
        isWorking = true
        defer { isWorking = false }
        let result = await runCommand(arguments)
        commandNotice = TidyNotice(text: result.succeeded ? (result.conciseOutput ?? result.detail)
            : "\(action) failed · \(result.conciseOutput ?? result.detail)", ok: result.succeeded)
        await refresh()
        if started { await refreshHealth() }
    }

    @discardableResult
    func archive(_ review: Review) async -> TidyNotice {
        await dismissReviews { current, _ in
            current.url == review.url && current.project == review.project && review.stage == .waitingForYou
        }
    }

    @discardableResult
    func dismissAll(in group: ProjectGroup) async -> TidyNotice {
        let selected = Set(group.reviews.map(\.id))
        let project = group.project
        return await dismissReviews { review, record in
            review.project == project && selected.contains(review.id) && record?.isWithAgent != true
        }
    }

    private func dismissReviews(where selected: @escaping @Sendable (Review, DispatchRecord?) -> Bool) async -> TidyNotice {
        guard let lock = acquireLock(paths.queueDir) else {
            commandNotice = .reviewsBusy
            return .reviewsBusy
        }
        let snapshot = paths
        let fallbackRecords = dispatchRecords
        let logURL = dispatchLogURL
        let (moved, failures) = await Task.detached {
            let log = DispatchLog.load(at: logURL)
            var moved: [ArchivedReview] = []
            var failures: [String] = []
            for review in ReviewScanner.waiting(in: snapshot.reportDir, now: Date()) {
                let record = log.records[review.url.path] ?? fallbackRecords[review.url.path]
                guard selected(review, record) else { continue }
                do {
                    let destination = try ImplementedMover.move(review, into: snapshot.implementedDir)
                    moved.append((review.url, destination, record))
                } catch {
                    failures.append("\(review.url.lastPathComponent) · \(error.localizedDescription)")
                }
            }
            return (moved, failures)
        }.value
        if paths == snapshot, !moved.isEmpty { archivedReviews = moved }
        lock.release()
        await refresh()
        let text = moved.count == 1 ? "Review dismissed" : "\(moved.count) reviews dismissed"
        let notice = TidyNotice(text: failures.isEmpty && moved.isEmpty ? "No matching reviews are still waiting" : text,
                                ok: !moved.isEmpty && failures.isEmpty, undo: !moved.isEmpty, details: failures)
        commandNotice = notice
        return notice
    }

    @discardableResult
    func undoArchive() async -> TidyNotice {
        guard canUndoArchive, let lock = acquireLock(paths.queueDir) else {
            let notice = TidyNotice(text: "Nothing available to undo, or reviews are busy", ok: false)
            commandNotice = notice
            return notice
        }
        let logURL = dispatchLogURL
        let batch = archivedReviews
        let snapshot = paths
        let (remaining, failures) = await Task.detached {
            var log = DispatchLog.load(at: logURL)
            var remaining: [ArchivedReview] = []
            var failures: [String] = []
            for review in batch {
                do {
                    guard ReviewFile.text(at: review.destination) != nil else { throw CocoaError(.fileReadUnknown) }
                    guard !FileManager.default.fileExists(atPath: review.source.path) else { throw CocoaError(.fileWriteFileExists) }
                    // Restore the dispatch record before making the review available again.
                    if let record = review.dispatch, log.records[record.path] == nil {
                        var updated = log
                        updated.add(path: record.path, backendID: record.backendID, at: record.at, delivery: record.delivery)
                        try updated.save(at: logURL)
                        log = updated
                    }
                    try FileManager.default.moveItem(at: review.destination, to: review.source)
                } catch {
                    remaining.append(review)
                    failures.append("\(review.source.lastPathComponent) · \(error.localizedDescription)")
                }
            }
            return (remaining, failures)
        }.value
        let restored = batch.count - remaining.count
        if paths == snapshot { archivedReviews = remaining }
        lock.release()
        await refresh()
        let notice = TidyNotice(text: restored == 1 ? "Review restored" : "\(restored) reviews restored",
                                ok: failures.isEmpty, undo: !remaining.isEmpty, details: failures)
        commandNotice = notice
        return notice
    }

    private var hookErrorLog: URL { paths.queueDir.appendingPathComponent("logs/hook-errors.log") }

    nonisolated private static func readDiagnostics(at url: URL) -> ([String], [CaptureDiagnostic]) {
        if let text = ReviewFile.text(at: url) {
            let details = text.split(whereSeparator: \.isNewline).suffix(3).map { String($0.prefix(1000)) }
            return (details, CaptureDiagnostics.parse(text))
        }
        var entry = stat()
        guard lstat(url.path, &entry) == 0 else { return ([], []) }
        let detail = "Capture diagnostics could not be read safely. Inspect or dismiss the diagnostic entry."
        return ([detail], [CaptureDiagnostic(date: nil, checkout: nil, title: detail, advice: nil, count: 1)])
    }

    var hasHookDiagnostics: Bool { !hookErrorDetails.isEmpty }

    /// Health problems other than those the panel already shows in place
    /// (capture problems, failed reviews) and other than routine status lines.
    var healthAttention: HealthAttention? {
        if !unreadableReports.isEmpty {
            return HealthAttention(title: "Couldn’t read waiting reviews", lines: unreadableReports)
        }
        guard let health, health.needsAttention else { return nil }
        let shownElsewhere = ["Capture errors need attention", "Capture diagnostics could not",
                              "failed job(s)", "Last completed review", "No review has completed yet",
                              "waiting for cooldown"]
        let lines = health.details.filter { line in
            !line.hasPrefix("[") && !shownElsewhere.contains { line.contains($0) }
        }
        if lines.isEmpty && (hasHookDiagnostics || signals.failedCount > 0) { return nil }
        let title: String
        if lines.contains(where: { $0.hasPrefix("Automatic review watcher is not loaded") }) {
            title = "Review watcher isn’t running"
        } else if health.status == "setup_incomplete", let problem = lines.first {
            title = problem.components(separatedBy: ";").first ?? health.summary
        } else {
            title = health.summary
        }
        var recovery = lines
        if health.status == "unavailable" {
            recovery.append("Run redpen status in a terminal, then refresh the menu.")
        } else if health.status == "setup_incomplete" && !lines.contains(where: { $0.contains("redpen install") }) {
            recovery.append("Run redpen install, then refresh the menu.")
        }
        return HealthAttention(title: title, lines: recovery)
    }
    var idleStatusLine: String {
        if let attention = healthAttention { return attention.title }
        guard health?.status == "ready_idle", !hasHookDiagnostics else { return healthSummary }
        if let clean = signals.lastCleanReview {
            let time = shortTime(clean.created)
            return "All caught up · last review was clean, \(time == "Yesterday" ? "yesterday" : time)"
        }
        return "All caught up"
    }

    var healthSummary: String {
        if hasHookDiagnostics { return "Capture needs attention" }
        if signals.failedCount > 0 { return "Review needs attention" }
        return health?.summary ?? "Checking review health"
    }

    /// Unlink only this diagnostic entry: never recurse through a directory or
    /// follow a substituted link, and leave failed-job evidence intact.
    func clearHookErrors() async {
        let removed = hookErrorLog.path.withCString { Darwin.unlink($0) }
        if removed == 0 || errno == ENOENT {
            commandNotice = TidyNotice(text: "Capture diagnostics dismissed", ok: true)
        } else {
            commandNotice = TidyNotice(text: "Couldn't dismiss capture diagnostics: \(String(cString: strerror(errno)))", ok: false)
        }
        await refresh()
        await refreshHealth()
    }

    private var pauseFile: URL { paths.queueDir.appendingPathComponent("paused-projects.txt") }

    nonisolated private static func readPausedProjects(at pauseFile: URL) throws -> Set<String> {
        if let text = ReviewFile.text(at: pauseFile) {
            return Set(text.split(separator: "\n").map(String.init))
        }
        var info = stat()
        if lstat(pauseFile.path, &info) != 0 && errno == ENOENT { return [] }
        throw CocoaError(.fileReadUnknown)
    }

    func setPaused(_ paused: Bool, project: String) {
        guard project.hasPrefix("/"), project.rangeOfCharacter(from: .controlCharacters) == nil else {
            post("This report has no valid project path.", ok: false)
            return
        }
        guard let lock = acquireLock(paths.queueDir) else { commandNotice = .reviewsBusy; return }
        defer { lock.release() }
        do {
            var updated = try Self.readPausedProjects(at: pauseFile)
            if paused { updated.insert(project) } else { updated.remove(project) }
            let text = updated.sorted().map { $0 + "\n" }.joined()
            guard text.utf8.count <= ReviewFile.maximumBytes else { throw CocoaError(.fileWriteOutOfSpace) }
            try text.write(to: pauseFile, atomically: true, encoding: .utf8)
            pausedProjects = updated
            post("Reviews \(paused ? "paused" : "resumed") for \(projectDisplayName(project))", ok: true)
        } catch {
            post("Couldn’t update paused projects · \(error.localizedDescription)", ok: false)
        }
    }

    func history(matching query: String) -> [Review] {
        let query = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let matches = reviews(in: .implemented).filter {
            query.isEmpty || $0.project.localizedCaseInsensitiveContains(query) || $0.branch.localizedCaseInsensitiveContains(query)
        }.sorted { ($0.created ?? .distantPast, $0.id) > ($1.created ?? .distantPast, $1.id) }
        return query.isEmpty ? Array(matches.prefix(25)) : matches
    }

    func reviews(in stage: Stage, checkout: String? = nil) -> [Review] {
        reviews.filter { $0.stage == stage && (checkout == nil || $0.resolvedCwd() == checkout) }
    }
    func waitingForYou(checkout: String? = nil, matching query: String = "") -> [Review] {
        reviews(in: .waitingForYou, checkout: checkout).filter { review in
            !isWithAgent(review) && (query.isEmpty || review.project.localizedCaseInsensitiveContains(query)
                || review.branch.localizedCaseInsensitiveContains(query)
                || review.headline?.localizedCaseInsensitiveContains(query) == true)
        }
    }
    func groups(for stage: Stage) -> [ProjectGroup] { ReviewGrouping.byProject(reviews(in: stage)) }
    /// Handed-off reviews are with an agent, so the menu bar counts only the rest.
    var waitingCount: Int { waitingForYou().count }
    /// A copied command may never be pasted, and the next copy replaces it on
    /// the clipboard, so only a delivery that reached a session counts as
    /// handed off.
    func isWithAgent(_ review: Review) -> Bool {
        dispatchRecords[review.url.path]?.isWithAgent == true
    }
    var menuBarAccessibilityLabel: String {
        let count = waitingCount
        return "RedPen, \(count) review\(count == 1 ? "" : "s") waiting" + (warningCount > 0 ? ", needs attention" : "")
    }
    var warningCount: Int {
        unreadableReports.count + (health?.needsAttention == true ? 1 : 0) + signals.failedCount + max(signals.hookErrorCount, hasHookDiagnostics ? 1 : 0)
    }
    var reportImplementedDir: URL { paths.implementedDir }
}
