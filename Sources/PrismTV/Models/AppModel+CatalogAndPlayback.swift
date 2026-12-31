import AetherEngine
import AppKit
import Foundation
import StalkerKit

extension AppModel {
    // MARK: - Cross-Portal Unified Search Index

    func searchAllPortals(
        query: String,
        includeInactivePortals: Bool = true
    ) -> (
        channels: [(portal: StalkerPortal, channel: StalkerChannel, programTitle: String?)],
        epg: [(portal: StalkerPortal, channel: StalkerChannel, program: StalkerEPGProgram)]
    ) {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return ([], []) }

        var rankedChannels: [(portal: StalkerPortal, channel: StalkerChannel, programTitle: String?, isActive: Bool)] = []
        var scoredEPG: [(portal: StalkerPortal, channel: StalkerChannel, program: StalkerEPGProgram, rank: Int)] = []
        let now = Date()
        let earliestEPGEnd = now.addingTimeInterval(-24 * 3600)

        let orderedPortals = portals.sorted { lhs, rhs in
            if lhs.id == activePortalID { return true }
            if rhs.id == activePortalID { return false }
            return lhs.displayName < rhs.displayName
        }

        for portal in orderedPortals {
            let isActive = (portal.id == activePortalID)
            if !isActive && !includeInactivePortals { continue }

            let channels = isActive ? visibleLiveChannels : (cachedCatalogsByPortal[portal.id]?.liveChannels ?? [])
            let epgMap = isActive ? epgByChannel : (cachedEPGByPortal[portal.id] ?? [:])
            let favIDs = Set(
                favorites
                    .filter { $0.portalID == portal.id && $0.kind == .liveTV }
                    .compactMap { $0.channel?.id }
            )
            let healthMap = (channelHealthByPortal[portal.id] ?? [:]).mapValues { $0.freshened(at: now) }

            let currentProgTitle: (String) -> String? = { chID in
                if isActive {
                    return self.currentProgram(for: chID, at: now)?.title
                }
                return epgMap[chID]?.first(where: { $0.isLive(at: now) })?.title
            }

            let matched = CatalogSearchRanker.rankChannels(
                channels,
                query: q,
                displayNameForChannel: { isActive ? self.displayName(for: $0) : $0.name },
                currentProgramTitleForChannel: currentProgTitle,
                favoriteChannelIDs: favIDs,
                healthMap: healthMap,
                limit: 24
            )
            for ch in matched {
                rankedChannels.append((portal, ch, currentProgTitle(ch.id), isActive))
            }

            // Skip expensive full EPG scan on 1-char queries; match titles first, descriptions only as fallback.
            if q.count >= 2 && scoredEPG.count < 48 {
                let channelLookup = Dictionary(uniqueKeysWithValues: channels.map { ($0.id, $0) })
                var liveOrUpcomingTitleHits = 0
                var descriptionCandidates: [(StalkerChannel, StalkerEPGProgram, Int)] = []

                for (chID, programs) in epgMap {
                    guard let ch = channelLookup[chID] else { continue }
                    for prog in programs where prog.endTime > earliestEPGEnd {
                        let isLive = prog.isLive(at: now)
                        let isUpcoming = prog.startTime >= now
                        guard isLive || isUpcoming || ch.supportsCatchup else { continue }
                        let rank = isLive ? 0 : (isUpcoming ? 1 : 2)

                        if prog.title.range(of: q, options: .caseInsensitive) != nil {
                            scoredEPG.append((portal, ch, prog, rank))
                            if rank <= 1 { liveOrUpcomingTitleHits += 1 }
                            if scoredEPG.count >= 72 { break }
                        } else if q.count >= 4 && liveOrUpcomingTitleHits < 20 && descriptionCandidates.count < 24,
                                  prog.description.range(of: q, options: .caseInsensitive) != nil {
                            descriptionCandidates.append((ch, prog, rank))
                        }
                    }
                    if scoredEPG.count >= 72 { break }
                }

                if liveOrUpcomingTitleHits < 20 && !descriptionCandidates.isEmpty {
                    let needed = 24 - liveOrUpcomingTitleHits
                    for (ch, prog, rank) in descriptionCandidates.prefix(max(0, needed)) {
                        scoredEPG.append((portal, ch, prog, rank))
                    }
                }
            }
        }

        let channelHits = Array(rankedChannels.prefix(24)).map { ($0.portal, $0.channel, $0.programTitle) }

