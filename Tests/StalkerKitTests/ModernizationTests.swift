import Foundation
import Testing
@testable import StalkerKit

@Suite("macOS 26/27 & Swift 6.4 Modernization Regressions")
struct ModernizationTests {
    @Test
    func stalkerClientParseDateHandlesUnixStringsGregorianAndISO8601() {
        let unixExpected = Date(timeIntervalSince1970: 1_765_000_000)
        #expect(StalkerClient.parseDate(timestamp: 1_765_000_000, dateString: nil) == unixExpected)
        #expect(StalkerClient.parseDate(timestamp: "1765000000", dateString: nil) == unixExpected)
        #expect(
            StalkerClient.parseDate(timestamp: 1_765_000_000.5, dateString: nil)
                == Date(timeIntervalSince1970: 1_765_000_000.5)
        )

        var gregorian = Calendar(identifier: .gregorian)
        gregorian.timeZone = .autoupdatingCurrent
        let localExpected = gregorian.date(
            from: DateComponents(year: 2026, month: 6, day: 15, hour: 19, minute: 30, second: 45)
        )
        #expect(
            StalkerClient.parseDate(timestamp: nil, dateString: "2026-06-15 19:30:45") == localExpected
        )

        let isoExpected = Date(timeIntervalSince1970: 1_797_525_000) // 2026-12-17T16:30:00Z
        #expect(
            StalkerClient.parseDate(timestamp: nil, dateString: "2026-12-17T16:30:00Z") == isoExpected
        )

        let isoFracParsed = StalkerClient.parseDate(
            timestamp: nil,
            dateString: "2026-12-17T16:30:00.250Z"
        )
        #expect(isoFracParsed != nil)
        if let isoFracParsed {
            #expect(abs(isoFracParsed.timeIntervalSince1970 - 1_797_525_000.25) < 0.001)
        }

        // Strict non-lenient parsing & invalid/empty rejection
        #expect(StalkerClient.parseDate(timestamp: 0, dateString: "") == nil)
        #expect(StalkerClient.parseDate(timestamp: 123, dateString: "   ") == nil)
        #expect(StalkerClient.parseDate(timestamp: nil, dateString: "2026-02-30 12:00:00") == nil)
        #expect(StalkerClient.parseDate(timestamp: nil, dateString: "not-a-date") == nil)
    }

    @Test
    func xtreamTimeshiftURLFormattingAndUnixExpiry() async throws {
        let portal = StalkerPortal(
            name: "Xtream Test",
            providerKind: .xtream,
            portalURL: "http://xtream.local:8080",
            xtreamUsername: "alice",
            xtreamPassword: "s3cret",
            xtreamPreferHLS: true,
            accountInfo: StalkerAccountInfo(serverTimezone: "UTC")
        )
        let client = XtreamClient(portal: portal)

        // 2026-12-17T15:05:00Z -> 15:05 UTC, 90 min duration
        var utcCal = Calendar(identifier: .gregorian)
        utcCal.timeZone = TimeZone(secondsFromGMT: 0)!
        let start = try #require(
            utcCal.date(from: DateComponents(year: 2026, month: 12, day: 17, hour: 15, minute: 5, second: 0))
        )
        let end = start.addingTimeInterval(5400)
        let prog = StalkerEPGProgram(
            id: "prog-1",
            channelID: "42",
            title: "Match Live",
            startTime: start,
            endTime: end
        )

        let urls = try await client.buildTimeshiftURLs(channelID: "42", program: prog)
        #expect(
            urls.primary.absoluteString
                == "http://xtream.local:8080/timeshift/alice/s3cret/90/2026-12-17:15-05/42.m3u8"
        )
        #expect(
            urls.backup?.absoluteString
                == "http://xtream.local:8080/streaming/timeshift.php?username=alice&password=s3cret&stream=42&start=2026-12-17:15-05&duration=90"
        )

        let futureTs = Date().addingTimeInterval(10 * 86_400).timeIntervalSince1970
        let formattedFuture = try #require(XtreamClient.formatUnixExpiry(String(Int(futureTs))))
        #expect(formattedFuture.contains("days)"))

        let expired = try #require(XtreamClient.formatUnixExpiry("1600000000"))
        #expect(expired.hasSuffix("(Expired)"))

        #expect(XtreamClient.formatUnixExpiry(nil) == nil)
        #expect(XtreamClient.formatUnixExpiry("0") == nil)
        #expect(XtreamClient.formatUnixExpiry("null") == nil)
        #expect(XtreamClient.formatUnixExpiry("Unlimited") == "Unlimited")
    }

    @Test
    func m3uParserRegexExtractsEpisodesAndYears() {
        let m3u = """
        #EXTM3U
        #EXTINF:-1 group-title="Series",Breaking.Bad S01E02 - Cat's in the Bag
        http://cdn.test/series/bb_s01e02.mkv
        #EXTINF:-1 group-title="Series",Dark S02 E05 - Lost and Found
        http://cdn.test/series/dark_s02e05.mkv
        #EXTINF:-1 group-title="Series",The.Wire.3x07 - Back Burners
        http://cdn.test/series/wire_3x07.mp4
        #EXTINF:-1 group-title="Movies",Inception (2010)
        http://cdn.test/movies/inception.mp4
        #EXTINF:-1 group-title="Movies",The Matrix 1999 4K
        http://cdn.test/movies/matrix.mkv
        #EXTINF:-1 group-title="Movies",Untitled Documentary
        http://cdn.test/movies/doc.mp4
        """

        let playlist = M3UParser.parse(text: m3u, sourceBaseURL: "http://cdn.test/playlist.m3u")

        #expect(playlist.seriesItems.count == 3)
        let bb = playlist.seriesItems.first { $0.name == "Breaking Bad" }
        let dark = playlist.seriesItems.first { $0.name == "Dark" }
        let wire = playlist.seriesItems.first { $0.name == "The Wire" }
        #expect(bb != nil)
        #expect(dark != nil)
        #expect(wire != nil)

        if let bb, let season = playlist.seasonsBySeriesID[bb.id]?.first,
           let ep = playlist.episodesBySeasonID[season.id]?.first {
            #expect(ep.seasonNumber == 1)
            #expect(ep.episodeNumber == 2)
            #expect(ep.name == "Cat's in the Bag")
        } else {
            Issue.record("Missing parsed S01E02 episode")
        }

        if let dark, let season = playlist.seasonsBySeriesID[dark.id]?.first,
           let ep = playlist.episodesBySeasonID[season.id]?.first {
            #expect(ep.seasonNumber == 2)
            #expect(ep.episodeNumber == 5)
            #expect(ep.name == "Lost and Found")
        } else {
            Issue.record("Missing parsed S02 E05 episode")
        }

        if let wire, let season = playlist.seasonsBySeriesID[wire.id]?.first,
           let ep = playlist.episodesBySeasonID[season.id]?.first {
            #expect(ep.seasonNumber == 3)
            #expect(ep.episodeNumber == 7)
            #expect(ep.name == "Back Burners")
        } else {
            Issue.record("Missing parsed 3x07 episode")
        }

        let inception = playlist.vodItems.first { $0.name == "Inception (2010)" }
        let matrix = playlist.vodItems.first { $0.name == "The Matrix 1999 4K" }
        let doc = playlist.vodItems.first { $0.name == "Untitled Documentary" }
        #expect(inception?.year == "2010")
        #expect(matrix?.year == "1999")
        #expect(doc?.year == nil)
    }

    @Test
    func prismStorePersistSubtitleFileSanitizesFilenameAndRoundTrips() async throws {
        let baseDir = FileManager.default.temporaryDirectory
            .appending(path: "PrismSubTest-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: baseDir) }

        let sourceFile = baseDir.appending(path: "Sub Title (EN) [v2]?.srt", directoryHint: .notDirectory)
        try FileManager.default.createDirectory(at: baseDir, withIntermediateDirectories: true)
        let srtBody = Data("1\n00:00:01,000 --> 00:00:03,000\nHello PrismTV\n".utf8)
        try srtBody.write(to: sourceFile, options: .atomic)

        let store = PrismStore(baseDirectory: baseDir)
        let savedName = try await store.persistSubtitleFile(
            from: sourceFile,
            mediaKey: "movie/42:hd?v=1"
        )
        #expect(savedName.hasPrefix("movie_42_hd_v_1_"))
        #expect(savedName.hasSuffix(".srt"))
        #expect(!savedName.contains("/"))
        #expect(!savedName.contains("?"))

        let resolvedURL = try #require(store.persistedSubtitleURL(fileName: savedName))
        let loadedData = try Data(contentsOf: resolvedURL)
        #expect(loadedData == srtBody)
    }

    @Test
    func epgStickyLeadingInsetClampsOverflowAndTail() {
        // Block starts inside viewport or at scroll edge -> zero inset
        #expect(EPGProgramIndex.stickyLeadingInset(blockStartX: 240, blockWidth: 300, scrollOffsetX: 120) == 0)
        #expect(EPGProgramIndex.stickyLeadingInset(blockStartX: 120, blockWidth: 300, scrollOffsetX: 120) == 0)

        // Straddling viewport left edge with plenty of room remaining
        #expect(EPGProgramIndex.stickyLeadingInset(blockStartX: 0, blockWidth: 500, scrollOffsetX: 210) == 210)

        // Near trailing edge of block -> stops before blockWidth - minVisibleTitleWidth
        #expect(
            EPGProgramIndex.stickyLeadingInset(
                blockStartX: 0,
                blockWidth: 300,
                scrollOffsetX: 260,
                minVisibleTitleWidth: 96
            ) == 204
        )

        // Narrow block <= minVisibleTitleWidth -> returns 0 so title never pushes outside right edge
        #expect(
            EPGProgramIndex.stickyLeadingInset(
                blockStartX: 0,
                blockWidth: 72,
                scrollOffsetX: 40,
                minVisibleTitleWidth: 96
            ) == 0
        )
    }
}
