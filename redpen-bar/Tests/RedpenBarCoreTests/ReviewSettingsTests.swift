import Testing
import Foundation
@testable import RedpenBarCore

struct ReviewSettingsTests {
    private func tmpHome() -> URL {
        let u = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent(UUID().uuidString)
        try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        return u
    }

    // MARK: read

    @Test func defaultsWhenNoFile() {
        let home = tmpHome()
        let s = ReviewSettings.read(configPath: home.appendingPathComponent("none.sh"), home: home)
        #expect(s.reportDir.path == home.appendingPathComponent("RedPenReviewQueue/reviews").path)
        #expect(s.queueDir.path == home.appendingPathComponent("RedPenReviewQueue").path)
        #expect(s.useCodex == false)
        #expect(s.trigger == "stop")
        #expect(s.baseBranch == "main")
    }

    @Test func readsOverridesWithQuotesHomeAndTrailingComments() throws {
        let home = tmpHome()
        let cfg = home.appendingPathComponent("config.sh")
        // trailing comments are exactly what the shipped template writes
        try """
        REVIEW_REPORT_DIR="$HOME/Code Reviews"   # where reports are written
        REVIEW_QUEUE_DIR="${HOME}/ReviewQueue"
        REVIEW_USE_CODEX="true"                  # cross-vendor pass
        REVIEW_TRIGGER="session-end"             # stop | session-end
        REVIEW_BASE_BRANCH="develop"             # integration branch
        """.write(to: cfg, atomically: true, encoding: .utf8)
        let s = ReviewSettings.read(configPath: cfg, home: home)
        #expect(s.reportDir.path == home.appendingPathComponent("Code Reviews").path)
        #expect(s.queueDir.path == home.appendingPathComponent("ReviewQueue").path)
        #expect(s.useCodex == true)
        #expect(s.trigger == "session-end")
        #expect(s.baseBranch == "develop")
    }

    @Test func oddTriggerFallsBackToStop() throws {
        let home = tmpHome()
        let cfg = home.appendingPathComponent("config.sh")
        try #"REVIEW_TRIGGER="whenever""#.write(to: cfg, atomically: true, encoding: .utf8)
        #expect(ReviewSettings.read(configPath: cfg, home: home).trigger == "stop")
    }

    // MARK: rewrite

    private let sample = """
    # header comment
    REVIEW_QUEUE_DIR="$HOME/RedPenReviewQueue"
    REVIEW_BASE_BRANCH="main"                  # integration branch

    REVIEW_SENSITIVE_PATTERNS=(
      "*auth*" "*payment*"
    )
    """

    @Test func replacesKeyInPlaceAndPreservesEverythingElse() {
        let out = ReviewSettings.rewrite(existing: sample, changes: ["REVIEW_BASE_BRANCH": "develop"])
        #expect(out.contains(#"REVIEW_BASE_BRANCH="develop""#))
        #expect(!out.contains(#"REVIEW_BASE_BRANCH="main""#))
        // unrelated lines survive byte-for-byte
        #expect(out.contains("# header comment"))
        #expect(out.contains(#"REVIEW_QUEUE_DIR="$HOME/RedPenReviewQueue""#))
        #expect(out.contains("REVIEW_SENSITIVE_PATTERNS=("))
        #expect(out.contains(#"  "*auth*" "*payment*""#))
        // a blank line is preserved
        #expect(out.contains("\n\nREVIEW_SENSITIVE_PATTERNS"))
    }

    @Test func savesTheLastExportedAssignment() {
        let before = "REVIEW_BASE_BRANCH=main\nexport REVIEW_BASE_BRANCH=staging\n"
        let after = ReviewSettings.rewrite(existing: before, changes: ["REVIEW_BASE_BRANCH": "develop"])
        #expect(after.contains("export REVIEW_BASE_BRANCH=\"develop\""))
        #expect(ConfigParse.value(for: "REVIEW_BASE_BRANCH", in: after, home: URL(fileURLWithPath: "/tmp")) == "develop")
    }

    @Test func appendsMissingKey() {
        let out = ReviewSettings.rewrite(existing: sample, changes: ["REVIEW_USE_CODEX": "true"])
        #expect(out.contains(#"REVIEW_USE_CODEX="true""#))
        // original content untouched
        #expect(out.contains("REVIEW_SENSITIVE_PATTERNS=("))
    }

    @Test func createsFileFromEmpty() {
        let out = ReviewSettings.rewrite(existing: "", changes: ["REVIEW_TRIGGER": "stop"])
        #expect(out == "REVIEW_TRIGGER=\"stop\"\n")
    }

    @Test func quotesAndEscapesValues() {
        let out = ReviewSettings.rewrite(
            existing: "", changes: ["REVIEW_REPORT_DIR": "/Users/me/Code Reviews/$x`d\""])
        #expect(out.contains(#"REVIEW_REPORT_DIR="/Users/me/Code Reviews/\$x\`d\"""#))
    }

    @Test func writtenPathWithSpaceRoundTrips() throws {
        let home = tmpHome()
        let cfg = home.appendingPathComponent("config.sh")
        let picked = home.appendingPathComponent("Code Reviews").path
        try ReviewSettings.rewrite(existing: "", changes: ["REVIEW_REPORT_DIR": picked])
            .write(to: cfg, atomically: true, encoding: .utf8)
        #expect(ReviewSettings.read(configPath: cfg, home: home).reportDir.path == picked)
    }
}
