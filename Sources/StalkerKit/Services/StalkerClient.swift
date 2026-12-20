import Foundation

public struct StalkerClient: Sendable {
    public let session: StalkerSession

    public init(session: StalkerSession) {
        self.session = session
    }

    private func requestJSONObject(
        params: [String: String],
        timeout: TimeInterval? = nil
    ) async throws -> [String: Any] {
        let data = try await session.requestData(params: params, timeout: timeout)
        return try StalkerSession.parseJSONObject(from: data)
    }

    // MARK: - Live TV

    public func fetchLiveCategories() async throws -> [StalkerCategory] {
        let obj = try await requestJSONObject(params: [
            "type": "itv",
            "action": "get_genres",
        ])
        guard let list = obj["js"] as? [[String: Any]] else {
            return []
        }
        return list.compactMap { row in
            let id = Self.stringValue(row["id"])
            let title = Self.stringValue(row["title"]).nilIfBlank ?? Self.stringValue(row["name"]).nilIfBlank
            guard !id.isEmpty, let title else { return nil }
            return StalkerCategory(
                id: id,
                title: title,
                alias: Self.stringValue(row["alias"]),
                censored: Self.boolValue(row["censored"]),
                kind: .liveTV
            )
        }
    }

    public func fetchAllLiveChannels() async throws -> [StalkerChannel] {
        let portalURL = await session.portal.effectivePortalBaseURL
        if let obj = try? await requestJSONObject(params: [
            "type": "itv",
            "action": "get_all_channels",
        ], timeout: 30) {
            let rows = Self.extractArray(from: obj["js"])
            if !rows.isEmpty {
                return rows.compactMap { Self.parseChannel($0, portalURL: portalURL, isRadio: false) }
            }
        }

        // Fallback to paginated get_ordered_list (first 10 pages max to avoid hanging huge portals).
        var collected: [StalkerChannel] = []
        var page = 1
        while page <= 10 {
            let result = try await fetchLiveChannels(categoryID: "*", page: page)
            collected.append(contentsOf: result.items)
            if !result.hasMore || result.items.isEmpty { break }
            page += 1
        }
        return collected
    }

    public func fetchLiveChannels(
        categoryID: String = "*",
        page: Int = 1,
        search: String? = nil
    ) async throws -> StalkerPage<StalkerChannel> {
        let portalURL = await session.portal.effectivePortalBaseURL
        var params: [String: String] = [
            "type": "itv",
            "action": "get_ordered_list",
            "genre": categoryID,
            "p": String(max(1, page)),
            "sortby": "number",
            "fav": "0",
        ]
        if let search = search?.nilIfBlank {
            params["search"] = search
        }
        let obj = try await requestJSONObject(params: params)
        let (rows, total, maxPage) = Self.extractPage(from: obj["js"])
        let channels = rows.compactMap { Self.parseChannel($0, portalURL: portalURL, isRadio: false) }
        return StalkerPage(items: channels, page: page, totalItems: total, maxPageItems: maxPage)
    }

    // MARK: - EPG

    public func fetchBulkEPG(periodHours: Int = 4) async throws -> [String: [StalkerEPGProgram]] {
        let obj = try await requestJSONObject(params: [
            "type": "itv",
            "action": "get_epg_info",
            "period": String(max(1, periodHours)),
        ], timeout: 30)

        guard let js = obj["js"] as? [String: Any] else {
            return [:]
        }
        let rawMap = (js["data"] as? [String: Any]) ?? js
        let staleCutoff = Date().addingTimeInterval(-600)

        var result: [String: [StalkerEPGProgram]] = [:]
        result.reserveCapacity(min(rawMap.count, 1024))
        for (channelID, value) in rawMap {
            guard let programRows = value as? [[String: Any]] else { continue }
            let programs = programRows.compactMap { Self.parseEPGProgram($0, fallbackChannelID: channelID) }
                .filter { $0.endTime >= staleCutoff }
                .sorted { $0.startTime < $1.startTime }
            if !programs.isEmpty {
                result[channelID] = programs
            }
        }
        return result
    }

