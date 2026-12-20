import Foundation

public struct ResolvedSubtitle: Codable, Sendable, Hashable {
    public let url: URL
    public let label: String
    public let language: String?

    public init(url: URL, label: String, language: String? = nil) {
        self.url = url
        self.label = label
        self.language = language
    }
}

public struct ResolvedStream: Sendable, Hashable {
    public let url: URL
    public let headers: [String: String]
    public let alternateHeaders: [String: String]
    public let isLive: Bool
    public let isAudioOnly: Bool
    public let isSameHostAsPortal: Bool
    public let backupURLs: [URL]
    public let externalSubtitles: [ResolvedSubtitle]
    public let requiresSequentialOrigin: Bool
    public let declaredDurationSeconds: Double?
    public let activeSourceIndex: Int
    public let totalSources: Int

    public init(
        url: URL,
        headers: [String: String],
        alternateHeaders: [String: String],
        isLive: Bool,
        isAudioOnly: Bool,
        isSameHostAsPortal: Bool,
        backupURLs: [URL] = [],
        externalSubtitles: [ResolvedSubtitle] = [],
        requiresSequentialOrigin: Bool = false,
        declaredDurationSeconds: Double? = nil,
        activeSourceIndex: Int = 0,
        totalSources: Int = 0
    ) {
        self.url = url
        self.headers = headers
        self.alternateHeaders = alternateHeaders
        self.isLive = isLive
        self.isAudioOnly = isAudioOnly
        self.isSameHostAsPortal = isSameHostAsPortal
        self.backupURLs = backupURLs
        self.externalSubtitles = externalSubtitles
        self.requiresSequentialOrigin = requiresSequentialOrigin
        self.declaredDurationSeconds = declaredDurationSeconds
        self.activeSourceIndex = max(0, activeSourceIndex)
        self.totalSources = max(1, totalSources > 0 ? totalSources : 1 + backupURLs.count)
    }
}

public enum StalkerStreamResolver {
    private struct CreateLinkPayload {
        let urlString: String
        let subtitles: [ResolvedSubtitle]
    }

    /// Unwraps Stalker `<solution> <url>` prefixes (`ffrt`, `ffrt2`, `ffrt3`, `ffmpeg`, `auto`, `solution`, etc.)
    /// by splitting on the first space when a prefix precedes a URL/path.
    public static func unwrapCommandURL(_ rawCmd: String) -> String {
        let trimmed = rawCmd.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        if let firstSpace = trimmed.firstIndex(of: " ") {
            let prefix = trimmed[..<firstSpace].lowercased()
            let remainder = trimmed[trimmed.index(after: firstSpace)...]
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if !prefix.contains("://") && !remainder.isEmpty {
                return remainder
            }
        }
        return trimmed
    }

    /// True if stream URL is credential-safe relative to the portal URL:
    /// same host (including port change or `http -> https` upgrade), never a foreign host or `https -> http` downgrade.
    public static func isCredentialSafe(portalURL: String, streamURL: URL) -> Bool {
        let normalizedPortal = StalkerEndpointDiscovery.normalizeInputURL(portalURL)
        guard let portal = URL(string: normalizedPortal),
              let portalHost = portal.host?.lowercased(),
              let streamHost = streamURL.host?.lowercased() else {
            return false
        }
        guard portalHost == streamHost else { return false }
        let portalScheme = portal.scheme?.lowercased() ?? "http"
        let streamScheme = streamURL.scheme?.lowercased() ?? "http"
        if portalScheme == "https" && streamScheme == "http" {
            return false
        }
        return true
    }

