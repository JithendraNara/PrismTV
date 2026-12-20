import Foundation

/// Preserves Cookie/Authorization/MAG headers on same-host redirects (e.g. http -> https or port change),
/// and strips credentials when redirected to a different host (curl semantics).
public final class StalkerRedirectDelegate: NSObject, URLSessionTaskDelegate, Sendable {
    private static let sensitiveHeaders: Set<String> = [
        "authorization",
        "cookie",
        "proxy-authorization",
        "sn",
    ]

    public override init() {
        super.init()
    }

    public static func rewriteRequestForRedirect(
        originalRequest: URLRequest,
        proposedRequest: URLRequest
    ) -> URLRequest {
        var updated = proposedRequest
        let originalHost = originalRequest.url?.host?.lowercased()
        let nextHost = proposedRequest.url?.host?.lowercased()
        let sameHost = originalHost != nil && originalHost == nextHost

        if sameHost {
            // Re-apply original headers that Foundation may have stripped on scheme/port redirect.
            if let originalHeaders = originalRequest.allHTTPHeaderFields {
                for (key, value) in originalHeaders {
                    if updated.value(forHTTPHeaderField: key) == nil {
                        updated.setValue(value, forHTTPHeaderField: key)
                    }
                }
            }
        } else {
            // Foreign host: never leak portal credentials.
            if let existing = updated.allHTTPHeaderFields {
                for key in existing.keys where sensitiveHeaders.contains(key.lowercased()) {
                    updated.setValue(nil, forHTTPHeaderField: key)
                }
            }
        }
        return updated
    }

    public func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest
    ) async -> URLRequest? {
        guard let original = task.originalRequest else {
            return request
        }
        return Self.rewriteRequestForRedirect(originalRequest: original, proposedRequest: request)
    }
}

public actor PortalDebugLogStore {
    private var entries: [PortalDebugLogEntry] = []
    private let maxEntries: Int

    public init(maxEntries: Int = 200) {
        self.maxEntries = maxEntries
    }

    public func append(_ entry: PortalDebugLogEntry) {
        entries.append(entry)
        if entries.count > maxEntries {
            entries.removeFirst(entries.count - maxEntries)
        }
    }

    public func snapshot() -> [PortalDebugLogEntry] {
        entries.reversed()
    }

    public func clear() {
        entries.removeAll()
    }
}

public struct StalkerHTTPResponse: Sendable {
    public let statusCode: Int
    public let finalURL: URL?
    public let data: Data
    public let authFailureReason: String?

    public init(statusCode: Int, finalURL: URL?, data: Data, authFailureReason: String?) {
        self.statusCode = statusCode
        self.finalURL = finalURL
        self.data = data
        self.authFailureReason = authFailureReason
    }

    public var textBody: String {
        String(data: data, encoding: .utf8) ?? ""
    }
}

public final class StalkerHTTPClient: Sendable {
    private let session: URLSession
    private let redirectDelegate: StalkerRedirectDelegate
    public let logStore: PortalDebugLogStore

    public init(
        configuration: URLSessionConfiguration = .ephemeral,
        logStore: PortalDebugLogStore = PortalDebugLogStore()
    ) {
        let config = (configuration.copy() as? URLSessionConfiguration) ?? configuration
        config.httpShouldSetCookies = false
        config.httpCookieAcceptPolicy = .never
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.waitsForConnectivity = true

        let delegate = StalkerRedirectDelegate()
        self.redirectDelegate = delegate
        self.session = URLSession(configuration: config, delegate: delegate, delegateQueue: nil)
        self.logStore = logStore
    }

    deinit {
        session.invalidateAndCancel()
    }

    /// Detects Stalker plain-text HTTP 200 auth failure bodies as well as 401/403 status codes.
    public static func classifyAuthFailure(data: Data, statusCode: Int) -> String? {
        if statusCode == 401 || statusCode == 403 {
            return "HTTP \(statusCode)"
        }
        guard data.count < 512,
              let raw = String(data: data, encoding: .utf8) else {
            return nil
        }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let lowered = trimmed.lowercased()
        let exactMarkers = [
            "authorization failed.",
            "authorization failed",
            "access denied.",
            "access denied",
            "unauthorized request.",
            "unauthorized request",
        ]
        if exactMarkers.contains(where: { lowered == $0 || lowered.hasPrefix($0) }) {
            return trimmed
        }
        return nil
    }

    /// Encodes a Stalker `cmd` parameter while preserving `/` and avoiding double-encoding `%XX`.
    public static func encodeCommandValue(_ raw: String) -> String {
        // Allowed characters keep `/` and unreserved chars intact, encoding spaces and query delimiters.
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~/:")

        var result = ""
        result.reserveCapacity(raw.utf8.count)
        let chars = Array(raw)
        var i = 0
        while i < chars.count {
            let ch = chars[i]
            if ch == "%",
               i + 2 < chars.count,
               chars[i + 1].isHexDigit,
               chars[i + 2].isHexDigit {
                result.append(ch)
                result.append(chars[i + 1])
                result.append(chars[i + 2])
                i += 3
                continue
            }
            let str = String(ch)
            if let encoded = str.addingPercentEncoding(withAllowedCharacters: allowed) {
                result.append(encoded)
            } else {
                result.append(str)
            }
            i += 1
        }
        return result
    }

