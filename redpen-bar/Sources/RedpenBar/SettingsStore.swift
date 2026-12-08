import Foundation
import RedpenBarCore

/// Owns the live `ReviewSettings` shown in the Settings window and writes each
/// submitted change to `config.sh` — the same file redpen reads. Report folder
/// changes additionally re-point the review store so the menu rescans.
@MainActor
final class SettingsStore: ObservableObject {
    typealias CommandRunner = @Sendable (_ arguments: [String]) async -> RedpenCommandResult

    @Published var settings: ReviewSettings
    @Published var handoff: HandoffSettings
    @Published private(set) var isUpdatingTrigger = false
    /// Why the last trigger change did not take, for the Settings window to
    /// show; nil once a change succeeds.
    @Published private(set) var triggerError: String?
    @Published private(set) var configError: String?

    private let configPath: URL
    private let home: URL
    private let runCommand: CommandRunner
    private weak var reviewStore: ReviewStore?
    private static var changingTriggers: Set<URL> = []

    init(reviewStore: ReviewStore?,
         home: URL = FileManager.default.homeDirectoryForCurrentUser,
         configPath: URL? = nil,
         runCommand: CommandRunner? = nil) {
        self.home = home
        self.configPath = configPath ?? ReviewConfig.configURL(home: home)
        self.runCommand = runCommand ?? ReviewStore.installedCommandRunner(home: home)
        self.reviewStore = reviewStore
        self.settings = ReviewSettings.read(configPath: self.configPath, home: home)
        let text = (try? String(contentsOf: self.configPath, encoding: .utf8)) ?? ""
        self.handoff = HandoffSettings.read(text: text, home: home, available: Self.availableBackends(home: home))
    }

    func setReportDir(_ url: URL) { setFolder(url, key: "REVIEW_REPORT_DIR") { $0.reportDir = url } }
    func setQueueDir(_ url: URL) {
        configError = "Queue relocation requires reinstalling the watcher and moving pending jobs. The queue folder has not changed."
    }

    func setUseCodex(_ on: Bool) {
        settings.useCodex = on
        persist(["REVIEW_USE_CODEX": on ? "true" : "false"])
    }

    func setMaxWorkers(_ count: Int) {
        guard ReviewSettings.workerOptions.contains(count) else { return }
        settings.maxWorkers = count
        persist(["REVIEW_MAX_WORKERS": String(count)])
    }

    /// Ask the CLI to move the hook registration; it is transactional on its
    /// side, so on failure nothing changed and the previous value is shown
    /// again with the reason. Returns immediately; the picker is disabled
    /// only while this change runs.
    func setTrigger(_ trigger: String) {
        guard ReviewSettings.triggerOptions.contains(trigger) else {
            reloadFromDisk()
            return
        }
        // Hook re-registration rewrites shared settings, so only one app-driven
        // trigger change may run at a time, even if the window is reopened.
        let target = configPath.resolvingSymlinksInPath()
        guard Self.changingTriggers.insert(target).inserted else {
            reloadFromDisk()
            return
        }

        settings.trigger = trigger
        isUpdatingTrigger = true
        Task {
            let result = await runCommand(["trigger", trigger])
            Self.changingTriggers.remove(target)
            isUpdatingTrigger = false
            // What redpen will actually do is whatever config.sh says now —
            // never the optimistic value.
            reloadFromDisk()
            if result.succeeded {
                triggerError = nil
            } else {
                let reason = result.conciseOutput ?? result.detail
                triggerError = "Couldn't change the trigger: \(reason)"
                NSLog("redpen-bar: could not set trigger to \(trigger): \(reason)")
            }
        }
    }

    func setBaseBranch(_ branch: String) {
        let trimmed = branch.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !trimmed.hasPrefix("-"), !trimmed.contains("@{"),
              Self.parses(executable: "/usr/bin/git", arguments: ["check-ref-format", "--branch", trimmed]) else {
            configError = "Enter a valid Git comparison branch."
            return
        }
        settings.baseBranch = trimmed
        persist(["REVIEW_BASE_BRANCH": trimmed])
    }