    /// True if `raw` is already a directly playable external HTTP/HTTPS media URL (not a Stalker localhost/ch placeholder).
    public static func isDirectPlayableHTTPURL(_ raw: String) -> Bool {
        let unwrapped = unwrapCommandURL(raw)
        guard !unwrapped.isEmpty else { return false }
        let lowered = unwrapped.lowercased()
        guard lowered.hasPrefix("http://") || lowered.hasPrefix("https://") else {
            return false
        }
        let sanitized = sanitizeRawURLString(unwrapped)
        guard let url = URL(string: sanitized, encodingInvalidCharacters: false),
              let host = url.host?.lowercased(),
              !host.isEmpty else {
            return false
        }
        if host == "localhost" || host == "127.0.0.1" || host == "0.0.0.0" {
            return false
        }
        if lowered.contains("/ch/") {
            return false
        }
        return true
    }

    /// Builds primary + alternate playback HTTP headers.
    /// Same-host streams receive MAG portal headers; cross-origin streams receive credential-free headers.
    public static func buildPlaybackHeaders(
        portal: StalkerPortal,
        token: String?,
        streamURL: URL,
        channelHeaders: [String: String]? = nil
    ) -> (primary: [String: String], alternate: [String: String], isSameHost: Bool) {
        let sameHost = isCredentialSafe(portalURL: portal.effectivePortalBaseURL, streamURL: streamURL)
        let hw = StalkerIdentity.hardwareProfile(for: portal.stbType)

        var directProfile: [String: String] = [
            "User-Agent": portal.customUserAgent ?? StalkerIdentity.defaultStreamUserAgent,
            "Accept": "*/*",
            "Icy-MetaData": "1",
            "Connection": "keep-alive",
        ]

        var magProfile: [String: String] = [
            "User-Agent": portal.customUserAgent ?? hw.userAgent,
            "X-User-Agent": "Model: \(hw.model); Link: WiFi",
            "Accept": "*/*",
            "Connection": "keep-alive",
        ]

        if sameHost && portal.providerKind == .stalker {
            magProfile["Cookie"] = StalkerIdentity.buildCookieHeader(portal: portal)
            magProfile["Referer"] = portal.refererURLString
            if let token = token?.nilIfBlank {
                magProfile["Authorization"] = "Bearer \(token)"
            }
            if let sn = portal.serialNumber?.nilIfBlank {
                magProfile["SN"] = sn
            }
        }

        // Apply per-channel headers (e.g. M3U #EXTVLCOPT / #KODIPROP) with highest priority on primary.
        if let channelHeaders, !channelHeaders.isEmpty {
            for (k, v) in channelHeaders {
                directProfile[k] = v
                magProfile[k] = v
            }
        }

        if sameHost && portal.providerKind == .stalker {
            return (primary: magProfile, alternate: directProfile, isSameHost: true)
        } else {
            return (primary: directProfile, alternate: magProfile, isSameHost: false)
        }
    }

    /// Determines whether `create_link` must be called for a live channel.
    /// Temp links and `play_token` URLs expire quickly and must never be cached.
    public static func needsCreateLink(for channel: StalkerChannel) -> Bool {
        if channel.useHTTPTmpLink || channel.useLoadBalancing {
            return true
        }
        let unwrapped = unwrapCommandURL(channel.cmd)
        if unwrapped.isEmpty { return true }
        let lowered = unwrapped.lowercased()
        if lowered.contains("localhost/") || lowered.contains("127.0.0.1/") || lowered.contains("/ch/") || lowered.contains("play_token=") {
            return true
        }
        if !lowered.hasPrefix("http://") && !lowered.hasPrefix("https://") {
            return true
        }
        return false
    }

