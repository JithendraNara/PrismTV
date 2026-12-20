import Foundation

public enum ChannelQualityTier: Int, Codable, Sendable, Comparable {
    case standard = 0
    case sd = 1
    case hd720 = 2
    case fhd1080 = 3
    case uhd4K = 4

    public static func < (lhs: ChannelQualityTier, rhs: ChannelQualityTier) -> Bool {
        lhs.rawValue < rhs.rawValue
    }

    public var shortLabel: String {
        switch self {
        case .uhd4K: return "4K"
        case .fhd1080: return "1080p"
        case .hd720: return "HD"
        case .sd: return "SD"
        case .standard: return "Feed"
        }
    }
}

public struct ChannelVariant: Identifiable, Sendable, Equatable {
    public var id: String { channel.id }
    public let channel: StalkerChannel
    public let tier: ChannelQualityTier
    public let badgeLabel: String
    public let healthStatus: ChannelHealthStatus?
    /// `true` when `badgeLabel` comes from measured dimensions rather than the channel name.
    public let isMeasured: Bool

    public init(
        channel: StalkerChannel,
        tier: ChannelQualityTier,
        badgeLabel: String,
        healthStatus: ChannelHealthStatus?,
        isMeasured: Bool = false
    ) {
        self.channel = channel
        self.tier = tier
        self.badgeLabel = badgeLabel
        self.healthStatus = healthStatus
        self.isMeasured = isMeasured
    }
}

public struct ChannelFamilyGroup: Identifiable, Sendable, Equatable {
    public let id: String
    public let familyKey: String
    public let displayName: String
    public let primary: StalkerChannel
    public let variants: [ChannelVariant]

    public init(
        id: String,
        familyKey: String,
        displayName: String,
        primary: StalkerChannel,
        variants: [ChannelVariant]
    ) {
        self.id = id
        self.familyKey = familyKey
        self.displayName = displayName
        self.primary = primary
        self.variants = variants
    }
}

/// Groups duplicate SD/HD/FHD/4K/Backup feeds of the same broadcast network into clean quality-selectable families
/// and provides shared canonical name keys for fuzzy XMLTV EPG matching.
public enum ChannelFamilyGrouper {
    public struct CanonicalIdentity: Sendable, Equatable {
        public let familyKey: String
        public let baseKeyWithoutLanguage: String
        public let cleanDisplayName: String
    }

    private static let qualityAndNoiseTokens: Set<String> = [
        "4K", "UHD", "2160P", "2160",
        "FHD", "1080P", "1080I", "1080",
        "HD", "720P", "720",
        "SD", "576P", "480P",
        "HEVC", "H265", "H.265", "H264", "H.264", "AVC", "HDR", "HDR10",
        "RAW", "TRUE", "ORG", "ORIGINAL", "VIP", "BACKUP", "BKP", "BK",
        "50FPS", "60FPS", "30FPS", "25FPS", "HQ", "LQ", "FEED", "LOW",
    ]

    private static let regionPrefixTokens: Set<String> = [
        "IN", "IND", "INDIA", "UK", "GB", "US", "USA", "CA", "CAN", "AU", "AUS",
        "DE", "FR", "ES", "IT", "NL", "PT", "TR", "AR", "AE", "UAE", "PK", "BD",
        "VIP", "4K", "UHD", "FHD", "HD", "SD", "RAW", "HEVC", "SPORTS", "SPORT",
    ]

    private static let languageTokens: Set<String> = [
        "ENGLISH", "ENG",
        "HINDI", "HIN",
        "TAMIL", "TAM",
        "TELUGU", "TELEGU", "TEL",
        "KANNADA", "KANADA", "KAN",
        "MALAYALAM", "MAL",
        "BENGALI", "BEN",
        "MARATHI", "MAR",
        "PUNJABI", "PUN",
        "GUJARATI", "GUJ",
        "URDU",
        "SPANISH", "ESP",
        "FRENCH", "FRA",
        "GERMAN", "DEU",
        "ARABIC", "ARA",
        "ITALIAN", "ITA",
        "PORTUGUESE", "POR",
    ]

