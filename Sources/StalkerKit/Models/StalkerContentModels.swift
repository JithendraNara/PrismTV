import Foundation

// MARK: - Flexible Stalker JSON Helpers

/// Decodes string, integer, double, or boolean JSON primitives cleanly into String.
public struct FlexibleString: Codable, Sendable, Hashable {
    public let value: String

    public init(_ value: String) {
        self.value = value
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() {
            value = ""
        } else if let str = try? container.decode(String.self) {
            value = str
        } else if let intVal = try? container.decode(Int.self) {
            value = String(intVal)
        } else if let doubleVal = try? container.decode(Double.self) {
            if doubleVal.rounded() == doubleVal {
                value = String(Int(doubleVal))
            } else {
                value = String(doubleVal)
            }
        } else if let boolVal = try? container.decode(Bool.self) {
            value = boolVal ? "1" : "0"
        } else {
            value = ""
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(value)
    }
}

/// Decodes integer, numeric string, or boolean JSON primitives cleanly into Int.
public struct FlexibleInt: Codable, Sendable, Hashable {
    public let value: Int

    public init(_ value: Int) {
        self.value = value
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() {
            value = 0
        } else if let intVal = try? container.decode(Int.self) {
            value = intVal
        } else if let str = try? container.decode(String.self),
                  let parsed = Int(str.trimmingCharacters(in: .whitespacesAndNewlines)) {
            value = parsed
        } else if let doubleVal = try? container.decode(Double.self) {
            value = Int(doubleVal)
        } else if let boolVal = try? container.decode(Bool.self) {
            value = boolVal ? 1 : 0
        } else {
            value = 0
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(value)
    }
}

/// Decodes Stalker boolean flags (`true`, `1`, `"1"`, `"true"`, `"yes"`).
public struct FlexibleBool: Codable, Sendable, Hashable {
    public let value: Bool

    public init(_ value: Bool) {
        self.value = value
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() {
            value = false
        } else if let boolVal = try? container.decode(Bool.self) {
            value = boolVal
        } else if let intVal = try? container.decode(Int.self) {
            value = intVal == 1
        } else if let str = try? container.decode(String.self) {
            let norm = str.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            value = norm == "1" || norm == "true" || norm == "yes"
        } else {
            value = false
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(value)
    }
}

// MARK: - Domain Content Models

public enum StalkerContentKind: String, Codable, Sendable, Hashable, CaseIterable {
    case liveTV
    case movies
    case series
    case radio

    public var displayName: String {
        switch self {
        case .liveTV: return "Live TV"
        case .movies: return "Movies"
        case .series: return "Series"
        case .radio: return "Radio"
        }
    }
}

public enum StalkerSortOrder: String, Codable, Sendable, Hashable, CaseIterable {
    case added
    case name
    case rating

    public var displayName: String {
        switch self {
        case .added: return "Recently Added"
        case .name: return "A-Z"
        case .rating: return "Top Rated"
        }
    }

    public var queryValue: String {
        switch self {
        case .added: return "added"
        case .name: return "name"
        case .rating: return "rating"
        }
    }
}

public struct StalkerCategory: Codable, Identifiable, Hashable, Sendable {
    public let id: String
    public let title: String
    public let alias: String
    public let censored: Bool
    public let kind: StalkerContentKind

    public init(
        id: String,
        title: String,
        alias: String = "",
        censored: Bool = false,
        kind: StalkerContentKind
    ) {
        self.id = id
        self.title = title
        self.alias = alias
        self.censored = censored
        self.kind = kind
    }

    public var isAllCategory: Bool {
        id == "*" || alias.lowercased() == "all" || title.lowercased() == "all"
    }
}

public enum CatchupMode: String, Codable, Sendable, Hashable {
    case stalkerArchive
    case xtreamTimeshift
    case flussonic
    case append
    case shift
    case defaultTemplate
}

public struct StalkerChannel: Codable, Identifiable, Hashable, Sendable {
    public let id: String
    public let number: Int
    public let name: String
    public let cmd: String
    public let logo: String?
    public let categoryID: String
    public let useHTTPTmpLink: Bool
    public let useLoadBalancing: Bool
    public let archiveEnabled: Bool
    public let archiveDurationHours: Int
    public let hd: Bool
    public let isRadio: Bool
    public let backupCmds: [String]?
    public let epgChannelID: String?
    public let customHeaders: [String: String]?
    public let catchupType: CatchupMode?
    public let catchupSource: String?
    public let catchupDays: Int?

    public init(
        id: String,
        number: Int,
        name: String,
        cmd: String,
        logo: String? = nil,
        categoryID: String = "*",
        useHTTPTmpLink: Bool = false,
        useLoadBalancing: Bool = false,
        archiveEnabled: Bool = false,
        archiveDurationHours: Int = 0,
        hd: Bool = false,
        isRadio: Bool = false,
        backupCmds: [String]? = nil,
        epgChannelID: String? = nil,
        customHeaders: [String: String]? = nil,
        catchupType: CatchupMode? = nil,
        catchupSource: String? = nil,
        catchupDays: Int? = nil
    ) {
        self.id = id
        self.number = number
        self.name = name
        self.cmd = cmd
        self.logo = logo
        self.categoryID = categoryID
        self.useHTTPTmpLink = useHTTPTmpLink
        self.useLoadBalancing = useLoadBalancing
        self.archiveEnabled = archiveEnabled
        self.archiveDurationHours = archiveDurationHours
        self.hd = hd
        self.isRadio = isRadio
        self.backupCmds = backupCmds
        self.epgChannelID = epgChannelID
        self.customHeaders = customHeaders
        self.catchupType = catchupType
        self.catchupSource = catchupSource
        self.catchupDays = catchupDays
    }

    public var supportsCatchup: Bool {
        archiveEnabled || catchupType != nil
    }

    public var allStreamCommands: [String] {
        var result: [String] = []
        let primary = cmd.trimmingCharacters(in: .whitespacesAndNewlines)
        if !primary.isEmpty {
            result.append(primary)
        }
        if let backups = backupCmds {
            for raw in backups {
                let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty && !result.contains(trimmed) {
                    result.append(trimmed)
                }
            }
        }
        return result
    }

    public var streamServerCount: Int {
        max(1, allStreamCommands.count)
    }

    public var effectiveCatchupDays: Int {
        if let catchupDays, catchupDays > 0 { return catchupDays }
        if archiveDurationHours > 0 { return max(1, archiveDurationHours / 24) }
        return supportsCatchup ? 3 : 0
    }

    public var detectedQualityBadge: String? {
        let upper = name.uppercased()
        if upper.contains("4K") || upper.contains("UHD") || upper.contains("2160") {
            return "4K"
        }
        if upper.contains("HEVC") || upper.contains("H265") {
            return "HEVC"
        }
        if upper.contains("FHD") || upper.contains("1080") {
            return "FHD"
        }
        if hd || upper.contains(" HD") || upper.hasSuffix("HD") || upper.contains("720") {
            return "HD"
        }
        return nil
    }
}

public struct StalkerEPGProgram: Codable, Identifiable, Hashable, Sendable {
    public let id: String
    public let channelID: String
    public let title: String
    public let description: String
    public let category: String
    public let startTime: Date
    public let endTime: Date
    public let markArchive: Bool?

    public init(
        id: String,
        channelID: String,
        title: String,
        description: String = "",
        category: String = "",
        startTime: Date,
        endTime: Date,
        markArchive: Bool? = nil
    ) {
        self.id = id
        self.channelID = channelID
        self.title = title
        self.description = description
        self.category = category
        self.startTime = startTime
        self.endTime = endTime
        self.markArchive = markArchive
    }

    public var isArchivable: Bool {
        markArchive ?? true
    }

    public var duration: TimeInterval {
        max(0, endTime.timeIntervalSince(startTime))
    }

    public func isLive(at date: Date = Date()) -> Bool {
        date >= startTime && date < endTime
    }

    public func isUpcoming(at date: Date = Date()) -> Bool {
        startTime >= date
    }

    public func progress(at date: Date = Date()) -> Double {
        let total = endTime.timeIntervalSince(startTime)
        guard total > 0 else { return 0 }
        let elapsed = date.timeIntervalSince(startTime)
        return min(max(elapsed / total, 0), 1)
    }
}

public struct StalkerVODItem: Codable, Identifiable, Hashable, Sendable {
    public let id: String
    public let name: String
    public let description: String
    public let posterURL: String?
    public let backdropURL: String?
    public let year: String?
    public let director: String?
    public let actors: String?
    public let genres: String?
    public let ratingIMDB: String?
    public let ratingKinopoisk: String?
    public let durationMinutes: Int?
    public let addedDate: String?
    public let categoryID: String
    public let cmd: String
    public let isSeries: Bool
    public let embeddedEpisodes: [Int]
    public let sourceKind: StalkerContentKind