    public static func resolveLiveChannel(
        _ channel: StalkerChannel,
        preferredSourceIndex: Int = 0,
        validateReachability: Bool = false,
        session: StalkerSession
    ) async throws -> ResolvedStream {
        let portal = await session.portal
        let token = await session.currentToken

        let rawCandidates = channel.allStreamCommands
        let candidates = rawCandidates.isEmpty ? [channel.cmd] : rawCandidates
        let totalCount = max(1, candidates.count)
        let startIdx = ((preferredSourceIndex % totalCount) + totalCount) % totalCount
        let orderedIndices = validateReachability
            ? (0..<totalCount).map { (startIdx + $0) % totalCount }
            : [startIdx]

        if needsCreateLink(for: channel) {
            let shouldProbe = validateReachability && totalCount > 1
            let maxProbeCandidates = min(totalCount, 4)
            var lastError: Error?
            var probedCount = 0

            for (attemptOffset, candidateIdx) in orderedIndices.enumerated() {
                if shouldProbe && attemptOffset >= maxProbeCandidates {
                    break
                }
                let rawCandidate = candidates[candidateIdx].trimmingCharacters(in: .whitespacesAndNewlines)
                guard !rawCandidate.isEmpty else { continue }

                do {
                    let payload = try await callCreateLink(
                        type: channel.isRadio ? "radio" : "itv",
                        cmd: rawCandidate,
                        seriesParam: nil,
                        portalBaseURL: portal.effectivePortalBaseURL,
                        session: session
                    )
                    let streamURL = try makeStreamURL(from: payload.urlString, portalURL: portal.effectivePortalBaseURL)
                    let headerSet = buildPlaybackHeaders(
                        portal: portal,
                        token: token,
                        streamURL: streamURL,
                        channelHeaders: channel.customHeaders
                    )

                    var finalURL = streamURL
                    var finalHeaders = headerSet
                    var finalSubtitles = payload.subtitles

                    if shouldProbe {
                        probedCount += 1
                        let reachable = await session.httpClient.probeStreamReachability(
                            url: streamURL,
                            headers: headerSet.primary,
                            timeout: 2.6
                        )
                        if !reachable {
                            continue
                        }
                        // Pre-flight GET probing can consume single-use play_token links on strict
                        // Stalker/Ministra portals. Mint a fresh unconsumed token for the verified edge.
                        if LiveReconnectPolicy.hasEphemeralTokenQuery(streamURL),
                           let refreshed = try? await callCreateLink(
                               type: channel.isRadio ? "radio" : "itv",
                               cmd: rawCandidate,
                               seriesParam: nil,
                               portalBaseURL: portal.effectivePortalBaseURL,
                               session: session
                           ),
                           let freshURL = try? makeStreamURL(
                               from: refreshed.urlString,
                               portalURL: portal.effectivePortalBaseURL
                           ) {
                            finalURL = freshURL
                            finalHeaders = buildPlaybackHeaders(
                                portal: portal,
                                token: token,
                                streamURL: freshURL,
                                channelHeaders: channel.customHeaders
                            )
                            if !refreshed.subtitles.isEmpty {
                                finalSubtitles = refreshed.subtitles
                            }
                        }
                    }

                    return ResolvedStream(
                        url: finalURL,
                        headers: finalHeaders.primary,
                        alternateHeaders: finalHeaders.alternate,
                        isLive: true,
                        isAudioOnly: channel.isRadio,
                        isSameHostAsPortal: finalHeaders.isSameHost,
                        backupURLs: [],
                        externalSubtitles: finalSubtitles,
                        activeSourceIndex: candidateIdx,
                        totalSources: totalCount
                    )
                } catch {
                    lastError = error
                }
            }

            if shouldProbe && probedCount > 0 {
                throw StalkerError.streamResolutionFailed(
                    "Stream servers (1–\(probedCount) of \(totalCount)) did not respond (offline or timed out)."
                )
            }
            throw lastError ?? StalkerError.streamResolutionFailed("Unable to create live stream link.")
        }

        // Direct live URLs (no create_link needed): preserve ordering from preferredSourceIndex and validate if multi-mirror.
        var directEntries: [(index: Int, url: URL)] = []
        for idx in orderedIndices {
            let unwrapped = unwrapCommandURL(candidates[idx])
            if let url = try? makeStreamURL(from: unwrapped, portalURL: portal.effectivePortalBaseURL) {
                directEntries.append((idx, url))
            }
        }
        guard !directEntries.isEmpty else {
            throw StalkerError.streamResolutionFailed("Invalid live stream URL for \(channel.name).")
        }

        var chosenPosition = 0
        if validateReachability && directEntries.count > 1 {
            let maxDirectProbes = min(directEntries.count, 4)
            var foundHealthy = false
            for pos in 0..<maxDirectProbes {
                let candidateURL = directEntries[pos].url
                let headerSet = buildPlaybackHeaders(
                    portal: portal,
                    token: token,
                    streamURL: candidateURL,
                    channelHeaders: channel.customHeaders
                )
                if await session.httpClient.probeStreamReachability(
                    url: candidateURL,
                    headers: headerSet.primary,
                    timeout: 2.6
                ) {
                    chosenPosition = pos
                    foundHealthy = true
                    break
                }
            }
            if !foundHealthy {
                chosenPosition = 0
            }
        }

        let chosen = directEntries[chosenPosition]
        let headerSet = buildPlaybackHeaders(
            portal: portal,
            token: token,
            streamURL: chosen.url,
            channelHeaders: channel.customHeaders
        )
        return ResolvedStream(
            url: chosen.url,
            headers: headerSet.primary,
            alternateHeaders: headerSet.alternate,
            isLive: true,
            isAudioOnly: channel.isRadio,
            isSameHostAsPortal: headerSet.isSameHost,
            backupURLs: [],
            externalSubtitles: [],
            activeSourceIndex: chosen.index,
            totalSources: directEntries.count
        )
    }

