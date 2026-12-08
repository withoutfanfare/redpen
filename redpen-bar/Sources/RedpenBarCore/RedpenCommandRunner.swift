import Foundation
import os

/// Statistics need the complete JSON document; ordinary commands return a diagnostic tail.
public struct RedpenCommandResult: Equatable, Sendable {
    public let succeeded: Bool
    public let detail: String
    public let output: String

    public init(succeeded: Bool, detail: String, output: String) {
        self.succeeded = succeeded
        self.detail = detail
        self.output = output
    }

    /// The last non-empty output line, trimmed and capped at 80 characters, for
    /// a one-line UI notice; nil when the child printed nothing usable.
    public var conciseOutput: String? {
        guard let line = output.split(whereSeparator: \Character.isNewline).last else { return nil }
        let text = line.trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty else { return nil }
        return text.count > 80 ? "\(text.prefix(79))…" : text
    }
}

/// Runs a command-line executable directly, keeping argument boundaries intact
/// and returning when the child exits without blocking the caller's actor.
public enum RedpenCommandRunner {
    /// Where `redpen install` puts the CLI for this user.
    public static func installedExecutable(home: URL) -> URL {
        home.appendingPathComponent(".local/bin/redpen")
    }

    public static func run(executable: URL, arguments: [String]) async -> RedpenCommandResult {
        guard FileManager.default.isExecutableFile(atPath: executable.path) else {
            return RedpenCommandResult(
                succeeded: false, detail: "redpen is not installed at \(executable.path)", output: "")
        }

        return await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let process = Process()
                let outputPipe = Pipe()
                process.executableURL = executable
                process.arguments = arguments
                process.standardInput = FileHandle.nullDevice
                process.standardOutput = outputPipe
                let statistics = arguments.first == "stats" && arguments.contains("--json")
                let errorPipe = statistics || arguments == ["health", "--json"] ? Pipe() : nil
                process.standardError = errorPipe ?? outputPipe

                do {
                    try process.run()
                } catch {
                    continuation.resume(returning: RedpenCommandResult(
                        succeeded: false, detail: "could not launch redpen: \(error.localizedDescription)",
                        output: ""))
                    return
                }

                // Diagnostics must never become part of a JSON response.
                let diagnostics = OSAllocatedUnfairLock(initialState: Data())
                let drained = DispatchGroup()
                if let errorPipe {
                    DispatchQueue.global(qos: .utility).async(group: drained) {
                        let data = read(errorPipe)
                        diagnostics.withLock { $0 = data }
                    }
                }
                var output = read(outputPipe, limit: statistics ? nil : 8192)
                drained.wait()
                if output.isEmpty { output = diagnostics.withLock { $0 } }
                process.waitUntilExit()

                let normalExit = process.terminationReason == .exit
                let status = process.terminationStatus
                let detail = normalExit
                    ? "redpen exited with status \(status)"
                    : "redpen was terminated by signal \(status)"
                continuation.resume(returning: RedpenCommandResult(
                    succeeded: normalExit && status == 0,
                    detail: detail,
                    output: String(decoding: output, as: UTF8.self)))
            }
        }
    }

    private static func read(_ pipe: Pipe, limit: Int? = 8192) -> Data {
        try? pipe.fileHandleForWriting.close()
        var data = Data()
        while let chunk = try? pipe.fileHandleForReading.read(upToCount: 4096), !chunk.isEmpty {
            data.append(chunk)
            if let limit, data.count > limit { data.removeFirst(data.count - limit) }
        }
        return data
    }
}