    public func fetchShortEPG(channelID: String, size: Int = 10) async throws -> [StalkerEPGProgram] {
        let obj = try await requestJSONObject(params: [
            "type": "itv",
            "action": "get_short_epg",
            "ch_id": channelID,
            "size": String(max(1, size)),
        ])
        let rows = Self.extractArray(from: obj["js"])
        return rows.compactMap { Self.parseEPGProgram($0, fallbackChannelID: channelID) }
            .sorted { $0.startTime < $1.startTime }
    }

    // MARK: - Movies (VOD)

    public func fetchVODCategories() async throws -> [StalkerCategory] {
        let obj = try await requestJSONObject(params: [
            "type": "vod",
            "action": "get_categories",
        ])
        return Self.parseCategories(obj["js"], kind: .movies)
    }

    public func fetchVODItems(
        categoryID: String = "*",
        page: Int = 1,
        sortBy: StalkerSortOrder = .added,
        search: String? = nil
    ) async throws -> StalkerPage<StalkerVODItem> {
        let portalURL = await session.portal.effectivePortalBaseURL
        var params: [String: String] = [
            "type": "vod",
            "action": "get_ordered_list",
            "category": categoryID,
            "p": String(max(1, page)),
            "sortby": sortBy.queryValue,
        ]
        if let search = search?.nilIfBlank {
            params["search"] = search
        }
        let obj = try await requestJSONObject(params: params)
        let (rows, total, maxPage) = Self.extractPage(from: obj["js"])
        let items = rows.compactMap { Self.parseVODItem($0, portalURL: portalURL, sourceKind: .movies) }
        return StalkerPage(items: items, page: page, totalItems: total, maxPageItems: maxPage)
    }

    // MARK: - Series (dedicated + lazy VOD is_series=1 + embedded series[])

    public func fetchSeriesCategories() async throws -> [StalkerCategory] {
        let obj = try await requestJSONObject(params: [
            "type": "series",
            "action": "get_categories",
        ])
        return Self.parseCategories(obj["js"], kind: .series)
    }

    public func fetchSeriesItems(
        categoryID: String = "*",
        page: Int = 1,
        sortBy: StalkerSortOrder = .added,
        search: String? = nil
    ) async throws -> StalkerPage<StalkerVODItem> {
        let portalURL = await session.portal.effectivePortalBaseURL
        var params: [String: String] = [
            "type": "series",
            "action": "get_ordered_list",
            "category": categoryID,
            "p": String(max(1, page)),
            "sortby": sortBy.queryValue,
        ]
        if let search = search?.nilIfBlank {
            params["search"] = search
        }
        let obj = try await requestJSONObject(params: params)
        let (rows, total, maxPage) = Self.extractPage(from: obj["js"])
        let items = rows.compactMap { Self.parseVODItem($0, portalURL: portalURL, sourceKind: .series) }
        return StalkerPage(items: items, page: page, totalItems: total, maxPageItems: maxPage)
    }

    /// Fetches playable file rows for a VOD movie (`seasonID = "0"`, `episodeID = "0"`) or a 3-level lazy series episode.
    public func fetchVODFiles(
        movieID: String,
        seasonID: String = "0",
        episodeID: String = "0",
        sourceKind: StalkerContentKind = .movies
    ) async throws -> [StalkerMediaFile] {
        let requestType = sourceKind == .series ? "series" : "vod"
        var obj = try await requestJSONObject(params: [
            "type": requestType,
            "action": "get_ordered_list",
            "movie_id": movieID,
            "season_id": seasonID,
            "episode_id": episodeID,
            "p": "1",
        ])
        var (rows, _, _) = Self.extractPage(from: obj["js"])
        if rows.isEmpty && requestType == "series" {
            if let vodObj = try? await requestJSONObject(params: [
                "type": "vod",
                "action": "get_ordered_list",
                "movie_id": movieID,
                "season_id": seasonID,
                "episode_id": episodeID,
                "p": "1",
            ]) {
                obj = vodObj
                (rows, _, _) = Self.extractPage(from: obj["js"])
            }
        }
        var files: [StalkerMediaFile] = []
        for (idx, row) in rows.enumerated() {
            let isFile = Self.boolValue(row["is_file"])
            let isSeason = Self.boolValue(row["is_season"])
            let isEpisode = Self.boolValue(row["is_episode"])
            let rawID = Self.stringValue(row["id"]).nilIfBlank ?? "file-\(idx + 1)"
            let rawCmd = Self.stringValue(row["cmd"]).nilIfBlank
            let name = Self.stringValue(row["name"]).nilIfBlank
                ?? Self.stringValue(row["title"]).nilIfBlank
                ?? "Stream \(idx + 1)"

            let tmpLink = Self.stringValue(row["tmp_link_type"]).nilIfBlank
                ?? (Self.boolValue(row["use_http_tmp_link"]) ? "tmp" : nil)

            if isFile {
                let effectiveCmd = rawCmd ?? "/media/file_\(rawID).mpg"
                files.append(StalkerMediaFile(id: rawID, name: name, cmd: effectiveCmd, tmpLinkType: tmpLink))
            } else if !isSeason && !isEpisode, let rawCmd {
                files.append(StalkerMediaFile(id: rawID, name: name, cmd: rawCmd, tmpLinkType: tmpLink))
            }
        }
        return files
    }

