import Foundation
import Testing
@testable import StalkerKit

@Suite(.serialized)
struct Phase5FeaturesTests {
    @Test
    func channelFamilyGrouperCollapsesQualityVariantsAndPreservesLanguagesAndHealth() {
        let channels: [StalkerChannel] = [
            StalkerChannel(id: "1", number: 101, name: "IN | STAR SPORTS 1 4K", cmd: "ffrt http://x/1"),
            StalkerChannel(id: "2", number: 102, name: "STAR SPORTS 1 FHD", cmd: "ffrt http://x/2"),
            StalkerChannel(id: "3", number: 103, name: "STAR SPORTS 1 HD", cmd: "ffrt http://x/3"),
            StalkerChannel(id: "4", number: 104, name: "STAR SPORTS 1 BACKUP", cmd: "ffrt http://x/4"),
            StalkerChannel(id: "5", number: 105, name: "STAR SPORTS 1 HINDI 4K", cmd: "ffrt http://x/5"),
            StalkerChannel(id: "6", number: 106, name: "STAR SPORTS 1 ENGLISH 4K", cmd: "ffrt http://x/6"),
            StalkerChannel(id: "7", number: 107, name: "STAR SPORTS 2 4K", cmd: "ffrt http://x/7"),
        ]

        // Default ranking without health data: 4K > 1080p > HD > Feed
        let grouped = ChannelFamilyGrouper.group(channels)
        #expect(grouped.count == 4)

        let family1 = grouped[0]
        #expect(family1.variants.count == 4)
        #expect(family1.primary.id == "1")
        #expect(family1.variants.map(\.badgeLabel) == ["4K", "1080p", "HD", "Feed"])

        // Distinct languages and channel numbers must NEVER merge together
        #expect(grouped[1].primary.id == "5")
        #expect(grouped[2].primary.id == "6")
        #expect(grouped[3].primary.id == "7")

        // When the 4K variant is offline and FHD is verified healthy 1080p, FHD becomes primary!
        let healthMap: [String: ChannelHealthRecord] = [
            "1": ChannelHealthRecord(channelID: "1", status: .offline),
            "2": ChannelHealthRecord(channelID: "2", status: .healthy, latencyMs: 140, width: 1920, height: 1080, fps: 50),
        ]
        let healthRanked = ChannelFamilyGrouper.group(channels, healthMap: healthMap)
        #expect(healthRanked[0].primary.id == "2")
        #expect(healthRanked[0].variants.last?.channel.id == "1")
    }

    @Test
    func prismStoreEPGCacheRoundTripsAndPrunesProgramsOlderThan24Hours() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("prismtv-phase5-epg-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let store = PrismStore(baseDirectory: tempDir)
        let portalID = UUID()
        let now = Date()

        let expired = StalkerEPGProgram(
            id: "old",
            channelID: "2530",
            title: "Two Days Ago Match",
            startTime: now.addingTimeInterval(-50 * 3600),
            endTime: now.addingTimeInterval(-48 * 3600)
        )
        let liveNow = StalkerEPGProgram(
            id: "live",
            channelID: "2530",
            title: "IPL Live Match",
            startTime: now.addingTimeInterval(-1800),
            endTime: now.addingTimeInterval(3600)
        )
        let upcoming = StalkerEPGProgram(
            id: "next",
            channelID: "2530",
            title: "Post Match Show",
            startTime: now.addingTimeInterval(3600),
            endTime: now.addingTimeInterval(7200)
        )

        let cache = CachedPortalEPG(
            portalID: portalID,
            programsByChannel: ["2530": [expired, liveNow, upcoming]],
            cachedAt: now
        )
        try await store.saveEPGCache(cache)

        let loaded = await store.loadEPGCache(for: portalID)
        #expect(loaded != nil)
        let titles = loaded?.programsByChannel["2530"]?.map(\.title) ?? []
        #expect(titles == ["IPL Live Match", "Post Match Show"])

        try await store.clearCatalogCache(for: portalID)
        let cleared = await store.loadEPGCache(for: portalID)
        #expect(cleared == nil)
    }

