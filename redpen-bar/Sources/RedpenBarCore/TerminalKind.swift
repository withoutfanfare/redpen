import Foundation

/// Terminal apps the user can pick for "run in terminal" delivery. Raw values are
/// the strings stored in config.sh.
public enum TerminalKind: String, CaseIterable, Sendable {
    case terminal, iterm, warp

    public var displayName: String {
        switch self {
        case .terminal: return "Terminal"
        case .iterm: return "iTerm"
        case .warp: return "Warp"
        }
    }

    public var bundleID: String {
        switch self {
        case .terminal: return "com.apple.Terminal"
        case .iterm: return "com.googlecode.iterm2"
        case .warp: return "dev.warp.Warp-Stable"
        }
    }
}

public enum TerminalScript {
    /// AppleScript that opens a new window in `kind` and runs `command`. Returns
    /// nil for Warp, which exposes no scripting to inject a command — the launcher
    /// falls back to opening Warp at the folder with the command on the clipboard.
    public static func osascript(for kind: TerminalKind, command: String) -> String? {
        let c = escape(command)
        switch kind {
        case .terminal:
            return """
            tell application "Terminal"
                activate
                do script "\(c)"
            end tell
            """
        case .iterm:
            return """
            tell application "iTerm"
                activate
                set w to (create window with default profile)
                tell current session of w to write text "\(c)"
            end tell
            """
        case .warp:
            return nil
        }
    }

    public static func openFolderScript(for kind: TerminalKind, cwd: String) -> String? {
        osascript(for: kind, command: "cd \(HandoffCommand.shellQuote(cwd))")
    }

    /// Escape a value for embedding inside an AppleScript double-quoted string:
    /// backslashes first, then double quotes.
    private static func escape(_ s: String) -> String {
        s.replacingOccurrences(of: "\\", with: "\\\\")
         .replacingOccurrences(of: "\"", with: "\\\"")
    }
}
