import Testing
import Foundation
@testable import RedpenBarCore

struct HandoffTests {
    @Test func defaultBackendsHaveFourEntries() {
        let ids = Backend.defaults.map(\.id)
        #expect(ids == ["claude", "codex", "opencode", "kimi"])
        #expect(Backend.defaults.first { $0.id == "claude" }?.prefix == "claude")
    }

    @Test func applyingOverridesPrefixesById() {
        let backends = Backend.applying(prefixes: ["kimi": "kimi run"])
        #expect(backends.first { $0.id == "kimi" }?.prefix == "kimi run")
        // unspecified backends keep their default prefix
        #expect(backends.first { $0.id == "codex" }?.prefix == "codex exec")
    }

    @Test func shellQuoteWrapsAndEscapesApostrophe() {
        #expect(HandoffCommand.shellQuote("plain") == "'plain'")
        #expect(HandoffCommand.shellQuote("it's") == "'it'\\''s'")
    }

    @Test func shellCommandCombinesCdPrefixPrompt() {
        let cmd = HandoffCommand.shell(cwd: "/my repo", prefix: "claude -p", prompt: "do it")
        #expect(cmd == "cd '/my repo' && claude -p 'do it'")
    }

    @Test func perWorktreeGroupsByCwdAndScopesPaths() {
        func review(_ path: String, worktree: String) -> Review {
            Review(id: path, project: "/repo", branch: "b", created: nil, findings: nil,
                   highStakes: false, url: URL(fileURLWithPath: path),
                   stage: .waitingForYou, worktree: worktree)
        }
        let reviews = [
            review("/reviews/a.md", worktree: "/wt/one"),
            review("/reviews/b.md", worktree: "/wt/two"),
            review("/reviews/c.md", worktree: "/wt/one"),
        ]
        let cmds = HandoffCommand.perWorktree(reviews: reviews, prefix: "claude -p",
                                              implementedDir: "/reviews/implemented")
        #expect(cmds.count == 2)                       // two distinct worktrees
        #expect(cmds[0].cwd == "/wt/one")              // sorted by cwd
        #expect(cmds[1].cwd == "/wt/two")
        #expect(cmds[0].command.contains("cd '/wt/one'"))
        #expect(cmds[0].command.contains("/reviews/a.md"))
        #expect(cmds[0].command.contains("/reviews/c.md"))
        #expect(!cmds[0].command.contains("/reviews/b.md"))   // b belongs to /wt/two
        #expect(cmds[1].command.contains("/reviews/b.md"))
        let prompts = HandoffPrompt.perCheckout(reviews, implementedDir: "/reviews/implemented")
        #expect(prompts[0].branches == "b")
        #expect(prompts[0].text.contains("Checkout: /wt/one\nBranch: b"))
        #expect(prompts[0].text.contains("/reviews/a.md"))
        #expect(prompts[0].text.contains("/reviews/c.md"))
        #expect(!prompts[0].text.contains("/reviews/b.md"))
        #expect(prompts[1].text == HandoffPrompt.perCheckout([reviews[1]], implementedDir: "/reviews/implemented")[0].text)
        for required in ["Verify each finding", "Implement valid fixes", "explain each finding you skip",
                         "report their results", "only fully handled reports", "modification time", "Leave blocked", "/reviews/implemented/"] {
            #expect(prompts[1].text.contains(required))
        }
        // Each batch names exactly the reviews its command covers.
        #expect(cmds[0].reviewPaths == ["/reviews/a.md", "/reviews/c.md"])
        #expect(cmds[1].reviewPaths == ["/reviews/b.md"])
    }

    private func requireSendable<T: Sendable>(_: T.Type) {}

    @Test func handoffValuesAreSendable() {
        requireSendable(Backend.self)
        requireSendable(Delivery.self)
        requireSendable(HandoffBatch.self)
        requireSendable(DeliveryConfirmation.self)
    }
}