    public init(
        id: String,
        name: String,
        description: String = "",
        posterURL: String? = nil,
        backdropURL: String? = nil,
        year: String? = nil,
        director: String? = nil,
        actors: String? = nil,
        genres: String? = nil,
        ratingIMDB: String? = nil,
        ratingKinopoisk: String? = nil,
        durationMinutes: Int? = nil,
        addedDate: String? = nil,
        categoryID: String = "*",
        cmd: String = "",
        isSeries: Bool = false,
        embeddedEpisodes: [Int] = [],
        sourceKind: StalkerContentKind = .movies
    ) {
        self.id = id
        self.name = name
        self.description = description
        self.posterURL = posterURL
        self.backdropURL = backdropURL
        self.year = year
        self.director = director
        self.actors = actors
        self.genres = genres
        self.ratingIMDB = ratingIMDB
        self.ratingKinopoisk = ratingKinopoisk
        self.durationMinutes = durationMinutes
        self.addedDate = addedDate
        self.categoryID = categoryID
        self.cmd = cmd
        self.isSeries = isSeries
        self.embeddedEpisodes = embeddedEpisodes
        self.sourceKind = sourceKind
    }

    public static func formatRating(_ raw: String?) -> String? {
        guard let cleaned = raw?.trimmingCharacters(in: .whitespacesAndNewlines),
              !cleaned.isEmpty else {
            return nil
        }
        let lower = cleaned.lowercased()
        if lower == "n/a" || lower == "na" || lower == "none" || lower == "-" {
            return nil
        }
        let normalized = cleaned.replacingOccurrences(of: ",", with: ".")
        if let value = Double(normalized) {
            guard value.isFinite, value > 0, value <= 10 else { return nil }
            let rounded = (value * 10.0).rounded() / 10.0
            if abs(rounded - rounded.rounded()) < 0.05 {
                return String(Int(rounded.rounded()))
            }
            return String(format: "%.1f", rounded)
        }
        return cleaned
    }

    public var effectiveRating: String? {
        Self.formatRating(ratingIMDB) ?? Self.formatRating(ratingKinopoisk)
    }

    public var actsAsSeries: Bool {
        sourceKind == .series || isSeries || !embeddedEpisodes.isEmpty
    }
}

public struct StalkerSeason: Codable, Identifiable, Hashable, Sendable {
    public let id: String
    public let name: String
    public let seasonNumber: Int
    public let cmd: String
    public let seriesID: String
    public let embeddedEpisodes: [Int]
    public let posterURL: String?
    public let sourceKind: StalkerContentKind

    public init(
        id: String,
        name: String,
        seasonNumber: Int,
        cmd: String = "",
        seriesID: String,
        embeddedEpisodes: [Int] = [],
        posterURL: String? = nil,
        sourceKind: StalkerContentKind = .series
    ) {
        self.id = id
        self.name = name
        self.seasonNumber = seasonNumber
        self.cmd = cmd
        self.seriesID = seriesID
        self.embeddedEpisodes = embeddedEpisodes
        self.posterURL = posterURL
        self.sourceKind = sourceKind
    }
}

public struct StalkerMediaFile: Codable, Identifiable, Hashable, Sendable {
    public let id: String
    public let name: String
    public let cmd: String
    public let tmpLinkType: String?

    public init(id: String, name: String, cmd: String, tmpLinkType: String? = nil) {
        self.id = id
        self.name = name
        self.cmd = cmd
        self.tmpLinkType = tmpLinkType
    }

    public var requiresTempLink: Bool {
        tmpLinkType?.nilIfBlank != nil
    }
}

public struct StalkerEpisode: Codable, Identifiable, Hashable, Sendable {
    public let id: String
    public let name: String
    public let episodeNumber: Int
    public let seasonNumber: Int
    public let seasonID: String
    public let seriesID: String
    public let providerEpisodeID: String?
    public let sourceKind: StalkerContentKind?
    public let cmd: String
    public let seriesParam: Int?
    public let description: String
    public let durationMinutes: Int?
    public let posterURL: String?

    public init(
        id: String,
        name: String,
        episodeNumber: Int,
        seasonNumber: Int,
        seasonID: String,
        seriesID: String,
        providerEpisodeID: String? = nil,
        sourceKind: StalkerContentKind? = nil,
        cmd: String,
        seriesParam: Int? = nil,
        description: String = "",
        durationMinutes: Int? = nil,
        posterURL: String? = nil
    ) {
        self.id = id
        self.name = name
        self.episodeNumber = episodeNumber
        self.seasonNumber = seasonNumber
        self.seasonID = seasonID
        self.seriesID = seriesID
        self.providerEpisodeID = providerEpisodeID
        self.sourceKind = sourceKind
        self.cmd = cmd
        self.seriesParam = seriesParam
        self.description = description
        self.durationMinutes = durationMinutes
        self.posterURL = posterURL
    }

    public var effectiveSourceKind: StalkerContentKind {
        sourceKind ?? .movies
    }
}

public struct StalkerPage<Item: Codable & Hashable & Sendable>: Codable, Hashable, Sendable {
    public let items: [Item]
    public let page: Int
    public let totalItems: Int
    public let maxPageItems: Int

    public init(items: [Item], page: Int, totalItems: Int, maxPageItems: Int) {
        self.items = items
        self.page = page
        self.totalItems = totalItems
        self.maxPageItems = maxPageItems
    }

    public var hasMore: Bool {
        guard maxPageItems > 0 else { return false }
        return page * maxPageItems < totalItems
    }
}

// MARK: - User Library & Diagnostics Models

public struct FavoriteItem: Codable, Identifiable, Hashable, Sendable {
    public var id: String { itemKey }
    public let itemKey: String
    public let portalID: UUID
    public let kind: StalkerContentKind
    public let title: String
    public let subtitle: String?
    public let artworkURL: String?
    public let addedAt: Date
    public let channel: StalkerChannel?
    public let vodItem: StalkerVODItem?

    public init(
        itemKey: String,
        portalID: UUID,
        kind: StalkerContentKind,
        title: String,
        subtitle: String? = nil,
        artworkURL: String? = nil,
        addedAt: Date = Date(),
        channel: StalkerChannel? = nil,
        vodItem: StalkerVODItem? = nil
    ) {
        self.itemKey = itemKey
        self.portalID = portalID
        self.kind = kind
        self.title = title
        self.subtitle = subtitle
        self.artworkURL = artworkURL
        self.addedAt = addedAt
        self.channel = channel
        self.vodItem = vodItem
    }

    public static func makeKey(portalID: UUID, kind: StalkerContentKind, itemID: String) -> String {
        "\(portalID.uuidString):\(kind.rawValue):\(itemID)"
    }
}

public struct WatchlistItem: Codable, Identifiable, Hashable, Sendable {
    public var id: String { itemKey }
    public let itemKey: String
    public let portalID: UUID
    public let kind: StalkerContentKind
    public let itemID: String
    public let title: String
    public let posterURL: String?
    public let backdropURL: String?
    public let year: String?
    public let rating: String?
    public let genres: String?
    public let addedAt: Date
    public let vodItem: StalkerVODItem?

    public init(
        itemKey: String,
        portalID: UUID,
        kind: StalkerContentKind,
        itemID: String,
        title: String,
        posterURL: String? = nil,
        backdropURL: String? = nil,
        year: String? = nil,
        rating: String? = nil,
        genres: String? = nil,
        addedAt: Date = Date(),
        vodItem: StalkerVODItem? = nil
    ) {
        self.itemKey = itemKey
        self.portalID = portalID
        self.kind = kind
        self.itemID = itemID
        self.title = title
        self.posterURL = posterURL
        self.backdropURL = backdropURL
        self.year = year
        self.rating = rating
        self.genres = genres
        self.addedAt = addedAt
        self.vodItem = vodItem
    }

