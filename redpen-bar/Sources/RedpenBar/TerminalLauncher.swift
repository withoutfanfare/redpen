import AppKit
import os
import RedpenBarCore

extension TidyNotice {
    static let reviewsBusy = Self(text: "Reviews are busy · try again", ok: false)
    static let alreadyHandedOff = Self(text: "Already handed off", ok: false)

    static func handoff(_ result: HandoffCoordinationResult) -> Self {
        guard result.status != .alreadyHandedOff else { return .alreadyHandedOff }
        let names = Dictionary(grouping: result.checkouts) { projectDisplayName($0.cwd) }
        let details = result.checkouts.map { checkout -> String in
            let short = projectDisplayName(checkout.cwd)
            let name = names[short]?.count == 1 ? short : checkout.cwd
            switch checkout.confirmation {
            case .opened(let terminal): return "\(name) opened in \(terminal)"
            case .copied: return "Paste the copied command for \(name)"
            case .openedForPaste(let terminal): return "\(name) opened in \(terminal) · paste its copied command"
            case .fallbackCopy(let terminal): return "\(terminal) couldn’t open \(name) · paste its copied command"
            case .failed(let reason): return "\(name) · \(reason) · retry when ready"
            }
        }
        let needsDetails = details.count > 2 || details.joined().count > 220
        var text: String
        if needsDetails {
            let opened = result.checkouts.filter { $0.confirmation.delivery == .terminal }.count
            let copied = result.checkouts.filter { $0.confirmation.delivery == .copy }.count
            let failed = result.checkouts.count - opened - copied
            text = [(opened, "opened"), (copied, "to paste"), (failed, "to retry")]
                .filter { $0.0 > 0 }.map { "\($0.0) \($0.1)" }.joined(separator: " · ")
        } else {
            text = details.joined(separator: " · ")
        }
        if result.status == .deliveredButUnrecorded { text += " · couldn’t save the hand-off record" }
        let ok = result.status == .delivered && !result.checkouts.contains {
            if case .fallbackCopy = $0.confirmation { return true }
            return false
        }
        return Self(text: text, ok: ok, details: needsDetails ? details : [])
    }
}

enum FolderOutcome: Equatable {
    case copiedPath
    case openedTerminal(String)
    case openedApp(String)
    case terminalFailed

    var confirmation: (text: String, ok: Bool) {
        switch self {
        case .copiedPath: return ("Path copied", true)
        case .openedTerminal(let t): return ("Opened in \(t)", true)
        case .openedApp(let t): return ("Opened \(t)", true)
        case .terminalFailed: return ("Terminal didn't open · path copied", false)
        }
    }
}

enum WorktreeLease: Equatable {
    case held(owner: LeaseOwner, expiry: String)
    case free, unknown, helperMissing

    init(status: String) {
        if status.hasPrefix("Not held: ") || status.hasPrefix("Expired lease from ") {
            self = .free
            return
        }
        let words = status.split(whereSeparator: \.isWhitespace)
        guard words.count >= 9, words.starts(with: ["Held", "by"]), words[3] == "session", words[5] == "on",
              words[words.count - 2] == "expires", let expiry = words.last else {
            self = .unknown
            return
        }
        self = .held(owner: LeaseOwner(tool: String(words[2]), session: String(words[4]),
                                       host: String(words[6]).trimmingCharacters(in: CharacterSet(charactersIn: ","))),
                     expiry: String(expiry))
    }

    var summary: String {
        switch self {
        case let .held(owner, expiry): return "Held by \(owner.tool) session \(owner.session) until \(expiry)"
        case .free: return "No active worktree lease"
        case .unknown: return "Couldn’t verify the worktree lease"
        case .helperMissing: return "wt-lease isn’t installed"
        }
    }

    var handoffNotice: String? {
        switch self {
        case .held: return summary + ". Use Copy Fix Prompt in that session."
        case .unknown: return summary
        case .free, .helperMissing: return nil
        }
    }
}

