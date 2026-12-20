import Foundation

public struct M3UPlaylist: Sendable {
    public let xmltvURLs: [String]
    public let liveCategories: [StalkerCategory]
    public let liveChannels: [StalkerChannel]
    public let radioChannels: [StalkerChannel]
    public let vodCategories: [StalkerCategory]
    public let vodItems: [StalkerVODItem]
    public let seriesCategories: [StalkerCategory]
    public let seriesItems: [StalkerVODItem]
    public let seasonsBySeriesID: [String: [StalkerSeason]]
    public let episodesBySeasonID: [String: [StalkerEpisode]]

    public init(
        xmltvURLs: [String] = [],
        liveCategories: [StalkerCategory] = [],
        liveChannels: [StalkerChannel] = [],
        radioChannels: [StalkerChannel] = [],
        vodCategories: [StalkerCategory] = [],
        vodItems: [StalkerVODItem] = [],
        seriesCategories: [StalkerCategory] = [],
        seriesItems: [StalkerVODItem] = [],
        seasonsBySeriesID: [String: [StalkerSeason]] = [:],
        episodesBySeasonID: [String: [StalkerEpisode]] = [:]
    ) {
        self.xmltvURLs = xmltvURLs
        self.liveCategories = liveCategories
        self.liveChannels = liveChannels
        self.radioChannels = radioChannels
        self.vodCategories = vodCategories
        self.vodItems = vodItems
        self.seriesCategories = seriesCategories
        self.seriesItems = seriesItems
        self.seasonsBySeriesID = seasonsBySeriesID
        self.episodesBySeasonID = episodesBySeasonID
    }
}

/// High-throughput line-by-line M3U / M3U8 parser supporting `#EXTM3U` (`x-tvg-url`, `url-tvg`, catch-up),
/// `#EXTINF`, `#EXTGRP`, `#EXTVLCOPT`, `#KODIPROP`, and automatic Live / Radio / Movie / Series (`S01E01`) classification.
public enum M3UParser {
    private static let vodExtensions: Set<String> = ["mp4", "mkv", "avi", "m4v", "mov", "webm", "wmv", "flv"]