    public static func makeKey(portalID: UUID, kind: StalkerContentKind, itemID: String) -> String {
        "\(portalID.uuidString):\(kind.rawValue):\(itemID)"
    }
}

public struct WatchProgress: Codable, Identifiable, Hashable, Sendable {
    public var id: String { itemKey }
    public let itemKey: String
    public let portalID: UUID
    public let kind: StalkerContentKind
    public let title: String
    public let subtitle: String?
    public let artworkURL: String?
    public var positionSeconds: Double
    public var durationSeconds: Double
    public var updatedAt: Date
    public let channel: StalkerChannel?
    public let vodItem: StalkerVODItem?
    public let episode: StalkerEpisode?

    public init(
        itemKey: String,
        portalID: UUID,
        kind: StalkerContentKind,
        title: String,
        subtitle: String? = nil,
        artworkURL: String? = nil,
        positionSeconds: Double,
        durationSeconds: Double,
        updatedAt: Date = Date(),
        channel: StalkerChannel? = nil,
        vodItem: StalkerVODItem? = nil,
        episode: StalkerEpisode? = nil
    ) {
        self.itemKey = itemKey
        self.portalID = portalID
        self.kind = kind
        self.title = title
        self.subtitle = subtitle
        self.artworkURL = artworkURL
        self.positionSeconds = positionSeconds
        self.durationSeconds = durationSeconds
        self.updatedAt = updatedAt
        self.channel = channel
        self.vodItem = vodItem
        self.episode = episode
    }

    public var progressFraction: Double {
        guard durationSeconds > 1 else { return 0 }
        return min(max(positionSeconds / durationSeconds, 0), 1)
    }

    public var isCompleted: Bool {
        durationSeconds > 60 && progressFraction >= WatchHistoryPolicy.completedFraction
    }
}

public struct PortalDebugLogEntry: Codable, Identifiable, Hashable, Sendable {
    public let id: UUID
    public let timestamp: Date
    public let action: String
    public let endpointHost: String
    public let statusCode: Int
    public let durationMs: Int
    public let outcome: String
    public let detail: String

    public init(
        id: UUID = UUID(),
        timestamp: Date = Date(),
        action: String,
        endpointHost: String,
        statusCode: Int,
        durationMs: Int,
        outcome: String,
        detail: String
    ) {
        self.id = id
        self.timestamp = timestamp
        self.action = action
        self.endpointHost = endpointHost
        self.statusCode = statusCode
        self.durationMs = durationMs
        self.outcome = outcome
        self.detail = detail
    }
}

public struct PictureCalibration: Codable, Hashable, Sendable {
    public enum Preset: String, CaseIterable, Identifiable, Sendable {
        case neutral
        case vividSports
        case cinemaWarm
        case daylightBoost
        case nightSoft

        public var id: String { rawValue }

        public var title: String {
            switch self {
            case .neutral: return "Standard"
            case .vividSports: return "Vivid Sports"
            case .cinemaWarm: return "Cinema Warm"
            case .daylightBoost: return "Daylight"
            case .nightSoft: return "Night Soft"
            }
        }

        public var calibration: PictureCalibration {
            switch self {
            case .neutral:
                return .neutral
            case .vividSports:
                return PictureCalibration(brightness: 0.015, contrast: 1.09, saturation: 1.16, gamma: 0.96, warmth: -0.08)
            case .cinemaWarm:
                return PictureCalibration(brightness: -0.01, contrast: 1.06, saturation: 1.02, gamma: 1.05, warmth: 0.28)
            case .daylightBoost:
                return PictureCalibration(brightness: 0.055, contrast: 1.08, saturation: 1.06, gamma: 0.88, warmth: -0.04)
            case .nightSoft:
                return PictureCalibration(brightness: -0.03, contrast: 0.96, saturation: 0.94, gamma: 1.12, warmth: 0.36)
            }
        }
    }

    public var brightness: Double
    public var contrast: Double
    public var saturation: Double
    public var gamma: Double
    public var warmth: Double

    public static let neutral = PictureCalibration()

    private enum CodingKeys: String, CodingKey {
        case brightness, contrast, saturation, gamma, warmth
    }

    public init(
        brightness: Double = 0.0,
        contrast: Double = 1.0,
        saturation: Double = 1.0,
        gamma: Double = 1.0,
        warmth: Double = 0.0
    ) {
        self.brightness = brightness
        self.contrast = contrast
        self.saturation = saturation
        self.gamma = gamma
        self.warmth = warmth
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.brightness = try c.decodeIfPresent(Double.self, forKey: .brightness) ?? 0.0
        self.contrast = try c.decodeIfPresent(Double.self, forKey: .contrast) ?? 1.0
        self.saturation = try c.decodeIfPresent(Double.self, forKey: .saturation) ?? 1.0
        self.gamma = try c.decodeIfPresent(Double.self, forKey: .gamma) ?? 1.0
        self.warmth = try c.decodeIfPresent(Double.self, forKey: .warmth) ?? 0.0
    }

    public var isNeutral: Bool {
        abs(brightness) <= 0.005
            && abs(contrast - 1.0) <= 0.005
            && abs(saturation - 1.0) <= 0.005
            && abs(gamma - 1.0) <= 0.005
            && abs(warmth) <= 0.005
    }

    public func clamped() -> PictureCalibration {
        PictureCalibration(
            brightness: min(max(brightness, -0.25), 0.25),
            contrast: min(max(contrast, 0.75), 1.35),
            saturation: min(max(saturation, 0.0), 1.60),
            gamma: min(max(gamma, 0.70), 1.45),
            warmth: min(max(warmth, -1.0), 1.0)
        )
    }
}

public struct ChannelPlaybackOverride: Codable, Sendable, Hashable {
    public var preferredServerIndex: Int?
    public var aspectModeRaw: String?
    public var cropModeRaw: String?
    public var preferredAudioLang: String?
    /// Remembered subtitle language/name token per channel, or `"off"` when explicitly disabled.
    public var preferredSubtitleLang: String?
    /// Manual guide mapping (TiviMate "EPG source" per channel): show this channel's schedule
    /// using another channel's EPG listings.
    public var epgSourceChannelID: String?
    public var pictureCalibration: PictureCalibration?

    public init(
        preferredServerIndex: Int? = nil,
        aspectModeRaw: String? = nil,
        cropModeRaw: String? = nil,
        preferredAudioLang: String? = nil,
        preferredSubtitleLang: String? = nil,
        epgSourceChannelID: String? = nil,
        pictureCalibration: PictureCalibration? = nil
    ) {
        self.preferredServerIndex = preferredServerIndex
        self.aspectModeRaw = aspectModeRaw
        self.cropModeRaw = cropModeRaw
        self.preferredAudioLang = preferredAudioLang
        self.preferredSubtitleLang = preferredSubtitleLang
        self.epgSourceChannelID = epgSourceChannelID
        self.pictureCalibration = pictureCalibration
    }
}

public struct PortalCuration: Codable, Sendable, Hashable {
    public var hiddenCategoryIDs: Set<String>
    public var pinnedCategoryIDs: [String]
    public var hiddenChannelIDs: Set<String>
    public var customChannelNames: [String: String]
    public var channelOverrides: [String: ChannelPlaybackOverride]
    public var savedSubtitleFileNames: [String: String]

    private enum CodingKeys: String, CodingKey {
        case hiddenCategoryIDs, pinnedCategoryIDs, hiddenChannelIDs, customChannelNames
        case channelOverrides, savedSubtitleFileNames
    }

    public init(
        hiddenCategoryIDs: Set<String> = [],
        pinnedCategoryIDs: [String] = [],
        hiddenChannelIDs: Set<String> = [],
        customChannelNames: [String: String] = [:],
        channelOverrides: [String: ChannelPlaybackOverride] = [:],
        savedSubtitleFileNames: [String: String] = [:]
    ) {
        self.hiddenCategoryIDs = hiddenCategoryIDs
        self.pinnedCategoryIDs = pinnedCategoryIDs
        self.hiddenChannelIDs = hiddenChannelIDs
        self.customChannelNames = customChannelNames
        self.channelOverrides = channelOverrides
        self.savedSubtitleFileNames = savedSubtitleFileNames
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.hiddenCategoryIDs = try c.decodeIfPresent(Set<String>.self, forKey: .hiddenCategoryIDs) ?? []
        self.pinnedCategoryIDs = try c.decodeIfPresent([String].self, forKey: .pinnedCategoryIDs) ?? []
        self.hiddenChannelIDs = try c.decodeIfPresent(Set<String>.self, forKey: .hiddenChannelIDs) ?? []
        self.customChannelNames = try c.decodeIfPresent([String: String].self, forKey: .customChannelNames) ?? [:]
        self.channelOverrides = try c.decodeIfPresent([String: ChannelPlaybackOverride].self, forKey: .channelOverrides) ?? [:]
        self.savedSubtitleFileNames = try c.decodeIfPresent([String: String].self, forKey: .savedSubtitleFileNames) ?? [:]
    }
}

/// Whether a VOD series episode's stream actually answers on the provider's server.
public enum EpisodeAvailabilityStatus: String, Codable, Sendable, Hashable {
    /// A probed link answered with media bytes (or a range reply proving the file exists).
    case available
    /// Every probed link answered HTTP 404/410, or the portal has no playable link at all.
    case unavailable
    /// Timeouts, auth refusals, or 5xx: no trustworthy verdict, so the UI shows nothing.
    case uncertain
}

public struct EpisodeAvailabilityRecord: Codable, Sendable, Hashable {
    /// Verdicts expire so a fixed upload on the provider side reappears without a manual re-check.
    public static let freshnessInterval: TimeInterval = 6 * 3600

