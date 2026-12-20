import Foundation

/// Lightweight, connection-safe stream health & true quality scanner.
/// Reads only initial manifest / TS bytes (<= 4 KB) so single-connection IPTV portals are never saturated.
public enum StreamHealthScanner {
    public struct HLSMasterAttributes: Sendable, Equatable {
        public let width: Int?
        public let height: Int?
        public let fps: Double?
        public let bandwidthBps: Int64?

        public init(width: Int?, height: Int?, fps: Double?, bandwidthBps: Int64?) {
            self.width = width
            self.height = height
            self.fps = fps
            self.bandwidthBps = bandwidthBps
        }
    }

    /// Parses `#EXT-X-STREAM-INF:` lines from an HLS master playlist and returns the highest-quality variant's
    /// declared resolution, frame rate, and bandwidth without downloading any media segments.
    public static func parseHLSMasterAttributes(text: String) -> HLSMasterAttributes? {
        var best: HLSMasterAttributes?
        var bestScore: Int64 = -1

        text.enumerateLines { rawLine, _ in
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            guard line.hasPrefix("#EXT-X-STREAM-INF:") else { return }
            let attrsPayload = String(line.dropFirst("#EXT-X-STREAM-INF:".count))
            let attrs = parseAttributeList(attrsPayload)

            var width: Int?
            var height: Int?
            if let res = attrs["RESOLUTION"] {
                let parts = res.lowercased().split(separator: "x")
                if parts.count == 2, let w = Int(parts[0]), let h = Int(parts[1]), w > 0, h > 0 {
                    width = w
                    height = h
                }
            }

            let fps: Double? = attrs["FRAME-RATE"].flatMap { Double($0) }
            let avgBW: Int64? = attrs["AVERAGE-BANDWIDTH"].flatMap { Int64($0) }
            let peakBW: Int64? = attrs["BANDWIDTH"].flatMap { Int64($0) }
            let bandwidth = avgBW ?? peakBW

            guard width != nil || height != nil || fps != nil || bandwidth != nil else { return }

            let pixelScore = Int64((width ?? 0) * (height ?? 0)) * 10
            let bwScore = bandwidth ?? 0
            let score = pixelScore > 0 ? pixelScore + (bwScore / 1000) : bwScore
            if score > bestScore {
                bestScore = score
                best = HLSMasterAttributes(width: width, height: height, fps: fps, bandwidthBps: bandwidth)
            }
        }

        return best
    }

    /// Probes one channel sequentially via the active provider coordinator and bounded initial byte read.
    public static func probeChannel(
        _ channel: StalkerChannel,
        coordinator: IPTVProviderCoordinator,
        httpClient: StalkerHTTPClient,
        timeout: TimeInterval = 3.2
    ) async -> ChannelHealthRecord {
        let totalServers = channel.streamServerCount
        let started = Date()

        do {
            let stream = try await coordinator.resolveLiveChannel(
                channel,
                preferredSourceIndex: 0,
                validateReachability: false
            )
            let probe = await httpClient.probeInitialBytes(
                url: stream.url,
                headers: stream.headers,
                maxBytes: 4096,
                timeout: timeout
            )
            let totalLatencyMs = max(probe.latencyMs, Int(Date().timeIntervalSince(started) * 1000))

            guard probe.ok else {
                return ChannelHealthRecord(
                    channelID: channel.id,
                    status: .offline,
                    latencyMs: totalLatencyMs,
                    workingServers: 0,
                    totalServers: max(totalServers, stream.totalSources),
                    checkedAt: Date()
                )
            }

            var width: Int?
            var height: Int?
            var fps: Double?
            var bitrateBps: Int64?

            if let text = String(data: probe.sample, encoding: .utf8),
               text.contains("#EXTM3U"),
               let master = parseHLSMasterAttributes(text: text) {
                width = master.width
                height = master.height
                fps = master.fps
                bitrateBps = master.bandwidthBps
            }

            let status: ChannelHealthStatus = probe.latencyMs > 2200 ? .degraded : .healthy
            let effectiveTotal = max(totalServers, stream.totalSources)
            let workingEstimate = max(1, effectiveTotal - stream.activeSourceIndex)

            return ChannelHealthRecord(
                channelID: channel.id,
                status: status,
                latencyMs: probe.latencyMs > 0 ? probe.latencyMs : totalLatencyMs,
                width: width,
                height: height,
                fps: fps,
                bitrateBps: bitrateBps,
                workingServers: workingEstimate,
                totalServers: effectiveTotal,
                checkedAt: Date()
            )
        } catch {
            let elapsedMs = Int(Date().timeIntervalSince(started) * 1000)
            return ChannelHealthRecord(
                channelID: channel.id,
                status: .offline,
                latencyMs: elapsedMs,
                workingServers: 0,
                totalServers: totalServers,
                checkedAt: Date()
            )
        }
    }

