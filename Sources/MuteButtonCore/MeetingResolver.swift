import Foundation

public enum Resolution: Equatable, Sendable {
    case none
    case target(MeetingCandidate)
    case ambiguous([MeetingCandidate])
}

public enum MeetingResolver {
    /// 1 meeting → it. Several → the user's choice, then the single frontmost one. Otherwise ambiguous.
    public static func resolve(_ candidates: [MeetingCandidate], preferredID: String? = nil) -> Resolution {
        if candidates.isEmpty { return .none }
        if candidates.count == 1 { return .target(candidates[0]) }
        if let preferredID, let chosen = candidates.first(where: { $0.id == preferredID }) {
            return .target(chosen)
        }
        let front = candidates.filter(\.isFrontmost)
        if front.count == 1 { return .target(front[0]) }
        return .ambiguous(candidates)
    }
}
