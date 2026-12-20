import Foundation

public struct StalkerDiscoveryResult: Sendable, Hashable {
    public let endpointURL: String
    public let mode: PortalMode
    public let token: String?
    public let random: String?
    public let notValidToken: Bool

    public init(
        endpointURL: String,
        mode: PortalMode,
        token: String?,
        random: String?,
        notValidToken: Bool = false
    ) {
        self.endpointURL = endpointURL
        self.mode = mode
        self.token = token
        self.random = random
        self.notValidToken = notValidToken
    }
}

public enum StalkerEndpointDiscovery {
    public static func normalizeInputURL(_ raw: String) -> String {
        var trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        if !trimmed.contains("://") {
            trimmed = "http://" + trimmed
        }
        return trimmed
    }

    /// Builds ordered, deduplicated Stalker/Ministra endpoint probe candidates from any user-entered portal URL.
    public static func candidateEndpoints(from rawInput: String) throws -> [String] {
        let normalized = normalizeInputURL(rawInput)
        guard let url = URL(string: normalized),
              let scheme = url.scheme?.lowercased(),
              (scheme == "http" || scheme == "https"),
              let host = url.host,
              !host.isEmpty else {
            throw StalkerError.invalidPortalURL(rawInput)
        }

        let portPart = url.port.map { ":\($0)" } ?? ""
        let origin = "\(scheme)://\(host)\(portPart)"

        var rawPath = url.path
        while rawPath.hasSuffix("/") {
            rawPath.removeLast()
        }

        var candidates: [String] = []
        func appendUnique(_ value: String) {
            if !candidates.contains(value) {
                candidates.append(value)
            }
        }

        let lowerPath = rawPath.lowercased()
        if lowerPath.hasSuffix(".php") {
            appendUnique("\(origin)\(rawPath)")
        }

        // Compute stripped base path (removing trailing `/c`, `/stalker_portal/c`, `/server/load.php`, `/portal.php`).
        var basePath = rawPath
        let suffixesToStrip = [
            "/server/load.php",
            "/portal.php",
            "/load.php",
            "/c/index.html",
            "/c",
        ]
        for suffix in suffixesToStrip {
            if basePath.lowercased().hasSuffix(suffix) {
                basePath = String(basePath.dropLast(suffix.count))
                break
            }
        }
        while basePath.hasSuffix("/") {
            basePath.removeLast()
        }

        let base = basePath.isEmpty ? origin : "\(origin)\(basePath)"

        // When base path already points inside `/stalker_portal`, canonical `server/load.php` takes priority.
        if basePath.lowercased().hasSuffix("/stalker_portal") {
            appendUnique("\(base)/server/load.php")
            appendUnique("\(base)/portal.php")
        } else {
            appendUnique("\(base)/portal.php")
            appendUnique("\(base)/server/load.php")
            appendUnique("\(base)/stalker_portal/server/load.php")
        }
        appendUnique("\(origin)/portal.php")
        appendUnique("\(origin)/server/load.php")
        appendUnique("\(origin)/stalker_portal/server/load.php")

        return candidates
    }

    /// Computes the portal root directory preserving `/stalker_portal` when present (e.g.
    /// `https://host/stalker_portal/server/load.php` -> `https://host/stalker_portal`).
    public static func portalRootURL(from endpointOrPortalURL: String) -> String {
        let normalized = normalizeInputURL(endpointOrPortalURL)
        guard let url = URL(string: normalized),
              let scheme = url.scheme,
              let host = url.host else {
            return normalized
        }
        let portPart = url.port.map { ":\($0)" } ?? ""
        let origin = "\(scheme)://\(host)\(portPart)"

        var basePath = url.path
        while basePath.hasSuffix("/") {
            basePath.removeLast()
        }
        let suffixesToStrip = [
            "/server/load.php",
            "/portal.php",
            "/load.php",
            "/c/index.html",
            "/c",
        ]
        for suffix in suffixesToStrip {
            if basePath.lowercased().hasSuffix(suffix) {
                basePath = String(basePath.dropLast(suffix.count))
                break
            }
        }
        while basePath.hasSuffix("/") {
            basePath.removeLast()
        }
        return basePath.isEmpty ? origin : "\(origin)\(basePath)"
    }