    public func fetchSeasons(for item: StalkerVODItem) async throws -> [StalkerSeason] {
        // Mode 3: VOD row with embedded `series: [1, 2, 3...]` -> synthetic Season 1.
        if !item.embeddedEpisodes.isEmpty && item.sourceKind == .movies {
            return [
                StalkerSeason(
                    id: "\(item.id)-s1",
                    name: "Season 1",
                    seasonNumber: 1,
                    cmd: item.cmd,
                    seriesID: item.id,
                    embeddedEpisodes: item.embeddedEpisodes,
                    posterURL: item.posterURL,
                    sourceKind: .movies
                ),
            ]
        }

        let portalURL = await session.portal.effectivePortalBaseURL
        var requestType = item.sourceKind == .series ? "series" : "vod"

        var seasons: [StalkerSeason] = []
        var seenIDs: Set<String> = []
        var page = 1

        while page <= 20 {
            var obj = try await requestJSONObject(params: [
                "type": requestType,
                "action": "get_ordered_list",
                "movie_id": item.id,
                "season_id": "0",
                "episode_id": "0",
                "p": String(page),
            ])

            var (rows, total, maxPage) = Self.extractPage(from: obj["js"])
            if rows.isEmpty && page == 1 && requestType == "series" {
                if let vodObj = try? await requestJSONObject(params: [
                    "type": "vod",
                    "action": "get_ordered_list",
                    "movie_id": item.id,
                    "season_id": "0",
                    "episode_id": "0",
                    "p": "1",
                ]) {
                    let vodPage = Self.extractPage(from: vodObj["js"])
                    if !vodPage.0.isEmpty {
                        requestType = "vod"
                        obj = vodObj
                        (rows, total, maxPage) = vodPage
                    }
                }
            }
            if rows.isEmpty { break }

            for row in rows {
                let fallbackIndex = seasons.count + 1
                let id = Self.stringValue(row["id"]).nilIfBlank ?? "\(item.id)-s\(fallbackIndex)"
                guard seenIDs.insert(id).inserted else { continue }
                let seasonNum = Self.optionalIntValue(row["season_number"])
                    ?? Self.optionalIntValue(row["series_number"])
                    ?? fallbackIndex
                let name = Self.stringValue(row["name"]).nilIfBlank ?? "Season \(seasonNum)"
                let cmd = Self.stringValue(row["cmd"]).nilIfBlank ?? item.cmd
                let embedded = Self.intArray(row["series"])
                let poster = StalkerEndpointDiscovery.resolveArtworkURL(
                    raw: Self.stringValue(row["screenshot_uri"]).nilIfBlank,
                    portalURL: portalURL
                ) ?? item.posterURL

                seasons.append(
                    StalkerSeason(
                        id: id,
                        name: name,
                        seasonNumber: seasonNum,
                        cmd: cmd,
                        seriesID: item.id,
                        embeddedEpisodes: embedded,
                        posterURL: poster,
                        sourceKind: item.sourceKind
                    )
                )
            }

            if maxPage <= 0 || page * maxPage >= total {
                break
            }
            page += 1
        }

        return seasons.sorted { $0.seasonNumber < $1.seasonNumber }
    }

