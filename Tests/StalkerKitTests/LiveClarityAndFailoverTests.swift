import Foundation
import Testing
@testable import StalkerKit

@Suite(.serialized)
struct LiveClarityAndFailoverTests {
    @Test
    func channelStreamCommandsDeduplicateAndPreserveOrder() {
        let ch = StalkerChannel(
            id: "2530",
            number: 2530,
            name: "STAR SPORTS 1 4K ENGLISH",
            cmd: "ffrt http://localhost/ch/76549",
            backupCmds: [
                "ffrt http://localhost/ch/76549",
                "  ",
                "ffrt http://localhost/ch/76427",
                "ffrt http://localhost/ch/76426",
                "ffrt http://localhost/ch/76427",
            ]
        )

        #expect(ch.allStreamCommands == [
            "ffrt http://localhost/ch/76549",
            "ffrt http://localhost/ch/76427",
            "ffrt http://localhost/ch/76426",
        ])
        #expect(ch.streamServerCount == 3)
    }

    @Test
    func stalkerMultiServerPreFlightFailoverSkipsDeadEdgeAndHonorsPreferredIndex() async throws {
        let portalHost = "sports-failover-portal.local"
        let deadEdgeHost = "dead-edge.local"
        let healthyEdgeHost = "healthy-edge.local"
        let thirdEdgeHost = "third-edge.local"
        defer {
            MockURLProtocol.unregister(host: portalHost)
            MockURLProtocol.unregister(host: deadEdgeHost)
            MockURLProtocol.unregister(host: healthyEdgeHost)
            MockURLProtocol.unregister(host: thirdEdgeHost)
        }

        MockURLProtocol.register(host: portalHost) { request in
            let url = request.url!
            let q = MockURLProtocol.queryItems(from: request)
            switch q["action"] {
            case "handshake":
                return MockURLProtocol.jsonResponse(url: url, object: ["js": ["token": "TOK_FAILOVER"]])
            case "get_profile":
                return MockURLProtocol.jsonResponse(url: url, object: ["js": ["status": 0]])
            case "create_link":
                let cmd = q["cmd"] ?? ""
                if cmd.contains("/ch/1") {
                    return MockURLProtocol.jsonResponse(url: url, object: [
                        "js": ["cmd": "ffmpeg http://\(deadEdgeHost)/live/ch1/index.m3u8"],
                    ])
                } else if cmd.contains("/ch/2") {
                    return MockURLProtocol.jsonResponse(url: url, object: [
                        "js": ["cmd": "ffmpeg http://\(healthyEdgeHost)/live/ch2/index.m3u8"],
                    ])
                } else {
                    return MockURLProtocol.jsonResponse(url: url, object: [
                        "js": ["cmd": "ffmpeg http://\(thirdEdgeHost)/live/ch3/index.m3u8"],
                    ])
                }
            default:
                return MockURLProtocol.jsonResponse(url: url, object: ["js": [:]])
            }
        }

        MockURLProtocol.register(host: deadEdgeHost) { request in
            MockURLProtocol.textResponse(url: request.url!, statusCode: 502, body: "Bad Gateway")
        }
        MockURLProtocol.register(host: healthyEdgeHost) { request in
            MockURLProtocol.textResponse(
                url: request.url!,
                statusCode: 200,
                body: "#EXTM3U\n#EXT-X-VERSION:3\n#EXT-X-STREAM-INF:BANDWIDTH=4500000\ntracks-v1a1/mono.m3u8\n"
            )
        }
        MockURLProtocol.register(host: thirdEdgeHost) { request in
            MockURLProtocol.textResponse(
                url: request.url!,
                statusCode: 200,
                body: "#EXTM3U\n#EXT-X-VERSION:3\n#EXT-X-STREAM-INF:BANDWIDTH=5500000\ntracks-v1a1/mono.m3u8\n"
            )
        }

        let portal = StalkerPortal(
            name: "SportsPortal",
            portalURL: "http://\(portalHost)/portal.php",
            macAddress: "00:1A:79:44:55:66"
        )
        let session = StalkerSession(portal: portal, httpClient: MockURLProtocol.makeTestHTTPClient())
        _ = try await session.connect(startWatchdog: false)

        let channel = StalkerChannel(
            id: "2530",
            number: 2530,
            name: "STAR SPORTS 1 4K ENGLISH",
            cmd: "ffrt http://localhost/ch/1",
            useHTTPTmpLink: true,
            backupCmds: [
                "ffrt http://localhost/ch/2",
                "ffrt http://localhost/ch/3",
            ]
        )

        // Default (validateReachability: false) stays strictly pinned to preferred index 0 with zero server hops.
        let pinnedResolved = try await StalkerStreamResolver.resolveLiveChannel(channel, session: session)
        #expect(pinnedResolved.url.host == deadEdgeHost)
        #expect(pinnedResolved.activeSourceIndex == 0)
        #expect(pinnedResolved.totalSources == 3)
        #expect(pinnedResolved.backupURLs.isEmpty)

        // Explicit validateReachability: true probes and advances past deadEdgeHost (502) to index 1 (healthyEdgeHost).
        let autoResolved = try await StalkerStreamResolver.resolveLiveChannel(
            channel,
            validateReachability: true,
            session: session
        )
        #expect(autoResolved.url.host == healthyEdgeHost)
        #expect(autoResolved.activeSourceIndex == 1)
        #expect(autoResolved.totalSources == 3)

        // Explicit preferredSourceIndex = 2 selects thirdEdgeHost directly.
        let thirdResolved = try await StalkerStreamResolver.resolveLiveChannel(
            channel,
            preferredSourceIndex: 2,
            session: session
        )
        #expect(thirdResolved.url.host == thirdEdgeHost)
        #expect(thirdResolved.activeSourceIndex == 2)
        #expect(thirdResolved.totalSources == 3)

        // Out-of-bounds preferredSourceIndex wraps cleanly (5 % 3 == 2).
        let wrappedResolved = try await StalkerStreamResolver.resolveLiveChannel(
            channel,
            preferredSourceIndex: 5,
            session: session
        )
        #expect(wrappedResolved.url.host == thirdEdgeHost)
        #expect(wrappedResolved.activeSourceIndex == 2)
    }

    @Test
    func m3uParserMergesIdenticalLiveMirrorsIntoBackupCommands() {
        let m3u = """
        #EXTM3U
        #EXTINF:-1 tvg-id="star.sports.1" tvg-chno="10" group-title="Sports",STAR SPORTS 1 HD
        https://cdn1.example.test/live/ss1/index.m3u8
        #EXTINF:-1 tvg-id="star.sports.1" tvg-chno="10" group-title="Sports",STAR SPORTS 1 HD
        https://cdn2.example.test/live/ss1/index.m3u8
        #EXTINF:-1 tvg-id="star.sports.2" tvg-chno="11" group-title="Sports",STAR SPORTS 2 HD
        https://cdn1.example.test/live/ss2/index.m3u8
        """

        let parsed = M3UParser.parse(text: m3u, sourceBaseURL: "https://provider.example.test/list.m3u")
        #expect(parsed.liveChannels.count == 2)
        let ss1 = parsed.liveChannels[0]
        #expect(ss1.name == "STAR SPORTS 1 HD")
        #expect(ss1.streamServerCount == 2)
        #expect(ss1.allStreamCommands == [
            "https://cdn1.example.test/live/ss1/index.m3u8",
            "https://cdn2.example.test/live/ss1/index.m3u8",
        ])
        #expect(parsed.liveChannels[1].streamServerCount == 1)
    }

    @Test
    func legacyPreferencesJSONDecodesWithAntiBufferAndCrystal5KDefaults() throws {
        let legacyJSON = """
        {
          "appearance": "dark",
          "autoConnectLastPortal": true,
          "autoPlayNextEpisode": true,
          "autoRetryAlternateUserAgent": true,
          "enableLoudnessNormalization": false,
          "enableLowResUpscaling": false,
          "liveDVRWindowSeconds": 900,
          "liveJoinSpeed": "fastZap",
          "parentalLockEnabled": false,
          "parentalPIN": "",
          "preferredAudioLanguage": "en",
          "preferredSubtitleLanguage": "",
          "recordingsDirectoryPath": "",
          "skipIntervalSeconds": 10,
          "subtitleSize": "medium",
          "tmdbAPIKey": ""
        }
        """

        let decoded = try JSONDecoder().decode(PrismPreferences.self, from: Data(legacyJSON.utf8))
        #expect(decoded.appearance == .dark)
        #expect(decoded.liveClarityMode == .crystalPro)
        #expect(decoded.videoEnhancer == .preset(for: .crystalPro))
        #expect(decoded.customVideoEnhancerOverride == false)
        #expect(decoded.onlyHDAnd4KChannels == false)
    }

    @Test
    func videoEnhancerPresetsAreCalibratedAndRoundTripInPreferences() throws {
        for mode in PrismPreferences.LiveClarityMode.allCases {
            let p = PrismPreferences.VideoEnhancerParameters.preset(for: mode)
            #expect(p.sharpness >= 0.0 && p.sharpness <= 1.0)
            #expect(p.microContrast >= 0.0 && p.microContrast <= 1.0)
            #expect(p.denoiseAndPop >= 0.0 && p.denoiseAndPop <= 1.0)
        }

        let off = PrismPreferences.VideoEnhancerParameters.preset(for: .nativeBypass)
        #expect(off.sharpness == 0.0 && off.microContrast == 0.0 && off.denoiseAndPop == 0.0)

        let sports = PrismPreferences.VideoEnhancerParameters.preset(for: .crystalPro)
        let cinema = PrismPreferences.VideoEnhancerParameters.preset(for: .balanced)
        #expect(sports.sharpness > cinema.sharpness)
        #expect(sports.microContrast > cinema.microContrast)
        #expect(sports.denoiseAndPop == 0.0)

        // Clamping protects out-of-range inputs
        let clamped = PrismPreferences.VideoEnhancerParameters(sharpness: 2.5, microContrast: -0.4, denoiseAndPop: 0.72)
        #expect(clamped.sharpness == 1.0)
        #expect(clamped.microContrast == 0.0)
        #expect(clamped.denoiseAndPop == 0.72)

        let prefs = PrismPreferences(
            liveClarityMode: .crystalPro,
            videoEnhancer: clamped,
            customVideoEnhancerOverride: true,
            onlyHDAnd4KChannels: true
        )
        let encoded = try JSONEncoder().encode(prefs)
        let decoded = try JSONDecoder().decode(PrismPreferences.self, from: encoded)
        #expect(decoded.videoEnhancer == clamped)
        #expect(decoded.customVideoEnhancerOverride == true)
        #expect(decoded.onlyHDAnd4KChannels == true)
    }

    @Test
    func bestUpgradeVariantRecommendsHighestHealthySiblingInSameLanguageFamily() {
        let ch4K = StalkerChannel(id: "101", number: 101, name: "IN | STAR SPORTS 1 ENGLISH 4K", cmd: "ffrt http://x/101")
        let chFHD = StalkerChannel(id: "102", number: 102, name: "STAR SPORTS 1 ENGLISH FHD", cmd: "ffrt http://x/102")
        let chHD = StalkerChannel(id: "103", number: 103, name: "STAR SPORTS 1 ENGLISH HD", cmd: "ffrt http://x/103")
        let chHindi4K = StalkerChannel(id: "104", number: 104, name: "STAR SPORTS 1 HINDI 4K", cmd: "ffrt http://x/104")

        let groups = ChannelFamilyGrouper.group([ch4K, chFHD, chHD, chHindi4K])
        #expect(groups.count == 2)
        let englishVariants = groups[0].variants

        // Watching HD recommends 4K sibling in the exact same English family
        let upgradeFromHD = ChannelFamilyGrouper.bestUpgradeVariant(for: chHD, among: englishVariants)
        #expect(upgradeFromHD?.channel.id == "101")

        // Already watching 4K returns nil
        let upgradeFrom4K = ChannelFamilyGrouper.bestUpgradeVariant(for: ch4K, among: englishVariants)
        #expect(upgradeFrom4K == nil)

        // When 4K is flagged offline, skips 4K and recommends healthy FHD sibling instead
        let healthMap: [String: ChannelHealthRecord] = [
            "101": ChannelHealthRecord(channelID: "101", status: .offline),
            "102": ChannelHealthRecord(channelID: "102", status: .healthy, width: 1920, height: 1080, fps: 50),
        ]
        let rankedWithHealth = ChannelFamilyGrouper.group([ch4K, chFHD, chHD], healthMap: healthMap)[0].variants
        let healthyUpgrade = ChannelFamilyGrouper.bestUpgradeVariant(
            for: chHD,
            among: rankedWithHealth,
            healthMap: healthMap
        )
        #expect(healthyUpgrade?.channel.id == "102")
    }
}
