import Foundation

/// Extracts credentials from IPTV stream URLs and HTTP headers so they can be
/// registered with `AetherEngine`'s `EngineLog.registerSecret(_:)` and scrubbed
/// from every diagnostic log line and debug export.
public enum EngineLogSecretExtractor {
    public static let minimumLength = 4

    private static let routeWords: Set<String> = [
        "auth", "channel", "channels", "dash", "get", "hls", "iptv", "live",
        "media", "movie", "movies", "play", "playlist", "proxy", "series",
        "stream", "streams", "timeshift", "video", "videos", "vod",
    ]

    private static let longLayoutRoutes: Set<String> = ["live", "movie", "series", "timeshift"]

    private static let sensitiveHeaderNames: Set<String> = [
        "authorization",
        "cookie",
        "x-auth-token",
        "x-api-key",
        "token",
    ]

    public static func secrets(for url: URL, headers: [String: String]) -> Set<String> {
        let quotedTokenPattern = /(?i)token="([^"]+)"/
        var result: Set<String> = []

        if let components = URLComponents(url: url, resolvingAgainstBaseURL: false) {
            if let user = components.user { result.insert(user) }
            if let password = components.password { result.insert(password) }
        }

        result.formUnion(shortXtreamCredentials(in: url))
        result.formUnion(longXtreamCredentials(in: url))

        for (rawName, rawValue) in headers {
            let name = rawName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let value = rawValue.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !value.isEmpty else { continue }

            let isSensitiveName = sensitiveHeaderNames.contains(name)
            let hasAuthScheme = value.range(of: #"(?i)^(bearer|basic)\s+"#, options: .regularExpression) != nil
            let hasQuotedToken = value.contains(quotedTokenPattern)

            if isSensitiveName || hasAuthScheme || hasQuotedToken {
                result.insert(value)
                if let space = value.firstIndex(of: " "), isSensitiveName || hasAuthScheme {
                    let suffix = value[value.index(after: space)...].trimmingCharacters(in: .whitespaces)
                    if !suffix.isEmpty { result.insert(suffix) }
                }
                for match in value.matches(of: quotedTokenPattern) {
                    result.insert(String(match.output.1))
                }
            }
        }

        return result.filter { $0.utf8.count >= minimumLength }
    }

    /// `/{user}/{password}/{numericId}[.ext]` (3 path segments).
    public static func shortXtreamCredentials(in url: URL) -> [String] {
        let segments = pathSegments(of: url)
        guard segments.count == 3 else { return [] }
        let id = segments[2].split(separator: ".", maxSplits: 1).first.map(String.init) ?? ""
        guard !id.isEmpty, id.allSatisfy({ $0.isASCII && $0.isNumber }) else { return [] }
        return segments[0...1].filter { !routeWords.contains($0.lowercased()) }
    }

    /// `/live|movie|series|timeshift/{user}/{password}/...` (4+ path segments).
    public static func longXtreamCredentials(in url: URL) -> [String] {
        let segments = pathSegments(of: url)
        guard segments.count >= 4, longLayoutRoutes.contains(segments[0].lowercased()) else { return [] }
        return segments[1...2].filter { !routeWords.contains($0.lowercased()) }
    }

    private static func pathSegments(of url: URL) -> [String] {
        url.path(percentEncoded: false)
            .split(separator: "/", omittingEmptySubsequences: true)
            .map(String.init)
    }
}
