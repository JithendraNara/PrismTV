import CoreSpotlight
import Foundation
import StalkerKit
import UniformTypeIdentifiers

/// Indexes channels, Watchlist items, Favorites, and Multi-View presets in macOS Spotlight
/// using canonical `prismtv://` deep links and advertises active playback via `NSUserActivity`.
@MainActor
final class SpotlightCoordinator {
    nonisolated static let catalogDomainIdentifier = "com.jithendranara.prismtv.catalog"
    nonisolated static let watchingActivityType = "com.jithendranara.prismtv.watching"

    private var reindexTask: Task<Void, Never>?
    private var currentActivity: NSUserActivity?

    func scheduleReindex(
        portal: StalkerPortal?,
        favorites: [FavoriteItem],
        channels: [StalkerChannel],
        epgNowByChannelID: [String: String],
        watchlist: [WatchlistItem],
        presets: [MultiViewPreset]
    ) {
        reindexTask?.cancel()
        guard let portal else { return }

        let portalIDString = portal.id.uuidString
        let portalName = portal.displayName

        reindexTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(1200))
            guard !Task.isCancelled, self != nil else { return }

            await Task.detached(priority: .utility) { [
                portalID = portal.id,
                portalIDString,
                portalName,
                favorites,
                channels,
                epgNowByChannelID,
                watchlist,
                presets
            ] in
                let items = Self.buildSearchableItems(
                    portalID: portalID,
                    portalIDString: portalIDString,
                    portalName: portalName,
                    favorites: favorites,
                    channels: channels,
                    epgNowByChannelID: epgNowByChannelID,
                    watchlist: watchlist,
                    presets: presets
                )
                let index = CSSearchableIndex.default()
                do {
                    try await index.deleteSearchableItems(withDomainIdentifiers: [Self.catalogDomainIdentifier])
                    if !items.isEmpty {
                        try await index.indexSearchableItems(items)
                    }
                } catch {
                    // Unsigned / ad-hoc CLT runs may lack CoreSpotlight entitlement; fail gracefully.
                }
            }.value
        }
    }

    func publishNowPlayingActivity(item: NowPlayingItem?, portalID: UUID?) {
        currentActivity?.invalidate()
        guard let item else {
            currentActivity = nil
            return
        }

        let portalHint = portalID?.uuidString
        let link: PrismDeepLink
        switch item {
        case .channel(let ch):
            link = .channel(query: ch.id, portalHint: portalHint)
        case .catchup(_, let ch):
            link = .channel(query: ch.id, portalHint: portalHint)
        case .movie(let vod):
            link = .movie(id: vod.id, title: vod.name, portalHint: portalHint)
        case .episode(_, let series):
            link = .series(id: series.id, title: series.name, portalHint: portalHint)
        }

        let deepURL = PrismDeepLink.url(for: link)
        let activity = NSUserActivity(activityType: Self.watchingActivityType)
        activity.title = item.title
        activity.isEligibleForSearch = true
        activity.isEligibleForHandoff = false
        activity.targetContentIdentifier = deepURL.absoluteString
        activity.webpageURL = nil

        let attrs = CSSearchableItemAttributeSet(contentType: .audiovisualContent)
        attrs.title = item.title
        attrs.contentDescription = item.subtitle ?? "Watching in PrismTV"
        attrs.keywords = ["PrismTV", "IPTV", item.title]
        activity.contentAttributeSet = attrs
        activity.becomeCurrent()
        currentActivity = activity
    }

    nonisolated private static func buildSearchableItems(
        portalID: UUID,
        portalIDString: String,
        portalName: String,
        favorites: [FavoriteItem],
        channels: [StalkerChannel],
        epgNowByChannelID: [String: String],
        watchlist: [WatchlistItem],
        presets: [MultiViewPreset]
    ) -> [CSSearchableItem] {
        var result: [CSSearchableItem] = []
        var seenIDs: Set<String> = []
        result.reserveCapacity(250)

        func appendItem(id: String, title: String, subtitle: String?, keywords: [String]) {
            guard result.count < 250, seenIDs.insert(id).inserted else { return }
            let attrs = CSSearchableItemAttributeSet(contentType: .audiovisualContent)
            attrs.title = title
            attrs.contentDescription = subtitle
            attrs.keywords = keywords
            let item = CSSearchableItem(
                uniqueIdentifier: id,
                domainIdentifier: catalogDomainIdentifier,
                attributeSet: attrs
            )
            item.expirationDate = Date().addingTimeInterval(7 * 24 * 3600)
            result.append(item)
        }

        for preset in presets {
            let link = PrismDeepLink.url(for: .multiViewPreset(query: preset.name, portalHint: portalIDString))
            appendItem(
                id: link.absoluteString,
                title: "\(preset.name) · Multi-View",
                subtitle: "Launch saved \(preset.slotChannelIDs.count)-screen Multi-View layout on \(portalName)",
                keywords: ["PrismTV", "Multi-View", preset.name]
            )
        }

        for fav in favorites where fav.portalID == portalID {
            let link: PrismDeepLink
            switch fav.kind {
            case .liveTV, .radio:
                let chID = fav.channel?.id ?? fav.itemKey.components(separatedBy: ":").last ?? fav.title
                link = .channel(query: chID, portalHint: portalIDString)
            case .movies:
                let vodID = fav.vodItem?.id ?? fav.itemKey.components(separatedBy: ":").last ?? fav.title
                link = .movie(id: vodID, title: fav.title, portalHint: portalIDString)
            case .series:
                let serID = fav.vodItem?.id ?? fav.itemKey.components(separatedBy: ":").last ?? fav.title
                link = .series(id: serID, title: fav.title, portalHint: portalIDString)
            }
            appendItem(
                id: PrismDeepLink.url(for: link).absoluteString,
                title: fav.title,
                subtitle: fav.subtitle ?? "Favorite · \(portalName)",
                keywords: ["PrismTV", "Favorite", fav.title, fav.kind.displayName]
            )
        }

        for entry in watchlist where entry.portalID == portalID {
            let link: PrismDeepLink = entry.kind == .series
                ? .series(id: entry.itemID, title: entry.title, portalHint: portalIDString)
                : .movie(id: entry.itemID, title: entry.title, portalHint: portalIDString)
            appendItem(
                id: PrismDeepLink.url(for: link).absoluteString,
                title: entry.title,
                subtitle: [entry.year, entry.genres, "My List · \(portalName)"].compactMap { $0?.nilIfBlank }.joined(separator: " · "),
                keywords: ["PrismTV", "My List", "Watchlist", entry.title]
            )
        }

        let priorityChannels = channels.filter { ch in
            let up = ch.name.uppercased()
            return up.contains("4K") || up.contains("UHD") || up.contains("SPORT") || up.contains("CRICKET") || up.contains("NBA") || up.contains("NFL")
        }
        for ch in priorityChannels + channels {
            if result.count >= 250 { break }
            let link = PrismDeepLink.url(for: .channel(query: ch.id, portalHint: portalIDString))
            let nowTitle = epgNowByChannelID[ch.id]
            let subtitle = nowTitle.map { "On Now: \($0) · Ch \(ch.number)" } ?? "Live Ch \(ch.number) · \(portalName)"
            appendItem(
                id: link.absoluteString,
                title: ch.name,
                subtitle: subtitle,
                keywords: ["PrismTV", "Live TV", ch.name, "Channel \(ch.number)"]
            )
        }

        return result
    }
}
