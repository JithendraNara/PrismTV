import Foundation
import Testing
import zlib
@testable import StalkerKit

@Suite(.serialized)
struct UniversalProvidersTests {
    @Test
    func legacyStalkerPortalJSONDecodesLosslesslyAsStalker() throws {
        let legacyJSON = """
        {
          "createdAt": "2026-12-15T20:00:00Z",
          "id": "11111111-2222-3333-4444-555555555555",
          "macAddress": "00:1A:79:12:34:56",
          "name": "Sample Stalker",
          "portalMode": "full",
          "portalURL": "http://portal.example.test",
          "resolvedEndpointURL": "https://origin.example.test/stalker_portal/server/load.php",
          "stbType": "MAG250",
          "timezone": "America/New_York"
        }
        """
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .iso8601
        let decoded = try dec.decode(StalkerPortal.self, from: Data(legacyJSON.utf8))
        #expect(decoded.name == "Sample Stalker")
        #expect(decoded.providerKind == .stalker)
        #expect(decoded.macAddress == "00:1A:79:12:34:56")
        #expect(decoded.epgTimeOffsetMinutes == 0)
        #expect(decoded.xtreamPreferHLS == false)
    }

    @Test
    func xtreamClientAuthCatalogBase64EPGAndSeriesInfo() async throws {
        let host = "xtream-test.local"
        defer { MockURLProtocol.unregister(host: host) }

        let now = Int(Date().timeIntervalSince1970)
        let b64Title = Data("Live Sports Center".utf8).base64EncodedString()
        let b64Desc = Data("Playoff highlights".utf8).base64EncodedString()

        MockURLProtocol.register(host: host) { request in
            let url = request.url!
            let q = MockURLProtocol.queryItems(from: request)
            guard q["username"] == "alice", q["password"] == "s3cret" else {
                return MockURLProtocol.textResponse(url: url, statusCode: 401, body: "Unauthorized")
            }
            switch q["action"] {
            case nil:
                return MockURLProtocol.jsonResponse(url: url, object: [
                    "user_info": [
                        "username": "alice",
                        "auth": 1,
                        "status": "Active",
                        "exp_date": String(now + 86_400 * 120),
                        "active_cons": "1",
                        "max_connections": "3",
                        "is_trial": "0",
                    ],
                    "server_info": [
                        "url": host,
                        "port": "80",
                        "server_protocol": "http",
                        "timezone": "UTC",
                    ],
                ])
            case "get_live_categories":
                return MockURLProtocol.jsonResponse(url: url, object: [
                    ["category_id": "10", "category_name": "Sports HD"],
                ])
            case "get_live_streams":
                return MockURLProtocol.jsonResponse(url: url, object: [
                    [
                        "stream_id": 501,
                        "num": 1,
                        "name": "ESPN 4K",
                        "stream_icon": "https://cdn.test/espn.png",
                        "category_id": "10",
                        "epg_channel_id": "espn.us",
                        "tv_archive": 1,
                        "tv_archive_duration": 5,
                    ],
                ])
            case "get_vod_categories":
                return MockURLProtocol.jsonResponse(url: url, object: [
                    ["category_id": "20", "category_name": "Action"],
                ])
            case "get_vod_streams":
                return MockURLProtocol.jsonResponse(url: url, object: [
                    [
                        "stream_id": 700,
                        "name": "Edge Runner (2025)",
                        "container_extension": "mkv",
                        "category_id": "20",
                        "rating": "8.1",
                        "added": "1760000000",
                    ],
                ])
            case "get_series_categories":
                return MockURLProtocol.jsonResponse(url: url, object: [
                    ["category_id": "30", "category_name": "Sci-Fi Series"],
                ])
            case "get_series":
                return MockURLProtocol.jsonResponse(url: url, object: [
                    ["series_id": 800, "name": "Starbound", "category_id": "30", "rating": "8.9"],
                ])
            case "get_series_info":
                return MockURLProtocol.jsonResponse(url: url, object: [
                    "seasons": [["season_number": 1, "name": "Season 1"]],
                    "episodes": [
                        "1": [
                            [
                                "id": "8001",
                                "episode_num": 1,
                                "title": "Launch Day",
                                "container_extension": "mp4",
                                "info": ["plot": "Crew departs.", "duration_secs": 3000],
                            ],
                        ],
                    ],
                ])
            case "get_short_epg":
                return MockURLProtocol.jsonResponse(url: url, object: [
                    "epg_listings": [
                        [
                            "id": "e1",
                            "title": b64Title,
                            "description": b64Desc,
                            "start_timestamp": String(now - 300),
                            "stop_timestamp": String(now + 1800),
                            "has_archive": 1,
                        ],
                    ],
                ])
            default:
                return MockURLProtocol.jsonResponse(url: url, object: [])
            }
        }

        let source = StalkerPortal(
            name: "XC Test",
            providerKind: .xtream,
            portalURL: "http://\(host)",
            xtreamUsername: "alice",
            xtreamPassword: "s3cret",
            xtreamPreferHLS: true
        )
        let coord = IPTVProviderCoordinator(portal: source, httpClient: MockURLProtocol.makeTestHTTPClient())
        let conn = try await coord.connect(startWatchdog: false)
        #expect(conn.accountInfo?.activeConnections == 1)
        #expect(conn.accountInfo?.maxConnections == 3)

        let snap = try await coord.fetchInitialCatalog()
        #expect(snap.liveChannels.count == 1)
        #expect(snap.liveChannels[0].supportsCatchup)
        #expect(snap.liveChannels[0].catchupType == .xtreamTimeshift)
        #expect(snap.liveChannels[0].cmd == "http://\(host)/live/alice/s3cret/501.m3u8")
        #expect(snap.liveChannels[0].backupCmds == ["http://\(host)/live/alice/s3cret/501.ts"])

        let movies = try await coord.fetchVODItems(categoryID: "*", page: 1, sortBy: .added, search: nil)
        #expect(movies.items.first?.cmd == "http://\(host)/movie/alice/s3cret/700.mkv")

        let series = try await coord.fetchSeriesItems(categoryID: "*", page: 1, sortBy: .added, search: nil, usesVODBackedSeries: false)
        let show = try #require(series.items.first)
        let seasons = try await coord.fetchSeasons(for: show)
        let eps = try await coord.fetchEpisodes(for: seasons[0], item: show)
        #expect(eps.first?.cmd == "http://\(host)/series/alice/s3cret/8001.mp4")

        let shortEPG = await coord.fetchShortEPG(channelID: "501", size: 5)
        #expect(shortEPG.first?.title == "Live Sports Center")
        #expect(shortEPG.first?.description == "Playoff highlights")
    }