    public var episodeID: String
    public var status: EpisodeAvailabilityStatus
    public var httpStatus: Int?
    public var detail: String?
    public var checkedAt: Date

    public init(
        episodeID: String,
        status: EpisodeAvailabilityStatus,
        httpStatus: Int? = nil,
        detail: String? = nil,
        checkedAt: Date = Date()
    ) {
        self.episodeID = episodeID
        self.status = status
        self.httpStatus = httpStatus
        self.detail = detail
        self.checkedAt = checkedAt
    }

    public func isFresh(at date: Date = Date()) -> Bool {
        date.timeIntervalSince(checkedAt) < Self.freshnessInterval
    }
}

public enum ChannelHealthStatus: String, Codable, Sendable, Hashable {
    case healthy
    case degraded
    case offline
    /// Last probe is too old to trust (mirrors flap constantly). Never persisted by the scanner;
    /// produced only by `ChannelHealthRecord.freshened(at:)` so stale results stop showing as red/green.
    case unverified
}

/// How long a probe result stays trustworthy. IPTV edges flap often, so an "Offline" verdict
/// expires quickly while measured video dimensions (a property of the encode) stay useful longer.
public enum ChannelHealthFreshness: Sendable, Equatable {
    public static let offlineTTL: TimeInterval = 3 * 3600
    public static let statusTTL: TimeInterval = 24 * 3600
    public static let dimensionsTTL: TimeInterval = 30 * 24 * 3600
}

public struct ChannelHealthRecord: Codable, Sendable, Hashable {
    public var channelID: String
    public var status: ChannelHealthStatus
    public var latencyMs: Int?
    public var width: Int?
    public var height: Int?
    public var fps: Double?
    public var bitrateBps: Int64?
    public var workingServers: Int
    public var totalServers: Int
    public var checkedAt: Date

    public init(
        channelID: String,
        status: ChannelHealthStatus,
        latencyMs: Int? = nil,
        width: Int? = nil,
        height: Int? = nil,
        fps: Double? = nil,
        bitrateBps: Int64? = nil,
        workingServers: Int = 1,
        totalServers: Int = 1,
        checkedAt: Date = Date()
    ) {
        self.channelID = channelID
        self.status = status
        self.latencyMs = latencyMs
        self.width = width
        self.height = height
        self.fps = fps
        self.bitrateBps = bitrateBps
        self.workingServers = workingServers
        self.totalServers = totalServers
        self.checkedAt = checkedAt
    }

    public var resolutionLabel: String? {
        guard let h = height, h > 0 else { return nil }
        if h >= 2000 { return "4K" }
        if h >= 1000 { return "1080p" }
        if h >= 700 { return "720p" }
        return "SD"
    }

    /// `true` when this record's status verdict has expired and a re-probe is worthwhile.
    public func isStatusStale(at date: Date = Date()) -> Bool {
        let age = date.timeIntervalSince(checkedAt)
        switch status {
        case .offline: return age > ChannelHealthFreshness.offlineTTL
        case .healthy, .degraded: return age > ChannelHealthFreshness.statusTTL
        case .unverified: return true
        }
    }

    /// Returns a copy safe to show in UI at `date`: an expired verdict becomes `.unverified`
    /// (gray, no "Offline" label), and very old dimensions are dropped so badges never lie.
    public func freshened(at date: Date = Date()) -> ChannelHealthRecord {
        var copy = self
        if isStatusStale(at: date) {
            copy.status = .unverified
        }
        if date.timeIntervalSince(checkedAt) > ChannelHealthFreshness.dimensionsTTL {
            copy.width = nil
            copy.height = nil
            copy.fps = nil
            copy.bitrateBps = nil
        }
        return copy
    }

    public var qualityRank: Int {
        guard status != .offline else { return -1 }
        let h = height ?? 0
        let f = Int((fps ?? 0).rounded())
        return h * 100 + f
    }
}

public struct CustomBouquet: Codable, Identifiable, Sendable, Hashable {
    public var id: UUID
    public var name: String
    public var icon: String
    public var channelIDs: [String]
    public var createdAt: Date

    public init(
        id: UUID = UUID(),
        name: String,
        icon: String = "folder.fill",
        channelIDs: [String] = [],
        createdAt: Date = Date()
    ) {
        self.id = id
        self.name = name
        self.icon = icon
        self.channelIDs = channelIDs
        self.createdAt = createdAt
    }
}

public struct MultiViewPreset: Codable, Identifiable, Sendable, Hashable {
    public var id: UUID
    public var name: String
    public var layoutRawValue: String
    public var slotChannelIDs: [String?]
    public var createdAt: Date

    public init(
        id: UUID = UUID(),
        name: String,
        layoutRawValue: String,
        slotChannelIDs: [String?],
        createdAt: Date = Date()
    ) {
        self.id = id
        self.name = name
        self.layoutRawValue = layoutRawValue
        self.slotChannelIDs = slotChannelIDs
        self.createdAt = createdAt
    }
}

public struct TMDBMetadata: Codable, Sendable, Hashable {
    public let tmdbID: Int
    public let title: String
    public let overview: String?
    public let posterURL: String?
    public let backdropURL: String?
    public let rating: String?
    public let year: String?
    public let genres: String?
    public let director: String?
    public let cast: String?
    public let trailerURL: String?
    public let fetchedAt: Date

    public init(
        tmdbID: Int,
        title: String,
        overview: String? = nil,
        posterURL: String? = nil,
        backdropURL: String? = nil,
        rating: String? = nil,
        year: String? = nil,
        genres: String? = nil,
        director: String? = nil,
        cast: String? = nil,
        trailerURL: String? = nil,
        fetchedAt: Date = Date()
    ) {
        self.tmdbID = tmdbID
        self.title = title
        self.overview = overview
        self.posterURL = posterURL
        self.backdropURL = backdropURL
        self.rating = rating
        self.year = year
        self.genres = genres
        self.director = director
        self.cast = cast
        self.trailerURL = trailerURL
        self.fetchedAt = fetchedAt
    }
}

public struct ViewerProfile: Codable, Identifiable, Hashable, Sendable {
    public static let defaultMainID = UUID(uuidString: "00000000-0000-0000-0000-000000000001")!
    public static let defaultSportsID = UUID(uuidString: "00000000-0000-0000-0000-000000000002")!
    public static let defaultFamilyID = UUID(uuidString: "00000000-0000-0000-0000-000000000003")!

    public var id: UUID
    public var name: String
    public var icon: String
    public var enforceKidsSafeFilter: Bool
    public var createdAt: Date

    public init(
        id: UUID = UUID(),
        name: String,
        icon: String = "person.crop.circle.fill",
        enforceKidsSafeFilter: Bool = false,
        createdAt: Date = Date()
    ) {
        self.id = id
        self.name = name
        self.icon = icon
        self.enforceKidsSafeFilter = enforceKidsSafeFilter
        self.createdAt = createdAt
    }

    public static var defaultMain: ViewerProfile {
        ViewerProfile(
            id: defaultMainID,
            name: "Main",
            icon: "person.crop.circle.fill",
            enforceKidsSafeFilter: false
        )
    }

