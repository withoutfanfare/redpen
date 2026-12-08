import Testing
import Foundation
@testable import RedpenBarCore

struct RedpenCommandRunnerTests {
    /// Write an executable shell script to a fresh temp file and return its URL.
    private func executableScript(_ body: String) throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("redpen-runner-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent("fixture.sh")
        try body.write(to: url, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
        return url
    }

    @Test func preservesArgumentsAndCapturesNoisyOutput() async throws {
        let fixture = try executableScript("""
        #!/bin/sh
        printf '%s\\n' "$@"
        i=0; while [ $i -lt 1000 ]; do printf 'noise-%04d\\n' "$i"; i=$((i+1)); done
        printf 'final line\\n'
        """)
        let result = await RedpenCommandRunner.run(
            executable: fixture, arguments: ["two words", "$(literal)", "a;b"])
        #expect(result.succeeded)
        #expect(result.detail == "redpen exited with status 0")
        // Only the tail is retained; the arguments were printed first and long
        // since scrolled off, so check the drain kept running to the end.
        #expect(result.output.utf8.count <= 8192)
        #expect(result.output.hasSuffix("final line\n"))
        #expect(result.conciseOutput == "final line")

        // Argument boundaries: a shorter run where the arguments stay in the tail.
        let echo = try executableScript("#!/bin/sh\nprintf '[%s]' \"$@\"\n")
        let echoed = await RedpenCommandRunner.run(executable: echo, arguments: ["two words", "$(literal)", "a;b"])
        #expect(echoed.output == "[two words][$(literal)][a;b]")
    }

    @Test func missingExecutableFailsWithoutLaunching() async {
        let result = await RedpenCommandRunner.run(
            executable: URL(fileURLWithPath: "/nonexistent/redpen-\(UUID().uuidString)"),
            arguments: ["tidy"])
        #expect(!result.succeeded)
        #expect(result.detail.contains("not installed"))
        #expect(result.output.isEmpty)
    }

    @Test func statisticsKeepsCompleteJSONSeparateFromDiagnostics() async throws {
        let longValue = String(repeating: "a", count: 12000)
        let json = "{\"report\":\"\(longValue)\"}"
        let fixture = try executableScript("#!/bin/sh\nprintf '%s' '\(json)'\necho diagnostic >&2\n")
        defer { try? FileManager.default.removeItem(at: fixture.deletingLastPathComponent()) }
        let result = await RedpenCommandRunner.run(executable: fixture, arguments: ["stats", "--json", "--days", "30"])
        #expect(result.succeeded)
        #expect(result.output == json)
    }

    @Test func launchErrorIsDistinctFromExitStatus() async throws {
        // Executable bit set but not a runnable program: launch itself fails.
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("redpen-runner-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: dir.path)
        let result = await RedpenCommandRunner.run(executable: dir, arguments: [])
        #expect(!result.succeeded)
        #expect(result.detail.hasPrefix("could not launch redpen"))
    }

    @Test func nonZeroExitIsReported() async throws {
        let fixture = try executableScript("#!/bin/sh\necho 'redpen: something broke' >&2\nexit 7\n")
        let result = await RedpenCommandRunner.run(executable: fixture, arguments: [])
        #expect(!result.succeeded)
        #expect(result.detail == "redpen exited with status 7")
        #expect(result.conciseOutput == "redpen: something broke")
    }

    @Test func signalTerminationIsReported() async throws {
        let fixture = try executableScript("#!/bin/sh\nkill -TERM $$\n")
        let result = await RedpenCommandRunner.run(executable: fixture, arguments: [])
        #expect(!result.succeeded)
        #expect(result.detail == "redpen was terminated by signal 15")
    }

    @Test func conciseOutputTrimsAndCaps() {
        let long = String(repeating: "x", count: 100)
        let result = RedpenCommandResult(succeeded: true, detail: "", output: "first\n  \(long)  \n")
        #expect(result.conciseOutput?.count == 80)
        #expect(result.conciseOutput?.hasSuffix("…") == true)
        #expect(RedpenCommandResult(succeeded: true, detail: "", output: "\n\n").conciseOutput == nil)
    }
}