    @Test
    func m3uStreamingParserHeadersSeriesAutoGroupingAndGzipXMLTV() throws {
        let m3u = """
        #EXTM3U x-tvg-url="https://epg.test/guide.xml.gz" catchup="flussonic" catchup-days="5"
        #EXTVLCOPT:http-user-agent=CustomSportsUA/2.0
        #EXTVLCOPT:http-referrer=https://sports.origin.test/
        #EXTINF:-1 tvg-id="bbc.one" tvg-chno="101" tvg-logo="https://img.test/bbc.png" group-title="UK Live",BBC One HD
        http://stream.test/bbc1/index.m3u8
        #EXTINF:-1 tvg-logo="https://img.test/jazz.png" radio="true" group-title="Jazz Radio",Smooth Jazz FM
        http://radio.test/jazz.aac
        #EXTINF:-1 tvg-logo="https://img.test/movie.jpg" group-title="Action Movies",Skyfall (2012)
        http://vod.test/movies/skyfall.mkv
        #EXTINF:-1 tvg-logo="https://img.test/show.jpg" group-title="TV Series",Dark Matter S01E02 - Episode Two
        http://vod.test/series/dm_s01e02.mp4
        #EXTINF:-1 tvg-logo="https://img.test/show.jpg" group-title="TV Series",Dark Matter S01E01 - Pilot
        http://vod.test/series/dm_s01e01.mp4
        """

        let parsed = M3UParser.parse(text: m3u, sourceBaseURL: "https://provider.test/list.m3u8")
        #expect(parsed.xmltvURLs == ["https://epg.test/guide.xml.gz"])
        #expect(parsed.liveChannels.count == 1)
        #expect(parsed.liveChannels[0].customHeaders?["User-Agent"] == "CustomSportsUA/2.0")
        #expect(parsed.liveChannels[0].customHeaders?["Referer"] == "https://sports.origin.test/")
        #expect(parsed.liveChannels[0].catchupType == .flussonic)
        #expect(parsed.liveChannels[0].catchupDays == 5)
        #expect(parsed.radioChannels.count == 1)
        #expect(parsed.vodItems.count == 1)
        #expect(parsed.seriesItems.count == 1)
        #expect(parsed.seriesItems[0].name == "Dark Matter")

        let showID = parsed.seriesItems[0].id
        let seasons = parsed.seasonsBySeriesID[showID] ?? []
        #expect(seasons.count == 1)
        let eps = parsed.episodesBySeasonID[seasons[0].id] ?? []
        #expect(eps.map(\.episodeNumber) == [1, 2])
        #expect(eps[0].name == "Pilot")

        // Verify gzipped XMLTV parsing + time offset shift.
        let now = Date()
        let fmt = DateFormatter()
        fmt.locale = Locale(identifier: "en_US_POSIX")
        fmt.timeZone = TimeZone(secondsFromGMT: 0)
        fmt.dateFormat = "yyyyMMddHHmmss"
        let startStr = fmt.string(from: now.addingTimeInterval(-600)) + " +0000"
        let stopStr = fmt.string(from: now.addingTimeInterval(1800)) + " +0000"

        let xml = """
        <?xml version="1.0" encoding="UTF-8"?>
        <tv>
          <channel id="bbc.one"><display-name>BBC One HD</display-name></channel>
          <programme start="\(startStr)" stop="\(stopStr)" channel="bbc.one">
            <title>BBC News at Ten</title>
            <desc>Evening bulletin</desc>
          </programme>
          <programme start="\(startStr)" stop="\(stopStr)" channel="bbc.one">
            <title>No information available</title>
          </programme>
        </tv>
        """
        let gzData = try Self.gzipCompress(Data(xml.utf8))
        let epgMap = XMLTVParser.parse(data: gzData, channels: parsed.liveChannels, timeOffsetMinutes: 60)
        let progs = try #require(epgMap[parsed.liveChannels[0].id])
        #expect(progs.count == 1)
        #expect(progs[0].title == "BBC News at Ten")
        #expect(progs[0].description == "Evening bulletin")
        // Verify +60 min offset applied relative to parsed raw start.
        let rawStart = try #require(XMLTVParser.parseXMLTVDate(startStr))
        #expect(abs(progs[0].startTime.timeIntervalSince(rawStart) - 3600) < 2)
    }

