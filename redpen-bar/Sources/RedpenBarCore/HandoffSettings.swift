import Foundation

/// App-only handoff preferences, stored as extra `config.sh` keys (redpen sources
/// them harmlessly as unused vars). Read is total: missing/invalid values fall
/// back to defaults so a hand-edited file can never wedge the UI.
public struct HandoffSettings: Equatable {
    public var backendID: String
    public var delivery: Delivery
    public var terminal: TerminalKind
    public var prefixes: [String: String]   // backend id -> overridden prefix
    public var available: [Backend]         // base list before overrides

    public static let keyBackend = "REVIEW_HANDOFF_BACKEND"
    public static let keyDelivery = "REVIEW_HANDOFF_DELIVERY"
    public static let keyTerminal = "REVIEW_HANDOFF_TERMINAL"
    public static func prefixKey(for id: String) -> String {
        // A registry id such as "claude-code" is not a valid shell variable name.
        "REVIEW_HANDOFF_PREFIX_\(String(id.uppercased().map { $0.isLetter || $0.isNumber ? $0 : "_" }))"
    }

    public init(backendID: String, delivery: Delivery, terminal: TerminalKind,
                prefixes: [String: String], available: [Backend] = Backend.defaults) {
        self.backendID = backendID; self.delivery = delivery
        self.terminal = terminal; self.prefixes = prefixes
        self.available = available
    }

    public static func read(text: String, home: URL,
                            available: [Backend] = Backend.defaults) -> HandoffSettings {
        func val(_ key: String) -> String? { ConfigParse.value(for: key, in: text, home: home) }
        let backendID = val(keyBackend) ?? "claude"
        // "Hand Off" should start the fix; a copied command does nothing until
        // pasted, which read as a hand-off that never began (18 Nov 2026).
        let delivery = (val(keyDelivery)).flatMap(Delivery.init(rawValue:)) ?? .terminal
        let terminal = (val(keyTerminal)).flatMap(TerminalKind.init(rawValue:)) ?? .terminal
        var prefixes: [String: String] = [:]
        for b in available {
            if let p = val(prefixKey(for: b.id)) { prefixes[b.id] = p }
        }
        return HandoffSettings(backendID: backendID, delivery: delivery,
                               terminal: terminal, prefixes: prefixes,
                               available: available)
    }

    public var backends: [Backend] { Backend.applying(prefixes: prefixes, to: available) }

    /// The configured default backend: by id, else the one whose command is
    /// the saved choice (a registry may name claude "claude-code"), else the first.
    public var backend: Backend {
        let all = backends
        if let b = all.first(where: { $0.id == backendID }) { return b }
        let byCommand = available.firstIndex { $0.prefix.split(separator: " ").first.map(String.init) == backendID }
        return all[byCommand ?? 0]
    }
}
