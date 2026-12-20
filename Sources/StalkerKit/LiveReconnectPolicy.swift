import Foundation

public enum LiveReconnectDecision: Equatable, Sendable {
    case reconnect(attempt: Int, delaySeconds: TimeInterval)
    case exhausted
}

/// Provider-agnostic classification, error messaging, and token-detection rules
/// for mid-stream live IPTV drops (Stalker, Xtream Codes, M3U, direct HLS/MPEG-TS).
public enum LiveReconnectPolicy {
    private static let nonRecoverableKinds: Set<String> = [
        "sourceCertificateRejected",
        "encryptedWithoutKey",
        "decryptionFailed",
        "dolbyVisionRequiresHardware",
        "storageExhausted",
        "hlsFormatUnsupported",
        "audioBridgeProducedNoOutput",
        "sourceFabricatesRanges",
        "demuxedAudioLiveUnsupported",
    ]

    private static let alwaysRecoverableLiveKinds: Set<String> = [
        "liveSourceUnavailable",
        "hlsIngestFailed",
        "sourceRefused",
        "sourceRateLimited",
        "liveReloadNeverReady",
        "reloadFailed",
    ]

    private static let transientLiveErrorSubstrings: [String] = [
        "read failed",
        "operation not permitted",
        "input/output error",
        "timed out",
        "connection",
        "broken pipe",
        "reset by peer",
        "end of file",
        "network",
        "empty stream link",
        "could not be found",
        "offline",
        "lost",
        "http 502",
        "http 503",
        "http 504",
        "502",
        "503",
        "504",
        "bad gateway",
        "temporarily unavailable",
        "stream ended",
        "eof",
        "403",
        "401",
        "410",
    ]

    private static let preFirstFrameTransientSubstrings: [String] = [
        "timed out",
        "connection",
        "network",
        "empty stream link",
        "502",
        "503",
        "504",
    ]

    private static let ephemeralTokenParamNames: Set<String> = [
        "play_token",
        "token",
        "auth",
        "sig",
        "signature",
        "session",
        "sessionid",
        "hash",
        "key",
        "expires",
        "exp",
    ]

    /// Returns `true` when a live stream error should trigger an automatic same-channel
    /// fresh-link reconnect instead of immediately surfacing a blocking playback error modal.
    public static func isRecoverableLiveError(
        errorKindRawValue: String?,
        ffmpegErrorCode: Int?,
        message: String,
        isLive: Bool,
        hasPlayedFirstFrame: Bool
    ) -> Bool {
        guard isLive else { return false }
        if let kind = errorKindRawValue, nonRecoverableKinds.contains(kind) {
            return false
        }
        if let kind = errorKindRawValue, alwaysRecoverableLiveKinds.contains(kind) {
            return true
        }
        if let code = ffmpegErrorCode, code == -1 || code == -5 {
            return true
        }
        let lowered = message.lowercased()
        if hasPlayedFirstFrame {
            if transientLiveErrorSubstrings.contains(where: { lowered.contains($0) }) {
                return true
            }
        } else if preFirstFrameTransientSubstrings.contains(where: { lowered.contains($0) }) {
            return true
        }
        return false
    }

    /// Maps cryptic FFmpeg / POSIX abort codes (such as `-1` / `"Operation not permitted (-1)"`)
    /// into clear, truthful user-facing copy when a live stream still fails after retries.
    public static func friendlyErrorMessage(
        errorKindRawValue: String?,
        ffmpegErrorCode: Int?,
        rawMessage: String,
        isLive: Bool,
        exhaustedRetries: Bool
    ) -> String {
        let trimmed = rawMessage.trimmingCharacters(in: .whitespacesAndNewlines)
        guard isLive else {
            if trimmed.localizedCaseInsensitiveContains("HTTP 404") {
                return "This title or episode is currently unavailable on the provider’s server (HTTP 404). Try Retry or another episode."
            }
            if errorKindRawValue == "sourceRateLimited" || trimmed.localizedCaseInsensitiveContains("HTTP 429") {
                return "Provider server is busy or rate-limiting requests. Wait a moment and press Retry."
            }
            return trimmed.isEmpty ? "Playback failed. Press Retry." : trimmed
        }
        if errorKindRawValue == "sourceRateLimited" {
            return "Stream server is rate-limiting connections. Wait a moment and press Retry."
        }
        if errorKindRawValue == "sourceRefused" {
            return "Stream link expired or was refused by the provider. Press Retry to request a fresh link."
        }
        if exhaustedRetries {
            return "Live stream disconnected and could not reconnect automatically. Press Retry to reconnect."
        }
        if ffmpegErrorCode == -1
            || errorKindRawValue == "liveSourceUnavailable"
            || errorKindRawValue == "hlsIngestFailed"
            || trimmed.localizedCaseInsensitiveContains("Operation not permitted") {
            return "Live stream connection was interrupted (stream token expired or upstream dropped). Press Retry to reconnect."
        }
        return trimmed.isEmpty ? "Live stream disconnected. Press Retry to reconnect." : trimmed
    }

