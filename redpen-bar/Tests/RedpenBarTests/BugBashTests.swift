import Foundation
import Testing
import RedpenBarCore
@testable import RedpenBar

@MainActor
struct BugBashTests {
    @Test func unreadableConfigSurvivesSettingsEdit() throws {
        let f = try StoreFixture()
        defer { f.remove() }
        let original = Data([35, 163, 10])
        try original.write(to: f.config)
        let settings = SettingsStore(reviewStore: nil, home: f.home, configPath: f.config)
        settings.setUseCodex(true)
        #expect(try Data(contentsOf: f.config) == original)
        #expect(settings.configError != nil)
    }

    @Test func atomicWritesRespectManagedFiles() throws {
        let f = try StoreFixture()
        defer { f.remove() }
        let target = f.root.appendingPathComponent("dotfile")
        try FileManager.default.moveItem(at: f.config, to: target)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: target.path)
        try FileManager.default.createSymbolicLink(at: f.config, withDestinationURL: target)
        SettingsStore(reviewStore: nil, home: f.home, configPath: f.config).setUseCodex(true)
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: f.config.path) == target.path)
        #expect(try String(contentsOf: target).contains("REVIEW_USE_CODEX"))
        #expect(try FileManager.default.attributesOfItem(atPath: target.path)[.posixPermissions] as? Int == 0o600)
        let logURL = f.queueDir.appendingPathComponent("dispatched.json")
        let logTarget = f.root.appendingPathComponent("managed.json")
        try Data("{}".utf8).write(to: logTarget)
        try FileManager.default.createSymbolicLink(at: logURL, withDestinationURL: logTarget)
        var log = DispatchLog()
        log.add(path: "/a", backendID: "stub", at: Date())
        #expect(throws: (any Error).self) { try log.save(at: logURL) }
        #expect(DispatchLog.load(at: logTarget).records.isEmpty)
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: logURL.path) == logTarget.path)
    }

    @Test func settingsRespectTheCLIConfigLock() throws {
        let f = try StoreFixture()
        defer { f.remove() }
        let target = f.home.appendingPathComponent("managed.sh")
        try FileManager.default.moveItem(at: f.config, to: target)
        try FileManager.default.createSymbolicLink(at: f.config, withDestinationURL: target)
        let fd = open(f.home.path, O_RDONLY | O_DIRECTORY)
        defer { close(fd) }
        try #require(fd >= 0 && flock(fd, LOCK_EX | LOCK_NB) == 0)
        let settings = SettingsStore(reviewStore: nil, home: f.home, configPath: f.config)
        let before = f.configText()
        settings.setUseCodex(true)
        #expect(settings.configError != nil && f.configText() == before)
    }

    @Test func savingThroughADanglingConfigLinkPreservesTheLink() throws {
        let f = try StoreFixture()
        defer { f.remove() }
        try FileManager.default.removeItem(at: f.config)
        let target = f.home.appendingPathComponent("missing-config")
        try FileManager.default.createSymbolicLink(at: f.config, withDestinationURL: target)
        let settings = SettingsStore(reviewStore: nil, home: f.home, configPath: f.config)
        settings.setUseCodex(true)
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: f.config.path) == target.path)
        #expect(settings.configError != nil || FileManager.default.fileExists(atPath: target.path))
    }

    @Test func linkedPauseListIsPreserved() throws {
        let f = try StoreFixture()
        defer { f.remove() }
        let outside = f.home.appendingPathComponent("pause-list")
        try "/previous\n".write(to: outside, atomically: true, encoding: .utf8)
        let pause = f.queueDir.appendingPathComponent("paused-projects.txt")
        try FileManager.default.createSymbolicLink(at: pause, withDestinationURL: outside)
        let store = ReviewStore(home: f.home, configPath: f.config)
        store.setPaused(true, project: "/new")
        #expect(store.commandNotice?.ok == false)
        #expect(try String(contentsOf: outside) == "/previous\n")
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: pause.path) == outside.path)
    }

    @Test func configPathsFollowAssignmentOrderAndQuoting() throws {
        let f = try StoreFixture()
        defer { f.remove() }
        try """
        export REVIEW_ROOT=~/old
        REVIEW_QUEUE_DIR="$REVIEW_ROOT"
        REVIEW_REPORT_DIR="${REVIEW_QUEUE_DIR}/reviews"
        REVIEW_QUEUE_DIR=~/new
        """.write(to: f.config, atomically: true, encoding: .utf8)
        let paths = ReviewConfig.resolve(configPath: f.config, home: f.home)
        #expect(paths.queueDir.path == f.home.appendingPathComponent("new").path)
        #expect(paths.reportDir.path == f.home.appendingPathComponent("old/reviews").path)
        #expect(ReviewSettings.read(configPath: f.config, home: f.home).reportDir == paths.reportDir)
        try #"REVIEW_REPORT_DIR='/tmp/$HOME'"#.write(to: f.config, atomically: true, encoding: .utf8)
        #expect(ReviewConfig.resolve(configPath: f.config, home: f.home).reportDir.path == "/tmp/$HOME")
    }

    @Test func unreadableDirectoryKeepsDispatchAndWarns() async throws {
        let f = try StoreFixture()
        defer { f.remove() }
        let url = try f.writeReview("a.md", worktree: "/a")
        let logURL = f.queueDir.appendingPathComponent("dispatched.json")
        var log = DispatchLog()
        log.add(path: url.path, backendID: "stub", at: Date())
        try log.save(at: logURL)
        try FileManager.default.moveItem(at: f.reportDir, to: f.root.appendingPathComponent("offline"))
        try Data().write(to: f.reportDir)
        let store = ReviewStore(home: f.home, configPath: f.config)
        await store.refresh()
        #expect(DispatchLog.load(at: logURL) == log)
        #expect(store.warningCount > 0)
    }

    @Test func unreadableWaitingReportProducesAWarning() async throws {
        let f = try StoreFixture()
        defer { f.remove() }
        try FileManager.default.createSymbolicLink(at: f.reportDir.appendingPathComponent("a.md"), withDestinationURL: f.config)
        let store = ReviewStore(home: f.home, configPath: f.config)
        await store.refresh()
        #expect(store.warningCount > 0)
    }

    @Test func bomAndContradictoryCleanMetadata() {
        let text = "\u{FEFF}---\nrepo: /a\nclean: true\narchive_reason: clean\nfindings_high: 1\nfindings_medium: 0\nfindings_low: 0\n---\nBody"
        #expect(Frontmatter.parse(text)["repo"] == "/a")
        #expect(Frontmatter.body(text) == "Body")
        let r = Review.from(url: URL(fileURLWithPath: "/x"), stage: .implemented, now: Date(),
                            text: String(text.dropFirst()))
        #expect(!r.clean && r.disposition != "clean")
    }

    @Test func latestArchivedFindingSupersedesCleanStatus() throws {
        let f = try StoreFixture()
        defer { f.remove() }
        let reviews = [("2026-06-01",true), ("2026-06-02",false)].map { day, clean in
            Review.from(url: URL(fileURLWithPath: "/tmp/" + day), stage: .implemented, now: Date(),
                        text: "---\ncreated: \(day)T00:00:00Z\nclean: \(clean)\n---")
        }
        let signals = ReviewScanner.signals(paths: ReviewPaths(reportDir: f.reportDir, queueDir: f.queueDir), reviews: reviews, now: Date())
        #expect(signals.lastCleanReview == nil)
    }

    @Test func firstLaunchSeedsSeenSet() throws {
        let f = try StoreFixture()
        defer { f.remove() }
        let defaults = UserDefaults(suiteName: UUID().uuidString)!
        var posts: [String] = []
        let notifier = NotificationManager(defaults: defaults, post: { id, _, _ in posts.append(id) })
        let reviews = try ["a.md", "b.md"].map { Review.from(url: try f.writeReview($0, worktree: "/a"), stage: .waitingForYou, now: Date()) }
        notifier.syncWaiting([reviews[0]])
        #expect(posts.isEmpty)
        notifier.syncWaiting(reviews)
        #expect(posts == [reviews[1].id])
    }

    @Test func healthIgnoresStderr() async throws {
        let f = try StoreFixture()
        defer { f.remove() }
        let stub = f.root.appendingPathComponent("stub")
        try """
        #!/bin/sh
        echo 'config warning' >&2
        echo '{"status":"ready_idle","summary":"Ready","details":[]}'
        """.write(to: stub, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: stub.path)
        let result = await RedpenCommandRunner.run(executable: stub, arguments: ["health", "--json"])
        #expect(ReviewHealth.from(result).status == "ready_idle")
        try "#!/bin/sh\necho 'cannot read config' >&2\nexit 2\n".write(to: stub, atomically: false, encoding: .utf8)
        let failure = await RedpenCommandRunner.run(executable: stub, arguments: ["health", "--json"])
        #expect(ReviewHealth.from(failure).details == ["cannot read config"])
    }

    @Test func captureIdentityCheckRunsOffMainThread() async throws {
        let f = try StoreFixture()
        defer { f.remove() }
        let store = ReviewStore(home: f.home, configPath: f.config, validateCapture: { _ in
            Thread.isMainThread ? "main" : "worker"
        })
        let review = Review.from(url: try f.writeReview("r.md", worktree: "/a"), stage: .waitingForYou, now: Date())
        await store.captureNow(review: review)
        #expect(store.commandNotice?.text == "worker")
    }

    @Test func reportFormattingKeepsLabelsAndRemovesLinks() {
        let formatted = reportMarkdown("[source](https://example.invalid/) and **important**")
        #expect(String(formatted.characters) == "source and important")
        #expect(formatted.runs.allSatisfy { $0.link == nil })
    }

    @Test func failedRowUsesAlreadyScannedText() throws {
        let f = try StoreFixture()
        defer { f.remove() }
        let url = f.queueDir.appendingPathComponent("failed.md")
        let r = Review.from(url: url, stage: .failed, now: Date(), text: "## Runner error\nFixture failure")
        #expect(r.failureReason == "Fixture failure")
    }

    @Test func menuLabelNamesApplicationWaitingCountAndWarnings() async throws {
        let f = try StoreFixture()
        defer { f.remove() }
        try f.writeReview("a.md", worktree: "/a")
        try FileManager.default.createSymbolicLink(at: f.reportDir.appendingPathComponent("bad.md"), withDestinationURL: f.config)
        let store = ReviewStore(home: f.home, configPath: f.config)
        await store.refresh()
        #expect(store.menuBarAccessibilityLabel == "RedPen, 1 review waiting, needs attention")
    }

    @Test func confirmsRunningTerminalChildBeforeItFinishes() async throws {
        let f = try StoreFixture()
        defer { f.remove() }
        let shell = Process()
        shell.environment = ["HOME": f.home.path, "ZDOTDIR": f.home.path, "PATH": "/usr/bin:/bin"]
        shell.standardInput = FileHandle.nullDevice
        shell.standardOutput = FileHandle.nullDevice
        shell.standardError = FileHandle.nullDevice
        let opened = await TerminalLauncher.openCommandFile("/bin/sleep 1", terminal: .terminal) { _, file in
            shell.executableURL = file
            try shell.run()
        }
        #expect(opened && shell.isRunning)
        shell.waitUntilExit()
    }

    @Test(arguments: [true, false]) func commandFileConfirmsAssistantStartup(available: Bool) async throws {
        let f = try StoreFixture()
        defer { f.remove() }
        let output = f.root.appendingPathComponent("result")
        try #"alias redpen_fixture_assistant='print -rn --'"#.write(
            to: f.home.appendingPathComponent(".zshrc"), atomically: true, encoding: .utf8)
        let program = available ? "redpen_fixture_assistant" : "redpen_fixture_missing_assistant"
        let prompt = "First 'quoted'\nsecond line"
        let command = HandoffCommand.shell(cwd: f.root.path, prefix: program, prompt: prompt)
            + " > " + HandoffCommand.shellQuote(output.path)
        var script: URL?
        let opened = await TerminalLauncher.openCommandFile(command, terminal: .terminal) { _, file in
            script = file
            let process = Process()
            process.executableURL = file
            process.environment = ["HOME": f.home.path, "ZDOTDIR": f.home.path, "PATH": "/usr/bin:/bin"]
            process.standardInput = FileHandle.nullDevice
            process.standardOutput = FileHandle.nullDevice
            process.standardError = FileHandle.nullDevice
            try process.run()
            process.waitUntilExit()
        }
        #expect(opened == available)
        if available { #expect(try String(contentsOf: output) == prompt) }
        #expect(!FileManager.default.fileExists(atPath: try #require(script).path))
    }
}
