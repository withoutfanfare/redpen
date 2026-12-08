import Testing
import Foundation
@testable import RedpenBar

struct FolderWatcherTests {
    // A callback holding the last reference runs deinit, and so stop(), on the
    // watcher's own queue. A sync onto that queue traps rather than failing.
    @Test func stopOnTheWatcherQueueDoesNotTrap() {
        let watcher = FolderWatcher(paths: []) {}
        watcher.queue.sync { watcher.stop() }
    }

    @MainActor @Test func observesReportsBeforeAndAfterFolderRecreation() async throws {
        let fixture = try StoreFixture()
        defer { fixture.remove() }
        let first = fixture.reportDir.appendingPathComponent("first.md")
        let second = fixture.reportDir.appendingPathComponent("second.md")
        var observed: Set<String> = []
        let watcher = FolderWatcher(paths: [fixture.reportDir], debounce: 0.03) {
            for url in [first, second] where FileManager.default.fileExists(atPath: url.path) {
                observed.insert(url.lastPathComponent)
            }
        }
        watcher.start()
        defer { watcher.stop() }
        try Data().write(to: first)
        #expect(await waitUntil { observed.contains("first.md") })
        try FileManager.default.removeItem(at: fixture.reportDir)
        try FileManager.default.createDirectory(at: fixture.reportDir, withIntermediateDirectories: false)
        try Data().write(to: second)
        #expect(await waitUntil { observed.contains("second.md") })
    }
}
