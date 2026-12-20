import Foundation

/// Full Xtream Codes / Xtream-UI / XUI.one / 1-Stream client (`player_api.php`, live/VOD/series, EPG, timeshift).
public actor XtreamClient {
    public private(set) var portal: StalkerPortal
    public let httpClient: StalkerHTTPClient

    private var cachedBaseURL: String?
    private var cachedVODStreams: [StalkerVODItem]?
    private var cachedSeriesStreams: [StalkerVODItem]?
    private var cachedSeriesInfo: [String: (seasons: [StalkerSeason], episodesBySeason: [String: [StalkerEpisode]])] = [:]

    public init(portal: StalkerPortal, httpClient: StalkerHTTPClient = StalkerHTTPClient()) {
        self.portal = portal
        self.httpClient = httpClient
    }

    public func clearCaches() {
        cachedVODStreams = nil
        cachedSeriesStreams = nil
        cachedSeriesInfo.removeAll()
    }

    public static func normalizeServerBaseURL(_ raw: String) throws -> String {
        let normalized = StalkerEndpointDiscovery.normalizeInputURL(raw)
        guard let url = URL(string: normalized),
              let scheme = url.scheme?.lowercased(),
              (scheme == "http" || scheme == "https"),
              let host = url.host,
              !host.isEmpty else {
            throw StalkerError.invalidPortalURL(raw)
        }
        let portPart = url.port.map { ":\($0)" } ?? ""
        var path = url.path
        while path.hasSuffix("/") { path.removeLast() }
        let stripSuffixes = ["/player_api.php", "/panel_api.php", "/get.php", "/xmltv.php", "/c"]
        for suffix in stripSuffixes {
            if path.lowercased().hasSuffix(suffix) {
                path = String(path.dropLast(suffix.count))
                break
            }
        }
        while path.hasSuffix("/") { path.removeLast() }
        return "\(scheme)://\(host)\(portPart)\(path)"
    }

    private func credentials() throws -> (base: String, user: String, pass: String) {
        let base: String
        if let existing = cachedBaseURL {
            base = existing
        } else {
            base = try Self.normalizeServerBaseURL(portal.portalURL)
            cachedBaseURL = base
        }
        guard let user = portal.xtreamUsername?.nilIfBlank,
              let pass = portal.xtreamPassword?.nilIfBlank else {
            throw StalkerError.credentialsRequired
        }
        return (base, user, pass)
    }

    private func requestJSON(action: String? = nil, extraParams: [String: String] = [:], timeout: TimeInterval = 20) async throws -> Any {
        let (base, user, pass) = try credentials()
        var components = URLComponents(string: "\(base)/player_api.php")
        var items: [URLQueryItem] = [
            URLQueryItem(name: "username", value: user),
            URLQueryItem(name: "password", value: pass),
        ]
        if let action {
            items.append(URLQueryItem(name: "action", value: action))
        }
        for (k, v) in extraParams.sorted(by: { $0.key < $1.key }) {
            items.append(URLQueryItem(name: k, value: v))
        }
        components?.queryItems = items
        guard let url = components?.url else {
            throw StalkerError.invalidPortalURL(base)
        }

        let headers: [String: String] = [
            "User-Agent": portal.customUserAgent ?? StalkerIdentity.defaultStreamUserAgent,
            "Accept": "application/json,*/*",
        ]
        let response = try await httpClient.sendRaw(url: url, headers: headers, timeout: timeout)
        if response.statusCode == 401 || response.statusCode == 403 {
            throw StalkerError.authenticationFailed("Xtream server rejected credentials (HTTP \(response.statusCode)).")
        }
        if response.statusCode >= 400 {
            throw StalkerError.httpError(
                statusCode: response.statusCode,
                message: HTTPURLResponse.localizedString(forStatusCode: response.statusCode)
            )
        }
        guard let parsed = try? JSONSerialization.jsonObject(with: response.data) else {
            let preview = String(data: response.data.prefix(120), encoding: .utf8) ?? "<binary>"
            throw StalkerError.decodingError("Invalid Xtream JSON response: \(preview)")
        }
        return parsed
    }

    // MARK: - Auth

    public func connect() async throws -> StalkerConnectionResult {
        let raw = try await requestJSON(action: nil, timeout: 15)
        guard let root = raw as? [String: Any],
              let userInfo = root["user_info"] as? [String: Any] else {
            throw StalkerError.authenticationFailed("Server did not return a valid Xtream user_info payload.")
        }

        let authInt = Self.intValue(userInfo["auth"])
        let statusStr = Self.stringValue(userInfo["status"]).nilIfBlank ?? "Active"
        let msg = Self.stringValue(userInfo["message"]).nilIfBlank
        if authInt == 0 || statusStr.lowercased() == "banned" || statusStr.lowercased() == "expired" || statusStr.lowercased() == "disabled" {
            throw StalkerError.authenticationFailed(msg ?? "Xtream account status: \(statusStr).")
        }

        let serverInfo = root["server_info"] as? [String: Any] ?? [:]
        var resolvedBase = try Self.normalizeServerBaseURL(portal.portalURL)
        // Upgrade/resolve base URL if server_info advertises canonical host/port.
        if let srvURL = Self.stringValue(serverInfo["url"]).nilIfBlank,
           let srvProto = Self.stringValue(serverInfo["server_protocol"]).nilIfBlank {
            let portKey = srvProto.lowercased() == "https" ? "https_port" : "port"
            let portVal = Self.stringValue(serverInfo[portKey]).nilIfBlank
            let defaultPort = srvProto.lowercased() == "https" ? "443" : "80"
            let portPart = (portVal != nil && portVal != defaultPort) ? ":\(portVal!)" : ""
            if URL(string: "\(srvProto)://\(srvURL)\(portPart)") != nil,
               let inputHost = URL(string: resolvedBase)?.host?.lowercased(),
               inputHost == srvURL.lowercased() {
                resolvedBase = "\(srvProto)://\(srvURL)\(portPart)"
            }
        }
        cachedBaseURL = resolvedBase

        let expFormatted = Self.formatUnixExpiry(userInfo["exp_date"])
        let activeCons = Self.intValue(userInfo["active_cons"])
        let maxCons = Self.intValue(userInfo["max_connections"])
        let serverTZ = Self.stringValue(serverInfo["timezone"]).nilIfBlank ?? "UTC"

        let account = StalkerAccountInfo(
            mac: nil,
            holderName: Self.stringValue(userInfo["username"]).nilIfBlank ?? portal.xtreamUsername,
            expirationDate: expFormatted,
            tariffPlan: Self.boolValue(userInfo["is_trial"]) ? "Trial" : "Xtream Subscription",
            status: statusStr,
            accountBalance: nil,
            activeConnections: activeCons,
            maxConnections: maxCons,
            parentalPassword: nil,
            serverTimezone: serverTZ,
            rawFields: [:]
        )

        portal.resolvedEndpointURL = resolvedBase
        portal.accountInfo = account
        portal.lastConnectedAt = Date()

        return StalkerConnectionResult(
            resolvedEndpointURL: resolvedBase,
            mode: .full,
            token: nil,
            watchdogTimeoutSeconds: 0,
            accountInfo: account
        )
    }

    public func defaultXMLTVURL() -> String? {
        guard let (base, user, pass) = try? credentials() else { return nil }
        let encU = Self.urlPathSegment(user)
        let encP = Self.urlPathSegment(pass)
        return "\(base)/xmltv.php?username=\(encU)&password=\(encP)"
    }

    // MARK: - Live TV

    public func fetchLiveCategories() async throws -> [StalkerCategory] {
        let raw = try await requestJSON(action: "get_live_categories")
        guard let rows = raw as? [[String: Any]] else { return [] }
        return rows.compactMap { row in
            let id = Self.stringValue(row["category_id"]).nilIfBlank
            let name = Self.stringValue(row["category_name"]).nilIfBlank
            guard let id, let name else { return nil }
            return StalkerCategory(
                id: id,
                title: name,
                alias: name.lowercased(),
                censored: Self.looksAdultCategory(name),
                kind: .liveTV
            )
        }
    }

    public func fetchAllLiveChannels() async throws -> [StalkerChannel] {
        let (base, user, pass) = try credentials()
        let encU = Self.urlPathSegment(user)
        let encP = Self.urlPathSegment(pass)
        let primaryExt = portal.xtreamPreferHLS ? "m3u8" : "ts"
        let backupExt = portal.xtreamPreferHLS ? "ts" : "m3u8"

        let raw = try await requestJSON(action: "get_live_streams", timeout: 30)
        guard let rows = raw as? [[String: Any]] else { return [] }

        return rows.enumerated().compactMap { idx, row in
            let id = Self.stringValue(row["stream_id"]).nilIfBlank
            let name = Self.stringValue(row["name"]).nilIfBlank
            guard let id, let name else { return nil }
            let num = Self.intValue(row["num"]) ?? (idx + 1)
            let catID = Self.stringValue(row["category_id"]).nilIfBlank ?? "*"
            let logo = StalkerEndpointDiscovery.resolveArtworkURL(
                raw: Self.stringValue(row["stream_icon"]).nilIfBlank,
                portalURL: base
            )
            let epgID = Self.stringValue(row["epg_channel_id"]).nilIfBlank ?? id
            let hasArchive = Self.boolValue(row["tv_archive"])
            let archiveDays = Self.intValue(row["tv_archive_duration"]) ?? 0
            let isRadio = Self.stringValue(row["stream_type"]).lowercased().contains("radio")

            let primaryURL = "\(base)/live/\(encU)/\(encP)/\(id).\(primaryExt)"
            let backupURL = "\(base)/live/\(encU)/\(encP)/\(id).\(backupExt)"

            return StalkerChannel(
                id: id,
                number: num,
                name: name,
                cmd: primaryURL,
                logo: logo,
                categoryID: catID,
                useHTTPTmpLink: false,
                useLoadBalancing: false,
                archiveEnabled: hasArchive,
                archiveDurationHours: archiveDays * 24,
                hd: name.uppercased().contains("HD") || name.uppercased().contains("4K"),
                isRadio: isRadio,
                backupCmds: [backupURL],
                epgChannelID: epgID,
                customHeaders: nil,
                catchupType: hasArchive ? .xtreamTimeshift : nil,
                catchupSource: nil,
                catchupDays: hasArchive ? max(1, archiveDays) : nil
            )
        }
    }

    // MARK: - Movies (VOD)

    public func fetchVODCategories() async throws -> [StalkerCategory] {
        let raw = try await requestJSON(action: "get_vod_categories")
        guard let rows = raw as? [[String: Any]] else { return [] }
        return rows.compactMap { row in
            let id = Self.stringValue(row["category_id"]).nilIfBlank
            let name = Self.stringValue(row["category_name"]).nilIfBlank
            guard let id, let name else { return nil }
            return StalkerCategory(
                id: id,
                title: name,
                alias: name.lowercased(),
                censored: Self.looksAdultCategory(name),
                kind: .movies
            )
        }
    }

    public func fetchVODItems(
        categoryID: String = "*",
        page: Int = 1,
        sortBy: StalkerSortOrder = .added,
        search: String? = nil
    ) async throws -> StalkerPage<StalkerVODItem> {
        let allItems: [StalkerVODItem]
        if let cached = cachedVODStreams {
            allItems = cached
        } else {
            let (base, user, pass) = try credentials()
            let encU = Self.urlPathSegment(user)
            let encP = Self.urlPathSegment(pass)
            let raw = try await requestJSON(action: "get_vod_streams", timeout: 30)
            let rows = (raw as? [[String: Any]]) ?? []
            allItems = rows.compactMap { row in
                let id = Self.stringValue(row["stream_id"]).nilIfBlank
                let name = Self.stringValue(row["name"]).nilIfBlank
                guard let id, let name else { return nil }
                let ext = Self.stringValue(row["container_extension"]).nilIfBlank ?? "mp4"
                let poster = StalkerEndpointDiscovery.resolveArtworkURL(
                    raw: Self.stringValue(row["stream_icon"]).nilIfBlank,
                    portalURL: base
                )
                let rating = Self.stringValue(row["rating"]).nilIfBlank
                    ?? Self.stringValue(row["rating_5based"]).nilIfBlank
                let added = Self.stringValue(row["added"]).nilIfBlank
                let catID = Self.stringValue(row["category_id"]).nilIfBlank ?? "*"
                let streamURL = "\(base)/movie/\(encU)/\(encP)/\(id).\(ext)"
                return StalkerVODItem(
                    id: id,
                    name: name,
                    description: Self.stringValue(row["plot"]),
                    posterURL: poster,
                    backdropURL: poster,
                    year: Self.extractYear(from: name) ?? Self.stringValue(row["year"]).nilIfBlank,
                    ratingIMDB: rating,
                    addedDate: added,
                    categoryID: catID,
                    cmd: streamURL,
                    isSeries: false,
                    embeddedEpisodes: [],
                    sourceKind: .movies
                )
            }
            cachedVODStreams = allItems
        }

        return Self.sliceAndSort(items: allItems, categoryID: categoryID, page: page, sortBy: sortBy, search: search)
    }

    public func fetchVODDetail(for item: StalkerVODItem) async -> StalkerVODItem {
        guard let raw = try? await requestJSON(action: "get_vod_info", extraParams: ["vod_id": item.id], timeout: 15),
              let root = raw as? [String: Any],
              let info = root["info"] as? [String: Any] else {
            return item
        }
        let base = cachedBaseURL ?? portal.portalURL
        let backdropArr = info["backdrop_path"] as? [String]
        let backdrop = StalkerEndpointDiscovery.resolveArtworkURL(raw: backdropArr?.first, portalURL: base) ?? item.backdropURL
        let poster = StalkerEndpointDiscovery.resolveArtworkURL(raw: Self.stringValue(info["movie_image"]).nilIfBlank, portalURL: base) ?? item.posterURL
        let durationSecs = Self.intValue(info["duration_secs"])
        let mins = durationSecs.map { max(1, $0 / 60) } ?? item.durationMinutes

        return StalkerVODItem(
            id: item.id,
            name: item.name,
            description: Self.stringValue(info["plot"]).nilIfBlank ?? Self.stringValue(info["description"]).nilIfBlank ?? item.description,
            posterURL: poster,
            backdropURL: backdrop,
            year: Self.stringValue(info["releasedate"]).prefix(4).description.nilIfBlank ?? item.year,
            director: Self.stringValue(info["director"]).nilIfBlank ?? item.director,
            actors: Self.stringValue(info["cast"]).nilIfBlank ?? Self.stringValue(info["actors"]).nilIfBlank ?? item.actors,
            genres: Self.stringValue(info["genre"]).nilIfBlank ?? item.genres,
            ratingIMDB: Self.stringValue(info["rating"]).nilIfBlank ?? item.ratingIMDB,
            ratingKinopoisk: item.ratingKinopoisk,
            durationMinutes: mins,
            addedDate: item.addedDate,
            categoryID: item.categoryID,
            cmd: item.cmd,
            isSeries: false,
            embeddedEpisodes: [],
            sourceKind: .movies
        )
    }

    // MARK: - Series

    public func fetchSeriesCategories() async throws -> [StalkerCategory] {
        let raw = try await requestJSON(action: "get_series_categories")
        guard let rows = raw as? [[String: Any]] else { return [] }
        return rows.compactMap { row in
            let id = Self.stringValue(row["category_id"]).nilIfBlank
            let name = Self.stringValue(row["category_name"]).nilIfBlank
            guard let id, let name else { return nil }
            return StalkerCategory(
                id: id,
                title: name,
                alias: name.lowercased(),
                censored: Self.looksAdultCategory(name),
                kind: .series
            )
        }
    }

    public func fetchSeriesItems(
        categoryID: String = "*",
        page: Int = 1,
        sortBy: StalkerSortOrder = .added,
        search: String? = nil
    ) async throws -> StalkerPage<StalkerVODItem> {
        let allItems: [StalkerVODItem]
        if let cached = cachedSeriesStreams {
            allItems = cached
        } else {
            let (base, _, _) = try credentials()
            let raw = try await requestJSON(action: "get_series", timeout: 30)
            let rows = (raw as? [[String: Any]]) ?? []
            allItems = rows.compactMap { row in
                let id = Self.stringValue(row["series_id"]).nilIfBlank
                let name = Self.stringValue(row["name"]).nilIfBlank
                guard let id, let name else { return nil }
                let poster = StalkerEndpointDiscovery.resolveArtworkURL(
                    raw: Self.stringValue(row["cover"]).nilIfBlank,
                    portalURL: base
                )
                let backdropArr = row["backdrop_path"] as? [String]
                let backdrop = StalkerEndpointDiscovery.resolveArtworkURL(raw: backdropArr?.first, portalURL: base) ?? poster
                let catID = Self.stringValue(row["category_id"]).nilIfBlank ?? "*"
                let release = Self.stringValue(row["releaseDate"]).nilIfBlank ?? Self.stringValue(row["release_date"]).nilIfBlank
                let year = release.map { String($0.prefix(4)) } ?? Self.extractYear(from: name)
                return StalkerVODItem(
                    id: id,
                    name: name,
                    description: Self.stringValue(row["plot"]),
                    posterURL: poster,
                    backdropURL: backdrop,
                    year: year,
                    director: Self.stringValue(row["director"]).nilIfBlank,
                    actors: Self.stringValue(row["cast"]).nilIfBlank,
                    genres: Self.stringValue(row["genre"]).nilIfBlank,
                    ratingIMDB: Self.stringValue(row["rating"]).nilIfBlank,
                    addedDate: Self.stringValue(row["last_modified"]).nilIfBlank,
                    categoryID: catID,
                    cmd: "",
                    isSeries: true,
                    embeddedEpisodes: [],
                    sourceKind: .series
                )
            }
            cachedSeriesStreams = allItems
        }

        return Self.sliceAndSort(items: allItems, categoryID: categoryID, page: page, sortBy: sortBy, search: search)
    }

    public func fetchSeasons(for item: StalkerVODItem) async throws -> [StalkerSeason] {
        if let cached = cachedSeriesInfo[item.id] {
            return cached.seasons
        }
        let loaded = try await loadSeriesInfo(for: item)
        cachedSeriesInfo[item.id] = loaded
        return loaded.seasons
    }

    public func fetchEpisodes(for season: StalkerSeason, item: StalkerVODItem) async throws -> [StalkerEpisode] {
        if let cached = cachedSeriesInfo[item.id] {
            return cached.episodesBySeason[season.id] ?? []
        }
        let loaded = try await loadSeriesInfo(for: item)
        cachedSeriesInfo[item.id] = loaded
        return loaded.episodesBySeason[season.id] ?? []
    }

    private func loadSeriesInfo(for item: StalkerVODItem) async throws -> (seasons: [StalkerSeason], episodesBySeason: [String: [StalkerEpisode]]) {
        let (base, user, pass) = try credentials()
        let encU = Self.urlPathSegment(user)
        let encP = Self.urlPathSegment(pass)

        let raw = try await requestJSON(action: "get_series_info", extraParams: ["series_id": item.id], timeout: 20)
        guard let root = raw as? [String: Any] else {
            return ([], [:])
        }

        // Episodes can be either `{ "1": [ep, ...], "2": [...] }` or `[ [ep, ...], ... ]`.
        var rawEpisodesBySeasonNum: [Int: [[String: Any]]] = [:]
        if let dict = root["episodes"] as? [String: Any] {
            for (k, v) in dict {
                if let list = v as? [[String: Any]] {
                    let sNum = Int(k.trimmingCharacters(in: .whitespacesAndNewlines)) ?? 1
                    rawEpisodesBySeasonNum[sNum, default: []].append(contentsOf: list)
                }
            }
        } else if let arr = root["episodes"] as? [[[String: Any]]] {
            for (idx, list) in arr.enumerated() {
                rawEpisodesBySeasonNum[idx + 1] = list
            }
        }

        let seasonMetaList = (root["seasons"] as? [[String: Any]]) ?? []
        var seasonMetaByNum: [Int: [String: Any]] = [:]
        for row in seasonMetaList {
            if let num = Self.intValue(row["season_number"]) {
                seasonMetaByNum[num] = row
            }
        }

        var seasons: [StalkerSeason] = []
        var episodesBySeason: [String: [StalkerEpisode]] = [:]

        for sNum in rawEpisodesBySeasonNum.keys.sorted() {
            let meta = seasonMetaByNum[sNum]
            let sID = "\(item.id)-s\(sNum)"
            let sName = Self.stringValue(meta?["name"]).nilIfBlank ?? "Season \(sNum)"
            let sPoster = StalkerEndpointDiscovery.resolveArtworkURL(
                raw: Self.stringValue(meta?["cover"]).nilIfBlank,
                portalURL: base
            ) ?? item.posterURL

            seasons.append(
                StalkerSeason(
                    id: sID,
                    name: sName,
                    seasonNumber: sNum,
                    cmd: "",
                    seriesID: item.id,
                    embeddedEpisodes: [],
                    posterURL: sPoster,
                    sourceKind: .series
                )
            )

            let epRows = rawEpisodesBySeasonNum[sNum] ?? []
            let eps: [StalkerEpisode] = epRows.enumerated().compactMap { idx, row in
                let epID = Self.stringValue(row["id"]).nilIfBlank ?? "\(sNum)-\(idx + 1)"
                let epNum = Self.intValue(row["episode_num"]) ?? (idx + 1)
                let title = Self.stringValue(row["title"]).nilIfBlank ?? "Episode \(epNum)"
                let ext = Self.stringValue(row["container_extension"]).nilIfBlank ?? "mp4"
                let info = row["info"] as? [String: Any] ?? [:]
                let desc = Self.stringValue(info["plot"])
                let durSecs = Self.intValue(info["duration_secs"])
                let poster = StalkerEndpointDiscovery.resolveArtworkURL(
                    raw: Self.stringValue(info["movie_image"]).nilIfBlank,
                    portalURL: base
                ) ?? sPoster
                let url = "\(base)/series/\(encU)/\(encP)/\(epID).\(ext)"
                return StalkerEpisode(
                    id: "\(item.id):\(sID):\(epID):\(epNum)",
                    name: title,
                    episodeNumber: epNum,
                    seasonNumber: sNum,
                    seasonID: sID,
                    seriesID: item.id,
                    providerEpisodeID: epID,
                    sourceKind: .series,
                    cmd: url,
                    seriesParam: epNum,
                    description: desc,
                    durationMinutes: durSecs.map { max(1, $0 / 60) },
                    posterURL: poster
                )
            }.sorted { $0.episodeNumber < $1.episodeNumber }

            episodesBySeason[sID] = eps
        }

        return (seasons, episodesBySeason)
    }

    // MARK: - EPG (Short + Simple Data Table for Catch-Up)

    public func fetchShortEPG(streamID: String, limit: Int = 10) async throws -> [StalkerEPGProgram] {
        let raw = try await requestJSON(
            action: "get_short_epg",
            extraParams: ["stream_id": streamID, "limit": String(max(1, limit))],
            timeout: 15
        )
        return Self.parseEPGListings(raw, channelID: streamID, offsetMinutes: portal.epgTimeOffsetMinutes)
    }

    public func fetchSimpleDataTable(streamID: String) async throws -> [StalkerEPGProgram] {
        let raw = try await requestJSON(
            action: "get_simple_data_table",
            extraParams: ["stream_id": streamID],
            timeout: 20
        )
        return Self.parseEPGListings(raw, channelID: streamID, offsetMinutes: portal.epgTimeOffsetMinutes)
    }

    // MARK: - Stream URL Resolution

    public func resolveLiveChannel(_ channel: StalkerChannel, preferredSourceIndex: Int = 0) throws -> ResolvedStream {
        let commands = channel.allStreamCommands
        let allURLs: [(index: Int, url: URL)] = commands.enumerated().compactMap { idx, raw in
            guard let url = try? StalkerStreamResolver.makeStreamURL(from: raw, portalURL: portal.effectivePortalBaseURL) else {
                return nil
            }
            return (idx, url)
        }
        guard !allURLs.isEmpty else {
            let fallback = try StalkerStreamResolver.makeStreamURL(from: channel.cmd, portalURL: portal.effectivePortalBaseURL)
            let headers = StalkerStreamResolver.buildPlaybackHeaders(
                portal: portal,
                token: nil,
                streamURL: fallback,
                channelHeaders: channel.customHeaders
            )
            return ResolvedStream(
                url: fallback,
                headers: headers.primary,
                alternateHeaders: headers.alternate,
                isLive: true,
                isAudioOnly: channel.isRadio,
                isSameHostAsPortal: headers.isSameHost,
                backupURLs: [],
                activeSourceIndex: 0,
                totalSources: 1
            )
        }
        let start = ((preferredSourceIndex % allURLs.count) + allURLs.count) % allURLs.count
        let primary = allURLs[start]
        let headers = StalkerStreamResolver.buildPlaybackHeaders(
            portal: portal,
            token: nil,
            streamURL: primary.url,
            channelHeaders: channel.customHeaders
        )
        return ResolvedStream(
            url: primary.url,
            headers: headers.primary,
            alternateHeaders: headers.alternate,
            isLive: true,
            isAudioOnly: channel.isRadio,
            isSameHostAsPortal: headers.isSameHost,
            backupURLs: [],
            activeSourceIndex: primary.index,
            totalSources: allURLs.count
        )
    }

    public func resolveVOD(_ item: StalkerVODItem) throws -> ResolvedStream {
        let streamURL = try StalkerStreamResolver.makeStreamURL(from: item.cmd, portalURL: portal.effectivePortalBaseURL)
        let headers = StalkerStreamResolver.buildPlaybackHeaders(portal: portal, token: nil, streamURL: streamURL)
        return ResolvedStream(
            url: streamURL,
            headers: headers.primary,
            alternateHeaders: headers.alternate,
            isLive: false,
            isAudioOnly: false,
            isSameHostAsPortal: headers.isSameHost
        )
    }

    public func resolveEpisode(_ episode: StalkerEpisode) throws -> ResolvedStream {
        let streamURL = try StalkerStreamResolver.makeStreamURL(from: episode.cmd, portalURL: portal.effectivePortalBaseURL)
        let headers = StalkerStreamResolver.buildPlaybackHeaders(portal: portal, token: nil, streamURL: streamURL)
        return ResolvedStream(
            url: streamURL,
            headers: headers.primary,
            alternateHeaders: headers.alternate,
            isLive: false,
            isAudioOnly: false,
            isSameHostAsPortal: headers.isSameHost
        )
    }

    public func buildTimeshiftURLs(channelID: String, program: StalkerEPGProgram) throws -> (primary: URL, backup: URL?) {
        let (base, user, pass) = try credentials()
        let encU = Self.urlPathSegment(user)
        let encP = Self.urlPathSegment(pass)
        let durationMinutes = max(1, Int(ceil(program.duration / 60.0)))

        let tz = TimeZone(identifier: portal.accountInfo?.serverTimezone ?? "UTC") ?? TimeZone(secondsFromGMT: 0) ?? .gmt
        let startStr = Date.VerbatimFormatStyle(
            format: "\(year: .padded(4))-\(month: .twoDigits)-\(day: .twoDigits):\(hour: .twoDigits(clock: .twentyFourHour, hourCycle: .zeroBased))-\(minute: .twoDigits)",
            locale: Locale(identifier: "en_US_POSIX"),
            timeZone: tz,
            calendar: Calendar(identifier: .gregorian)
        ).format(program.startTime)

        let ext = portal.xtreamPreferHLS ? "m3u8" : "ts"
        let primaryStr = "\(base)/timeshift/\(encU)/\(encP)/\(durationMinutes)/\(startStr)/\(channelID).\(ext)"
        let backupStr = "\(base)/streaming/timeshift.php?username=\(encU)&password=\(encP)&stream=\(channelID)&start=\(startStr)&duration=\(durationMinutes)"

        let primary = try StalkerStreamResolver.makeStreamURL(from: primaryStr, portalURL: base)
        let backup = try? StalkerStreamResolver.makeStreamURL(from: backupStr, portalURL: base)
        return (primary, backup)
    }

    // MARK: - Helpers

    private static func sliceAndSort(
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
            filtered.sort { (Int($0.addedDate ?? "0") ?? 0) > (Int($1.addedDate ?? "0") ?? 0) }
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
        return StalkerPage(
            items: Array(filtered[start..<end]),
            page: safePage,
            totalItems: filtered.count,
            maxPageItems: pageSize
        )
    }

    private static func parseEPGListings(_ raw: Any, channelID: String, offsetMinutes: Int) -> [StalkerEPGProgram] {
        guard let root = raw as? [String: Any],
              let rows = root["epg_listings"] as? [[String: Any]] else {
            return []
        }
        let shift = TimeInterval(offsetMinutes * 60)
        return rows.compactMap { row in
            let rawTitle = stringValue(row["title"])
            let title = decodeMaybeBase64(rawTitle).nilIfBlank
            guard let title else { return nil }
            let lowered = title.lowercased()
            if lowered == "no information available" || lowered == "no epg" { return nil }

            let rawDesc = stringValue(row["description"])
            let desc = decodeMaybeBase64(rawDesc)

            guard let startTS = doubleValue(row["start_timestamp"]),
                  let stopTS = doubleValue(row["stop_timestamp"]),
                  startTS > 1_000_000_000 else {
                return nil
            }
            let start = Date(timeIntervalSince1970: startTS).addingTimeInterval(shift)
            let end = Date(timeIntervalSince1970: stopTS).addingTimeInterval(shift)
            let id = stringValue(row["id"]).nilIfBlank ?? "\(channelID)-\(Int(startTS))"
            let hasArchive: Bool? = row["has_archive"] != nil ? boolValue(row["has_archive"]) : nil

            return StalkerEPGProgram(
                id: id,
                channelID: channelID,
                title: title,
                description: desc,
                category: "",
                startTime: start,
                endTime: end,
                markArchive: hasArchive
            )
        }.sorted { $0.startTime < $1.startTime }
    }

    /// Xtream `get_short_epg` / `get_simple_data_table` base64-encode title & description strings.
    public static func decodeMaybeBase64(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 4,
              trimmed.count % 4 == 0,
              !trimmed.contains(" "),
              let data = Data(base64Encoded: trimmed),
              let decoded = String(data: data, encoding: .utf8),
              !decoded.isEmpty else {
            return raw
        }
        // Reject decoded strings containing non-printable control characters (false positive on plain words).
        let printable = decoded.unicodeScalars.allSatisfy { scalar in
            scalar == "\n" || scalar == "\r" || scalar == "\t" || scalar.value >= 0x20
        }
        return printable ? decoded : raw
    }

    private static let expiryDateFormat = Date.VerbatimFormatStyle(
        format: "\(day: .twoDigits).\(month: .twoDigits).\(year: .padded(4))",
        locale: Locale(identifier: "en_US_POSIX"),
        timeZone: .autoupdatingCurrent,
        calendar: Calendar(identifier: .gregorian)
    )

    static func formatUnixExpiry(_ raw: Any?) -> String? {
        guard let ts = doubleValue(raw), ts > 1_000_000_000 else {
            if let str = stringValue(raw).nilIfBlank, str.lowercased() != "null", str != "0" {
                return str
            }
            return nil
        }
        let date = Date(timeIntervalSince1970: ts)
        let formattedDate = expiryDateFormat.format(date)
        let days = Int(ceil(date.timeIntervalSinceNow / 86400.0))
        return days >= 0 ? "\(formattedDate) (\(days) days)" : "\(formattedDate) (Expired)"
    }

    private static func urlPathSegment(_ raw: String) -> String {
        var allowed = CharacterSet.urlPathAllowed
        allowed.remove(charactersIn: "/?&=#+")
        return raw.addingPercentEncoding(withAllowedCharacters: allowed) ?? raw
    }

    private static func extractYear(from name: String) -> String? {
        name.firstMatch(of: /\b(?:19|20)\d{2}\b/).map { String($0.output) }
    }

    private static func looksAdultCategory(_ title: String) -> Bool {
        let up = title.uppercased()
        return up.contains("XXX") || up.contains("ADULT") || up.contains("18+") || up.contains("PORN")
    }

    private static func stringValue(_ raw: Any?) -> String {
        if let str = raw as? String { return str }
        if let num = raw as? NSNumber {
            if CFGetTypeID(num) == CFBooleanGetTypeID() { return num.boolValue ? "1" : "0" }
            return num.stringValue
        }
        return ""
    }

    private static func intValue(_ raw: Any?) -> Int? {
        if let v = raw as? Int { return v }
        if let v = raw as? Double { return Int(v) }
        if let v = raw as? String { return Int(v.trimmingCharacters(in: .whitespacesAndNewlines)) }
        return nil
    }

    private static func doubleValue(_ raw: Any?) -> Double? {
        if let v = raw as? Double { return v }
        if let v = raw as? Int { return Double(v) }
        if let v = raw as? String { return Double(v.trimmingCharacters(in: .whitespacesAndNewlines)) }
        return nil
    }

    private static func boolValue(_ raw: Any?) -> Bool {
        if let v = raw as? Bool { return v }
        if let v = raw as? Int { return v == 1 }
        if let v = raw as? String {
            let n = v.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            return n == "1" || n == "true" || n == "yes"
        }
        return false
    }
}
