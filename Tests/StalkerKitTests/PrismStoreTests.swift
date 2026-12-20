import Foundation
import Testing
@testable import StalkerKit

@Suite
struct PrismStoreTests {
    @Test
    func atomicPersistenceRoundTrip() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("PrismStoreTests-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let store = PrismStore(baseDirectory: tempDir)

        let fixedDate = Date(timeIntervalSince1970: 1_765_000_000)

        let portal = StalkerPortal(
            name: "Home Stalker",
            portalURL: "http://tv.home.local:8080/c/",
            resolvedEndpointURL: "http://tv.home.local:8080/portal.php",
            portalMode: .full,
            macAddress: "00:1A:79:AA:BB:CC",
            persistedToken: "PERSISTED_TOK",
            createdAt: fixedDate
        )
        try await store.savePortals([portal])
        let loadedPortals = await store.loadPortals()
        #expect(loadedPortals == [portal])

        let ch = StalkerChannel(id: "7", number: 7, name: "BBC World", cmd: "ffrt http://tv.home.local/7.ts")
        let fav = FavoriteItem(
            itemKey: FavoriteItem.makeKey(portalID: portal.id, kind: .liveTV, itemID: ch.id),
            portalID: portal.id,
            kind: .liveTV,
            title: ch.name,
            addedAt: fixedDate,
            channel: ch
        )
        try await store.saveFavorites([fav])
        let loadedFavs = await store.loadFavorites()
        #expect(loadedFavs == [fav])

        let progress = WatchProgress(
            itemKey: FavoriteItem.makeKey(portalID: portal.id, kind: .movies, itemID: "m1"),
            portalID: portal.id,
            kind: .movies,
            title: "Interstellar",
            positionSeconds: 1840,
            durationSeconds: 10140
        )
        try await store.saveHistory([progress])
        let loadedHistory = await store.loadHistory()
        #expect(loadedHistory.count == 1)
        #expect(loadedHistory.first?.positionSeconds == 1840)

        var prefs = PrismPreferences()
        prefs.liveDVRWindowSeconds = 1800
        prefs.appearance = .dark
        try await store.savePreferences(prefs)
        let loadedPrefs = await store.loadPreferences()
        #expect(loadedPrefs == prefs)

        let cache = CachedPortalCatalog(
            portalID: portal.id,
            liveCategories: [StalkerCategory(id: "1", title: "News", kind: .liveTV)],
            liveChannels: [ch]
        )
        try await store.saveCatalogCache(cache)
        let loadedCache = await store.loadCatalogCache(for: portal.id)
        #expect(loadedCache?.liveChannels == [ch])

        try await store.clearCatalogCache(for: portal.id)
        let afterClear = await store.loadCatalogCache(for: portal.id)
        #expect(afterClear == nil)
    }
}
