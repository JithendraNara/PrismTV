import Foundation
import Testing
@testable import StalkerKit

@Suite(.serialized)
struct StalkerCatalogAndResolverTests {
    @Test
    func commandUnwrappingAndEncodingWithoutDoubleEscaping() {
        #expect(
            StalkerStreamResolver.unwrapCommandURL("ffrt3 http://edge.test:8080/live/123.ts")
                == "http://edge.test:8080/live/123.ts"
        )
        #expect(
            StalkerStreamResolver.unwrapCommandURL("ffmpeg http://localhost/ch/99_")
                == "http://localhost/ch/99_"
        )
        #expect(
            StalkerStreamResolver.unwrapCommandURL("https://direct.test/stream.m3u8")
                == "https://direct.test/stream.m3u8"
        )

        let encoded = StalkerHTTPClient.encodeCommandValue("ffrt3 http://host/ch/1?tok=a%3Ab")
        #expect(encoded.contains("ffrt3%20http://host/ch/1"))
        #expect(encoded.contains("a%3Ab"))
        #expect(!encoded.contains("%253A"))
    }

    @Test
    func conditionalCreateLinkAndPlaybackHeaderPolicy() async throws {
        let host = "resolver-test.local"
        defer { MockURLProtocol.unregister(host: host) }

        MockURLProtocol.register(host: host) { request in
            let url = request.url!
            let q = MockURLProtocol.queryItems(from: request)
            switch q["action"] {
            case "handshake":
                return MockURLProtocol.jsonResponse(url: url, object: ["js": ["token": "TOK_PLAY"]])
            case "get_profile":
                return MockURLProtocol.jsonResponse(url: url, object: ["js": ["status": 0]])
            case "create_link":
                return MockURLProtocol.jsonResponse(url: url, object: [
                    "js": ["cmd": "ffmpeg http://cdn.external.test:9000/live/55.ts"],
                ])
            default:
                return MockURLProtocol.jsonResponse(url: url, object: ["js": [:]])
            }
        }

        let portal = StalkerPortal(name: "Play", portalURL: "http://\(host)/portal.php", macAddress: "00:1A:79:11:22:33")
        let session = StalkerSession(portal: portal, httpClient: MockURLProtocol.makeTestHTTPClient())
        _ = try await session.connect(startWatchdog: false)

        let staticCh = StalkerChannel(
            id: "1",
            number: 1,
            name: "Local News HD",
            cmd: "ffrt http://\(host):8080/live/static.ts",
            useHTTPTmpLink: false,
            useLoadBalancing: false
        )
        #expect(!StalkerStreamResolver.needsCreateLink(for: staticCh))
        let staticResolved = try await StalkerStreamResolver.resolveLiveChannel(staticCh, session: session)
        #expect(staticResolved.url.absoluteString == "http://\(host):8080/live/static.ts")
        #expect(staticResolved.isSameHostAsPortal)
        #expect(staticResolved.headers["Authorization"] == "Bearer TOK_PLAY")
        #expect(staticResolved.headers["Cookie"] != nil)

        let tmpCh = StalkerChannel(
            id: "2",
            number: 2,
            name: "Sports 4K",
            cmd: "ffrt http://localhost/ch/2_",
            useHTTPTmpLink: true
        )
        #expect(StalkerStreamResolver.needsCreateLink(for: tmpCh))
        let tmpResolved = try await StalkerStreamResolver.resolveLiveChannel(tmpCh, session: session)
        #expect(tmpResolved.url.absoluteString == "http://cdn.external.test:9000/live/55.ts")
        #expect(!tmpResolved.isSameHostAsPortal)
        #expect(tmpResolved.headers["Authorization"] == nil)
        #expect(tmpResolved.headers["Cookie"] == nil)
        #expect(tmpResolved.headers["User-Agent"] == StalkerIdentity.defaultStreamUserAgent)
    }

    @Test
    func catalogParsingLiveEPGVODAndEmbeddedSeries() async throws {
        let host = "catalog-test.local"
        defer { MockURLProtocol.unregister(host: host) }

        let now = Int(Date().timeIntervalSince1970)
        MockURLProtocol.register(host: host) { request in
            let url = request.url!
            let q = MockURLProtocol.queryItems(from: request)
            switch (q["type"], q["action"]) {
            case ("stb", "handshake"):
                return MockURLProtocol.jsonResponse(url: url, object: ["js": ["token": "TOK_CAT"]])
            case ("stb", "get_profile"):
                return MockURLProtocol.jsonResponse(url: url, object: ["js": ["status": 0]])
            case ("itv", "get_all_channels"):
                return MockURLProtocol.jsonResponse(url: url, object: [
                    "js": [
                        "data": [
                            [
                                "id": 101,
                                "number": "1",
                                "name": "NASA TV 4K",
                                "cmd": "ffrt http://localhost/ch/101_",
                                "tv_genre_id": "5",
                                "use_http_tmp_link": "1",
                                "hd": 1,
                                "logo": "/img/nasa.png",
                            ],
                        ],
                    ],
                ])
            case ("itv", "get_epg_info"):
                return MockURLProtocol.jsonResponse(url: url, object: [
                    "js": [
                        "data": [
                            "101": [
                                [
                                    "id": "epg1",
                                    "ch_id": "101",
                                    "name": "ISS Live Orbit",
                                    "descr": "Views from orbit",
                                    "start_timestamp": now - 600,
                                    "stop_timestamp": now + 1200,
                                ],
                            ],
                        ],
                    ],
                ])
            case ("vod", "get_ordered_list"):
                return MockURLProtocol.jsonResponse(url: url, object: [
                    "js": [
                        "total_items": "1",
                        "max_page_items": 14,
                        "data": [
                            [
                                "id": "500",
                                "name": "Mini Series Pack",
                                "cmd": "/media/mini.mkv",
                                "is_series": "1",
                                "series": [1, 2, 3],
                                "year": "2026",
                                "rating_imdb": "8.4",
                            ],
                        ],
                    ],
                ])
            default:
                return MockURLProtocol.jsonResponse(url: url, object: ["js": [:]])
            }
        }

        let portal = StalkerPortal(name: "Cat", portalURL: "http://\(host)/portal.php", macAddress: "00:1A:79:11:22:33")
        let session = StalkerSession(portal: portal, httpClient: MockURLProtocol.makeTestHTTPClient())
        _ = try await session.connect(startWatchdog: false)
        let client = StalkerClient(session: session)

        let channels = try await client.fetchAllLiveChannels()
        #expect(channels.count == 1)
        #expect(channels[0].id == "101")
        #expect(channels[0].detectedQualityBadge == "4K")
        #expect(channels[0].useHTTPTmpLink)
        #expect(channels[0].logo == "http://\(host)/img/nasa.png")

        let epg = try await client.fetchBulkEPG(periodHours: 12)
        let progs = try #require(epg["101"])
        #expect(progs.first?.title == "ISS Live Orbit")
        #expect(progs.first?.isLive() == true)

        let vodPage = try await client.fetchVODItems()
        let miniSeries = try #require(vodPage.items.first)
        #expect(miniSeries.actsAsSeries)
        #expect(miniSeries.embeddedEpisodes == [1, 2, 3])

        let seasons = try await client.fetchSeasons(for: miniSeries)
        #expect(seasons.count == 1)
        let episodes = try await client.fetchEpisodes(for: seasons[0], item: miniSeries)
        #expect(episodes.map(\.episodeNumber) == [1, 2, 3])
        #expect(episodes.first?.seriesParam == 1)
    }

    @Test
    func threeLevelLazyVODSeriesMovieDirectFilesAndPlaceholderEPGFilter() async throws {
        let host = "stalker-sim.local"
        defer { MockURLProtocol.unregister(host: host) }

        let now = Int(Date().timeIntervalSince1970)
        MockURLProtocol.register(host: host) { request in
            let url = request.url!
            let q = MockURLProtocol.queryItems(from: request)
            switch (q["type"], q["action"]) {
            case ("stb", "handshake"):
                return MockURLProtocol.jsonResponse(url: url, object: ["js": ["token": "TOK_SIM"]])
            case ("stb", "get_profile"):
                return MockURLProtocol.jsonResponse(url: url, object: ["js": ["status": "0", "fname": "Test Holder"]])
            case ("account_info", "get_main_info"):
                return MockURLProtocol.jsonResponse(url: url, object: [
                    "js": ["phone": "", "end_date": "2029-12-31 (365 days)", "tariff_plan": "Standard HD"],
                ])
            case ("itv", "get_epg_info"):
                return MockURLProtocol.jsonResponse(url: url, object: [
                    "js": [
                        "data": [
                            "29277": [
                                [
                                    "id": "p1",
                                    "ch_id": "29277",
                                    "name": "No information available",
                                    "start_timestamp": now - 300,
                                    "stop_timestamp": now + 600,
                                ],
                                [
                                    "id": "p2",
                                    "ch_id": "29277",
                                    "name": "Evening News",
                                    "start_timestamp": now - 100,
                                    "stop_timestamp": now + 1800,
                                ],
                            ],
                        ],
                    ],
                ])
            case ("vod", "get_ordered_list"):
                let movieID = q["movie_id"] ?? ""
                let seasonID = q["season_id"] ?? "0"
                let episodeID = q["episode_id"] ?? "0"
                let page = q["p"] ?? "1"
                // Movie file lookup (Flussonic signed temp link)
                if movieID == "345852" && seasonID == "0" && episodeID == "0" {
                    return MockURLProtocol.jsonResponse(url: url, object: [
                        "js": [
                            "total_items": 1,
                            "max_page_items": 14,
                            "data": [
                                [
                                    "id": "2924124",
                                    "name": "English / 1080p",
                                    "is_file": true,
                                    "tmp_link_type": "flussonic",
                                    "cmd": "http://cdn.vod.test/movies/345852/index.m3u8",
                                ],
                            ],
                        ],
                    ])
                }
                // Direct unsigned movie file with no tmp_link_type (create_link unsupported -> fallback)
                if movieID == "999001" && seasonID == "0" && episodeID == "0" {
                    return MockURLProtocol.jsonResponse(url: url, object: [
                        "js": [
                            "total_items": 1,
                            "max_page_items": 14,
                            "data": [
                                [
                                    "id": "direct_file",
                                    "name": "Direct Stream",
                                    "is_file": true,
                                    "cmd": "http://cdn.vod.test/direct/movie.m3u8",
                                ],
                            ],
                        ],
                    ])
                }
                // Series seasons
                if movieID == "310564" && seasonID == "0" && episodeID == "0" {
                    return MockURLProtocol.jsonResponse(url: url, object: [
                        "js": [
                            "total_items": 1,
                            "max_page_items": 14,
                            "data": [
                                ["id": "111592", "name": "Season 1", "season_number": "1", "is_season": true],
                            ],
                        ],
                    ])
                }
                // Series episodes (2 pages, returned descending like real Stalker portals)
                if movieID == "310564" && seasonID == "111592" && episodeID == "0" {
                    if page == "1" {
                        return MockURLProtocol.jsonResponse(url: url, object: [
                            "js": [
                                "total_items": 3,
                                "max_page_items": 2,
                                "data": [
                                    ["id": "ep3", "name": "Episode 3", "series_number": "3", "is_episode": true],
                                    ["id": "ep2", "name": "Episode 2", "series_number": "2", "is_episode": true],
                                ],
                            ],
                        ])
                    } else {
                        return MockURLProtocol.jsonResponse(url: url, object: [
                            "js": [
                                "total_items": 3,
                                "max_page_items": 2,
                                "data": [
                                    ["id": "ep1", "name": "Episode 1", "series_number": "1", "is_episode": true],
                                ],
                            ],
                        ])
                    }
                }
                // Series episode 3rd-level file lookup (Flussonic signed temp link)
                if movieID == "310564" && seasonID == "111592" && episodeID == "ep1" {
                    return MockURLProtocol.jsonResponse(url: url, object: [
                        "js": [
                            "total_items": 1,
                            "max_page_items": 14,
                            "data": [
                                [
                                    "id": "2403350",
                                    "name": "English / Excellent quality (1080)",
                                    "is_file": true,
                                    "tmp_link_type": "flussonic",
                                    "cmd": "http://cdn.vod.test/series/310564/s1e1/video.m3u8",
                                ],
                            ],
                        ],
                    ])
                }
                return MockURLProtocol.jsonResponse(url: url, object: ["js": ["data": []]])
            case ("vod", "create_link"):
                let cmd = q["cmd"] ?? ""
                if cmd == "/media/file_2924124.mpg" {
                    return MockURLProtocol.jsonResponse(url: url, object: [
                        "js": ["cmd": "http://cdn.vod.test/movies/345852/index.m3u8?token=MOVIE_TOK_123"],
                    ])
                }
                if cmd == "/media/file_2403350.mpg" {
                    return MockURLProtocol.jsonResponse(url: url, object: [
                        "js": ["cmd": "http://cdn.vod.test/series/310564/s1e1/video.m3u8?token=EP_TOK_456"],
                    ])
                }
                return MockURLProtocol.jsonResponse(url: url, object: ["js": ["cmd": ""]])
            default:
                return MockURLProtocol.jsonResponse(url: url, object: ["js": [:]])
            }
        }

        let portal = StalkerPortal(
            name: "Stalker Sim",
            portalURL: "https://\(host)/stalker_portal/server/load.php",
            macAddress: "00:1A:79:12:34:56"
        )
        let session = StalkerSession(portal: portal, httpClient: MockURLProtocol.makeTestHTTPClient())
        let conn = try await session.connect(startWatchdog: false)
        #expect(conn.accountInfo?.holderName == "Test Holder")
        #expect(conn.accountInfo?.expirationDate == "2029-12-31 (365 days)")

        let client = StalkerClient(session: session)

        // Placeholder EPG filtered out
        let epg = try await client.fetchBulkEPG(periodHours: 4)
        let progs = try #require(epg["29277"])
        #expect(progs.count == 1)
        #expect(progs[0].title == "Evening News")

        // Movie file with tmp_link_type="flussonic" signs via create_link(/media/file_2924124.mpg)
        let movie = StalkerVODItem(id: "345852", name: "Sample Movie", cmd: "/media/345852.mpg", sourceKind: .movies)
        let resolvedMovie = try await StalkerStreamResolver.resolveVODItem(movie, session: session)
        #expect(resolvedMovie.url.absoluteString == "http://cdn.vod.test/movies/345852/index.m3u8?token=MOVIE_TOK_123")

        // Direct unsigned file with no tmp_link_type falls back cleanly to direct HTTP URL
        let directMovie = StalkerVODItem(id: "999001", name: "Direct Movie", cmd: "", sourceKind: .movies)
        let resolvedDirect = try await StalkerStreamResolver.resolveVODItem(directMovie, session: session)
        #expect(resolvedDirect.url.absoluteString == "http://cdn.vod.test/direct/movie.m3u8")

        // 3-level lazy series + paginated episodes + signed file resolution via create_link(/media/file_2403350.mpg)
        let show = StalkerVODItem(id: "310564", name: "Sample Show", cmd: "", isSeries: true, sourceKind: .movies)
        let seasons = try await client.fetchSeasons(for: show)
        #expect(seasons.count == 1)
        #expect(seasons[0].id == "111592")

        let episodes = try await client.fetchEpisodes(for: seasons[0], item: show)
        #expect(episodes.map(\.episodeNumber) == [1, 2, 3])
        #expect(episodes[0].providerEpisodeID == "ep1")

        let resolvedEp = try await StalkerStreamResolver.resolveEpisode(episodes[0], session: session)
        #expect(resolvedEp.url.absoluteString == "http://cdn.vod.test/series/310564/s1e1/video.m3u8?token=EP_TOK_456")
        #expect(resolvedEp.backupURLs.map(\.absoluteString) == ["http://cdn.vod.test/series/310564/s1e1/video.m3u8"])
    }

    @Test
    func makeStreamURLPreservesExistingPercentEscapesWhileEncodingBracketsSpacesAndUnicode() throws {
        let raw = "http://cdn.test/series/Zee%20Telugu/Episode%209%20[1080p].mkv?token=a%3Ab&osd_title=Episode 9. Jagapathis Cinema Talk"
        let url = try StalkerStreamResolver.makeStreamURL(from: raw, portalURL: "https://portal.test/c/")
        #expect(!url.absoluteString.contains("%2520"))
        #expect(!url.absoluteString.contains("%253A"))
        #expect(url.absoluteString == "http://cdn.test/series/Zee%20Telugu/Episode%209%20%5B1080p%5D.mkv?token=a%3Ab&osd_title=Episode%209.%20Jagapathis%20Cinema%20Talk")

        // IPv6 host brackets stay untouched while path brackets are encoded
        let ipv6Raw = "http://[::1]:8080/vod/Show%20[HD]/ep%201.mp4"
        let ipv6URL = try StalkerStreamResolver.makeStreamURL(from: ipv6Raw, portalURL: "https://portal.test/c/")
        #expect(ipv6URL.absoluteString == "http://[::1]:8080/vod/Show%20%5BHD%5D/ep%201.mp4")

        // Bare percent (not followed by 2 hex digits) encodes safely without double-escaping valid %20
        let barePercent = try StalkerStreamResolver.makeStreamURL(
            from: "http://cdn.test/vod/100% Pure%20Cinema.mp4",
            portalURL: "https://portal.test/c/"
        )
        #expect(barePercent.absoluteString == "http://cdn.test/vod/100%25%20Pure%20Cinema.mp4")
    }

    @Test
    func resolveEpisodeFallsBackFromSeriesToVODAndPopulatesMultiFileBackups() async throws {
        let host = "hybrid-series.local"
        defer { MockURLProtocol.unregister(host: host) }

        MockURLProtocol.register(host: host) { request in
            let url = request.url!
            let q = MockURLProtocol.queryItems(from: request)
            switch (q["type"], q["action"]) {
            case ("stb", "handshake"):
                return MockURLProtocol.jsonResponse(url: url, object: ["js": ["token": "TOK_HYB"]])
            case ("stb", "get_profile"):
                return MockURLProtocol.jsonResponse(url: url, object: ["js": ["status": 0]])
            case ("series", "get_ordered_list"):
                // Hybrid portal returns empty on type=series for 3rd-level files
                return MockURLProtocol.jsonResponse(url: url, object: ["js": ["data": []]])
            case ("vod", "get_ordered_list"):
                if q["movie_id"] == "777" && q["season_id"] == "888" && q["episode_id"] == "999" {
                    return MockURLProtocol.jsonResponse(url: url, object: [
                        "js": [
                            "total_items": 2,
                            "max_page_items": 14,
                            "data": [
                                [
                                    "id": "5001",
                                    "name": "1080p",
                                    "is_file": true,
                                    "cmd": "http://cdn.hybrid.test/vod/ep9_1080p.mp4",
                                ],
                                [
                                    "id": "5002",
                                    "name": "720p Backup",
                                    "is_file": true,
                                    "cmd": "http://cdn.hybrid.test/vod/ep9_720p.mp4",
                                ],
                            ],
                        ],
                    ])
                }
                return MockURLProtocol.jsonResponse(url: url, object: ["js": ["data": []]])
            case ("vod", "create_link"):
                if q["cmd"] == "/media/file_5001.mpg" {
                    return MockURLProtocol.jsonResponse(url: url, object: [
                        "js": ["cmd": "http://cdn.hybrid.test/signed/ep9_1080p.mp4?token=S1"],
                    ])
                }
                if q["cmd"] == "/media/file_5002.mpg" {
                    return MockURLProtocol.jsonResponse(url: url, object: [
                        "js": ["cmd": "http://cdn.hybrid.test/signed/ep9_720p.mp4?token=S2"],
                    ])
                }
                return MockURLProtocol.jsonResponse(url: url, object: ["js": ["cmd": ""]])
            default:
                return MockURLProtocol.jsonResponse(url: url, object: ["js": [:]])
            }
        }

        let portal = StalkerPortal(name: "Hybrid", portalURL: "https://\(host)/stalker_portal/server/load.php", macAddress: "00:1A:79:11:22:33")
        let session = StalkerSession(portal: portal, httpClient: MockURLProtocol.makeTestHTTPClient())
        _ = try await session.connect(startWatchdog: false)

        let ep = StalkerEpisode(
            id: "777:888:999:9",
            name: "Episode 9",
            episodeNumber: 9,
            seasonNumber: 1,
            seasonID: "888",
            seriesID: "777",
            providerEpisodeID: "999",
            sourceKind: .series,
            cmd: "/media/777.mpg",
            seriesParam: 9
        )
        let resolved = try await StalkerStreamResolver.resolveEpisode(ep, session: session)
        #expect(resolved.url.absoluteString == "http://cdn.hybrid.test/signed/ep9_1080p.mp4?token=S1")
        #expect(resolved.backupURLs.map(\.absoluteString) == [
            "http://cdn.hybrid.test/vod/ep9_1080p.mp4",
            "http://cdn.hybrid.test/signed/ep9_720p.mp4?token=S2",
            "http://cdn.hybrid.test/vod/ep9_720p.mp4",
        ])
    }

    @Test
    func episodeProbeClassifierOnlyMarksAllNotFoundAsUnavailable() {
        typealias P = StreamHealthScanner.ProbeOutcome
        #expect(StreamHealthScanner.classifyEpisodeProbes([P(ok: true, statusCode: 206)]) == .available)
        #expect(StreamHealthScanner.classifyEpisodeProbes([P(ok: false, statusCode: 404), P(ok: true, statusCode: 200)]) == .available)
        #expect(StreamHealthScanner.classifyEpisodeProbes([P(ok: false, statusCode: 416)]) == .available)
        #expect(StreamHealthScanner.classifyEpisodeProbes([P(ok: false, statusCode: 404), P(ok: false, statusCode: 410)]) == .unavailable)
        // Timeouts, auth refusals, 5xx, and a 200 carrying an auth-failure body never hide an episode.
        #expect(StreamHealthScanner.classifyEpisodeProbes([P(ok: false, statusCode: 404), P(ok: false, statusCode: 0)]) == .uncertain)
        #expect(StreamHealthScanner.classifyEpisodeProbes([P(ok: false, statusCode: 403)]) == .uncertain)
        #expect(StreamHealthScanner.classifyEpisodeProbes([P(ok: false, statusCode: 503)]) == .uncertain)
        #expect(StreamHealthScanner.classifyEpisodeProbes([P(ok: false, statusCode: 200)]) == .uncertain)
        #expect(StreamHealthScanner.classifyEpisodeProbes([]) == .uncertain)

        let fresh = EpisodeAvailabilityRecord(episodeID: "e1", status: .unavailable, checkedAt: Date())
        #expect(fresh.isFresh())
        let stale = EpisodeAvailabilityRecord(episodeID: "e1", status: .unavailable, checkedAt: Date().addingTimeInterval(-7 * 3600))
        #expect(!stale.isFresh())
    }

    @Test
    func probeEpisodeReportsAvailableUnavailableAndUncertainLinks() async throws {
        let portalHost = "episode-probe-portal.local"
        let cdnHost = "episode-probe-cdn.local"
        defer {
            MockURLProtocol.unregister(host: portalHost)
            MockURLProtocol.unregister(host: cdnHost)
        }

        MockURLProtocol.register(host: portalHost) { request in
            let url = request.url!
            switch MockURLProtocol.queryItems(from: request)["action"] {
            case "handshake":
                return MockURLProtocol.jsonResponse(url: url, object: ["js": ["token": "TOK_EP"]])
            case "get_profile":
                return MockURLProtocol.jsonResponse(url: url, object: ["js": ["status": 0]])
            default:
                return MockURLProtocol.jsonResponse(url: url, object: ["js": [:]])
            }
        }
        MockURLProtocol.register(host: cdnHost) { request in
            let path = request.url!.path
            if path.hasSuffix("ok.mp4") {
                return MockURLProtocol.textResponse(url: request.url!, statusCode: 206, body: String(repeating: "x", count: 64))
            }
            if path.hasSuffix("gone.mp4") {
                return MockURLProtocol.textResponse(url: request.url!, statusCode: 404, body: "Not Found")
            }
            return MockURLProtocol.textResponse(url: request.url!, statusCode: 503, body: "Busy")
        }

        let httpClient = MockURLProtocol.makeTestHTTPClient()
        let portal = StalkerPortal(name: "EpProbe", portalURL: "http://\(portalHost)/portal.php", macAddress: "00:1A:79:11:22:33")
        let coordinator = IPTVProviderCoordinator(portal: portal, httpClient: httpClient)
        _ = try await coordinator.connect(startWatchdog: false)

        func episode(_ id: String, file: String) -> StalkerEpisode {
            StalkerEpisode(
                id: id,
                name: id,
                episodeNumber: 1,
                seasonNumber: 1,
                seasonID: "s1",
                seriesID: "show",
                sourceKind: .series,
                cmd: "http://\(cdnHost)/vod/\(file)"
            )
        }

        let ok = await StreamHealthScanner.probeEpisode(episode("ok", file: "ok.mp4"), coordinator: coordinator, httpClient: httpClient, timeout: 2.0)
        #expect(ok.status == .available)

        let gone = await StreamHealthScanner.probeEpisode(episode("gone", file: "gone.mp4"), coordinator: coordinator, httpClient: httpClient, timeout: 2.0)
        #expect(gone.status == .unavailable)
        #expect(gone.httpStatus == 404)

        let busy = await StreamHealthScanner.probeEpisode(episode("busy", file: "busy.mp4"), coordinator: coordinator, httpClient: httpClient, timeout: 2.0)
        #expect(busy.status == .uncertain)

        let noLink = StalkerEpisode(id: "nolink", name: "nolink", episodeNumber: 1, seasonNumber: 1, seasonID: "s1", seriesID: "show", sourceKind: .series, cmd: "")
        let missing = await StreamHealthScanner.probeEpisode(noLink, coordinator: coordinator, httpClient: httpClient, timeout: 2.0)
        #expect(missing.status == .unavailable)
    }
}
