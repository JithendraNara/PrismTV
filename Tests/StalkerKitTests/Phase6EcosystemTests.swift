import Foundation
import Testing
@testable import StalkerKit

@Suite(.serialized)
struct Phase6EcosystemTests {
    @Test
    func viewerProfilesIsolatePersistenceWhilePreservingLegacyMainFiles() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("prismtv-phase6-profiles-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let presets = ViewerProfile.builtInPresets()
        #expect(presets.count == 3)
        #expect(presets[0].id == ViewerProfile.defaultMainID)
        #expect(presets[0].name == "Main")
        #expect(presets[0].enforceKidsSafeFilter == false)
        #expect(presets[1].id == ViewerProfile.defaultSportsID)
        #expect(presets[2].id == ViewerProfile.defaultFamilyID)
        #expect(presets[2].enforceKidsSafeFilter == true)

        let store = PrismStore(baseDirectory: tempDir)
        let portalID = UUID()

        let mainFav = FavoriteItem(
            itemKey: FavoriteItem.makeKey(portalID: portalID, kind: .liveTV, itemID: "101"),
            portalID: portalID,
            kind: .liveTV,
            title: "Star Sports 1 4K"
        )
        let sportsFav = FavoriteItem(
            itemKey: FavoriteItem.makeKey(portalID: portalID, kind: .liveTV, itemID: "202"),
            portalID: portalID,
            kind: .liveTV,
            title: "Sky Sports Cricket"
        )
        let mainBouquet = CustomBouquet(name: "Main Lineup", channelIDs: ["101"])
        let sportsBouquet = CustomBouquet(name: "Match Day", channelIDs: ["202"])

        try await store.saveFavorites([mainFav], profileID: ViewerProfile.defaultMainID)
        try await store.saveFavorites([sportsFav], profileID: ViewerProfile.defaultSportsID)
        try await store.saveBouquets([portalID: [mainBouquet]], profileID: ViewerProfile.defaultMainID)
        try await store.saveBouquets([portalID: [sportsBouquet]], profileID: ViewerProfile.defaultSportsID)

        // Default Main profile MUST keep exact legacy filenames for 100% lossless backward compatibility.
        #expect(FileManager.default.fileExists(atPath: tempDir.appendingPathComponent("favorites.json").path))
        #expect(FileManager.default.fileExists(atPath: tempDir.appendingPathComponent("bouquets.json").path))

        let loadedMainFavs = await store.loadFavorites(profileID: ViewerProfile.defaultMainID)
        let loadedSportsFavs = await store.loadFavorites(profileID: ViewerProfile.defaultSportsID)
        #expect(loadedMainFavs.map(\.title) == ["Star Sports 1 4K"])
        #expect(loadedSportsFavs.map(\.title) == ["Sky Sports Cricket"])

        let loadedMainBouquets = await store.loadBouquets(profileID: ViewerProfile.defaultMainID)
        let loadedSportsBouquets = await store.loadBouquets(profileID: ViewerProfile.defaultSportsID)
        #expect(loadedMainBouquets[portalID]?.map(\.name) == ["Main Lineup"])
        #expect(loadedSportsBouquets[portalID]?.map(\.name) == ["Match Day"])

        // Deleting a secondary profile deletes ONLY its isolated files and leaves Main intact.
        await store.deleteProfileFiles(for: ViewerProfile.defaultSportsID)
        let sportsFavsAfterDelete = await store.loadFavorites(profileID: ViewerProfile.defaultSportsID)
        let mainFavsAfterDelete = await store.loadFavorites(profileID: ViewerProfile.defaultMainID)
        #expect(sportsFavsAfterDelete.isEmpty)
        #expect(mainFavsAfterDelete.map(\.title) == ["Star Sports 1 4K"])
    }

    @Test
    func legacyPreferencesDecodePhase6DefaultsCleanly() throws {
        let minimalJSON = """
        {"appearance":"dark","liveDVRWindowSeconds":900}
        """
        let prefs = try JSONDecoder().decode(PrismPreferences.self, from: Data(minimalJSON.utf8))
        #expect(prefs.activeProfileID == ViewerProfile.defaultMainID)
        #expect(prefs.autoSyncFolderPath == "")
    }