    public static func buildRequestURL(endpoint: String, params: [String: String]) throws -> URL {
        guard var components = URLComponents(string: endpoint) else {
            throw StalkerError.invalidPortalURL(endpoint)
        }

        var mergedParams = params
        if mergedParams["JsHttpRequest"] == nil {
            mergedParams["JsHttpRequest"] = "1-xml"
        }

        var queryAllowed = CharacterSet.urlQueryAllowed
        queryAllowed.remove(charactersIn: "&+=#?")

        let orderedKeys = mergedParams.keys.sorted()
        let pairs: [String] = orderedKeys.map { key in
            let value = mergedParams[key] ?? ""
            let encodedKey = key.addingPercentEncoding(withAllowedCharacters: queryAllowed) ?? key
            let encodedValue: String
            if key == "cmd" {
                encodedValue = encodeCommandValue(value)
            } else {
                encodedValue = value.addingPercentEncoding(withAllowedCharacters: queryAllowed) ?? value
            }
            return "\(encodedKey)=\(encodedValue)"
        }

        let existingQuery = components.percentEncodedQuery
        let newQuery = pairs.joined(separator: "&")
        if let existingQuery, !existingQuery.isEmpty {
            components.percentEncodedQuery = "\(existingQuery)&\(newQuery)"
        } else {
            components.percentEncodedQuery = newQuery
        }

        guard let finalURL = components.url else {
            throw StalkerError.invalidPortalURL(endpoint)
        }
        return finalURL
    }

    /// Bounded streaming probe reading up to `maxBytes` (default 4 KB) with a strict wall-clock deadline.
    /// Safe for endless MPEG-TS live streams and HLS manifests alike; never downloads full streams.
    public func probeInitialBytes(
        url: URL,
        headers: [String: String],
        maxBytes: Int = 4096,
        timeout: TimeInterval = 3.0
    ) async -> (ok: Bool, statusCode: Int, latencyMs: Int, sample: Data) {
        let scheme = url.scheme?.lowercased() ?? ""
        guard scheme == "http" || scheme == "https" else {
            return (true, 200, 0, Data())
        }

        let cap = max(32, maxBytes)
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.timeoutInterval = timeout
        for (key, value) in headers {
            request.setValue(value, forHTTPHeaderField: key)
        }
        if request.value(forHTTPHeaderField: "Range") == nil {
            request.setValue("bytes=0-\(cap - 1)", forHTTPHeaderField: "Range")
        }
        let probeRequest = request

        let started = Date()
        let timeoutMs = max(250, Int((timeout * 1000).rounded()))
        let result: (ok: Bool, statusCode: Int, sample: Data, detail: String)

        do {
            result = try await withThrowingTaskGroup(of: (Bool, Int, Data, String).self) { group in
                group.addTask { [session] in
                    let (bytes, response) = try await session.bytes(for: probeRequest)
                    let http = response as? HTTPURLResponse
                    let code = http?.statusCode ?? 0
                    guard (200..<300).contains(code) else {
                        return (false, code, Data(), "HTTP \(code)")
                    }
                    var sample = Data()
                    sample.reserveCapacity(min(cap, 4096))
                    for try await byte in bytes {
                        sample.append(byte)
                        if sample.count >= cap {
                            break
                        }
                    }
                    guard !sample.isEmpty else {
                        return (false, code, sample, "empty body")
                    }
                    if let authReason = Self.classifyAuthFailure(data: sample, statusCode: code) {
                        return (false, code, sample, authReason)
                    }
                    return (true, code, sample, "\(sample.count) bytes")
                }

                group.addTask {
                    try await Task.sleep(for: .milliseconds(timeoutMs))
                    return (false, 0, Data(), "timed out (\(timeoutMs)ms)")
                }

                let first = try await group.next() ?? (false, 0, Data(), "cancelled")
                group.cancelAll()
                return first
            }
        } catch {
            result = (false, 0, Data(), error.localizedDescription)
        }

        let elapsedMs = Int(Date().timeIntervalSince(started) * 1000)
        await logStore.append(
            PortalDebugLogEntry(
                action: "stream/probe",
                endpointHost: url.host ?? "stream",
                statusCode: result.statusCode,
                durationMs: elapsedMs,
                outcome: result.ok ? "ok" : "unreachable",
                detail: result.detail
            )
        )
        return (result.ok, result.statusCode, elapsedMs, result.sample)
    }