    public static func resolveVODItem(
        _ item: StalkerVODItem,
        file: StalkerMediaFile? = nil,
        session: StalkerSession
    ) async throws -> ResolvedStream {
        let portal = await session.portal
        let token = await session.currentToken
        let portalBaseURL = portal.effectivePortalBaseURL
        let preferredType = item.sourceKind == .series ? "series" : "vod"

        var candidates: [CreateLinkPayload] = []
        var lastError: Error?

        if let file {
            do {
                let resolved = try await resolveFileCandidates(
                    file,
                    seriesParam: nil,
                    preferredType: preferredType,
                    portalBaseURL: portalBaseURL,
                    session: session
                )
                candidates.append(contentsOf: resolved)
            } catch {
                lastError = error
            }
        } else {
            let client = StalkerClient(session: session)
            let files = (try? await client.fetchVODFiles(
                movieID: item.id,
                seasonID: "0",
                episodeID: "0",
                sourceKind: item.sourceKind
            )) ?? []

            if !files.isEmpty {
                for mediaFile in files.prefix(4) {
                    do {
                        let resolved = try await resolveFileCandidates(
                            mediaFile,
                            seriesParam: nil,
                            preferredType: preferredType,
                            portalBaseURL: portalBaseURL,
                            session: session
                        )
                        candidates.append(contentsOf: resolved)
                    } catch {
                        lastError = error
                    }
                }
            }

            if isDirectPlayableHTTPURL(item.cmd) {
                candidates.append(CreateLinkPayload(urlString: unwrapCommandURL(item.cmd), subtitles: []))
            } else if candidates.isEmpty, !item.cmd.isEmpty {
                do {
                    let linked = try await callCreateLinkWithFallback(
                        preferredType: preferredType,
                        cmd: item.cmd,
                        seriesParam: nil,
                        portalBaseURL: portalBaseURL,
                        session: session
                    )
                    candidates.append(linked)
                } catch {
                    lastError = error
                }
            }
        }

        let (streamURL, backupURLs, subtitles) = try finalizeResolvedCandidates(
            candidates,
            portalURL: portalBaseURL,
            emptyError: lastError ?? StalkerError.streamResolutionFailed("Movie has no playable command or file.")
        )
        let headerSet = buildPlaybackHeaders(portal: portal, token: token, streamURL: streamURL)
        return ResolvedStream(
            url: streamURL,
            headers: headerSet.primary,
            alternateHeaders: headerSet.alternate,
            isLive: false,
            isAudioOnly: false,
            isSameHostAsPortal: headerSet.isSameHost,
            backupURLs: backupURLs,
            externalSubtitles: subtitles
        )
    }

