import Foundation

/// Reader for the machine-level shared agent registry written by Spool
/// (`~/.config/agent-registry/agents.json`). Read is total: a missing,
/// malformed, empty, or wrong-version file yields nil and callers fall
/// back to `Backend.defaults`, so a bad registry can never wedge the app.
public enum AgentRegistry {
    private struct File: Decodable {
        let registry_version: Int
        let agents: [String: Entry]
    }
    private struct Entry: Decodable {
        let command: String
    }

    /// Known-good non-interactive hand-off prefixes per CLI command. A registry
    /// agent without one falls back to its bare command; the user corrects
    /// any wrong flag in Settings (same contract as `Backend.defaults`).
    private static let knownPrefixes = [
        "claude": "claude",  // interactive, so the terminal shows each step as it works
        "codex": "codex exec",
        "opencode": "opencode run",
        "kimi": "kimi",
    ]

    public static func defaultURL(home: URL) -> URL {
        home.appendingPathComponent(".config/agent-registry/agents.json")
    }

    /// Backends from the registry, sorted by id, or nil when unusable.
    public static func backends(at url: URL) -> [Backend]? {
        guard let data = try? Data(contentsOf: url),
              let file = try? JSONDecoder().decode(File.self, from: data),
              file.registry_version == 1, !file.agents.isEmpty
        else { return nil }
        return file.agents.keys.sorted().map { id in
            let command = file.agents[id]!.command
            // Keyed by command, not id: the registry may call claude "claude-code".
            return Backend(id: id, name: id.capitalized,
                           prefix: knownPrefixes[command] ?? command)
        }
    }
}
