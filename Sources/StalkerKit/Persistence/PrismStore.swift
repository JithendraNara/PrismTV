import Foundation

public struct CachedPortalCatalog: Codable, Sendable, Hashable {
    public var portalID: UUID
    public var liveCategories: [StalkerCategory]
    public var liveChannels: [StalkerChannel]
    public var vodCategories: [StalkerCategory]
    public var seriesCategories: [StalkerCategory]
    public var cachedAt: Date

    public init(
        portalID: UUID,
        liveCategories: [StalkerCategory] = [],
        liveChannels: [StalkerChannel] = [],
        vodCategories: [StalkerCategory] = [],
        seriesCategories: [StalkerCategory] = [],
        cachedAt: Date = Date()
    ) {
        self.portalID = portalID
        self.liveCategories = liveCategories
        self.liveChannels = liveChannels
        self.vodCategories = vodCategories
        self.seriesCategories = seriesCategories
        self.cachedAt = cachedAt
    }
}

public struct CachedPortalEPG: Codable, Equatable, Sendable {
    public var portalID: UUID
    public var programsByChannel: [String: [StalkerEPGProgram]]
    public var cachedAt: Date

    public init(
        portalID: UUID,
        programsByChannel: [String: [StalkerEPGProgram]] = [:],
        cachedAt: Date = Date()
    ) {
        self.portalID = portalID
        self.programsByChannel = programsByChannel
        self.cachedAt = cachedAt
    }
}