    public static func resolveEpisode(
        _ episode: StalkerEpisode,
        file: StalkerMediaFile? = nil,
        session: StalkerSession
    ) async throws -> ResolvedStream {
        let portal = await session.portal
        let token = await session.currentToken
        let portalBaseURL = portal.effectivePortalBaseURL
        let preferredType = episode.effectiveSourceKind == .series ? "series" : "vod"

        var candidates: [CreateLinkPayload] = []
        var lastError: Error?

        if let file {
            do {
                let resolved = try await resolveFileCandidates(
                    file,
                    seriesParam: nil,
                    preferredType: preferredType,
                    portalBaseURL: portalBaseURL,
                    session: session
                )
                candidates.append(contentsOf: resolved)
            } catch {
                lastError = error
            }
        } else {
            if let providerEpisodeID = episode.providerEpisodeID?.nilIfBlank {
                let client = StalkerClient(session: session)
                let files = (try? await client.fetchVODFiles(
                    movieID: episode.seriesID,
                    seasonID: episode.seasonID,
                    episodeID: providerEpisodeID,
                    sourceKind: episode.effectiveSourceKind
                )) ?? []
                for mediaFile in files.prefix(4) {
                    do {
                        let resolved = try await resolveFileCandidates(
                            mediaFile,
                            seriesParam: nil,
                            preferredType: preferredType,
                            portalBaseURL: portalBaseURL,
                            session: session
                        )
                        candidates.append(contentsOf: resolved)
                    } catch {
                        lastError = error
                    }
                }
            }

            if isDirectPlayableHTTPURL(episode.cmd) {
                candidates.append(CreateLinkPayload(urlString: unwrapCommandURL(episode.cmd), subtitles: []))
            } else if candidates.isEmpty, !episode.cmd.isEmpty {
                do {
                    let linked = try await callCreateLinkWithFallback(
                        preferredType: preferredType,
                        cmd: episode.cmd,
                        seriesParam: episode.seriesParam,
                        portalBaseURL: portalBaseURL,
                        session: session
                    )
                    candidates.append(linked)
                } catch {
                    lastError = error
                }
            }
        }

        let (streamURL, backupURLs, subtitles) = try finalizeResolvedCandidates(
            candidates,
            portalURL: portalBaseURL,
            emptyError: lastError ?? StalkerError.streamResolutionFailed("Episode has no playable stream link.")
        )
        let headerSet = buildPlaybackHeaders(portal: portal, token: token, streamURL: streamURL)
        return ResolvedStream(
            url: streamURL,
            headers: headerSet.primary,
            alternateHeaders: headerSet.alternate,
            isLive: false,
            isAudioOnly: false,
            isSameHostAsPortal: headerSet.isSameHost,
            backupURLs: backupURLs,
            externalSubtitles: subtitles
        )
    }

    private static func finalizeResolvedCandidates(
        _ candidates: [CreateLinkPayload],
        portalURL: String,
        emptyError: Error
    ) throws -> (primary: URL, backups: [URL], subtitles: [ResolvedSubtitle]) {
        var urls: [URL] = []
        var seen: Set<String> = []
        var bestSubtitles: [ResolvedSubtitle] = []
        var parseError: Error?

        for payload in candidates {
            if bestSubtitles.isEmpty && !payload.subtitles.isEmpty {
                bestSubtitles = payload.subtitles
            }
            do {
                let parsed = try makeStreamURL(from: payload.urlString, portalURL: portalURL)
                if seen.insert(parsed.absoluteString).inserted {
                    urls.append(parsed)
                }
            } catch {
                parseError = error
            }
        }

        guard let primary = urls.first else {
            throw parseError ?? emptyError
        }
        return (primary, Array(urls.dropFirst()), bestSubtitles)
    }

