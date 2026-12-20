import Foundation
import Testing
@testable import StalkerKit

@Suite(.serialized)
struct Phase4FeaturesTests {
    @Test
    func hlsMasterParserSelectsHighestQualityVariantWithQuotedCodecs() {
        let manifest = """
        #EXTM3U
        #EXT-X-VERSION:3
        #EXT-X-STREAM-INF:BANDWIDTH=1800000,AVERAGE-BANDWIDTH=1500000,CODECS="avc1.4d401f,mp4a.40.2",RESOLUTION=1280x720,FRAME-RATE=25.000
        low/mono.m3u8
        #EXT-X-STREAM-INF:BANDWIDTH=6800000,AVERAGE-BANDWIDTH=5400000,CODECS="avc1.64002a,mp4a.40.2",RESOLUTION=1920x1080,FRAME-RATE=50.000
        high/mono.m3u8
        """

        let parsed = StreamHealthScanner.parseHLSMasterAttributes(text: manifest)
        #expect(parsed != nil)
        #expect(parsed?.width == 1920)
        #expect(parsed?.height == 1080)
        #expect(parsed?.fps == 50.0)
        #expect(parsed?.bandwidthBps == 5_400_000)
    }

    @Test
    func streamHealthScannerProbesHealthyAndOfflineChannels() async throws {
        let portalHost = "health-scanner-portal.local"
        let liveEdgeHost = "health-live-edge.local"
        let deadEdgeHost = "health-dead-edge.local"
        defer {
            MockURLProtocol.unregister(host: portalHost)
            MockURLProtocol.unregister(host: liveEdgeHost)
            MockURLProtocol.unregister(host: deadEdgeHost)
        }

        MockURLProtocol.register(host: portalHost) { request in
            let url = request.url!
            let q = MockURLProtocol.queryItems(from: request)
            switch q["action"] {
            case "handshake":
                return MockURLProtocol.jsonResponse(url: url, object: ["js": ["token": "TOK_HEALTH"]])
            case "get_profile":
                return MockURLProtocol.jsonResponse(url: url, object: ["js": ["status": 0]])
            case "create_link":
                let cmd = q["cmd"] ?? ""
                if cmd.contains("/ok") {
                    return MockURLProtocol.jsonResponse(url: url, object: [
                        "js": ["cmd": "ffmpeg http://\(liveEdgeHost)/live/ok/index.m3u8"],
                    ])
                } else {
                    return MockURLProtocol.jsonResponse(url: url, object: [
                        "js": ["cmd": "ffmpeg http://\(deadEdgeHost)/live/dead/index.m3u8"],
                    ])
                }
            default:
                return MockURLProtocol.jsonResponse(url: url, object: ["js": [:]])
            }
        }

        MockURLProtocol.register(host: liveEdgeHost) { request in
            let body = """
            #EXTM3U
            #EXT-X-VERSION:3
            #EXT-X-STREAM-INF:BANDWIDTH=4900000,AVERAGE-BANDWIDTH=4200000,RESOLUTION=1920x1080,FRAME-RATE=25.000
            tracks-v1a1/mono.m3u8
            """
            return MockURLProtocol.textResponse(url: request.url!, statusCode: 200, body: body)
        }

        MockURLProtocol.register(host: deadEdgeHost) { request in
            MockURLProtocol.textResponse(url: request.url!, statusCode: 502, body: "Bad Gateway")
        }

        let httpClient = MockURLProtocol.makeTestHTTPClient()
        let portal = StalkerPortal(
            name: "HealthPortal",
            portalURL: "http://\(portalHost)/portal.php",
            macAddress: "00:1A:79:11:22:33"
        )
        let coordinator = IPTVProviderCoordinator(portal: portal, httpClient: httpClient)
        _ = try await coordinator.connect(startWatchdog: false)

        let okChannel = StalkerChannel(
            id: "101",
            number: 101,
            name: "STAR SPORTS 1 4K",
            cmd: "ffrt http://localhost/ch/ok",
            useHTTPTmpLink: true,
            backupCmds: ["ffrt http://localhost/ch/ok2"]
        )
        let okRecord = await StreamHealthScanner.probeChannel(
            okChannel,
            coordinator: coordinator,
            httpClient: httpClient,
            timeout: 2.0
        )
        #expect(okRecord.status == .healthy)
        #expect(okRecord.width == 1920)
        #expect(okRecord.height == 1080)
        #expect(okRecord.fps == 25.0)
        #expect(okRecord.bitrateBps == 4_200_000)
        #expect(okRecord.resolutionLabel == "1080p")
        #expect(okRecord.qualityRank > 0)
        #expect(okRecord.totalServers == 2)

        let deadChannel = StalkerChannel(
            id: "102",
            number: 102,
            name: "DEAD CHANNEL",
            cmd: "ffrt http://localhost/ch/dead",
            useHTTPTmpLink: true
        )
        let deadRecord = await StreamHealthScanner.probeChannel(
            deadChannel,
            coordinator: coordinator,
            httpClient: httpClient,
            timeout: 2.0
        )
        #expect(deadRecord.status == .offline)
        #expect(deadRecord.workingServers == 0)
        #expect(deadRecord.qualityRank == -1)
    }

