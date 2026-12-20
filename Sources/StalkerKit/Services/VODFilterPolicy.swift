import Foundation

public enum VODQuickFilterKind: String, CaseIterable, Identifiable, Sendable {
    case all
    case uhd4K
    case hdr
    case topRated
    case inProgress
    case unwatched
    case watchlist
    case favorites

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .all: return "All"
        case .uhd4K: return "4K / UHD"
        case .hdr: return "HDR"
        case .topRated: return "Top Rated"
        case .inProgress: return "In Progress"
        case .unwatched: return "Unwatched"
        case .watchlist: return "My List"
        case .favorites: return "Favorites"
        }
    }

    public var compactTitle: String {
        switch self {
        case .all: return "All"
        case .uhd4K: return "4K"
        case .hdr: return "HDR"
        case .topRated: return "Top"
        case .inProgress: return "Active"
        case .unwatched: return "New"
        case .watchlist: return "List"
        case .favorites: return "Fav"
        }
    }

    public var icon: String? {
        switch self {
        case .all: return nil
        case .uhd4K: return "4k.tv"
        case .hdr: return "sun.max.fill"
        case .topRated: return "star.fill"
        case .inProgress: return "clock.arrow.circlepath"
        case .unwatched: return "eye.slash"
        case .watchlist: return "bookmark.fill"
        case .favorites: return "heart.fill"
        }
    }
}

public enum VODClientSort: String, CaseIterable, Identifiable, Sendable {
    case portalDefault
    case highestRated
    case newestYear
    case titleAZ

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .portalDefault: return "Portal Order"
        case .highestRated: return "Highest Rated"
        case .newestYear: return "Newest First"
        case .titleAZ: return "Title A–Z"
        }
    }
}

public struct VODFilterPolicy: Sendable {
    public static func inferredQualityTags(for item: StalkerVODItem, extraText: String? = nil) -> [String] {
        let combined = "\(item.name) \(extraText ?? "")".uppercased()
        var tags: [String] = []
        if combined.contains("4K") || combined.contains("UHD") || combined.contains("2160") {
            tags.append("4K UHD")
        }
        if combined.contains("DOLBY VISION") || combined.contains("HDR") || combined.range(of: #"\bDV\b"#, options: .regularExpression) != nil {
            tags.append("HDR")
        }
        if combined.contains("HEVC") || combined.contains("H265") || combined.contains("X265") {
            tags.append("HEVC")
        }
        return tags
    }

    public static func primaryQualityBadge(for item: StalkerVODItem) -> String? {
        inferredQualityTags(for: item).first
    }

    public static func parsedRating(for item: StalkerVODItem) -> Double {
        guard let raw = item.effectiveRating,
              let val = Double(raw.replacingOccurrences(of: ",", with: ".")) else {
            return 0
        }
        return val
    }

    public static func parsedYear(for item: StalkerVODItem) -> Int {
        guard let raw = item.year?.trimmingCharacters(in: .whitespacesAndNewlines),
              let match = raw.range(of: #"\b(19|20)\d{2}\b"#, options: .regularExpression) else {
            return 0
        }
        return Int(raw[match]) ?? 0
    }

    public static func apply(
        items: [StalkerVODItem],
        filter: VODQuickFilterKind,
        sort: VODClientSort,
        inProgressIDs: Set<String>,
        completedIDs: Set<String>,
        watchlistIDs: Set<String>,
        favoriteIDs: Set<String>
    ) -> [StalkerVODItem] {
        let filtered: [StalkerVODItem]
        switch filter {
        case .all:
            filtered = items
        case .uhd4K:
            filtered = items.filter { primaryQualityBadge(for: $0) != nil }
        case .hdr:
            filtered = items.filter { inferredQualityTags(for: $0).contains("HDR") }
        case .topRated:
            filtered = items.filter { parsedRating(for: $0) >= 7.0 }
        case .inProgress:
            filtered = items.filter { inProgressIDs.contains($0.id) && !completedIDs.contains($0.id) }
        case .unwatched:
            filtered = items.filter { !completedIDs.contains($0.id) }
        case .watchlist:
            filtered = items.filter { watchlistIDs.contains($0.id) }
        case .favorites:
            filtered = items.filter { favoriteIDs.contains($0.id) }
        }

        switch sort {
        case .portalDefault:
            return filtered
        case .highestRated:
            return filtered.sorted { lhs, rhs in
                let lr = parsedRating(for: lhs)
                let rr = parsedRating(for: rhs)
                if abs(lr - rr) > 0.001 { return lr > rr }
                return lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending
            }
        case .newestYear:
            return filtered.sorted { lhs, rhs in
                let ly = parsedYear(for: lhs)
                let ry = parsedYear(for: rhs)
                if ly != ry { return ly > ry }
                return lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending
            }
        case .titleAZ:
            return filtered.sorted { lhs, rhs in
                lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending
            }
        }
    }
}