    private static func callCreateLinkWithFallback(
        preferredType: String,
        cmd: String,
        seriesParam: Int?,
        portalBaseURL: String,
        session: StalkerSession
    ) async throws -> CreateLinkPayload {
        // Standard Stalker/Ministra create_link expects `type=vod`; try `vod` first and fall back to
        // `series` only if the item came from `type=series` and `vod` failed.
        do {
            return try await callCreateLink(
                type: "vod",
                cmd: cmd,
                seriesParam: seriesParam,
                portalBaseURL: portalBaseURL,
                session: session
            )
        } catch {
            if preferredType != "vod" {
                return try await callCreateLink(
                    type: preferredType,
                    cmd: cmd,
                    seriesParam: seriesParam,
                    portalBaseURL: portalBaseURL,
                    session: session
                )
            }
            throw error
        }
    }

    private static func resolveFileCandidates(
        _ file: StalkerMediaFile,
        seriesParam: Int?,
        preferredType: String,
        portalBaseURL: String,
        session: StalkerSession
    ) async throws -> [CreateLinkPayload] {
        let fileCmd = "/media/file_\(file.id).mpg"
        var out: [CreateLinkPayload] = []
        var lastError: Error?

        if file.requiresTempLink {
            do {
                let signed = try await callCreateLinkWithFallback(
                    preferredType: preferredType,
                    cmd: fileCmd,
                    seriesParam: seriesParam,
                    portalBaseURL: portalBaseURL,
                    session: session
                )
                out.append(signed)
            } catch {
                lastError = error
            }

            if !file.cmd.isEmpty && file.cmd != fileCmd {
                if isDirectPlayableHTTPURL(file.cmd) {
                    out.append(CreateLinkPayload(urlString: unwrapCommandURL(file.cmd), subtitles: []))
                } else if out.isEmpty {
                    do {
                        let alt = try await callCreateLinkWithFallback(
                            preferredType: preferredType,
                            cmd: file.cmd,
                            seriesParam: seriesParam,
                            portalBaseURL: portalBaseURL,
                            session: session
                        )
                        out.append(alt)
                    } catch {
                        lastError = error
                    }
                }
            }

            if !out.isEmpty { return out }
            throw lastError ?? StalkerError.streamResolutionFailed("Unable to mint temporary stream link.")
        }

        if isDirectPlayableHTTPURL(file.cmd) {
            let direct = unwrapCommandURL(file.cmd)
            let directHasToken = (try? makeStreamURL(from: direct, portalURL: portalBaseURL))
                .map(LiveReconnectPolicy.hasEphemeralTokenQuery) ?? false

            if directHasToken {
                out.append(CreateLinkPayload(urlString: direct, subtitles: []))
                return out
            }

            if !file.id.isEmpty,
               file.id.allSatisfy(\.isNumber),
               let signed = try? await callCreateLinkWithFallback(
                   preferredType: preferredType,
                   cmd: fileCmd,
                   seriesParam: seriesParam,
                   portalBaseURL: portalBaseURL,
                   session: session
               ),
               !signed.urlString.isEmpty {
                out.append(signed)
            }
            // Always retain the direct file URL as fallback in case create_link returned a dead proxy path.
            out.append(CreateLinkPayload(urlString: direct, subtitles: []))
            return out
        }

        let cmdToUse = file.cmd.nilIfBlank ?? fileCmd
        let linked = try await callCreateLinkWithFallback(
            preferredType: preferredType,
            cmd: cmdToUse,
            seriesParam: seriesParam,
            portalBaseURL: portalBaseURL,
            session: session
        )
        out.append(linked)
        if cmdToUse != fileCmd,
           !file.id.isEmpty,
           file.id.allSatisfy(\.isNumber),
           let alt = try? await callCreateLinkWithFallback(
               preferredType: preferredType,
               cmd: fileCmd,
               seriesParam: seriesParam,
               portalBaseURL: portalBaseURL,
               session: session
           ) {
            out.append(alt)
        }
        return out
    }