    public func fetchEpisodes(for season: StalkerSeason, item: StalkerVODItem) async throws -> [StalkerEpisode] {
        // If season carries embedded episode numbers (`series: [1, 2, ...]`), construct episodes directly.
        if !season.embeddedEpisodes.isEmpty {
            return season.embeddedEpisodes.sorted().map { epNum in
                StalkerEpisode(
                    id: "\(item.id):\(season.id):\(epNum)",
                    name: "Episode \(epNum)",
                    episodeNumber: epNum,
                    seasonNumber: season.seasonNumber,
                    seasonID: season.id,
                    seriesID: item.id,
                    providerEpisodeID: nil,
                    sourceKind: season.sourceKind,
                    cmd: season.cmd.nilIfBlank ?? item.cmd,
                    seriesParam: epNum,
                    description: item.description,
                    durationMinutes: nil,
                    posterURL: season.posterURL ?? item.posterURL
                )
            }
        }

        let portalURL = await session.portal.effectivePortalBaseURL
        var requestType = season.sourceKind == .series ? "series" : "vod"

        var episodes: [StalkerEpisode] = []
        var seenIDs: Set<String> = []
        var page = 1

        while page <= 20 {
            var obj = try await requestJSONObject(params: [
                "type": requestType,
                "action": "get_ordered_list",
                "movie_id": item.id,
                "season_id": season.id,
                "episode_id": "0",
                "p": String(page),
            ])

            var (rows, total, maxPage) = Self.extractPage(from: obj["js"])
            if rows.isEmpty && page == 1 && requestType == "series" {
                if let vodObj = try? await requestJSONObject(params: [
                    "type": "vod",
                    "action": "get_ordered_list",
                    "movie_id": item.id,
                    "season_id": season.id,
                    "episode_id": "0",
                    "p": "1",
                ]) {
                    let vodPage = Self.extractPage(from: vodObj["js"])
                    if !vodPage.0.isEmpty {
                        requestType = "vod"
                        obj = vodObj
                        (rows, total, maxPage) = vodPage
                    }
                }
            }
            if rows.isEmpty { break }

            for row in rows {
                let fallbackNum = episodes.count + 1
                let epNum = Self.optionalIntValue(row["series_number"])
                    ?? Self.optionalIntValue(row["episode_number"])
                    ?? fallbackNum
                let rawProviderID = Self.stringValue(row["id"]).nilIfBlank
                let scopedID = "\(item.id):\(season.id):\(rawProviderID ?? "\(epNum)"):\(epNum)"
                guard seenIDs.insert(scopedID).inserted else { continue }

                let name = Self.stringValue(row["name"]).nilIfBlank ?? "Episode \(epNum)"
                let cmd = Self.stringValue(row["cmd"]).nilIfBlank ?? season.cmd
                let desc = Self.stringValue(row["description"])
                let duration = Self.optionalIntValue(row["time"])
                let poster = StalkerEndpointDiscovery.resolveArtworkURL(
                    raw: Self.stringValue(row["screenshot_uri"]).nilIfBlank,
                    portalURL: portalURL
                ) ?? season.posterURL ?? item.posterURL

                episodes.append(
                    StalkerEpisode(
                        id: scopedID,
                        name: name,
                        episodeNumber: epNum,
                        seasonNumber: season.seasonNumber,
                        seasonID: season.id,
                        seriesID: item.id,
                        providerEpisodeID: rawProviderID,
                        sourceKind: season.sourceKind,
                        cmd: cmd,
                        seriesParam: Self.optionalIntValue(row["series_number"]) ?? epNum,
                        description: desc,
                        durationMinutes: duration,
                        posterURL: poster
                    )
                )
            }

            if maxPage <= 0 || page * maxPage >= total {
                break
            }
            page += 1
        }

        return episodes.sorted { $0.episodeNumber < $1.episodeNumber }
    }

    // MARK: - Radio

