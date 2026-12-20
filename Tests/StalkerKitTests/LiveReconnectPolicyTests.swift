import Foundation
import StalkerKit
import Testing

@Suite("LiveReconnectPolicy & Tracker")
struct LiveReconnectPolicyTests {
    @Test
    func classifiesDemuxerMinusOneAndLiveErrorsUniversally() {
        // Exact error from screenshot: Demuxer; read failed (Operation not permitted (-1))
        #expect(
            LiveReconnectPolicy.isRecoverableLiveError(
                errorKindRawValue: "liveSourceUnavailable",
                ffmpegErrorCode: -1,
                message: "Playback error: Demuxer; read failed (Operation not permitted (-1))",
                isLive: true,
                hasPlayedFirstFrame: true
            ) == true
        )
        #expect(
            LiveReconnectPolicy.isRecoverableLiveError(
                errorKindRawValue: "hlsIngestFailed",
                ffmpegErrorCode: nil,
                message: "HLS ingest stalled",
                isLive: true,
                hasPlayedFirstFrame: false
            ) == true
        )
        #expect(
            LiveReconnectPolicy.isRecoverableLiveError(
                errorKindRawValue: "sourceRefused",
                ffmpegErrorCode: nil,
                message: "HTTP 403 Forbidden",
                isLive: true,
                hasPlayedFirstFrame: true
            ) == true
        )
        #expect(
            LiveReconnectPolicy.isRecoverableLiveError(
                errorKindRawValue: "sourceRateLimited",
                ffmpegErrorCode: nil,
                message: "HTTP 429 Too Many Requests",
                isLive: true,
                hasPlayedFirstFrame: true
            ) == true
        )
        // Generic softwarePipelineFailed with -1 or EIO (-5) on live stream
        #expect(
            LiveReconnectPolicy.isRecoverableLiveError(
                errorKindRawValue: "softwarePipelineFailed",
                ffmpegErrorCode: -1,
                message: "Demuxer: read failed (Operation not permitted (-1))",
                isLive: true,
                hasPlayedFirstFrame: true
            ) == true
        )
        #expect(
            LiveReconnectPolicy.isRecoverableLiveError(
                errorKindRawValue: "softwarePipelineFailed",
                ffmpegErrorCode: -5,
                message: "Input/output error",
                isLive: true,
                hasPlayedFirstFrame: false
            ) == true
        )
        // Transient create_link empty link or pre-first-frame 502/connection/stream-ended recovery
        #expect(
            LiveReconnectPolicy.isRecoverableLiveError(
                errorKindRawValue: nil,
                ffmpegErrorCode: nil,
                message: "Portal returned an empty stream link.",
                isLive: true,
                hasPlayedFirstFrame: false
            ) == true
        )
        #expect(
            LiveReconnectPolicy.isRecoverableLiveError(
                errorKindRawValue: nil,
                ffmpegErrorCode: nil,
                message: "Stream ended unexpectedly",
                isLive: true,
                hasPlayedFirstFrame: true
            ) == true
        )
        #expect(
            LiveReconnectPolicy.isRecoverableLiveError(
                errorKindRawValue: nil,
                ffmpegErrorCode: nil,
                message: "HTTP 502 Bad Gateway",
                isLive: true,
                hasPlayedFirstFrame: false
            ) == true
        )

        // Never auto-reconnect VOD/non-live items through live reconnect policy
        #expect(
            LiveReconnectPolicy.isRecoverableLiveError(
                errorKindRawValue: "liveSourceUnavailable",
                ffmpegErrorCode: -1,
                message: "Demuxer; read failed (Operation not permitted (-1))",
                isLive: false,
                hasPlayedFirstFrame: true
            ) == false
        )

        // Never burn retries on hard non-recoverable failures
        for nonRecoverable in [
            "sourceCertificateRejected",
            "encryptedWithoutKey",
            "decryptionFailed",
            "dolbyVisionRequiresHardware",
            "storageExhausted",
            "hlsFormatUnsupported",
            "audioBridgeProducedNoOutput",
        ] {
            #expect(
                LiveReconnectPolicy.isRecoverableLiveError(
                    errorKindRawValue: nonRecoverable,
                    ffmpegErrorCode: -1,
                    message: "read failed",
                    isLive: true,
                    hasPlayedFirstFrame: true
                ) == false
            )
        }
    }

    @Test
    func trackerBackoffExhaustionAndHealthyPlaybackReset() {
        let t0 = Date(timeIntervalSince1970: 1_760_000_000)
        var tracker = LiveReconnectTracker(
            maxConsecutiveAttempts: 5,
            healthyResetInterval: 45.0,
            minSpacingSeconds: 1.5
        )

        // Attempt 1..5 with normal backoff (~28s span) and debounce spacing
        #expect(tracker.nextDecision(now: t0) == .reconnect(attempt: 1, delaySeconds: 0.8))
        // Back-to-back within 0.2s enforces min spacing, normal backoff 2.5 wins
        #expect(tracker.nextDecision(now: t0.addingTimeInterval(0.2)) == .reconnect(attempt: 2, delaySeconds: 2.5))
        #expect(tracker.nextDecision(now: t0.addingTimeInterval(5.0)) == .reconnect(attempt: 3, delaySeconds: 5.0))
        #expect(tracker.nextDecision(now: t0.addingTimeInterval(12.0)) == .reconnect(attempt: 4, delaySeconds: 8.0))
        #expect(tracker.nextDecision(now: t0.addingTimeInterval(22.0)) == .reconnect(attempt: 5, delaySeconds: 12.0))
        #expect(tracker.nextDecision(now: t0.addingTimeInterval(36.0)) == .exhausted)

        // Healthy playback resets budget after 45s so multi-hour viewing survives periodic token rotations
        let healthyStart = t0.addingTimeInterval(40.0)
        tracker.markHealthyPlaybackStarted(at: healthyStart)
        #expect(tracker.resetIfSustainedHealthy(at: healthyStart.addingTimeInterval(44.0)) == false)
        #expect(tracker.consecutiveAttempts == 5)
        #expect(tracker.resetIfSustainedHealthy(at: healthyStart.addingTimeInterval(45.0)) == true)
        #expect(tracker.consecutiveAttempts == 0)

        // Next periodic token rotation starts fresh at attempt 1
        #expect(tracker.nextDecision(now: healthyStart.addingTimeInterval(600.0)) == .reconnect(attempt: 1, delaySeconds: 0.8))

        // Rate-limited uses longer backoff
        tracker.reset()
        #expect(tracker.nextDecision(now: t0, isRateLimited: true) == .reconnect(attempt: 1, delaySeconds: 3.0))
        #expect(tracker.nextDecision(now: t0.addingTimeInterval(4.0), isRateLimited: true) == .reconnect(attempt: 2, delaySeconds: 6.0))
        #expect(tracker.nextDecision(now: t0.addingTimeInterval(12.0), isRateLimited: true) == .reconnect(attempt: 3, delaySeconds: 10.0))
        #expect(tracker.nextDecision(now: t0.addingTimeInterval(25.0), isRateLimited: true) == .reconnect(attempt: 4, delaySeconds: 15.0))
        #expect(tracker.nextDecision(now: t0.addingTimeInterval(42.0), isRateLimited: true) == .reconnect(attempt: 5, delaySeconds: 20.0))
    }

    @Test
    func friendlyErrorMessagesHideCrypticOperationNotPermitted() {
        let interrupted = LiveReconnectPolicy.friendlyErrorMessage(
            errorKindRawValue: "liveSourceUnavailable",
            ffmpegErrorCode: -1,
            rawMessage: "Playback error: Demuxer; read failed (Operation not permitted (-1))",
            isLive: true,
            exhaustedRetries: false
        )
        #expect(!interrupted.contains("Operation not permitted"))
        #expect(interrupted.contains("Live stream"))

        let exhausted = LiveReconnectPolicy.friendlyErrorMessage(
            errorKindRawValue: "liveSourceUnavailable",
            ffmpegErrorCode: -1,
            rawMessage: "Playback error: Demuxer; read failed (Operation not permitted (-1))",
            isLive: true,
            exhaustedRetries: true
        )
        #expect(exhausted.contains("could not reconnect automatically"))

        let rateLimited = LiveReconnectPolicy.friendlyErrorMessage(
            errorKindRawValue: "sourceRateLimited",
            ffmpegErrorCode: nil,
            rawMessage: "429",
            isLive: true,
            exhaustedRetries: true
        )
        #expect(rateLimited.contains("rate-limiting"))

        let refused = LiveReconnectPolicy.friendlyErrorMessage(
            errorKindRawValue: "sourceRefused",
            ffmpegErrorCode: nil,
            rawMessage: "403",
            isLive: true,
            exhaustedRetries: true
        )
        #expect(refused.contains("expired or was refused"))

        // Non-live VOD errors preserve original diagnostic text, while HTTP 404 gets clear guidance
        let vod = LiveReconnectPolicy.friendlyErrorMessage(
            errorKindRawValue: "vodSourceFailed",
            ffmpegErrorCode: -5,
            rawMessage: "Original VOD failure",
            isLive: false,
            exhaustedRetries: false
        )
        #expect(vod == "Original VOD failure")

        let vod404 = LiveReconnectPolicy.friendlyErrorMessage(
            errorKindRawValue: "sourceRefused",
            ffmpegErrorCode: nil,
            rawMessage: "Failed to load: Origin answered HTTP 404 for the source",
            isLive: false,
            exhaustedRetries: false
        )
        #expect(vod404.contains("HTTP 404"))
        #expect(vod404.contains("another episode"))
    }

    @Test
    func detectsEphemeralStreamTokenQueryParameters() {
        #expect(LiveReconnectPolicy.hasEphemeralTokenQuery(URL(string: "http://edge.example/live/123.m3u8?play_token=abc123")!) == true)
        #expect(LiveReconnectPolicy.hasEphemeralTokenQuery(URL(string: "https://cdn.example/stream.ts?token=xyz&expires=1760000")!) == true)
        #expect(LiveReconnectPolicy.hasEphemeralTokenQuery(URL(string: "http://edge.example/live/user/pass/4455.ts")!) == false)
        #expect(LiveReconnectPolicy.hasEphemeralTokenQuery(URL(string: "http://edge.example/live/ch1/index.m3u8?play_token=")!) == false)
    }

    @Test
    func formatsFloatingPointAndZeroRatingsCleanly() {
        #expect(StalkerVODItem.formatRating("8.300000000000001") == "8.3")
        #expect(StalkerVODItem.formatRating("7.00") == "7")
        #expect(StalkerVODItem.formatRating("6,54") == "6.5")
        #expect(StalkerVODItem.formatRating("0") == nil)
        #expect(StalkerVODItem.formatRating("0.0") == nil)
        #expect(StalkerVODItem.formatRating("N/A") == nil)

        let movie = StalkerVODItem(id: "m1", name: "Mouse", ratingIMDB: "8.300000000000001")
        #expect(movie.effectiveRating == "8.3")
    }
}
