import Foundation

/// Rules for what lands in Continue Watching / Recent Channels.
///
/// Modeled on Plex/Infuse behavior: an item only enters Continue Watching after real viewing
/// (about a minute), is treated as finished at 90%, and brief channel zaps never clutter history.
/// Live channels are capped separately so heavy zapping can never evict movie/episode resume points.
public enum WatchHistoryPolicy {
    /// Minimum continuous viewing before a live/radio channel counts as "recently watched".
    public static let minimumLiveWatchSeconds: Double = 30
    /// Minimum playback position before a movie/episode/catch-up gets a resume point.
    public static let minimumResumePositionSeconds: Double = 60
    /// Fraction at which on-demand content counts as finished (Plex default).
    public static let completedFraction: Double = 0.90
    public static let maxLiveEntries = 30
    public static let maxOnDemandEntries = 150

    /// `true` for plain live/radio channel entries (catch-up programs carry a duration).
    public static func isLiveChannelEntry(_ entry: WatchProgress) -> Bool {
        (entry.kind == .liveTV || entry.kind == .radio) && entry.durationSeconds <= 0
    }

    public static func shouldRecordLive(watchedSeconds: Double) -> Bool {
        watchedSeconds >= minimumLiveWatchSeconds
    }

    public static func shouldRecordOnDemand(position: Double, duration: Double, hasExistingEntry: Bool) -> Bool {
        guard duration > 10, position > 3 else { return false }
        if hasExistingEntry { return true }
        return position >= minimumResumePositionSeconds
    }

    /// Inserts/moves `entry` to the front and enforces the separate live and on-demand caps.
    public static func inserting(_ entry: WatchProgress, into history: [WatchProgress]) -> [WatchProgress] {
        var list = history.filter { $0.itemKey != entry.itemKey }
        list.insert(entry, at: 0)
        var liveCount = 0
        var onDemandCount = 0
        return list.filter { item in
            if isLiveChannelEntry(item) {
                liveCount += 1
                return liveCount <= maxLiveEntries
            }
            onDemandCount += 1
            return onDemandCount <= maxOnDemandEntries
        }
    }
}
