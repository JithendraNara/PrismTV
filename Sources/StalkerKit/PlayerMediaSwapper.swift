import Foundation

/// Serializes in-player stream changes (channel zap, recall, quality variant switch,
/// and next/previous episode) behind a short cooldown so rapid presses never stack
/// concurrent `create_link` requests or decoder teardowns on single-connection accounts.
public struct PlayerMediaSwapper: Equatable, Sendable {
    public static let defaultCooldown: TimeInterval = 0.30

    public let cooldown: TimeInterval
    public private(set) var lastSwapAt: Date?

    public init(cooldown: TimeInterval = PlayerMediaSwapper.defaultCooldown) {
        self.cooldown = max(0, cooldown)
    }

    /// Returns `true` and records `now` if enough time has elapsed since the last accepted swap.
    public mutating func accept(at now: Date = Date()) -> Bool {
        if let lastSwapAt, now.timeIntervalSince(lastSwapAt) + 1e-6 < cooldown {
            return false
        }
        lastSwapAt = now
        return true
    }

    public mutating func reset() {
        lastSwapAt = nil
    }
}