    @Test
    func stalkerHardwarePresetsAndPlayTokenCreateLinkDetection() {
        let mag524 = StalkerIdentity.hardwareProfile(for: "MAG524")
        #expect(mag524.model == "MAG524")
        #expect(mag524.userAgent.contains("MAG524"))

        let tokenCh = StalkerChannel(
            id: "99",
            number: 99,
            name: "Tokenized Live",
            cmd: "ffrt http://edge.test/live/99.ts?play_token=abc123"
        )
        #expect(StalkerStreamResolver.needsCreateLink(for: tokenCh))
    }

    private static func gzipCompress(_ input: Data) throws -> Data {
        var stream = z_stream()
        let status = deflateInit2_(&stream, Z_DEFAULT_COMPRESSION, Z_DEFLATED, MAX_WBITS + 16, 8, Z_DEFAULT_STRATEGY, ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size))
        #expect(status == Z_OK)
        defer { deflateEnd(&stream) }

        var output = Data()
        let chunkSize = 16_384
        var outBuf = [UInt8](repeating: 0, count: chunkSize)
        input.withUnsafeBytes { rawPtr in
            stream.next_in = UnsafeMutablePointer(mutating: rawPtr.bindMemory(to: Bytef.self).baseAddress)
            stream.avail_in = uInt(input.count)
            while true {
                let res: Int32 = outBuf.withUnsafeMutableBytes { outRaw in
                    stream.next_out = outRaw.bindMemory(to: Bytef.self).baseAddress
                    stream.avail_out = uInt(chunkSize)
                    return deflate(&stream, Z_FINISH)
                }
                let written = chunkSize - Int(stream.avail_out)
                if written > 0 { output.append(outBuf, count: written) }
                if res == Z_STREAM_END || res != Z_OK { break }
            }
        }
        return output
    }
}