    public static func builtInPresets() -> [ViewerProfile] {
        [
            defaultMain,
            ViewerProfile(
                id: defaultSportsID,
                name: "Sports",
                icon: "sportscourt.fill",
                enforceKidsSafeFilter: false
            ),
            ViewerProfile(
                id: defaultFamilyID,
                name: "Family",
                icon: "figure.2.and.child.holdinghands",
                enforceKidsSafeFilter: true
            ),
        ]
    }
}

public struct ProgramReminder: Codable, Identifiable, Hashable, Sendable {
    public var id: String
    public var portalID: UUID
    public var channelID: String
    public var channelName: String
    public var programID: String
    public var programTitle: String
    public var startTime: Date
    public var endTime: Date
    public var leadSeconds: Int
    public var firedAt: Date?

    public init(
        portalID: UUID,
        channelID: String,
        channelName: String,
        programID: String,
        programTitle: String,
        startTime: Date,
        endTime: Date,
        leadSeconds: Int = 120,
        firedAt: Date? = nil
    ) {
        self.id = Self.makeID(portalID: portalID, channelID: channelID, programID: programID)
        self.portalID = portalID
        self.channelID = channelID
        self.channelName = channelName
        self.programID = programID
        self.programTitle = programTitle
        self.startTime = startTime
        self.endTime = endTime
        self.leadSeconds = max(0, leadSeconds)
        self.firedAt = firedAt
    }

    public static func makeID(portalID: UUID, channelID: String, programID: String) -> String {
        "\(portalID.uuidString):\(channelID):\(programID)"
    }

    public func isDue(at now: Date = Date()) -> Bool {
        firedAt == nil
            && endTime > now
            && now >= startTime.addingTimeInterval(-TimeInterval(leadSeconds))
    }
}

public struct PrismPreferences: Codable, Hashable, Sendable {
    public enum AppearanceMode: String, Codable, CaseIterable, Sendable {
        case system
        case dark
        case light

        public var displayName: String {
            switch self {
            case .system: return "System"
            case .dark: return "Dark"
            case .light: return "Light"
            }
        }
    }

    public enum LiveJoinSpeed: String, Codable, CaseIterable, Sendable {
        case fastZap
        case standard

        public var displayName: String {
            switch self {
            case .fastZap: return "Fast Zap (Low Latency)"
            case .standard: return "Standard (Extra Buffer)"
            }
        }
    }

    public enum LiveClarityMode: String, Codable, CaseIterable, Sendable {
        case crystalPro
        case balanced
        case animeLineArt
        case nativeBypass

        public var displayName: String {
            switch self {
            case .crystalPro: return "Neural Pro (FSRCNNX 2× + Metal RCAS)"
            case .balanced: return "Cinema EWA (EWA Lanczos Sharp + Sigmoid)"
            case .animeLineArt: return "Anime 2× CNN (Animation Only)"
            case .nativeBypass: return "Original Source (Upscaler Off)"
            }
        }

        public var shortLabel: String {
            switch self {
            case .crystalPro: return "Neural Pro"
            case .balanced: return "Cinema EWA"
            case .animeLineArt: return "Anime 2×"
            case .nativeBypass: return "Original"
            }
        }
    }

    public struct VideoEnhancerParameters: Codable, Hashable, Sendable {
        /// AMD FidelityFX RCAS clarity strength (`0.0 ... 1.0`).
        public var sharpness: Double
        /// Perceptual edge-preserving anti-banding deband strength (`0.0 ... 1.0`).
        public var microContrast: Double
        /// Subtle clean broadcast vibrancy lift (`0.0 ... 1.0`).
        public var denoiseAndPop: Double

        public init(sharpness: Double, microContrast: Double, denoiseAndPop: Double) {
            self.sharpness = min(max(sharpness, 0.0), 1.0)
            self.microContrast = min(max(microContrast, 0.0), 1.0)
            self.denoiseAndPop = min(max(denoiseAndPop, 0.0), 1.0)
        }

        public static func preset(for mode: LiveClarityMode) -> VideoEnhancerParameters {
            switch mode {
            case .crystalPro:
                return VideoEnhancerParameters(sharpness: 0.30, microContrast: 0.20, denoiseAndPop: 0.0)
            case .animeLineArt:
                return VideoEnhancerParameters(sharpness: 0.18, microContrast: 0.14, denoiseAndPop: 0.0)
            case .balanced:
                return VideoEnhancerParameters(sharpness: 0.12, microContrast: 0.10, denoiseAndPop: 0.0)
            case .nativeBypass:
                return VideoEnhancerParameters(sharpness: 0.0, microContrast: 0.0, denoiseAndPop: 0.0)
            }
        }
    }

    public enum SubtitleSize: String, Codable, CaseIterable, Sendable {
        case small
        case medium
        case large
        case extraLarge

        public var displayName: String {
            switch self {
            case .small: return "Small"
            case .medium: return "Default"
            case .large: return "Large"
            case .extraLarge: return "Extra Large"
            }
        }

        public var pointSize: CGFloat {
            switch self {
            case .small: return 17
            case .medium: return 22
            case .large: return 28
            case .extraLarge: return 34
            }
        }
    }

    public enum UntaggedVideoColorMode: String, Codable, CaseIterable, Sendable {
        case standard
        case hdr10
        case hlg

        public var displayName: String {
            switch self {
            case .standard: return "Standard (SDR)"
            case .hdr10: return "Force HDR10"
            case .hlg: return "Force HLG"
            }
        }
    }

    public enum DolbyVisionMode: String, Codable, CaseIterable, Sendable {
        case automatic
        case baseLayerOnlyForProfile7
        case baseLayerOnly

        public var displayName: String {
            switch self {
            case .automatic: return "Automatic"
            case .baseLayerOnlyForProfile7: return "Profile 7 → HDR10 Base Layer"
            case .baseLayerOnly: return "HDR10 / HLG Base Layer Only"
            }
        }
    }

    public enum AudioBridgePreference: String, Codable, CaseIterable, Sendable {
        case surroundCompat
        case lossless

        public var displayName: String {
            switch self {
            case .surroundCompat: return "Surround Compatible"
            case .lossless: return "Lossless"
            }
        }
    }

    public enum StreamProbeProfile: String, Codable, CaseIterable, Sendable {
        case auto
        case fast
        case deep

        public var displayName: String {
            switch self {
            case .auto: return "Automatic"
            case .fast: return "Fast (Quick Zap)"
            case .deep: return "Deep (Stubborn Streams)"
            }
        }

        public var probesizeBytes: Int64? {
            switch self {
            case .auto: return nil
            case .fast: return 512 * 1024
            case .deep: return 16 * 1024 * 1024
            }
        }

        public var maxAnalyzeDurationMicroseconds: Int64? {
            switch self {
            case .auto: return nil
            case .fast: return 1_500_000
            case .deep: return 10_000_000
            }
        }
    }

    public enum LiveSurfDirection: String, Codable, CaseIterable, Sendable {
        case channelRocker
        case listOrder

        public var displayName: String {
            switch self {
            case .channelRocker: return "Channel Up/Down"
            case .listOrder: return "List Order"
            }
        }
    }

    public var appearance: AppearanceMode
    public var liveDVRWindowSeconds: Int
    public var liveJoinSpeed: LiveJoinSpeed
    public var preferredAudioLanguage: String
    public var preferredSubtitleLanguage: String
    public var autoRetryAlternateUserAgent: Bool
    public var autoConnectLastPortal: Bool
    public var lastActivePortalID: UUID?
    public var parentalLockEnabled: Bool
    public var parentalPIN: String
    public var recordingsDirectoryPath: String
    public var tmdbAPIKey: String
    public var enableLowResUpscaling: Bool
    public var enableLoudnessNormalization: Bool
    public var autoPlayNextEpisode: Bool
    public var subtitleSize: SubtitleSize
    public var subtitleStyle: SubtitleStylePreferences
    public var subtitleTranslation: SubtitleTranslationPreferences
    public var enableGameController: Bool
    public var skipIntervalSeconds: Int
    public var liveClarityMode: LiveClarityMode
    public var groupChannelVariants: Bool
    public var enableBitmapSubtitleOCR: Bool
    public var videoEnhancer: VideoEnhancerParameters
    public var customVideoEnhancerOverride: Bool
    public var onlyHDAnd4KChannels: Bool
    public var activeProfileID: UUID
    public var autoSyncFolderPath: String
    public var autoSyncFolderBookmark: Data?
    public var untaggedVideoColor: UntaggedVideoColorMode
    public var dolbyVisionMode: DolbyVisionMode
    public var audioBridgePreference: AudioBridgePreference
    public var streamProbeProfile: StreamProbeProfile
    public var vodForwardBufferSegments: Int
    public var liveSurfDirection: LiveSurfDirection
    public var savedPlayerVolume: Float
    public var savedPlayerMuted: Bool