    public func fetchRadioChannels(page: Int = 1, search: String? = nil) async throws -> StalkerPage<StalkerChannel> {
        let portalURL = await session.portal.effectivePortalBaseURL
        var params: [String: String] = [
            "type": "radio",
            "action": "get_ordered_list",
            "p": String(max(1, page)),
            "sortby": "number",
        ]
        if let search = search?.nilIfBlank {
            params["search"] = search
        }
        let obj = try await requestJSONObject(params: params)
        let (rows, total, maxPage) = Self.extractPage(from: obj["js"])
        let stations = rows.compactMap { Self.parseChannel($0, portalURL: portalURL, isRadio: true) }
        return StalkerPage(items: stations, page: page, totalItems: total, maxPageItems: maxPage)
    }

    // MARK: - Archive / Catch-Up Schedule

    private static let epgDayFormat = Date.VerbatimFormatStyle(
        format: "\(year: .padded(4))-\(month: .twoDigits)-\(day: .twoDigits)",
        locale: Locale(identifier: "en_US_POSIX"),
        timeZone: .autoupdatingCurrent,
        calendar: Calendar(identifier: .gregorian)
    )

    private static let stalkerDateStrategy = Date.ParseStrategy(
        format: "\(year: .padded(4))-\(month: .twoDigits)-\(day: .twoDigits) \(hour: .twoDigits(clock: .twentyFourHour, hourCycle: .zeroBased)):\(minute: .twoDigits):\(second: .twoDigits)",
        locale: Locale(identifier: "en_US_POSIX"),
        timeZone: .autoupdatingCurrent,
        calendar: Calendar(identifier: .gregorian),
        isLenient: false
    )

    /// Fetches full day EPG table (including archived past shows with `mark_archive: 1`) for a channel.
    public func fetchEPGDataTable(channelID: String, date: Date) async throws -> [StalkerEPGProgram] {
        let dateStr = Self.epgDayFormat.format(date)

        var programs: [StalkerEPGProgram] = []
        var seenIDs: Set<String> = []
        var page = 1

        while page <= 12 {
            let obj = try await requestJSONObject(params: [
                "type": "epg",
                "action": "get_simple_data_table",
                "ch_id": channelID,
                "date": dateStr,
                "p": String(page),
            ], timeout: 15)
            let (rows, total, maxPage) = Self.extractPage(from: obj["js"])
            if rows.isEmpty { break }

            for row in rows {
                if let prog = Self.parseEPGProgram(row, fallbackChannelID: channelID),
                   seenIDs.insert(prog.id).inserted {
                    programs.append(prog)
                }
            }
            if maxPage <= 0 || page * maxPage >= total {
                break
            }
            page += 1
        }
        return programs.sorted { $0.startTime < $1.startTime }
    }

    // MARK: - Parsing Helpers

    private static func parseCategories(_ js: Any?, kind: StalkerContentKind) -> [StalkerCategory] {
        guard let list = js as? [[String: Any]] else { return [] }
        return list.compactMap { row in
            let id = stringValue(row["id"])
            let title = stringValue(row["title"]).nilIfBlank ?? stringValue(row["name"]).nilIfBlank
            guard !id.isEmpty, let title else { return nil }
            return StalkerCategory(
                id: id,
                title: title,
                alias: stringValue(row["alias"]),
                censored: boolValue(row["censored"]),
                kind: kind
            )
        }
    }

