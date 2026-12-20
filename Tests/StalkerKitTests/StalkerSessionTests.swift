import Foundation
import Testing
@testable import StalkerKit

@Suite(.serialized)
struct StalkerSessionTests {
    @Test
    func fullHandshakeProfileAndAutoReauthOnHTTP200PlainText() async throws {
        let host = "session-reauth.local"
        defer { MockURLProtocol.unregister(host: host) }

        final class Counter: @unchecked Sendable {
            let lock = NSLock()
            var handshakeCount = 0
            var genresCalls = 0
        }
        let counter = Counter()

        MockURLProtocol.register(host: host) { request in
            let url = request.url!
            let q = MockURLProtocol.queryItems(from: request)
            let action = q["action"] ?? ""

            switch action {
            case "handshake":
                counter.lock.lock()
                counter.handshakeCount += 1
                let n = counter.handshakeCount
                counter.lock.unlock()
                return MockURLProtocol.jsonResponse(url: url, object: [
                    "js": ["token": "TOKEN_\(n)", "random": "R\(n)"],
                ])
            case "get_profile":
                return MockURLProtocol.jsonResponse(url: url, object: [
                    "js": ["id": "42", "status": 0, "watchdog_timeout": 90],
                ])
            case "get_main_info":
                return MockURLProtocol.jsonResponse(url: url, object: [
                    "js": ["mac": "00:1A:79:11:22:33", "phone": "2027-12-31", "tariff_plan": "Gold HD"],
                ])
            case "get_genres":
                counter.lock.lock()
                counter.genresCalls += 1
                let call = counter.genresCalls
                counter.lock.unlock()
                if call == 1 {
                    return MockURLProtocol.textResponse(url: url, statusCode: 200, body: "Authorization failed.")
                }
                #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer TOKEN_2")
                return MockURLProtocol.jsonResponse(url: url, object: [
                    "js": [["id": "10", "title": "Sports", "alias": "sports"]],
                ])
            default:
                return MockURLProtocol.jsonResponse(url: url, object: ["js": []])
            }
        }

        let portal = StalkerPortal(
            name: "Reauth",
            portalURL: "http://\(host)/portal.php",
            macAddress: "00:1A:79:11:22:33"
        )
        let session = StalkerSession(portal: portal, httpClient: MockURLProtocol.makeTestHTTPClient())
        let conn = try await session.connect(startWatchdog: false)
        #expect(conn.token == "TOKEN_1")
        #expect(conn.watchdogTimeoutSeconds == 90)
        #expect(conn.accountInfo?.expirationDate == "2027-12-31")
        #expect(conn.accountInfo?.tariffPlan == "Gold HD")

        let client = StalkerClient(session: session)
        let genres = try await client.fetchLiveCategories()
        #expect(genres.count == 1)
        #expect(genres.first?.title == "Sports")
        let finalToken = await session.currentToken
        #expect(finalToken == "TOKEN_2")
    }

    @Test
    func blockedAccountDetectsDeviceConflict() async {
        let host = "session-blocked.local"
        defer { MockURLProtocol.unregister(host: host) }

        MockURLProtocol.register(host: host) { request in
            let url = request.url!
            let action = MockURLProtocol.queryItems(from: request)["action"] ?? ""
            if action == "handshake" {
                return MockURLProtocol.jsonResponse(url: url, object: ["js": ["token": "T1"]])
            }
            if action == "get_profile" {
                return MockURLProtocol.jsonResponse(url: url, object: [
                    "js": [
                        "status": 1,
                        "msg": "device conflict for MAC",
                        "block_msg": "Your STB is damaged. Call provider.",
                    ],
                ])
            }
            return MockURLProtocol.jsonResponse(url: url, object: ["js": [:]])
        }

        let portal = StalkerPortal(name: "Blocked", portalURL: "http://\(host)/portal.php", macAddress: "00:1A:79:11:22:33")
        let session = StalkerSession(portal: portal, httpClient: MockURLProtocol.makeTestHTTPClient())
        do {
            _ = try await session.connect(startWatchdog: false)
            Issue.record("Expected accountBlocked error")
        } catch let StalkerError.accountBlocked(message, isDeviceConflict) {
            #expect(isDeviceConflict)
            #expect(message.contains("STB is damaged"))
        } catch {
            Issue.record("Unexpected error: \(error)")
        }
    }

