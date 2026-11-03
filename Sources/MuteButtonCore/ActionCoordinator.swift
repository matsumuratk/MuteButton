import Foundation

public enum FailureReason: Equatable, Sendable {
    case noMeeting
    case ambiguous([MeetingCandidate])
    case stateUnknown
    case meetingLeft
    case timeout
    case permission
    case adapter(String)

    public var code: String {
        switch self {
        case .noMeeting: return "no-meeting"
        case .ambiguous: return "ambiguous"
        case .stateUnknown: return "state-unknown"
        case .meetingLeft: return "meeting-left"
        case .timeout: return "timeout"
        case .permission: return "permission"
        case .adapter(let code): return code
        }
    }
}

public enum Outcome: Equatable, Sendable {
    case confirmed(MuteState, MeetingCandidate)
    case failed(FailureReason, MeetingCandidate?)
    case busy
}

/// Runs one press: resolve target → read → fix desired state → re-check → act once → read until confirmed.
public actor ActionCoordinator {
    private let adapters: [MeetingTool: any MeetingAdapter]
    private let pollInterval: TimeInterval
    private let confirmTimeout: TimeInterval
    private let sleep: @Sendable (TimeInterval) async -> Void
    private var busy = false
    private var preferredID: String?

    public init(
        adapters: [any MeetingAdapter],
        pollInterval: TimeInterval = 0.15,
        confirmTimeout: TimeInterval = 3,
        sleep: @escaping @Sendable (TimeInterval) async -> Void = { try? await Task.sleep(nanoseconds: UInt64($0 * 1_000_000_000)) }
    ) {
        self.adapters = Dictionary(adapters.map { ($0.tool, $0) }, uniquingKeysWith: { first, _ in first })
        self.pollInterval = pollInterval
        self.confirmTimeout = confirmTimeout
        self.sleep = sleep
    }

    public func setPreferred(_ id: String?) {
        preferredID = id
    }

    public func probeAll() async -> [MeetingCandidate] {
        await withTaskGroup(of: [MeetingCandidate].self) { group in
            for adapter in adapters.values {
                group.addTask { await adapter.probe() }
            }
            var all: [MeetingCandidate] = []
            for await found in group { all += found }
            return all.sorted { $0.id < $1.id }
        }
    }

    public func handlePress() async -> Outcome {
        // Presses during an operation are dropped, not queued.
        guard !busy else { return .busy }
        busy = true
        defer { busy = false }

        let target: MeetingCandidate
        switch MeetingResolver.resolve(await probeAll(), preferredID: preferredID) {
        case .none: return .failed(.noMeeting, nil)
        case .ambiguous(let candidates): return .failed(.ambiguous(candidates), nil)
        case .target(let candidate): target = candidate
        }
        guard let adapter = adapters[target.tool] else { return .failed(.noMeeting, nil) }

        do {
            guard let desired = try await adapter.readMuteState(target.id).opposite else {
                return .failed(.stateUnknown, target)
            }
            // The target is fixed for this press; if someone already flipped it, confirm instead of flipping back.
            let latest = try await adapter.readMuteState(target.id)
            if latest == desired { return .confirmed(desired, target) }
            guard latest != .unknown else { return .failed(.stateUnknown, target) }

            try await adapter.setMuted(target.id, desired == .muted)

            // Only read while waiting; never resend the toggle.
            let attempts = max(1, Int((confirmTimeout / pollInterval).rounded(.up)))
            for _ in 0..<attempts {
                await sleep(pollInterval)
                if try await adapter.readMuteState(target.id) == desired {
                    return .confirmed(desired, target)
                }
            }
            return .failed(.timeout, target)
        } catch let error as AdapterError {
            return .failed(Self.reason(for: error), target)
        } catch {
            return .failed(.adapter("unexpected"), target)
        }
    }

    private static func reason(for error: AdapterError) -> FailureReason {
        switch error {
        case .notInMeeting: return .meetingLeft
        case .permissionDenied: return .permission
        case .timeout: return .timeout
        default: return .adapter(error.code)
        }
    }
}
