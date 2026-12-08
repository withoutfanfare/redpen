import Foundation
import Testing
import RedpenBarCore
@testable import RedpenBar

struct LeaseSessionOpenerTests {
    let id = "12345678-abcd-4000-8000-abcdef123456"
    let host = LeaseOwner.localHost ?? ""

    @Test func exactLocalTargetsOnly() throws {
        let fixture = try StoreFixture()
        defer { fixture.remove() }
        let codex = LeaseOwner(tool: "codex", session: id, host: host)
        #expect(codex.sessionURL(home: fixture.home)?.absoluteString == "codex://threads/\(id)")
        #expect(!LeaseOwner(tool: "codex", session: id, host: "another-host").canOpenLocally)
        #expect(!LeaseOwner(tool: "codex", session: "../new?prompt=text", host: host).canOpenLocally)

        let claude = LeaseOwner(tool: "claude", session: id, host: host)
        let sessions = fixture.home.appendingPathComponent(".claude/sessions")
        try FileManager.default.createDirectory(at: sessions, withIntermediateDirectories: true)
        let file = sessions.appendingPathComponent("123.json")
        func writeRecord(_ session: String, _ bridge: String) throws {
            try JSONEncoder().encode(["sessionId": session, "bridgeSessionId": bridge]).write(to: file)
        }
        try writeRecord(UUID().uuidString, "session_other")
        #expect(claude.sessionURL(home: fixture.home) == nil)
        try writeRecord(id, "session_unexpected?prompt=text")
        #expect(claude.sessionURL(home: fixture.home) == nil)
        try writeRecord(id, "session_exact")
        #expect(claude.sessionURL(home: fixture.home)?.absoluteString == "claude://claude.ai/code/session_exact")

        try FileManager.default.removeItem(at: file)
        let desktop = fixture.home.appendingPathComponent("Library/Application Support/Claude/claude-code-sessions/account/org")
        try FileManager.default.createDirectory(at: desktop, withIntermediateDirectories: true)
        let native = "local_\(UUID().uuidString)"
        try JSONEncoder().encode(["cliSessionId": id, "sessionId": native]).write(to: desktop.appendingPathComponent(native + ".json"))
        #expect(claude.sessionURL(home: fixture.home)?.absoluteString == "claude://code/continue?session=\(native)")
    }

    @Test @MainActor func copyBeforeOpenAndRecheckOwner() async throws {
        let fixture = try StoreFixture()
        defer { fixture.remove() }
        let file = try fixture.writeReview("review.md", worktree: "/target")
        let review = Review.from(url: file, stage: .waitingForYou, now: Date())
        let prompt = try #require(HandoffPrompt.perCheckout([review], implementedDir: "/history").first)
        let owner = LeaseOwner(tool: "codex", session: id, host: host)
        let url = try #require(owner.sessionURL())
        var current = WorktreeLease.held(owner: owner, expiry: "20:00")
        var clipboard = "previous"
        var opened: [URL] = []
        var acceptCopy = true
        func act(destination: URL?) async -> TidyNotice {
            await LeaseSessionOpener.copyAndOpen(prompt, owner: owner,
                resolve: { _ in destination }, lease: { cwd in
                    #expect(cwd == "/target"); return current
                }, clipboardCount: { 1 }, copy: { text in
                    if acceptCopy { clipboard = text }
                    return acceptCopy
                }, open: { target in
                    #expect(clipboard == prompt.text)
                    opened.append(target)
                    return true
                })
        }
        let ok = await act(destination: url)
        #expect(ok.ok && opened == [url])
        opened = []
        clipboard = "previous"
        current = .held(owner: LeaseOwner(tool: "codex", session: UUID().uuidString, host: host), expiry: "20:00")
        let changed = await act(destination: url)
        #expect(!changed.ok && clipboard == "previous" && opened.isEmpty)
        current = .held(owner: owner, expiry: "21:00")
        acceptCopy = false
        let failed = await act(destination: url)
        #expect(!failed.ok && opened.isEmpty)
        acceptCopy = true
        let manual = await act(destination: nil)
        #expect(!manual.ok && manual.text.contains("Fix prompt copied") && clipboard == prompt.text && opened.isEmpty)
    }
}