    /// Returns `true` when `url` carries a query parameter commonly used for single-use or
    /// short-lived stream tokens (Stalker `play_token`, CDN `token`/`sig`/`expires`, etc.).
    public static func hasEphemeralTokenQuery(_ url: URL) -> Bool {
        guard let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems else {
            return false
        }
        return items.contains { item in
            ephemeralTokenParamNames.contains(item.name.lowercased())
                && !(item.value ?? "").isEmpty
        }
    }
}

/// Tracks bounded consecutive live reconnect attempts with exponential backoff, debounce spacing,
/// and automatic budget reset after sustained healthy playback.
public struct LiveReconnectTracker: Equatable, Sendable {
    public let maxConsecutiveAttempts: Int
    public let healthyResetInterval: TimeInterval
    public let minSpacingSeconds: TimeInterval

    public private(set) var consecutiveAttempts: Int = 0
    public private(set) var lastAttemptAt: Date?
    public private(set) var healthySince: Date?

    private static let normalBackoffSeconds: [TimeInterval] = [0.8, 2.5, 5.0, 8.0, 12.0]
    private static let rateLimitedBackoffSeconds: [TimeInterval] = [3.0, 6.0, 10.0, 15.0, 20.0]

    public init(
        maxConsecutiveAttempts: Int = 5,
        healthyResetInterval: TimeInterval = 45.0,
        minSpacingSeconds: TimeInterval = 1.5
    ) {
        self.maxConsecutiveAttempts = max(1, maxConsecutiveAttempts)
        self.healthyResetInterval = max(1, healthyResetInterval)
        self.minSpacingSeconds = max(0, minSpacingSeconds)
    }

    public mutating func markHealthyPlaybackStarted(at now: Date = Date()) {
        if healthySince == nil {
            healthySince = now
        }
    }

    @discardableResult
    public mutating func resetIfSustainedHealthy(at now: Date = Date()) -> Bool {
        guard let since = healthySince, now.timeIntervalSince(since) >= healthyResetInterval else {
            return false
        }
        consecutiveAttempts = 0
        return true
    }

    public mutating func nextDecision(
        now: Date = Date(),
        isRateLimited: Bool = false
    ) -> LiveReconnectDecision {
        if let since = healthySince, now.timeIntervalSince(since) >= healthyResetInterval {
            consecutiveAttempts = 0
        }
        guard consecutiveAttempts < maxConsecutiveAttempts else {
            return .exhausted
        }
        healthySince = nil
        consecutiveAttempts += 1

        let table = isRateLimited ? Self.rateLimitedBackoffSeconds : Self.normalBackoffSeconds
        let baseDelay = table[min(consecutiveAttempts - 1, table.count - 1)]
        var delay = baseDelay
        if let prev = lastAttemptAt {
            let elapsed = now.timeIntervalSince(prev)
            if elapsed < minSpacingSeconds {
                delay = max(baseDelay, minSpacingSeconds - elapsed)
            }
        }
        lastAttemptAt = now
        return .reconnect(attempt: consecutiveAttempts, delaySeconds: delay)
    }

    public mutating func reset() {
        consecutiveAttempts = 0
        lastAttemptAt = nil
        healthySince = nil
    }
}
