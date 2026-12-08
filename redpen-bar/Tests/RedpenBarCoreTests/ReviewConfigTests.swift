import Testing
import Foundation
@testable import RedpenBarCore

struct ReviewConfigTests {
    private func tmpHome() -> URL {
        let u = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent(UUID().uuidString)
        try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        return u
    }

    @Test func defaultsWhenNoConfig() {
        let home = tmpHome()
        let paths = ReviewConfig.resolve(configPath: home.appendingPathComponent("none.sh"), home: home)
        #expect(paths.reportDir.path == home.appendingPathComponent("RedPenReviewQueue/reviews").path)
        #expect(paths.queueDir.path == home.appendingPathComponent("RedPenReviewQueue").path)
        #expect(paths.implementedDir.path ==
                home.appendingPathComponent("RedPenReviewQueue/reviews/implemented").path)
    }

    @Test func overridesWithHomeExpansion() throws {
        let home = tmpHome()
        let cfg = home.appendingPathComponent("config.sh")
        try """
        REVIEW_REPORT_DIR="$HOME/Notes/Code Reviews"
        REVIEW_QUEUE_DIR="${HOME}/ReviewQueue"
        """.write(to: cfg, atomically: true, encoding: .utf8)
        let paths = ReviewConfig.resolve(configPath: cfg, home: home)
        #expect(paths.reportDir.path == home.appendingPathComponent("Notes/Code Reviews").path)
        #expect(paths.queueDir.path == home.appendingPathComponent("ReviewQueue").path)
    }
}