    public static func parse(data: Data, sourceBaseURL: String) -> M3UPlaylist {
        guard let text = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1) else {
            return M3UPlaylist()
        }
        return parse(text: text, sourceBaseURL: sourceBaseURL)
    }

    public static func parse(text: String, sourceBaseURL: String) -> M3UPlaylist {
        var xmltvURLs: [String] = []
        var globalCatchupMode: CatchupMode?
        var globalCatchupSource: String?
        var globalCatchupDays: Int?

        var pendingTitle: String = ""
        var pendingAttrs: [String: String] = [:]
        var pendingGroup: String?
        var pendingHeaders: [String: String] = [:]

        var liveCategoriesOrdered: [String] = []
        var liveCategoryMap: [String: StalkerCategory] = [:]
        var vodCategoriesOrdered: [String] = []
        var vodCategoryMap: [String: StalkerCategory] = [:]
        var seriesCategoriesOrdered: [String] = []
        var seriesCategoryMap: [String: StalkerCategory] = [:]

        var liveChannels: [StalkerChannel] = []
        var radioChannels: [StalkerChannel] = []
        var vodItems: [StalkerVODItem] = []

        // Series grouping accumulator: normalizedShowKey -> show + seasons + episodes
        var seriesOrder: [String] = []
        var seriesMeta: [String: (id: String, name: String, poster: String?, categoryID: String)] = [:]
        var seriesSeasons: [String: [Int: StalkerSeason]] = [:]
        var seasonEpisodes: [String: [StalkerEpisode]] = [:]

        var channelCounter = 0

        text.enumerateLines { rawLine, _ in
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !line.isEmpty else { return }

            if line.hasPrefix("#EXTM3U") {
                let attrs = parseAttributes(from: String(line.dropFirst(7)))
                if let tvgRaw = attrs["x-tvg-url"] ?? attrs["url-tvg"] {
                    for part in tvgRaw.split(separator: ",") {
                        let u = part.trimmingCharacters(in: .whitespacesAndNewlines)
                        if !u.isEmpty && !xmltvURLs.contains(u) {
                            xmltvURLs.append(u)
                        }
                    }
                }
                if let cRaw = attrs["catchup"] {
                    globalCatchupMode = parseCatchupMode(cRaw)
                }
                if let cSrc = attrs["catchup-source"]?.nilIfBlank {
                    globalCatchupSource = cSrc
                }
                if let cDays = attrs["catchup-days"].flatMap({ Int($0) }), cDays > 0 {
                    globalCatchupDays = cDays
                }
                return
            }

            if line.hasPrefix("#EXTINF:") {
                let payload = String(line.dropFirst(8))
                let (headerPart, titlePart) = splitExtInf(payload)
                pendingAttrs = parseAttributes(from: headerPart)
                pendingTitle = titlePart.trimmingCharacters(in: .whitespacesAndNewlines)
                if pendingTitle.isEmpty {
                    pendingTitle = pendingAttrs["tvg-name"]?.nilIfBlank ?? "Untitled Stream"
                }
                if let grp = pendingAttrs["group-title"]?.nilIfBlank {
                    pendingGroup = grp
                }
                return
            }

            if line.hasPrefix("#EXTGRP:") {
                let grp = String(line.dropFirst(8)).trimmingCharacters(in: .whitespacesAndNewlines)
                if !grp.isEmpty { pendingGroup = grp }
                return
            }

            if line.hasPrefix("#EXTVLCOPT:") {
                let opt = String(line.dropFirst(11)).trimmingCharacters(in: .whitespacesAndNewlines)
                if let eq = opt.firstIndex(of: "=") {
                    let key = opt[..<eq].trimmingCharacters(in: .whitespaces).lowercased()
                    let val = opt[opt.index(after: eq)...].trimmingCharacters(in: .whitespaces)
                    switch key {
                    case "http-user-agent": pendingHeaders["User-Agent"] = val
                    case "http-referrer", "http-referer": pendingHeaders["Referer"] = val
                    case "http-origin": pendingHeaders["Origin"] = val
                    case "http-cookie": pendingHeaders["Cookie"] = val
                    default: break
                    }
                }
                return
            }

            if line.hasPrefix("#KODIPROP:") {
                let prop = String(line.dropFirst(10)).trimmingCharacters(in: .whitespacesAndNewlines)
                if let eq = prop.firstIndex(of: "=") {
                    let key = prop[..<eq].trimmingCharacters(in: .whitespaces).lowercased()
                    let val = prop[prop.index(after: eq)...].trimmingCharacters(in: .whitespaces)
                    if key.contains("stream_headers") {
                        for pair in val.split(separator: "&") {
                            if let peq = pair.firstIndex(of: "=") {
                                let hk = String(pair[..<peq]).removingPercentEncoding ?? String(pair[..<peq])
                                let hv = String(pair[pair.index(after: peq)...]).removingPercentEncoding ?? String(pair[pair.index(after: peq)...])
                                if !hk.isEmpty { pendingHeaders[hk] = hv }
                            }
                        }
                    }
                }
                return
            }

            if line.hasPrefix("#") {
                return
            }

            // Stream URL line -> emit pending entry and reset state.
            defer {
                pendingTitle = ""
                pendingAttrs = [:]
                pendingGroup = nil
                pendingHeaders = [:]
            }

            let streamURL = line
            channelCounter += 1

            let title = pendingTitle.isEmpty ? "Stream \(channelCounter)" : pendingTitle
            let groupTitle = pendingGroup?.nilIfBlank ?? "General"
            let groupID = "grp:\(groupTitle.lowercased())"
            let isAdult = (pendingAttrs["censored"] == "1" || pendingAttrs["adult"] == "1" || looksAdult(groupTitle))
            let logo = StalkerEndpointDiscovery.resolveArtworkURL(
                raw: pendingAttrs["tvg-logo"]?.nilIfBlank,
                portalURL: sourceBaseURL
            )
            let tvgID = pendingAttrs["tvg-id"]?.nilIfBlank ?? pendingAttrs["channel-id"]?.nilIfBlank
            let chNo = pendingAttrs["tvg-chno"].flatMap { Int($0) } ?? channelCounter

            let isRadio = pendingAttrs["radio"]?.lowercased() == "true"
                || pendingAttrs["radio"] == "1"
                || groupTitle.lowercased().contains("radio")

            let urlExt = URL(string: streamURL)?.pathExtension.lowercased() ?? ""
            let isVODFileExt = vodExtensions.contains(urlExt)
            let lowerGroup = groupTitle.lowercased()

            // 1. Radio
            if isRadio {
                radioChannels.append(
                    StalkerChannel(
                        id: "m3u-rad-\(channelCounter)",
                        number: chNo,
                        name: title,
                        cmd: streamURL,
                        logo: logo,
                        categoryID: groupID,
                        isRadio: true,
                        epgChannelID: tvgID,
                        customHeaders: pendingHeaders.isEmpty ? nil : pendingHeaders
                    )
                )
                return
            }

            // 2. Series episode auto-detection (`Show Name S01E02` / `Show Name 1x02`)
            if let epMatch = parseEpisodeTitle(title),
               (isVODFileExt || lowerGroup.contains("series") || lowerGroup.contains("show") || lowerGroup.contains("vod")) {
                if seriesCategoryMap[groupID] == nil {
                    seriesCategoriesOrdered.append(groupID)
                    seriesCategoryMap[groupID] = StalkerCategory(
                        id: groupID,
                        title: groupTitle,
                        alias: groupTitle.lowercased(),
                        censored: isAdult,
                        kind: .series
                    )
                }

                let showKey = epMatch.showName.lowercased()
                let showID: String
                if let existing = seriesMeta[showKey] {
                    showID = existing.id
                } else {
                    showID = "m3u-ser-\(seriesOrder.count + 1)"
                    seriesOrder.append(showKey)
                    seriesMeta[showKey] = (id: showID, name: epMatch.showName, poster: logo, categoryID: groupID)
                }

                let seasonID = "\(showID)-s\(epMatch.season)"
                if seriesSeasons[showID]?[epMatch.season] == nil {
                    seriesSeasons[showID, default: [:]][epMatch.season] = StalkerSeason(
                        id: seasonID,
                        name: "Season \(epMatch.season)",
                        seasonNumber: epMatch.season,
                        cmd: "",
                        seriesID: showID,
                        embeddedEpisodes: [],
                        posterURL: logo,
                        sourceKind: .series
                    )
                }

                let ep = StalkerEpisode(
                    id: "\(showID):\(seasonID):\(epMatch.episode):\(channelCounter)",
                    name: epMatch.episodeTitle.nilIfBlank ?? "Episode \(epMatch.episode)",
                    episodeNumber: epMatch.episode,
                    seasonNumber: epMatch.season,
                    seasonID: seasonID,
                    seriesID: showID,
                    providerEpisodeID: nil,
                    sourceKind: .series,
                    cmd: streamURL,
                    seriesParam: epMatch.episode,
                    description: "",
                    durationMinutes: nil,
                    posterURL: logo
                )
                seasonEpisodes[seasonID, default: []].append(ep)
                return
            }

            // 3. VOD Movie detection
            let looksMovieGroup = (lowerGroup.contains("movie") || lowerGroup.contains("vod") || lowerGroup.contains("film"))
                && !lowerGroup.contains("24/7")
                && !lowerGroup.contains("24x7")
                && !lowerGroup.contains("live")
            if isVODFileExt || looksMovieGroup {
                if vodCategoryMap[groupID] == nil {
                    vodCategoriesOrdered.append(groupID)
                    vodCategoryMap[groupID] = StalkerCategory(
                        id: groupID,
                        title: groupTitle,
                        alias: groupTitle.lowercased(),
                        censored: isAdult,
                        kind: .movies
                    )
                }
                vodItems.append(
                    StalkerVODItem(
                        id: "m3u-vod-\(channelCounter)",
                        name: title,
                        description: "",
                        posterURL: logo,
                        backdropURL: logo,
                        year: extractYear(from: title),
                        categoryID: groupID,
                        cmd: streamURL,
                        isSeries: false,
                        embeddedEpisodes: [],
                        sourceKind: .movies
                    )
                )
                return
            }

            // 4. Live TV channel
            if liveCategoryMap[groupID] == nil {
                liveCategoriesOrdered.append(groupID)
                liveCategoryMap[groupID] = StalkerCategory(
                    id: groupID,
                    title: groupTitle,
                    alias: groupTitle.lowercased(),
                    censored: isAdult,
                    kind: .liveTV
                )
            }

            let entryCatchupMode = pendingAttrs["catchup"].flatMap { parseCatchupMode($0) } ?? globalCatchupMode
            let entryCatchupSource = pendingAttrs["catchup-source"]?.nilIfBlank ?? globalCatchupSource
            let entryCatchupDays = pendingAttrs["catchup-days"].flatMap { Int($0) }
                ?? pendingAttrs["tvg-rec"].flatMap { Int($0) }
                ?? globalCatchupDays
            let effectiveCatchupMode: CatchupMode?
            if let entryCatchupMode {
                effectiveCatchupMode = entryCatchupMode
            } else if entryCatchupSource != nil {
                effectiveCatchupMode = .defaultTemplate
            } else if let d = entryCatchupDays, d > 0 {
                effectiveCatchupMode = .shift
            } else {
                effectiveCatchupMode = nil
            }

            let archiveEnabled = effectiveCatchupMode != nil
            liveChannels.append(
                StalkerChannel(
                    id: tvgID ?? "m3u-ch-\(channelCounter)",
                    number: chNo,
                    name: title,
                    cmd: streamURL,
                    logo: logo,
                    categoryID: groupID,
                    useHTTPTmpLink: false,
                    useLoadBalancing: false,
                    archiveEnabled: archiveEnabled,
                    archiveDurationHours: (entryCatchupDays ?? (archiveEnabled ? 3 : 0)) * 24,
                    hd: title.uppercased().contains("HD") || title.uppercased().contains("4K"),
                    isRadio: false,
                    backupCmds: nil,
                    epgChannelID: tvgID,
                    customHeaders: pendingHeaders.isEmpty ? nil : pendingHeaders,
                    catchupType: effectiveCatchupMode,
                    catchupSource: entryCatchupSource,
                    catchupDays: entryCatchupDays
                )
            )
        }

        // Merge identical-name live channel mirrors in the same group into `backupCmds`,
        // and deduplicate channel IDs when genuinely distinct channels share a `tvg-id`.
        var mergedLiveChannels: [StalkerChannel] = []
        var mergeKeyToIndex: [String: Int] = [:]
        for ch in liveChannels {
            let normName = ch.name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let normEPG = ch.epgChannelID?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
            let mergeKey = "\(ch.categoryID)|\(normName)|\(normEPG)"
            if let existingIdx = mergeKeyToIndex[mergeKey] {
                let existing = mergedLiveChannels[existingIdx]
                let candidateCmd = ch.cmd.trimmingCharacters(in: .whitespacesAndNewlines)
                if !candidateCmd.isEmpty && !existing.allStreamCommands.contains(candidateCmd) {
                    var updatedBackups = existing.backupCmds ?? []
                    updatedBackups.append(candidateCmd)
                    mergedLiveChannels[existingIdx] = StalkerChannel(
                        id: existing.id,
                        number: existing.number,
                        name: existing.name,
                        cmd: existing.cmd,
                        logo: existing.logo ?? ch.logo,
                        categoryID: existing.categoryID,
                        useHTTPTmpLink: existing.useHTTPTmpLink,
                        useLoadBalancing: existing.useLoadBalancing,
                        archiveEnabled: existing.archiveEnabled || ch.archiveEnabled,
                        archiveDurationHours: max(existing.archiveDurationHours, ch.archiveDurationHours),
                        hd: existing.hd || ch.hd,
                        isRadio: existing.isRadio,
                        backupCmds: updatedBackups,
                        epgChannelID: existing.epgChannelID ?? ch.epgChannelID,
                        customHeaders: existing.customHeaders ?? ch.customHeaders,
                        catchupType: existing.catchupType ?? ch.catchupType,
                        catchupSource: existing.catchupSource ?? ch.catchupSource,
                        catchupDays: existing.catchupDays ?? ch.catchupDays
                    )
                }
            } else {
                mergeKeyToIndex[mergeKey] = mergedLiveChannels.count
                mergedLiveChannels.append(ch)
            }
        }

        var seenLiveIDs: Set<String> = []
        let uniqueLiveChannels: [StalkerChannel] = mergedLiveChannels.enumerated().map { idx, ch in
            if seenLiveIDs.insert(ch.id).inserted { return ch }
            return StalkerChannel(
                id: "\(ch.id)#\(idx)",
                number: ch.number,
                name: ch.name,
                cmd: ch.cmd,
                logo: ch.logo,
                categoryID: ch.categoryID,
                useHTTPTmpLink: ch.useHTTPTmpLink,
                useLoadBalancing: ch.useLoadBalancing,
                archiveEnabled: ch.archiveEnabled,
                archiveDurationHours: ch.archiveDurationHours,
                hd: ch.hd,
                isRadio: ch.isRadio,
                backupCmds: ch.backupCmds,
                epgChannelID: ch.epgChannelID,
                customHeaders: ch.customHeaders,
                catchupType: ch.catchupType,
                catchupSource: ch.catchupSource,
                catchupDays: ch.catchupDays
            )
        }

        // Build final Series items + sorted seasons/episodes.
        let builtSeriesItems: [StalkerVODItem] = seriesOrder.compactMap { key in
            guard let meta = seriesMeta[key] else { return nil }
            return StalkerVODItem(
                id: meta.id,
                name: meta.name,
                posterURL: meta.poster,
                backdropURL: meta.poster,
                year: extractYear(from: meta.name),
                categoryID: meta.categoryID,
                cmd: "",
                isSeries: true,
                embeddedEpisodes: [],
                sourceKind: .series
            )
        }
        var finalSeasonsBySeries: [String: [StalkerSeason]] = [:]
        for (showID, map) in seriesSeasons {
            finalSeasonsBySeries[showID] = map.values.sorted { $0.seasonNumber < $1.seasonNumber }
        }
        var finalEpisodesBySeason: [String: [StalkerEpisode]] = [:]
        for (seasonID, eps) in seasonEpisodes {
            finalEpisodesBySeason[seasonID] = eps.sorted { $0.episodeNumber < $1.episodeNumber }
        }

        return M3UPlaylist(
            xmltvURLs: xmltvURLs,
            liveCategories: liveCategoriesOrdered.compactMap { liveCategoryMap[$0] },
            liveChannels: uniqueLiveChannels,
            radioChannels: radioChannels,
            vodCategories: vodCategoriesOrdered.compactMap { vodCategoryMap[$0] },
            vodItems: vodItems,
            seriesCategories: seriesCategoriesOrdered.compactMap { seriesCategoryMap[$0] },
            seriesItems: builtSeriesItems,
            seasonsBySeriesID: finalSeasonsBySeries,
            episodesBySeasonID: finalEpisodesBySeason
        )
    }

    // MARK: - Line & Attribute Parsers

    /// Splits `#EXTINF:` payload into `(attributesPart, displayTitle)` respecting quotes around commas.
    private static func splitExtInf(_ payload: String) -> (String, String) {
        var inQuotes = false
        var commaIndex: String.Index?
        var idx = payload.startIndex
        while idx < payload.endIndex {
            let ch = payload[idx]
            if ch == "\"" {
                inQuotes.toggle()
            } else if ch == "," && !inQuotes {
                commaIndex = idx
                break
            }
            idx = payload.index(after: idx)
        }
        guard let commaIndex else { return (payload, "") }
        let header = String(payload[..<commaIndex])
        let title = String(payload[payload.index(after: commaIndex)...])
        return (header, title)
    }

    private static func parseAttributes(from raw: String) -> [String: String] {
        var attrs: [String: String] = [:]
        let chars = Array(raw)
        var i = 0
        while i < chars.count {
            while i < chars.count && (chars[i] == " " || chars[i] == "\t") { i += 1 }
            let keyStart = i
            while i < chars.count && chars[i] != "=" && chars[i] != " " && chars[i] != "\t" { i += 1 }
            guard i < chars.count && chars[i] == "=" else {
                while i < chars.count && chars[i] != " " { i += 1 }
                continue
            }
            let key = String(chars[keyStart..<i]).lowercased()
            i += 1 // skip '='
            var value = ""
            if i < chars.count && chars[i] == "\"" {
                i += 1
                let valStart = i
                while i < chars.count && chars[i] != "\"" { i += 1 }
                value = String(chars[valStart..<i])
                if i < chars.count && chars[i] == "\"" { i += 1 }
            } else {
                let valStart = i
                while i < chars.count && chars[i] != " " && chars[i] != "\t" { i += 1 }
                value = String(chars[valStart..<i])
            }
            if !key.isEmpty {
                attrs[key] = value
            }
        }
        return attrs
    }

    private static func parseCatchupMode(_ raw: String) -> CatchupMode? {
        switch raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "flussonic", "flussonic-hls", "flussonic-ts", "fs":
            return .flussonic
        case "append":
            return .append
        case "shift":
            return .shift
        case "xc":
            return .xtreamTimeshift
        case "default", "vod":
            return .defaultTemplate
        default:
            return nil
        }
    }

    private struct EpisodeMatch {
        let showName: String
        let season: Int
        let episode: Int
        let episodeTitle: String
    }

    // Matches "Show Name S01E02", "Show Name S01 E02 - Title", "Show Name 1x02".
    private static func parseEpisodeTitle(_ title: String) -> EpisodeMatch? {
        let sxeRegex = /(?i)^(.+?)[\s._-]+S(\d{1,2})\s*E(\d{1,3})(?:[\s._-]+(.*))?$/
        let xRegex = /(?i)^(.+?)[\s._-]+(\d{1,2})x(\d{1,3})(?:[\s._-]+(.*))?$/
        let matched: (rawName: Substring, rawSeason: Substring, rawEpisode: Substring, rawTail: Substring?)?
        if let m = title.wholeMatch(of: sxeRegex) {
            matched = (m.output.1, m.output.2, m.output.3, m.output.4)
        } else if let m = title.wholeMatch(of: xRegex) {
            matched = (m.output.1, m.output.2, m.output.3, m.output.4)
        } else {
            matched = nil
        }
        guard let matched else { return nil }

        let trimSet = CharacterSet(charactersIn: " -_")
        let showName = String(matched.rawName)
            .replacingOccurrences(of: ".", with: " ")
            .trimmingCharacters(in: trimSet)
        guard !showName.isEmpty,
              let season = Int(matched.rawSeason),
              let episode = Int(matched.rawEpisode) else {
            return nil
        }
        let tail = matched.rawTail.map { String($0).trimmingCharacters(in: trimSet) } ?? ""
        return EpisodeMatch(showName: showName, season: max(1, season), episode: max(1, episode), episodeTitle: tail)
    }

    private static func extractYear(from name: String) -> String? {
        name.firstMatch(of: /\b(?:19|20)\d{2}\b/).map { String($0.output) }
    }

    private static func looksAdult(_ text: String) -> Bool {
        let up = text.uppercased()
        return up.contains("XXX") || up.contains("ADULT") || up.contains("18+") || up.contains("PORN")
    }
}