    @Test
    func programReminderDueWindowAndStoreAutoPruning() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("prismtv-phase6-reminders-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let store = PrismStore(baseDirectory: tempDir)
        let portalID = UUID()
        let now = Date()

        let expired = ProgramReminder(
            portalID: portalID,
            channelID: "1",
            channelName: "Old Match",
            programID: "p-old",
            programTitle: "Yesterday Final",
            startTime: now.addingTimeInterval(-7200),
            endTime: now.addingTimeInterval(-3600)
        )
        let dueNow = ProgramReminder(
            portalID: portalID,
            channelID: "2",
            channelName: "Star Sports 1 4K",
            programID: "p-due",
            programTitle: "IPL Kickoff",
            startTime: now.addingTimeInterval(90),
            endTime: now.addingTimeInterval(3600),
            leadSeconds: 120
        )
        let futureLater = ProgramReminder(
            portalID: portalID,
            channelID: "3",
            channelName: "Sky Sports F1",
            programID: "p-later",
            programTitle: "Grand Prix Race",
            startTime: now.addingTimeInterval(1800),
            endTime: now.addingTimeInterval(5400),
            leadSeconds: 120
        )
        var alreadyFired = dueNow
        alreadyFired.firedAt = now

        #expect(expired.isDue(at: now) == false)
        #expect(dueNow.isDue(at: now) == true)
        #expect(futureLater.isDue(at: now) == false)
        #expect(alreadyFired.isDue(at: now) == false)

        try await store.saveReminders([futureLater, expired, dueNow])
        let loaded = await store.loadReminders()
        #expect(loaded.map(\.programID) == ["p-due", "p-later"])
    }

