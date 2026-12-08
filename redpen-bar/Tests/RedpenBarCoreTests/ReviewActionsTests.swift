import Testing
import Foundation
@testable import RedpenBarCore

struct ReviewActionsTests {
    @Test func moveIntoImplemented() throws {
        let fm = FileManager.default
        let root = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent(UUID().uuidString)
        let reportDir = root.appendingPathComponent("reviews")
        try fm.createDirectory(at: reportDir, withIntermediateDirectories: true)
        let src = reportDir.appendingPathComponent("P-b-20260703-070000.md")
        try "report".write(to: src, atomically: true, encoding: .utf8)
        let r = Review(id: src.path, project: "P", branch: "b", created: nil, findings: nil,
                       highStakes: false, url: src, stage: .waitingForYou)
        let implemented = reportDir.appendingPathComponent("implemented")

        let moved = try ImplementedMover.move(r, into: implemented)
        #expect(!fm.fileExists(atPath: src.path))
        #expect(fm.fileExists(atPath: moved.path))
        #expect(moved.deletingLastPathComponent().lastPathComponent == "implemented")
    }

    @Test func moveResetsModificationDate() throws {
        let fm = FileManager.default
        let root = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent(UUID().uuidString)
        let reportDir = root.appendingPathComponent("reviews")
        try fm.createDirectory(at: reportDir, withIntermediateDirectories: true)
        let src = reportDir.appendingPathComponent("P-b-20260101-000000.md")
        try "report".write(to: src, atomically: true, encoding: .utf8)
        // Age the source file well into the past.
        let old = Date(timeIntervalSince1970: 1_704_067_200) // 2024-01-01
        try fm.setAttributes([.modificationDate: old], ofItemAtPath: src.path)
        let r = Review(id: src.path, project: "P", branch: "b", created: nil, findings: nil,
                       highStakes: false, url: src, stage: .waitingForYou)
        let implemented = reportDir.appendingPathComponent("implemented")

        let now = Date(timeIntervalSince1970: 1_767_225_600) // 2026-01-01
        let moved = try ImplementedMover.move(r, into: implemented, now: now)

        let attrs = try fm.attributesOfItem(atPath: moved.path)
        let mtime = attrs[.modificationDate] as? Date
        #expect(mtime == now)
    }
}
