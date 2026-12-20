import Foundation

public struct VODPageCacheKey: Hashable, Sendable {
    public let portalID: UUID
    public let kind: StalkerContentKind
    public let categoryID: String
    public let sortOrder: StalkerSortOrder
    public let search: String

    public init(
        portalID: UUID,
        kind: StalkerContentKind,
        categoryID: String,
        sortOrder: StalkerSortOrder,
        search: String
    ) {
        self.portalID = portalID
        self.kind = kind
        self.categoryID = categoryID
        self.sortOrder = sortOrder
        self.search = search
    }
}

public struct VODPageSnapshot: Sendable {
    public let items: [StalkerVODItem]
    public let page: Int
    public let hasMore: Bool
    public let cachedAt: Date

    public init(
        items: [StalkerVODItem],
        page: Int,
        hasMore: Bool,
        cachedAt: Date = Date()
    ) {
        self.items = items
        self.page = page
        self.hasMore = hasMore
        self.cachedAt = cachedAt
    }
}

/// Bounded in-memory cache of loaded VOD/Series pages keyed by portal, kind, category, sort, and search.
/// Avoids re-fetching and blank spinners when switching categories or returning to Movies/Series.
public struct VODPageCache: Sendable {
    public let maxEntries: Int
    public let ttl: TimeInterval

    private var entries: [VODPageCacheKey: VODPageSnapshot] = [:]
    private var accessOrder: [VODPageCacheKey] = []

    public init(maxEntries: Int = 24, ttl: TimeInterval = 600) {
        self.maxEntries = max(1, maxEntries)
        self.ttl = max(1, ttl)
    }

    public var count: Int {
        entries.count
    }

    public mutating func get(_ key: VODPageCacheKey, now: Date = Date()) -> VODPageSnapshot? {
        guard let snapshot = entries[key] else { return nil }
        if now.timeIntervalSince(snapshot.cachedAt) > ttl {
            entries.removeValue(forKey: key)
            accessOrder.removeAll { $0 == key }
            return nil
        }
        touch(key)
        return snapshot
    }

    public mutating func set(_ snapshot: VODPageSnapshot, for key: VODPageCacheKey, now: Date = Date()) {
        let normalized = VODPageSnapshot(
            items: snapshot.items,
            page: snapshot.page,
            hasMore: snapshot.hasMore,
            cachedAt: now
        )
        entries[key] = normalized
        touch(key)
        while entries.count > maxEntries, let oldest = accessOrder.first {
            accessOrder.removeFirst()
            entries.removeValue(forKey: oldest)
        }
    }

    public mutating func removeAll(forPortalID portalID: UUID) {
        let doomed = entries.keys.filter { $0.portalID == portalID }
        for key in doomed {
            entries.removeValue(forKey: key)
        }
        accessOrder.removeAll { $0.portalID == portalID }
    }

    public mutating func removeAll() {
        entries.removeAll()
        accessOrder.removeAll()
    }

    private mutating func touch(_ key: VODPageCacheKey) {
        if let idx = accessOrder.firstIndex(of: key) {
            accessOrder.remove(at: idx)
        }
        accessOrder.append(key)
    }
}

public enum VODPrefetchPolicy {
    /// Returns true when the visible item at `itemIndex` is close enough to the end of `displayedCount`
    /// to trigger fetching the next page ahead of reaching the bottom.
    public static func shouldPrefetchNextPage(
        displayedCount: Int,
        itemIndex: Int,
        hasMore: Bool,
        isLoadingMore: Bool,
        lookahead: Int = 12
    ) -> Bool {
        guard hasMore, !isLoadingMore, displayedCount > 0 else { return false }
        let clampedLookahead = max(1, lookahead)
        let threshold = max(0, displayedCount - clampedLookahead)
        return itemIndex >= threshold
    }
}
