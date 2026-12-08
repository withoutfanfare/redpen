import Foundation

/// The everyday redpen settings the menu-bar app can edit, mapped 1:1 onto the
/// `config.sh` keys the `redpen` bash tool reads. One shared source of truth: the
/// app reads these on open and writes them back in place, so the two never drift.
public struct ReviewSettings: Equatable {
    public var reportDir: URL       // REVIEW_REPORT_DIR
    public var queueDir: URL        // REVIEW_QUEUE_DIR
    public var useCodex: Bool       // REVIEW_USE_CODEX
    public var trigger: String      // REVIEW_TRIGGER — "stop" | "session-end"
    public var baseBranch: String   // REVIEW_BASE_BRANCH
    public var maxWorkers: Int      // REVIEW_MAX_WORKERS

    public static let triggerOptions = ["stop", "session-end"]
    public static let workerOptions = 1...4

    public init(reportDir: URL, queueDir: URL, useCodex: Bool, trigger: String, baseBranch: String, maxWorkers: Int = 1) {
        self.reportDir = reportDir
        self.queueDir = queueDir
        self.useCodex = useCodex
        self.trigger = trigger
        self.baseBranch = baseBranch
        self.maxWorkers = maxWorkers
    }

    /// Reads the keys, filling defaults for any missing/empty one. Never
    /// throws — a missing or unreadable file yields all-defaults.
    public static func read(configPath: URL, home: URL) -> ReviewSettings {
        let text = (try? String(contentsOf: configPath, encoding: .utf8)) ?? ""
        func url(_ key: String, _ fallback: String) -> URL {
            URL(fileURLWithPath: ConfigParse.value(for: key, in: text, home: home)
                ?? home.appendingPathComponent(fallback).path)
        }
        let trigger = ConfigParse.value(for: "REVIEW_TRIGGER", in: text, home: home) ?? "stop"
        let workers = ConfigParse.value(for: "REVIEW_MAX_WORKERS", in: text, home: home)
        return ReviewSettings(
            reportDir: url("REVIEW_REPORT_DIR", "RedPenReviewQueue/reviews"),
            queueDir: url("REVIEW_QUEUE_DIR", "RedPenReviewQueue"),
            useCodex: (ConfigParse.value(for: "REVIEW_USE_CODEX", in: text, home: home) ?? "false") == "true",
            // constrain to what the picker offers, so an odd on-disk value can't wedge the UI
            trigger: triggerOptions.contains(trigger) ? trigger : "stop",
            baseBranch: ConfigParse.value(for: "REVIEW_BASE_BRANCH", in: text, home: home) ?? "main",
            maxWorkers: workerOptions.first { String($0) == workers } ?? 1)
    }

    /// Returns new `config.sh` text: each changed `KEY` has its line replaced in
    /// place; a key with no existing line is appended. Every other line is kept
    /// byte-for-byte — comments, blanks, the `REVIEW_SENSITIVE_PATTERNS` array,
    /// unknown keys. Values are double-quoted and shell-escaped so a path is
    /// stored literally with no accidental expansion when redpen sources the file.
    public static func rewrite(existing: String, changes: [String: String]) -> String {
        // components/joined round-trips a trailing newline exactly (["a","b",""]
        // → "a\nb\n"), so untouched files stay byte-for-byte identical.
        var lines = existing.components(separatedBy: "\n")
        var present = Set<String>()
        for i in lines.indices {
            guard let assignment = ConfigParse.assignment(lines[i][...]), let value = changes[assignment.name] else { continue }
            lines[i] = "\(assignment.exported ? "export " : "")\(assignment.name)=\(quote(value))"
            present.insert(assignment.name)
        }
        let appended = changes.keys.filter { !present.contains($0) }.sorted()
            .map { "\($0)=\(quote(changes[$0]!))" }
        if !appended.isEmpty {
            // keep the file's trailing newline: insert before a lone empty last line
            if lines.last == "" { lines.insert(contentsOf: appended, at: lines.count - 1) }
            else { lines.append(contentsOf: appended) }
        }
        return lines.joined(separator: "\n")
    }

    private static func quote(_ value: String) -> String {
        var out = "\""
        for c in value {
            if c == "\\" || c == "\"" || c == "`" || c == "$" { out.append("\\") }
            out.append(c)
        }
        out.append("\"")
        return out
    }
}

/// Read simple assignments in source order without executing shell code from Settings.
enum ConfigParse {
    static func value(for key: String, in text: String, home: URL) -> String? {
        var variables = ["HOME": home.path]
        for raw in text.split(separator: "\n") {
            guard let field = assignment(raw) else { continue }
            variables[field.name] = value(field.rhs, variables: variables)
        }
        return variables[key].flatMap { $0.isEmpty ? nil : $0 }
    }

    static func assignment(_ raw: Substring) -> (name: String, rhs: Substring, exported: Bool)? {
        var line = raw.drop(while: \.isWhitespace)
        let exported = line.hasPrefix("export") && line.dropFirst(6).first?.isWhitespace == true
        if exported { line = line.dropFirst(6).drop(while: \.isWhitespace) }
        guard let equal = line.firstIndex(of: "=") else { return nil }
        let name = line[..<equal]
        guard let first = name.first, first.isLetter || first == "_",
              name.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "_" }) else { return nil }
        return (String(name), line[line.index(after: equal)...], exported)
    }

    private static func value(_ rhs: Substring, variables: [String: String]) -> String {
        var rest = rhs
        var result = ""
        var quote: Character?
        if rest == "~" || rest.hasPrefix("~/") {
            result = variables["HOME"] ?? ""
            rest.removeFirst()
        }
        while let c = rest.popFirst() {
            if let q = quote, c == q { quote = nil; continue }
            if quote == nil {
                if c == "\"" || c == "'" { quote = c; continue }
                if c.isWhitespace { break }
            }
            if quote != "'", c == "\\", let next = rest.first,
               quote == nil || "$`\"\\".contains(next) {
                result.append(rest.removeFirst())
            } else if c == "$", quote != "'" {
                let braced = rest.first == "{"
                let name = (braced ? rest.dropFirst() : rest).prefix { $0.isLetter || $0.isNumber || $0 == "_" }
                let suffix = rest.dropFirst(name.count + (braced ? 1 : 0))
                if let replacement = variables[String(name)], !braced || suffix.first == "}" {
                    result += replacement
                    rest = braced ? suffix.dropFirst() : suffix
                } else { result.append(c) }
            } else { result.append(c) }
        }
        return result
    }
}
