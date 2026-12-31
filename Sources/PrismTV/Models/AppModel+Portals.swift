import AetherEngine
import AppKit
import Foundation
import StalkerKit

extension AppModel {
    // MARK: - Startup

    func bootstrap() async {
        guard !hasBootstrapped else { return }
        hasBootstrapped = true
        player.externalDisplay.refreshScreens()
        portals = await store.loadPortals()
        preferences = await store.loadPreferences()
        player.restoreSavedVolume(preferences.savedPlayerVolume, muted: preferences.savedPlayerMuted)
        profiles = await store.loadProfiles()
        if !profiles.contains(where: { $0.id == preferences.activeProfileID }) {
            preferences.activeProfileID = ViewerProfile.defaultMainID
        }
        let pid = preferences.activeProfileID
        favorites = await store.loadFavorites(profileID: pid)
        watchlist = await store.loadWatchlist(profileID: pid)
        history = await store.loadHistory(profileID: pid)
        curationByPortal = await store.loadCuration(profileID: pid)
        bouquetsByPortal = await store.loadBouquets(profileID: pid)
        channelHealthByPortal = await store.loadChannelHealth()
        liveBufferProfiles = await store.loadLiveBufferProfiles()
        multiViewPresetsByPortal = await store.loadMultiViewPresets(profileID: pid)
        reminders = await store.loadReminders()
        reminderNotifications.configureIfAvailable()
        startReminderMonitor()
        player.activeSubtitleTranslationPreferences = preferences.subtitleTranslation
        player.activeSubtitleStripSDH = preferences.subtitleStyle.stripSDHAnnotations
        configureGameController()

        // Populate cross-portal cached catalog & EPG index for instant Cmd+K search across all saved sources.
        for portal in portals {
            if let cat = await store.loadCatalogCache(for: portal.id) {
                cachedCatalogsByPortal[portal.id] = cat
            }
            if let epg = await store.loadEPGCache(for: portal.id) {
                cachedEPGByPortal[portal.id] = epg.programsByChannel
            }
        }

        guard !portals.isEmpty else { return }

        let targetID = preferences.lastActivePortalID.flatMap { id in
            portals.contains(where: { $0.id == id }) ? id : nil
        } ?? portals.first?.id

        if let targetID {
            activePortalID = targetID
            await loadCachedCatalog(for: targetID)
            if preferences.autoConnectLastPortal {
                await connectToPortal(id: targetID)
            }
        }
    }

    // MARK: - Viewer Profiles & Auto-Sync Folder

    var activeProfile: ViewerProfile {
        profiles.first(where: { $0.id == preferences.activeProfileID }) ?? .defaultMain
    }

    func selectProfile(_ profileID: UUID) async {
        guard profiles.contains(where: { $0.id == profileID }) else { return }
        guard preferences.activeProfileID != profileID else { return }
        preferences.activeProfileID = profileID
        savePreferences()
        favorites = await store.loadFavorites(profileID: profileID)
        watchlist = await store.loadWatchlist(profileID: profileID)
        history = await store.loadHistory(profileID: profileID)
        curationByPortal = await store.loadCuration(profileID: profileID)
        bouquetsByPortal = await store.loadBouquets(profileID: profileID)
        multiViewPresetsByPortal = await store.loadMultiViewPresets(profileID: profileID)
        if selectedLiveCategoryID.hasPrefix("bouquet:") {
            selectedLiveCategoryID = "*"
        }
    }

