import Foundation

/// Optional TMDB metadata enrichment service (supports both v3 API Key and v4 Bearer Read Access Token).
public actor TMDBService {
    private let httpClient: StalkerHTTPClient
    private let store: PrismStore?
    private var cache: [String: TMDBMetadata] = [:]
    private var loadedFromDisk = false

    public init(httpClient: StalkerHTTPClient = StalkerHTTPClient(), store: PrismStore? = nil) {
        self.httpClient = httpClient
        self.store = store
    }

    public func lookup(
        title: String,
        year: String?,
        isSeries: Bool,
        apiKeyOrToken: String
    ) async -> TMDBMetadata? {
        guard let credential = apiKeyOrToken.nilIfBlank else { return nil }
        if !loadedFromDisk, let store {
            cache = await store.loadTMDBCache()
            loadedFromDisk = true
        }

        let cleanedTitle = Self.cleanSearchTitle(title)
        guard !cleanedTitle.isEmpty else { return nil }
        let cacheKey = "\(isSeries ? "tv" : "movie"):\(cleanedTitle.lowercased()):\(year ?? "")"
        if let existing = cache[cacheKey] {
            return existing
        }

        let mediaType = isSeries ? "tv" : "movie"
        var searchComps = URLComponents(string: "https://api.themoviedb.org/3/search/\(mediaType)")!
        var queryItems: [URLQueryItem] = [
            URLQueryItem(name: "query", value: cleanedTitle),
            URLQueryItem(name: "include_adult", value: "false"),
        ]
        if let year = year?.nilIfBlank, year.count == 4 {
            queryItems.append(URLQueryItem(name: isSeries ? "first_air_date_year" : "year", value: year))
        }

        var headers: [String: String] = ["Accept": "application/json"]
        let isBearerToken = credential.count > 40 || credential.contains(".")
        if isBearerToken {
            headers["Authorization"] = "Bearer \(credential)"
        } else {
            queryItems.append(URLQueryItem(name: "api_key", value: credential))
        }
        searchComps.queryItems = queryItems

        guard let searchURL = searchComps.url,
              let searchResp = try? await httpClient.sendRaw(url: searchURL, headers: headers, timeout: 10),
              searchResp.statusCode >= 200 && searchResp.statusCode < 300,
              let searchObj = try? JSONSerialization.jsonObject(with: searchResp.data) as? [String: Any],
              let results = searchObj["results"] as? [[String: Any]],
              let first = results.first,
              let tmdbID = first["id"] as? Int else {
            return nil
        }

        // Fetch full details + credits + trailer videos.
        var detailComps = URLComponents(string: "https://api.themoviedb.org/3/\(mediaType)/\(tmdbID)")!
        var detailItems: [URLQueryItem] = [
            URLQueryItem(name: "append_to_response", value: "credits,videos"),
        ]
        if !isBearerToken {
            detailItems.append(URLQueryItem(name: "api_key", value: credential))
        }
        detailComps.queryItems = detailItems

        var detailObj: [String: Any] = first
        if let detailURL = detailComps.url,
           let detailResp = try? await httpClient.sendRaw(url: detailURL, headers: headers, timeout: 10),
           detailResp.statusCode >= 200 && detailResp.statusCode < 300,
           let parsed = try? JSONSerialization.jsonObject(with: detailResp.data) as? [String: Any] {
            detailObj = parsed
        }

        let metadata = Self.parseDetail(detailObj, tmdbID: tmdbID, fallbackTitle: cleanedTitle, isSeries: isSeries)
        cache[cacheKey] = metadata
        if let store {
            let snapshot = cache
            try? await store.saveTMDBCache(snapshot)
        }
        return metadata
    }

    public static func cleanSearchTitle(_ raw: String) -> String {
        var s = raw
        // Strip common IPTV prefixes/suffixes like `[4K]`, `(2025)`, `EN - `, `| NETFLIX`
        let patterns = [
            #"\s*\[[^\]]*\]\s*"#,
            #"\s*\((?:19|20)\d{2}\)\s*"#,
            #"(?i)\s*-\s*(?:NETFLIX|PRIME|APPLE TV\+|DISNEY\+|HBO|HULU|CRAVE|PARAMOUNT\+).*$"#,
            #"(?i)\b(?:4K|UHD|FHD|HD|1080p|2160p|720p|HEVC|H\.?265|Eng Subtitle|Multi-Sub)\b"#,
        ]
        for pattern in patterns {
            s = s.replacingOccurrences(of: pattern, with: " ", options: .regularExpression)
        }
        s = s.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
        return s.trimmingCharacters(in: CharacterSet(charactersIn: " -|:_"))
    }

    private static func parseDetail(
        _ obj: [String: Any],
        tmdbID: Int,
        fallbackTitle: String,
        isSeries: Bool
    ) -> TMDBMetadata {
        let title = (obj[isSeries ? "name" : "title"] as? String)?.nilIfBlank ?? fallbackTitle
        let overview = (obj["overview"] as? String)?.nilIfBlank
        let poster = (obj["poster_path"] as? String)?.nilIfBlank.map { "https://image.tmdb.org/t/p/w500\($0)" }
        let backdrop = (obj["backdrop_path"] as? String)?.nilIfBlank.map { "https://image.tmdb.org/t/p/w1280\($0)" }

        let rating: String?
        if let vote = obj["vote_average"] as? Double, vote > 0.1 {
            rating = String(format: "%.1f", vote)
        } else {
            rating = nil
        }

        let dateKey = isSeries ? "first_air_date" : "release_date"
        let year = (obj[dateKey] as? String)?.nilIfBlank.map { String($0.prefix(4)) }

        let genres: String?
        if let genreArr = obj["genres"] as? [[String: Any]] {
            let names = genreArr.compactMap { ($0["name"] as? String)?.nilIfBlank }
            genres = names.isEmpty ? nil : names.joined(separator: ", ")
        } else {
            genres = nil
        }

        var director: String?
        var cast: String?
        if let credits = obj["credits"] as? [String: Any] {
            if let castArr = credits["cast"] as? [[String: Any]] {
                let names = castArr.prefix(6).compactMap { ($0["name"] as? String)?.nilIfBlank }
                if !names.isEmpty { cast = names.joined(separator: ", ") }
            }
            if let crewArr = credits["crew"] as? [[String: Any]] {
                director = crewArr.first(where: { ($0["job"] as? String) == "Director" })?["name"] as? String
            }
        }
        if director == nil, let creators = obj["created_by"] as? [[String: Any]] {
            let names = creators.compactMap { ($0["name"] as? String)?.nilIfBlank }
            if !names.isEmpty { director = names.joined(separator: ", ") }
        }

        var trailerURL: String?
        if let videos = obj["videos"] as? [String: Any],
           let results = videos["results"] as? [[String: Any]] {
            let yt = results.first(where: {
                ($0["site"] as? String)?.lowercased() == "youtube"
                    && (($0["type"] as? String)?.lowercased() == "trailer" || ($0["type"] as? String)?.lowercased() == "teaser")
            }) ?? results.first(where: { ($0["site"] as? String)?.lowercased() == "youtube" })
            if let key = (yt?["key"] as? String)?.nilIfBlank {
                trailerURL = "https://www.youtube.com/watch?v=\(key)"
            }
        }

        return TMDBMetadata(
            tmdbID: tmdbID,
            title: title,
            overview: overview,
            posterURL: poster,
            backdropURL: backdrop,
            rating: rating,
            year: year,
            genres: genres,
            director: director,
            cast: cast,
            trailerURL: trailerURL
        )
    }
}
