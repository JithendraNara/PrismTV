import Foundation
@testable import StalkerKit
import Testing

struct AdaptiveLiveBufferTests {
    @Test
    func coldStartBaselinesAdaptToBitrateFPSLatencyAndHostFloor() {
        let now = Date(timeIntervalSince1970: 1_750_000_000)

        let fast = AdaptiveLiveBufferPolicy.initialSettings(
            channelProfile: nil,
            serverProfile: nil,
            healthLatencyMs: 120,
            knownBitrateMbps: 3.5,
            knownFPS: 30,
            now: now
        )
        #expect(fast.cushionSeconds == 4.0)
        #expect(fast.useFastZapJoin == true)
        #expect(fast.startImmediatelyAtJoin == true)
        #expect(fast.reason == "Fast")

        let highBitrate = AdaptiveLiveBufferPolicy.initialSettings(
            channelProfile: nil,
            serverProfile: nil,
            healthLatencyMs: 120,
            knownBitrateMbps: 8.0,
            knownFPS: 59.94,
            now: now
        )
        #expect(highBitrate.cushionSeconds == 6.0)
        #expect(highBitrate.useFastZapJoin == true)
        #expect(highBitrate.startImmediatelyAtJoin == true)
        #expect(highBitrate.reason == "HD/60p")

        let maxRung = AdaptiveLiveBufferSettings(cushionSeconds: 11.0, reason: "Max")
        #expect(maxRung.useFastZapJoin == false)
        #expect(maxRung.startImmediatelyAtJoin == false)

        let highLatency = AdaptiveLiveBufferPolicy.initialSettings(
            channelProfile: nil,
            serverProfile: nil,
            healthLatencyMs: 650,
            knownBitrateMbps: 8.0,
            knownFPS: 59.94,
            now: now
        )
        #expect(highLatency.cushionSeconds == 8.0)
        #expect(highLatency.reason == "Latency")

        // Server floor capped strictly at maxHostFloorSeconds (8.0)
        let cappedServer = LiveBufferServerProfile(
            host: "cdn.example.net",
            recommendedFloorSeconds: 14.0,
            updatedAt: now
        )
        let serverFloorSettings = AdaptiveLiveBufferPolicy.initialSettings(
            channelProfile: nil,
            serverProfile: cappedServer,
            healthLatencyMs: 100,
            knownBitrateMbps: 3.0,
            knownFPS: 30,
            now: now
        )
        #expect(serverFloorSettings.cushionSeconds == 8.0)
        #expect(serverFloorSettings.reason == "Server")
    }

    @Test
    func normalizedHostCollapsesEphemeralEdgeSubdomainsOnly() {
        #expect(LiveBufferProfileBook.normalizedHost("fgv4a667d35.zed349.space") == "zed349.space")
        #expect(LiveBufferProfileBook.normalizedHost("  W5N4A667D31.ZED349.SPACE ") == "zed349.space")
        #expect(LiveBufferProfileBook.normalizedHost("192.168.1.10") == "192.168.1.10")
        #expect(LiveBufferProfileBook.normalizedHost("cdn.example.com") == "cdn.example.com")
    }