    private static func parseChannel(_ row: [String: Any], portalURL: String, isRadio: Bool) -> StalkerChannel? {
        let id = stringValue(row["id"])
        let name = stringValue(row["name"]).nilIfBlank
        guard !id.isEmpty, let name else { return nil }

        let number = optionalIntValue(row["number"]) ?? 0
        let (cmd, backups) = extractChannelCommands(from: row)
        let logo = StalkerEndpointDiscovery.resolveArtworkURL(
            raw: stringValue(row["logo"]).nilIfBlank,
            portalURL: portalURL,
            isChannelLogo: true
        )
        let genreID = stringValue(row["tv_genre_id"]).nilIfBlank
            ?? stringValue(row["genre_id"]).nilIfBlank
            ?? "*"
        let archiveEnabled = boolValue(row["enable_tv_archive"]) || boolValue(row["tv_archive"])
        let archiveHours = optionalIntValue(row["tv_archive_duration"]) ?? 0
        let catchupDays: Int? = archiveHours > 0 ? max(1, archiveHours / 24) : (archiveEnabled ? 3 : nil)

        return StalkerChannel(
            id: id,
            number: number,
            name: name,
            cmd: cmd,
            logo: logo,
            categoryID: genreID,
            useHTTPTmpLink: boolValue(row["use_http_tmp_link"]),
            useLoadBalancing: boolValue(row["use_load_balancing"]),
            archiveEnabled: archiveEnabled,
            archiveDurationHours: archiveHours,
            hd: boolValue(row["hd"]),
            isRadio: isRadio,
            backupCmds: backups.isEmpty ? nil : backups,
            epgChannelID: stringValue(row["xmltv_id"]).nilIfBlank ?? id,
            customHeaders: nil,
            catchupType: archiveEnabled ? .stalkerArchive : nil,
            catchupSource: nil,
            catchupDays: catchupDays
        )
    }

    private static func extractChannelCommands(from row: [String: Any]) -> (primary: String, backups: [String]) {
        var all: [String] = []
        if let direct = stringValue(row["cmd"]).nilIfBlank {
            all.append(direct)
        }
        if let cmds = row["cmds"] as? [[String: Any]] {
            for entry in cmds {
                let candidate = stringValue(entry["url"]).nilIfBlank ?? stringValue(entry["cmd"]).nilIfBlank
                if let candidate, !all.contains(candidate) {
                    all.append(candidate)
                }
            }
        } else if let cmdStrings = row["cmds"] as? [String] {
            for raw in cmdStrings {
                if let candidate = raw.nilIfBlank, !all.contains(candidate) {
                    all.append(candidate)
                }
            }
        }
        guard let first = all.first else { return ("", []) }
        return (first, Array(all.dropFirst()))
    }

    private static func parseVODItem(
        _ row: [String: Any],
        portalURL: String,
        sourceKind: StalkerContentKind
    ) -> StalkerVODItem? {
        let id = stringValue(row["id"])
        let name = stringValue(row["name"]).nilIfBlank ?? stringValue(row["o_name"]).nilIfBlank
        guard !id.isEmpty, let name else { return nil }

        let poster = StalkerEndpointDiscovery.resolveArtworkURL(
            raw: stringValue(row["screenshot_uri"]).nilIfBlank
                ?? stringValue(row["poster"]).nilIfBlank
                ?? stringValue(row["pic"]).nilIfBlank,
            portalURL: portalURL
        )
        let backdrop = StalkerEndpointDiscovery.resolveArtworkURL(
            raw: stringValue(row["backdrop_uri"]).nilIfBlank,
            portalURL: portalURL
        ) ?? poster

        let isSeriesFlag = boolValue(row["is_series"])
        let embedded = intArray(row["series"])

        return StalkerVODItem(
            id: id,
            name: name,
            description: stringValue(row["description"]),
            posterURL: poster,
            backdropURL: backdrop,
            year: stringValue(row["year"]).nilIfBlank,
            director: stringValue(row["director"]).nilIfBlank,
            actors: stringValue(row["actors"]).nilIfBlank,
            genres: stringValue(row["genres_str"]).nilIfBlank ?? stringValue(row["genre"]).nilIfBlank,
            ratingIMDB: stringValue(row["rating_imdb"]).nilIfBlank,
            ratingKinopoisk: stringValue(row["rating_kinopoisk"]).nilIfBlank,
            durationMinutes: optionalIntValue(row["time"]),
            addedDate: stringValue(row["added"]).nilIfBlank,
            categoryID: stringValue(row["category_id"]).nilIfBlank ?? "*",
            cmd: stringValue(row["cmd"]),
            isSeries: isSeriesFlag || sourceKind == .series,
            embeddedEpisodes: embedded,
            sourceKind: sourceKind
        )
    }

    private static let placeholderEPGTitles: Set<String> = [
        "no information available",
        "no information",
        "no epg",
        "no data",
        "n/a",
        "-",
    ]

