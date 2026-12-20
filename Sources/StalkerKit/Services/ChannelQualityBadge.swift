import Foundation

/// A channel quality badge that never overstates the picture.
///
/// Providers routinely name 1080p feeds "4K" (e.g. "STAR SPORTS 1 4K" decoding at 1920x1080).
/// Measured dimensions (from a probe or the live decoder) always win over the name; a label
/// that only comes from the name is marked unverified so the UI can render it neutrally.
public struct ChannelQualityBadge: Sendable, Equatable {
    /// Text to render, e.g. "4K", "1080p", "720p", "SD", "HD".
    public let label: String
    /// `true` when `label` comes from real decoded/probed dimensions.
    public let isVerified: Bool
    /// The provider's name claim when it is HIGHER than what was measured (e.g. "4K" for a 1080p feed).
    public let overstatedClaim: String?

    public init(label: String, isVerified: Bool, overstatedClaim: String? = nil) {
        self.label = label
        self.isVerified = isVerified
        self.overstatedClaim = overstatedClaim
    }

    /// Tooltip text explaining where the badge came from.
    public var helpText: String {
        if let claim = overstatedClaim {
            return "Provider labels this \(claim), measured \(label)"
        }
        return isVerified ? "Measured \(label)" : "\(label) per channel name, not measured yet"
    }

    public var isUHD: Bool { label == "4K" }

    /// Label for a measured frame height.
    public static func measuredLabel(forHeight height: Int) -> String? {
        guard height > 0 else { return nil }
        if height >= 2000 { return "4K" }
        if height >= 1000 { return "1080p" }
        if height >= 700 { return "720p" }
        return "SD"
    }

    static func tier(forHeight height: Int) -> ChannelQualityTier {
        if height >= 2000 { return .uhd4K }
        if height >= 1000 { return .fhd1080 }
        if height >= 700 { return .hd720 }
        return .sd
    }

    /// Resolves the badge for `channel`.
    /// - Parameters:
    ///   - liveDecodedHeight: frame height from the active decoder (most authoritative).
    ///   - health: probe record (use a freshened copy).
    ///   - minimumClaimTier: name-only claims below this tier are suppressed (e.g. hide "SD").
    public static func resolve(
        channel: StalkerChannel,
        health: ChannelHealthRecord?,
        liveDecodedHeight: Int? = nil,
        minimumClaimTier: ChannelQualityTier = .hd720
    ) -> ChannelQualityBadge? {
        let claimTier = ChannelFamilyGrouper.detectTier(for: channel, health: nil)
        let measuredHeight = (liveDecodedHeight ?? 0) > 0 ? liveDecodedHeight : health?.height

        if let h = measuredHeight, let label = measuredLabel(forHeight: h) {
            let measuredTier = tier(forHeight: h)
            let overstated = claimTier > measuredTier && claimTier >= .hd720 ? claimTier.shortLabel : nil
            return ChannelQualityBadge(label: label, isVerified: true, overstatedClaim: overstated)
        }

        guard claimTier >= minimumClaimTier else { return nil }
        return ChannelQualityBadge(label: claimTier.shortLabel, isVerified: false)
    }
}
