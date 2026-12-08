import Testing
@testable import RedpenBarCore

struct FrontmatterTests {
    @Test func parsesLeadingBlock() {
        let text = """
        ---
        repo: example-app
        branch: test-redpen
        findings_high: 3
        ---

        ## body
        high: ignored outside the block
        """
        let fm = Frontmatter.parse(text)
        #expect(fm["repo"] == "example-app")
        #expect(fm["branch"] == "test-redpen")
        #expect(fm["findings_high"] == "3")
        #expect(fm["high"] == nil)
    }

    @Test func noBlockYieldsEmpty() {
        #expect(Frontmatter.parse("no header here\nrepo: x").isEmpty)
    }

    @Test func bodyStripsFrontmatter() {
        let text = "---\nrepo: example-app\n---\n\n## body\nline two"
        #expect(Frontmatter.body(text) == "## body\nline two")
    }

    @Test func bodyWithoutBlockIsUnchanged() {
        #expect(Frontmatter.body("plain report") == "plain report")
    }

    @Test func bodyWithUnclosedBlockIsUnchanged() {
        let text = "---\nrepo: example-app\nno closing fence"
        #expect(Frontmatter.body(text) == text)
    }
}