    private static func callCreateLink(
        type: String,
        cmd: String,
        seriesParam: Int?,
        portalBaseURL: String,
        session: StalkerSession
    ) async throws -> CreateLinkPayload {
        var params: [String: String] = [
            "type": type,
            "action": "create_link",
            "cmd": cmd,
            "forced_storage": "0",
            "disable_ad": "0",
            "download": "0",
            "force_ch_link_check": "0",
        ]
        if let seriesParam {
            params["series"] = String(seriesParam)
        } else {
            params["series"] = ""
        }

        let data = try await session.requestData(params: params, timeout: 30)
        let obj = try StalkerSession.parseJSONObject(from: data)
        if let js = obj["js"] as? [String: Any],
           let returnedCmd = (js["cmd"] as? String)?.nilIfBlank {
            let unwrapped = unwrapCommandURL(returnedCmd)
            guard !unwrapped.isEmpty else {
                throw StalkerError.streamResolutionFailed("Resolved stream command was blank.")
            }
            let subtitles = parseSubtitles(js["subtitles"], portalBaseURL: portalBaseURL)
            return CreateLinkPayload(urlString: unwrapped, subtitles: subtitles)
        }

        // Some Stalker/Ministra panels answer an expired STB session with HTTP 200 {"js": []}
        // or {"js": {"cmd": ""}} instead of plain-text "Authorization failed.". Re-handshake once.
        try await session.forceReauthenticate()
        let retryData = try await session.requestData(params: params, timeout: 30)
        let retryObj = try StalkerSession.parseJSONObject(from: retryData)
        guard let js = retryObj["js"] as? [String: Any],
              let returnedCmd = (js["cmd"] as? String)?.nilIfBlank else {
            throw StalkerError.streamResolutionFailed("Portal returned an empty stream link.")
        }

        let unwrapped = unwrapCommandURL(returnedCmd)
        guard !unwrapped.isEmpty else {
            throw StalkerError.streamResolutionFailed("Resolved stream command was blank.")
        }

        let subtitles = parseSubtitles(js["subtitles"], portalBaseURL: portalBaseURL)
        return CreateLinkPayload(urlString: unwrapped, subtitles: subtitles)
    }

    private static func parseSubtitles(_ raw: Any?, portalBaseURL: String) -> [ResolvedSubtitle] {
        guard let rows = raw as? [[String: Any]] else { return [] }
        var out: [ResolvedSubtitle] = []
        for (idx, row) in rows.enumerated() {
            let rawURL = (row["file"] as? String)?.nilIfBlank
                ?? (row["url"] as? String)?.nilIfBlank
                ?? (row["src"] as? String)?.nilIfBlank
            guard let rawURL,
                  let resolvedStr = StalkerEndpointDiscovery.resolveArtworkURL(raw: rawURL, portalURL: portalBaseURL),
                  let url = URL(string: resolvedStr) else {
                continue
            }
            let lang = (row["lang"] as? String)?.nilIfBlank ?? (row["language"] as? String)?.nilIfBlank
            let label = (row["title"] as? String)?.nilIfBlank
                ?? (row["label"] as? String)?.nilIfBlank
                ?? lang?.uppercased()
                ?? "Subtitle \(idx + 1)"
            out.append(ResolvedSubtitle(url: url, label: label, language: lang))
        }
        return out
    }

    /// Percent-encodes invalid URI characters (spaces, brackets `[`/`]` outside an IPv6 host,
    /// unsafe ASCII, and non-ASCII UTF-8 bytes) WITHOUT ever double-encoding existing `%HH` escapes.
    /// Prevents Swift's `URL(string:)` from corrupting `/Zee%20Telugu/Ep%209%20[1080p].mkv` into `%2520`.
    public static func sanitizeRawURLString(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }

        let bytes = Array(trimmed.utf8)
        let authorityBounds: Range<Int>? = {
            // Find `://` then extend until the first `/`, `?`, or `#`.
            guard bytes.count >= 4 else { return nil }
            for i in 0..<(bytes.count - 2) {
                if bytes[i] == 0x3A, bytes[i + 1] == 0x2F, bytes[i + 2] == 0x2F {
                    let start = i + 3
                    var end = start
                    while end < bytes.count {
                        let b = bytes[end]
                        if b == 0x2F || b == 0x3F || b == 0x23 { break }
                        end += 1
                    }
                    return start..<end
                }
            }
            return nil
        }()

