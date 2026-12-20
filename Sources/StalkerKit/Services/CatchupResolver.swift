import Foundation

/// Universal Catch-Up / Timeshift stream resolver supporting Stalker `tv_archive`, Xtream `/timeshift/...`,
/// and all M3U catch-up standards (`flussonic`, `append`, `shift`, `default`/`vod`).
public enum CatchupResolver {
    public static func resolveCatchup(
        channel: StalkerChannel,
        program: StalkerEPGProgram,
        portal: StalkerPortal,
        coordinator: IPTVProviderCoordinator
    ) async throws -> ResolvedStream {
        let mode = effectiveCatchupMode(channel: channel, portal: portal)

        switch mode {
        case .stalkerArchive:
            guard let session = await coordinator.activeStalkerSession() else {
                throw StalkerError.streamResolutionFailed("Stalker session is not connected.")
            }
            return try await resolveStalkerArchive(channel: channel, program: program, session: session)

        case .xtreamTimeshift:
            guard let client = await coordinator.activeXtreamClient() else {
                throw StalkerError.streamResolutionFailed("Xtream client is not connected.")
            }
            let urls = try await client.buildTimeshiftURLs(channelID: channel.id, program: program)
            let headers = StalkerStreamResolver.buildPlaybackHeaders(
                portal: portal,
                token: nil,
                streamURL: urls.primary,
                channelHeaders: channel.customHeaders
            )
            let isTS = urls.primary.pathExtension.lowercased() == "ts"
            return ResolvedStream(
                url: urls.primary,
                headers: headers.primary,
                alternateHeaders: headers.alternate,
                isLive: false,
                isAudioOnly: channel.isRadio,
                isSameHostAsPortal: headers.isSameHost,
                backupURLs: urls.backup.map { [$0] } ?? [],
                requiresSequentialOrigin: isTS,
                declaredDurationSeconds: max(program.duration, 60)
            )

        case .flussonic, .append, .shift, .defaultTemplate:
            let (primaryStr, backupStr) = buildM3UCatchupURLStrings(
                mode: mode,
                baseStreamURL: StalkerStreamResolver.unwrapCommandURL(channel.cmd),
                catchupSource: channel.catchupSource,
                start: program.startTime,
                end: program.endTime
            )
            let primaryURL = try StalkerStreamResolver.makeStreamURL(
                from: primaryStr,
                portalURL: portal.effectivePortalBaseURL
            )
            let backupURLs = backupStr.flatMap {
                try? StalkerStreamResolver.makeStreamURL(from: $0, portalURL: portal.effectivePortalBaseURL)
            }.map { [$0] } ?? []
            let headers = StalkerStreamResolver.buildPlaybackHeaders(
                portal: portal,
                token: nil,
                streamURL: primaryURL,
                channelHeaders: channel.customHeaders
            )
            let isTS = primaryURL.pathExtension.lowercased() == "ts"
            return ResolvedStream(
                url: primaryURL,
                headers: headers.primary,
                alternateHeaders: headers.alternate,
                isLive: false,
                isAudioOnly: channel.isRadio,
                isSameHostAsPortal: headers.isSameHost,
                backupURLs: backupURLs,
                requiresSequentialOrigin: isTS,
                declaredDurationSeconds: max(program.duration, 60)
            )
        }
    }

    public static func effectiveCatchupMode(channel: StalkerChannel, portal: StalkerPortal) -> CatchupMode {
        if let explicit = channel.catchupType {
            return explicit
        }
        switch portal.providerKind {
        case .stalker: return .stalkerArchive
        case .xtream: return .xtreamTimeshift
        case .m3u: return channel.catchupSource != nil ? .defaultTemplate : .shift
        }
    }

    // MARK: - Stalker `tv_archive/create_link`

    private static func resolveStalkerArchive(
        channel: StalkerChannel,
        program: StalkerEPGProgram,
        session: StalkerSession
    ) async throws -> ResolvedStream {
        let portal = await session.portal
        let token = await session.currentToken

        let programID = program.id
        let candidates = [
            "auto /media/\(programID).mpg",
            "/media/\(programID).mpg",
        ]

        var resolvedURLString: String?
        var lastError: Error?

        for cmd in candidates {
            do {
                let data = try await session.requestData(params: [
                    "type": "tv_archive",
                    "action": "create_link",
                    "cmd": cmd,
                    "forced_storage": "",
                    "disable_ad": "0",
                    "download": "0",
                    "force_ch_link_check": "0",
                ], timeout: 25)
                let obj = try StalkerSession.parseJSONObject(from: data)
                if let js = obj["js"] as? [String: Any],
                   let returnedCmd = (js["cmd"] as? String)?.nilIfBlank {
                    let unwrapped = StalkerStreamResolver.unwrapCommandURL(returnedCmd)
                    if !unwrapped.isEmpty {
                        resolvedURLString = unwrapped
                        break
                    }
                }
            } catch {
                lastError = error
            }
        }

        guard let resolvedURLString else {
            throw lastError ?? StalkerError.streamResolutionFailed("Portal did not return a Catch-Up archive stream link.")
        }

        let streamURL = try StalkerStreamResolver.makeStreamURL(
            from: resolvedURLString,
            portalURL: portal.effectivePortalBaseURL
        )
        let headers = StalkerStreamResolver.buildPlaybackHeaders(
            portal: portal,
            token: token,
            streamURL: streamURL,
            channelHeaders: channel.customHeaders
        )
        let isTS = streamURL.pathExtension.lowercased() == "ts"
        return ResolvedStream(
            url: streamURL,
            headers: headers.primary,
            alternateHeaders: headers.alternate,
            isLive: false,
            isAudioOnly: channel.isRadio,
            isSameHostAsPortal: headers.isSameHost,
            requiresSequentialOrigin: isTS,
            declaredDurationSeconds: max(program.duration, 60)
        )
    }

