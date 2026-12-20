import Foundation
import Testing
@testable import StalkerKit

@Suite(.serialized)
struct StalkerEndpointDiscoveryTests {
    @Test
    func candidateOrderFromCommonPortalURLs() throws {
        let fromC = try StalkerEndpointDiscovery.candidateEndpoints(from: "http://portal.test:8080/c/")
        #expect(fromC[0] == "http://portal.test:8080/portal.php")
        #expect(fromC[1] == "http://portal.test:8080/server/load.php")
        #expect(fromC[2] == "http://portal.test:8080/stalker_portal/server/load.php")

        let fromStalkerC = try StalkerEndpointDiscovery.candidateEndpoints(from: "portal.test/stalker_portal/c/")
        #expect(fromStalkerC[0] == "http://portal.test/stalker_portal/server/load.php")
        #expect(fromStalkerC[1] == "http://portal.test/stalker_portal/portal.php")

        let fromDirectPHP = try StalkerEndpointDiscovery.candidateEndpoints(from: "https://iptv.test/custom/portal.php")
        #expect(fromDirectPHP[0] == "https://iptv.test/custom/portal.php")
    }

    @Test
    func discoverFallsBackFromPortalPHPToServerLoadPHP() async throws {
        let host = "discover-fallback.local"
        defer { MockURLProtocol.unregister(host: host) }

        MockURLProtocol.register(host: host) { request in
            let url = request.url!
            if url.path == "/portal.php" {
                return MockURLProtocol.textResponse(url: url, statusCode: 404, body: "Not Found")
            }
            if url.path == "/server/load.php" {
                return MockURLProtocol.jsonResponse(url: url, object: [
                    "js": ["token": "ABCDEF1234567890", "random": "rand42"],
                ])
            }
            return MockURLProtocol.textResponse(url: url, statusCode: 404, body: "Not Found")
        }

        let portal = StalkerPortal(name: "Fallback", portalURL: "http://\(host)/c/", macAddress: "00:1A:79:11:22:33")
        let result = try await StalkerEndpointDiscovery.discover(
            portal: portal,
            httpClient: MockURLProtocol.makeTestHTTPClient()
        )
        #expect(result.endpointURL == "http://\(host)/server/load.php")
        #expect(result.mode == .full)
        #expect(result.token == "ABCDEF1234567890")
    }

    @Test
    func discoverClassifiesSimpleTokenFreePortal() async throws {
        let host = "discover-simple.local"
        defer { MockURLProtocol.unregister(host: host) }

        MockURLProtocol.register(host: host) { request in
            let url = request.url!
            let q = MockURLProtocol.queryItems(from: request)
            if url.path == "/portal.php" && q["action"] == "handshake" {
                return MockURLProtocol.textResponse(url: url, statusCode: 200, body: "")
            }
            if url.path == "/portal.php" && q["action"] == "get_genres" {
                return MockURLProtocol.jsonResponse(url: url, object: [
                    "js": [["id": "1", "title": "News", "alias": "news"]],
                ])
            }
            return MockURLProtocol.textResponse(url: url, statusCode: 404, body: "Not Found")
        }

        let portal = StalkerPortal(name: "Simple", portalURL: "http://\(host)/c/", macAddress: "00:1A:79:11:22:33")
        let result = try await StalkerEndpointDiscovery.discover(
            portal: portal,
            httpClient: MockURLProtocol.makeTestHTTPClient()
        )
        #expect(result.endpointURL == "http://\(host)/portal.php")
        #expect(result.mode == .simple)
        #expect(result.token == nil)
    }

    @Test
    func artworkURLResolutionAndSafety() {
        #expect(
            StalkerEndpointDiscovery.resolveArtworkURL(raw: "/logos/hbo.png", portalURL: "http://tv.test:8080/c/")
                == "http://tv.test:8080/logos/hbo.png"
        )
        #expect(
            StalkerEndpointDiscovery.resolveArtworkURL(raw: "https://cdn.test/img.jpg", portalURL: "http://tv.test/c/")
                == "https://cdn.test/img.jpg"
        )
        #expect(
            StalkerEndpointDiscovery.resolveArtworkURL(
                raw: "29277.jpeg",
                portalURL: "https://origin.test/stalker_portal/server/load.php",
                isChannelLogo: true
            ) == "https://origin.test/stalker_portal/misc/logos/320/29277.jpeg"
        )
        #expect(
            StalkerEndpointDiscovery.resolveArtworkURL(
                raw: "/stalker_portal/screenshots/3109/310853.jpg",
                portalURL: "https://origin.test/stalker_portal/server/load.php",
                isChannelLogo: false
            ) == "https://origin.test/stalker_portal/screenshots/3109/310853.jpg"
        )
        #expect(StalkerEndpointDiscovery.resolveArtworkURL(raw: "javascript:alert(1)", portalURL: "http://tv.test/c/") == nil)
        #expect(StalkerEndpointDiscovery.resolveArtworkURL(raw: "http://user:pass@evil.test/a.png", portalURL: "http://tv.test/c/") == nil)
    }

    @Test
    func discoverFollowsMultiHopRedirectChainAndSetsCandidateReferer() async throws {
        let shortHost = "short-hop.local"
        let midHost = "mid-hop.local"
        let originHost = "origin-stalker.local"
        defer {
            MockURLProtocol.unregister(host: shortHost)
            MockURLProtocol.unregister(host: midHost)
            MockURLProtocol.unregister(host: originHost)
        }

        MockURLProtocol.register(host: shortHost) { request in
            MockURLProtocol.redirectResponse(url: request.url!, location: "https://\(midHost)/")
        }
        MockURLProtocol.register(host: midHost) { request in
            MockURLProtocol.redirectResponse(url: request.url!, location: "https://\(originHost)/stalker_portal/c/")
        }
        MockURLProtocol.register(host: originHost) { request in
            let url = request.url!
            if url.path == "/stalker_portal/c/" {
                return MockURLProtocol.textResponse(url: url, statusCode: 200, body: "<html><title>stalker_portal</title></html>")
            }
            if url.path == "/stalker_portal/server/load.php" {
                let referer = request.value(forHTTPHeaderField: "Referer") ?? ""
                guard referer == "https://\(originHost)/stalker_portal/c/" else {
                    return MockURLProtocol.textResponse(url: url, statusCode: 403, body: "Bad Referer: \(referer)")
                }
                return MockURLProtocol.jsonResponse(url: url, object: [
                    "js": ["token": "REDIRECT_TOK_999", "random": "rnd88"],
                ])
            }
            return MockURLProtocol.textResponse(url: url, statusCode: 404, body: "Not Found")
        }

        let portal = StalkerPortal(name: "Redirected", portalURL: "http://\(shortHost)", macAddress: "00:1A:79:12:34:56")
        let result = try await StalkerEndpointDiscovery.discover(
            portal: portal,
            httpClient: MockURLProtocol.makeTestHTTPClient()
        )
        #expect(result.endpointURL == "https://\(originHost)/stalker_portal/server/load.php")
        #expect(result.mode == .full)
        #expect(result.token == "REDIRECT_TOK_999")
    }
}
