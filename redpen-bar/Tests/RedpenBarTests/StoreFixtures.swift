import Foundation
import Darwin
import RedpenBarCore

/// Disposable HOME + config + queue/report folders for store tests. Nothing here
/// touches the real user state.
struct StoreFixture {
    let root: URL
    let home: URL
    let config: URL
    let reportDir: URL
    let queueDir: URL

    init() throws {
        // Resolve /var -> /private/var up front (Foundation's own resolver keeps
        // /var) so paths compare equal with what the scanner reports back.
        let temp = FileManager.default.temporaryDirectory.path
        let resolved = temp.withCString { Darwin.realpath($0, nil) }
        let base = resolved.map { String(cString: $0) } ?? temp
        free(resolved)
        root = URL(fileURLWithPath: base)
            .appendingPathComponent("redpen-bar-store-\(UUID().uuidString)")
        home = root.appendingPathComponent("home")
        reportDir = root.appendingPathComponent("reports")
        queueDir = root.appendingPathComponent("queue")
        config = root.appendingPathComponent("config.sh")
        for dir in [home, reportDir, queueDir, queueDir.appendingPathComponent("logs")] {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        try """
        REVIEW_QUEUE_DIR="\(queueDir.path)"
        REVIEW_REPORT_DIR="\(reportDir.path)"
        REVIEW_TRIGGER="stop"
        """.write(to: config, atomically: true, encoding: .utf8)
    }

    /// A minimal waiting review the scanner recognises. Returns its URL.
    @discardableResult
    func writeReview(_ name: String, worktree: String, project: String = "/repo", body: String = "High app.php:1 issue") throws -> URL {
        let url = reportDir.appendingPathComponent(name)
        try """
        ---
        repo: \(project)
        worktree: \(worktree)
        branch: feat
        created: 2026-08-15T10:00:00Z
        high_stakes: false
        clean: false
        findings_high: 1
        findings_medium: 0
        findings_low: 0
        ---

        \(body)

        """.write(to: url, atomically: true, encoding: .utf8)
        return url
    }

    func configText() -> String {
        (try? String(contentsOf: config, encoding: .utf8)) ?? ""
    }

    func remove() {
        try? FileManager.default.removeItem(at: root)
    }
}

/// Lets a test hold an injected command runner open until it decides the
/// "child" has finished, so asynchronous state can be observed mid-flight.
final class RunnerGate: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<RedpenCommandResult, Never>?
    private(set) var calls: [[String]] = []

    func wait(_ arguments: [String]) async -> RedpenCommandResult {
        await withCheckedContinuation { cont in
            lock.lock()
            calls.append(arguments)
            continuation = cont
            lock.unlock()
        }
    }

    var isWaiting: Bool { lock.lock(); defer { lock.unlock() }; return continuation != nil }

    func resume(_ result: RedpenCommandResult) {
        lock.lock()
        let cont = continuation
        continuation = nil
        lock.unlock()
        cont?.resume(returning: result)
    }
}

/// Poll on the main actor until `condition` holds or the deadline passes.
@MainActor
func waitUntil(timeout: TimeInterval = 5, _ condition: @MainActor () -> Bool) async -> Bool {
    let deadline = Date().addingTimeInterval(timeout)
    while Date() < deadline {
        if condition() { return true }
        try? await Task.sleep(nanoseconds: 10_000_000)
    }
    return condition()
}
