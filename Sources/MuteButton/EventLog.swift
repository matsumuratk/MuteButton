import CryptoKit
import Foundation
import MuteButtonCore

/// Operational log. Records only tool, anonymised target, time, confirmed state and failure code.
final class EventLog {
    static let shared = EventLog()
    static let directory = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/MuteButton")

    private let queue = DispatchQueue(label: "MuteButton.EventLog")
    private let file = LogFile(url: EventLog.directory.appendingPathComponent("events.log"))
    private let formatter = ISO8601DateFormatter()

    private init() {
        try? FileManager.default.createDirectory(at: Self.directory, withIntermediateDirectories: true)
    }

    static func anonymise(_ id: String) -> String {
        SHA256.hash(data: Data(id.utf8)).prefix(4).map { String(format: "%02x", $0) }.joined()
    }

    func write(_ message: String) {
        let line = "\(formatter.string(from: Date())) \(message)\n"
        queue.async { [file] in file.append(line) }
    }
}
