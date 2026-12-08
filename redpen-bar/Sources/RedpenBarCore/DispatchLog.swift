import Foundation

/// One dispatch: which review was handed to which backend, and when.
public struct DispatchRecord: Codable, Hashable, Sendable {
    public let path: String
    public let backendID: String
    public let at: Date
    public let delivery: String?
    /// Legacy dispatches predate delivery metadata and retain their original sent state.
    public var isWithAgent: Bool { delivery != "copy" }

    public var displayLabel: String {
        switch delivery { case "copy": return "Command copied"; case "terminal": return "Opened in terminal"; default: return "Handed off" }
    }
    public init(path: String, backendID: String, at: Date, delivery: String? = nil) {
        self.path = path; self.backendID = backendID; self.at = at; self.delivery = delivery
    }
}

/// Persistent record of handed-off reviews, keyed by review file path. Used to
/// show a "sent" badge and to avoid silently re-running the same fix. Kept out of
/// config.sh because it is churny state, not settings.
public struct DispatchLog: Equatable, Sendable {
    public private(set) var records: [String: DispatchRecord]

    public init(records: [String: DispatchRecord] = [:]) {
        self.records = records
    }

    /// Total: a missing or unreadable/corrupt file yields an empty log.
    public static func load(at url: URL) -> DispatchLog {
        guard let data = try? Data(contentsOf: url),
              let recs = try? JSONDecoder().decode([String: DispatchRecord].self, from: data)
        else { return DispatchLog() }
        return DispatchLog(records: recs)
    }

    public func save(at url: URL) throws {
        // The CLI refuses linked dispatch logs in this semi-trusted queue.
        var entry = stat()
        if lstat(url.path, &entry) == 0, entry.st_mode & S_IFMT != S_IFREG {
            throw CocoaError(.fileWriteInvalidFileName)
        }
        let data = try JSONEncoder().encode(records)
        try data.write(to: url, options: .atomic)
    }

    public mutating func add(path: String, backendID: String, at: Date, delivery: String? = nil) {
        records[path] = DispatchRecord(path: path, backendID: backendID, at: at, delivery: delivery)
    }

    /// Drop records whose review is no longer in the given set (e.g. archived or
    /// deleted), so stale badges disappear.
    public mutating func prune(keeping paths: Set<String>) {
        records = records.filter { paths.contains($0.key) }
    }
}
