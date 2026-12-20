import Foundation
import Testing
@testable import StalkerKit

@Suite(.serialized)
struct Phase3ServicesTests {
    @Test
    func tmdbCleanSearchTitleStripsIPTVNoise() {
        #expect(TMDBService.cleanSearchTitle("[4K] Dune: Part Two (2024) - NETFLIX") == "Dune: Part Two")
        #expect(TMDBService.cleanSearchTitle("Severance 4K UHD HEVC (2022)") == "Severance")
        #expect(TMDBService.cleanSearchTitle("The Bear [Multi-Sub] - HULU") == "The Bear")
        #expect(TMDBService.cleanSearchTitle("  Blade Runner 2049 2160p H.265  ") == "Blade Runner 2049")
    }

    @Test
    func tmdbLookupSupportsV3V4AndDiskCache() async throws {
        let host = "api.themoviedb.org"
        defer { MockURLProtocol.unregister(host: host) }

        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("prismtv-tmdb-test-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let hitCounter = RequestCounter()

        MockURLProtocol.register(host: host) { request in
            hitCounter.increment()
            let url = request.url!
            let path = url.path
            let q = MockURLProtocol.queryItems(from: request)
            let authHeader = request.value(forHTTPHeaderField: "Authorization")

            let hasV3Key = q["api_key"] == "v3testkey123"
            let hasV4Bearer = authHeader == "Bearer eyJhbGciOiJIUzI1NiJ9.v4.read.access.token.payload"
            guard hasV3Key || hasV4Bearer else {
                return MockURLProtocol.textResponse(url: url, statusCode: 401, body: "Unauthorized")
            }

            if path == "/3/search/movie" {
                return MockURLProtocol.jsonResponse(url: url, object: [
                    "results": [
                        ["id": 693134, "title": "Dune: Part Two"],
                    ],
                ])
            }
            if path == "/3/movie/693134" {
                return MockURLProtocol.jsonResponse(url: url, object: [
                    "id": 693134,
                    "title": "Dune: Part Two",
                    "overview": "Paul Atreides unites with the Fremen.",
                    "poster_path": "/dune2_poster.jpg",
                    "backdrop_path": "/dune2_backdrop.jpg",
                    "vote_average": 8.34,
                    "release_date": "2024-02-27",
                    "genres": [
                        ["name": "Science Fiction"],
                        ["name": "Adventure"],
                    ],
                    "credits": [
                        "cast": [
                            ["name": "Timothee Chalamet"],
                            ["name": "Zendaya"],
                        ],
                        "crew": [
                            ["job": "Director", "name": "Denis Villeneuve"],
                        ],
                    ],
                    "videos": [
                        "results": [
                            ["site": "YouTube", "type": "Trailer", "key": "Way9Dexny3w"],
                        ],
                    ],
                ])
            }
            if path == "/3/search/tv" {
                return MockURLProtocol.jsonResponse(url: url, object: [
                    "results": [
                        ["id": 95396, "name": "Severance"],
                    ],
                ])
            }
            if path == "/3/tv/95396" {
                return MockURLProtocol.jsonResponse(url: url, object: [
                    "id": 95396,
                    "name": "Severance",
                    "overview": "Mark leads a team of office workers whose memories have been surgically divided.",
                    "poster_path": "/sev_poster.jpg",
                    "backdrop_path": "/sev_backdrop.jpg",
                    "vote_average": 8.4,
                    "first_air_date": "2022-02-18",
                    "created_by": [
                        ["name": "Dan Erickson"],
                    ],
                    "credits": [
                        "cast": [
                            ["name": "Adam Scott"],
                            ["name": "Britt Lower"],
                        ],
                    ],
                    "videos": [
                        "results": [
                            ["site": "YouTube", "type": "Teaser", "key": "xEQP4VVuyrY"],
                        ],
                    ],
                ])
            }
            return MockURLProtocol.textResponse(url: url, statusCode: 404, body: "Not Found")
        }

        let store = PrismStore(baseDirectory: tempDir)
        let client = MockURLProtocol.makeTestHTTPClient()
        let service = TMDBService(httpClient: client, store: store)

        // 1. v3 API key lookup
        let movie = await service.lookup(
            title: "[4K] Dune: Part Two (2024)",
            year: "2024",
            isSeries: false,
            apiKeyOrToken: "v3testkey123"
        )
        #expect(movie?.tmdbID == 693134)
        #expect(movie?.title == "Dune: Part Two")
        #expect(movie?.rating == "8.3")
        #expect(movie?.year == "2024")
        #expect(movie?.genres == "Science Fiction, Adventure")
        #expect(movie?.director == "Denis Villeneuve")
        #expect(movie?.cast == "Timothee Chalamet, Zendaya")
        #expect(movie?.posterURL == "https://image.tmdb.org/t/p/w500/dune2_poster.jpg")
        #expect(movie?.backdropURL == "https://image.tmdb.org/t/p/w1280/dune2_backdrop.jpg")
        #expect(movie?.trailerURL == "https://www.youtube.com/watch?v=Way9Dexny3w")
        #expect(hitCounter.value == 2)

        // 2. Fresh TMDBService instance against same PrismStore hits disk cache (0 additional HTTP requests)
        let service2 = TMDBService(httpClient: client, store: store)
        let cached = await service2.lookup(
            title: "[4K] Dune: Part Two (2024)",
            year: "2024",
            isSeries: false,
            apiKeyOrToken: "v3testkey123"
        )
        #expect(cached?.tmdbID == movie?.tmdbID)
        #expect(cached?.title == movie?.title)
        #expect(cached?.backdropURL == movie?.backdropURL)
        #expect(cached?.trailerURL == movie?.trailerURL)
        #expect(hitCounter.value == 2)

        // 3. v4 Bearer Read Access Token lookup on TV series
        let tv = await service2.lookup(
            title: "Severance UHD",
            year: "2022",
            isSeries: true,
            apiKeyOrToken: "eyJhbGciOiJIUzI1NiJ9.v4.read.access.token.payload"
        )
        #expect(tv?.tmdbID == 95396)
        #expect(tv?.director == "Dan Erickson")
        #expect(tv?.trailerURL == "https://www.youtube.com/watch?v=xEQP4VVuyrY")
        #expect(hitCounter.value == 4)
    }

    @Test
    func prismStoreRoundTripsCurationAndPhase3Preferences() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("prismtv-store-p3-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let store = PrismStore(baseDirectory: tempDir)
        let portalID = UUID()

        let curation = PortalCuration(
            hiddenCategoryIDs: ["adult"],
            pinnedCategoryIDs: ["sports", "news"],
            hiddenChannelIDs: ["ch-999"]
        )
        try await store.saveCuration([portalID: curation])
        let loadedCuration = await store.loadCuration()
        #expect(loadedCuration[portalID] == curation)

        var prefs = PrismPreferences()
        prefs.parentalLockEnabled = true
        prefs.parentalPIN = "4321"
        prefs.recordingsDirectoryPath = "/tmp/PrismRecordingsTest"
        prefs.tmdbAPIKey = "tmdb-demo-key"
        prefs.enableLowResUpscaling = true
        prefs.enableLoudnessNormalization = true
        prefs.autoPlayNextEpisode = false
        prefs.subtitleSize = .large
        prefs.skipIntervalSeconds = 15
        try await store.savePreferences(prefs)

        let loadedPrefs = await store.loadPreferences()
        #expect(loadedPrefs.parentalLockEnabled == true)
        #expect(loadedPrefs.parentalPIN == "4321")
        #expect(loadedPrefs.recordingsDirectoryPath == "/tmp/PrismRecordingsTest")
        #expect(loadedPrefs.resolvedRecordingsDirectory.path == "/tmp/PrismRecordingsTest")
        #expect(loadedPrefs.tmdbAPIKey == "tmdb-demo-key")
        #expect(loadedPrefs.enableLowResUpscaling == true)
        #expect(loadedPrefs.enableLoudnessNormalization == true)
        #expect(loadedPrefs.autoPlayNextEpisode == false)
        #expect(loadedPrefs.subtitleSize == .large)
        #expect(loadedPrefs.skipIntervalSeconds == 15)
    }

    @Test
    func legacyPreferencesJSONDefaultsSubtitleSizeAndSkipInterval() throws {
        let oldJSON = """
        {
          "appearance": "dark",
          "autoConnectLastPortal": true
        }
        """
        let decoded = try JSONDecoder().decode(PrismPreferences.self, from: Data(oldJSON.utf8))
        #expect(decoded.appearance == .dark)
        #expect(decoded.subtitleSize == .medium)
        #expect(decoded.skipIntervalSeconds == 10)
    }
}

private final class RequestCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0

    func increment() {
        lock.lock()
        count += 1
        lock.unlock()
    }

    var value: Int {
        lock.lock()
        defer { lock.unlock() }
        return count
    }
}