    @discardableResult
    func createProfile(name: String, icon: String = "person.crop.circle.fill", enforceKidsSafe: Bool = false) async -> ViewerProfile? {
        let cleaned = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return nil }
        let profile = ViewerProfile(
            name: cleaned,
            icon: icon,
            enforceKidsSafeFilter: enforceKidsSafe
        )
        profiles.append(profile)
        let snapshot = profiles
        try? await store.saveProfiles(snapshot)
        await selectProfile(profile.id)
        return profile
    }

    func deleteProfile(id: UUID) async {
        guard id != ViewerProfile.defaultMainID else { return }
        profiles.removeAll { $0.id == id }
        let snapshot = profiles
        try? await store.saveProfiles(snapshot)
        await store.deleteProfileFiles(for: id)
        if preferences.activeProfileID == id {
            await selectProfile(ViewerProfile.defaultMainID)
        }
    }

    @discardableResult
    func syncNowToFolder() throws -> URL {
        let rawPath = preferences.autoSyncFolderPath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !rawPath.isEmpty else {
            throw NSError(domain: "PrismTV", code: 1, userInfo: [NSLocalizedDescriptionKey: "Choose a sync folder first."])
        }
        return try SecurityScopedBookmarkHelper.withScopedAccess(
            bookmarkData: preferences.autoSyncFolderBookmark,
            fallbackPathOrURL: rawPath,
            onRefreshedBookmark: { [weak self] refreshed in
                guard let self else { return }
                self.preferences.autoSyncFolderBookmark = refreshed
                self.savePreferences()
            }
        ) { dir in
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let data = try exportBackupData(passphrase: nil)
            let dest = dir.appending(path: "PrismTV-AutoSync.prismtv", directoryHint: .notDirectory)
            try data.write(to: dest, options: .atomic)
            return dest
        }
    }

    func scheduleAutoSyncMirror() {
        guard !preferences.autoSyncFolderPath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        autoSyncTask?.cancel()
        autoSyncTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(2))
            guard !Task.isCancelled, let self else { return }
            _ = try? self.syncNowToFolder()
        }
    }

    // MARK: - Portal CRUD & Connection

    func savePortal(_ portal: StalkerPortal, connectImmediately: Bool = true) async {
        var updated = portal
        if updated.providerKind == .stalker {
            updated.macAddress = StalkerIdentity.normalizeMAC(portal.macAddress)
        }

        if let idx = portals.firstIndex(where: { $0.id == updated.id }) {
            portals[idx] = updated
        } else {
            portals.append(updated)
        }
        try? await store.savePortals(portals)

        if connectImmediately || activePortalID == nil || activePortalID == updated.id {
            await connectToPortal(id: updated.id)
        }
    }

    func deletePortal(id: UUID) async {
        if activePortalID == id {
            stopHealthScan()
            await activeCoordinator?.disconnect()
            activeCoordinator = nil
            player.stop()
            multiView.stopAll()
            clearCatalogState()
        }
        portals.removeAll { $0.id == id }
        curationByPortal.removeValue(forKey: id)
        bouquetsByPortal.removeValue(forKey: id)
        channelHealthByPortal.removeValue(forKey: id)
        multiViewPresetsByPortal.removeValue(forKey: id)
        try? await store.savePortals(portals)
        try? await store.saveCuration(curationByPortal)
        try? await store.saveBouquets(bouquetsByPortal)
        try? await store.saveChannelHealth(channelHealthByPortal)
        try? await store.saveMultiViewPresets(multiViewPresetsByPortal)
        try? await store.clearCatalogCache(for: id)

        if activePortalID == id {
            activePortalID = portals.first?.id
            if let nextID = activePortalID {
                await connectToPortal(id: nextID)
            } else {
                connectionStatus = .idle
            }
        }
    }

    func testPortalConnection(_ draft: StalkerPortal) async throws -> StalkerConnectionResult {
        let testCoordinator = IPTVProviderCoordinator(portal: draft, httpClient: httpClient)
        defer {
            Task { await testCoordinator.disconnect() }
        }
        let result = try await testCoordinator.connect(startWatchdog: false)
        await refreshDebugLogs()
        return result
    }

    func connectToPortal(id: UUID) async {
        guard let idx = portals.firstIndex(where: { $0.id == id }) else { return }
        let portal = portals[idx]

        stopHealthScan()
        await activeCoordinator?.disconnect()
        multiView.stopAll()
        activePortalID = id
        preferences.lastActivePortalID = id
        try? await store.savePreferences(preferences)

        statusBannerError = nil
        connectionStatus = .connecting
        clearCatalogState()
        await loadCachedCatalog(for: id)

        let coordinator = IPTVProviderCoordinator(portal: portal, httpClient: httpClient)
        activeCoordinator = coordinator

        do {
            let result = try await coordinator.connect(startWatchdog: true)
            if let currentIdx = portals.firstIndex(where: { $0.id == id }) {
                portals[currentIdx].resolvedEndpointURL = result.resolvedEndpointURL
                portals[currentIdx].portalMode = result.mode
                portals[currentIdx].persistedToken = result.token
                portals[currentIdx].accountInfo = result.accountInfo
                portals[currentIdx].lastConnectedAt = Date()
                try? await store.savePortals(portals)
            }
            connectionStatus = .connected
            await refreshAllCatalogs(force: false)
        } catch {
            connectionStatus = .failed(error.localizedDescription)
            statusBannerError = error.localizedDescription
        }
        await refreshDebugLogs()
    }

    static let catalogFreshnessInterval: TimeInterval = 30 * 60
    static let epgFreshnessInterval: TimeInterval = 2 * 3600

    func refreshAllCatalogs(force: Bool = true) async {
        guard let coordinator = activeCoordinator, let portalID = activePortalID else { return }

        if !force,
           !allLiveChannels.isEmpty,
           let cachedAt = lastCatalogCachedAtByPortal[portalID],
           Date().timeIntervalSince(cachedAt) < Self.catalogFreshnessInterval {
            Task { await self.loadBulkEPG(force: false) }
            if selectedSection == .movies {
                await loadVOD(reset: true)
            } else if selectedSection == .series {
                await loadSeries(reset: true)
            } else if selectedSection == .radio {
                await loadRadio(reset: true)
            }
            return
        }

        if force {
            vodLookaheadTask?.cancel()
            vodLookaheadTask = nil
            seriesLookaheadTask?.cancel()
            seriesLookaheadTask = nil
            vodPageCache.removeAll(forPortalID: portalID)
        }

        isLoadingLive = true
        defer { isLoadingLive = false }

        do {
            let snapshot = try await coordinator.fetchInitialCatalog()

            liveCategories = normalizeCategories(snapshot.liveCategories, kind: .liveTV)
            let existingEPGIDs = Set(epgByChannel.compactMap { $0.value.isEmpty ? nil : $0.key })
            let (sortedChannels, groupedChannels, familyIndex, donorMap) = await Task.detached(priority: .userInitiated) {
                let sorted = snapshot.liveChannels.sorted { lhs, rhs in
                    if lhs.number != rhs.number { return lhs.number < rhs.number }
                    return lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending
                }
                var grouped: [String: [StalkerChannel]] = ["*": sorted]
                var families: [String: [StalkerChannel]] = [:]
                for ch in sorted {
                    grouped[ch.categoryID, default: []].append(ch)
                    let key = ChannelFamilyGrouper.canonicalIdentity(for: ch.name).familyKey
                    if !key.isEmpty {
                        families[key, default: []].append(ch)
                    }
                }
                let donors = EPGDonorResolver.buildDonorMap(channels: sorted, channelsWithEPG: existingEPGIDs)
                return (sorted, grouped, families, donors)
            }.value

            allLiveChannels = sortedChannels
            channelsByCategory = groupedChannels
            channelsByFamilyKey = familyIndex
            epgDonorByChannelID = donorMap

            if !snapshot.seriesCategories.isEmpty {
                usesVODBackedSeries = false
                vodCategories = normalizeCategories(snapshot.vodCategories, kind: .movies)
                seriesCategories = normalizeCategories(snapshot.seriesCategories, kind: .series)
            } else {
                let derivedSeries = Self.deriveVODBackedSeriesCategories(from: snapshot.vodCategories)
                if !derivedSeries.isEmpty {
                    usesVODBackedSeries = true
                    seriesCategories = derivedSeries
                    if !derivedSeries.contains(where: { $0.id == selectedSeriesCategoryID }) {
                        selectedSeriesCategoryID = derivedSeries[0].id
                    }

                    // Cleanly separate pure Movie categories from VOD-backed Series categories so Movies shows Movies first.
                    let seriesIDs = Set(derivedSeries.map(\.id))
                    var pureMovies = snapshot.vodCategories.filter { !$0.isAllCategory && !seriesIDs.contains($0.id) }
                    let allVODItem = StalkerCategory(id: "*", title: "All VOD", alias: "all", kind: .movies)
                    if !pureMovies.isEmpty {
                        pureMovies.append(allVODItem)
                        vodCategories = pureMovies
                        if selectedVODCategoryID == "*" || !pureMovies.contains(where: { $0.id == selectedVODCategoryID }) {
                            selectedVODCategoryID = pureMovies[0].id
                        }
                    } else {
                        vodCategories = normalizeCategories(snapshot.vodCategories, kind: .movies)
                    }
                } else {
                    usesVODBackedSeries = false
                    vodCategories = normalizeCategories(snapshot.vodCategories, kind: .movies)
                    seriesCategories = normalizeCategories([], kind: .series)
                }
            }

            let cachedAt = Date()
            let cache = CachedPortalCatalog(
                portalID: portalID,
                liveCategories: liveCategories,
                liveChannels: allLiveChannels,
                vodCategories: vodCategories,
                seriesCategories: seriesCategories,
                cachedAt: cachedAt
            )
            cachedCatalogsByPortal[portalID] = cache
            lastCatalogCachedAtByPortal[portalID] = cachedAt
            Task { try? await self.store.saveCatalogCache(cache) }

            Task { await self.loadBulkEPG(force: force) }
            triggerSpotlightReindex()
            replayPendingDeepLinkIfNeeded()
            if selectedSection == .movies {
                await loadVOD(reset: true)
            } else if selectedSection == .series {
                await loadSeries(reset: true)
            } else if selectedSection == .radio {
                await loadRadio(reset: true)
            }
        } catch {
            statusBannerError = error.localizedDescription
        }
        await refreshDebugLogs()
    }

    func loadCachedCatalog(for portalID: UUID) async {
        async let catalogTask = store.loadCatalogCache(for: portalID)
        async let epgTask = store.loadEPGCache(for: portalID)
        let (cache, cachedEPG) = await (catalogTask, epgTask)
        guard let cache else { return }

        let loadedChannels = cache.liveChannels
        let loadedEPG = cachedEPG?.programsByChannel ?? [:]
        let (groupedChannels, familyIndex, donorMap) = await Task.detached(priority: .userInitiated) {
            var grouped: [String: [StalkerChannel]] = ["*": loadedChannels]
            var families: [String: [StalkerChannel]] = [:]
            for ch in loadedChannels {
                grouped[ch.categoryID, default: []].append(ch)
                let key = ChannelFamilyGrouper.canonicalIdentity(for: ch.name).familyKey
                if !key.isEmpty {
                    families[key, default: []].append(ch)
                }
            }
            let withEPG = Set(loadedEPG.compactMap { $0.value.isEmpty ? nil : $0.key })
            let donors = EPGDonorResolver.buildDonorMap(channels: loadedChannels, channelsWithEPG: withEPG)
            return (grouped, families, donors)
        }.value

        liveCategories = cache.liveCategories
        allLiveChannels = loadedChannels
        channelsByCategory = groupedChannels
        channelsByFamilyKey = familyIndex
        vodCategories = cache.vodCategories
        seriesCategories = cache.seriesCategories
        usesVODBackedSeries = !cache.seriesCategories.isEmpty
            && !cache.seriesCategories.contains(where: \.isAllCategory)
        if usesVODBackedSeries {
            if !seriesCategories.contains(where: { $0.id == selectedSeriesCategoryID }),
               let firstID = seriesCategories.first?.id {
                selectedSeriesCategoryID = firstID
            }
            if let firstMovie = vodCategories.first(where: { !$0.isAllCategory }),
               selectedVODCategoryID == "*" {
                selectedVODCategoryID = firstMovie.id
            }
        }
        lastCatalogCachedAtByPortal[portalID] = cache.cachedAt
        if let cachedEPG {
            epgByChannel = loadedEPG
            lastEPGCachedAtByPortal[portalID] = cachedEPG.cachedAt
        }
        epgDonorByChannelID = donorMap
    }

    func clearCatalogState() {
        liveCategories = []
        selectedLiveCategoryID = "*"
        allLiveChannels = []
        channelsByCategory = [:]
        channelsByFamilyKey = [:]
        epgByChannel = [:]
        shortEPGRequestedIDs = []
        vodLookaheadTask?.cancel()
        vodLookaheadTask = nil
        seriesLookaheadTask?.cancel()
        seriesLookaheadTask = nil
        vodLoadGeneration &+= 1
        seriesLoadGeneration &+= 1
        vodPageCache.removeAll()
        vodCategories = []
        selectedVODCategoryID = "*"
        vodItems = []
        vodPage = 1
        vodHasMore = false
        isLoadingVOD = false
        isLoadingMoreVOD = false
        seriesCategories = []
        selectedSeriesCategoryID = "*"
        seriesItems = []
        seriesPage = 1
        seriesHasMore = false
        isLoadingSeries = false
        isLoadingMoreSeries = false
        usesVODBackedSeries = false
        radioChannels = []
        radioPage = 1
        radioTotalItems = 0
        radioHasMore = false
    }

    nonisolated static func deriveVODBackedSeriesCategories(
        from vodCategories: [StalkerCategory]
    ) -> [StalkerCategory] {
        let keywords = [
            "series",
            "tv show",
            "shows",
            "drama",
            "anime",
            "serial",
            "season",
            "sitcom",
            "miniseries",
        ]
        return vodCategories.compactMap { cat -> StalkerCategory? in
            guard !cat.isAllCategory else { return nil }
            let haystack = "\(cat.title) \(cat.alias)".lowercased()
            guard keywords.contains(where: { haystack.contains($0) }) else { return nil }
            return StalkerCategory(
                id: cat.id,
                title: cat.title,
                alias: cat.alias,
                censored: cat.censored,
                kind: .series
            )
        }
    }

    func normalizeCategories(_ raw: [StalkerCategory], kind: StalkerContentKind) -> [StalkerCategory] {
        var list = raw.filter { !$0.isAllCategory }
        let allItem = StalkerCategory(id: "*", title: "All", alias: "all", kind: kind)
        list.insert(allItem, at: 0)
        return list
    }

    func rebuildChannelIndex() {
        var grouped: [String: [StalkerChannel]] = ["*": allLiveChannels]
        var families: [String: [StalkerChannel]] = [:]
        for ch in allLiveChannels {
            grouped[ch.categoryID, default: []].append(ch)
            let key = ChannelFamilyGrouper.canonicalIdentity(for: ch.name).familyKey
            if !key.isEmpty {
                families[key, default: []].append(ch)
            }
        }
        channelsByCategory = grouped
        channelsByFamilyKey = families
        rebuildEPGDonorMap()
    }

    func rebuildEPGDonorMap() {
        let withEPG = Set(epgByChannel.compactMap { $0.value.isEmpty ? nil : $0.key })
        epgDonorByChannelID = EPGDonorResolver.buildDonorMap(channels: allLiveChannels, channelsWithEPG: withEPG)
    }

    /// O(1) program lookup: manual guide link first (user intent), then the channel's own
    /// listings, then an auto-matched sibling (quality variant or same channel in another language).
    func resolvedEPGPrograms(for channelID: String) -> [StalkerEPGProgram] {
        if let linkedID = activeCuration.channelOverrides[channelID]?.epgSourceChannelID,
           let linked = epgByChannel[linkedID], !linked.isEmpty {
            return linked
        }
        if let direct = epgByChannel[channelID], !direct.isEmpty {
            return direct
        }
        if let donorID = epgDonorByChannelID[channelID], let inherited = epgByChannel[donorID], !inherited.isEmpty {
            return inherited
        }
        return []
    }

    enum EPGSourceKind: Equatable {
        case manual(StalkerChannel?)
        case own
        case autoMatched(StalkerChannel?)
        case none
    }

    /// Where a channel's guide data comes from (for the Link Guide sheet and tooltips).
    func epgSource(for channel: StalkerChannel) -> EPGSourceKind {
        if let linkedID = activeCuration.channelOverrides[channel.id]?.epgSourceChannelID {
            return .manual(allLiveChannels.first(where: { $0.id == linkedID }))
        }
        if let direct = epgByChannel[channel.id], !direct.isEmpty { return .own }
        if let donorID = epgDonorByChannelID[channel.id] {
            return .autoMatched(allLiveChannels.first(where: { $0.id == donorID }))
        }
        return .none
    }

    /// Channels that carry their own listings, for the manual guide picker.
    var channelsWithOwnEPG: [StalkerChannel] {
        visibleLiveChannels.filter { !$0.isRadio && !(epgByChannel[$0.id] ?? []).isEmpty }
    }

    func linkEPG(for channel: StalkerChannel, to source: StalkerChannel?) {
        rememberChannelOverride(channelID: channel.id) { override in
            override.epgSourceChannelID = (source?.id == channel.id) ? nil : source?.id
        }
    }

    func rememberChannelOverride(
        channelID: String,
        mutate: (inout ChannelPlaybackOverride) -> Void
    ) {
        guard let portalID = activePortalID else { return }
        var cur = curationByPortal[portalID] ?? PortalCuration()
        var override = cur.channelOverrides[channelID] ?? ChannelPlaybackOverride()
        let before = override
        mutate(&override)
        guard override != before else { return }
        if override == ChannelPlaybackOverride() {
            cur.channelOverrides.removeValue(forKey: channelID)
        } else {
            cur.channelOverrides[channelID] = override
        }
        curationByPortal[portalID] = cur
        persistCuration()
    }

    static func subtitleMediaKey(for item: NowPlayingItem) -> String? {
        switch item {
        case .movie(let vod): return "mov:\(vod.id)"
        case .episode(let ep, _): return "ep:\(ep.id)"
        case .channel, .catchup: return nil
        }
    }

    func activeSubtitleMediaKey() -> String? {
        if let current = player.currentItem, let key = Self.subtitleMediaKey(for: current) {
            return key
        }
        if let vod = selectedVODForDetail, !vod.actsAsSeries {
            return "mov:\(vod.id)"
        }
        return nil
    }

    func attachAndPersistExternalSubtitle(from sourceURL: URL) async {
        if let key = activeSubtitleMediaKey(), let portalID = activePortalID {
            if let fileName = try? await store.persistSubtitleFile(from: sourceURL, mediaKey: key),
               let persistedURL = store.persistedSubtitleURL(fileName: fileName) {
                var cur = curationByPortal[portalID] ?? PortalCuration()
                cur.savedSubtitleFileNames[key] = fileName
                curationByPortal[portalID] = cur
                persistCuration()
                if player.currentItem != nil {
                    player.loadExternalSubtitle(url: persistedURL)
                }
                return
            }
        }
        if player.currentItem != nil {
            player.loadExternalSubtitle(url: sourceURL)
        }
    }

    func clearPersistedExternalSubtitle() {
        if let key = activeSubtitleMediaKey(), let portalID = activePortalID {
            var cur = curationByPortal[portalID] ?? PortalCuration()
            if cur.savedSubtitleFileNames.removeValue(forKey: key) != nil {
                curationByPortal[portalID] = cur
                persistCuration()
            }
        }
        player.clearExternalSubtitle()
    }

    func restorePersistedSubtitleIfAvailable(for item: NowPlayingItem) {
        guard let key = Self.subtitleMediaKey(for: item),
              let fileName = activeCuration.savedSubtitleFileNames[key],
              let url = store.persistedSubtitleURL(fileName: fileName) else {
            return
        }
        player.loadExternalSubtitle(url: url)
    }

    /// O(1) lookup for sibling quality variants (`4K / 1080p / HD / SD`) of a live channel,
    /// available even when channel-list grouping is toggled off.
    func siblingQualityVariants(for channel: StalkerChannel) -> [ChannelVariant] {
        let key = ChannelFamilyGrouper.canonicalIdentity(for: channel.name).familyKey
        guard !key.isEmpty, let rawMembers = channelsByFamilyKey[key], rawMembers.count > 1 else {
            return []
        }
        let cur = activeCuration
        let restricted = restrictedLiveCategoryIDs
        let visibleMembers = rawMembers.filter { ch in
            ch.id == channel.id
                || (!restricted.contains(ch.categoryID)
                    && !cur.hiddenCategoryIDs.contains(ch.categoryID)
                    && !cur.hiddenChannelIDs.contains(ch.id))
        }
        guard visibleMembers.count > 1 else { return [] }
        let now = Date()
        let rawHealth = activePortalID.flatMap { channelHealthByPortal[$0] } ?? [:]
        var healthMap: [String: ChannelHealthRecord] = [:]
        healthMap.reserveCapacity(visibleMembers.count)
        for member in visibleMembers {
            if let rec = rawHealth[member.id] {
                healthMap[member.id] = rec.freshened(at: now)
            }
        }
        return ChannelFamilyGrouper.group(
            visibleMembers,
            healthMap: healthMap,
            customNames: cur.customChannelNames
        ).first?.variants ?? []
    }

    /// Returns a strictly higher-tier non-offline sibling feed in the same channel family
    /// (e.g., recommending a `4K` or `1080p` feed when currently watching `HD` or `SD`).
    func bestSiblingUpgrade(for channel: StalkerChannel) -> ChannelVariant? {
        let variants = siblingQualityVariants(for: channel)
        guard variants.count > 1 else { return nil }
        let healthMap = activeHealthMap
        return ChannelFamilyGrouper.bestUpgradeVariant(
            for: channel,
            among: variants,
            healthMap: healthMap
        )
    }

    /// Returns upcoming programs for `channel`, falling back to a sibling quality feed in the same family
    /// if the provider only attached EPG entries to one variant (e.g. HD feed instead of 4K feed).
    func upcomingProgramsWithSiblingFallback(for channel: StalkerChannel, limit: Int = 5) -> [StalkerEPGProgram] {
        let direct = upcomingPrograms(for: channel.id, limit: limit)
        if !direct.isEmpty { return direct }
        for variant in siblingQualityVariants(for: channel) where variant.channel.id != channel.id {
            let siblingPrograms = upcomingPrograms(for: variant.channel.id, limit: limit)
            if !siblingPrograms.isEmpty { return siblingPrograms }
        }
        return []
    }

    // MARK: - Portable .prismtv Backup & Restore

    func exportBackupData(passphrase: String?) throws -> Data {
        var curRaw: [String: PortalCuration] = [:]
        for (id, v) in curationByPortal { curRaw[id.uuidString] = v }
        var bqRaw: [String: [CustomBouquet]] = [:]
        for (id, v) in bouquetsByPortal { bqRaw[id.uuidString] = v }
        var mvRaw: [String: [MultiViewPreset]] = [:]
        for (id, v) in multiViewPresetsByPortal { mvRaw[id.uuidString] = v }

        let bundle = PrismBackupBundle(
            portals: portals,
            favorites: favorites,
            curationByPortal: curRaw,
            bouquetsByPortal: bqRaw,
            multiViewPresetsByPortal: mvRaw,
            preferences: preferences
        )
        return try PrismBackupService.encode(bundle, passphrase: passphrase)
    }

    func importBackupData(_ data: Data, passphrase: String?, merge: Bool) async throws -> Int {
        let bundle = try PrismBackupService.decode(data, passphrase: passphrase)

        if merge {
            var existingPortals = portals
            for incoming in bundle.portals {
                if let idx = existingPortals.firstIndex(where: { $0.id == incoming.id }) {
                    existingPortals[idx] = incoming
                } else {
                    existingPortals.append(incoming)
                }
            }
            portals = existingPortals

            var favKeys = Set(favorites.map(\.itemKey))
            for fav in bundle.favorites where !favKeys.contains(fav.itemKey) {
                favorites.append(fav)
                favKeys.insert(fav.itemKey)
            }

            for (k, v) in bundle.curationByPortal {
                if let id = UUID(uuidString: k) {
                    var cur = curationByPortal[id] ?? PortalCuration()
                    cur.hiddenCategoryIDs.formUnion(v.hiddenCategoryIDs)
                    cur.hiddenChannelIDs.formUnion(v.hiddenChannelIDs)
                    for p in v.pinnedCategoryIDs where !cur.pinnedCategoryIDs.contains(p) {
                        cur.pinnedCategoryIDs.append(p)
                    }
                    for (chID, customName) in v.customChannelNames {
                        cur.customChannelNames[chID] = customName
                    }
                    curationByPortal[id] = cur
                }
            }

            for (k, incomingBouquets) in bundle.bouquetsByPortal {
                if let id = UUID(uuidString: k) {
                    var list = bouquetsByPortal[id] ?? []
                    for b in incomingBouquets where !list.contains(where: { $0.id == b.id }) {
                        list.append(b)
                    }
                    bouquetsByPortal[id] = list
                }
            }

            for (k, incomingPresets) in bundle.multiViewPresetsByPortal {
                if let id = UUID(uuidString: k) {
                    var list = multiViewPresetsByPortal[id] ?? []
                    for p in incomingPresets where !list.contains(where: { $0.id == p.id }) {
                        list.append(p)
                    }
                    multiViewPresetsByPortal[id] = list
                }
            }
        } else {
            portals = bundle.portals
            favorites = bundle.favorites
            var curMap: [UUID: PortalCuration] = [:]
            for (k, v) in bundle.curationByPortal {
                if let id = UUID(uuidString: k) { curMap[id] = v }
            }
            curationByPortal = curMap

            var bqMap: [UUID: [CustomBouquet]] = [:]
            for (k, v) in bundle.bouquetsByPortal {
                if let id = UUID(uuidString: k) { bqMap[id] = v }
            }
            bouquetsByPortal = bqMap

            var mvMap: [UUID: [MultiViewPreset]] = [:]
            for (k, v) in bundle.multiViewPresetsByPortal {
                if let id = UUID(uuidString: k) { mvMap[id] = v }
            }
            multiViewPresetsByPortal = mvMap
            preferences = bundle.preferences
        }

        let pid = preferences.activeProfileID
        try? await store.savePortals(portals)
        try? await store.saveFavorites(favorites, profileID: pid)
        try? await store.saveCuration(curationByPortal, profileID: pid)
        try? await store.saveBouquets(bouquetsByPortal, profileID: pid)
        try? await store.saveMultiViewPresets(multiViewPresetsByPortal, profileID: pid)
        try? await store.savePreferences(preferences)
        scheduleAutoSyncMirror()

        if activePortalID == nil, let firstID = portals.first?.id {
            await connectToPortal(id: firstID)
        }
        return bundle.portals.count
    }

    // MARK: - Parental Controls

    var isParentalGateActive: Bool {
        activeProfile.enforceKidsSafeFilter || (preferences.parentalLockEnabled && !isParentalUnlockedForSession)
    }

    func isRestrictedCategory(_ category: StalkerCategory) -> Bool {
        if category.censored { return true }
        let up = category.title.uppercased()
        return up.contains("XXX") || up.contains("ADULT") || up.contains("18+") || up.contains("PORN")
    }

    var restrictedLiveCategoryIDs: Set<String> {
        guard isParentalGateActive else { return [] }
        return Set(liveCategories.filter { isRestrictedCategory($0) }.map(\.id))
    }

    func unlockParental(pin: String) -> Bool {
        let entered = pin.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !entered.isEmpty else { return false }
        let expected = preferences.parentalPIN.nilIfBlank
            ?? activePortal?.accountInfo?.parentalPassword?.nilIfBlank
            ?? "0000"
        if entered == expected {
            isParentalUnlockedForSession = true
            return true
        }
        return false
    }

    func lockParental() {
        isParentalUnlockedForSession = false
        if restrictedLiveCategoryIDs.contains(selectedLiveCategoryID) {
            selectedLiveCategoryID = "*"
        }
    }

    func curatedCategories(from list: [StalkerCategory], includeHidden: Bool) -> [StalkerCategory] {
        let cur = activeCuration
        let gateActive = isParentalGateActive
        let visible = list.filter { cat in
            if gateActive && isRestrictedCategory(cat) { return false }
            if !includeHidden && cur.hiddenCategoryIDs.contains(cat.id) { return false }
            return true
        }
        let pinnedRank = Dictionary(uniqueKeysWithValues: cur.pinnedCategoryIDs.enumerated().map { ($1, $0) })
        return visible.sorted { lhs, rhs in
            let lPin = pinnedRank[lhs.id]
            let rPin = pinnedRank[rhs.id]
            switch (lPin, rPin) {
            case let (l?, r?): return l < r
            case (_?, nil): return true
            case (nil, _?): return false
            case (nil, nil): return false
            }
        }
    }

    var visibleLiveChannels: [StalkerChannel] {
        let cur = activeCuration
        let restricted = restrictedLiveCategoryIDs
        if cur.hiddenCategoryIDs.isEmpty && cur.hiddenChannelIDs.isEmpty && restricted.isEmpty {
            return allLiveChannels
        }
        return allLiveChannels.filter {
            !restricted.contains($0.categoryID)
                && !cur.hiddenCategoryIDs.contains($0.categoryID)
                && !cur.hiddenChannelIDs.contains($0.id)
        }
    }

}
