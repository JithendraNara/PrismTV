import Foundation

/// Pure, testable search ranker for live TV channels and EPG queries.
///
/// Ranks exact channel numbers and word-boundary matches ahead of incidental
/// mid-word substrings so large IPTV catalogs (8,000+ channels) never surface
/// unrelated results ahead of real matches.
public enum CatalogSearchRanker {
    public struct RankedChannelMatch: Sendable {
        public let channel: StalkerChannel
        public let score: Int
    }

    public static func rankChannels(
        _ channels: [StalkerChannel],
        query: String,
        displayNameForChannel: (StalkerChannel) -> String = { $0.name },
        currentProgramTitleForChannel: (String) -> String? = { _ in nil },
        favoriteChannelIDs: Set<String> = [],
        healthMap: [String: ChannelHealthRecord] = [:],
        limit: Int = 24
    ) -> [StalkerChannel] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty, limit > 0 else { return [] }
        let qLower = q.lowercased()
        let checkProgramTitle = q.count >= 3

        var scored: [RankedChannelMatch] = []
        scored.reserveCapacity(min(channels.count, 128))

        for ch in channels where !ch.isRadio {
            let shown = displayNameForChannel(ch)
            let shownLower = shown.lowercased()
            let origLower = ch.name.lowercased()

            var score = 0
            if String(ch.number) == q {
                score += 1000
            }

            if shownLower == qLower || origLower == qLower {
                score += 600
            } else if shownLower.hasPrefix(qLower) || origLower.hasPrefix(qLower) {
                score += 320
            } else if hasWordBoundaryPrefix(in: shownLower, queryLower: qLower)
                        || (origLower != shownLower && hasWordBoundaryPrefix(in: origLower, queryLower: qLower)) {
                score += 200
            } else if shownLower.contains(qLower) || origLower.contains(qLower) {
                score += 80
            }

            if checkProgramTitle,
               let progTitle = currentProgramTitleForChannel(ch.id),
               progTitle.range(of: q, options: .caseInsensitive) != nil {
                score += 60
            }

            guard score > 0 else { continue }

            if favoriteChannelIDs.contains(ch.id) {
                score += 45
            }
            let health = healthMap[ch.id]
            if health?.status == .healthy {
                score += 15
            }
            if ChannelFamilyGrouper.detectTier(for: ch, health: health) >= .hd720 {
                score += 10
            }

            scored.append(RankedChannelMatch(channel: ch, score: score))
        }

        scored.sort { lhs, rhs in
            if lhs.score != rhs.score { return lhs.score > rhs.score }
            if lhs.channel.number != rhs.channel.number {
                return lhs.channel.number < rhs.channel.number
            }
            return lhs.channel.name.localizedCaseInsensitiveCompare(rhs.channel.name) == .orderedAscending
        }

        return Array(scored.prefix(limit).map(\.channel))
    }

    static func hasWordBoundaryPrefix(in lowercasedText: String, queryLower: String) -> Bool {
        var idx = lowercasedText.startIndex
        var atBoundary = true
        while idx < lowercasedText.endIndex {
            let scalar = lowercasedText.unicodeScalars[idx]
            let isAlnum = CharacterSet.alphanumerics.contains(scalar)
            if isAlnum {
                if atBoundary && lowercasedText[idx...].hasPrefix(queryLower) {
                    return true
                }
                atBoundary = false
            } else {
                atBoundary = true
            }
            idx = lowercasedText.index(after: idx)
        }
        return false
    }
}
