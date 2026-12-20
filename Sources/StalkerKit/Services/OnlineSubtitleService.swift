import Foundation

public struct IMDbTitleMatch: Identifiable, Sendable, Hashable {
    public var id: String { imdbID }
    public let imdbID: String
    public let title: String
    public let year: String?
    public let kind: String
    public let stars: String?
    public let posterURL: String?

    public var isSeries: Bool {
        let lower = kind.lowercased()
        return lower.contains("series") || lower.contains("tv")
    }

    public init(
        imdbID: String,
        title: String,
        year: String? = nil,
        kind: String = "movie",
        stars: String? = nil,
        posterURL: String? = nil
    ) {
        self.imdbID = imdbID
        self.title = title
        self.year = year
        self.kind = kind
        self.stars = stars
        self.posterURL = posterURL
    }
}

public struct OnlineSubtitleHit: Identifiable, Sendable, Hashable {
    public let id: String
    public let imdbID: String
    public let languageCode: String
    public let languageName: String
    public let fileName: String
    public let releaseName: String
    public let downloadURL: URL

    public init(
        id: String,
        imdbID: String,
        languageCode: String,
        languageName: String,
        fileName: String,
        releaseName: String,
        downloadURL: URL
    ) {
        self.id = id
        self.imdbID = imdbID
        self.languageCode = languageCode
        self.languageName = languageName
        self.fileName = fileName
        self.releaseName = releaseName
        self.downloadURL = downloadURL
    }
}