    /// Computes a stable language-preserving `familyKey`, a language-stripped `baseKeyWithoutLanguage`
    /// for XMLTV fallback matching, and a clean display title.
    public static func canonicalIdentity(for rawName: String) -> CanonicalIdentity {
        let strippedPrefix = stripLeadingCountryOrBouquetPrefix(rawName)
        let rawTokens = tokenize(strippedPrefix)

        var keptDisplayTokens: [String] = []
        var familyTokens: [String] = []
        var baseTokens: [String] = []

        for token in rawTokens {
            let up = token.uppercased()
            if qualityAndNoiseTokens.contains(up) {
                continue
            }
            // Normalize common provider misspellings so language variants stay in one family.
            let normalizedToken = (up == "KANADA") ? "KANNADA" : (up == "TELEGU" ? "TELUGU" : up)
            keptDisplayTokens.append(token)
            familyTokens.append(normalizedToken)
            if !languageTokens.contains(normalizedToken) {
                baseTokens.append(normalizedToken)
            }
        }

        let trimmedRaw = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
        if familyTokens.isEmpty {
            let fallbackKey = rawTokens.map { $0.uppercased() }.joined().lowercased()
            return CanonicalIdentity(
                familyKey: fallbackKey,
                baseKeyWithoutLanguage: fallbackKey,
                cleanDisplayName: trimmedRaw
            )
        }

        let familyKey = familyTokens.joined().lowercased()
        let baseKey = (baseTokens.isEmpty ? familyTokens : baseTokens).joined().lowercased()
        let display = keptDisplayTokens.joined(separator: " ")

        return CanonicalIdentity(
            familyKey: familyKey,
            baseKeyWithoutLanguage: baseKey,
            cleanDisplayName: display.isEmpty ? trimmedRaw : display
        )
    }

    public static func detectTier(for channel: StalkerChannel, health: ChannelHealthRecord?) -> ChannelQualityTier {
        if let h = health?.height, h > 0 {
            if h >= 2000 { return .uhd4K }
            if h >= 1000 { return .fhd1080 }
            if h >= 700 { return .hd720 }
            return .sd
        }

        let up = channel.name.uppercased()
        let tokens = Set(tokenize(up))
        if tokens.contains("4K") || tokens.contains("UHD") || tokens.contains("2160P") || up.contains("4K") {
            return .uhd4K
        }
        if tokens.contains("FHD") || tokens.contains("1080P") || tokens.contains("1080I") || up.contains("FHD") {
            return .fhd1080
        }
        if tokens.contains("HD") || tokens.contains("720P") || channel.detectedQualityBadge == "HD" {
            return .hd720
        }
        if tokens.contains("SD") || tokens.contains("576P") || tokens.contains("480P") || channel.detectedQualityBadge == "SD" {
            return .sd
        }
        return .standard
    }

    public static func group(
        _ channels: [StalkerChannel],
        healthMap: [String: ChannelHealthRecord] = [:],
        customNames: [String: String] = [:]
    ) -> [ChannelFamilyGroup] {
        guard !channels.isEmpty else { return [] }

        var orderedKeys: [String] = []
        var buckets: [String: [StalkerChannel]] = [:]
        var displayByKey: [String: String] = [:]

        for ch in channels {
            let effectiveName = customNames[ch.id]?.nilIfBlank ?? ch.name
            let identity = canonicalIdentity(for: effectiveName)
            let key = identity.familyKey.isEmpty ? "id:\(ch.id)" : identity.familyKey
            if buckets[key] == nil {
                orderedKeys.append(key)
                displayByKey[key] = identity.cleanDisplayName
            }
            buckets[key, default: []].append(ch)
        }

        var result: [ChannelFamilyGroup] = []
        result.reserveCapacity(orderedKeys.count)

        for key in orderedKeys {
            guard let members = buckets[key], !members.isEmpty else { continue }
            let sortedMembers = members.sorted { lhs, rhs in
                let lh = healthMap[lhs.id]
                let rh = healthMap[rhs.id]
                let lOffline = lh?.status == .offline
                let rOffline = rh?.status == .offline
                if lOffline != rOffline { return !lOffline }

                let lHealthy = lh?.status == .healthy
                let rHealthy = rh?.status == .healthy
                if lHealthy != rHealthy { return lHealthy }

                let lt = detectTier(for: lhs, health: lh)
                let rt = detectTier(for: rhs, health: rh)
                if lt != rt { return lt > rt }

                let lRank = lh?.qualityRank ?? 0
                let rRank = rh?.qualityRank ?? 0
                if lRank != rRank { return lRank > rRank }

                if lhs.streamServerCount != rhs.streamServerCount {
                    return lhs.streamServerCount > rhs.streamServerCount
                }
                return lhs.number < rhs.number
            }

            var labelCounts: [String: Int] = [:]
            var variants: [ChannelVariant] = []
            variants.reserveCapacity(sortedMembers.count)

            for ch in sortedMembers {
                let health = healthMap[ch.id]
                let tier = detectTier(for: ch, health: health)
                let baseLabel = health?.resolutionLabel ?? tier.shortLabel
                let seen = labelCounts[baseLabel, default: 0] + 1
                labelCounts[baseLabel] = seen
                let badge = seen == 1 ? baseLabel : "\(baseLabel) \(seen)"
                variants.append(
                    ChannelVariant(
                        channel: ch,
                        tier: tier,
                        badgeLabel: badge,
                        healthStatus: health?.status,
                        isMeasured: health?.resolutionLabel != nil
                    )
                )
            }

            let primary = sortedMembers[0]
            let customPrimaryName = customNames[primary.id]?.nilIfBlank
            let title: String
            if let customPrimaryName {
                title = customPrimaryName
            } else if sortedMembers.count == 1 {
                title = primary.name
            } else {
                title = displayByKey[key] ?? primary.name
            }

            result.append(
                ChannelFamilyGroup(
                    id: sortedMembers.count > 1 ? "family:\(key)" : primary.id,
                    familyKey: key,
                    displayName: title,
                    primary: primary,
                    variants: variants
                )
            )
        }

        return result
    }