    @Test
    func onlineSubtitleServiceResolvesIMDbSearchesOpenSubtitlesAndDownloadsSRT() async throws {
        #expect(OnlineSubtitleService.cleanMediaQuery("EN | The Matrix (1999) 4K UHD HDR10 x265") == "The Matrix")
        #expect(OnlineSubtitleService.languageDisplayName(for: "eng") == "English")
        #expect(OnlineSubtitleService.languageDisplayName(for: "hin") == "Hindi")
        #expect(OnlineSubtitleService.matchesLanguageFilter(code: "eng", filter: "en") == true)
        #expect(OnlineSubtitleService.matchesLanguageFilter(code: "hin", filter: "hi") == true)
        #expect(OnlineSubtitleService.matchesLanguageFilter(code: "spa", filter: "en") == false)
        #expect(OnlineSubtitleService.matchesLanguageFilter(code: "spa", filter: "all") == true)

        let imdbHost = "phase6-imdb.local"
        let subsHost = "phase6-subs.local"
        defer {
            MockURLProtocol.unregister(host: imdbHost)
            MockURLProtocol.unregister(host: subsHost)
        }

        MockURLProtocol.register(host: imdbHost) { request in
            let url = request.url!
            return MockURLProtocol.jsonResponse(url: url, object: [
                "d": [
                    [
                        "id": "tt0133093",
                        "l": "The Matrix",
                        "y": 1999,
                        "qid": "movie",
                        "s": "Keanu Reeves, Laurence Fishburne",
                        "i": ["imageUrl": "https://img.local/matrix.jpg"],
                    ],
                    [
                        "id": "tt0944947",
                        "l": "Game of Thrones",
                        "y": 2011,
                        "qid": "tvSeries",
                        "s": "Emilia Clarke, Peter Dinklage",
                    ],
                ]
            ])
        }

        let sampleSRT = """
        1
        00:00:01,000 --> 00:00:04,000
        Welcome to the real world.
        """

        MockURLProtocol.register(host: subsHost) { request in
            let url = request.url!
            if url.path == "/subtitles/movie/tt0133093.json" {
                return MockURLProtocol.jsonResponse(url: url, object: [
                    "subtitles": [
                        [
                            "id": "sub-es-1",
                            "lang": "spa",
                            "url": "http://\(subsHost)/dl/matrix_es.srt",
                            "subtitleFileName": "The.Matrix.1999.ES.srt",
                        ],
                        [
                            "id": "sub-en-1",
                            "lang": "eng",
                            "url": "http://\(subsHost)/dl/matrix_en.srt",
                            "subtitleFileName": "The.Matrix.1999.EN.srt",
                            "movieReleaseName": "The.Matrix.1999.2160p.UHD",
                        ],
                    ]
                ])
            }
            if url.path == "/subtitles/series/tt0944947:1:2.json" {
                return MockURLProtocol.jsonResponse(url: url, object: [
                    "subtitles": [
                        [
                            "id": "sub-got-1",
                            "lang": "eng",
                            "url": "http://\(subsHost)/dl/got_s01e02.srt",
                            "subtitleFileName": "GoT.S01E02.EN.srt",
                        ]
                    ]
                ])
            }
            if url.path == "/dl/matrix_en.srt" {
                return MockURLProtocol.textResponse(url: url, statusCode: 200, body: sampleSRT)
            }
            return MockURLProtocol.textResponse(url: url, statusCode: 404, body: "Not Found")
        }

        let service = OnlineSubtitleService(
            httpClient: MockURLProtocol.makeTestHTTPClient(),
            imdbBaseURL: "http://\(imdbHost)",
            subtitleBaseURL: "http://\(subsHost)"
        )

        let matches = await service.resolveIMDbMatches(query: "EN | The Matrix (1999) 4K", year: "1999", preferSeries: false)
        #expect(matches.first?.imdbID == "tt0133093")
        #expect(matches.first?.posterURL == "https://img.local/matrix.jpg")
        #expect(matches.first?.stars == "Keanu Reeves, Laurence Fishburne")

        let movieSubs = await service.searchSubtitles(imdbID: "tt0133093", isSeries: false, preferredLanguage: "en")
        #expect(movieSubs.count == 2)
        // Preferred language (English) must sort before Spanish.
        #expect(movieSubs.first?.languageCode == "eng")
        #expect(movieSubs.first?.languageName == "English")

        let seriesSubs = await service.searchSubtitles(imdbID: "tt0944947", isSeries: true, season: 1, episode: 2, preferredLanguage: "en")
        #expect(seriesSubs.count == 1)
        #expect(seriesSubs.first?.fileName == "GoT.S01E02.EN.srt")

        let downloadedURL = try await service.downloadSubtitleFile(try #require(movieSubs.first))
        defer { try? FileManager.default.removeItem(at: downloadedURL) }
        let content = try String(contentsOf: downloadedURL, encoding: .utf8)
        #expect(content.contains("Welcome to the real world."))
    }

    @Test
    func portalCurationPreservesLegacyDecodeAndPersistsChannelOverridesAndSubtitles() async throws {
        // Legacy JSON missing channelOverrides & savedSubtitleFileNames must decode cleanly.
        let legacyJSON = """
        {"hiddenCategoryIDs":["99"],"pinnedCategoryIDs":["1"],"hiddenChannelIDs":[],"customChannelNames":{"10":"Star 4K"}}
        """
        let legacy = try JSONDecoder().decode(PortalCuration.self, from: Data(legacyJSON.utf8))
        #expect(legacy.hiddenCategoryIDs == ["99"])
        #expect(legacy.customChannelNames["10"] == "Star 4K")
        #expect(legacy.channelOverrides.isEmpty)
        #expect(legacy.savedSubtitleFileNames.isEmpty)

        // Round-trip channel overrides + permanent sidecar subtitle persistence in PrismStore.
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("prismtv-phase7-curation-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let store = PrismStore(baseDirectory: tempDir)
        let sourceSRT = tempDir.appendingPathComponent("incoming.srt")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        try "1\n00:00:01,000 --> 00:00:03,000\nPersisted subtitle line\n".write(to: sourceSRT, atomically: true, encoding: .utf8)

        let storedFileName = try await store.persistSubtitleFile(from: sourceSRT, mediaKey: "mov:42")
        let resolvedURL = try #require(store.persistedSubtitleURL(fileName: storedFileName))
        let persistedText = try String(contentsOf: resolvedURL, encoding: .utf8)
        #expect(persistedText.contains("Persisted subtitle line"))

        let portalID = UUID()
        var curation = PortalCuration()
        curation.channelOverrides["2530"] = ChannelPlaybackOverride(
            preferredServerIndex: 3,
            aspectModeRaw: "fill",
            cropModeRaw: "scope239"
        )
        curation.savedSubtitleFileNames["mov:42"] = storedFileName

        try await store.saveCuration([portalID: curation], profileID: ViewerProfile.defaultMainID)
        let loaded = await store.loadCuration(profileID: ViewerProfile.defaultMainID)
        #expect(loaded[portalID]?.channelOverrides["2530"]?.preferredServerIndex == 3)
        #expect(loaded[portalID]?.channelOverrides["2530"]?.aspectModeRaw == "fill")
        #expect(loaded[portalID]?.channelOverrides["2530"]?.cropModeRaw == "scope239")
        #expect(loaded[portalID]?.savedSubtitleFileNames["mov:42"] == storedFileName)
    }
}
