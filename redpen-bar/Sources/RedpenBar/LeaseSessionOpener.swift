import AppKit
import RedpenBarCore

struct LeaseOwner: Equatable {
    let tool: String
    let session: String
    let host: String

    // wt-lease records socket.gethostname(); Foundation can return a different Bonjour name.
    static var localHost: String? {
        var bytes = [CChar](repeating: 0, count: Int(MAXHOSTNAMELEN) + 1)
        guard gethostname(&bytes, bytes.count) == 0 else { return nil }
        return String(cString: bytes)
    }

    var canOpenLocally: Bool {
        guard let localHost = Self.localHost else { return false }
        return host.caseInsensitiveCompare(localHost) == .orderedSame
            && ["codex", "claude"].contains(tool) && UUID(uuidString: session) != nil
    }

    func sessionURL(home: URL = FileManager.default.homeDirectoryForCurrentUser) -> URL? {
        guard canOpenLocally else { return nil }
        if tool == "codex" { return URL(string: "codex://threads/\(session)") }

        // A CLI hook supplies the local UUID. Claude uses a different ID to open the same conversation.
        func entries(_ directory: URL) -> [URL] {
            (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil,
                                         options: .skipsHiddenFiles)) ?? []
        }
        let sessions = home.appendingPathComponent(".claude/sessions")
        for file in entries(sessions) where file.pathExtension == "json" {
            guard let text = ReviewFile.text(at: file),
                  let record = try? JSONDecoder().decode(ClaudeSession.self, from: Data(text.utf8)),
                  record.sessionId == session, let bridge = record.bridgeSessionId,
                  bridge.range(of: #"^session_[A-Za-z0-9_-]+\z"#, options: .regularExpression) != nil else { continue }
            return URL(string: "claude://claude.ai/code/\(bridge)")
        }
        let desktop = home.appendingPathComponent("Library/Application Support/Claude/claude-code-sessions")
        for account in entries(desktop) {
            for org in entries(account) {
                for file in entries(org) where file.lastPathComponent.hasPrefix("local_") && file.pathExtension == "json" {
                    guard let text = ReviewFile.text(at: file), text.contains(session),
                          let record = try? JSONDecoder().decode(ClaudeSession.self, from: Data(text.utf8)),
                          record.cliSessionId == session, record.isArchived != true,
                          record.sessionId == file.deletingPathExtension().lastPathComponent,
                          UUID(uuidString: String(record.sessionId.dropFirst(6))) != nil else { continue }
                    return URL(string: "claude://code/continue?session=\(record.sessionId)")
                }
            }
        }
        return nil
    }

    private struct ClaudeSession: Decodable {
        let sessionId: String
        let bridgeSessionId: String?
        let cliSessionId: String?
        let isArchived: Bool?
    }
}

@MainActor
enum LeaseSessionOpener {
    static func copyAndOpen(_ prompt: HandoffPrompt, owner: LeaseOwner,
                            resolve: (LeaseOwner) async -> URL? = { owner in
                                await Task.detached { owner.sessionURL() }.value
                            },
                            lease: (String) async -> WorktreeLease = TerminalLauncher.worktreeLease(for:),
                            clipboardCount: @MainActor () -> Int = { NSPasteboard.general.changeCount },
                            copy: @MainActor (String) -> Bool = TerminalLauncher.copy,
                            open: @MainActor (URL) -> Bool = { NSWorkspace.shared.open($0) }) async -> TidyNotice {
        let initialCount = clipboardCount()
        let destination = await resolve(owner)
        guard case let .held(current, _) = await lease(prompt.cwd), current == owner else {
            return TidyNotice(text: "The lease changed or couldn’t be verified. Reopen the project menu.", ok: false)
        }
        guard clipboardCount() == initialCount else {
            return TidyNotice(text: "The clipboard changed. Choose Copy Fix Prompt and Open Session again.", ok: false)
        }
        guard copy(prompt.text) else { return TidyNotice(text: "Couldn’t copy the fix prompt.", ok: false) }
        guard let destination, open(destination) else {
            return TidyNotice(text: "Fix prompt copied. Open \(owner.tool) session \(owner.session) to paste it.", ok: false)
        }
        return TidyNotice(text: "Fix prompt copied for \(owner.tool) session \(owner.session).", ok: true)
    }
}