    /// One bounded probe outcome: `ok` means real media bytes arrived (not an auth-failure body).
    public struct ProbeOutcome: Sendable, Equatable {
        public let ok: Bool
        public let statusCode: Int

        public init(ok: Bool, statusCode: Int) {
            self.ok = ok
            self.statusCode = statusCode
        }
    }

    /// Conservative verdict: only "every link said 404/410" counts as unavailable. Timeouts (0),
    /// 401/403 refusals, and 5xx stay uncertain so a flaky edge never hides a playable episode.
    public static func classifyEpisodeProbes(_ outcomes: [ProbeOutcome]) -> EpisodeAvailabilityStatus {
        if outcomes.contains(where: { $0.ok || $0.statusCode == 416 }) {
            return .available
        }
        if !outcomes.isEmpty, outcomes.allSatisfy({ $0.statusCode == 404 || $0.statusCode == 410 }) {
            return .unavailable
        }
        return .uncertain
    }

    /// Resolves one series episode through the active provider (Stalker, Xtream, or M3U) and reads
    /// at most 64 bytes from its primary link, then up to `maxBackupProbes` backups if the primary failed.
    /// Playback always re-resolves, so a single-use token consumed here never breaks a later Play.
    public static func probeEpisode(
        _ episode: StalkerEpisode,
        coordinator: IPTVProviderCoordinator,
        httpClient: StalkerHTTPClient,
        timeout: TimeInterval = 3.2,
        maxBackupProbes: Int = 2
    ) async -> EpisodeAvailabilityRecord {
        let stream: ResolvedStream
        do {
            stream = try await coordinator.resolveEpisode(episode)
        } catch let StalkerError.streamResolutionFailed(message) {
            let lowered = message.lowercased()
            let noLink = lowered.contains("no playable") || lowered.contains("empty stream link")
            return EpisodeAvailabilityRecord(
                episodeID: episode.id,
                status: noLink ? .unavailable : .uncertain,
                detail: message
            )
        } catch {
            return EpisodeAvailabilityRecord(
                episodeID: episode.id,
                status: .uncertain,
                detail: error.localizedDescription
            )
        }

        var outcomes: [ProbeOutcome] = []
        let primary = await httpClient.probeInitialBytes(
            url: stream.url,
            headers: stream.headers,
            maxBytes: 64,
            timeout: timeout
        )
        outcomes.append(ProbeOutcome(ok: primary.ok, statusCode: primary.statusCode))

        if classifyEpisodeProbes(outcomes) != .available {
            // Backups may live on a foreign CDN host: never send portal credentials there.
            let safeHeaders = stream.isSameHostAsPortal ? stream.alternateHeaders : stream.headers
            for backup in stream.backupURLs.prefix(max(0, maxBackupProbes)) {
                if Task.isCancelled { break }
                let probe = await httpClient.probeInitialBytes(
                    url: backup,
                    headers: safeHeaders,
                    maxBytes: 64,
                    timeout: timeout
                )
                outcomes.append(ProbeOutcome(ok: probe.ok, statusCode: probe.statusCode))
                if probe.ok || probe.statusCode == 416 { break }
            }
        }

        let status = classifyEpisodeProbes(outcomes)
        let lastCode = outcomes.last(where: { $0.statusCode > 0 })?.statusCode
        let detail: String? = {
            switch status {
            case .available: return nil
            case .unavailable: return "Provider answered HTTP \(lastCode ?? 404) for every link"
            case .uncertain: return lastCode.map { "Provider answered HTTP \($0)" } ?? "No response before timeout"
            }
        }()
        return EpisodeAvailabilityRecord(
            episodeID: episode.id,
            status: status,
            httpStatus: lastCode,
            detail: detail
        )
    }

    private static func parseAttributeList(_ raw: String) -> [String: String] {
        var out: [String: String] = [:]
        var key = ""
        var value = ""
        var readingValue = false
        var inQuotes = false

        func commit() {
            let k = key.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
            let v = value.trimmingCharacters(in: .whitespacesAndNewlines)
            if !k.isEmpty {
                out[k] = v
            }
            key = ""
            value = ""
            readingValue = false
        }

        for ch in raw {
            if ch == "\"" {
                inQuotes.toggle()
                continue
            }
            if ch == "=" && !readingValue && !inQuotes {
                readingValue = true
                continue
            }
            if ch == "," && !inQuotes {
                commit()
                continue
            }
            if readingValue {
                value.append(ch)
            } else {
                key.append(ch)
            }
        }
        commit()
        return out
    }
}