public actor PrismStore {
    public let baseDirectory: URL
    private let fileManager = FileManager.default
    private let encoder: JSONEncoder
    private let decoder: JSONDecoder

    public init(baseDirectory: URL? = nil) {
        if let baseDirectory {
            self.baseDirectory = baseDirectory
        } else {
            let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? FileManager.default.temporaryDirectory
            self.baseDirectory = appSupport.appending(path: "PrismTV", directoryHint: .isDirectory)
        }

        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        enc.dateEncodingStrategy = .iso8601
        self.encoder = enc

        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .iso8601
        self.decoder = dec
    }

    private var portalsURL: URL { baseDirectory.appending(path: "portals.json", directoryHint: .notDirectory) }
    private var preferencesURL: URL { baseDirectory.appending(path: "preferences.json", directoryHint: .notDirectory) }
    private var channelHealthURL: URL { baseDirectory.appending(path: "channel_health.json", directoryHint: .notDirectory) }
    private var liveBufferProfilesURL: URL { baseDirectory.appending(path: "live_buffer_profiles.json", directoryHint: .notDirectory) }
    private var tmdbCacheURL: URL { baseDirectory.appending(path: "tmdb_cache.json", directoryHint: .notDirectory) }
    private var profilesURL: URL { baseDirectory.appending(path: "profiles.json", directoryHint: .notDirectory) }
    private var remindersURL: URL { baseDirectory.appending(path: "reminders.json", directoryHint: .notDirectory) }
    private var cacheDirectoryURL: URL { baseDirectory.appending(path: "cache", directoryHint: .isDirectory) }
    private var subtitlesDirectoryURL: URL { baseDirectory.appending(path: "subtitles", directoryHint: .isDirectory) }

    private func profileScopedURL(baseName: String, profileID: UUID) -> URL {
        if profileID == ViewerProfile.defaultMainID {
            return baseDirectory.appending(path: "\(baseName).json", directoryHint: .notDirectory)
        }
        return baseDirectory.appending(path: "\(baseName)_\(profileID.uuidString).json", directoryHint: .notDirectory)
    }

    private func ensureDirectories() throws {
        try fileManager.createDirectory(at: baseDirectory, withIntermediateDirectories: true)
        try fileManager.createDirectory(at: cacheDirectoryURL, withIntermediateDirectories: true)
    }

    private func writeAtomic<T: Encodable>(_ value: T, to url: URL) throws {
        try ensureDirectories()
        let data = try encoder.encode(value)
        try data.write(to: url, options: .atomic)
    }

    private func read<T: Decodable>(_ type: T.Type, from url: URL) -> T? {
        guard fileManager.fileExists(atPath: url.path(percentEncoded: false)),
              let data = try? Data(contentsOf: url) else {
            return nil
        }
        return try? decoder.decode(type, from: data)
    }

    // MARK: - Portals

    public func loadPortals() -> [StalkerPortal] {
        read([StalkerPortal].self, from: portalsURL) ?? []
    }

    public func savePortals(_ portals: [StalkerPortal]) throws {
        try writeAtomic(portals, to: portalsURL)
    }

    // MARK: - Favorites (Profile-Scoped; defaultMainID uses legacy favorites.json)

    public func loadFavorites(profileID: UUID = ViewerProfile.defaultMainID) -> [FavoriteItem] {
        read([FavoriteItem].self, from: profileScopedURL(baseName: "favorites", profileID: profileID)) ?? []
    }

    public func saveFavorites(_ favorites: [FavoriteItem], profileID: UUID = ViewerProfile.defaultMainID) throws {
        try writeAtomic(favorites, to: profileScopedURL(baseName: "favorites", profileID: profileID))
    }

    // MARK: - Watch History / Progress (Profile-Scoped)

    public func loadHistory(profileID: UUID = ViewerProfile.defaultMainID) -> [WatchProgress] {
        read([WatchProgress].self, from: profileScopedURL(baseName: "history", profileID: profileID)) ?? []
    }

    public func saveHistory(_ history: [WatchProgress], profileID: UUID = ViewerProfile.defaultMainID) throws {
        try writeAtomic(history, to: profileScopedURL(baseName: "history", profileID: profileID))
    }

    // MARK: - Watchlist / My List (Profile-Scoped)

    public func loadWatchlist(profileID: UUID = ViewerProfile.defaultMainID) -> [WatchlistItem] {
        read([WatchlistItem].self, from: profileScopedURL(baseName: "watchlist", profileID: profileID)) ?? []
    }

    public func saveWatchlist(_ items: [WatchlistItem], profileID: UUID = ViewerProfile.defaultMainID) throws {
        try writeAtomic(items, to: profileScopedURL(baseName: "watchlist", profileID: profileID))
    }

    // MARK: - Preferences

    public func loadPreferences() -> PrismPreferences {
        read(PrismPreferences.self, from: preferencesURL) ?? PrismPreferences()
    }

    public func savePreferences(_ preferences: PrismPreferences) throws {
        try writeAtomic(preferences, to: preferencesURL)
    }

    // MARK: - Persisted External Subtitles

    public nonisolated func persistedSubtitleURL(fileName: String) -> URL? {
        let clean = URL(filePath: fileName).lastPathComponent
        guard !clean.isEmpty else { return nil }
        let url = baseDirectory
            .appending(path: "subtitles", directoryHint: .isDirectory)
            .appending(path: clean, directoryHint: .notDirectory)
        return FileManager.default.fileExists(atPath: url.path(percentEncoded: false)) ? url : nil
    }

    public func persistSubtitleFile(from sourceURL: URL, mediaKey: String) throws -> String {
        try fileManager.createDirectory(at: subtitlesDirectoryURL, withIntermediateDirectories: true)
        let ext = sourceURL.pathExtension.isEmpty ? "srt" : sourceURL.pathExtension.lowercased()
        let safeKey = mediaKey
            .replacing(/[^A-Za-z0-9._-]+/, with: "_")
            .prefix(40)
        let safeStem = sourceURL.deletingPathExtension().lastPathComponent
            .replacing(/[^A-Za-z0-9._-]+/, with: "_")
            .prefix(48)
        let fileName = "\(safeKey)_\(safeStem.isEmpty ? "sub" : String(safeStem)).\(ext)"
        let dest = subtitlesDirectoryURL.appending(path: fileName, directoryHint: .notDirectory)
        let data = try Data(contentsOf: sourceURL)
        try data.write(to: dest, options: .atomic)
        return fileName
    }

    // MARK: - Viewer Profiles

    public func loadProfiles() -> [ViewerProfile] {
        guard var list = read([ViewerProfile].self, from: profilesURL), !list.isEmpty else {
            return ViewerProfile.builtInPresets()
        }
        if !list.contains(where: { $0.id == ViewerProfile.defaultMainID }) {
            list.insert(.defaultMain, at: 0)
        }
        return list
    }

    public func saveProfiles(_ profiles: [ViewerProfile]) throws {
        var normalized = profiles
        if !normalized.contains(where: { $0.id == ViewerProfile.defaultMainID }) {
            normalized.insert(.defaultMain, at: 0)
        }
        try writeAtomic(normalized, to: profilesURL)
    }

    public func deleteProfileFiles(for profileID: UUID) {
        guard profileID != ViewerProfile.defaultMainID else { return }
        for baseName in ["favorites", "history", "curation", "bouquets", "multiview_presets"] {
            let url = profileScopedURL(baseName: baseName, profileID: profileID)
            try? fileManager.removeItem(at: url)
        }
    }

    // MARK: - Live Program Kickoff Reminders

    public func loadReminders() -> [ProgramReminder] {
        let raw = read([ProgramReminder].self, from: remindersURL) ?? []
        let cutoff = Date().addingTimeInterval(-3600)
        return raw.filter { $0.endTime >= cutoff }.sorted { $0.startTime < $1.startTime }
    }

    public func saveReminders(_ reminders: [ProgramReminder]) throws {
        let cutoff = Date().addingTimeInterval(-3600)
        let kept = reminders.filter { $0.endTime >= cutoff }.sorted { $0.startTime < $1.startTime }
        try writeAtomic(kept, to: remindersURL)
    }

    // MARK: - Curation (Hidden / Pinned Categories & Channels, Profile-Scoped)

    public func loadCuration(profileID: UUID = ViewerProfile.defaultMainID) -> [UUID: PortalCuration] {
        guard let raw = read([String: PortalCuration].self, from: profileScopedURL(baseName: "curation", profileID: profileID)) else { return [:] }
        var map: [UUID: PortalCuration] = [:]
        for (key, value) in raw {
            if let id = UUID(uuidString: key) {
                map[id] = value
            }
        }
        return map
    }

    public func saveCuration(_ map: [UUID: PortalCuration], profileID: UUID = ViewerProfile.defaultMainID) throws {
        var raw: [String: PortalCuration] = [:]
        for (id, value) in map {
            raw[id.uuidString] = value
        }
        try writeAtomic(raw, to: profileScopedURL(baseName: "curation", profileID: profileID))
    }

    // MARK: - Custom Bouquets (Profile-Scoped)

    public func loadBouquets(profileID: UUID = ViewerProfile.defaultMainID) -> [UUID: [CustomBouquet]] {
        guard let raw = read([String: [CustomBouquet]].self, from: profileScopedURL(baseName: "bouquets", profileID: profileID)) else { return [:] }
        var map: [UUID: [CustomBouquet]] = [:]
        for (key, value) in raw {
            if let id = UUID(uuidString: key) {
                map[id] = value
            }
        }
        return map
    }

    public func saveBouquets(_ map: [UUID: [CustomBouquet]], profileID: UUID = ViewerProfile.defaultMainID) throws {
        var raw: [String: [CustomBouquet]] = [:]
        for (id, value) in map {
            raw[id.uuidString] = value
        }
        try writeAtomic(raw, to: profileScopedURL(baseName: "bouquets", profileID: profileID))
    }

    // MARK: - Channel Health Records

    public func loadChannelHealth() -> [UUID: [String: ChannelHealthRecord]] {
        guard let raw = read([String: [String: ChannelHealthRecord]].self, from: channelHealthURL) else { return [:] }
        var map: [UUID: [String: ChannelHealthRecord]] = [:]
        for (key, value) in raw {
            if let id = UUID(uuidString: key) {
                map[id] = value
            }
        }
        return map
    }

    public func saveChannelHealth(_ map: [UUID: [String: ChannelHealthRecord]]) throws {
        var raw: [String: [String: ChannelHealthRecord]] = [:]
        for (id, value) in map {
            raw[id.uuidString] = value
        }
        try writeAtomic(raw, to: channelHealthURL)
    }

    // MARK: - Adaptive Live Buffer Profiles

    public func loadLiveBufferProfiles() -> LiveBufferProfileBook {
        read(LiveBufferProfileBook.self, from: liveBufferProfilesURL) ?? LiveBufferProfileBook()
    }

    public func saveLiveBufferProfiles(_ book: LiveBufferProfileBook) throws {
        var pruned = book
        pruned.prune()
        try writeAtomic(pruned, to: liveBufferProfilesURL)
    }

    // MARK: - Multi-View Presets (Profile-Scoped)

    public func loadMultiViewPresets(profileID: UUID = ViewerProfile.defaultMainID) -> [UUID: [MultiViewPreset]] {
        guard let raw = read([String: [MultiViewPreset]].self, from: profileScopedURL(baseName: "multiview_presets", profileID: profileID)) else { return [:] }
        var map: [UUID: [MultiViewPreset]] = [:]
        for (key, value) in raw {
            if let id = UUID(uuidString: key) {
                map[id] = value
            }
        }
        return map
    }

    public func saveMultiViewPresets(_ map: [UUID: [MultiViewPreset]], profileID: UUID = ViewerProfile.defaultMainID) throws {
        var raw: [String: [MultiViewPreset]] = [:]
        for (id, value) in map {
            raw[id.uuidString] = value
        }
        try writeAtomic(raw, to: profileScopedURL(baseName: "multiview_presets", profileID: profileID))
    }

    // MARK: - TMDB Cache

    public func loadTMDBCache() -> [String: TMDBMetadata] {
        read([String: TMDBMetadata].self, from: tmdbCacheURL) ?? [:]
    }

    public func saveTMDBCache(_ cache: [String: TMDBMetadata]) throws {
        try writeAtomic(cache, to: tmdbCacheURL)
    }

    // MARK: - Catalog Cache

    public func loadCatalogCache(for portalID: UUID) -> CachedPortalCatalog? {
        let url = cacheDirectoryURL.appending(path: "\(portalID.uuidString).json", directoryHint: .notDirectory)
        return read(CachedPortalCatalog.self, from: url)
    }

    public func saveCatalogCache(_ cache: CachedPortalCatalog) throws {
        let url = cacheDirectoryURL.appending(path: "\(cache.portalID.uuidString).json", directoryHint: .notDirectory)
        try writeAtomic(cache, to: url)
    }

    // MARK: - EPG Disk Cache

    public func loadEPGCache(for portalID: UUID) -> CachedPortalEPG? {
        let url = cacheDirectoryURL.appending(path: "epg_\(portalID.uuidString).json", directoryHint: .notDirectory)
        return read(CachedPortalEPG.self, from: url)
    }

    public func saveEPGCache(_ cache: CachedPortalEPG) throws {
        let cutoff = Date().addingTimeInterval(-24 * 3600)
        var pruned: [String: [StalkerEPGProgram]] = [:]
        pruned.reserveCapacity(cache.programsByChannel.count)
        for (chID, list) in cache.programsByChannel {
            let kept = list.filter { $0.endTime >= cutoff }
            if !kept.isEmpty {
                pruned[chID] = kept
            }
        }
        let compact = CachedPortalEPG(
            portalID: cache.portalID,
            programsByChannel: pruned,
            cachedAt: cache.cachedAt
        )
        let url = cacheDirectoryURL.appending(path: "epg_\(cache.portalID.uuidString).json", directoryHint: .notDirectory)
        try writeAtomic(compact, to: url)
    }

    public func clearCatalogCache(for portalID: UUID? = nil) throws {
        if let portalID {
            let url = cacheDirectoryURL.appending(path: "\(portalID.uuidString).json", directoryHint: .notDirectory)
            if fileManager.fileExists(atPath: url.path(percentEncoded: false)) {
                try fileManager.removeItem(at: url)
            }
            let epgURL = cacheDirectoryURL.appending(path: "epg_\(portalID.uuidString).json", directoryHint: .notDirectory)
            if fileManager.fileExists(atPath: epgURL.path(percentEncoded: false)) {
                try fileManager.removeItem(at: epgURL)
            }
        } else if fileManager.fileExists(atPath: cacheDirectoryURL.path(percentEncoded: false)) {
            try fileManager.removeItem(at: cacheDirectoryURL)
            try fileManager.createDirectory(at: cacheDirectoryURL, withIntermediateDirectories: true)
        }
    }
}