    private static func parseEPGProgram(_ row: [String: Any], fallbackChannelID: String) -> StalkerEPGProgram? {
        let title = stringValue(row["name"]).nilIfBlank ?? stringValue(row["title"]).nilIfBlank
        guard let title else { return nil }
        if placeholderEPGTitles.contains(title.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()) {
            return nil
        }

        let channelID = stringValue(row["ch_id"]).nilIfBlank ?? fallbackChannelID
        guard let start = parseDate(
            timestamp: row["start_timestamp"],
            dateString: row["time"]
        ) else {
            return nil
        }

        let end: Date
        if let parsedEnd = parseDate(timestamp: row["stop_timestamp"], dateString: row["time_to"]) {
            end = parsedEnd
        } else if let duration = optionalIntValue(row["duration"]), duration > 0 {
            end = start.addingTimeInterval(TimeInterval(duration))
        } else {
            end = start.addingTimeInterval(1800)
        }

        let id = stringValue(row["id"]).nilIfBlank ?? "\(channelID)-\(Int(start.timeIntervalSince1970))"
        let markArchive: Bool? = row["mark_archive"] != nil
            ? boolValue(row["mark_archive"])
            : (row["Mark_archive"] != nil ? boolValue(row["Mark_archive"]) : nil)

        return StalkerEPGProgram(
            id: id,
            channelID: channelID,
            title: title,
            description: stringValue(row["descr"]).nilIfBlank ?? stringValue(row["description"]),
            category: stringValue(row["category"]),
            startTime: start,
            endTime: end,
            markArchive: markArchive
        )
    }

    static func parseDate(timestamp: Any?, dateString: Any?) -> Date? {
        if let ts = optionalDoubleValue(timestamp), ts > 1_000_000_000 {
            return Date(timeIntervalSince1970: ts)
        }
        if let str = stringValue(dateString).nilIfBlank {
            if let d = try? stalkerDateStrategy.parse(str) {
                return d
            }
            if let iso = try? Date.ISO8601FormatStyle().parse(str) {
                return iso
            }
            if let isoFrac = try? Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse(str) {
                return isoFrac
            }
        }
        return nil
    }

    private static func extractArray(from js: Any?) -> [[String: Any]] {
        if let dict = js as? [String: Any], let data = dict["data"] as? [[String: Any]] {
            return data
        }
        if let list = js as? [[String: Any]] {
            return list
        }
        return []
    }

    private static func extractPage(from js: Any?) -> ([[String: Any]], Int, Int) {
        if let dict = js as? [String: Any] {
            let rows = (dict["data"] as? [[String: Any]]) ?? []
            let total = optionalIntValue(dict["total_items"]) ?? rows.count
            let maxPage = optionalIntValue(dict["max_page_items"]) ?? max(rows.count, 14)
            return (rows, total, maxPage)
        }
        if let list = js as? [[String: Any]] {
            return (list, list.count, max(list.count, 1))
        }
        return ([], 0, 0)
    }

    private static func stringValue(_ raw: Any?) -> String {
        if let str = raw as? String { return str }
        if let num = raw as? NSNumber {
            if CFGetTypeID(num) == CFBooleanGetTypeID() {
                return num.boolValue ? "1" : "0"
            }
            return num.stringValue
        }
        return ""
    }

    private static func optionalIntValue(_ raw: Any?) -> Int? {
        if let val = raw as? Int { return val }
        if let val = raw as? Double { return Int(val) }
        if let val = raw as? String {
            return Int(val.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        return nil
    }

    private static func optionalDoubleValue(_ raw: Any?) -> Double? {
        if let val = raw as? Double { return val }
        if let val = raw as? Int { return Double(val) }
        if let val = raw as? String {
            return Double(val.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        return nil
    }

    private static func boolValue(_ raw: Any?) -> Bool {
        if let val = raw as? Bool { return val }
        if let val = raw as? Int { return val == 1 }
        if let val = raw as? String {
            let norm = val.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            return norm == "1" || norm == "true" || norm == "yes"
        }
        return false
    }

    private static func intArray(_ raw: Any?) -> [Int] {
        if let ints = raw as? [Int] {
            return ints
        }
        if let anys = raw as? [Any] {
            return anys.compactMap { optionalIntValue($0) }
        }
        return []
    }
}
