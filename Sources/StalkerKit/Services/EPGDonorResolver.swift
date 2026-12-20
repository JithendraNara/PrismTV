import Foundation

/// Fills guide gaps for channels the provider left without EPG.
///
/// Matching mirrors how TiviMate / IPTVnator / OTT Navigator fall back after an exact id miss:
/// 1. same family (quality variants: "X 4K" / "X HD" / "X FHD" share listings),
/// 2. same base channel in another language ("STAR SPORTS 2 HINDI" -> "STAR SPORTS 2"),
/// and a ranked candidate list for manual mapping when neither applies.
public enum EPGDonorResolver {
    /// Returns `channelID -> donorChannelID` for every channel without EPG that has a donor.
    public static func buildDonorMap(
        channels: [StalkerChannel],
        channelsWithEPG: Set<String>
    ) -> [String: String] {
        guard !channels.isEmpty, !channelsWithEPG.isEmpty else { return [:] }

        var familyDonor: [String: String] = [:]
        var baseDonor: [String: String] = [:]
        var identities: [String: ChannelFamilyGrouper.CanonicalIdentity] = [:]
        identities.reserveCapacity(channels.count)

        // Pass 1: index first donor per family/base key, keeping channel-number order stable.
        for ch in channels {
            let identity = ChannelFamilyGrouper.canonicalIdentity(for: ch.name)
            identities[ch.id] = identity
            guard channelsWithEPG.contains(ch.id) else { continue }
            if !identity.familyKey.isEmpty, familyDonor[identity.familyKey] == nil {
                familyDonor[identity.familyKey] = ch.id
            }
            let base = identity.baseKeyWithoutLanguage
            if base.count >= 4, baseDonor[base] == nil {
                baseDonor[base] = ch.id
            }
        }

        // Pass 2: assign donors to channels that lack listings.
        var result: [String: String] = [:]
        for ch in channels where !channelsWithEPG.contains(ch.id) {
            guard let identity = identities[ch.id] else { continue }
            if !identity.familyKey.isEmpty, let donor = familyDonor[identity.familyKey], donor != ch.id {
                result[ch.id] = donor
                continue
            }
            let base = identity.baseKeyWithoutLanguage
            if base.count >= 4, let donor = baseDonor[base], donor != ch.id {
                result[ch.id] = donor
            }
        }
        return result
    }

    /// Ranks `candidates` (channels that have EPG) by name similarity to `channel`,
    /// for the manual "Link Guide To..." picker. Higher score first; zero-score items dropped.
    public static func rankedSuggestions(
        for channel: StalkerChannel,
        candidates: [StalkerChannel],
        limit: Int = 12
    ) -> [StalkerChannel] {
        let target = tokens(for: channel.name)
        guard !target.isEmpty else { return [] }

        // Inverse document frequency over the candidate pool: common tokens ("4", "SPORTS",
        // "NEWS", a provider prefix) count far less than distinctive ones ("WILLOW", "MALAYALAM").
        let pool = candidates.filter { $0.id != channel.id }.map { ($0, tokens(for: $0.name)) }
        var docFreq: [String: Int] = [:]
        for (_, toks) in pool {
            for t in toks where target.contains(t) { docFreq[t, default: 0] += 1 }
        }
        let n = Double(max(pool.count, 1))
        func weight(_ t: String) -> Double {
            let idf = log(1 + n / Double(max(docFreq[t] ?? 0, 1)))
            return t.allSatisfy(\.isNumber) ? idf * 0.25 : idf
        }
        let targetWeight = target.reduce(0) { $0 + weight($1) }
        guard targetWeight > 0 else { return [] }

        var scored: [(StalkerChannel, Double)] = []
        for (cand, other) in pool where !other.isEmpty {
            let shared = target.intersection(other)
            // A shared number alone ("SERIES 4" vs "CHANNEL 4") is never a match.
            guard shared.contains(where: { !$0.allSatisfy(\.isNumber) }) else { continue }
            let sharedWeight = shared.reduce(0) { $0 + weight($1) }
            let coverage = sharedWeight / targetWeight
            let extraPenalty = Double(other.subtracting(target).count) * 0.04
            scored.append((cand, coverage - extraPenalty))
        }
        scored.sort { lhs, rhs in
            if lhs.1 != rhs.1 { return lhs.1 > rhs.1 }
            return lhs.0.number < rhs.0.number
        }
        return scored.prefix(limit).map(\.0)
    }

    private static let noiseTokens: Set<String> = [
        "HD", "FHD", "UHD", "SD", "4K", "8K", "HEVC", "H265", "H264", "1080P", "720P", "2160P",
        "TV", "CHANNEL", "THE", "LIVE", "US", "UK", "CA", "IN", "BACKUP", "RAW", "VIP",
    ]

    static func tokens(for name: String) -> Set<String> {
        // "SMART | MALAYALAM SERIES 4", "UK | SKY SPORTS": the part before "|" is a provider/region tag.
        var core = name
        if let bar = name.lastIndex(of: "|") {
            let tail = name[name.index(after: bar)...].trimmingCharacters(in: .whitespaces)
            if !tail.isEmpty { core = tail }
        }
        let upper = core.uppercased()
        let separators = CharacterSet.alphanumerics.inverted
        let parts = upper.components(separatedBy: separators).filter { !$0.isEmpty }
        return Set(parts.filter { !noiseTokens.contains($0) && !($0.count == 1 && !$0.allSatisfy(\.isNumber)) })
    }
}
