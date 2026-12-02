import Foundation

/// Result of `tools/update.sh --check`, comparing the installed commit with the tracked remote branch.
public struct UpdateCheck: Equatable, Sendable {
    public enum Status: String, Sendable {
        case upToDate = "up-to-date"
        /// The remote has commits on top of the installed one; a fast-forward update is possible.
        case available
        /// The installed build is newer than the remote (local commits not pushed yet).
        case ahead
        case diverged
    }

    public var status: Status
    public var remoteCommit: String
    public var count: Int
    /// The source checkout has uncommitted changes to tracked files, so an update would be refused.
    public var dirty: Bool

    public init(status: Status, remoteCommit: String, count: Int, dirty: Bool) {
        self.status = status
        self.remoteCommit = remoteCommit
        self.count = count
        self.dirty = dirty
    }

    /// Parses the script's `key=value` lines. Returns nil when the output is incomplete.
    public static func parse(_ output: String) -> UpdateCheck? {
        var values: [String: String] = [:]
        for line in output.split(whereSeparator: \.isNewline) {
            guard let eq = line.firstIndex(of: "=") else { continue }
            values[String(line[..<eq])] = String(line[line.index(after: eq)...])
        }
        guard let status = values["status"].flatMap(Status.init(rawValue:)),
              let remote = values["remote"], !remote.isEmpty else { return nil }
        return UpdateCheck(status: status, remoteCommit: remote, count: Int(values["count"] ?? "") ?? 0, dirty: values["dirty"] == "1")
    }

    /// Whether `apply` can run: there is something to take and the checkout has no local edits.
    public var canApply: Bool { status == .available && !dirty }
}