        scoredEPG.sort { lhs, rhs in
            if lhs.rank != rhs.rank { return lhs.rank < rhs.rank }
            if lhs.rank == 2 { return lhs.program.startTime > rhs.program.startTime }
            return lhs.program.startTime < rhs.program.startTime
        }
        let epgHits = Array(scoredEPG.prefix(24)).map { ($0.portal, $0.channel, $0.program) }
        return (channelHits, epgHits)
    }

    func playChannelFromPortal(portalID: UUID, channel: StalkerChannel, catchupProgram: StalkerEPGProgram? = nil) {
        Task { @MainActor in
            if activePortalID != portalID {
                await connectToPortal(id: portalID)
            }
            let target = allLiveChannels.first(where: { $0.id == channel.id }) ?? channel
            if let prog = catchupProgram {
                playCatchup(program: prog, channel: target)
            } else {
                selectedSection = target.isRadio ? .radio : .liveTV
                playChannel(target)
            }
        }
    }

    // MARK: - Filtered Live Channels & EPG

    /// The playing channel's own category for the in-player zapper, honoring parental
    /// restrictions and hidden channels/groups. Returns nil when the group is restricted/hidden.
    func zapperGroup(for channel: StalkerChannel) -> (title: String, channels: [StalkerChannel])? {
        let catID = channel.categoryID
        guard !catID.isEmpty, catID != "*" else { return nil }
        let cur = activeCuration
        guard !restrictedLiveCategoryIDs.contains(catID), !cur.hiddenCategoryIDs.contains(catID) else { return nil }
        let members = (channelsByCategory[catID] ?? []).filter { ch in
            !ch.isRadio && (ch.id == channel.id || !cur.hiddenChannelIDs.contains(ch.id))
        }
        guard !members.isEmpty else { return nil }
        let title = liveCategories.first(where: { $0.id == catID })?.title ?? "Current Group"
        return (title, members)
    }

    func currentLiveListCacheKey(query: String) -> LiveListCacheKey {
        // Register O(1) @Observable reads so SwiftUI re-evaluates whenever underlying collections mutate.
        _ = allLiveChannels.count
        _ = curationByPortal.count
        _ = channelHealthByPortal.count
        _ = favorites.count
        _ = bouquetsByPortal.count
        if !query.isEmpty {
            _ = epgByChannel.count
        }
        let parentalLocked = preferences.parentalLockEnabled && !isParentalUnlockedForSession
        return LiveListCacheKey(
            liveRevision: liveListRevision,
            epgRevision: query.isEmpty ? 0 : epgRevision,
            activePortalID: activePortalID,
            selectedCategoryID: selectedLiveCategoryID,
            hideOffline: hideOfflineChannels,
            onlyHDAnd4K: preferences.onlyHDAnd4KChannels,
            parentalLocked: parentalLocked,
            searchQuery: query,
            sort: liveChannelSort
        )
    }

    var filteredLiveChannels: [StalkerChannel] {
        let query = debouncedSearchText
        let key = currentLiveListCacheKey(query: query)
        if cachedFilteredLiveKey == key {
            return cachedFilteredLiveChannels
        }

        let cur = activeCuration
        let restricted = restrictedLiveCategoryIDs
        let isBouquet = selectedBouquetID() != nil
        let base: [StalkerChannel]
        if selectedLiveCategoryID == "__favorites__" {
            let favIDs = Set(favorites.filter { $0.portalID == activePortalID && $0.kind == .liveTV }.compactMap { $0.channel?.id })
            base = visibleLiveChannels.filter { favIDs.contains($0.id) }
        } else if let bouquetID = selectedBouquetID(),
                  let bouquet = activeBouquets.first(where: { $0.id == bouquetID }) {
            let lookup = Dictionary(uniqueKeysWithValues: visibleLiveChannels.map { ($0.id, $0) })
            base = bouquet.channelIDs.compactMap { lookup[$0] }
        } else if selectedLiveCategoryID == "*" {
            base = visibleLiveChannels
        } else {
            if restricted.contains(selectedLiveCategoryID) {
                base = []
            } else {
                let group = channelsByCategory[selectedLiveCategoryID] ?? []
                base = cur.hiddenChannelIDs.isEmpty ? group : group.filter { !cur.hiddenChannelIDs.contains($0.id) }
            }
        }

        var list = base
        if hideOfflineChannels {
            list = list.filter { healthRecord(for: $0.id)?.status != .offline }
        }
        if preferences.onlyHDAnd4KChannels {
            list = list.filter { ch in
                ChannelFamilyGrouper.detectTier(for: ch, health: healthRecord(for: ch.id)) >= .hd720
            }
        }

        if !query.isEmpty {
            let now = Date()
            list = list.filter { ch in
                displayName(for: ch).localizedCaseInsensitiveContains(query)
                    || ch.name.localizedCaseInsensitiveContains(query)
                    || String(ch.number).contains(query)
                    || (currentProgram(for: ch.id, at: now)?.title.localizedCaseInsensitiveContains(query) ?? false)
            }
        }

        let result: [StalkerChannel]
        switch liveChannelSort {
        case .channelNumber:
            result = isBouquet ? list : list
        case .bestQuality:
            result = list.sorted { lhs, rhs in
                let lh = healthRecord(for: lhs.id)
                let rh = healthRecord(for: rhs.id)
                let lOffline = lh?.status == .offline
                let rOffline = rh?.status == .offline
                if lOffline != rOffline { return !lOffline }

                let lt = ChannelFamilyGrouper.detectTier(for: lhs, health: lh)
                let rt = ChannelFamilyGrouper.detectTier(for: rhs, health: rh)
                if lt != rt { return lt > rt }

                let lr = lh?.qualityRank ?? 0
                let rr = rh?.qualityRank ?? 0
                if lr != rr { return lr > rr }
                if lhs.streamServerCount != rhs.streamServerCount {
                    return lhs.streamServerCount > rhs.streamServerCount
                }
                return lhs.number < rhs.number
            }
        case .lowestLatency:
            result = list.sorted { lhs, rhs in
                let lh = healthRecord(for: lhs.id)
                let rh = healthRecord(for: rhs.id)
                let lOffline = lh?.status == .offline
                let rOffline = rh?.status == .offline
                if lOffline != rOffline { return !lOffline }
                let lMs = lh?.latencyMs ?? Int.max
                let rMs = rh?.latencyMs ?? Int.max
                if lMs != rMs { return lMs < rMs }
                return lhs.number < rhs.number
            }
        case .alphabetical:
            result = list.sorted {
                displayName(for: $0).localizedCaseInsensitiveCompare(displayName(for: $1)) == .orderedAscending
            }
        }

        cachedFilteredLiveKey = key
        cachedFilteredLiveChannels = result
        return result
    }

    var groupedFilteredLiveChannels: [ChannelFamilyGroup] {
        let query = debouncedSearchText
        let key = currentLiveListCacheKey(query: query)
        if cachedGroupedLiveKey == key {
            return cachedGroupedLiveChannels
        }
        let healthMap = activeHealthMap
        let grouped = ChannelFamilyGrouper.group(
            filteredLiveChannels,
            healthMap: healthMap,
            customNames: activeCuration.customChannelNames
        )
        cachedGroupedLiveKey = key
        cachedGroupedLiveChannels = grouped
        return grouped
    }

    func loadBulkEPG(force: Bool = true) async {
        guard let coordinator = activeCoordinator, let portalID = activePortalID else { return }
        if !force,
           !epgByChannel.isEmpty,
           let cachedAt = lastEPGCachedAtByPortal[portalID],
           Date().timeIntervalSince(cachedAt) < Self.epgFreshnessInterval {
            return
        }
        isLoadingEPG = true
        defer { isLoadingEPG = false }
        let snapshotChannels = allLiveChannels
        let existingEPG = epgByChannel
        let bulk = await coordinator.fetchBulkEPG(channels: snapshotChannels)
        if !bulk.isEmpty {
            let (merged, donors) = await Task.detached(priority: .utility) {
                let mergedMap = IPTVProviderCoordinator.mergeEPGMaps(primary: bulk, supplemental: existingEPG)
                let withEPG = Set(mergedMap.compactMap { $0.value.isEmpty ? nil : $0.key })
                let donorMap = EPGDonorResolver.buildDonorMap(channels: snapshotChannels, channelsWithEPG: withEPG)
                return (mergedMap, donorMap)
            }.value

            epgByChannel = merged
            cachedEPGByPortal[portalID] = merged
            epgDonorByChannelID = donors
            let cachedAt = Date()
            lastEPGCachedAtByPortal[portalID] = cachedAt
            let cache = CachedPortalEPG(
                portalID: portalID,
                programsByChannel: merged,
                cachedAt: cachedAt
            )
            Task { try? await self.store.saveEPGCache(cache) }
        }
        await refreshDebugLogs()
    }

    func searchEPGPrograms(
        query: String,
        limit: Int = 40
    ) -> [(channel: StalkerChannel, program: StalkerEPGProgram)] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return [] }

        let channelByID = Dictionary(uniqueKeysWithValues: visibleLiveChannels.map { ($0.id, $0) })
        let now = Date()
        var matches: [(channel: StalkerChannel, program: StalkerEPGProgram, rank: Int)] = []

        for (chID, programs) in epgByChannel {
            guard let ch = channelByID[chID] else { continue }
            for prog in programs {
                let titleMatch = prog.title.localizedCaseInsensitiveContains(q)
                let descMatch = !titleMatch && prog.description.localizedCaseInsensitiveContains(q)
                let catMatch = !titleMatch && !descMatch && prog.category.localizedCaseInsensitiveContains(q)
                guard titleMatch || descMatch || catMatch else { continue }

                let rank: Int
                if prog.isLive(at: now) {
                    rank = 0
                } else if prog.startTime >= now {
                    rank = 1
                } else if ch.supportsCatchup {
                    rank = 2
                } else {
                    rank = 3
                }
                matches.append((ch, prog, rank))
            }
        }

        matches.sort { lhs, rhs in
            if lhs.rank != rhs.rank { return lhs.rank < rhs.rank }
            if lhs.rank == 2 || lhs.rank == 3 {
                return lhs.program.startTime > rhs.program.startTime
            }
            if lhs.program.startTime != rhs.program.startTime {
                return lhs.program.startTime < rhs.program.startTime
            }
            return lhs.channel.number < rhs.channel.number
        }
        return matches.prefix(limit).map { ($0.channel, $0.program) }
    }

    func ensureShortEPGIfNeeded(for channelID: String) async {
        guard let coordinator = activeCoordinator else { return }
        if currentProgram(for: channelID) != nil { return }
        guard !shortEPGRequestedIDs.contains(channelID) else { return }
        shortEPGRequestedIDs.insert(channelID)

        let shortList = await coordinator.fetchShortEPG(channelID: channelID, size: 10)
        if !shortList.isEmpty {
            let existing = epgByChannel[channelID] ?? []
            var mergedByID: [String: StalkerEPGProgram] = [:]
            for prog in existing { mergedByID[prog.id] = prog }
            for prog in shortList { mergedByID[prog.id] = prog }
            epgByChannel[channelID] = mergedByID.values.sorted { $0.startTime < $1.startTime }
            // Incremental: this channel now has its own listings; lend them to family members still empty.
            epgDonorByChannelID.removeValue(forKey: channelID)
            if let ch = allLiveChannels.first(where: { $0.id == channelID }) {
                let key = ChannelFamilyGrouper.canonicalIdentity(for: ch.name).familyKey
                for member in channelsByFamilyKey[key] ?? [] where member.id != channelID
                    && (epgByChannel[member.id] ?? []).isEmpty && epgDonorByChannelID[member.id] == nil {
                    epgDonorByChannelID[member.id] = channelID
                }
            }
        }
    }

    func currentProgram(for channelID: String, at date: Date = Date()) -> StalkerEPGProgram? {
        EPGProgramIndex.currentProgram(in: resolvedEPGPrograms(for: channelID), at: date)
    }

    func upcomingPrograms(for channelID: String, at date: Date = Date(), limit: Int = 5) -> [StalkerEPGProgram] {
        EPGProgramIndex.upcomingPrograms(in: resolvedEPGPrograms(for: channelID), at: date, limit: limit)
    }

    // MARK: - Movies, Series & Radio Loading

    func loadVOD(reset: Bool = false) async {
        guard let coordinator = activeCoordinator else { return }
        let query = selectedSection == .movies
            ? debouncedRemoteSearchText
            : ""
        let cacheKey: VODPageCacheKey? = activePortalID.map {
            VODPageCacheKey(
                portalID: $0,
                kind: .movies,
                categoryID: selectedVODCategoryID,
                sortOrder: vodSortOrder,
                search: query
            )
        }

        if reset {
            vodLoadGeneration &+= 1
            let generation = vodLoadGeneration
            vodLookaheadTask?.cancel()
            vodLookaheadTask = nil
            isLoadingMoreVOD = false

            if let cacheKey, let cached = vodPageCache.get(cacheKey) {
                vodItems = cached.items
                vodPage = cached.page
                vodHasMore = cached.hasMore
                isLoadingVOD = false
                return
            }

            isLoadingVOD = true
            let categoryID = selectedVODCategoryID
            let sortOrder = vodSortOrder
            do {
                let page = try await coordinator.fetchVODItems(
                    categoryID: categoryID,
                    page: 1,
                    sortBy: sortOrder,
                    search: query.isEmpty ? nil : query
                )
                guard generation == vodLoadGeneration else { return }
                vodItems = page.items
                vodPage = page.page
                vodHasMore = page.hasMore
                isLoadingVOD = false
                if let cacheKey {
                    vodPageCache.set(
                        VODPageSnapshot(items: vodItems, page: vodPage, hasMore: vodHasMore),
                        for: cacheKey
                    )
                }
                if page.hasMore {
                    scheduleVODLookahead(
                        coordinator: coordinator,
                        categoryID: categoryID,
                        sortOrder: sortOrder,
                        query: query,
                        cacheKey: cacheKey,
                        generation: generation,
                        additionalPages: 2
                    )
                }
            } catch {
                guard generation == vodLoadGeneration else { return }
                isLoadingVOD = false
                statusBannerError = error.localizedDescription
            }
            await refreshDebugLogs()
        } else {
            guard !isLoadingVOD, !isLoadingMoreVOD, vodHasMore else { return }
            let generation = vodLoadGeneration
            isLoadingMoreVOD = true
            defer {
                if generation == vodLoadGeneration {
                    isLoadingMoreVOD = false
                }
            }

            let targetPage = vodPage + 1
            do {
                let page = try await coordinator.fetchVODItems(
                    categoryID: selectedVODCategoryID,
                    page: targetPage,
                    sortBy: vodSortOrder,
                    search: query.isEmpty ? nil : query
                )
                guard generation == vodLoadGeneration else { return }
                let existingIDs = Set(vodItems.map(\.id))
                let fresh = page.items.filter { !existingIDs.contains($0.id) }
                if !fresh.isEmpty {
                    vodItems.append(contentsOf: fresh)
                }
                vodPage = page.page
                vodHasMore = page.hasMore && !fresh.isEmpty
                if let cacheKey {
                    vodPageCache.set(
                        VODPageSnapshot(items: vodItems, page: vodPage, hasMore: vodHasMore),
                        for: cacheKey
                    )
                }
            } catch {
                guard generation == vodLoadGeneration else { return }
                statusBannerError = error.localizedDescription
                await refreshDebugLogs()
            }
        }
    }

    func scheduleVODLookahead(
        coordinator: IPTVProviderCoordinator,
        categoryID: String,
        sortOrder: StalkerSortOrder,
        query: String,
        cacheKey: VODPageCacheKey?,
        generation: Int,
        additionalPages: Int
    ) {
        vodLookaheadTask?.cancel()
        vodLookaheadTask = Task { @MainActor [weak self] in
            guard let self else { return }
            for _ in 0..<additionalPages {
                guard !Task.isCancelled,
                      generation == self.vodLoadGeneration,
                      self.vodHasMore,
                      !self.isLoadingVOD else {
                    return
                }
                // If manual pagination already started, let it finish instead of colliding.
                if self.isLoadingMoreVOD { return }
                self.isLoadingMoreVOD = true
                let nextPage = self.vodPage + 1
                let result = try? await coordinator.fetchVODItems(
                    categoryID: categoryID,
                    page: nextPage,
                    sortBy: sortOrder,
                    search: query.isEmpty ? nil : query
                )
                guard !Task.isCancelled, generation == self.vodLoadGeneration else {
                    if generation == self.vodLoadGeneration {
                        self.isLoadingMoreVOD = false
                    }
                    return
                }
                self.isLoadingMoreVOD = false
                guard let page = result else { return }
                let existingIDs = Set(self.vodItems.map(\.id))
                let fresh = page.items.filter { !existingIDs.contains($0.id) }
                if !fresh.isEmpty {
                    self.vodItems.append(contentsOf: fresh)
                }
                self.vodPage = page.page
                self.vodHasMore = page.hasMore && !fresh.isEmpty
                if let cacheKey {
                    self.vodPageCache.set(
                        VODPageSnapshot(items: self.vodItems, page: self.vodPage, hasMore: self.vodHasMore),
                        for: cacheKey
                    )
                }
                if !self.vodHasMore { return }
            }
        }
    }

    func loadSeries(reset: Bool = false) async {
        guard let coordinator = activeCoordinator else { return }
        let query = selectedSection == .series
            ? debouncedRemoteSearchText
            : ""
        let cacheKey: VODPageCacheKey? = activePortalID.map {
            VODPageCacheKey(
                portalID: $0,
                kind: .series,
                categoryID: selectedSeriesCategoryID,
                sortOrder: seriesSortOrder,
                search: query
            )
        }

        if reset {
            seriesLoadGeneration &+= 1
            let generation = seriesLoadGeneration
            seriesLookaheadTask?.cancel()
            seriesLookaheadTask = nil
            isLoadingMoreSeries = false

            if let cacheKey, let cached = vodPageCache.get(cacheKey) {
                seriesItems = cached.items
                seriesPage = cached.page
                seriesHasMore = cached.hasMore
                isLoadingSeries = false
                return
            }

            isLoadingSeries = true
            let categoryID = selectedSeriesCategoryID
            let sortOrder = seriesSortOrder
            let vodBacked = usesVODBackedSeries
            do {
                let page = try await coordinator.fetchSeriesItems(
                    categoryID: categoryID,
                    page: 1,
                    sortBy: sortOrder,
                    search: query.isEmpty ? nil : query,
                    usesVODBackedSeries: vodBacked
                )
                guard generation == seriesLoadGeneration else { return }
                seriesItems = page.items
                seriesPage = page.page
                seriesHasMore = page.hasMore
                isLoadingSeries = false
                if let cacheKey {
                    vodPageCache.set(
                        VODPageSnapshot(items: seriesItems, page: seriesPage, hasMore: seriesHasMore),
                        for: cacheKey
                    )
                }
                if page.hasMore {
                    scheduleSeriesLookahead(
                        coordinator: coordinator,
                        categoryID: categoryID,
                        sortOrder: sortOrder,
                        query: query,
                        vodBacked: vodBacked,
                        cacheKey: cacheKey,
                        generation: generation,
                        additionalPages: 2
                    )
                }
            } catch {
                guard generation == seriesLoadGeneration else { return }
                isLoadingSeries = false
                statusBannerError = error.localizedDescription
            }
            await refreshDebugLogs()
        } else {
            guard !isLoadingSeries, !isLoadingMoreSeries, seriesHasMore else { return }
            let generation = seriesLoadGeneration
            isLoadingMoreSeries = true
            defer {
                if generation == seriesLoadGeneration {
                    isLoadingMoreSeries = false
                }
            }

            let targetPage = seriesPage + 1
            do {
                let page = try await coordinator.fetchSeriesItems(
                    categoryID: selectedSeriesCategoryID,
                    page: targetPage,
                    sortBy: seriesSortOrder,
                    search: query.isEmpty ? nil : query,
                    usesVODBackedSeries: usesVODBackedSeries
                )
                guard generation == seriesLoadGeneration else { return }
                let existingIDs = Set(seriesItems.map(\.id))
                let fresh = page.items.filter { !existingIDs.contains($0.id) }
                if !fresh.isEmpty {
                    seriesItems.append(contentsOf: fresh)
                }
                seriesPage = page.page
                seriesHasMore = page.hasMore && !fresh.isEmpty
                if let cacheKey {
                    vodPageCache.set(
                        VODPageSnapshot(items: seriesItems, page: seriesPage, hasMore: seriesHasMore),
                        for: cacheKey
                    )
                }
            } catch {
                guard generation == seriesLoadGeneration else { return }
                statusBannerError = error.localizedDescription
                await refreshDebugLogs()
            }
        }
    }

    func scheduleSeriesLookahead(
        coordinator: IPTVProviderCoordinator,
        categoryID: String,
        sortOrder: StalkerSortOrder,
        query: String,
        vodBacked: Bool,
        cacheKey: VODPageCacheKey?,
        generation: Int,
        additionalPages: Int
    ) {
        seriesLookaheadTask?.cancel()
        seriesLookaheadTask = Task { @MainActor [weak self] in
            guard let self else { return }
            for _ in 0..<additionalPages {
                guard !Task.isCancelled,
                      generation == self.seriesLoadGeneration,
                      self.seriesHasMore,
                      !self.isLoadingSeries else {
                    return
                }
                if self.isLoadingMoreSeries { return }
                self.isLoadingMoreSeries = true
                let nextPage = self.seriesPage + 1
                let result = try? await coordinator.fetchSeriesItems(
                    categoryID: categoryID,
                    page: nextPage,
                    sortBy: sortOrder,
                    search: query.isEmpty ? nil : query,
                    usesVODBackedSeries: vodBacked
                )
                guard !Task.isCancelled, generation == self.seriesLoadGeneration else {
                    if generation == self.seriesLoadGeneration {
                        self.isLoadingMoreSeries = false
                    }
                    return
                }
                self.isLoadingMoreSeries = false
                guard let page = result else { return }
                let existingIDs = Set(self.seriesItems.map(\.id))
                let fresh = page.items.filter { !existingIDs.contains($0.id) }
                if !fresh.isEmpty {
                    self.seriesItems.append(contentsOf: fresh)
                }
                self.seriesPage = page.page
                self.seriesHasMore = page.hasMore && !fresh.isEmpty
                if let cacheKey {
                    self.vodPageCache.set(
                        VODPageSnapshot(items: self.seriesItems, page: self.seriesPage, hasMore: self.seriesHasMore),
                        for: cacheKey
                    )
                }
                if !self.seriesHasMore { return }
            }
        }
    }

    func loadVODDetail(for item: StalkerVODItem) async -> StalkerVODItem {
        guard let coordinator = activeCoordinator else { return item }
        return await coordinator.fetchVODDetail(for: item)
    }

    func enrichVODWithTMDB(_ item: StalkerVODItem) async -> TMDBMetadata? {
        if let key = preferences.tmdbAPIKey.nilIfBlank,
           let tmdb = await tmdbService.lookup(
               title: item.name,
               year: item.year,
               isSeries: item.actsAsSeries,
               apiKeyOrToken: key
           ) {
            return tmdb
        }
        // Zero-API-key fallback via IMDb public suggestion lookup (high-res poster, year, cast).
        let matches = await onlineSubtitleService.resolveIMDbMatches(
            query: item.name,
            year: item.year,
            preferSeries: item.actsAsSeries
        )
        guard let best = matches.first else { return nil }
        return TMDBMetadata(
            tmdbID: 0,
            title: best.title,
            overview: nil,
            posterURL: best.posterURL,
            backdropURL: best.posterURL,
            rating: nil,
            year: best.year,
            genres: nil,
            director: nil,
            cast: best.stars,
            trailerURL: nil
        )
    }

    func assignToMultiView(channel: StalkerChannel, slotIndex: Int?, switchToSection: Bool = false) {
        guard let coordinator = activeCoordinator else { return }
        if player.currentItem != nil {
            player.stop()
        }
        if switchToSection {
            selectedSection = .multiView
        }
        multiView.assignChannel(channel, toSlot: slotIndex, coordinator: coordinator)
    }

    func loadVODFiles(for item: StalkerVODItem) async -> [StalkerMediaFile] {
        guard let coordinator = activeCoordinator else { return [] }
        return await coordinator.fetchVODFiles(for: item)
    }

    func loadSeasons(for item: StalkerVODItem) async throws -> [StalkerSeason] {
        guard let coordinator = activeCoordinator else {
            throw StalkerError.endpointNotFound("No active portal session.")
        }
        return try await coordinator.fetchSeasons(for: item)
    }

    func loadEpisodes(for season: StalkerSeason, item: StalkerVODItem) async throws -> [StalkerEpisode] {
        guard let coordinator = activeCoordinator else {
            throw StalkerError.endpointNotFound("No active portal session.")
        }
        return try await coordinator.fetchEpisodes(for: season, item: item)
    }

    func loadRadio(reset: Bool = true) async {
        guard let coordinator = activeCoordinator else { return }
        if isLoadingRadio { return }
        isLoadingRadio = true
        defer { isLoadingRadio = false }

        let targetPage = reset ? 1 : (radioPage + 1)
        let query = selectedSection == .radio ? debouncedRemoteSearchText.nilIfBlank : nil
        let page = await coordinator.fetchRadioChannels(page: targetPage, search: query)
        if reset {
            radioChannels = page.items
        } else {
            let existing = Set(radioChannels.map(\.id))
            radioChannels.append(contentsOf: page.items.filter { !existing.contains($0.id) })
        }
        radioPage = page.page
        radioTotalItems = max(page.totalItems, radioChannels.count)
        radioHasMore = page.hasMore
        await refreshDebugLogs()
    }

    func currentCoordinator() -> IPTVProviderCoordinator? {
        activeCoordinator
    }

    // MARK: - Catch-Up Archive & Global Search

    func loadArchiveSchedule(for channel: StalkerChannel, date: Date) async -> [StalkerEPGProgram] {
        if let coordinator = activeCoordinator {
            let remote = await coordinator.fetchArchiveSchedule(for: channel, date: date)
            if !remote.isEmpty {
                // Merge into epgByChannel so the TV Guide timeline immediately reflects past programs too.
                let existing = epgByChannel[channel.id] ?? []
                var merged: [String: StalkerEPGProgram] = [:]
                for p in existing { merged[p.id] = p }
                for p in remote { merged[p.id] = p }
                epgByChannel[channel.id] = merged.values.sorted { $0.startTime < $1.startTime }
                return remote
            }
        }
        let cal = Calendar.current
        return (epgByChannel[channel.id] ?? []).filter { cal.isDate($0.startTime, inSameDayAs: date) }
    }

    func playCatchup(program: StalkerEPGProgram, channel: StalkerChannel) {
        guard let coordinator = activeCoordinator, let portal = activePortal else { return }
        if multiView.hasActiveStreams { multiView.stopAll() }
        let item = NowPlayingItem.catchup(program, channel: channel)
        let prefs = preferences
        player.isTheatreMode = true
        Task {
            await player.play(item: item, preferences: prefs) {
                try await CatchupResolver.resolveCatchup(
                    channel: channel,
                    program: program,
                    portal: portal,
                    coordinator: coordinator
                )
            }
        }
    }

    func searchCatalogVOD(query: String, kind: StalkerContentKind) async -> [StalkerVODItem] {
        guard let coordinator = activeCoordinator else { return [] }
        do {
            if kind == .movies {
                let page = try await coordinator.fetchVODItems(categoryID: "*", page: 1, sortBy: .added, search: query)
                return page.items.filter { !$0.actsAsSeries }
            } else {
                let catID = usesVODBackedSeries ? "*" : "*"
                let page = try await coordinator.fetchSeriesItems(
                    categoryID: catID,
                    page: 1,
                    sortBy: .added,
                    search: query,
                    usesVODBackedSeries: usesVODBackedSeries
                )
                return usesVODBackedSeries ? page.items.filter { $0.actsAsSeries } : page.items
            }
        } catch {
            return []
        }
    }

    // MARK: - Playback Triggers

    func playChannel(
        _ channel: StalkerChannel,
        serverIndex: Int? = nil
    ) {
        guard let coordinator = activeCoordinator else { return }
        if multiView.hasActiveStreams { multiView.stopAll() }
        if case .channel(let current) = player.currentItem, current.id != channel.id {
            previousLiveChannel = current
        }

        let override = activeCuration.channelOverrides[channel.id]
        let maxServerIdx = max(0, channel.streamServerCount - 1)
        let resolvedServerIndex = min(max(serverIndex ?? override?.preferredServerIndex ?? 0, 0), maxServerIdx)
        let rememberedAspect = override?.aspectModeRaw.flatMap(VideoAspectMode.init(rawValue:)) ?? .fit
        let rememberedCrop = override?.cropModeRaw.flatMap(PictureCropMode.init(rawValue:)) ?? .off
        let rememberedCalibration = override?.pictureCalibration ?? .neutral

        player.setAspectMode(rememberedAspect, showOSD: false)

        let item = NowPlayingItem.channel(channel)
        let prefs = preferences
        Task {
            await ensureShortEPGIfNeeded(for: channel.id)
        }
        Task {
            await player.play(
                item: item,
                preferences: prefs,
                initialServerIndex: resolvedServerIndex,
                knownServerCount: channel.streamServerCount,
                preferredAudioLang: override?.preferredAudioLang,
                preferredSubtitleLang: override?.preferredSubtitleLang,
                initialPictureCalibration: rememberedCalibration,
                resolveIndexedStream: { idx, _ in
                    try await coordinator.resolveLiveChannel(
                        channel,
                        preferredSourceIndex: idx,
                        validateReachability: false
                    )
                },
                resolveStream: {
                    try await coordinator.resolveLiveChannel(
                        channel,
                        preferredSourceIndex: resolvedServerIndex,
                        validateReachability: false
                    )
                }
            )
            if rememberedCrop != .off {
                player.setPictureCropMode(rememberedCrop, showOSD: false)
            }
        }
    }

    func prewarmVODMovie(_ movie: StalkerVODItem, file: StalkerMediaFile? = nil) async -> Bool {
        guard !movie.actsAsSeries, let coordinator = activeCoordinator else { return false }
        guard let stream = try? await coordinator.resolveVODItem(movie, file: file) else { return false }
        guard stream.url.pathExtension.lowercased() != "m3u8" else { return false }
        if AetherEngine.isPrewarmed(url: stream.url) { return true }
        _ = await AetherEngine.prewarm(url: stream.url, httpHeaders: stream.headers)
        return AetherEngine.isPrewarmed(url: stream.url)
    }

    func prewarmEpisode(_ episode: StalkerEpisode, series: StalkerVODItem) {
        guard let coordinator = activeCoordinator else { return }
        Task.detached(priority: .utility) {
            guard let stream = try? await coordinator.resolveEpisode(episode, file: nil) else { return }
            guard stream.url.pathExtension.lowercased() != "m3u8" else { return }
            guard !AetherEngine.isPrewarmed(url: stream.url) else { return }
            _ = await AetherEngine.prewarm(url: stream.url, httpHeaders: stream.headers)
        }
    }

    /// Finds sibling/alternate live feeds matching the same channel family when a stream is offline upstream.
    func alternateChannels(for channel: StalkerChannel, limit: Int = 4) -> [StalkerChannel] {
        let noiseTokens: Set<String> = [
            "4K", "UHD", "FHD", "HD", "SD", "HEVC", "H265", "H264",
            "RAW", "TRUE", "VIP", "BACKUP", "BK", "LIVE", "TV", "CH",
            "IN", "UK", "US", "CA", "AUS", "IND",
        ]

        func coreTokens(of raw: String) -> [String] {
            let cleaned = raw.uppercased()
                .replacingOccurrences(of: "[^A-Z0-9]+", with: " ", options: .regularExpression)
                .split(separator: " ")
                .map(String.init)
            let filtered = cleaned.filter { !noiseTokens.contains($0) && !$0.isEmpty }
            return filtered.isEmpty ? cleaned : filtered
        }

        let sourceTokens = coreTokens(of: channel.name)
        guard !sourceTokens.isEmpty else { return [] }
        let sourceSet = Set(sourceTokens)
        let leadingPair = sourceTokens.prefix(2)

        var scored: [(channel: StalkerChannel, score: Int)] = []
        for candidate in visibleLiveChannels where candidate.id != channel.id && !candidate.isRadio {
            let candTokens = coreTokens(of: candidate.name)
            guard !candTokens.isEmpty else { continue }
            let candSet = Set(candTokens)
            let overlap = sourceSet.intersection(candSet).count
            guard overlap > 0 else { continue }

            var score = overlap * 10
            if leadingPair.count >= 2 && candTokens.prefix(2).elementsEqual(leadingPair) {
                score += 25
            } else if candTokens.first == sourceTokens.first {
                score += 12
            }
            if candidate.categoryID == channel.categoryID {
                score += 4
            }
            if candidate.streamServerCount > 1 {
                score += 3
            }
            // Require at least 2 shared tokens when the source name has 2+ core tokens, or exact first-word match.
            if sourceTokens.count >= 2 && overlap < 2 && candTokens.first != sourceTokens.first {
                continue
            }
            scored.append((candidate, score))
        }

        scored.sort { lhs, rhs in
            if lhs.score != rhs.score { return lhs.score > rhs.score }
            if lhs.channel.streamServerCount != rhs.channel.streamServerCount {
                return lhs.channel.streamServerCount > rhs.channel.streamServerCount
            }
            return lhs.channel.number < rhs.channel.number
        }
        return Array(scored.prefix(limit).map(\.channel))
    }

    /// Best non-offline sibling feed for `channel`, preferring verified healthy family variants first
    /// and falling back to similarity-matched alternate feeds.
    func bestWorkingSibling(for channel: StalkerChannel) -> StalkerChannel? {
        let variants = siblingQualityVariants(for: channel)
            .filter { $0.channel.id != channel.id && $0.healthStatus != .offline }
        if let healthy = variants.first(where: { $0.healthStatus == .healthy }) {
            return healthy.channel
        }
        if let anyVariant = variants.first {
            return anyVariant.channel
        }
        let alts = alternateChannels(for: channel, limit: 4)
            .filter { healthRecord(for: $0.id)?.status != .offline }
        if let healthyAlt = alts.first(where: { healthRecord(for: $0.id)?.status == .healthy }) {
            return healthyAlt
        }
        return alts.first
    }

    func switchChannelViaSwapper(_ channel: StalkerChannel) {
        guard mediaSwapper.accept() else { return }
        playChannel(channel)
        NSAccessibility.post(
            element: NSApp as Any,
            notification: .announcementRequested,
            userInfo: [
                .announcement: channel.name,
                .priority: NSAccessibilityPriorityLevel.medium.rawValue,
            ]
        )
    }

    func recallPreviousChannel() {
        guard let prev = previousLiveChannel else {
            player.flashOSD(symbol: "arrow.uturn.backward", title: "No Previous Channel")
            return
        }
        guard mediaSwapper.accept() else { return }
        playChannel(prev)
        NSAccessibility.post(
            element: NSApp as Any,
            notification: .announcementRequested,
            userInfo: [
                .announcement: prev.name,
                .priority: NSAccessibilityPriorityLevel.medium.rawValue,
            ]
        )
        player.flashOSD(
            symbol: "arrow.uturn.backward.circle.fill",
            title: prev.name,
            subtitle: "Last Channel · Ch \(prev.number)"
        )
    }

    var numericMatchedChannel: StalkerChannel? {
        guard !numericChannelBuffer.isEmpty else { return nil }
        let list = visibleLiveChannels
        if let exactNum = Int(numericChannelBuffer),
           let exact = list.first(where: { $0.number == exactNum }) {
            return exact
        }
        return list.first(where: { String($0.number).hasPrefix(numericChannelBuffer) })
    }

    func pushNumericChannelDigit(_ digit: Character) {
        guard digit.isNumber else { return }
        if numericChannelBuffer.count >= 4 {
            numericChannelBuffer = String(digit)
        } else {
            numericChannelBuffer.append(digit)
        }
        numericCommitTask?.cancel()
        numericCommitTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(1150))
            guard !Task.isCancelled else { return }
            self?.commitNumericChannelEntry()
        }
    }

    func dropLastNumericChannelDigit() {
        guard !numericChannelBuffer.isEmpty else { return }
        numericChannelBuffer.removeLast()
        if numericChannelBuffer.isEmpty {
            numericCommitTask?.cancel()
            numericCommitTask = nil
        }
    }

    func commitNumericChannelEntry() {
        numericCommitTask?.cancel()
        numericCommitTask = nil
        let entered = numericChannelBuffer
        let match = numericMatchedChannel
        numericChannelBuffer = ""
        guard !entered.isEmpty else { return }
        if let ch = match {
            playChannel(ch)
            player.flashOSD(symbol: "tv.fill", title: ch.name, subtitle: "Ch \(ch.number)")
        } else {
            player.flashOSD(symbol: "tv.slash", title: "Channel #\(entered) Not Found")
        }
    }

    func cancelNumericChannelEntry() {
        numericCommitTask?.cancel()
        numericCommitTask = nil
        numericChannelBuffer = ""
    }

    func toggleFavoriteCurrentPlaying() {
        guard let item = player.currentItem else { return }
        switch item {
        case .channel(let ch):
            let wasFav = isFavorite(kind: ch.isRadio ? .radio : .liveTV, itemID: ch.id)
            toggleFavorite(channel: ch)
            player.flashOSD(
                symbol: wasFav ? "star.slash" : "star.fill",
                title: wasFav ? "Removed from Favorites" : "Added to Favorites",
                subtitle: ch.name
            )
        case .catchup(_, let ch):
            let wasFav = isFavorite(kind: ch.isRadio ? .radio : .liveTV, itemID: ch.id)
            toggleFavorite(channel: ch)
            player.flashOSD(
                symbol: wasFav ? "star.slash" : "star.fill",
                title: wasFav ? "Removed from Favorites" : "Added to Favorites",
                subtitle: ch.name
            )
        case .movie(let vod):
            let wasFav = isFavorite(kind: vod.sourceKind, itemID: vod.id)
            toggleFavorite(vod: vod)
            player.flashOSD(
                symbol: wasFav ? "star.slash" : "star.fill",
                title: wasFav ? "Removed from Favorites" : "Added to Favorites",
                subtitle: vod.name
            )
        case .episode(_, let series):
            let wasFav = isFavorite(kind: series.sourceKind, itemID: series.id)
            toggleFavorite(vod: series)
            player.flashOSD(
                symbol: wasFav ? "star.slash" : "star.fill",
                title: wasFav ? "Removed from Favorites" : "Added to Favorites",
                subtitle: series.name
            )
        }
    }

    func playMovie(
        _ movie: StalkerVODItem,
        file: StalkerMediaFile? = nil,
        resumeFrom savedSeconds: Double? = nil
    ) {
        guard let coordinator = activeCoordinator else { return }
        if multiView.hasActiveStreams { multiView.stopAll() }
        let item = NowPlayingItem.movie(movie)
        let resume = savedSeconds ?? savedPosition(for: item)
        let prefs = preferences
        player.isTheatreMode = true
        Task {
            await player.play(item: item, preferences: prefs, startPosition: resume) {
                try await coordinator.resolveVODItem(movie, file: file)
            }
            restorePersistedSubtitleIfAvailable(for: item)
        }
    }

    func playEpisode(
        _ episode: StalkerEpisode,
        series: StalkerVODItem,
        file: StalkerMediaFile? = nil,
        siblings: [StalkerEpisode] = [],
        resumeFrom savedSeconds: Double? = nil
    ) {
        guard let coordinator = activeCoordinator else { return }
        if multiView.hasActiveStreams { multiView.stopAll() }
        let item = NowPlayingItem.episode(episode, series: series)
        let resume = savedSeconds ?? savedPosition(for: item)
        let prefs = preferences
        player.isTheatreMode = true
        Task {
            await player.play(
                item: item,
                preferences: prefs,
                startPosition: resume,
                episodeQueue: siblings,
                seriesForQueue: series
            ) {
                try await coordinator.resolveEpisode(episode, file: file)
            }
            restorePersistedSubtitleIfAvailable(for: item)
        }
    }

    func zapChannel(offset: Int) {
        guard case .channel(let current) = player.currentItem else { return }
        let list = filteredLiveChannels.isEmpty ? allLiveChannels : filteredLiveChannels
        guard let idx = list.firstIndex(where: { $0.id == current.id }), !list.isEmpty else { return }
        guard mediaSwapper.accept() else { return }
        let effectiveOffset = (preferences.liveSurfDirection == .listOrder) ? -offset : offset
        let nextIndex = (idx + effectiveOffset + list.count) % list.count
        let target = list[nextIndex]
        playChannel(target)
        NSAccessibility.post(
            element: NSApp as Any,
            notification: .announcementRequested,
            userInfo: [
                .announcement: target.name,
                .priority: NSAccessibilityPriorityLevel.medium.rawValue,
            ]
        )
        player.flashOSD(
            symbol: effectiveOffset > 0 ? "chevron.down.circle.fill" : "chevron.up.circle.fill",
            title: target.name,
            subtitle: "Ch \(target.number)"
        )
    }

    // MARK: - Favorites & History

    func isFavorite(kind: StalkerContentKind, itemID: String) -> Bool {
        guard let portalID = activePortalID else { return false }
        let key = FavoriteItem.makeKey(portalID: portalID, kind: kind, itemID: itemID)
        return favoriteKeySet.contains(key)
    }

    func toggleFavorite(channel: StalkerChannel) {
        guard let portalID = activePortalID else { return }
        let kind: StalkerContentKind = channel.isRadio ? .radio : .liveTV
        let key = FavoriteItem.makeKey(portalID: portalID, kind: kind, itemID: channel.id)
        if let idx = favorites.firstIndex(where: { $0.itemKey == key }) {
            favorites.remove(at: idx)
        } else {
            favorites.insert(
                FavoriteItem(
                    itemKey: key,
                    portalID: portalID,
                    kind: kind,
                    title: channel.name,
                    subtitle: "Ch \(channel.number)",
                    artworkURL: channel.logo,
                    channel: channel
                ),
                at: 0
            )
        }
        persistFavorites()
    }

    func toggleFavorite(vod: StalkerVODItem) {
        guard let portalID = activePortalID else { return }
        let key = FavoriteItem.makeKey(portalID: portalID, kind: vod.sourceKind, itemID: vod.id)
        if let idx = favorites.firstIndex(where: { $0.itemKey == key }) {
            favorites.remove(at: idx)
        } else {
            favorites.insert(
                FavoriteItem(
                    itemKey: key,
                    portalID: portalID,
                    kind: vod.sourceKind,
                    title: vod.name,
                    subtitle: vod.year,
                    artworkURL: vod.posterURL,
                    vodItem: vod
                ),
                at: 0
            )
        }
        persistFavorites()
    }

    func removeFavorite(key: String) {
        favorites.removeAll { $0.itemKey == key }
        persistFavorites()
    }

    // MARK: - My List (Watchlist) & Watched Status

    func isInWatchlist(kind: StalkerContentKind, itemID: String) -> Bool {
        guard let portalID = activePortalID else { return false }
        let key = WatchlistItem.makeKey(portalID: portalID, kind: kind, itemID: itemID)
        return watchlistKeySet.contains(key)
    }

    func toggleWatchlist(vod: StalkerVODItem) {
        guard let portalID = activePortalID else { return }
        let kind = vod.sourceKind
        let key = WatchlistItem.makeKey(portalID: portalID, kind: kind, itemID: vod.id)
        if let idx = watchlist.firstIndex(where: { $0.itemKey == key }) {
            watchlist.remove(at: idx)
        } else {
            watchlist.insert(
                WatchlistItem(
                    itemKey: key,
                    portalID: portalID,
                    kind: kind,
                    itemID: vod.id,
                    title: vod.name,
                    posterURL: vod.posterURL,
                    backdropURL: vod.backdropURL,
                    year: vod.year,
                    rating: vod.effectiveRating,
                    genres: vod.genres,
                    vodItem: vod
                ),
                at: 0
            )
        }
        persistWatchlist()
    }

    func removeWatchlistItem(key: String) {
        watchlist.removeAll { $0.itemKey == key }
        persistWatchlist()
    }

    func persistWatchlist() {
        let snapshot = watchlist
        let pid = preferences.activeProfileID
        Task { try? await store.saveWatchlist(snapshot, profileID: pid) }
        triggerSpotlightReindex()
    }

    func isWatched(kind: StalkerContentKind, itemID: String) -> Bool {
        savedProgress(kind: kind, itemID: itemID)?.isCompleted == true
    }

    func watchedEpisodeCount(in episodes: [StalkerEpisode]) -> Int {
        episodes.count(where: { isWatched(kind: .series, itemID: $0.id) })
    }

    func setWatched(vod: StalkerVODItem, watched: Bool) {
        guard let portalID = activePortalID else { return }
        let key = FavoriteItem.makeKey(portalID: portalID, kind: vod.sourceKind, itemID: vod.id)
        if watched {
            let duration = max(historyByItemKey[key]?.durationSeconds ?? 0, Double((vod.durationMinutes ?? 90) * 60), 3600)
            let entry = WatchProgress(
                itemKey: key,
                portalID: portalID,
                kind: vod.sourceKind,
                title: vod.name,
                subtitle: vod.year,
                artworkURL: vod.posterURL,
                positionSeconds: duration,
                durationSeconds: duration,
                vodItem: vod
            )
            history = WatchHistoryPolicy.inserting(entry, into: history)
        } else {
            history.removeAll { $0.itemKey == key }
        }
        persistHistory()
    }

    func setEpisodeWatched(_ episode: StalkerEpisode, series: StalkerVODItem, watched: Bool) {
        guard let portalID = activePortalID else { return }
        let key = FavoriteItem.makeKey(portalID: portalID, kind: .series, itemID: episode.id)
        if watched {
            let duration = max(historyByItemKey[key]?.durationSeconds ?? 0, Double((episode.durationMinutes ?? 45) * 60), 1800)
            let entry = WatchProgress(
                itemKey: key,
                portalID: portalID,
                kind: .series,
                title: series.name,
                subtitle: "S\(episode.seasonNumber)E\(episode.episodeNumber) · \(episode.name)",
                artworkURL: episode.posterURL ?? series.posterURL,
                positionSeconds: duration,
                durationSeconds: duration,
                vodItem: series,
                episode: episode
            )
            history = WatchHistoryPolicy.inserting(entry, into: history)
        } else {
            history.removeAll { $0.itemKey == key }
        }
        persistHistory()
    }

    func setSeasonWatched(episodes: [StalkerEpisode], series: StalkerVODItem, watched: Bool) {
        guard let portalID = activePortalID else { return }
        for episode in episodes {
            let key = FavoriteItem.makeKey(portalID: portalID, kind: .series, itemID: episode.id)
            if watched {
                let duration = max(historyByItemKey[key]?.durationSeconds ?? 0, Double((episode.durationMinutes ?? 45) * 60), 1800)
                let entry = WatchProgress(
                    itemKey: key,
                    portalID: portalID,
                    kind: .series,
                    title: series.name,
                    subtitle: "S\(episode.seasonNumber)E\(episode.episodeNumber) · \(episode.name)",
                    artworkURL: episode.posterURL ?? series.posterURL,
                    positionSeconds: duration,
                    durationSeconds: duration,
                    vodItem: series,
                    episode: episode
                )
                history = WatchHistoryPolicy.inserting(entry, into: history)
            } else {
                history.removeAll { $0.itemKey == key }
            }
        }
        persistHistory()
    }

    func savedPosition(for item: NowPlayingItem) -> Double {
        guard let portalID = activePortalID else { return 0 }
        let key = FavoriteItem.makeKey(portalID: portalID, kind: item.kind, itemID: item.itemID)
        guard let record = historyByItemKey[key], !record.isCompleted else {
            return 0
        }
        return record.positionSeconds
    }

    func savedProgress(kind: StalkerContentKind, itemID: String) -> WatchProgress? {
        guard let portalID = activePortalID else { return nil }
        let key = FavoriteItem.makeKey(portalID: portalID, kind: kind, itemID: itemID)
        return historyByItemKey[key]
    }

    func recordProgress(item: NowPlayingItem, position: Double, duration: Double, watchedSeconds: Double) {
        guard let portalID = activePortalID else { return }
        let key = FavoriteItem.makeKey(portalID: portalID, kind: item.kind, itemID: item.itemID)
        // Plex/Infuse-style thresholds: brief zaps and sub-minute samples never clutter history.
        if case .channel = item {
            guard WatchHistoryPolicy.shouldRecordLive(watchedSeconds: watchedSeconds) else { return }
        } else {
            let hasExisting = history.contains(where: { $0.itemKey == key })
            guard WatchHistoryPolicy.shouldRecordOnDemand(
                position: position,
                duration: duration,
                hasExistingEntry: hasExisting
            ) else { return }
        }
        let entry: WatchProgress
        switch item {
        case .channel(let ch):
            entry = WatchProgress(
                itemKey: key,
                portalID: portalID,
                kind: ch.isRadio ? .radio : .liveTV,
                title: ch.name,
                subtitle: "Ch \(ch.number)",
                artworkURL: ch.logo,
                positionSeconds: 0,
                durationSeconds: 0,
                channel: ch
            )
        case .catchup(let prog, let ch):
            entry = WatchProgress(
                itemKey: key,
                portalID: portalID,
                kind: ch.isRadio ? .radio : .liveTV,
                title: prog.title,
                subtitle: "Catch-Up · \(ch.name)",
                artworkURL: ch.logo,
                positionSeconds: position,
                durationSeconds: duration,
                channel: ch
            )
        case .movie(let vod):
            entry = WatchProgress(
                itemKey: key,
                portalID: portalID,
                kind: .movies,
                title: vod.name,
                subtitle: vod.year,
                artworkURL: vod.posterURL,
                positionSeconds: position,
                durationSeconds: duration,
                vodItem: vod
            )
        case .episode(let ep, let series):
            entry = WatchProgress(
                itemKey: key,
                portalID: portalID,
                kind: .series,
                title: series.name,
                subtitle: "S\(ep.seasonNumber)E\(ep.episodeNumber) · \(ep.name)",
                artworkURL: ep.posterURL ?? series.posterURL,
                positionSeconds: position,
                durationSeconds: duration,
                vodItem: series,
                episode: ep
            )
        }

        history = WatchHistoryPolicy.inserting(entry, into: history)
        persistHistory()
    }

    func removeHistoryItem(key: String) {
        history.removeAll { $0.itemKey == key }
        persistHistory()
    }

    func clearHistory() {
        history.removeAll()
        persistHistory()
    }

    func persistFavorites() {
        let snapshot = favorites
        let pid = preferences.activeProfileID
        Task { try? await store.saveFavorites(snapshot, profileID: pid) }
        scheduleAutoSyncMirror()
        triggerSpotlightReindex()
    }

    func persistHistory() {
        let snapshot = history
        let pid = preferences.activeProfileID
        Task { try? await store.saveHistory(snapshot, profileID: pid) }
    }

    func persistCuration() {
        let snapshot = curationByPortal
        let pid = preferences.activeProfileID
        Task { try? await store.saveCuration(snapshot, profileID: pid) }
        scheduleAutoSyncMirror()
    }

    func persistBouquets() {
        let snapshot = bouquetsByPortal
        let pid = preferences.activeProfileID
        Task { try? await store.saveBouquets(snapshot, profileID: pid) }
        scheduleAutoSyncMirror()
    }

    func persistMultiViewPresets() {
        let snapshot = multiViewPresetsByPortal
        let pid = preferences.activeProfileID
        Task { try? await store.saveMultiViewPresets(snapshot, profileID: pid) }
        scheduleAutoSyncMirror()
        triggerSpotlightReindex()
    }

}
