import Foundation
import Testing
@testable import StalkerKit

@Suite(.serialized)
struct CatchupResolverTests {
    @Test
    func m3uCatchupTemplatesFlussonicAppendShiftAndPlaceholders() {
        let start = Date(timeIntervalSince1970: 1_797_372_000) // 2026-12-15 22:00:00 UTC
        let end = Date(timeIntervalSince1970: 1_797_379_200)   // +7200s
        let now = Date(timeIntervalSince1970: 1_797_382_800)

        // 1. Flussonic rewrite without explicit catchup-source
        let flussonic = CatchupResolver.buildM3UCatchupURLStrings(
            mode: .flussonic,
            baseStreamURL: "http://edge.test/ch1/index.m3u8?tok=abc",
            catchupSource: nil,
            start: start,
            end: end,
            now: now
        )
        #expect(flussonic.primary == "http://edge.test/ch1/index-1797372000-7200.m3u8?tok=abc")
        #expect(flussonic.backup == "http://edge.test/ch1/archive-1797372000-7200.m3u8?tok=abc")

        // 2. Append mode with template placeholders
        let append = CatchupResolver.buildM3UCatchupURLStrings(
            mode: .append,
            baseStreamURL: "http://edge.test/live/stream.m3u8",
            catchupSource: "?utc={utc}&lutc={lutc}&dur={duration}",
            start: start,
            end: end,
            now: now
        )
        #expect(append.primary == "http://edge.test/live/stream.m3u8?utc=1797372000&lutc=1797382800&dur=7200")

        // 3. Full URL template with date placeholders
        let custom = CatchupResolver.buildM3UCatchupURLStrings(
            mode: .defaultTemplate,
            baseStreamURL: "http://edge.test/live.m3u8",
            catchupSource: "https://archive.test/{Y}-{m}-{d}/{H}:{M}:{S}/prog.m3u8?d={duration:M}",
            start: start,
            end: end,
            now: now
        )
        #expect(custom.primary == "https://archive.test/2026-12-15/22:00:00/prog.m3u8?d=120")

        // 4. Shift mode
        let shift = CatchupResolver.buildM3UCatchupURLStrings(
            mode: .shift,
            baseStreamURL: "http://edge.test/live/ch9.ts",
            catchupSource: nil,
            start: start,
            end: end,
            now: now
        )
        #expect(shift.primary == "http://edge.test/live/ch9.ts?utc=1797372000&lutc=1797382800")
    }

    @Test
    func stalkerTVArchiveAndXtreamTimeshiftResolution() async throws {
        let stalkerHost = "archive-stalker.local"
        let xtreamHost = "archive-xtream.local"
        defer {
            MockURLProtocol.unregister(host: stalkerHost)
            MockURLProtocol.unregister(host: xtreamHost)
        }

        let start = Date(timeIntervalSince1970: 1_797_372_000)
        let end = Date(timeIntervalSince1970: 1_797_379_200)

        MockURLProtocol.register(host: stalkerHost) { request in
            let url = request.url!
            let q = MockURLProtocol.queryItems(from: request)
            switch (q["type"], q["action"]) {
            case ("stb", "handshake"):
                return MockURLProtocol.jsonResponse(url: url, object: ["js": ["token": "TOK_ARCH"]])
            case ("stb", "get_profile"):
                return MockURLProtocol.jsonResponse(url: url, object: ["js": ["status": 0, "parent_password": "4321"]])
            case ("tv_archive", "create_link"):
                #expect(q["cmd"] == "auto /media/838754903.mpg")
                return MockURLProtocol.jsonResponse(url: url, object: [
                    "js": [
                        "cmd": "http://cdn.archive.test/ch/archive-1797372000-7200.m3u8?token=SIGNED99&osd_title=News Hour",
                    ],
                ])
            default:
                return MockURLProtocol.jsonResponse(url: url, object: ["js": [:]])
            }
        }

        let stalkerPortal = StalkerPortal(
            name: "ArchiveStalker",
            portalURL: "http://\(stalkerHost)/portal.php",
            macAddress: "00:1A:79:AA:BB:CC"
        )
        let stalkerCoord = IPTVProviderCoordinator(portal: stalkerPortal, httpClient: MockURLProtocol.makeTestHTTPClient())
        let conn = try await stalkerCoord.connect(startWatchdog: false)
        #expect(conn.accountInfo?.parentalPassword == "4321")

        let archCh = StalkerChannel(
            id: "2502",
            number: 5,
            name: "CBC News",
            cmd: "ffrt http://localhost/ch/94637",
            archiveEnabled: true,
            archiveDurationHours: 72,
            catchupType: .stalkerArchive
        )
        let prog = StalkerEPGProgram(
            id: "838754903",
            channelID: "2502",
            title: "Power and Politics",
            startTime: start,
            endTime: end,
            markArchive: true
        )
        let resolvedStalker = try await CatchupResolver.resolveCatchup(
            channel: archCh,
            program: prog,
            portal: await stalkerCoord.portal,
            coordinator: stalkerCoord
        )
        #expect(!resolvedStalker.isLive)
        #expect(resolvedStalker.declaredDurationSeconds == 7200)
        #expect(resolvedStalker.url.absoluteString.contains("archive-1797372000-7200.m3u8"))

        // Xtream timeshift URL construction
        MockURLProtocol.register(host: xtreamHost) { request in
            let url = request.url!
            return MockURLProtocol.jsonResponse(url: url, object: [
                "user_info": ["username": "bob", "auth": 1, "status": "Active", "max_connections": "2", "active_cons": "0"],
                "server_info": ["url": xtreamHost, "port": "80", "server_protocol": "http", "timezone": "UTC"],
            ])
        }

        let xcPortal = StalkerPortal(
            name: "ArchiveXC",
            providerKind: .xtream,
            portalURL: "http://\(xtreamHost)",
            xtreamUsername: "bob",
            xtreamPassword: "pw",
            xtreamPreferHLS: false
        )
        let xcCoord = IPTVProviderCoordinator(portal: xcPortal, httpClient: MockURLProtocol.makeTestHTTPClient())
        _ = try await xcCoord.connect(startWatchdog: false)
        let xcCh = StalkerChannel(
            id: "501",
            number: 1,
            name: "Sports 1",
            cmd: "http://\(xtreamHost)/live/bob/pw/501.ts",
            archiveEnabled: true,
            archiveDurationHours: 120,
            catchupType: .xtreamTimeshift
        )
        let resolvedXC = try await CatchupResolver.resolveCatchup(
            channel: xcCh,
            program: prog,
            portal: await xcCoord.portal,
            coordinator: xcCoord
        )
        #expect(resolvedXC.url.absoluteString == "http://\(xtreamHost)/timeshift/bob/pw/120/2026-12-15:22-00/501.ts")
        #expect(resolvedXC.requiresSequentialOrigin == true)
        #expect(resolvedXC.backupURLs.first?.absoluteString.contains("/streaming/timeshift.php") == true)
    }
}
