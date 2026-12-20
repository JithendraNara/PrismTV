import Foundation
import StalkerKit
import Testing

@Suite("Epic Features — Deep Links, Picture Calibration, Watchlist & VOD Filters")
struct EpicFeaturesTests {
    @Test func prismDeepLinkParsesAllRoutesAndRoundTripsCleanly() {
        #expect(PrismDeepLink.parse(URL(string: "https://example.com")!) == nil)
        #expect(PrismDeepLink.parse(URL(string: "prismtv://section/")!) == nil)

        #expect(PrismDeepLink.parse(URL(string: "PRISMTV://section/watchlist")!) == .section("watchlist"))
        #expect(PrismDeepLink.parse(URL(string: "prismtv://guide")!) == .section("guide"))

        let portalID = UUID().uuidString
        let channelLink = PrismDeepLink.channel(query: "Star Sports 1 4K", portalHint: portalID)
        let builtChannelURL = PrismDeepLink.url(for: channelLink)
        #expect(PrismDeepLink.parse(builtChannelURL) == channelLink)

        let playChannelURL = URL(string: "prismtv://play?channel=42&portal=\(portalID)")!
        #expect(PrismDeepLink.parse(playChannelURL) == .channel(query: "42", portalHint: portalID))

        let movieLink = PrismDeepLink.movie(id: "789", title: "Interstellar", portalHint: portalID)
        #expect(PrismDeepLink.parse(PrismDeepLink.url(for: movieLink)) == movieLink)

        let seriesLink = PrismDeepLink.series(id: "321", title: "Severance", portalHint: nil)
        #expect(PrismDeepLink.parse(PrismDeepLink.url(for: seriesLink)) == seriesLink)

        let multiLink = PrismDeepLink.multiViewPreset(query: "Match Day 4K", portalHint: nil)
        #expect(PrismDeepLink.parse(PrismDeepLink.url(for: multiLink)) == multiLink)

        let searchLink = PrismDeepLink.search(query: "Cricket 4K")
        #expect(PrismDeepLink.parse(PrismDeepLink.url(for: searchLink)) == searchLink)
    }

    @Test func pictureCalibrationClampingPresetsAndLegacyOverrideDecode() throws {
        #expect(PictureCalibration.neutral.isNeutral == true)
        #expect(PictureCalibration.Preset.vividSports.calibration.isNeutral == false)

        let extreme = PictureCalibration(brightness: 0.9, contrast: 0.2, saturation: 3.0, gamma: 2.5, warmth: -4.0).clamped()
        #expect(extreme.brightness == 0.25)
        #expect(extreme.contrast == 0.75)
        #expect(extreme.saturation == 1.60)
        #expect(extreme.gamma == 1.45)
        #expect(extreme.warmth == -1.0)

        let legacyJSON = Data("""
        {
          "preferredServerIndex": 1,
          "aspectModeRaw": "fill",
          "preferredAudioLang": "en"
        }
        """.utf8)
        let decodedLegacy = try JSONDecoder().decode(ChannelPlaybackOverride.self, from: legacyJSON)
        #expect(decodedLegacy.pictureCalibration == nil)
        #expect(decodedLegacy.preferredServerIndex == 1)

        var updated = decodedLegacy
        updated.pictureCalibration = PictureCalibration.Preset.cinemaWarm.calibration
        let roundTripped = try JSONDecoder().decode(
            ChannelPlaybackOverride.self,
            from: JSONEncoder().encode(updated)
        )
        #expect(roundTripped.pictureCalibration == PictureCalibration.Preset.cinemaWarm.calibration)
    }