    /// Resolves relative Stalker poster/logo URLs against the resolved portal root while rejecting unsafe schemes.
    /// Bare channel logo filenames (e.g. `29277.jpeg`) resolve to `<portalRoot>/misc/logos/320/<filename>`.
    public static func resolveArtworkURL(
        raw: String?,
        portalURL: String,
        isChannelLogo: Bool = false
    ) -> String? {
        guard let candidate = raw?.nilIfBlank else { return nil }
        if candidate.lowercased().hasPrefix("http://") || candidate.lowercased().hasPrefix("https://") {
            guard let url = URL(string: candidate),
                  url.user == nil, url.password == nil else {
                return nil
            }
            return url.absoluteString
        }
        // Reject javascript:, data:, file:, etc.
        if candidate.contains(":") && !candidate.hasPrefix("/") {
            return nil
        }
        let normalizedPortal = normalizeInputURL(portalURL)
        guard let base = URL(string: normalizedPortal),
              let scheme = base.scheme,
              let host = base.host else {
            return nil
        }
        let portPart = base.port.map { ":\($0)" } ?? ""
        let origin = "\(scheme)://\(host)\(portPart)"

        if isChannelLogo && !candidate.contains("/") {
            let root = portalRootURL(from: portalURL)
            let encoded = candidate.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? candidate
            return URL(string: "\(root)/misc/logos/320/\(encoded)")?.absoluteString
        }

        if candidate.hasPrefix("/") {
            return URL(string: origin + candidate)?.absoluteString
        }

        let root = portalRootURL(from: portalURL)
        return URL(string: "\(root)/\(candidate)")?.absoluteString
    }

    /// Probes candidate endpoints against a real portal to discover the working URL and full vs simple mode.
    /// Follows multi-hop landing-page redirects (e.g. `http://short.domain -> https://origin/stalker_portal/c/`)
    /// before probing Stalker API endpoints on the resolved host.
    public static func discover(
        portal: StalkerPortal,
        httpClient: StalkerHTTPClient
    ) async throws -> StalkerDiscoveryResult {
        let initialCandidates = try candidateEndpoints(from: portal.portalURL)
        let prehash = StalkerIdentity.prehash(forMAC: portal.macAddress)

        var queue: [String] = []
        var visited: Set<String> = []

        func enqueueFront(_ urls: [String]) {
            let fresh = urls.filter { !visited.contains($0) && !queue.contains($0) }
            if !fresh.isEmpty {
                queue.insert(contentsOf: fresh, at: 0)
            }
        }

        func enqueueBack(_ urls: [String]) {
            for item in urls where !visited.contains(item) && !queue.contains(item) {
                queue.append(item)
            }
        }

        // Step 1: Probe the user-entered landing URL if it does not already point directly to a .php endpoint,
        // so reseller short-links that 301-redirect across hosts reveal the real portal origin and path.
        let normalizedInput = normalizeInputURL(portal.portalURL)
        if let landingURL = URL(string: normalizedInput),
           !landingURL.path.lowercased().hasSuffix(".php") {
            do {
                let landingHeaders: [String: String] = [
                    "User-Agent": portal.customUserAgent ?? StalkerIdentity.defaultMAGUserAgent,
                    "Accept": "text/html,application/xhtml+xml,*/*;q=0.8",
                ]
                let landingResponse = try await httpClient.sendRaw(
                    url: landingURL,
                    headers: landingHeaders,
                    timeout: 10
                )
                if let finalURL = landingResponse.finalURL {
                    let finalClean = stripQuery(from: finalURL)
                    let inputClean = stripQuery(from: landingURL)
                    let hostChanged = finalURL.host?.lowercased() != landingURL.host?.lowercased()
                    let pathChanged = finalURL.path != landingURL.path && finalURL.path != "/"
                    if hostChanged || pathChanged || finalClean != inputClean {
                        if let redirectedCandidates = try? candidateEndpoints(from: finalClean) {
                            enqueueFront(redirectedCandidates)
                        }
                    }
                }
            } catch let stalkerErr as StalkerError {
                if case .cancelled = stalkerErr {
                    throw stalkerErr
                }
                // Landing probe failures fall through to candidate probing.
            } catch {
                // Non-fatal; continue with standard candidates.
            }
        }

        enqueueBack(initialCandidates)

        var lastError: Error?

        while !queue.isEmpty {
            let candidate = queue.removeFirst()
            guard visited.insert(candidate).inserted else { continue }

            let headers = StalkerIdentity.buildRequestHeaders(
                portal: portal,
                token: portal.persistedToken,
                endpointOverride: candidate
            )
            let handshakeParams: [String: String] = [
                "type": "stb",
                "action": "handshake",
                "token": portal.persistedToken ?? "",
                "prehash": prehash,
                "JsHttpRequest": "1-xml",
            ]

            do {
                let response = try await httpClient.send(
                    endpoint: candidate,
                    params: handshakeParams,
                    headers: headers,
                    timeout: 10
                )

                if response.statusCode == 404 {
                    continue
                }

                if response.statusCode >= 200 && response.statusCode < 300 {
                    if let parsed = parseHandshakeResponse(data: response.data), !parsed.token.isEmpty {
                        let resolvedEndpoint = response.finalURL.map { stripQuery(from: $0) } ?? candidate
                        return StalkerDiscoveryResult(
                            endpointURL: resolvedEndpoint,
                            mode: .full,
                            token: parsed.token,
                            random: parsed.random,
                            notValidToken: parsed.notValid
                        )
                    }

                    // If this probe redirected onto a new host or HTML portal landing page (e.g. `/stalker_portal/c/`),
                    // enqueue candidates derived from the redirected URL and skip probing `get_genres` on HTML.
                    if let finalURL = response.finalURL {
                        let finalClean = stripQuery(from: finalURL)
                        if finalClean != candidate,
                           let redirectedCandidates = try? candidateEndpoints(from: finalClean) {
                            enqueueFront(redirectedCandidates)
                        }
                        if looksLikeHTML(data: response.data) && !finalURL.path.lowercased().hasSuffix(".php") {
                            continue
                        }
                    } else if looksLikeHTML(data: response.data) {
                        continue
                    }

                    // Some simple/token-free portals return empty or non-token on handshake; probe get_genres.
                    let genreResponse = try await httpClient.send(
                        endpoint: candidate,
                        params: [
                            "type": "itv",
                            "action": "get_genres",
                            "JsHttpRequest": "1-xml",
                        ],
                        headers: headers,
                        timeout: 10
                    )
                    if genreResponse.statusCode >= 200 && genreResponse.statusCode < 300,
                       hasValidGenresPayload(data: genreResponse.data) {
                        let resolvedEndpoint = genreResponse.finalURL.map { stripQuery(from: $0) } ?? candidate
                        return StalkerDiscoveryResult(
                            endpointURL: resolvedEndpoint,
                            mode: .simple,
                            token: nil,
                            random: nil,
                            notValidToken: false
                        )
                    }
                }
            } catch let stalkerErr as StalkerError {
                lastError = stalkerErr
                if case .cancelled = stalkerErr {
                    throw stalkerErr
                }
                if case .networkError = stalkerErr {
                    // Stop probing remaining paths on the exact same unreachable host, but allow other redirected hosts.
                    let failedHost = URL(string: candidate)?.host?.lowercased()
                    queue.removeAll { URL(string: $0)?.host?.lowercased() == failedHost }
                    if queue.isEmpty {
                        throw stalkerErr
                    }
                }
            } catch {
                lastError = error
            }
        }

        if let stalkerErr = lastError as? StalkerError {
            throw stalkerErr
        }
        throw StalkerError.endpointNotFound(portal.portalURL)
    }