    @Test
    func status2CredentialsTriggersDoAuthAndSecondStep() async throws {
        let host = "session-status2.local"
        defer { MockURLProtocol.unregister(host: host) }

        final class Flags: @unchecked Sendable {
            let lock = NSLock()
            var didDoAuth = false
            var didSecondStep = false
        }
        let flags = Flags()

        MockURLProtocol.register(host: host) { request in
            let url = request.url!
            let q = MockURLProtocol.queryItems(from: request)
            switch q["action"] {
            case "handshake":
                return MockURLProtocol.jsonResponse(url: url, object: ["js": ["token": "T2"]])
            case "get_profile":
                if q["auth_second_step"] == "1" {
                    flags.lock.lock()
                    flags.didSecondStep = true
                    flags.lock.unlock()
                    return MockURLProtocol.jsonResponse(url: url, object: ["js": ["status": 0, "id": "1"]])
                }
                return MockURLProtocol.jsonResponse(url: url, object: ["js": ["status": 2]])
            case "do_auth":
                #expect(q["login"] == "alice")
                #expect(q["password"] == "secret")
                flags.lock.lock()
                flags.didDoAuth = true
                flags.lock.unlock()
                return MockURLProtocol.jsonResponse(url: url, object: ["js": true])
            default:
                return MockURLProtocol.jsonResponse(url: url, object: ["js": [:]])
            }
        }

        let portal = StalkerPortal(
            name: "Status2",
            portalURL: "http://\(host)/portal.php",
            macAddress: "00:1A:79:11:22:33",
            login: "alice",
            password: "secret"
        )
        let session = StalkerSession(portal: portal, httpClient: MockURLProtocol.makeTestHTTPClient())
        _ = try await session.connect(startWatchdog: false)
        #expect(flags.didDoAuth)
        #expect(flags.didSecondStep)
    }

    @Test
    func redirectDelegateKeepsHeadersOnSameHostAndStripsOnForeignHost() {
        var original = URLRequest(url: URL(string: "http://portal.example.com:8080/portal.php")!)
        original.setValue("Bearer SECRET_TOKEN", forHTTPHeaderField: "Authorization")
        original.setValue("mac=00%3A1A%3A79%3A11%3A22%3A33", forHTTPHeaderField: "Cookie")
        original.setValue("MAG250", forHTTPHeaderField: "X-User-Agent")

        let sameHostProposed = URLRequest(url: URL(string: "https://portal.example.com/portal.php")!)
        let sameHostResult = StalkerRedirectDelegate.rewriteRequestForRedirect(
            originalRequest: original,
            proposedRequest: sameHostProposed
        )
        #expect(sameHostResult.value(forHTTPHeaderField: "Authorization") == "Bearer SECRET_TOKEN")
        #expect(sameHostResult.value(forHTTPHeaderField: "Cookie") == "mac=00%3A1A%3A79%3A11%3A22%3A33")

        var foreignProposed = URLRequest(url: URL(string: "https://cdn.otherhost.com/stream.ts")!)
        foreignProposed.setValue("Bearer SECRET_TOKEN", forHTTPHeaderField: "Authorization")
        foreignProposed.setValue("mac=00%3A1A%3A79%3A11%3A22%3A33", forHTTPHeaderField: "Cookie")
        let foreignResult = StalkerRedirectDelegate.rewriteRequestForRedirect(
            originalRequest: original,
            proposedRequest: foreignProposed
        )
        #expect(foreignResult.value(forHTTPHeaderField: "Authorization") == nil)
        #expect(foreignResult.value(forHTTPHeaderField: "Cookie") == nil)
    }