    @Test
    func supplementalXMLTVMergesIntoStalkerEPGViaFuzzyFamilyMatchingWithoutClobberingNative() async throws {
        let portalHost = "phase5-epg-portal.local"
        let xmlHost = "phase5-epg-xml.local"
        defer {
            MockURLProtocol.unregister(host: portalHost)
            MockURLProtocol.unregister(host: xmlHost)
        }

        let nowUnix = Int(Date().timeIntervalSince1970)
        let startTs = nowUnix - 600
        let stopTs = nowUnix + 3000

        MockURLProtocol.register(host: portalHost) { request in
            let url = request.url!
            let q = MockURLProtocol.queryItems(from: request)
            switch q["action"] {
            case "handshake":
                return MockURLProtocol.jsonResponse(url: url, object: ["js": ["token": "TOK_EPG5"]])
            case "get_profile":
                return MockURLProtocol.jsonResponse(url: url, object: ["js": ["status": 0]])
            case "get_epg_info":
                // Native Stalker EPG ONLY has channel "10", missing channel "20" (STAR SPORTS 1 4K)
                return MockURLProtocol.jsonResponse(url: url, object: [
                    "js": [
                        "data": [
                            "10": [
                                [
                                    "id": "native-1",
                                    "ch_id": "10",
                                    "name": "Native Stalker News",
                                    "start_timestamp": startTs,
                                    "stop_timestamp": stopTs,
                                ]
                            ]
                        ]
                    ]
                ])
            default:
                return MockURLProtocol.jsonResponse(url: url, object: ["js": [:]])
            }
        }

        let fmt = DateFormatter()
        fmt.locale = Locale(identifier: "en_US_POSIX")
        fmt.timeZone = TimeZone(secondsFromGMT: 0)
        fmt.dateFormat = "yyyyMMddHHmmss +0000"
        let xmlStart = fmt.string(from: Date(timeIntervalSince1970: TimeInterval(startTs)))
        let xmlStop = fmt.string(from: Date(timeIntervalSince1970: TimeInterval(stopTs)))

        let xmlBody = """
        <?xml version="1.0" encoding="UTF-8"?>
        <tv>
          <channel id="starsports1.in">
            <display-name>Star Sports 1 HD</display-name>
          </channel>
          <channel id="bbcnews.uk">
            <display-name>BBC News</display-name>
          </channel>
          <programme start="\(xmlStart)" stop="\(xmlStop)" channel="starsports1.in">
            <title>India vs Australia Test Match</title>
            <desc>Live cricket coverage</desc>
          </programme>
          <programme start="\(xmlStart)" stop="\(xmlStop)" channel="bbcnews.uk">
            <title>XMLTV Duplicate News</title>
          </programme>
        </tv>
        """

        MockURLProtocol.register(host: xmlHost) { request in
            MockURLProtocol.textResponse(url: request.url!, statusCode: 200, body: xmlBody)
        }

        let portal = StalkerPortal(
            name: "MergeEPGPortal",
            portalURL: "http://\(portalHost)/portal.php",
            macAddress: "00:1A:79:55:66:77",
            epgXMLTVURL: "http://\(xmlHost)/guide.xml"
        )
        let coordinator = IPTVProviderCoordinator(portal: portal, httpClient: MockURLProtocol.makeTestHTTPClient())
        _ = try await coordinator.connect(startWatchdog: false)

        let channels = [
            StalkerChannel(id: "10", number: 10, name: "BBC News HD", cmd: "ffrt http://x/10"),
            StalkerChannel(id: "20", number: 20, name: "IN | STAR SPORTS 1 4K ENGLISH", cmd: "ffrt http://x/20"),
        ]

        let merged = await coordinator.fetchBulkEPG(channels: channels)

        // Native channel 10 keeps its native Stalker title (not clobbered by overlapping XMLTV)
        #expect(merged["10"]?.first?.title == "Native Stalker News")
        // Missing channel 20 ("IN | STAR SPORTS 1 4K ENGLISH") got fuzzy-matched to "Star Sports 1 HD" in XMLTV!
        #expect(merged["20"]?.first?.title == "India vs Australia Test Match")
    }

    @Test
    func legacyPreferencesDecodePhase5DefaultsCleanly() throws {
        let minimalJSON = """
        {"appearance":"dark","liveDVRWindowSeconds":900}
        """
        let prefs = try JSONDecoder().decode(PrismPreferences.self, from: Data(minimalJSON.utf8))
        #expect(prefs.groupChannelVariants == false)
        #expect(prefs.enableBitmapSubtitleOCR == true)
    }
}