    @Test func vodFilterPolicyFiltersAndSortsLoadedCatalogItems() {
        let m1 = StalkerVODItem(id: "1", name: "Inception 4K HDR", year: "2010", ratingIMDB: "8.8")
        let m2 = StalkerVODItem(id: "2", name: "Cricket Documentary", year: "2024", ratingIMDB: "7.4")
        let m3 = StalkerVODItem(id: "3", name: "Old B-Movie", year: "1999", ratingIMDB: "4.2")
        let all = [m1, m2, m3]

        #expect(VODFilterPolicy.inferredQualityTags(for: m1) == ["4K UHD", "HDR"])
        #expect(VODFilterPolicy.apply(
            items: all,
            filter: .hdr,
            sort: .portalDefault,
            inProgressIDs: [],
            completedIDs: [],
            watchlistIDs: [],
            favoriteIDs: []
        ).map(\.id) == ["1"])

        #expect(VODFilterPolicy.apply(
            items: all,
            filter: .unwatched,
            sort: .newestYear,
            inProgressIDs: ["2"],
            completedIDs: ["1"],
            watchlistIDs: ["2", "3"],
            favoriteIDs: []
        ).map(\.id) == ["2", "3"])

        #expect(VODFilterPolicy.apply(
            items: all,
            filter: .watchlist,
            sort: .highestRated,
            inProgressIDs: [],
            completedIDs: [],
            watchlistIDs: ["1", "3"],
            favoriteIDs: []
        ).map(\.id) == ["1", "3"])

        #expect(VODFilterPolicy.apply(
            items: all,
            filter: .all,
            sort: .titleAZ,
            inProgressIDs: [],
            completedIDs: [],
            watchlistIDs: [],
            favoriteIDs: []
        ).map(\.id) == ["2", "1", "3"])
    }

    @Test func prismStorePersistsProfileScopedWatchlistInIsolation() async throws {
        let tmp = FileManager.default.temporaryDirectory
            .appending(path: "PrismTV_WatchlistTest_\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: tmp) }

        let store = PrismStore(baseDirectory: tmp)
        let portalID = UUID()
        let guestProfile = UUID()

        let item = WatchlistItem(
            itemKey: WatchlistItem.makeKey(portalID: portalID, kind: .movies, itemID: "42"),
            portalID: portalID,
            kind: .movies,
            itemID: "42",
            title: "Dune: Part Two",
            year: "2024",
            rating: "8.6"
        )

        try await store.saveWatchlist([item], profileID: ViewerProfile.defaultMainID)
        try await store.saveWatchlist([], profileID: guestProfile)

        let mainLoaded = await store.loadWatchlist(profileID: ViewerProfile.defaultMainID)
        let guestLoaded = await store.loadWatchlist(profileID: guestProfile)

        #expect(mainLoaded.count == 1)
        #expect(mainLoaded.first?.title == "Dune: Part Two")
        #expect(guestLoaded.isEmpty)
    }

    @Test func subtitleStylePreferencesPresetsClampingAndRoundTrip() throws {
        for preset in SubtitleStylePreferences.StylePreset.allCases {
            let styled = SubtitleStylePreferences.preset(preset)
            #expect(styled.matchedPreset == preset)
        }

        let unclamped = SubtitleStylePreferences(
            fontDesign: .serif,
            fontWeight: .heavy,
            fontScale: 9.0,
            textColor: .broadcastYellow,
            secondaryTextColor: .cyan,
            edgeStyle: .heavyOutline,
            backgroundStyle: .liquidGlass,
            backgroundOpacity: 2.5,
            bottomOffsetPoints: 500,
            maxWidthFraction: 0.10,
            lineSpacing: -4.0,
            hdrDimming: 0.12,
            stripSDHAnnotations: true,
            honorTopAlignmentTags: false
        )
        #expect(unclamped.fontScale == 1.60)
        #expect(unclamped.backgroundOpacity == 0.95)
        #expect(unclamped.bottomOffsetPoints == 140.0)
        #expect(unclamped.maxWidthFraction == 0.55)
        #expect(unclamped.lineSpacing == 0.0)
        #expect(unclamped.hdrDimming == 0.50)

        let data = try JSONEncoder().encode(unclamped)
        let decoded = try JSONDecoder().decode(SubtitleStylePreferences.self, from: data)
        #expect(decoded == unclamped)
    }

    @Test func subtitleTranslationPreferencesAndLegacyPrismPreferencesDecode() throws {
        let translation = SubtitleTranslationPreferences(
            isEnabled: true,
            sourceLanguageCode: "es",
            targetLanguageCode: "en",
            displayMode: .bilingualStack,
            latencyMode: .lowLatency
        )
        let encoded = try JSONEncoder().encode(translation)
        let decoded = try JSONDecoder().decode(SubtitleTranslationPreferences.self, from: encoded)
        #expect(decoded == translation)
        #expect(SubtitleTranslationPreferences.commonLanguages.count >= 18)
        #expect(SubtitleTranslationPreferences.displayName(for: "auto") == "Auto-Detect")
        #expect(SubtitleTranslationPreferences.displayName(for: "te") == "Telugu")

        // Legacy JSON missing subtitleStyle, subtitleTranslation, and enableGameController must decode cleanly.
        let legacyJSON = Data("""
        {
            "appearance": "dark",
            "liveDVRWindowSeconds": 900,
            "preferredAudioLanguage": "en",
            "subtitleSize": "large"
        }
        """.utf8)
        let prefs = try JSONDecoder().decode(PrismPreferences.self, from: legacyJSON)
        #expect(prefs.appearance == .dark)
        #expect(prefs.subtitleSize == .large)
        #expect(prefs.subtitleStyle == SubtitleStylePreferences())
        #expect(prefs.subtitleTranslation.isEnabled == false)
        #expect(prefs.subtitleTranslation.targetLanguageCode == "en")
        #expect(prefs.enableGameController == true)
    }
}
