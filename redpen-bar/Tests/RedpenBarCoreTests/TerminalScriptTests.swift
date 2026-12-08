import Testing
@testable import RedpenBarCore

struct TerminalScriptTests {
    @Test func terminalScriptRunsCommand() {
        let s = TerminalScript.osascript(for: .terminal, command: "cd '/x' && claude -p 'go'")
        #expect(s?.contains("Terminal") == true)
        #expect(s?.contains("do script") == true)
        #expect(s?.contains("claude -p") == true)
    }

    @Test func itermScriptWritesText() {
        let s = TerminalScript.osascript(for: .iterm, command: "echo hi")
        #expect(s?.contains("iTerm") == true)
        #expect(s?.contains("write text") == true)
    }

    @Test func warpHasNoScript() {
        #expect(TerminalScript.osascript(for: .warp, command: "echo hi") == nil)
    }

    @Test func openFolderScriptChangesDirectory() {
        let s = TerminalScript.openFolderScript(for: .terminal, cwd: "/tmp/my repo")
        #expect(s?.contains("do script") == true)
        #expect(s?.contains("cd '/tmp/my repo'") == true)
    }

    @Test func escapesDoubleQuotesAndBackslashes() {
        let s = TerminalScript.osascript(for: .terminal, command: #"say "hi\bye""#)
        // AppleScript string content must escape " and \
        #expect(s?.contains(#"\"hi\\bye\""#) == true)
    }
}