    private static func looksLikeHTML(data: Data) -> Bool {
        guard let prefix = String(data: data.prefix(256), encoding: .utf8)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased() else {
            return false
        }
        return prefix.hasPrefix("<!doctype html")
            || prefix.hasPrefix("<html")
            || prefix.hasPrefix("<head")
            || prefix.hasPrefix("<body")
            || prefix.contains("<title>")
    }

    private struct ParsedHandshake {
        let token: String
        let random: String?
        let notValid: Bool
    }

    private static func parseHandshakeResponse(data: Data) -> ParsedHandshake? {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let js = root["js"] as? [String: Any] else {
            return nil
        }
        let token = (js["token"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let random = js["random"] as? String
        let notValidRaw = js["not_valid"]
        let notValid: Bool
        if let num = notValidRaw as? Int {
            notValid = num == 1
        } else if let str = notValidRaw as? String {
            notValid = str == "1"
        } else if let flag = notValidRaw as? Bool {
            notValid = flag
        } else {
            notValid = false
        }
        return ParsedHandshake(token: token, random: random, notValid: notValid)
    }

    private static func hasValidGenresPayload(data: Data) -> Bool {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let js = root["js"] as? [[String: Any]] else {
            return false
        }
        return !js.isEmpty
    }

    private static func stripQuery(from url: URL) -> String {
        guard var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
            return url.absoluteString
        }
        components.query = nil
        components.fragment = nil
        return components.string ?? url.absoluteString
    }
}
