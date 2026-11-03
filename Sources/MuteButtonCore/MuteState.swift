import Foundation

/// Microphone state read back from a meeting tool. `unknown` is never treated as `unmuted`.
public enum MuteState: String, Sendable, Equatable {
    case muted
    case unmuted
    case unknown

    public var opposite: MuteState? {
        switch self {
        case .muted: return .unmuted
        case .unmuted: return .muted
        case .unknown: return nil
        }
    }
}

public enum MeetingTool: String, Sendable, CaseIterable {
    case teams
    case zoom
    case meet

    public var displayName: String {
        switch self {
        case .teams: return "Teams"
        case .zoom: return "Zoom"
        case .meet: return "Google Meet"
        }
    }
}

/// A meeting confirmed to be in progress (joined), identified down to its window or browser tab.
public struct MeetingCandidate: Hashable, Sendable {
    public let id: String
    public let tool: MeetingTool
    public let title: String
    public let isFrontmost: Bool

    public init(id: String, tool: MeetingTool, title: String, isFrontmost: Bool) {
        self.id = id
        self.tool = tool
        self.title = title
        self.isFrontmost = isFrontmost
    }
}

public enum AdapterError: Error, Sendable, Equatable {
    case notInMeeting
    case controlNotFound
    case permissionDenied
    case disconnected
    case timeout
    case actionFailed(String)

    public var code: String {
        switch self {
        case .notInMeeting: return "not-in-meeting"
        case .controlNotFound: return "control-not-found"
        case .permissionDenied: return "permission-denied"
        case .disconnected: return "disconnected"
        case .timeout: return "adapter-timeout"
        case .actionFailed(let detail): return "action-failed:\(detail)"
        }
    }
}

public protocol MeetingAdapter: Sendable {
    var tool: MeetingTool { get }
    /// Meetings currently joined. Pre-join and ended screens must not be returned.
    func probe() async -> [MeetingCandidate]
    /// Reads the actual state. Throws `notInMeeting` when the target has left or closed.
    func readMuteState(_ id: String) async throws -> MuteState
    /// Performs at most one operation toward `muted`. Does not wait for the result.
    func setMuted(_ id: String, _ muted: Bool) async throws
}