    func setHandoffBackend(_ id: String) {
        handoff.backendID = id
        persist([HandoffSettings.keyBackend: id])
    }

    func setHandoffDelivery(_ d: Delivery) {
        handoff.delivery = d
        persist([HandoffSettings.keyDelivery: d.rawValue])
    }

    func setHandoffTerminal(_ t: TerminalKind) {
        handoff.terminal = t
        persist([HandoffSettings.keyTerminal: t.rawValue])
    }

    func setHandoffPrefix(id: String, _ prefix: String) {
        let trimmed = prefix.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !prefix.contains(where: { $0 == "\n" || $0 == "\r" || $0 == "\0" }),
              handoff.backends.contains(where: { $0.id == id }),
              Self.parses(executable: "/bin/bash", arguments: ["--noprofile", "--norc", "-n", "-c", trimmed + " 'review prompt'"]) else {
            configError = "Enter a valid, non-empty, single-line assistant command."
            return
        }
        handoff.prefixes[id] = trimmed
        persist([HandoffSettings.prefixKey(for: id): trimmed])
    }

    private static func parses(executable: String, arguments: [String]) -> Bool {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        process.environment = ["PATH": "/usr/bin:/bin"]
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch { return false }
        process.waitUntilExit()
        return process.terminationStatus == 0
    }

    private func setFolder(_ url: URL, key: String, apply: (inout ReviewSettings) -> Void) {
        // A folder that can't be created leaves the setting unwritten (NSOpenPanel
        // only returns existing dirs, so this all but never fails).
        do {
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        } catch {
            configError = "Couldn’t use folder: \(error.localizedDescription)"
            NSLog("redpen-bar: could not use folder \(url.path): \(error.localizedDescription)")
            return
        }
        apply(&settings)
        persist([key: url.path])
    }

    /// Rewrite the changed keys into config.sh and write the result atomically, so
    /// a failed write leaves the previous file untouched.
    private func persist(_ changes: [String: String]) {
        let target = configPath.resolvingSymlinksInPath()
        do {
            guard !Self.changingTriggers.contains(target) else { throw CocoaError(.fileLocking) }
            let directory = target.deletingLastPathComponent()
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            // The CLI takes the same directory lock across each config transaction.
            let fd = open(directory.path, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
            guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
            defer { close(fd) }
            guard flock(fd, LOCK_EX | LOCK_NB) == 0 else { throw CocoaError(.fileLocking) }
            var entry = stat()
            let existing: String
            if lstat(target.path, &entry) == 0 {
                // Foundation leaves a dangling link unresolved. Preserve the user's link.
                guard entry.st_mode & S_IFMT == S_IFREG else { throw CocoaError(.fileReadUnknown) }
                existing = try String(contentsOf: target, encoding: .utf8)
            } else if errno == ENOENT {
                existing = ""
            } else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
            let updated = ReviewSettings.rewrite(existing: existing, changes: changes)
            try updated.write(to: target, atomically: true, encoding: .utf8)
            configError = nil
            reviewStore?.refreshInBackground()
        } catch {
            configError = "Couldn’t save settings: \(error.localizedDescription)"
            NSLog("redpen-bar: could not write config.sh: \(error.localizedDescription)")
            // The caller already updated `settings` in memory; the write failed,
            // so re-read from disk to keep the UI showing what redpen will read.
            reloadFromDisk()
        }
    }

    /// The same list the menu hands off to, so Settings cannot disagree with it.
    nonisolated static func availableBackends(home: URL) -> [Backend] {
        AgentRegistry.backends(at: AgentRegistry.defaultURL(home: home)) ?? Backend.defaults
    }

    private func reloadFromDisk() {
        settings = ReviewSettings.read(configPath: configPath, home: home)
        let text = (try? String(contentsOf: configPath, encoding: .utf8)) ?? ""
        handoff = HandoffSettings.read(text: text, home: home, available: Self.availableBackends(home: home))
    }
}