    /// Fast lightweight pre-flight check verifying a live stream edge server answers HTTP 2xx and delivers initial bytes
    /// without downloading endless MPEG-TS streams or hanging on dead redirects.
    public func probeStreamReachability(
        url: URL,
        headers: [String: String],
        timeout: TimeInterval = 2.8
    ) async -> Bool {
        let probe = await probeInitialBytes(url: url, headers: headers, maxBytes: 32, timeout: timeout)
        return probe.ok
    }

    /// Sends a raw GET without appending `JsHttpRequest=1-xml` (used to follow landing-page redirect chains).
    public func sendRaw(
        url: URL,
        headers: [String: String],
        timeout: TimeInterval = 10
    ) async throws -> StalkerHTTPResponse {
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.timeoutInterval = timeout

        for (key, value) in headers {
            request.setValue(value, forHTTPHeaderField: key)
        }

        let started = Date()
        do {
            let (data, response) = try await session.data(for: request)
            let elapsedMs = Int(Date().timeIntervalSince(started) * 1000)
            let http = response as? HTTPURLResponse
            let statusCode = http?.statusCode ?? 0
            let finalURL = http?.url ?? url
            let authFailure = Self.classifyAuthFailure(data: data, statusCode: statusCode)

            let outcome = statusCode >= 400 ? "http_error" : "ok"
            let detail: String
            if finalURL.absoluteString != url.absoluteString {
                detail = "redirected -> \(finalURL.host ?? finalURL.absoluteString)"
            } else {
                detail = "\(data.count) bytes"
            }

            await logStore.append(
                PortalDebugLogEntry(
                    action: "probe/landing",
                    endpointHost: url.host ?? url.absoluteString,
                    statusCode: statusCode,
                    durationMs: elapsedMs,
                    outcome: outcome,
                    detail: detail
                )
            )

            return StalkerHTTPResponse(
                statusCode: statusCode,
                finalURL: finalURL,
                data: data,
                authFailureReason: authFailure
            )
        } catch is CancellationError {
            throw StalkerError.cancelled
        } catch let urlError as URLError where urlError.code == .cancelled {
            throw StalkerError.cancelled
        } catch {
            let elapsedMs = Int(Date().timeIntervalSince(started) * 1000)
            await logStore.append(
                PortalDebugLogEntry(
                    action: "probe/landing",
                    endpointHost: url.host ?? url.absoluteString,
                    statusCode: 0,
                    durationMs: elapsedMs,
                    outcome: "network_error",
                    detail: error.localizedDescription
                )
            )
            throw StalkerError.networkError(error.localizedDescription)
        }
    }

    public func send(
        endpoint: String,
        params: [String: String],
        headers: [String: String],
        timeout: TimeInterval? = nil
    ) async throws -> StalkerHTTPResponse {
        let url = try Self.buildRequestURL(endpoint: endpoint, params: params)
        var request = URLRequest(url: url)
        request.httpMethod = "GET"

        let action = params["action"] ?? "request"
        let effectiveTimeout = timeout ?? (action == "create_link" ? 30 : 15)
        request.timeoutInterval = effectiveTimeout

        for (key, value) in headers {
            request.setValue(value, forHTTPHeaderField: key)
        }

        let started = Date()
        do {
            let (data, response) = try await session.data(for: request)
            let elapsedMs = Int(Date().timeIntervalSince(started) * 1000)
            let http = response as? HTTPURLResponse
            let statusCode = http?.statusCode ?? 0
            let authFailure = Self.classifyAuthFailure(data: data, statusCode: statusCode)

            let outcome: String
            let detail: String
            if let authFailure {
                outcome = "auth_failure"
                detail = authFailure
            } else if statusCode >= 400 {
                outcome = "http_error"
                detail = HTTPURLResponse.localizedString(forStatusCode: statusCode)
            } else {
                outcome = "ok"
                detail = "\(data.count) bytes"
            }

            await logStore.append(
                PortalDebugLogEntry(
                    action: "\(params["type"] ?? "?")/\(action)",
                    endpointHost: url.host ?? endpoint,
                    statusCode: statusCode,
                    durationMs: elapsedMs,
                    outcome: outcome,
                    detail: detail
                )
            )

            return StalkerHTTPResponse(
                statusCode: statusCode,
                finalURL: http?.url ?? url,
                data: data,
                authFailureReason: authFailure
            )
        } catch is CancellationError {
            throw StalkerError.cancelled
        } catch let urlError as URLError where urlError.code == .cancelled {
            throw StalkerError.cancelled
        } catch {
            let elapsedMs = Int(Date().timeIntervalSince(started) * 1000)
            await logStore.append(
                PortalDebugLogEntry(
                    action: "\(params["type"] ?? "?")/\(action)",
                    endpointHost: url.host ?? endpoint,
                    statusCode: 0,
                    durationMs: elapsedMs,
                    outcome: "network_error",
                    detail: error.localizedDescription
                )
            )
            throw StalkerError.networkError(error.localizedDescription)
        }
    }
}