    @Test
    func stallStepUpReloadCooldownAndProlongedStall() {
        let t0 = Date(timeIntervalSince1970: 1_750_000_000)

        // Single short stall saves a step-up without disrupting playback mid-stream
        let first = AdaptiveLiveBufferPolicy.recordStall(
            profile: nil,
            serverProfile: nil,
            host: "Edge1.Example.com",
            recentStallTimestamps: [],
            stallDurationSeconds: 1.8,
            now: t0,
            lastAutoReloadAt: nil
        )
        #expect(first.settings.cushionSeconds == 6.0)
        #expect(first.shouldReloadNow == false)
        #expect(first.updatedTimestamps.count == 1)
        #expect(first.serverProfile == nil)

        // Second stall within 90s bumps channel + host floor and triggers immediate reload
        let second = AdaptiveLiveBufferPolicy.recordStall(
            profile: first.profile,
            serverProfile: first.serverProfile,
            host: "Edge1.Example.com",
            recentStallTimestamps: first.updatedTimestamps,
            stallDurationSeconds: 2.0,
            now: t0.addingTimeInterval(20),
            lastAutoReloadAt: nil
        )
        #expect(second.settings.cushionSeconds == 8.0)
        #expect(second.shouldReloadNow == true)
        #expect(second.serverProfile?.host == "edge1.example.com")
        #expect(second.serverProfile?.recommendedFloorSeconds == 6.0)

        // Within 60s reload cooldown: still steps up saved target, suppresses reload churn
        let cooled = AdaptiveLiveBufferPolicy.recordStall(
            profile: second.profile,
            serverProfile: second.serverProfile,
            host: "edge1.example.com",
            recentStallTimestamps: second.updatedTimestamps,
            stallDurationSeconds: 6.5,
            now: t0.addingTimeInterval(45),
            lastAutoReloadAt: t0.addingTimeInterval(20)
        )
        #expect(cooled.settings.cushionSeconds == 14.0)
        #expect(cooled.shouldReloadNow == false)

        // Single prolonged stall >= 6s triggers immediate 2-rung step-up and reload
        let prolonged = AdaptiveLiveBufferPolicy.recordStall(
            profile: nil,
            serverProfile: nil,
            host: "edge2.example.com",
            recentStallTimestamps: [],
            stallDurationSeconds: 6.2,
            now: t0,
            lastAutoReloadAt: nil,
            currentCushionSeconds: 6.0
        )
        #expect(prolonged.settings.cushionSeconds == 11.0)
        #expect(prolonged.settings.reason == "Max")
        #expect(prolonged.shouldReloadNow == true)
    }

    @Test
    func reconnectStepsUpRespectsCooldownAndCapsAt14Seconds() {
        let now = Date(timeIntervalSince1970: 1_750_000_000)
        let profile = LiveBufferProfile(targetCushionSeconds: 11.0, updatedAt: now)
        let r1 = AdaptiveLiveBufferPolicy.recordReconnect(
            profile: profile,
            serverProfile: nil,
            host: "fgv4a667d35.zed349.space",
            now: now,
            lastReconnectBumpAt: nil
        )
        #expect(r1.settings.cushionSeconds == 14.0)
        #expect(r1.profile.reconnectCount == 1)
        #expect(r1.serverProfile?.host == "zed349.space")
        #expect(r1.serverProfile?.recommendedFloorSeconds == 6.0)

        // Burst reconnect within 60s does not escalate further
        let burstBase = LiveBufferProfile(targetCushionSeconds: 6.0, updatedAt: now)
        let burst = AdaptiveLiveBufferPolicy.recordReconnect(
            profile: burstBase,
            serverProfile: nil,
            host: "h5n4a667d3v.zed349.space",
            now: now.addingTimeInterval(12),
            lastReconnectBumpAt: now
        )
        #expect(burst.settings.cushionSeconds == 6.0)
        #expect(burst.profile.reconnectCount == 1)
        #expect(burst.serverProfile == nil)

        let r2 = AdaptiveLiveBufferPolicy.recordReconnect(
            profile: r1.profile,
            serverProfile: r1.serverProfile,
            host: "fgv4a667d35.zed349.space",
            now: now.addingTimeInterval(120),
            lastReconnectBumpAt: now
        )
        #expect(r2.settings.cushionSeconds == 14.0)
        #expect(r2.profile.reconnectCount == 2)
    }

