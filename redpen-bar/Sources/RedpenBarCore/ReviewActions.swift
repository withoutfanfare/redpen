import Foundation

public enum ImplementedMover {
    public static func move(_ review: Review, into implementedDir: URL,
                            now: Date = Date()) throws -> URL {
        let fm = FileManager.default
        try fm.createDirectory(at: implementedDir, withIntermediateDirectories: true)
        let base = review.url.deletingPathExtension().lastPathComponent
        var dest = implementedDir.appendingPathComponent("\(base).md")
        var n = 2
        while fm.fileExists(atPath: dest.path) {
            dest = implementedDir.appendingPathComponent("\(base)-\(n).md")
            n += 1
        }
        try fm.moveItem(at: review.url, to: dest)
        // Reset the clock: retention deletes archived reviews 30 days after
        // they land here, not 30 days after they were written.
        try? fm.setAttributes([.modificationDate: now], ofItemAtPath: dest.path)
        return dest
    }
}