/// Performs the side-effects of a handoff: copy to clipboard, or open a terminal
/// and run the command. All command/prompt/script strings are built in Core.
/// Main actor: NSAppleScript and NSPasteboard are not safe off the main thread.
@MainActor
enum TerminalLauncher {
    /// Terminal kinds actually installed, so Settings only offers real choices.
    static func installedTerminals() -> [TerminalKind] {
        TerminalKind.allCases.filter {
            NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0.bundleID) != nil
        }
    }

    /// Deliver every batch and report, per batch, whether the user actually
    /// received the command. Clipboard delivery requires one selected checkout.
    static func deliver(batches: [HandoffBatch], delivery: Delivery,
                        terminal: TerminalKind) async -> [DeliveryConfirmation] {
        await deliver(batches: batches, delivery: delivery, terminal: terminal,
                copyCommand: copy, runInTerminal: { await openCommandFile($0, terminal: terminal) },
                openTerminal: { await openApp(bundleID: $0, at: $1) }, leaseHolder: leaseNotice(for:),
                clipboardCount: { NSPasteboard.general.changeCount })
    }

    /// Runs a command in a new terminal window by opening a self-deleting
    /// .command file with the terminal. AppleScript needed an Automation grant
    /// that macOS refused without asking, and every rebuild of the ad-hoc
    /// signed app lost; opening a file needs no grant (18 Nov 2026).
    static func openCommandFile(_ command: String, terminal: TerminalKind,
                                requestOpen: (URL, URL) async throws -> Void = workspaceOpen) async -> Bool {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("redpen-handoff")
        let file = dir.appendingPathComponent("\(UUID().uuidString).command")
        let receipt = file.appendingPathExtension("status")
        let fm = FileManager.default
        defer {
            try? fm.removeItem(at: file)
            try? fm.removeItem(at: receipt)
        }
        do {
            try fm.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            try Data().write(to: receipt, options: .withoutOverwriting)
            // The shell holds the receipt descriptor so finishing after the app reads it leaves no file.
            // Removing the script claims it; a delayed open after cancellation cannot run a duplicate.
            let script = """
            #!/bin/zsh -il
            exec 3<>"$0.status" || exit 1
            /bin/rm -- "$0" || { /bin/rm -f -- "$0.status"; exit 1; }
            print -ru3 -- "$$"
            \(command)
            redpen_exit=$?
            print -ru3 -- "exit=$redpen_exit"
            exit "$redpen_exit"
            """
            try script.write(to: file, atomically: true, encoding: .utf8)
            try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: file.path)
        } catch {
            NSLog("redpen-bar: could not write the hand-off script: \(error.localizedDescription)")
            return false
        }
        guard await openApp(bundleID: terminal.bundleID, at: file.path, requestOpen: requestOpen) else { return false }
        let deadline = ContinuousClock.now + .seconds(10)
        repeat {
            let lines = (try? String(contentsOf: receipt, encoding: .utf8))?.split(separator: "\n") ?? []
            if let result = lines.last, result.hasPrefix("exit=") { return result == "exit=0" }
            // An interactive assistant can run for hours. Its process, or a successful
            // short command, confirms delivery without waiting for the session to end.
            if let first = lines.first, let pid = pid_t(first) {
                var child: pid_t = 0
                if proc_listchildpids(pid, &child, Int32(MemoryLayout<pid_t>.size)) > 0, child > 0 { return true }
            }
            try? await Task.sleep(for: .milliseconds(50))
        } while ContinuousClock.now < deadline
        return false
    }

    static func deliver(batches: [HandoffBatch], delivery: Delivery,
                        terminal: TerminalKind,
                        copyCommand: (String) -> Bool,
                        runInTerminal: (String) async -> Bool,
                        openTerminal: (String, String) async -> Bool,
                        leaseHolder: (String) async -> String? = { _ in nil },
                        clipboardCount: () -> Int = { 0 }) async -> [DeliveryConfirmation] {
        guard !batches.isEmpty else { return [] }
        // A terminal handoff starts a new agent session. While another session
        // holds the checkout's lease the new one may not edit there, so that
        // batch is not delivered and stays unsent for a retry (10 Nov 2026).
        // A copied command is not checked: the user may paste it into the
        // session that holds the lease.
        switch delivery {
        case .copy:
            guard batches.count == 1 else { return batches.map { _ in .failed("Choose a checkout to copy its command") } }
            let confirmation: DeliveryConfirmation = copyCommand(batches[0].command)
                ? .copied
                : .failed("Couldn't copy the command")
            return batches.map { _ in confirmation }
        case .terminal:
            let name = terminal.displayName
            var results = [DeliveryConfirmation](repeating: .failed("Nothing delivered"), count: batches.count)
            var pendingCopy: [Int] = []
            // Taken before the lease checks, which let other menu actions run.
            let clipboardBefore = clipboardCount()
            for (index, batch) in batches.enumerated() {
                if let reason = await leaseHolder(batch.cwd) {
                    results[index] = .failed(reason)
                    continue
                }
                // Warp opens no .command file in a new session, so it takes the copy path.
                if terminal != .warp, await runInTerminal(batch.command) {
                    results[index] = .opened(name)
                } else {
                    pendingCopy.append(index)
                }
            }
            guard !pendingCopy.isEmpty else { return results }

            guard clipboardCount() == clipboardBefore else {
                for i in pendingCopy { results[i] = .failed("The clipboard changed during the hand-off") }
                return results
            }
            guard pendingCopy.count == 1, let index = pendingCopy.first else {
                for i in pendingCopy { results[i] = .failed("Choose a checkout to copy its command") }
                return results
            }
            guard copyCommand(batches[index].command) else {
                results[index] = .failed("Couldn't copy the command for \(name)")
                return results
            }
            results[index] = .fallbackCopy(name)
            if terminal == .warp {
                let count = clipboardCount()
                let opened = await openTerminal(terminal.bundleID, batches[index].cwd)
                if clipboardCount() != count { results[index] = .failed("The clipboard changed during the hand-off") }
                else if opened { results[index] = .openedForPaste(name) }
            }
            return results
        }
    }

    nonisolated private static let leaseExecutable = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent(".local/bin/wt-lease")
    nonisolated static func leaseNotice(for cwd: String) async -> String? {
        await worktreeLease(for: cwd).handoffNotice
    }

    nonisolated static func worktreeLease(for cwd: String) async -> WorktreeLease {
        await Task.detached {
            guard FileManager.default.fileExists(atPath: leaseExecutable.path) else { return .helperMissing }
            guard let status = leaseStatus(cwd, executable: leaseExecutable) else { return .unknown }
            return WorktreeLease(status: status)
        }.value
    }

    private nonisolated static func spawnLeaseHelper(_ executable: URL, cwd: String, stdout: Int32) -> pid_t? {
        var attributes: posix_spawnattr_t?
        guard posix_spawnattr_init(&attributes) == 0 else { return nil }
        defer { posix_spawnattr_destroy(&attributes) }
        var actions: posix_spawn_file_actions_t?
        guard posix_spawn_file_actions_init(&actions) == 0 else { return nil }
        defer { posix_spawn_file_actions_destroy(&actions) }
        // Give the helper its own group before it can fork, and inherit only its standard streams.
        guard posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_SETPGROUP | POSIX_SPAWN_CLOEXEC_DEFAULT)) == 0,
              posix_spawnattr_setpgroup(&attributes, 0) == 0,
              posix_spawn_file_actions_addopen(&actions, STDIN_FILENO, "/dev/null", O_RDONLY, 0) == 0,
              posix_spawn_file_actions_adddup2(&actions, stdout, STDOUT_FILENO) == 0,
              posix_spawn_file_actions_addopen(&actions, STDERR_FILENO, "/dev/null", O_WRONLY, 0) == 0 else { return nil }

        var argv = [executable.path, "status", cwd].map { strdup($0) }
        defer { argv.forEach { free($0) } }
        guard argv.allSatisfy({ $0 != nil }) else { return nil }
        argv.append(nil)
        var pid: pid_t = 0
        guard posix_spawn(&pid, executable.path, &actions, &attributes, &argv, environ) == 0 else { return nil }
        return pid
    }

    nonisolated static func leaseStatus(_ cwd: String, executable: URL, timeout: TimeInterval = 5) -> String? {
        let pipe = Pipe()
        let output = OSAllocatedUnfairLock(initialState: Data())
        let finished = DispatchSemaphore(value: 0)
        let reader = pipe.fileHandleForReading
        reader.readabilityHandler = { handle in
            let chunk = handle.availableData
            if chunk.isEmpty { handle.readabilityHandler = nil; finished.signal() }
            else { output.withLock { $0.append(chunk) } }
        }
        defer { reader.readabilityHandler = nil }
        guard let pid = spawnLeaseHelper(executable, cwd: cwd, stdout: pipe.fileHandleForWriting.fileDescriptor) else { return nil }
        pipe.fileHandleForWriting.closeFile()
        let deadline = DispatchTime.now() + timeout
        if finished.wait(timeout: deadline) == .success {
            // EOF can precede exit. Keep the leader unreaped until EOF so its group ID cannot be reused.
            repeat {
                var info = siginfo_t()
                if waitid(P_PID, id_t(pid), &info, WEXITED | WNOHANG) == 0 {
                    if info.si_pid == pid {
                        let status = String(decoding: output.withLock { $0 }, as: UTF8.self)
                        guard info.si_code == CLD_EXITED,
                              info.si_status == (status.hasPrefix("Held by ") ? 1 : 0) else { return nil }
                        return status
                    }
                } else if errno != EINTR { return nil }
                usleep(5_000)
            } while DispatchTime.now() < deadline
        }
        kill(-pid, SIGKILL)
        DispatchQueue.global(qos: .utility).async {
            while waitpid(pid, nil, 0) == -1 && errno == EINTR {}
        }
        return nil
    }

    @discardableResult
    static func openFolder(path: String, terminal: TerminalKind) async -> FolderOutcome {
        guard directoryExists(path) else {
            copy(path)
            return .terminalFailed
        }
        if let source = TerminalScript.openFolderScript(for: terminal, cwd: path) {
            if runAppleScript(source) { return .openedTerminal(terminal.displayName) }
        }
        if await openApp(bundleID: terminal.bundleID, at: path) { return .openedTerminal(terminal.displayName) }
        copy(path)
        return .terminalFailed
    }

    /// True only when the pasteboard accepted the string.
    @discardableResult
    static func copy(_ s: String) -> Bool {
        NSPasteboard.general.clearContents()
        return NSPasteboard.general.setString(s, forType: .string)
    }

    private static func runAppleScript(_ source: String) -> Bool {
        var error: NSDictionary?
        NSAppleScript(source: source)?.executeAndReturnError(&error)
        if let error { NSLog("redpen-bar: osascript failed: \(error)"); return false }
        return true
    }

    private static func directoryExists(_ path: String) -> Bool {
        var isDir: ObjCBool = false
        return FileManager.default.fileExists(atPath: path, isDirectory: &isDir) && isDir.boolValue
    }

    @discardableResult
    private static func openApp(bundleID: String, at path: String,
                                requestOpen: (URL, URL) async throws -> Void = workspaceOpen) async -> Bool {
        guard let appURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID)
        else { return false }
        do {
            try await requestOpen(appURL, URL(fileURLWithPath: path))
            return true
        } catch {
            NSLog("redpen-bar: terminal open failed: \(error.localizedDescription)")
            return false
        }
    }

    private static func workspaceOpen(application: URL, file: URL) async throws {
        _ = try await NSWorkspace.shared.open([file], withApplicationAt: application,
                                              configuration: NSWorkspace.OpenConfiguration())
    }
}
