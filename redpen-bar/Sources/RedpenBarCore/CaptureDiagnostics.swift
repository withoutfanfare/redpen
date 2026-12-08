import Foundation

/// One distinct capture problem from the CLI's hook-errors log. Repeats of the
/// same message for the same checkout collapse into one entry, because the
/// hook retries on every turn and would otherwise fill the menu with copies.
public struct CaptureDiagnostic: Identifiable, Equatable, Sendable {
    public var id: String { (checkout ?? "") + "\u{0}" + title + "\u{0}" + (advice ?? "") }
    public let date: Date?
    public let checkout: String?
    public let title: String
    public let advice: String?
    public let count: Int

    public var project: String? { checkout.map { URL(fileURLWithPath: $0).lastPathComponent } }

    public init(date: Date?, checkout: String?, title: String, advice: String?, count: Int) {
        self.date = date; self.checkout = checkout; self.title = title
        self.advice = advice; self.count = count
    }
}

public enum CaptureDiagnostics {
    /// Lines look like `[2026-09-27 11:44:40] [/path/to/checkout] message; advice`.
    /// The checkout part is absent on older lines. Newest entry first.
    public static func parse(_ text: String) -> [CaptureDiagnostic] {
        var order: [String] = []
        var entries: [String: CaptureDiagnostic] = [:]
        for raw in text.split(whereSeparator: \.isNewline) {
            var line = Substring(raw.prefix(1000)).trimmingCharacters(in: .whitespaces)[...]
            guard !line.isEmpty else { continue }
            let date = bracketed(&line).flatMap(stamp.date(from:))
            var checkout: String?
            if line.hasPrefix("[/"), let path = bracketed(&line) { checkout = path }
            let parts = line.split(separator: ";", maxSplits: 1)
            let title = sentence(parts.first.map(String.init) ?? "")
            let advice = parts.count > 1 ? sentence(String(parts[1])) : nil
            let entry = CaptureDiagnostic(date: date, checkout: checkout, title: title, advice: advice, count: 1)
            if let existing = entries[entry.id] {
                entries[entry.id] = CaptureDiagnostic(date: date ?? existing.date, checkout: checkout,
                                                      title: title, advice: advice, count: existing.count + 1)
                order.removeAll { $0 == entry.id }
            } else {
                entries[entry.id] = entry
            }
            order.append(entry.id)
        }
        return order.reversed().compactMap { entries[$0] }
    }

    /// Removes a leading `[...] ` from `line` and returns what was inside.
    private static func bracketed(_ line: inout Substring) -> String? {
        guard line.hasPrefix("["), let close = line.range(of: "] ") else { return nil }
        let inside = String(line[line.index(after: line.startIndex)..<close.lowerBound])
        line = line[close.upperBound...]
        return inside
    }

    private static func sentence(_ text: String) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        return trimmed.prefix(1).uppercased() + trimmed.dropFirst()
    }

    private static let stamp: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_GB_POSIX")
        f.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return f
    }()
}
