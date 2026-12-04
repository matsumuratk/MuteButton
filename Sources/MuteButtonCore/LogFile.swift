import Foundation

/// An append-only log file with a size limit. When appending would grow the file past `maxBytes`, the
/// file is renamed to `name.1.ext` (older copies shift to `.2`, … up to `keep`, and the oldest is removed)
/// and a new file is started, so the logs never take more than about `maxBytes × (keep + 1)`.
/// Not thread-safe: call it from one serial queue.
public final class LogFile {
    public let url: URL
    public let maxBytes: Int
    public let keep: Int

    public init(url: URL, maxBytes: Int = 1_000_000, keep: Int = 2) {
        self.url = url
        self.maxBytes = maxBytes
        self.keep = max(0, keep)
    }

    /// The rotated copy `index` (1 is the newest), e.g. `events.1.log`.
    public func rotatedURL(_ index: Int) -> URL {
        let base = url.deletingPathExtension().lastPathComponent
        let ext = url.pathExtension
        let name = ext.isEmpty ? "\(base).\(index)" : "\(base).\(index).\(ext)"
        return url.deletingLastPathComponent().appendingPathComponent(name)
    }

    public func append(_ line: String) {
        let data = Data(line.utf8)
        let fm = FileManager.default
        try? fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let size = (try? fm.attributesOfItem(atPath: url.path)[.size] as? Int) ?? 0
        if size > 0, size + data.count > maxBytes { rotate() }
        if !fm.fileExists(atPath: url.path) {
            fm.createFile(atPath: url.path, contents: nil)
        }
        guard let file = try? FileHandle(forWritingTo: url) else { return }
        defer { try? file.close() }
        _ = try? file.seekToEnd()
        try? file.write(contentsOf: data)
    }

    private func rotate() {
        let fm = FileManager.default
        guard keep > 0 else {
            try? fm.removeItem(at: url)
            return
        }
        try? fm.removeItem(at: rotatedURL(keep))
        for index in stride(from: keep - 1, through: 1, by: -1) where fm.fileExists(atPath: rotatedURL(index).path) {
            try? fm.moveItem(at: rotatedURL(index), to: rotatedURL(index + 1))
        }
        try? fm.moveItem(at: url, to: rotatedURL(1))
    }
}