    /// Returns the highest-ranked non-offline sibling feed with a strictly higher quality tier
    /// than `current` (e.g., recommending a healthy `4K` or `1080p` feed when watching `HD`/`SD`),
    /// or `nil` when `current` is already on the top available tier in its family.
    public static func bestUpgradeVariant(
        for current: StalkerChannel,
        among variants: [ChannelVariant],
        healthMap: [String: ChannelHealthRecord] = [:]
    ) -> ChannelVariant? {
        guard variants.count > 1 else { return nil }
        let currentTier = detectTier(for: current, health: healthMap[current.id])
        return variants.first { variant in
            variant.channel.id != current.id
                && variant.healthStatus != .offline
                && variant.tier > currentTier
        }
    }

    // MARK: - Helpers

    private static func stripLeadingCountryOrBouquetPrefix(_ raw: String) -> String {
        var working = raw.trimmingCharacters(in: .whitespacesAndNewlines)

        // Strip leading bracketed prefix like "[IN] " or "(UK) "
        if let first = working.first, first == "[" || first == "(" {
            let closing: Character = first == "[" ? "]" : ")"
            if let closeIdx = working.firstIndex(of: closing) {
                let inside = working[working.index(after: working.startIndex)..<closeIdx]
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                    .uppercased()
                if inside.count <= 6 && (regionPrefixTokens.contains(inside) || inside.allSatisfy(\.isLetter)) {
                    working = String(working[working.index(after: closeIdx)...])
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                }
            }
        }

        // Strip delimiter-based prefix like "IN | ", "UK: ", "IND - ", "IN ┃ "
        let delimiters: [Character] = ["|", ":", "┃", "-"]
        for sep in delimiters {
            if let sepIdx = working.firstIndex(of: sep) {
                let left = working[..<sepIdx].trimmingCharacters(in: .whitespacesAndNewlines)
                let right = working[working.index(after: sepIdx)...].trimmingCharacters(in: .whitespacesAndNewlines)
                guard !left.isEmpty, !right.isEmpty else { continue }
                let leftTokens = left.uppercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init)
                if !leftTokens.isEmpty && leftTokens.count <= 2 && leftTokens.allSatisfy({ regionPrefixTokens.contains($0) || $0.count == 2 }) {
                    working = right
                    break
                }
            }
        }

        return working
    }

    private static func tokenize(_ raw: String) -> [String] {
        var tokens: [String] = []
        var current = ""
        for ch in raw {
            if ch.isLetter || ch.isNumber || ch == "+" {
                current.append(ch)
            } else if !current.isEmpty {
                tokens.append(current)
                current = ""
            }
        }
        if !current.isEmpty {
            tokens.append(current)
        }
        return tokens
    }
}
