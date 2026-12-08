import Foundation
import Darwin

/// Reports are semi-untrusted queue artefacts. Open the file itself without
/// following links, reject devices/FIFOs, and cap allocations before reading.
public enum ReviewFile {
    public static let maximumBytes = 2 * 1024 * 1024

    public static func text(at url: URL, limit: Int = maximumBytes) -> String? {
        let fd = url.path.withCString { Darwin.open($0, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC) }
        guard fd >= 0 else { return nil }
        defer { Darwin.close(fd) }
        var info = stat()
        guard fstat(fd, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG,
              info.st_size >= 0, info.st_size <= limit else { return nil }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 8192)
        while data.count <= limit {
            let count = Darwin.read(fd, &buffer, min(buffer.count, limit + 1 - data.count))
            // Lossy on purpose: one half-cut character must not hide a whole report.
            // Windows line endings are folded so every "\n" split sees whole lines.
            if count == 0 {
                return String(decoding: data, as: UTF8.self).replacingOccurrences(of: "\r\n", with: "\n")
            }
            if count < 0 { if errno == EINTR { continue }; return nil }
            data.append(contentsOf: buffer.prefix(count))
        }
        return nil
    }
}