    // MARK: - M3U Catch-Up Template Expansion

    public static func buildM3UCatchupURLStrings(
        mode: CatchupMode,
        baseStreamURL: String,
        catchupSource: String?,
        start: Date,
        end: Date,
        now: Date = Date()
    ) -> (primary: String, backup: String?) {
        let startEpoch = Int(start.timeIntervalSince1970)
        let endEpoch = Int(end.timeIntervalSince1970)
        let durationSec = max(60, endEpoch - startEpoch)
        let nowEpoch = Int(now.timeIntervalSince1970)

        if let template = catchupSource?.nilIfBlank {
            let expanded = expandCatchupTemplate(
                template,
                start: start,
                end: end,
                now: now
            )
            if expanded.lowercased().hasPrefix("http://") || expanded.lowercased().hasPrefix("https://") {
                return (expanded, nil)
            }
            // Append template fragment (`?utc=...` or `&utc=...` or path suffix) to live URL.
            if expanded.hasPrefix("?") && baseStreamURL.contains("?") {
                return (baseStreamURL + "&" + expanded.dropFirst(), nil)
            }
            return (baseStreamURL + expanded, nil)
        }

        switch mode {
        case .flussonic:
            // Standard Flussonic URL rewrite: `.../index.m3u8` -> `.../index-<utc>-<dur>.m3u8` (backup `archive-<utc>-<dur>.m3u8`).
            let parts = baseStreamURL.split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false)
            let pathPart = String(parts[0])
            let querySuffix = parts.count > 1 ? "?\(parts[1])" : ""
            if pathPart.lowercased().hasSuffix("/index.m3u8") {
                let prefix = String(pathPart.dropLast("/index.m3u8".count))
                return (
                    "\(prefix)/index-\(startEpoch)-\(durationSec).m3u8\(querySuffix)",
                    "\(prefix)/archive-\(startEpoch)-\(durationSec).m3u8\(querySuffix)"
                )
            }
            if pathPart.lowercased().hasSuffix("/mono.m3u8") {
                let prefix = String(pathPart.dropLast("/mono.m3u8".count))
                return (
                    "\(prefix)/mono-\(startEpoch)-\(durationSec).m3u8\(querySuffix)",
                    "\(prefix)/archive-\(startEpoch)-\(durationSec).m3u8\(querySuffix)"
                )
            }
            if pathPart.lowercased().hasSuffix("/video.m3u8") {
                let prefix = String(pathPart.dropLast("/video.m3u8".count))
                return (
                    "\(prefix)/video-\(startEpoch)-\(durationSec).m3u8\(querySuffix)",
                    "\(prefix)/archive-\(startEpoch)-\(durationSec).m3u8\(querySuffix)"
                )
            }
            if pathPart.lowercased().hasSuffix("/mpegts") {
                let prefix = String(pathPart.dropLast("/mpegts".count))
                return ("\(prefix)/timeshift_abs-\(startEpoch).ts\(querySuffix)", nil)
            }
            let sep = baseStreamURL.contains("?") ? "&" : "?"
            return ("\(baseStreamURL)\(sep)utc=\(startEpoch)&lutc=\(nowEpoch)", nil)

        case .shift, .append, .defaultTemplate, .stalkerArchive, .xtreamTimeshift:
            let sep = baseStreamURL.contains("?") ? "&" : "?"
            return ("\(baseStreamURL)\(sep)utc=\(startEpoch)&lutc=\(nowEpoch)", nil)
        }
    }

    /// Expands standard M3U / Kodi `pvr.iptvsimple` / TiviMate catch-up template placeholders.
    public static func expandCatchupTemplate(
        _ template: String,
        start: Date,
        end: Date,
        now: Date = Date()
    ) -> String {
        let startEpoch = Int(start.timeIntervalSince1970)
        let endEpoch = Int(end.timeIntervalSince1970)
        let durationSec = max(60, endEpoch - startEpoch)
        let durationMin = max(1, Int(ceil(Double(durationSec) / 60.0)))
        let nowEpoch = Int(now.timeIntervalSince1970)
        let offsetSec = max(0, nowEpoch - startEpoch)

        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 0)!
        let comps = cal.dateComponents([.year, .month, .day, .hour, .minute, .second], from: start)

        let y = String(format: "%04d", comps.year ?? 2026)
        let m = String(format: "%02d", comps.month ?? 1)
        let d = String(format: "%02d", comps.day ?? 1)
        let h = String(format: "%02d", comps.hour ?? 0)
        let min = String(format: "%02d", comps.minute ?? 0)
        let s = String(format: "%02d", comps.second ?? 0)

        let replacements: [(String, String)] = [
            ("${start}", "\(startEpoch)"),
            ("{utc}", "\(startEpoch)"),
            ("{start}", "\(startEpoch)"),
            ("${end}", "\(endEpoch)"),
            ("{utcend}", "\(endEpoch)"),
            ("{end}", "\(endEpoch)"),
            ("${duration}", "\(durationSec)"),
            ("{duration}", "\(durationSec)"),
            ("{duration:M}", "\(durationMin)"),
            ("${timestamp}", "\(nowEpoch)"),
            ("{lutc}", "\(nowEpoch)"),
            ("{offset}", "\(offsetSec)"),
            ("${Y}", y), ("{Y}", y),
            ("${m}", m), ("{m}", m),
            ("${d}", d), ("{d}", d),
            ("${H}", h), ("{H}", h),
            ("${M}", min), ("{M}", min),
            ("${S}", s), ("{S}", s),
        ]

        var result = template
        for (token, value) in replacements {
            result = result.replacingOccurrences(of: token, with: value)
        }
        return result
    }
}
