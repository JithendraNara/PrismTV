import Foundation

/// Pure formatting helpers for the live DVR timeshift scrubber so labels stay calm
/// (whole minutes once past 60s) and avoid flickering between "LIVE" and "-1s".
public enum LiveTimeshiftFormatting {
    public static let liveEdgeToleranceSeconds: Double = 3.0

    public static func isAtLiveEdge(behindLiveSeconds: Double) -> Bool {
        guard behindLiveSeconds.isFinite else { return true }
        return behindLiveSeconds < liveEdgeToleranceSeconds
    }

    /// Returns a display string like `"4 min behind live"` (or compact `"-4m"`),
    /// or `nil` when playback is within the live-edge tolerance window.
    public static func behindLiveLabel(seconds: Double, compact: Bool = false) -> String? {
        guard !isAtLiveEdge(behindLiveSeconds: seconds) else { return nil }
        let whole = max(0, Int(seconds.rounded()))
        if whole >= 3600 {
            let hours = whole / 3600
            let mins = (whole % 3600) / 60
            if compact {
                return mins > 0 ? "-\(hours)h \(mins)m" : "-\(hours)h"
            }
            return mins > 0 ? "\(hours)h \(mins)m behind live" : "\(hours)h behind live"
        }
        if whole >= 60 {
            let mins = whole / 60
            return compact ? "-\(mins)m" : "\(mins) min behind live"
        }
        return compact ? "-\(whole)s" : "\(whole) sec behind live"
    }
}

/// Exponential moving average smoother for 1 Hz live bitrate chips so numbers drift
/// gently instead of jumping wildly between HLS segment downloads.
public struct BitrateSmoother: Equatable, Sendable {
    public static let defaultAlpha: Double = 0.35

    public let alpha: Double
    public private(set) var currentBps: Double?

    public init(alpha: Double = BitrateSmoother.defaultAlpha) {
        self.alpha = min(max(alpha, 0.05), 1.0)
    }

    @discardableResult
    public mutating func update(_ rawBps: Double?) -> Double? {
        guard let rawBps, rawBps.isFinite, rawBps > 0 else {
            currentBps = nil
            return nil
        }
        if let prev = currentBps {
            currentBps = prev + alpha * (rawBps - prev)
        } else {
            currentBps = rawBps
        }
        return currentBps
    }

    public mutating func reset() {
        currentBps = nil
    }

    public static func format(_ bps: Double?) -> String? {
        guard let bps, bps.isFinite, bps > 0 else { return nil }
        if bps >= 1_000_000 {
            return String(format: "%.1f Mbps", bps / 1_000_000.0)
        }
        return String(format: "%.0f kbps", max(1, (bps / 1_000.0).rounded()))
    }
}
