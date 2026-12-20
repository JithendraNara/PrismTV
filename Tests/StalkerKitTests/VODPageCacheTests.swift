import Foundation
import StalkerKit
import Testing

@Suite("VODPageCache & Prefetch Policy")
struct VODPageCacheTests {
    private func makeKey(
        portalID: UUID,
        categoryID: String,
        kind: StalkerContentKind = .movies,
        sort: StalkerSortOrder = .added,
        search: String = ""
    ) -> VODPageCacheKey {
        VODPageCacheKey(
            portalID: portalID,
            kind: kind,
            categoryID: categoryID,
            sortOrder: sort,
            search: search
        )
    }

    private func makeSnapshot(ids: [String], page: Int = 1, hasMore: Bool = true, at date: Date) -> VODPageSnapshot {
        let items = ids.map { StalkerVODItem(id: $0, name: "Movie \($0)") }
        return VODPageSnapshot(items: items, page: page, hasMore: hasMore, cachedAt: date)
    }

    @Test
    func cacheHitMissAndTTLExpiration() {
        let portalID = UUID()
        let base = Date(timeIntervalSince1970: 1_760_000_000)
        var cache = VODPageCache(maxEntries: 8, ttl: 600)
        let key = makeKey(portalID: portalID, categoryID: "action")

        #expect(cache.get(key, now: base) == nil)

        cache.set(makeSnapshot(ids: ["1", "2"], page: 1, hasMore: true, at: base), for: key, now: base)
        let hit = cache.get(key, now: base.addingTimeInterval(300))
        #expect(hit?.items.map(\.id) == ["1", "2"])
        #expect(hit?.page == 1)
        #expect(hit?.hasMore == true)

        // Exact TTL boundary still valid; past TTL expires and removes entry
        #expect(cache.get(key, now: base.addingTimeInterval(600)) != nil)
        #expect(cache.get(key, now: base.addingTimeInterval(601)) == nil)
        #expect(cache.count == 0)
    }

    @Test
    func lruEvictionPastMaxEntries() {
        let portalID = UUID()
        let base = Date(timeIntervalSince1970: 1_760_000_000)
        var cache = VODPageCache(maxEntries: 3, ttl: 600)

        let k1 = makeKey(portalID: portalID, categoryID: "1")
        let k2 = makeKey(portalID: portalID, categoryID: "2")
        let k3 = makeKey(portalID: portalID, categoryID: "3")
        let k4 = makeKey(portalID: portalID, categoryID: "4")

        cache.set(makeSnapshot(ids: ["a"], at: base), for: k1, now: base)
        cache.set(makeSnapshot(ids: ["b"], at: base), for: k2, now: base.addingTimeInterval(1))
        cache.set(makeSnapshot(ids: ["c"], at: base), for: k3, now: base.addingTimeInterval(2))

        // Touch k1 so k2 becomes least-recently-used
        #expect(cache.get(k1, now: base.addingTimeInterval(3)) != nil)

        // Inserting k4 should evict k2, preserving k1, k3, k4
        cache.set(makeSnapshot(ids: ["d"], at: base), for: k4, now: base.addingTimeInterval(4))
        #expect(cache.count == 3)
        #expect(cache.get(k2, now: base.addingTimeInterval(5)) == nil)
        #expect(cache.get(k1, now: base.addingTimeInterval(5))?.items.map(\.id) == ["a"])
        #expect(cache.get(k3, now: base.addingTimeInterval(5))?.items.map(\.id) == ["c"])
        #expect(cache.get(k4, now: base.addingTimeInterval(5))?.items.map(\.id) == ["d"])
    }

    @Test
    func removeAllForPortalIsolatesOtherPortals() {
        let portalA = UUID()
        let portalB = UUID()
        let base = Date(timeIntervalSince1970: 1_760_000_000)
        var cache = VODPageCache(maxEntries: 10, ttl: 600)

        let keyA1 = makeKey(portalID: portalA, categoryID: "1")
        let keyA2 = makeKey(portalID: portalA, categoryID: "2", kind: .series)
        let keyB1 = makeKey(portalID: portalB, categoryID: "1")

        cache.set(makeSnapshot(ids: ["a1"], at: base), for: keyA1, now: base)
        cache.set(makeSnapshot(ids: ["a2"], at: base), for: keyA2, now: base)
        cache.set(makeSnapshot(ids: ["b1"], at: base), for: keyB1, now: base)

        cache.removeAll(forPortalID: portalA)
        #expect(cache.count == 1)
        #expect(cache.get(keyA1, now: base) == nil)
        #expect(cache.get(keyA2, now: base) == nil)
        #expect(cache.get(keyB1, now: base)?.items.map(\.id) == ["b1"])
    }

    @Test
    func prefetchPolicyTriggersWithinLookaheadWindow() {
        // 42 items loaded, lookahead 12 -> threshold index 30
        #expect(VODPrefetchPolicy.shouldPrefetchNextPage(displayedCount: 42, itemIndex: 0, hasMore: true, isLoadingMore: false) == false)
        #expect(VODPrefetchPolicy.shouldPrefetchNextPage(displayedCount: 42, itemIndex: 29, hasMore: true, isLoadingMore: false) == false)
        #expect(VODPrefetchPolicy.shouldPrefetchNextPage(displayedCount: 42, itemIndex: 30, hasMore: true, isLoadingMore: false) == true)
        #expect(VODPrefetchPolicy.shouldPrefetchNextPage(displayedCount: 42, itemIndex: 41, hasMore: true, isLoadingMore: false) == true)

        // Guarded when hasMore is false or already loading or empty
        #expect(VODPrefetchPolicy.shouldPrefetchNextPage(displayedCount: 42, itemIndex: 41, hasMore: false, isLoadingMore: false) == false)
        #expect(VODPrefetchPolicy.shouldPrefetchNextPage(displayedCount: 42, itemIndex: 41, hasMore: true, isLoadingMore: true) == false)
        #expect(VODPrefetchPolicy.shouldPrefetchNextPage(displayedCount: 0, itemIndex: 0, hasMore: true, isLoadingMore: false) == false)

        // Small page (< lookahead): triggers immediately from index 0
        #expect(VODPrefetchPolicy.shouldPrefetchNextPage(displayedCount: 10, itemIndex: 0, hasMore: true, isLoadingMore: false) == true)
    }
}
