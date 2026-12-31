import Foundation
import StalkerKit
import Synchronization
import Testing

struct LivePlaybackWatchdogTests {
    @Test func unrequestedLivePauseOnlyTriggersForActiveLiveWithoutUserPauseOrPiP() {
        #expect(
            LivePauseRecoveryPolicy.isUnrequestedLivePause(
                isLive: true, hasFirstFrame: true, isPauseRequested: false, isPiPActive: false, hasError: false
            ) == true
        )
        #expect(
            LivePauseRecoveryPolicy.isUnrequestedLivePause(
                isLive: false, hasFirstFrame: true, isPauseRequested: false, isPiPActive: false, hasError: false
            ) == false
        )
        #expect(
            LivePauseRecoveryPolicy.isUnrequestedLivePause(
                isLive: true, hasFirstFrame: false, isPauseRequested: false, isPiPActive: false, hasError: false
            ) == false
        )
        #expect(
            LivePauseRecoveryPolicy.isUnrequestedLivePause(
                isLive: true, hasFirstFrame: true, isPauseRequested: true, isPiPActive: false, hasError: false
            ) == false
        )
        #expect(
            LivePauseRecoveryPolicy.isUnrequestedLivePause(
                isLive: true, hasFirstFrame: true, isPauseRequested: false, isPiPActive: true, hasError: false
            ) == false
        )
        #expect(
            LivePauseRecoveryPolicy.isUnrequestedLivePause(
                isLive: true, hasFirstFrame: true, isPauseRequested: false, isPiPActive: false, hasError: true
            ) == false
        )
    }

    @Test func liveSourceRecoveryBudgetBackoffWindowAndReset() {
        let t0 = Date(timeIntervalSince1970: 1_760_000_000)
        var budget = LiveSourceRecoveryBudget()

        #expect(budget.admit(at: t0) == 1.0)
        #expect(budget.admit(at: t0.addingTimeInterval(5)) == 2.0)
        #expect(budget.admit(at: t0.addingTimeInterval(10)) == 4.0)
        #expect(budget.admit(at: t0.addingTimeInterval(15)) == nil)

        // Past the 60s window since the last attempt, the budget starts afresh.
        #expect(budget.admit(at: t0.addingTimeInterval(76)) == 1.0)
        #expect(budget.attempts == 1)

        budget.reset()
        #expect(budget.attempts == 0)
        #expect(budget.admit(at: t0.addingTimeInterval(77)) == 1.0)
    }

    @Test func liveSourceRecoveryEvaluatorDetectsRecoveredFrozenRefillingAndPaused() {
        #expect(
            LiveSourceRecoveryEvaluator.evaluate(
                isPlaying: true, isRefilling: false, isPauseRequested: false,
                hasLiveWindow: false, positionAtRetry: 10, positionNow: 12.1
            ) == .recovered
        )
        #expect(
            LiveSourceRecoveryEvaluator.evaluate(
                isPlaying: true, isRefilling: false, isPauseRequested: false,
                hasLiveWindow: false, positionAtRetry: 10, positionNow: 10.5
            ) == .frozen
        )
        // Rewind inside a live DVR window counts as forward/valid movement.
        #expect(
            LiveSourceRecoveryEvaluator.evaluate(
                isPlaying: true, isRefilling: false, isPauseRequested: false,
                hasLiveWindow: true, positionAtRetry: 50, positionNow: 45
            ) == .recovered
        )
        #expect(
            LiveSourceRecoveryEvaluator.evaluate(
                isPlaying: false, isRefilling: true, isPauseRequested: false,
                hasLiveWindow: false, positionAtRetry: 10, positionNow: 10
            ) == .refilling
        )
        #expect(
            LiveSourceRecoveryEvaluator.evaluate(
                isPlaying: false, isRefilling: false, isPauseRequested: true,
                hasLiveWindow: false, positionAtRetry: 10, positionNow: 10
            ) == .pausedByViewer
        )
    }

    @Test func startupWatchdogTimesOutWhenStalledAndRollsWhenProgressAdvances() async {
        // Stalled case: times out quickly with checkpoint 0.
        let timedOut = Mutex<Int64?>(nil)
        let stalledTask = StartupWatchdogPolicy.start(
            timeout: 0.08,
            pollIntervalSeconds: 0.02,
            progress: { 0 },
            hasStarted: { false },
            onTimeout: { cp in timedOut.withLock { $0 = cp } }
        )
        await stalledTask.value
        #expect(timedOut.withLock { $0 } == 0)

        // Progressing case: advances past initial timeout while checkpoints rise, then starts cleanly.
        let step = Mutex<Int64>(0)
        let started = Mutex(false)
        let rolledTimedOut = Mutex(false)
        let rollingTask = StartupWatchdogPolicy.start(
            timeout: 0.12,
            pollIntervalSeconds: 0.02,
            progress: { step.withLock { $0 } },
            hasStarted: { started.withLock { $0 } },
            onTimeout: { _ in rolledTimedOut.withLock { $0 = true } }
        )
        for next in 1...4 {
            try? await Task.sleep(for: .seconds(0.05))
            step.withLock { $0 = Int64(next) }
        }
        started.withLock { $0 = true }
        await rollingTask.value
        #expect(rolledTimedOut.withLock { $0 } == false)
    }
}
