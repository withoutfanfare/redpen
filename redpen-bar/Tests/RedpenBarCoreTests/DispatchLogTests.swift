import Testing
import Foundation
@testable import RedpenBarCore

struct DispatchLogTests {
    private func tempURL() -> URL {
        URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent(UUID().uuidString + ".json")
    }

    @Test func roundTripsThroughDisk() throws {
        let url = tempURL()
        var log = DispatchLog.load(at: url)          // missing file -> empty
        #expect(log.records.isEmpty)
        log.add(path: "/r/a.md", backendID: "claude", at: Date(timeIntervalSince1970: 100))
        try log.save(at: url)

        let reloaded = DispatchLog.load(at: url)
        #expect(reloaded.records["/r/a.md"]?.backendID == "claude")
        #expect(reloaded.records["/r/a.md"]?.at == Date(timeIntervalSince1970: 100))
    }

    @Test func addOverwritesSamePath() {
        var log = DispatchLog()
        log.add(path: "/r/a.md", backendID: "claude", at: Date(timeIntervalSince1970: 1))
        log.add(path: "/r/a.md", backendID: "codex", at: Date(timeIntervalSince1970: 2))
        #expect(log.records.count == 1)
        #expect(log.records["/r/a.md"]?.backendID == "codex")
    }

    @Test func pruneDropsPathsNotKept() {
        var log = DispatchLog()
        log.add(path: "/r/a.md", backendID: "claude", at: Date())
        log.add(path: "/r/b.md", backendID: "claude", at: Date())
        log.prune(keeping: ["/r/a.md"])
        #expect(Array(log.records.keys) == ["/r/a.md"])
    }

    @Test func loadOnCorruptFileReturnsEmpty() throws {
        let url = tempURL()
        try "not json".write(to: url, atomically: true, encoding: .utf8)
        #expect(DispatchLog.load(at: url).records.isEmpty)
    }
}