    @Test
    func prismStoreRoundTripsBouquetsHealthPresetsAndCustomNames() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("prismtv-phase4-tests-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let store = PrismStore(baseDirectory: tempDir)
        let portalID = UUID()

        // 1. Legacy PortalCuration JSON without customChannelNames decodes cleanly
        let legacyJSON = """
        {"hiddenCategoryIDs":["99"],"hiddenChannelIDs":["404"],"pinnedCategoryIDs":["1"]}
        """
        let decodedLegacy = try JSONDecoder().decode(PortalCuration.self, from: Data(legacyJSON.utf8))
        #expect(decodedLegacy.hiddenCategoryIDs == ["99"])
        #expect(decodedLegacy.customChannelNames.isEmpty)

        // 2. Curation with customChannelNames round-trip
        let curation = PortalCuration(
            hiddenCategoryIDs: ["99"],
            pinnedCategoryIDs: ["1"],
            hiddenChannelIDs: [],
            customChannelNames: ["2530": "Star Sports 1 English HD"]
        )
        try await store.saveCuration([portalID: curation])
        let loadedCuration = await store.loadCuration()
        #expect(loadedCuration[portalID]?.customChannelNames["2530"] == "Star Sports 1 English HD")

        // 3. Custom Bouquets round-trip
        let bouquet = CustomBouquet(name: "Cricket Match Day", icon: "sportscourt.fill", channelIDs: ["2530", "2248"])
        try await store.saveBouquets([portalID: [bouquet]])
        let loadedBouquets = await store.loadBouquets()
        #expect(loadedBouquets[portalID]?.count == 1)
        #expect(loadedBouquets[portalID]?.first?.channelIDs == ["2530", "2248"])

        // 4. Channel Health round-trip
        let healthRec = ChannelHealthRecord(
            channelID: "2530",
            status: .healthy,
            latencyMs: 145,
            width: 1920,
            height: 1080,
            fps: 50,
            bitrateBps: 5_200_000,
            workingServers: 3,
            totalServers: 3
        )
        try await store.saveChannelHealth([portalID: ["2530": healthRec]])
        let loadedHealth = await store.loadChannelHealth()
        #expect(loadedHealth[portalID]?["2530"]?.resolutionLabel == "1080p")
        #expect(loadedHealth[portalID]?["2530"]?.latencyMs == 145)

        // 5. Multi-View Presets round-trip
        let preset = MultiViewPreset(
            name: "IPL Quad Wall",
            layoutRawValue: "focus1Plus3",
            slotChannelIDs: ["2530", "2248", nil, nil]
        )
        try await store.saveMultiViewPresets([portalID: [preset]])
        let loadedPresets = await store.loadMultiViewPresets()
        #expect(loadedPresets[portalID]?.first?.name == "IPL Quad Wall")
        #expect(loadedPresets[portalID]?.first?.slotChannelIDs == ["2530", "2248", nil, nil])
    }

    @Test
    func backupServicePlainAndAES256GCMRoundTripAndRejectsWrongPassphrase() throws {
        let portalID = UUID()
        let portal = StalkerPortal(
            id: portalID,
            name: "TestPortal",
            portalURL: "http://example.invalid/c/",
            macAddress: "00:1A:79:AA:BB:CC"
        )
        let bundle = PrismBackupBundle(
            portals: [portal],
            favorites: [],
            curationByPortal: [
                portalID.uuidString: PortalCuration(customChannelNames: ["2530": "Star Sports 1"])
            ],
            bouquetsByPortal: [
                portalID.uuidString: [CustomBouquet(name: "Sports", channelIDs: ["2530"])]
            ],
            multiViewPresetsByPortal: [
                portalID.uuidString: [MultiViewPreset(name: "2-Up Sports", layoutRawValue: "twoUp", slotChannelIDs: ["2530", "2248"])]
            ],
            preferences: PrismPreferences(liveClarityMode: .crystalPro)
        )

        // Plain JSON export/import
        let plainData = try PrismBackupService.encode(bundle, passphrase: nil)
        #expect(!PrismBackupService.isEncrypted(plainData))
        let plainRestored = try PrismBackupService.decode(plainData, passphrase: nil)
        #expect(plainRestored.portals.first?.displayName == "TestPortal")
        #expect(plainRestored.bouquetsByPortal[portalID.uuidString]?.first?.name == "Sports")
        #expect(plainRestored.preferences.liveClarityMode == .crystalPro)

        // AES-256-GCM encrypted export/import
        let encryptedData = try PrismBackupService.encode(bundle, passphrase: "correct-horse-battery")
        #expect(PrismBackupService.isEncrypted(encryptedData))
        // Ensure plaintext secret/portal name does not leak in ciphertext JSON
        let encryptedString = String(data: encryptedData, encoding: .utf8) ?? ""
        #expect(!encryptedString.contains("TestPortal"))

        let decrypted = try PrismBackupService.decode(encryptedData, passphrase: "correct-horse-battery")
        #expect(decrypted.portals.first?.displayName == "TestPortal")
        #expect(decrypted.curationByPortal[portalID.uuidString]?.customChannelNames["2530"] == "Star Sports 1")
        #expect(decrypted.multiViewPresetsByPortal[portalID.uuidString]?.first?.name == "2-Up Sports")

        // Wrong or missing passphrase must throw
        #expect(throws: Error.self) {
            _ = try PrismBackupService.decode(encryptedData, passphrase: "wrong-passphrase")
        }
        #expect(throws: Error.self) {
            _ = try PrismBackupService.decode(encryptedData, passphrase: nil)
        }
    }
}
