import Foundation

public struct ProviderCatalogSnapshot: Sendable {
    public let liveCategories: [StalkerCategory]
    public let liveChannels: [StalkerChannel]
    public let vodCategories: [StalkerCategory]
    public let seriesCategories: [StalkerCategory]
    public let discoveredXMLTVURL: String?

    public init(
        liveCategories: [StalkerCategory],
        liveChannels: [StalkerChannel],
        vodCategories: [StalkerCategory],
        seriesCategories: [StalkerCategory],
        discoveredXMLTVURL: String? = nil
    ) {
        self.liveCategories = liveCategories
        self.liveChannels = liveChannels
        self.vodCategories = vodCategories
        self.seriesCategories = seriesCategories
        self.discoveredXMLTVURL = discoveredXMLTVURL
    }
}

/// Unified provider coordinator abstracting Stalker/Ministra, Xtream Codes, and M3U/XMLTV sources behind one async API.
public actor IPTVProviderCoordinator {
    public private(set) var portal: StalkerPortal
    public let httpClient: StalkerHTTPClient

    private var stalkerSession: StalkerSession?
    private var stalkerClient: StalkerClient?
    private var xtreamClient: XtreamClient?
    private var m3uPlaylist: M3UPlaylist?

    public init(portal: StalkerPortal, httpClient: StalkerHTTPClient = StalkerHTTPClient()) {
        self.portal = portal
        self.httpClient = httpClient
    }

    public func activeStalkerSession() -> StalkerSession? {
        stalkerSession
    }

    public func activeXtreamClient() -> XtreamClient? {
        xtreamClient
    }

    public func disconnect() async {
        await stalkerSession?.disconnect()
        stalkerSession = nil
        stalkerClient = nil
        xtreamClient = nil
        m3uPlaylist = nil
    }

    // MARK: - Connect

    public func connect(startWatchdog: Bool = true) async throws -> StalkerConnectionResult {
        switch portal.providerKind {
        case .stalker:
            let session = StalkerSession(portal: portal, httpClient: httpClient)
            let client = StalkerClient(session: session)
            self.stalkerSession = session
            self.stalkerClient = client
            let result = try await session.connect(startWatchdog: startWatchdog)
            self.portal = await session.portal
            return result

        case .xtream:
            let client = XtreamClient(portal: portal, httpClient: httpClient)
            self.xtreamClient = client
            let result = try await client.connect()
            self.portal = await client.portal
            return result

        case .m3u:
            let playlist = try await loadM3UPlaylist()
            self.m3uPlaylist = playlist
            let totalCount = playlist.liveChannels.count + playlist.vodItems.count + playlist.seriesItems.count + playlist.radioChannels.count
            guard totalCount > 0 else {
                throw StalkerError.decodingError("Playlist loaded but contained zero playable streams.")
            }
            let account = StalkerAccountInfo(
                holderName: portal.displayName,
                tariffPlan: "\(playlist.liveChannels.count) live · \(playlist.vodItems.count) movies · \(playlist.seriesItems.count) series",
                status: "Loaded"
            )
            portal.resolvedEndpointURL = portal.portalURL
            portal.accountInfo = account
            portal.lastConnectedAt = Date()
            return StalkerConnectionResult(
                resolvedEndpointURL: portal.portalURL,
                mode: .simple,
                token: nil,
                watchdogTimeoutSeconds: 0,
                accountInfo: account
            )
        }
    }

    // MARK: - Catalogs

    public func fetchInitialCatalog() async throws -> ProviderCatalogSnapshot {
        switch portal.providerKind {
        case .stalker:
            guard let client = stalkerClient else {
                throw StalkerError.endpointNotFound("Stalker session not connected.")
            }
            async let genresTask = client.fetchLiveCategories()
            async let channelsTask = client.fetchAllLiveChannels()
            async let vodCatsTask = client.fetchVODCategories()
            async let seriesCatsTask = client.fetchSeriesCategories()

            let genres = (try? await genresTask) ?? []
            let channels = try await channelsTask
            let vodCats = (try? await vodCatsTask) ?? []
            let seriesCats = (try? await seriesCatsTask) ?? []
            return ProviderCatalogSnapshot(
                liveCategories: genres,
                liveChannels: channels,
                vodCategories: vodCats,
                seriesCategories: seriesCats
            )

        case .xtream:
            guard let client = xtreamClient else {
                throw StalkerError.endpointNotFound("Xtream client not connected.")
            }
            await client.clearCaches()
            async let liveCatsTask = client.fetchLiveCategories()
            async let liveChsTask = client.fetchAllLiveChannels()
            async let vodCatsTask = client.fetchVODCategories()
            async let seriesCatsTask = client.fetchSeriesCategories()

            let liveCats = (try? await liveCatsTask) ?? []
            let liveChs = try await liveChsTask
            let vodCats = (try? await vodCatsTask) ?? []
            let seriesCats = (try? await seriesCatsTask) ?? []
            let xmltv = await client.defaultXMLTVURL()
            return ProviderCatalogSnapshot(
                liveCategories: liveCats,
                liveChannels: liveChs,
                vodCategories: vodCats,
                seriesCategories: seriesCats,
                discoveredXMLTVURL: xmltv
            )

        case .m3u:
            let playlist: M3UPlaylist
            if let existing = m3uPlaylist {
                playlist = existing
            } else {
                playlist = try await loadM3UPlaylist()
                m3uPlaylist = playlist
            }
            return ProviderCatalogSnapshot(
                liveCategories: playlist.liveCategories,
                liveChannels: playlist.liveChannels,
                vodCategories: playlist.vodCategories,
                seriesCategories: playlist.seriesCategories,
                discoveredXMLTVURL: playlist.xmltvURLs.first
            )
        }
    }

    // MARK: - EPG (Built-in + External XMLTV Override)

    public func fetchBulkEPG(channels: [StalkerChannel]) async -> [String: [StalkerEPGProgram]] {
        var merged: [String: [StalkerEPGProgram]] = [:]

        // 1. Fetch provider-native EPG first (12h Stalker lookahead, Xtream XMLTV, or M3U header XMLTVs).
        switch portal.providerKind {
        case .stalker:
            if let client = stalkerClient,
               let raw = try? await client.fetchBulkEPG(periodHours: 12) {
                merged = applyOffset(raw, offsetMinutes: portal.epgTimeOffsetMinutes)
            }

        case .xtream:
            if let client = xtreamClient,
               let xmltvURL = await client.defaultXMLTVURL(),
               let parsed = await fetchAndParseXMLTV(urlString: xmltvURL, channels: channels) {
                merged = parsed
            }

        case .m3u:
            if let urls = m3uPlaylist?.xmltvURLs {
                for xmlURL in urls {
                    if let parsed = await fetchAndParseXMLTV(urlString: xmlURL, channels: channels), !parsed.isEmpty {
                        merged = Self.mergeEPGMaps(primary: merged, supplemental: parsed)
                    }
                }
            }
        }

        // 2. Merge one or more supplemental external XMLTV URLs (comma or newline separated) so missing
        // Stalker/Xtream channels get filled via fuzzy family matching without clobbering native EPG.
        if let customRaw = portal.epgXMLTVURL?.nilIfBlank {
            let urls = customRaw
                .components(separatedBy: CharacterSet(charactersIn: ",\n\r"))
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
            for xmlURL in urls {
                if let parsed = await fetchAndParseXMLTV(urlString: xmlURL, channels: channels), !parsed.isEmpty {
                    merged = Self.mergeEPGMaps(primary: merged, supplemental: parsed)
                }
            }
        }

        return merged
    }

    public static func mergeEPGMaps(
        primary: [String: [StalkerEPGProgram]],
        supplemental: [String: [StalkerEPGProgram]]
    ) -> [String: [StalkerEPGProgram]] {
        guard !supplemental.isEmpty else { return primary }
        guard !primary.isEmpty else { return supplemental }

        var out = primary
        for (chID, incoming) in supplemental {
            guard !incoming.isEmpty else { continue }
            guard let existing = out[chID], !existing.isEmpty else {
                out[chID] = incoming
                continue
            }

            var combined = existing
            for prog in incoming {
                let overlaps = existing.contains { ex in
                    prog.startTime < ex.endTime && prog.endTime > ex.startTime
                }
                if !overlaps {
                    combined.append(prog)
                }
            }
            if combined.count != existing.count {
                out[chID] = combined.sorted { $0.startTime < $1.startTime }
            }
        }
        return out
    }

    public func fetchShortEPG(channelID: String, size: Int = 10) async -> [StalkerEPGProgram] {
        switch portal.providerKind {
        case .stalker:
            guard let client = stalkerClient else { return [] }
            let list = (try? await client.fetchShortEPG(channelID: channelID, size: size)) ?? []
            return applyOffset(list, offsetMinutes: portal.epgTimeOffsetMinutes)
        case .xtream:
            guard let client = xtreamClient else { return [] }
            return (try? await client.fetchShortEPG(streamID: channelID, limit: size)) ?? []
        case .m3u:
            return []
        }
    }

    public func fetchArchiveSchedule(for channel: StalkerChannel, date: Date) async -> [StalkerEPGProgram] {
        switch portal.providerKind {
        case .stalker:
            guard let client = stalkerClient else { return [] }
            let list = (try? await client.fetchEPGDataTable(channelID: channel.id, date: date)) ?? []
            return applyOffset(list, offsetMinutes: portal.epgTimeOffsetMinutes)
        case .xtream:
            guard let client = xtreamClient else { return [] }
            let all = (try? await client.fetchSimpleDataTable(streamID: channel.id)) ?? []
            let cal = Calendar.current
            return all.filter { cal.isDate($0.startTime, inSameDayAs: date) }
        case .m3u:
            return []
        }
    }

    // MARK: - VOD / Series / Radio

    public func fetchVODItems(
        categoryID: String,
        page: Int,
        sortBy: StalkerSortOrder,
        search: String?
    ) async throws -> StalkerPage<StalkerVODItem> {
        switch portal.providerKind {
        case .stalker:
            guard let client = stalkerClient else { throw StalkerError.endpointNotFound("Not connected.") }
            return try await client.fetchVODItems(categoryID: categoryID, page: page, sortBy: sortBy, search: search)
        case .xtream:
            guard let client = xtreamClient else { throw StalkerError.endpointNotFound("Not connected.") }
            return try await client.fetchVODItems(categoryID: categoryID, page: page, sortBy: sortBy, search: search)
        case .m3u:
            let items = m3uPlaylist?.vodItems ?? []
            return Self.filterAndPageVOD(items: items, categoryID: categoryID, page: page, sortBy: sortBy, search: search)
        }
    }

    public func fetchSeriesItems(
        categoryID: String,
        page: Int,
        sortBy: StalkerSortOrder,
        search: String?,
        usesVODBackedSeries: Bool
    ) async throws -> StalkerPage<StalkerVODItem> {
        switch portal.providerKind {
        case .stalker:
            guard let client = stalkerClient else { throw StalkerError.endpointNotFound("Not connected.") }
            if usesVODBackedSeries {
                return try await client.fetchVODItems(categoryID: categoryID, page: page, sortBy: sortBy, search: search)
            }
            return try await client.fetchSeriesItems(categoryID: categoryID, page: page, sortBy: sortBy, search: search)
        case .xtream:
            guard let client = xtreamClient else { throw StalkerError.endpointNotFound("Not connected.") }
            return try await client.fetchSeriesItems(categoryID: categoryID, page: page, sortBy: sortBy, search: search)
        case .m3u:
            let items = m3uPlaylist?.seriesItems ?? []
            return Self.filterAndPageVOD(items: items, categoryID: categoryID, page: page, sortBy: sortBy, search: search)
        }
    }

    public func fetchVODDetail(for item: StalkerVODItem) async -> StalkerVODItem {
        if portal.providerKind == .xtream, let client = xtreamClient {
            return await client.fetchVODDetail(for: item)
        }
        return item
    }

    public func fetchVODFiles(for item: StalkerVODItem) async -> [StalkerMediaFile] {
        guard portal.providerKind == .stalker, let client = stalkerClient else { return [] }
        return (try? await client.fetchVODFiles(
            movieID: item.id,
            seasonID: "0",
            episodeID: "0",
            sourceKind: item.sourceKind
        )) ?? []
    }

    public func fetchSeasons(for item: StalkerVODItem) async throws -> [StalkerSeason] {
        switch portal.providerKind {
        case .stalker:
            guard let client = stalkerClient else { throw StalkerError.endpointNotFound("Not connected.") }
            return try await client.fetchSeasons(for: item)
        case .xtream:
            guard let client = xtreamClient else { throw StalkerError.endpointNotFound("Not connected.") }
            return try await client.fetchSeasons(for: item)
        case .m3u:
            return m3uPlaylist?.seasonsBySeriesID[item.id] ?? []
        }
    }

    public func fetchEpisodes(for season: StalkerSeason, item: StalkerVODItem) async throws -> [StalkerEpisode] {
        switch portal.providerKind {
        case .stalker:
            guard let client = stalkerClient else { throw StalkerError.endpointNotFound("Not connected.") }
            return try await client.fetchEpisodes(for: season, item: item)
        case .xtream:
            guard let client = xtreamClient else { throw StalkerError.endpointNotFound("Not connected.") }
            return try await client.fetchEpisodes(for: season, item: item)
        case .m3u:
            return m3uPlaylist?.episodesBySeasonID[season.id] ?? []
        }
    }

    public func fetchRadioChannels(page: Int = 1, search: String? = nil) async -> StalkerPage<StalkerChannel> {
        switch portal.providerKind {
        case .stalker:
            guard let client = stalkerClient else {
                return StalkerPage(items: [], page: page, totalItems: 0, maxPageItems: 14)
            }
            return (try? await client.fetchRadioChannels(page: page, search: search))
                ?? StalkerPage(items: [], page: page, totalItems: 0, maxPageItems: 14)
        case .xtream:
            return StalkerPage(items: [], page: page, totalItems: 0, maxPageItems: 14)
        case .m3u:
            var stations = m3uPlaylist?.radioChannels ?? []
            if let q = search?.nilIfBlank {
                stations = stations.filter { $0.name.localizedCaseInsensitiveContains(q) }
            }
            return StalkerPage(items: stations, page: 1, totalItems: stations.count, maxPageItems: max(stations.count, 1))
        }
    }

    /// Notifies the provider session about current playback activity (used by Stalker/Ministra
    /// `watchdog/get_events` heartbeats to keep active stream tokens alive).
    public func notifyPlaybackActivity(kind: StalkerContentKind?, itemID: String?) async {
        guard portal.providerKind == .stalker, let session = stalkerSession else { return }
        let playType: Int
        switch kind {
        case .liveTV: playType = 1
        case .movies, .series: playType = 2
        case .radio: playType = 3
        case nil: playType = 0
        }
        await session.updatePlaybackActivity(playType: playType, itemID: itemID)
    }

    // MARK: - Stream Resolution

    public func resolveLiveChannel(
        _ channel: StalkerChannel,
        preferredSourceIndex: Int = 0,
        validateReachability: Bool = false
    ) async throws -> ResolvedStream {
        switch portal.providerKind {
        case .stalker:
            guard let session = stalkerSession else { throw StalkerError.endpointNotFound("Not connected.") }
            return try await StalkerStreamResolver.resolveLiveChannel(
                channel,
                preferredSourceIndex: preferredSourceIndex,
                validateReachability: validateReachability,
                session: session
            )
        case .xtream:
            guard let client = xtreamClient else { throw StalkerError.endpointNotFound("Not connected.") }
            return try await client.resolveLiveChannel(channel, preferredSourceIndex: preferredSourceIndex)
        case .m3u:
            let commands = channel.allStreamCommands
            let allURLs: [(index: Int, url: URL)] = commands.enumerated().compactMap { idx, raw in
                guard let url = try? StalkerStreamResolver.makeStreamURL(from: raw, portalURL: portal.effectivePortalBaseURL) else {
                    return nil
                }
                return (idx, url)
            }
            let primaryEntry: (index: Int, url: URL)
            if !allURLs.isEmpty {
                let start = ((preferredSourceIndex % allURLs.count) + allURLs.count) % allURLs.count
                primaryEntry = allURLs[start]
            } else {
                let url = try StalkerStreamResolver.makeStreamURL(from: channel.cmd, portalURL: portal.effectivePortalBaseURL)
                primaryEntry = (0, url)
            }
            let headers = StalkerStreamResolver.buildPlaybackHeaders(
                portal: portal,
                token: nil,
                streamURL: primaryEntry.url,
                channelHeaders: channel.customHeaders
            )
            return ResolvedStream(
                url: primaryEntry.url,
                headers: headers.primary,
                alternateHeaders: headers.alternate,
                isLive: true,
                isAudioOnly: channel.isRadio,
                isSameHostAsPortal: headers.isSameHost,
                backupURLs: [],
                activeSourceIndex: primaryEntry.index,
                totalSources: max(1, allURLs.count)
            )
        }
    }

    public func resolveVODItem(_ item: StalkerVODItem, file: StalkerMediaFile? = nil) async throws -> ResolvedStream {
        switch portal.providerKind {
        case .stalker:
            guard let session = stalkerSession else { throw StalkerError.endpointNotFound("Not connected.") }
            return try await StalkerStreamResolver.resolveVODItem(item, file: file, session: session)
        case .xtream:
            guard let client = xtreamClient else { throw StalkerError.endpointNotFound("Not connected.") }
            return try await client.resolveVOD(item)
        case .m3u:
            let url = try StalkerStreamResolver.makeStreamURL(from: item.cmd, portalURL: portal.effectivePortalBaseURL)
            let headers = StalkerStreamResolver.buildPlaybackHeaders(portal: portal, token: nil, streamURL: url)
            return ResolvedStream(
                url: url,
                headers: headers.primary,
                alternateHeaders: headers.alternate,
                isLive: false,
                isAudioOnly: false,
                isSameHostAsPortal: headers.isSameHost
            )
        }
    }

    public func resolveEpisode(_ episode: StalkerEpisode, file: StalkerMediaFile? = nil) async throws -> ResolvedStream {
        switch portal.providerKind {
        case .stalker:
            guard let session = stalkerSession else { throw StalkerError.endpointNotFound("Not connected.") }
            return try await StalkerStreamResolver.resolveEpisode(episode, file: file, session: session)
        case .xtream:
            guard let client = xtreamClient else { throw StalkerError.endpointNotFound("Not connected.") }
            return try await client.resolveEpisode(episode)
        case .m3u:
            let url = try StalkerStreamResolver.makeStreamURL(from: episode.cmd, portalURL: portal.effectivePortalBaseURL)
            let headers = StalkerStreamResolver.buildPlaybackHeaders(portal: portal, token: nil, streamURL: url)
            return ResolvedStream(
                url: url,
                headers: headers.primary,
                alternateHeaders: headers.alternate,
                isLive: false,
                isAudioOnly: false,
                isSameHostAsPortal: headers.isSameHost
            )
        }
    }

    // MARK: - Internal Helpers

    private func loadM3UPlaylist() async throws -> M3UPlaylist {
        let raw = portal.portalURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty else { throw StalkerError.invalidPortalURL(raw) }

        let data: Data
        if raw.lowercased().hasPrefix("file://") || raw.hasPrefix("/") {
            do {
                data = try SecurityScopedBookmarkHelper.withScopedAccess(
                    bookmarkData: portal.localFileBookmark,
                    fallbackPathOrURL: raw
                ) { fileURL in
                    try Data(contentsOf: fileURL)
                }
            } catch {
                throw StalkerError.networkError("Cannot read local playlist file: \(error.localizedDescription)")
            }
        } else {
            let normalized = StalkerEndpointDiscovery.normalizeInputURL(raw)
            guard let url = URL(string: normalized) else {
                throw StalkerError.invalidPortalURL(raw)
            }
            let headers = [
                "User-Agent": portal.customUserAgent ?? StalkerIdentity.defaultStreamUserAgent,
                "Accept": "*/*",
            ]
            let response = try await httpClient.sendRaw(url: url, headers: headers, timeout: 30)
            guard response.statusCode >= 200 && response.statusCode < 300 else {
                throw StalkerError.httpError(
                    statusCode: response.statusCode,
                    message: HTTPURLResponse.localizedString(forStatusCode: response.statusCode)
                )
            }
            data = response.data
        }

        return await Task.detached(priority: .userInitiated) {
            M3UParser.parse(data: data, sourceBaseURL: raw)
        }.value
    }

    private func fetchAndParseXMLTV(urlString: String, channels: [StalkerChannel]) async -> [String: [StalkerEPGProgram]]? {
        let trimmed = urlString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        let rawData: Data
        if trimmed.lowercased().hasPrefix("file://"), let fileURL = URL(string: trimmed) {
            guard let d = try? Data(contentsOf: fileURL) else { return nil }
            rawData = d
        } else if trimmed.hasPrefix("/") {
            guard let d = try? Data(contentsOf: URL(filePath: trimmed)) else { return nil }
            rawData = d
        } else {
            guard let url = URL(string: StalkerEndpointDiscovery.normalizeInputURL(trimmed)) else { return nil }
            let headers = [
                "User-Agent": portal.customUserAgent ?? StalkerIdentity.defaultStreamUserAgent,
                "Accept": "application/xml,text/xml,application/gzip,*/*",
            ]
            guard let response = try? await httpClient.sendRaw(url: url, headers: headers, timeout: 35),
                  response.statusCode >= 200 && response.statusCode < 300,
                  !response.data.isEmpty else {
                return nil
            }
            rawData = response.data
        }

        let offset = portal.epgTimeOffsetMinutes
        return await Task.detached(priority: .utility) {
            XMLTVParser.parse(data: rawData, channels: channels, timeOffsetMinutes: offset)
        }.value
    }

    private func applyOffset(_ map: [String: [StalkerEPGProgram]], offsetMinutes: Int) -> [String: [StalkerEPGProgram]] {
        guard offsetMinutes != 0 else { return map }
        var shifted: [String: [StalkerEPGProgram]] = [:]
        shifted.reserveCapacity(map.count)
        for (k, v) in map {
            shifted[k] = applyOffset(v, offsetMinutes: offsetMinutes)
        }
        return shifted
    }

    private func applyOffset(_ list: [StalkerEPGProgram], offsetMinutes: Int) -> [StalkerEPGProgram] {
        guard offsetMinutes != 0 else { return list }
        let delta = TimeInterval(offsetMinutes * 60)
        return list.map { p in
            StalkerEPGProgram(
                id: p.id,
                channelID: p.channelID,
                title: p.title,
                description: p.description,
                category: p.category,
                startTime: p.startTime.addingTimeInterval(delta),
                endTime: p.endTime.addingTimeInterval(delta),
                markArchive: p.markArchive
            )
        }
    }

    private static func filterAndPageVOD(
        items: [StalkerVODItem],
        categoryID: String,
        page: Int,
        sortBy: StalkerSortOrder,
        search: String?
    ) -> StalkerPage<StalkerVODItem> {
        var filtered = items
        if categoryID != "*" {
            filtered = filtered.filter { $0.categoryID == categoryID }
        }
        if let q = search?.nilIfBlank {
            filtered = filtered.filter { $0.name.localizedCaseInsensitiveContains(q) }
        }
        switch sortBy {
        case .added:
            break
        case .name:
            filtered.sort { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        case .rating:
            filtered.sort { (Double($0.effectiveRating ?? "0") ?? 0) > (Double($1.effectiveRating ?? "0") ?? 0) }
        }
        let pageSize = 48
        let safePage = max(1, page)
        let start = (safePage - 1) * pageSize
        guard start < filtered.count else {
            return StalkerPage(items: [], page: safePage, totalItems: filtered.count, maxPageItems: pageSize)
        }
        let end = min(start + pageSize, filtered.count)
        return StalkerPage(items: Array(filtered[start..<end]), page: safePage, totalItems: filtered.count, maxPageItems: pageSize)
    }
}