    private enum CodingKeys: String, CodingKey {
        case appearance, liveDVRWindowSeconds, liveJoinSpeed
        case preferredAudioLanguage, preferredSubtitleLanguage
        case autoRetryAlternateUserAgent, autoConnectLastPortal, lastActivePortalID
        case parentalLockEnabled, parentalPIN, recordingsDirectoryPath
        case tmdbAPIKey, enableLowResUpscaling, enableLoudnessNormalization, autoPlayNextEpisode
        case subtitleSize, subtitleStyle, subtitleTranslation, enableGameController, skipIntervalSeconds
        case liveClarityMode
        case groupChannelVariants, enableBitmapSubtitleOCR
        case videoEnhancer, customVideoEnhancerOverride, onlyHDAnd4KChannels
        case activeProfileID, autoSyncFolderPath, autoSyncFolderBookmark
        case untaggedVideoColor, dolbyVisionMode, audioBridgePreference
        case streamProbeProfile, vodForwardBufferSegments
        case liveSurfDirection, savedPlayerVolume, savedPlayerMuted
    }

    public init(
        appearance: AppearanceMode = .system,
        liveDVRWindowSeconds: Int = 900,
        liveJoinSpeed: LiveJoinSpeed = .fastZap,
        preferredAudioLanguage: String = "en",
        preferredSubtitleLanguage: String = "",
        autoRetryAlternateUserAgent: Bool = true,
        autoConnectLastPortal: Bool = true,
        lastActivePortalID: UUID? = nil,
        parentalLockEnabled: Bool = false,
        parentalPIN: String = "",
        recordingsDirectoryPath: String = "",
        tmdbAPIKey: String = "",
        enableLowResUpscaling: Bool = false,
        enableLoudnessNormalization: Bool = false,
        autoPlayNextEpisode: Bool = true,
        subtitleSize: SubtitleSize = .medium,
        subtitleStyle: SubtitleStylePreferences = SubtitleStylePreferences(),
        subtitleTranslation: SubtitleTranslationPreferences = SubtitleTranslationPreferences(),
        enableGameController: Bool = true,
        skipIntervalSeconds: Int = 10,
        liveClarityMode: LiveClarityMode = .crystalPro,
        groupChannelVariants: Bool = false,
        enableBitmapSubtitleOCR: Bool = true,
        videoEnhancer: VideoEnhancerParameters? = nil,
        customVideoEnhancerOverride: Bool = false,
        onlyHDAnd4KChannels: Bool = false,
        activeProfileID: UUID = ViewerProfile.defaultMainID,
        autoSyncFolderPath: String = "",
        autoSyncFolderBookmark: Data? = nil,
        untaggedVideoColor: UntaggedVideoColorMode = .standard,
        dolbyVisionMode: DolbyVisionMode = .automatic,
        audioBridgePreference: AudioBridgePreference = .surroundCompat,
        streamProbeProfile: StreamProbeProfile = .auto,
        vodForwardBufferSegments: Int = 0,
        liveSurfDirection: LiveSurfDirection = .channelRocker,
        savedPlayerVolume: Float = 1.0,
        savedPlayerMuted: Bool = false
    ) {
        self.appearance = appearance
        self.liveDVRWindowSeconds = liveDVRWindowSeconds
        self.liveJoinSpeed = liveJoinSpeed
        self.preferredAudioLanguage = preferredAudioLanguage
        self.preferredSubtitleLanguage = preferredSubtitleLanguage
        self.autoRetryAlternateUserAgent = autoRetryAlternateUserAgent
        self.autoConnectLastPortal = autoConnectLastPortal
        self.lastActivePortalID = lastActivePortalID
        self.parentalLockEnabled = parentalLockEnabled
        self.parentalPIN = parentalPIN
        self.recordingsDirectoryPath = recordingsDirectoryPath
        self.tmdbAPIKey = tmdbAPIKey
        self.enableLowResUpscaling = enableLowResUpscaling
        self.enableLoudnessNormalization = enableLoudnessNormalization
        self.autoPlayNextEpisode = autoPlayNextEpisode
        self.subtitleSize = subtitleSize
        self.subtitleStyle = subtitleStyle.clamped()
        self.subtitleTranslation = subtitleTranslation
        self.enableGameController = enableGameController
        self.skipIntervalSeconds = skipIntervalSeconds
        self.liveClarityMode = liveClarityMode
        self.groupChannelVariants = groupChannelVariants
        self.enableBitmapSubtitleOCR = enableBitmapSubtitleOCR
        self.videoEnhancer = videoEnhancer ?? .preset(for: liveClarityMode)
        self.customVideoEnhancerOverride = customVideoEnhancerOverride
        self.onlyHDAnd4KChannels = onlyHDAnd4KChannels
        self.activeProfileID = activeProfileID
        self.autoSyncFolderPath = autoSyncFolderPath
        self.autoSyncFolderBookmark = autoSyncFolderBookmark
        self.untaggedVideoColor = untaggedVideoColor
        self.dolbyVisionMode = dolbyVisionMode
        self.audioBridgePreference = audioBridgePreference
        self.streamProbeProfile = streamProbeProfile
        self.vodForwardBufferSegments = vodForwardBufferSegments
        self.liveSurfDirection = liveSurfDirection
        self.savedPlayerVolume = min(max(savedPlayerVolume, 0), 1)
        self.savedPlayerMuted = savedPlayerMuted
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.appearance = try c.decodeIfPresent(AppearanceMode.self, forKey: .appearance) ?? .system
        self.liveDVRWindowSeconds = try c.decodeIfPresent(Int.self, forKey: .liveDVRWindowSeconds) ?? 900
        self.liveJoinSpeed = try c.decodeIfPresent(LiveJoinSpeed.self, forKey: .liveJoinSpeed) ?? .fastZap
        self.preferredAudioLanguage = try c.decodeIfPresent(String.self, forKey: .preferredAudioLanguage) ?? "en"
        self.preferredSubtitleLanguage = try c.decodeIfPresent(String.self, forKey: .preferredSubtitleLanguage) ?? ""
        self.autoRetryAlternateUserAgent = try c.decodeIfPresent(Bool.self, forKey: .autoRetryAlternateUserAgent) ?? true
        self.autoConnectLastPortal = try c.decodeIfPresent(Bool.self, forKey: .autoConnectLastPortal) ?? true
        self.lastActivePortalID = try c.decodeIfPresent(UUID.self, forKey: .lastActivePortalID)
        self.parentalLockEnabled = try c.decodeIfPresent(Bool.self, forKey: .parentalLockEnabled) ?? false
        self.parentalPIN = try c.decodeIfPresent(String.self, forKey: .parentalPIN) ?? ""
        self.recordingsDirectoryPath = try c.decodeIfPresent(String.self, forKey: .recordingsDirectoryPath) ?? ""
        self.tmdbAPIKey = try c.decodeIfPresent(String.self, forKey: .tmdbAPIKey) ?? ""
        self.enableLowResUpscaling = try c.decodeIfPresent(Bool.self, forKey: .enableLowResUpscaling) ?? false
        self.enableLoudnessNormalization = try c.decodeIfPresent(Bool.self, forKey: .enableLoudnessNormalization) ?? false
        self.autoPlayNextEpisode = try c.decodeIfPresent(Bool.self, forKey: .autoPlayNextEpisode) ?? true
        self.subtitleSize = try c.decodeIfPresent(SubtitleSize.self, forKey: .subtitleSize) ?? .medium
        self.subtitleStyle = (try c.decodeIfPresent(SubtitleStylePreferences.self, forKey: .subtitleStyle) ?? SubtitleStylePreferences()).clamped()
        self.subtitleTranslation = try c.decodeIfPresent(SubtitleTranslationPreferences.self, forKey: .subtitleTranslation) ?? SubtitleTranslationPreferences()
        self.enableGameController = try c.decodeIfPresent(Bool.self, forKey: .enableGameController) ?? true
        self.skipIntervalSeconds = try c.decodeIfPresent(Int.self, forKey: .skipIntervalSeconds) ?? 10
        let decodedClarity = try c.decodeIfPresent(LiveClarityMode.self, forKey: .liveClarityMode) ?? .crystalPro
        self.liveClarityMode = decodedClarity
        self.groupChannelVariants = try c.decodeIfPresent(Bool.self, forKey: .groupChannelVariants) ?? false
        self.enableBitmapSubtitleOCR = try c.decodeIfPresent(Bool.self, forKey: .enableBitmapSubtitleOCR) ?? true
        self.videoEnhancer = try c.decodeIfPresent(VideoEnhancerParameters.self, forKey: .videoEnhancer) ?? .preset(for: decodedClarity)
        self.customVideoEnhancerOverride = try c.decodeIfPresent(Bool.self, forKey: .customVideoEnhancerOverride) ?? false
        self.onlyHDAnd4KChannels = try c.decodeIfPresent(Bool.self, forKey: .onlyHDAnd4KChannels) ?? false
        self.activeProfileID = try c.decodeIfPresent(UUID.self, forKey: .activeProfileID) ?? ViewerProfile.defaultMainID
        self.autoSyncFolderPath = try c.decodeIfPresent(String.self, forKey: .autoSyncFolderPath) ?? ""
        self.autoSyncFolderBookmark = try c.decodeIfPresent(Data.self, forKey: .autoSyncFolderBookmark)
        self.untaggedVideoColor = try c.decodeIfPresent(UntaggedVideoColorMode.self, forKey: .untaggedVideoColor) ?? .standard
        self.dolbyVisionMode = try c.decodeIfPresent(DolbyVisionMode.self, forKey: .dolbyVisionMode) ?? .automatic
        self.audioBridgePreference = try c.decodeIfPresent(AudioBridgePreference.self, forKey: .audioBridgePreference) ?? .surroundCompat
        self.streamProbeProfile = try c.decodeIfPresent(StreamProbeProfile.self, forKey: .streamProbeProfile) ?? .auto
        self.vodForwardBufferSegments = try c.decodeIfPresent(Int.self, forKey: .vodForwardBufferSegments) ?? 0
        self.liveSurfDirection = try c.decodeIfPresent(LiveSurfDirection.self, forKey: .liveSurfDirection) ?? .channelRocker
        let rawVol = try c.decodeIfPresent(Float.self, forKey: .savedPlayerVolume) ?? 1.0
        self.savedPlayerVolume = rawVol.isFinite ? min(max(rawVol, 0), 1) : 1.0
        self.savedPlayerMuted = try c.decodeIfPresent(Bool.self, forKey: .savedPlayerMuted) ?? false
    }

