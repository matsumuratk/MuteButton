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
    private let readTimeout: TimeInterval
    private let sleep: @Sendable (TimeInterval) async -> Void
    private let now: @Sendable () -> TimeInterval
    private var busy = false
    private var preferredID: String?

    public init(
        adapters: [any MeetingAdapter],
        pollInterval: TimeInterval = 0.15,
        confirmTimeout: TimeInterval = 3,
        readTimeout: TimeInterval = 2,
        sleep: @escaping @Sendable (TimeInterval) async -> Void = { try? await Task.sleep(nanoseconds: UInt64($0 * 1_000_000_000)) },
        now: @escaping @Sendable () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }
    ) {
        self.adapters = Dictionary(adapters.map { ($0.tool, $0) }, uniquingKeysWith: { first, _ in first })
        self.pollInterval = pollInterval
        self.confirmTimeout = confirmTimeout
        self.readTimeout = readTimeout
        self.sleep = sleep
        self.now = now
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
            let id = target.id
            guard let desired = try await withDeadline(readTimeout, { try await adapter.readMuteState(id) }).opposite else {
                return .failed(.stateUnknown, target)
            }
            // The target is fixed for this press; if someone already flipped it, confirm instead of flipping back.
            let latest = try await withDeadline(readTimeout) { try await adapter.readMuteState(id) }
            if latest == desired { return .confirmed(desired, target) }
            guard latest != .unknown else { return .failed(.stateUnknown, target) }

            try await withDeadline(readTimeout) { try await adapter.setMuted(id, desired == .muted) }

            // Only read while waiting; never resend the toggle. The deadline counts elapsed time, reads included.
            let deadline = now() + confirmTimeout
            while now() < deadline {
                await sleep(min(pollInterval, max(0, deadline - now())))
                let remaining = deadline - now()
                guard remaining > 0 else { break }
                if try await withDeadline(remaining, { try await adapter.readMuteState(id) }) == desired {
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

private final class Once: @unchecked Sendable {
    private let lock = NSLock()
    private var done = false
    func claim() -> Bool {
        lock.withLock {
            defer { done = true }
            return !done
        }
    }
}

/// Runs `operation` but stops waiting after `seconds`. The operation itself is not cancelled,
/// so adapters must not perform side effects late (Meet checks an expiry before clicking).
func withDeadline<T: Sendable>(_ seconds: TimeInterval, _ operation: @escaping @Sendable () async throws -> T) async throws -> T {
    let once = Once()
    return try await withCheckedThrowingContinuation { continuation in
        Task {
            do {
                let value = try await operation()
                if once.claim() { continuation.resume(returning: value) }
            } catch {
                if once.claim() { continuation.resume(throwing: error) }
            }
        }
        Task {
            try? await Task.sleep(nanoseconds: UInt64(max(0, seconds) * 1_000_000_000))
            if once.claim() { continuation.resume(throwing: AdapterError.timeout) }
        }
    }
}