    @Test
    func classifyPlainTextAuthFailures() {
        #expect(StalkerHTTPClient.classifyAuthFailure(data: Data("Authorization failed.".utf8), statusCode: 200) != nil)
        #expect(StalkerHTTPClient.classifyAuthFailure(data: Data("Access denied.".utf8), statusCode: 200) != nil)
        #expect(StalkerHTTPClient.classifyAuthFailure(data: Data("Unauthorized request.".utf8), statusCode: 200) != nil)
        #expect(StalkerHTTPClient.classifyAuthFailure(data: Data("{\"js\":{}}".utf8), statusCode: 200) == nil)
    }

    @Test
    func createLinkForcesRehandshakeOnSilentEmptyCmdResponseAndSendsActivityWatchdog() async throws {
        let host = "session-empty-createlink.local"
        defer { MockURLProtocol.unregister(host: host) }

        final class State: @unchecked Sendable {
            let lock = NSLock()
            var handshakeCount = 0
            var createLinkCount = 0
            var watchdogPlayTypes: [String] = []
            var watchdogChannelIDs: [String] = []
        }
        let state = State()

        MockURLProtocol.register(host: host) { request in
            let url = request.url!
            let q = MockURLProtocol.queryItems(from: request)
            switch q["action"] {
            case "handshake":
                state.lock.lock()
                state.handshakeCount += 1
                let n = state.handshakeCount
                state.lock.unlock()
                return MockURLProtocol.jsonResponse(url: url, object: ["js": ["token": "TOK_\(n)"]])
            case "get_profile":
                return MockURLProtocol.jsonResponse(url: url, object: ["js": ["id": "1", "status": 0, "watchdog_timeout": 90]])
            case "get_main_info":
                return MockURLProtocol.jsonResponse(url: url, object: ["js": ["mac": "00:1A:79:11:22:33"]])
            case "get_events":
                state.lock.lock()
                state.watchdogPlayTypes.append(q["cur_play_type"] ?? "")
                state.watchdogChannelIDs.append(q["event_active_id"] ?? "")
                state.lock.unlock()
                return MockURLProtocol.jsonResponse(url: url, object: ["js": ["data": ["id": "0"]]])
            case "create_link":
                state.lock.lock()
                state.createLinkCount += 1
                let call = state.createLinkCount
                state.lock.unlock()
                if call == 1 {
                    // Simulate Stalker silent expiry over HTTP 200
                    return MockURLProtocol.jsonResponse(url: url, object: ["js": ["cmd": ""]])
                }
                #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer TOK_2")
                return MockURLProtocol.jsonResponse(url: url, object: [
                    "js": ["cmd": "ffmpeg http://\(host)/live/99.m3u8?play_token=FRESH99"],
                ])
            default:
                return MockURLProtocol.jsonResponse(url: url, object: ["js": []])
            }
        }

        let portal = StalkerPortal(
            name: "ReauthCreateLink",
            portalURL: "http://\(host)/portal.php",
            macAddress: "00:1A:79:11:22:33"
        )
        let session = StalkerSession(portal: portal, httpClient: MockURLProtocol.makeTestHTTPClient())
        _ = try await session.connect(startWatchdog: false)
        await session.updatePlaybackActivity(playType: 1, itemID: "1054")

        let ch = StalkerChannel(id: "1054", number: 1054, name: "STAR MAA MOVIES HD", cmd: "ffrt http://127.0.0.1/ch/1054")
        let resolved = try await StalkerStreamResolver.resolveLiveChannel(ch, validateReachability: false, session: session)
        #expect(resolved.url.absoluteString == "http://\(host)/live/99.m3u8?play_token=FRESH99")
        #expect(state.handshakeCount == 2)
        #expect(state.createLinkCount == 2)
        #expect(state.watchdogPlayTypes.contains("1"))
        #expect(state.watchdogChannelIDs.contains("1054"))
    }
}