    public var resolvedRecordingsDirectory: URL {
        if let custom = recordingsDirectoryPath.nilIfBlank {
            return URL(filePath: (custom as NSString).expandingTildeInPath, directoryHint: .isDirectory)
        }
        let movies = FileManager.default.urls(for: .moviesDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appending(path: "Movies", directoryHint: .isDirectory)
        return movies.appending(path: "PrismTV", directoryHint: .isDirectory)
    }
}

public struct SubtitleStylePreferences: Codable, Hashable, Sendable {
    public enum FontDesign: String, Codable, CaseIterable, Sendable {
        case rounded
        case sans
        case serif
        case monospaced

        public var displayName: String {
            switch self {
            case .rounded: return "Rounded"
            case .sans: return "SF Pro"
            case .serif: return "Cinema Serif"
            case .monospaced: return "Mono"
            }
        }
    }

    public enum FontWeightChoice: String, Codable, CaseIterable, Sendable {
        case regular
        case medium
        case semibold
        case bold
        case heavy

        public var displayName: String {
            switch self {
            case .regular: return "Regular"
            case .medium: return "Medium"
            case .semibold: return "Semibold"
            case .bold: return "Bold"
            case .heavy: return "Heavy"
            }
        }
    }

    public enum TextColorPreset: String, Codable, CaseIterable, Sendable {
        case white
        case broadcastYellow
        case warmCream
        case cyan
        case softGreen

        public var displayName: String {
            switch self {
            case .white: return "Pure White"
            case .broadcastYellow: return "Cinema Yellow"
            case .warmCream: return "Warm Ivory"
            case .cyan: return "Broadcast Cyan"
            case .softGreen: return "Soft Mint"
            }
        }

        public var rgba: (red: Double, green: Double, blue: Double, alpha: Double) {
            switch self {
            case .white: return (1.0, 1.0, 1.0, 1.0)
            case .broadcastYellow: return (1.0, 0.89, 0.24, 1.0)
            case .warmCream: return (0.98, 0.95, 0.86, 1.0)
            case .cyan: return (0.50, 0.93, 1.0, 1.0)
            case .softGreen: return (0.64, 0.98, 0.72, 1.0)
            }
        }
    }

    public enum EdgeStyle: String, Codable, CaseIterable, Sendable {
        case none
        case dropShadow
        case crispOutline
        case heavyOutline

        public var displayName: String {
            switch self {
            case .none: return "None"
            case .dropShadow: return "Drop Shadow"
            case .crispOutline: return "Crisp Outline"
            case .heavyOutline: return "Heavy Outline"
            }
        }
    }

    public enum BackgroundStyle: String, Codable, CaseIterable, Sendable {
        case none
        case translucentPill
        case liquidGlass
        case broadcastBox

        public var displayName: String {
            switch self {
            case .none: return "None"
            case .translucentPill: return "Translucent Pill"
            case .liquidGlass: return "Liquid Glass"
            case .broadcastBox: return "Broadcast Box"
            }
        }
    }

    public enum StylePreset: String, Codable, CaseIterable, Sendable {
        case appleCinema
        case netflixYellow
        case classicBroadcast
        case minimalFloating
        case highContrast

        public var displayName: String {
            switch self {
            case .appleCinema: return "Apple Cinema"
            case .netflixYellow: return "Yellow Film"
            case .classicBroadcast: return "Broadcast"
            case .minimalFloating: return "Minimal"
            case .highContrast: return "High Contrast"
            }
        }
    }

    public var fontDesign: FontDesign
    public var fontWeight: FontWeightChoice
    public var fontScale: Double
    public var textColor: TextColorPreset
    public var secondaryTextColor: TextColorPreset
    public var edgeStyle: EdgeStyle
    public var backgroundStyle: BackgroundStyle
    public var backgroundOpacity: Double
    public var bottomOffsetPoints: Double
    public var maxWidthFraction: Double
    public var lineSpacing: Double
    public var hdrDimming: Double
    public var stripSDHAnnotations: Bool
    public var honorTopAlignmentTags: Bool

    public init(
        fontDesign: FontDesign = .rounded,
        fontWeight: FontWeightChoice = .semibold,
        fontScale: Double = 1.0,
        textColor: TextColorPreset = .white,
        secondaryTextColor: TextColorPreset = .warmCream,
        edgeStyle: EdgeStyle = .crispOutline,
        backgroundStyle: BackgroundStyle = .translucentPill,
        backgroundOpacity: Double = 0.62,
        bottomOffsetPoints: Double = 34.0,
        maxWidthFraction: Double = 0.78,
        lineSpacing: Double = 3.0,
        hdrDimming: Double = 0.78,
        stripSDHAnnotations: Bool = false,
        honorTopAlignmentTags: Bool = true
    ) {
        self.fontDesign = fontDesign
        self.fontWeight = fontWeight
        self.fontScale = min(max(fontScale, 0.70), 1.60)
        self.textColor = textColor
        self.secondaryTextColor = secondaryTextColor
        self.edgeStyle = edgeStyle
        self.backgroundStyle = backgroundStyle
        self.backgroundOpacity = min(max(backgroundOpacity, 0.0), 0.95)
        self.bottomOffsetPoints = min(max(bottomOffsetPoints, 12.0), 140.0)
        self.maxWidthFraction = min(max(maxWidthFraction, 0.55), 0.95)
        self.lineSpacing = min(max(lineSpacing, 0.0), 12.0)
        self.hdrDimming = min(max(hdrDimming, 0.50), 1.0)
        self.stripSDHAnnotations = stripSDHAnnotations
        self.honorTopAlignmentTags = honorTopAlignmentTags
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            fontDesign: try c.decodeIfPresent(FontDesign.self, forKey: .fontDesign) ?? .rounded,
            fontWeight: try c.decodeIfPresent(FontWeightChoice.self, forKey: .fontWeight) ?? .semibold,
            fontScale: try c.decodeIfPresent(Double.self, forKey: .fontScale) ?? 1.0,
            textColor: try c.decodeIfPresent(TextColorPreset.self, forKey: .textColor) ?? .white,
            secondaryTextColor: try c.decodeIfPresent(TextColorPreset.self, forKey: .secondaryTextColor) ?? .warmCream,
            edgeStyle: try c.decodeIfPresent(EdgeStyle.self, forKey: .edgeStyle) ?? .crispOutline,
            backgroundStyle: try c.decodeIfPresent(BackgroundStyle.self, forKey: .backgroundStyle) ?? .translucentPill,
            backgroundOpacity: try c.decodeIfPresent(Double.self, forKey: .backgroundOpacity) ?? 0.62,
            bottomOffsetPoints: try c.decodeIfPresent(Double.self, forKey: .bottomOffsetPoints) ?? 34.0,
            maxWidthFraction: try c.decodeIfPresent(Double.self, forKey: .maxWidthFraction) ?? 0.78,
            lineSpacing: try c.decodeIfPresent(Double.self, forKey: .lineSpacing) ?? 3.0,
            hdrDimming: try c.decodeIfPresent(Double.self, forKey: .hdrDimming) ?? 0.78,
            stripSDHAnnotations: try c.decodeIfPresent(Bool.self, forKey: .stripSDHAnnotations) ?? false,
            honorTopAlignmentTags: try c.decodeIfPresent(Bool.self, forKey: .honorTopAlignmentTags) ?? true
        )
    }