        @inline(__always)
        func isASCIIHex(_ b: UInt8) -> Bool {
            (b >= 0x30 && b <= 0x39) || (b >= 0x41 && b <= 0x46) || (b >= 0x61 && b <= 0x66)
        }

        @inline(__always)
        func isAllowedURIByte(_ b: UInt8, inAuthority: Bool) -> Bool {
            // RFC 3986 unreserved: ALPHA / DIGIT / "-" / "." / "_" / "~"
            if (b >= 0x41 && b <= 0x5A) || (b >= 0x61 && b <= 0x7A) || (b >= 0x30 && b <= 0x39) {
                return true
            }
            switch b {
            case 0x2D, 0x2E, 0x5F, 0x7E, // - . _ ~
                 0x3A, 0x2F, 0x3F, 0x23, 0x40, // : / ? # @
                 0x21, 0x24, 0x26, 0x27, 0x28, 0x29, 0x2A, 0x2B, 0x2C, 0x3B, 0x3D: // ! $ & ' ( ) * + , ; =
                return true
            case 0x5B, 0x5D: // [ ] only allowed for IPv6 host literals in authority
                return inAuthority
            default:
                return false
            }
        }

        let hexDigits: [UInt8] = Array("0123456789ABCDEF".utf8)
        var outBytes: [UInt8] = []
        outBytes.reserveCapacity(bytes.count + 16)

        var i = 0
        while i < bytes.count {
            let b = bytes[i]
            if b == 0x25 { // '%'
                if i + 2 < bytes.count, isASCIIHex(bytes[i + 1]), isASCIIHex(bytes[i + 2]) {
                    outBytes.append(b)
                    outBytes.append(bytes[i + 1])
                    outBytes.append(bytes[i + 2])
                    i += 3
                    continue
                }
                outBytes.append(0x25)
                outBytes.append(0x32)
                outBytes.append(0x35)
                i += 1
                continue
            }

            let inAuthority = authorityBounds?.contains(i) ?? false
            if isAllowedURIByte(b, inAuthority: inAuthority) {
                outBytes.append(b)
            } else {
                outBytes.append(0x25)
                outBytes.append(hexDigits[Int(b >> 4)])
                outBytes.append(hexDigits[Int(b & 0x0F)])
            }
            i += 1
        }
        return String(decoding: outBytes, as: UTF8.self)
    }

    public static func makeStreamURL(from raw: String, portalURL: String) throws -> URL {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw StalkerError.streamResolutionFailed("Invalid stream URL: \(raw)")
        }

        // Resolve relative stream paths returned by some portals (e.g. `/media/123.mpg`) against portal origin.
        let candidateString: String
        if trimmed.hasPrefix("/") {
            let normalizedPortal = StalkerEndpointDiscovery.normalizeInputURL(portalURL)
            if let base = URL(string: normalizedPortal),
               let scheme = base.scheme,
               let host = base.host {
                let portPart = base.port.map { ":\($0)" } ?? ""
                candidateString = "\(scheme)://\(host)\(portPart)\(trimmed)"
            } else {
                throw StalkerError.streamResolutionFailed("Invalid stream URL: \(raw)")
            }
        } else {
            candidateString = trimmed
        }

        let sanitized = sanitizeRawURLString(candidateString)
        if let url = URL(string: sanitized, encodingInvalidCharacters: false),
           let scheme = url.scheme?.lowercased(),
           scheme == "http" || scheme == "https" || scheme == "rtmp" || scheme == "rtsp" || scheme == "udp" || scheme == "rtp" {
            return url
        }
        throw StalkerError.streamResolutionFailed("Invalid stream URL: \(raw)")
    }
}
