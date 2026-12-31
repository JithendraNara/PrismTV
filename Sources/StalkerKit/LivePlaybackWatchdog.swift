import Foundation

/// Policy for detecting when a live stream paused itself (e.g., buffer ran dry)
/// rather than in response to an explicit viewer pause or Picture in Picture action.
public enum LivePauseRecoveryPolicy {
    public static let reassertIntervalSeconds: TimeInterval = 3.0
    public static let escalationWindowSeconds: TimeInterval = 20.0

    public static func isUnrequestedLivePause(
        isLive: Bool,
        hasFirstFrame: Bool,
        isPauseRequested: Bool,
        isPiPActive: Bool,
        hasError: Bool
    ) -> Bool {
        isLive && hasFirstFrame && !isPauseRequested && !isPiPActive && !hasError
    }
}

/// Outcome of inspecting an accepted in-place live source recovery attempt.
public enum LiveSourceRecoveryVerdict: Equatable, Sendable {
    case recovered
    case pausedByViewer
    case refilling
    case frozen
}

/// Bounds in-place `retryLiveSourceRecovery()` attempts for a single load.
/// Resets occurring inside `windowSeconds` of the previous retry consume the budget;
/// a stream that stays healthy past `windowSeconds` earns a fresh budget.
public struct LiveSourceRecoveryBudget: Equatable, Sendable {
    public static let maxAttempts = 3
    public static let windowSeconds: TimeInterval = 60.0

    public private(set) var attempts: Int = 0
    private var lastAttemptAt: Date?

    public init() {}

    /// Admits another in-place retry at `now`, returning the backoff delay (`1s`, `2s`, `4s`),
    /// or `nil` when the budget is spent and the caller should escalate to a full retune.
    public mutating func admit(at now: Date = Date()) -> TimeInterval? {
        if let last = lastAttemptAt, now.timeIntervalSince(last) > Self.windowSeconds {
            attempts = 0
        }
        guard attempts < Self.maxAttempts else { return nil }
        attempts += 1
        lastAttemptAt = now
        return TimeInterval(1 << max(0, attempts - 1))
    }

    public mutating func reset() {
        attempts = 0
        lastAttemptAt = nil
    }
}

/// Evaluates whether an in-place live source retry restored actual forward playback.
public enum LiveSourceRecoveryEvaluator {
    public static let checkWindowSeconds: TimeInterval = 20.0
    public static let refillGraceSeconds: TimeInterval = 10.0
    public static let minimumProgressSeconds: Double = 2.0

    public static func evaluate(
        isPlaying: Bool,
        isRefilling: Bool,
        isPauseRequested: Bool,
        hasLiveWindow: Bool,
        positionAtRetry: Double,
        positionNow: Double
    ) -> LiveSourceRecoveryVerdict {
        if isPauseRequested {
            return .pausedByViewer
        }
        let delta = positionNow - positionAtRetry
        let moved = hasLiveWindow ? abs(delta) : delta
        if isPlaying && moved >= minimumProgressSeconds {
            return .recovered
        }
        if isRefilling {
            return .refilling
        }
        return .frozen
    }
}

/// Rolling startup watchdog that grants extra time while startup checkpoints advance
/// (slow origin analysis) while still failing stalled loads promptly.
public enum StartupWatchdogPolicy {
    public static func timeoutSeconds(isLive: Bool, usesFastZap: Bool) -> TimeInterval {
        if isLive {
            return usesFastZap ? 15.0 : 35.0
        }
        return 40.0
    }

    public static func hardCapSeconds(for timeout: TimeInterval) -> TimeInterval {
        max(timeout * 3.0, 60.0)
    }

    public static func start(
        timeout: TimeInterval,
        pollIntervalSeconds: TimeInterval = 1.0,
        progress: @escaping @Sendable () async -> Int64,
        hasStarted: @escaping @Sendable () async -> Bool,
        onTimeout: @escaping @Sendable (Int64) async -> Void
    ) -> Task<Void, Never> {
        let clampedTimeout = max(0.05, timeout)
        let clampedPoll = max(0.01, pollIntervalSeconds)
        let hardCap = hardCapSeconds(for: clampedTimeout)
        return Task {
            let start = Date()
            let hardDeadline = start.addingTimeInterval(hardCap)
            var deadline = start.addingTimeInterval(clampedTimeout)
            var lastProgress: Int64 = 0

            while !Task.isCancelled {
                if await hasStarted() { return }
                try? await Task.sleep(for: .seconds(clampedPoll))
                if Task.isCancelled { return }
                if await hasStarted() { return }

                let current = await progress()
                let now = Date()
                if current > lastProgress {
                    lastProgress = current
                    deadline = min(hardDeadline, now.addingTimeInterval(clampedTimeout))
                }
                if now >= deadline || now >= hardDeadline {
                    if !(await hasStarted()) {
                        await onTimeout(lastProgress)
                    }
                    return
                }
            }
        }
    }
}