    public func clamped() -> SubtitleStylePreferences {
        SubtitleStylePreferences(
            fontDesign: fontDesign,
            fontWeight: fontWeight,
            fontScale: fontScale,
            textColor: textColor,
            secondaryTextColor: secondaryTextColor,
            edgeStyle: edgeStyle,
            backgroundStyle: backgroundStyle,
            backgroundOpacity: backgroundOpacity,
            bottomOffsetPoints: bottomOffsetPoints,
            maxWidthFraction: maxWidthFraction,
            lineSpacing: lineSpacing,
            hdrDimming: hdrDimming,
            stripSDHAnnotations: stripSDHAnnotations,
            honorTopAlignmentTags: honorTopAlignmentTags
        )
    }

    public static func preset(_ preset: StylePreset) -> SubtitleStylePreferences {
        switch preset {
        case .appleCinema:
            return SubtitleStylePreferences(
                fontDesign: .rounded,
                fontWeight: .semibold,
                fontScale: 1.0,
                textColor: .white,
                secondaryTextColor: .warmCream,
                edgeStyle: .crispOutline,
                backgroundStyle: .translucentPill,
                backgroundOpacity: 0.58,
                bottomOffsetPoints: 34,
                maxWidthFraction: 0.78,
                lineSpacing: 3,
                hdrDimming: 0.78
            )
        case .netflixYellow:
            return SubtitleStylePreferences(
                fontDesign: .sans,
                fontWeight: .bold,
                fontScale: 1.08,
                textColor: .broadcastYellow,
                secondaryTextColor: .white,
                edgeStyle: .heavyOutline,
                backgroundStyle: .none,
                backgroundOpacity: 0.0,
                bottomOffsetPoints: 40,
                maxWidthFraction: 0.76,
                lineSpacing: 4,
                hdrDimming: 0.76
            )
        case .classicBroadcast:
            return SubtitleStylePreferences(
                fontDesign: .monospaced,
                fontWeight: .semibold,
                fontScale: 0.96,
                textColor: .white,
                secondaryTextColor: .broadcastYellow,
                edgeStyle: .dropShadow,
                backgroundStyle: .broadcastBox,
                backgroundOpacity: 0.86,
                bottomOffsetPoints: 32,
                maxWidthFraction: 0.82,
                lineSpacing: 3,
                hdrDimming: 0.82
            )
        case .minimalFloating:
            return SubtitleStylePreferences(
                fontDesign: .sans,
                fontWeight: .medium,
                fontScale: 0.95,
                textColor: .warmCream,
                secondaryTextColor: .cyan,
                edgeStyle: .crispOutline,
                backgroundStyle: .none,
                backgroundOpacity: 0.0,
                bottomOffsetPoints: 28,
                maxWidthFraction: 0.74,
                lineSpacing: 2.5,
                hdrDimming: 0.75
            )
        case .highContrast:
            return SubtitleStylePreferences(
                fontDesign: .sans,
                fontWeight: .heavy,
                fontScale: 1.24,
                textColor: .broadcastYellow,
                secondaryTextColor: .white,
                edgeStyle: .heavyOutline,
                backgroundStyle: .broadcastBox,
                backgroundOpacity: 0.92,
                bottomOffsetPoints: 44,
                maxWidthFraction: 0.86,
                lineSpacing: 5,
                hdrDimming: 0.90
            )
        }
    }

    public var matchedPreset: StylePreset? {
        for preset in StylePreset.allCases {
            let p = Self.preset(preset)
            if fontDesign == p.fontDesign
                && fontWeight == p.fontWeight
                && textColor == p.textColor
                && edgeStyle == p.edgeStyle
                && backgroundStyle == p.backgroundStyle {
                return preset
            }
        }
        return nil
    }
}

public struct SubtitleTranslationPreferences: Codable, Hashable, Sendable {
    public enum DisplayMode: String, Codable, CaseIterable, Sendable {
        case translatedOnly
        case bilingualStack

        public var displayName: String {
            switch self {
            case .translatedOnly: return "Translated Only"
            case .bilingualStack: return "Dual Bilingual"
            }
        }
    }

    public enum LatencyMode: String, Codable, CaseIterable, Sendable {
        case auto
        case lowLatency
        case highFidelity

        public var displayName: String {
            switch self {
            case .auto: return "Auto"
            case .lowLatency: return "Low Latency"
            case .highFidelity: return "High Fidelity"
            }
        }
    }

    public struct LanguageOption: Hashable, Sendable, Identifiable {
        public let code: String
        public let name: String
        public var id: String { code }

        public init(code: String, name: String) {
            self.code = code
            self.name = name
        }
    }

    public static let commonLanguages: [LanguageOption] = [
        LanguageOption(code: "en", name: "English"),
        LanguageOption(code: "es", name: "Spanish"),
        LanguageOption(code: "hi", name: "Hindi"),
        LanguageOption(code: "te", name: "Telugu"),
        LanguageOption(code: "ta", name: "Tamil"),
        LanguageOption(code: "fr", name: "French"),
        LanguageOption(code: "de", name: "German"),
        LanguageOption(code: "ja", name: "Japanese"),
        LanguageOption(code: "ko", name: "Korean"),
        LanguageOption(code: "ar", name: "Arabic"),
        LanguageOption(code: "pt", name: "Portuguese"),
        LanguageOption(code: "it", name: "Italian"),
        LanguageOption(code: "zh-Hans", name: "Chinese (Simplified)"),
        LanguageOption(code: "ru", name: "Russian"),
        LanguageOption(code: "tr", name: "Turkish"),
        LanguageOption(code: "nl", name: "Dutch"),
        LanguageOption(code: "pl", name: "Polish"),
        LanguageOption(code: "vi", name: "Vietnamese"),
    ]

    public static func displayName(for code: String) -> String {
        if code == "auto" { return "Auto-Detect" }
        if let match = commonLanguages.first(where: { $0.code.caseInsensitiveCompare(code) == .orderedSame }) {
            return match.name
        }
        return Locale.current.localizedString(forIdentifier: code)?.capitalized ?? code.uppercased()
    }

    public var isEnabled: Bool
    public var sourceLanguageCode: String
    public var targetLanguageCode: String
    public var displayMode: DisplayMode
    public var latencyMode: LatencyMode

    public init(
        isEnabled: Bool = false,
        sourceLanguageCode: String = "auto",
        targetLanguageCode: String = "en",
        displayMode: DisplayMode = .bilingualStack,
        latencyMode: LatencyMode = .auto
    ) {
        self.isEnabled = isEnabled
        self.sourceLanguageCode = sourceLanguageCode.isEmpty ? "auto" : sourceLanguageCode
        self.targetLanguageCode = targetLanguageCode.isEmpty ? "en" : targetLanguageCode
        self.displayMode = displayMode
        self.latencyMode = latencyMode
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            isEnabled: try c.decodeIfPresent(Bool.self, forKey: .isEnabled) ?? false,
            sourceLanguageCode: try c.decodeIfPresent(String.self, forKey: .sourceLanguageCode) ?? "auto",
            targetLanguageCode: try c.decodeIfPresent(String.self, forKey: .targetLanguageCode) ?? "en",
            displayMode: try c.decodeIfPresent(DisplayMode.self, forKey: .displayMode) ?? .bilingualStack,
            latencyMode: try c.decodeIfPresent(LatencyMode.self, forKey: .latencyMode) ?? .auto
        )
    }
}