    @Test
    func sustainedHealthyDecaysOnlyWithHeadroomAndStaleProfilesRelax() {
        let now = Date(timeIntervalSince1970: 1_750_000_000)
        let elevated = LiveBufferProfile(targetCushionSeconds: 11.0, avgBitrateMbps: 8.0, updatedAt: now)

        // Tight headroom (< 1.35x bitrate) blocks downward decay
        let tight = AdaptiveLiveBufferPolicy.recordSustainedHealthy(
            profile: elevated,
            serverProfile: nil,
            host: "cdn.example.com",
            healthyDurationSeconds: 700,
            observedBitrateMbps: 8.0,
            observedThroughputMbps: 9.5,
            baselineCushion: 6.0,
            now: now
        )
        #expect(tight.profile.targetCushionSeconds == 11.0)

        // Comfortable headroom decays 1 rung after 10 min
        let relaxed = AdaptiveLiveBufferPolicy.recordSustainedHealthy(
            profile: elevated,
            serverProfile: LiveBufferServerProfile(host: "cdn.example.com", recommendedFloorSeconds: 8.0, updatedAt: now),
            host: "cdn.example.com",
            healthyDurationSeconds: 700,
            observedBitrateMbps: 8.0,
            observedThroughputMbps: 25.0,
            baselineCushion: 6.0,
            now: now
        )
        #expect(relaxed.profile.targetCushionSeconds == 8.0)
        #expect(relaxed.serverProfile?.recommendedFloorSeconds == 6.0)

        // Stale profile (>24h) relaxes 1 rung toward baseline on cold start
        let stale = LiveBufferProfile(
            targetCushionSeconds: 11.0,
            updatedAt: now.addingTimeInterval(-26 * 3600)
        )
        let settings = AdaptiveLiveBufferPolicy.initialSettings(
            channelProfile: stale,
            serverProfile: nil,
            healthLatencyMs: 100,
            knownBitrateMbps: 4.0,
            knownFPS: 30,
            now: now
        )
        #expect(settings.cushionSeconds == 8.0)
        #expect(settings.isElevatedAboveBaseline == true)
    }

    @Test
    func legacyPreferencesWithRemovedKeysDecodeCleanly() throws {
        let json = """
        {
          "appearance": "dark",
          "liveBufferPreset": "maxStability",
          "autoHopServerOnStall": true,
          "autoFailoverSiblingChannel": true,
          "liveDVRWindowSeconds": 900
        }
        """
        let decoded = try JSONDecoder().decode(PrismPreferences.self, from: Data(json.utf8))
        #expect(decoded.appearance == .dark)
        #expect(decoded.liveDVRWindowSeconds == 900)
    }

    @Test
    func liveStreamResolutionPinsToSelectedServerWithNoBackups() async throws {
        let ch = StalkerChannel(
            id: "21071",
            number: 21071,
            name: "NFL BUFFALO BILLS HD",
            cmd: "http://edge1.example.com/live/1.ts",
            backupCmds: [
                "http://edge2.example.com/live/1.ts",
                "http://edge3.example.com/live/1.ts",
            ]
        )

        let xtreamPortal = StalkerPortal(
            name: "Xtream",
            providerKind: .xtream,
            portalURL: "http://panel.example.com",
            macAddress: "00:1A:79:00:00:01"
        )
        let xtream = XtreamClient(portal: xtreamPortal, httpClient: StalkerHTTPClient())
        let xStream = try await xtream.resolveLiveChannel(ch, preferredSourceIndex: 1)
        #expect(xStream.activeSourceIndex == 1)
        #expect(xStream.totalSources == 3)
        #expect(xStream.backupURLs.isEmpty)
        #expect(xStream.url.host == "edge2.example.com")

        let m3uPortal = StalkerPortal(
            name: "M3U",
            providerKind: .m3u,
            portalURL: "http://m3u.example.com/playlist.m3u",
            macAddress: "00:1A:79:00:00:01"
        )
        let coord = IPTVProviderCoordinator(portal: m3uPortal, httpClient: StalkerHTTPClient())
        let mStream = try await coord.resolveLiveChannel(ch, preferredSourceIndex: 2)
        #expect(mStream.activeSourceIndex == 2)
        #expect(mStream.totalSources == 3)
        #expect(mStream.backupURLs.isEmpty)
        #expect(mStream.url.host == "edge3.example.com")
    }
}