/// Zero-API-key online subtitle lookup & IMDb quick-metadata fallback service.
/// Resolves media titles via IMDb's public suggestion endpoint and fetches direct UTF-8 `.srt`
/// subtitle tracks via OpenSubtitles v3 public JSON endpoints.
public actor OnlineSubtitleService {
    private let httpClient: StalkerHTTPClient
    private let imdbBaseURL: String
    private let subtitleBaseURL: String

    public init(
        httpClient: StalkerHTTPClient = StalkerHTTPClient(),
        imdbBaseURL: String = "https://v3.sg.media-imdb.com",
        subtitleBaseURL: String = "https://opensubtitles-v3.strem.io"
    ) {
        self.httpClient = httpClient
        self.imdbBaseURL = imdbBaseURL.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        self.subtitleBaseURL = subtitleBaseURL.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
    }

    // MARK: - Title Normalization & Language Helpers

    public static func cleanMediaQuery(_ raw: String) -> String {
        var s = TMDBService.cleanSearchTitle(raw)
        let extraPatterns = [
            #"(?i)^(?:EN|ENG|IN|IND|HI|HIN|UK|US|FR|ES|DE|AR|MULTI|4K|UHD|FHD|HD|VOD)\s*[\|\-:]\s*"#,
            #"(?i)\bS\d{1,2}\s*E\d{1,3}\b"#,
            #"(?i)\bSeason\s*\d+\b"#,
            #"(?i)\bEpisode\s*\d+\b"#,
            #"(?i)\b(?:WEB-?DL|WEBRip|BluRay|HDR10\+?|DV|Dolby\s*Vision|DDP?5\.1|ATMOS|x264|x265|AAC|REMUX)\b"#,
        ]
        for pattern in extraPatterns {
            s = s.replacingOccurrences(of: pattern, with: " ", options: .regularExpression)
        }
        s = s.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
        return s.trimmingCharacters(in: CharacterSet(charactersIn: " -|:_.()[]"))
    }

    public static func languageDisplayName(for code: String) -> String {
        switch code.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "en", "eng": return "English"
        case "hi", "hin": return "Hindi"
        case "es", "spa": return "Spanish"
        case "fr", "fre", "fra": return "French"
        case "ar", "ara": return "Arabic"
        case "de", "deu", "ger": return "German"
        case "pt", "por", "pob": return "Portuguese"
        case "it", "ita": return "Italian"
        case "te", "tel": return "Telugu"
        case "ta", "tam": return "Tamil"
        case "ml", "mal": return "Malayalam"
        case "kn", "kan": return "Kannada"
        case "bn", "ben": return "Bengali"
        case "ur", "urd": return "Urdu"
        case "tr", "tur": return "Turkish"
        case "ru", "rus": return "Russian"
        case "ja", "jpn": return "Japanese"
        case "ko", "kor": return "Korean"
        case "zh", "zho", "chi": return "Chinese"
        case "nl", "nld", "dut": return "Dutch"
        case "pl", "pol": return "Polish"
        default: return code.uppercased()
        }
    }

    public static func matchesLanguageFilter(code: String, filter: String) -> Bool {
        let f = filter.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if f.isEmpty || f == "all" { return true }
        let c = code.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if c == f { return true }
        return languageDisplayName(for: c).lowercased() == languageDisplayName(for: f).lowercased()
    }

    // MARK: - IMDb Title Resolution (Zero-Key)

    public func resolveIMDbMatches(
        query: String,
        year: String? = nil,
        preferSeries: Bool = false
    ) async -> [IMDbTitleMatch] {
        let cleaned = Self.cleanMediaQuery(query)
        guard !cleaned.isEmpty else { return [] }

        let normalized = cleaned
            .lowercased()
            .replacingOccurrences(of: #"[^a-z0-9]+"#, with: "_", options: .regularExpression)
            .trimmingCharacters(in: CharacterSet(charactersIn: "_"))
        guard let firstScalar = normalized.first else { return [] }

        let firstChar = (firstScalar.isLetter || firstScalar.isNumber) ? String(firstScalar) : "x"
        let encoded = normalized.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? normalized
        guard let url = URL(string: "\(imdbBaseURL)/suggestion/\(firstChar)/\(encoded).json") else {
            return []
        }

        let headers = [
            "Accept": "application/json",
            "User-Agent": "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7)",
        ]
        guard let resp = try? await httpClient.sendRaw(url: url, headers: headers, timeout: 10),
              resp.statusCode >= 200 && resp.statusCode < 300,
              let root = try? JSONSerialization.jsonObject(with: resp.data) as? [String: Any],
              let entries = root["d"] as? [[String: Any]] else {
            return []
        }

        let cleanLower = cleaned.lowercased()
        let targetYearInt = year.flatMap { Int($0.prefix(4)) }

        var matches: [(IMDbTitleMatch, Int)] = []
        for entry in entries {
            guard let id = entry["id"] as? String, id.hasPrefix("tt"),
                  let title = (entry["l"] as? String)?.nilIfBlank else {
                continue
            }
            let kind = (entry["qid"] as? String)?.nilIfBlank
                ?? (entry["q"] as? String)?.nilIfBlank
                ?? "movie"
            let yearInt = entry["y"] as? Int
            let yearStr = yearInt.map(String.init)
            let stars = (entry["s"] as? String)?.nilIfBlank
            let poster = (entry["i"] as? [String: Any])?["imageUrl"] as? String

            let match = IMDbTitleMatch(
                imdbID: id,
                title: title,
                year: yearStr,
                kind: kind,
                stars: stars,
                posterURL: poster
            )

            var score = 0
            if title.lowercased() == cleanLower { score += 50 }
            else if title.lowercased().hasPrefix(cleanLower) { score += 25 }
            if match.isSeries == preferSeries { score += 30 }
            if let ty = targetYearInt, let y = yearInt {
                if ty == y { score += 35 }
                else if abs(ty - y) <= 1 { score += 15 }
            }
            if poster != nil { score += 5 }
            matches.append((match, score))
        }

        matches.sort { lhs, rhs in
            if lhs.1 != rhs.1 { return lhs.1 > rhs.1 }
            return lhs.0.title < rhs.0.title
        }
        return Array(matches.prefix(8).map(\.0))
    }

    // MARK: - OpenSubtitles v3 Search & SRT Download (Zero-Key)

    public func searchSubtitles(
        imdbID: String,
        isSeries: Bool,
        season: Int? = nil,
        episode: Int? = nil,
        preferredLanguage: String = "en"
    ) async -> [OnlineSubtitleHit] {
        let trimmedID = imdbID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmedID.hasPrefix("tt") else { return [] }

        let endpoint: String
        if isSeries {
            let s = max(1, season ?? 1)
            let e = max(1, episode ?? 1)
            endpoint = "\(subtitleBaseURL)/subtitles/series/\(trimmedID):\(s):\(e).json"
        } else {
            endpoint = "\(subtitleBaseURL)/subtitles/movie/\(trimmedID).json"
        }

        guard let url = URL(string: endpoint) else { return [] }
        let headers = [
            "Accept": "application/json",
            "User-Agent": "PrismTV/1.0",
        ]
        guard let resp = try? await httpClient.sendRaw(url: url, headers: headers, timeout: 12),
              resp.statusCode >= 200 && resp.statusCode < 300,
              let root = try? JSONSerialization.jsonObject(with: resp.data) as? [String: Any],
              let list = root["subtitles"] as? [[String: Any]] else {
            return []
        }

        var seenURLs: Set<String> = []
        var hits: [OnlineSubtitleHit] = []
        hits.reserveCapacity(list.count)

        for (index, item) in list.enumerated() {
            guard let urlStr = (item["url"] as? String)?.nilIfBlank,
                  let dlURL = URL(string: urlStr),
                  seenURLs.insert(urlStr).inserted else {
                continue
            }
            let rawID = (item["id"] as? String)?.nilIfBlank ?? "\(trimmedID)-\(index)"
            let langCode = (item["lang"] as? String)?.nilIfBlank ?? "eng"
            let langName = Self.languageDisplayName(for: langCode)
            let fileName = (item["subtitleFileName"] as? String)?.nilIfBlank
                ?? (item["file_name"] as? String)?.nilIfBlank
                ?? "\(trimmedID)_\(langCode).srt"
            let release = (item["movieReleaseName"] as? String)?.nilIfBlank ?? fileName

            hits.append(
                OnlineSubtitleHit(
                    id: rawID,
                    imdbID: trimmedID,
                    languageCode: langCode,
                    languageName: langName,
                    fileName: fileName,
                    releaseName: release,
                    downloadURL: dlURL
                )
            )
        }

        let pref = preferredLanguage.trimmingCharacters(in: .whitespacesAndNewlines)
        hits.sort { lhs, rhs in
            let lMatch = !pref.isEmpty && Self.matchesLanguageFilter(code: lhs.languageCode, filter: pref)
            let rMatch = !pref.isEmpty && Self.matchesLanguageFilter(code: rhs.languageCode, filter: pref)
            if lMatch != rMatch { return lMatch }
            let lEn = Self.matchesLanguageFilter(code: lhs.languageCode, filter: "en")
            let rEn = Self.matchesLanguageFilter(code: rhs.languageCode, filter: "en")
            if lEn != rEn { return lEn }
            return lhs.languageName < rhs.languageName
        }

        return hits
    }

    public func downloadSubtitleFile(_ hit: OnlineSubtitleHit) async throws -> URL {
        let headers = ["User-Agent": "PrismTV/1.0"]
        let resp = try await httpClient.sendRaw(url: hit.downloadURL, headers: headers, timeout: 15)
        guard resp.statusCode >= 200 && resp.statusCode < 300, !resp.data.isEmpty else {
            throw StalkerError.httpError(statusCode: resp.statusCode, message: "Subtitle download failed")
        }

        let rawData = XMLTVParser.decompressIfGzipped(resp.data)
        let dir = FileManager.default.temporaryDirectory
            .appending(path: "PrismTVSubtitles", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

        let ext = hit.fileName.lowercased().hasSuffix(".vtt") ? "vtt" : "srt"
        let safeStem = hit.fileName
            .replacingOccurrences(of: #"\.(?:srt|vtt|ass|ssa)$"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: #"[^A-Za-z0-9._-]+"#, with: "_", options: .regularExpression)
            .prefix(48)
        let uniqueName = "\(safeStem.isEmpty ? hit.imdbID : String(safeStem))_\(hit.languageCode)_\(hit.id.prefix(8)).\(ext)"
        let dest = dir.appending(path: uniqueName, directoryHint: .notDirectory)
        try rawData.write(to: dest, options: .atomic)
        return dest
    }
}
