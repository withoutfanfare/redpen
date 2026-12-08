import Testing
import Foundation
@testable import RedpenBarCore

struct HandoffSettingsTests {
    private let home = URL(fileURLWithPath: "/Users/test")

    @Test func defaultsWhenKeysAbsent() {
        let s = HandoffSettings.read(text: "", home: home)
        #expect(s.backendID == "claude")
        #expect(s.delivery == .terminal)
        #expect(s.terminal == .terminal)
        #expect(s.backend.prefix == "claude")
    }

    @Test func repeatedKeyTakesTheLastValueLikeTheShell() {
        let s = HandoffSettings.read(text: "REVIEW_HANDOFF_BACKEND=\"kimi\"\nREVIEW_HANDOFF_BACKEND=\"codex\"\n", home: home)
        #expect(s.backendID == "codex")
    }

    @Test func readsValuesAndPrefixOverride() {
        let text = """
        REVIEW_HANDOFF_BACKEND="kimi"
        REVIEW_HANDOFF_DELIVERY="terminal"
        REVIEW_HANDOFF_TERMINAL="iterm"
        REVIEW_HANDOFF_PREFIX_KIMI="kimi run"
        """
        let s = HandoffSettings.read(text: text, home: home)
        #expect(s.backendID == "kimi")
        #expect(s.delivery == .terminal)
        #expect(s.terminal == .iterm)
        #expect(s.backend.id == "kimi")
        #expect(s.backend.prefix == "kimi run")
    }

    @Test func invalidEnumsFallBackToDefault() {
        let text = """
        REVIEW_HANDOFF_DELIVERY="nonsense"
        REVIEW_HANDOFF_TERMINAL="nonsense"
        """
        let s = HandoffSettings.read(text: text, home: home)
        #expect(s.delivery == .terminal)
        #expect(s.terminal == .terminal)
    }

    @Test func prefixKeyIsUppercasedID() {
        #expect(HandoffSettings.prefixKey(for: "codex") == "REVIEW_HANDOFF_PREFIX_CODEX")
    }
}
