import AetherEngine
import AppKit
import Foundation
import StalkerKit
import SwiftUI

enum SidebarSection: String, Identifiable, CaseIterable, Hashable {
    case home
    case liveTV
    case guide
    case multiView
    case movies
    case series
    case radio
    case favorites
    case watchlist
    case history

    var id: String { rawValue }

    var title: String {
        switch self {
        case .home: return "On Now"
        case .liveTV: return "Live TV"
        case .guide: return "TV Guide"
        case .multiView: return "Multi-View"
        case .movies: return "Movies"
        case .series: return "Series"
        case .radio: return "Radio"
        case .favorites: return "Favorites"
        case .watchlist: return "My List"
        case .history: return "Continue Watching"
        }
    }

    var systemImage: String {
        switch self {
        case .home: return "sparkles.tv"
        case .liveTV: return "tv"
        case .guide: return "calendar.day.timeline.left"
        case .multiView: return "rectangle.split.2x2"
        case .movies: return "film"
        case .series: return "play.square.stack"
        case .radio: return "radio"
        case .favorites: return "star.fill"
        case .watchlist: return "bookmark.fill"
        case .history: return "clock.arrow.circlepath"
        }
    }
}

enum LiveChannelSort: String, CaseIterable, Identifiable, Sendable {
    case channelNumber
    case bestQuality
    case lowestLatency
    case alphabetical

    var id: String { rawValue }

    var title: String {
        switch self {
        case .channelNumber: return "Channel Order"
        case .bestQuality: return "Best Quality"
        case .lowestLatency: return "Lowest Latency"
        case .alphabetical: return "A-Z"
        }
    }
}

enum VideoSurfacePlacement: Equatable, Sendable {
    case none
    case externalDisplay
    case floatingPiP
    case theatre
    case liveStage
    case radioStage
    case cornerDock
}

enum PortalConnectionStatus: Equatable {
    case idle
    case connecting
    case connected
    case failed(String)

    var label: String {
        switch self {
        case .idle: return "Idle"
        case .connecting: return "Connecting..."
        case .connected: return "Connected"
        case .failed: return "Error"
        }
    }
}

@MainActor
@Observable
final class AppModel {
    let store: PrismStore
    let spotlight = SpotlightCoordinator()
    var pendingDeepLink: PrismDeepLink? = nil
    @ObservationIgnored var hasBootstrapped: Bool = false
    @ObservationIgnored var mediaSwapper = PlayerMediaSwapper()
    @ObservationIgnored var lastHandledDeepLink: (url: String, at: Date)? = nil
    @ObservationIgnored var playbackHoldOwners: Set<String> = []
    @ObservationIgnored var deferredSpotlightReindex: Bool = false
    let httpClient: StalkerHTTPClient
    let player: PlayerController
    let multiView: MultiViewController
    let tmdbService: TMDBService
    let onlineSubtitleService: OnlineSubtitleService
    let reminderNotifications = ReminderNotificationCoordinator()
    let gameController = GameControllerCoordinator()

    // Navigation & UI state
    var selectedSection: SidebarSection = .liveTV
    var searchText: String = "" {
        didSet { scheduleSearchDebounce() }
    }
    private(set) var debouncedSearchText: String = ""
    private(set) var debouncedRemoteSearchText: String = ""
    @ObservationIgnored var localSearchDebounceTask: Task<Void, Never>?
    @ObservationIgnored var remoteSearchDebounceTask: Task<Void, Never>?
    var showingAddPortalSheet: Bool = false
    var editingPortal: StalkerPortal?
    var selectedVODForDetail: StalkerVODItem?
    var catchupBrowserChannel: StalkerChannel?
    var showingGlobalSearch: Bool = false
    var showingParentalPinSheet: Bool = false
    var showingOnlineSubtitlesSheet: Bool = false
    var isParentalUnlockedForSession: Bool = false

    // Viewer Profiles, Live Kickoff Reminders & Cross-Portal Cached Index
    var profiles: [ViewerProfile] = ViewerProfile.builtInPresets()
    var reminders: [ProgramReminder] = []
    var activeReminderBanner: ProgramReminder? = nil
    var cachedCatalogsByPortal: [UUID: CachedPortalCatalog] = [:]
    var cachedEPGByPortal: [UUID: [String: [StalkerEPGProgram]]] = [:]
    @ObservationIgnored var reminderMonitorTask: Task<Void, Never>?
    @ObservationIgnored var autoSyncTask: Task<Void, Never>?

    // Live TV zapping, recall & direct numeric channel tuner
    var previousLiveChannel: StalkerChannel?
    var numericChannelBuffer: String = ""
    @ObservationIgnored var numericCommitTask: Task<Void, Never>?

    var hasModalSheetPresented: Bool {
        showingAddPortalSheet
            || editingPortal != nil
            || selectedVODForDetail != nil
            || catchupBrowserChannel != nil
            || showingGlobalSearch
            || showingParentalPinSheet
            || showingOnlineSubtitlesSheet
            || epgLinkTargetChannel != nil
    }

    /// Channel whose "Link Guide To..." sheet is open.
    var epgLinkTargetChannel: StalkerChannel?

    // Portals & active session
    var portals: [StalkerPortal] = []
    var activePortalID: UUID?
    var connectionStatus: PortalConnectionStatus = .idle
    var statusBannerError: String?

    @ObservationIgnored var activeCoordinator: IPTVProviderCoordinator?

    // Live TV + EPG
    var liveCategories: [StalkerCategory] = []
    var selectedLiveCategoryID: String = "*"
    var allLiveChannels: [StalkerChannel] = [] {
        didSet { liveListRevision &+= 1 }
    }
    var channelsByCategory: [String: [StalkerChannel]] = [:]
    var channelsByFamilyKey: [String: [StalkerChannel]] = [:]
    var epgDonorByChannelID: [String: String] = [:]
    var epgByChannel: [String: [StalkerEPGProgram]] = [:] {
        didSet { epgRevision &+= 1 }
    }
    var isLoadingLive: Bool = false
    var isLoadingEPG: Bool = false
    @ObservationIgnored var shortEPGRequestedIDs: Set<String> = []

    @ObservationIgnored var liveListRevision: UInt64 = 0
    @ObservationIgnored var epgRevision: UInt64 = 0
    @ObservationIgnored var lastCatalogCachedAtByPortal: [UUID: Date] = [:]
    @ObservationIgnored var lastEPGCachedAtByPortal: [UUID: Date] = [:]
    @ObservationIgnored var cachedFilteredLiveKey: LiveListCacheKey?
    @ObservationIgnored var cachedFilteredLiveChannels: [StalkerChannel] = []
    @ObservationIgnored var cachedGroupedLiveKey: LiveListCacheKey?
    @ObservationIgnored var cachedGroupedLiveChannels: [ChannelFamilyGroup] = []

    struct LiveListCacheKey: Equatable {
        let liveRevision: UInt64
        let epgRevision: UInt64
        let activePortalID: UUID?
        let selectedCategoryID: String
        let hideOffline: Bool
        let onlyHDAnd4K: Bool
        let parentalLocked: Bool
        let searchQuery: String
        let sort: LiveChannelSort
    }

    // Movies (VOD)
    var vodCategories: [StalkerCategory] = []
    var selectedVODCategoryID: String = "*"
    var vodSortOrder: StalkerSortOrder = .added
    var vodItems: [StalkerVODItem] = []
    var vodPage: Int = 1
    var vodHasMore: Bool = false
    var isLoadingVOD: Bool = false
    var isLoadingMoreVOD: Bool = false

    // Series
    var seriesCategories: [StalkerCategory] = []
    var selectedSeriesCategoryID: String = "*"
    var seriesSortOrder: StalkerSortOrder = .added
    var seriesItems: [StalkerVODItem] = []
    var seriesPage: Int = 1
    var seriesHasMore: Bool = false
    var isLoadingSeries: Bool = false
    var isLoadingMoreSeries: Bool = false
    var usesVODBackedSeries: Bool = false

    @ObservationIgnored var vodPageCache = VODPageCache()
    @ObservationIgnored var vodLoadGeneration: Int = 0
    @ObservationIgnored var seriesLoadGeneration: Int = 0
    @ObservationIgnored var vodLookaheadTask: Task<Void, Never>?
    @ObservationIgnored var seriesLookaheadTask: Task<Void, Never>?

    // Radio
    var radioChannels: [StalkerChannel] = []
    var radioPage: Int = 1
    var radioTotalItems: Int = 0
    var radioHasMore: Bool = false
    var isLoadingRadio: Bool = false

    // Personal library, curation, bouquets, health & preferences
    private(set) var favoriteKeySet: Set<String> = []
    private(set) var watchlistKeySet: Set<String> = []
    private(set) var historyByItemKey: [String: WatchProgress] = [:]
    var favorites: [FavoriteItem] = [] {
        didSet {
            favoriteKeySet = Set(favorites.map(\.itemKey))
            liveListRevision &+= 1
        }
    }
    var watchlist: [WatchlistItem] = [] {
        didSet {
            watchlistKeySet = Set(watchlist.map(\.itemKey))
        }
    }
    var history: [WatchProgress] = [] {
        didSet {
            historyByItemKey = Dictionary(
                history.map { ($0.itemKey, $0) },
                uniquingKeysWith: { first, _ in first }
            )
        }
    }
    var curationByPortal: [UUID: PortalCuration] = [:] {
        didSet { liveListRevision &+= 1 }
    }
    var bouquetsByPortal: [UUID: [CustomBouquet]] = [:] {
        didSet { liveListRevision &+= 1 }
    }
    var channelHealthByPortal: [UUID: [String: ChannelHealthRecord]] = [:] {
        didSet { liveListRevision &+= 1 }
    }
    var liveBufferProfiles = LiveBufferProfileBook()
    @ObservationIgnored var liveBufferSaveTask: Task<Void, Never>?
    var multiViewPresetsByPortal: [UUID: [MultiViewPreset]] = [:]
    var liveChannelSort: LiveChannelSort = .channelNumber
    var hideOfflineChannels: Bool = false
    var isScanningHealth: Bool = false
    var healthScanCompletedCount: Int = 0
    var healthScanTotalCount: Int = 0
    @ObservationIgnored var healthScanTask: Task<Void, Never>?
    @ObservationIgnored var lastStaleHealthRefreshAt: [String: Date] = [:]
    /// Episode availability verdicts keyed by `portalID|episodeID` (in-memory, 6h freshness).
    var episodeAvailabilityByKey: [String: EpisodeAvailabilityRecord] = [:]
    var episodesBeingChecked: Set<String> = []
    var preferences: PrismPreferences = PrismPreferences()
    var debugLogs: [PortalDebugLogEntry] = []

    init(store: PrismStore = PrismStore()) {
        self.store = store
        self.httpClient = StalkerHTTPClient()
        self.player = PlayerController()
        self.multiView = MultiViewController()
        self.tmdbService = TMDBService(httpClient: httpClient, store: store)
        self.onlineSubtitleService = OnlineSubtitleService(httpClient: httpClient)

        reminderNotifications.onTuneReminder = { [weak self] channelID, portalID in
            guard let self else { return }
            if let existing = self.reminders.first(where: { $0.channelID == channelID && $0.portalID == portalID }) {
                self.tuneReminder(existing)
            } else {
                Task { @MainActor in
                    await self.tuneChannelByID(channelID, portalID: portalID)
                }
            }
        }

        player.onSaveProgress = { [weak self] item, position, duration, watched in
            self?.recordProgress(item: item, position: position, duration: duration, watchedSeconds: watched)
        }
        player.onZapChannel = { [weak self] offset in
            self?.zapChannel(offset: offset)
        }
        player.onVolumeChanged = { [weak self] volume, muted in
            guard let self else { return }
            self.preferences.savedPlayerVolume = volume
            self.preferences.savedPlayerMuted = muted
            self.savePreferences()
        }
        player.onPlaySiblingEpisode = { [weak self] episode, series in
            guard let self, self.mediaSwapper.accept() else { return }
            // When advancing forward to a later episode early, mark the outgoing episode watched.
            if case .episode(let currentEp, _) = self.player.currentItem,
               episode.seasonNumber > currentEp.seasonNumber
                || (episode.seasonNumber == currentEp.seasonNumber && episode.episodeNumber > currentEp.episodeNumber),
               self.player.duration > 30,
               let currentItem = self.player.currentItem {
                self.recordProgress(
                    item: currentItem,
                    position: self.player.duration,
                    duration: self.player.duration,
                    watchedSeconds: 60
                )
            }
            self.playEpisode(
                episode,
                series: series,
                siblings: self.player.episodeSiblings,
                resumeFrom: 0
            )
            NSAccessibility.post(
                element: NSApp as Any,
                notification: .announcementRequested,
                userInfo: [
                    .announcement: episode.name,
                    .priority: NSAccessibilityPriorityLevel.medium.rawValue,
                ]
            )
        }
        player.onVerifiedStreamMetrics = { [weak self] channelID, width, height, fps, bps in
            self?.recordVerifiedChannelMetrics(
                channelID: channelID,
                width: width,
                height: height,
                fps: fps,
                bitrateBps: bps
            )
        }
        player.onPrewarmNextEpisode = { [weak self] episode, series in
            self?.prewarmEpisode(episode, series: series)
        }
        player.isEpisodeKnownUnavailable = { [weak self] episode in
            self?.isEpisodeKnownUnavailable(episode) ?? false
        }
        player.onToggleFloatingPiP = { [weak self] in
            self?.toggleFloatingPiP()
        }
        player.onRememberChannelServer = { [weak self] channelID, serverIdx in
            self?.rememberChannelOverride(channelID: channelID) { override in
                override.preferredServerIndex = serverIdx
            }
        }
        player.resolveAdaptiveLiveBuffer = { [weak self] channelID, serverIdx, host in
            self?.adaptiveLiveBufferSettings(channelID: channelID, serverIndex: serverIdx, host: host)
                ?? AdaptiveLiveBufferPolicy.defaultSettings
        }
        player.onRecordLiveStall = { [weak self] channelID, serverIdx, host, duration, timestamps, lastReloadAt, currentCushion in
            guard let self else {
                return (AdaptiveLiveBufferPolicy.defaultSettings, timestamps, false)
            }
            return self.recordLiveStall(
                channelID: channelID,
                serverIndex: serverIdx,
                host: host,
                stallDurationSeconds: duration,
                recentStallTimestamps: timestamps,
                lastAutoReloadAt: lastReloadAt,
                currentCushionSeconds: currentCushion
            )
        }
        player.onRecordLiveReconnect = { [weak self] channelID, serverIdx, host, currentCushion in
            self?.recordLiveReconnect(
                channelID: channelID,
                serverIndex: serverIdx,
                host: host,
                currentCushionSeconds: currentCushion
            ) ?? AdaptiveLiveBufferPolicy.defaultSettings
        }
        player.onRecordLiveHealthy = { [weak self] channelID, serverIdx, host, healthyDuration, bitrateMbps, throughputMbps in
            self?.recordLiveHealthy(
                channelID: channelID,
                serverIndex: serverIdx,
                host: host,
                healthyDurationSeconds: healthyDuration,
                observedBitrateMbps: bitrateMbps,
                observedThroughputMbps: throughputMbps
            )
        }
        player.onRememberChannelAspect = { [weak self] channelID, aspect in
            self?.rememberChannelOverride(channelID: channelID) { override in
                override.aspectModeRaw = aspect == .fit ? nil : aspect.rawValue
            }
        }
        player.onRememberChannelCrop = { [weak self] channelID, crop in
            self?.rememberChannelOverride(channelID: channelID) { override in
                override.cropModeRaw = crop == .off ? nil : crop.rawValue
            }
        }
        player.onRememberChannelAudioLang = { [weak self] channelID, langToken in
            self?.rememberChannelOverride(channelID: channelID) { override in
                override.preferredAudioLang = langToken
            }
        }
        player.onRememberChannelSubtitleLang = { [weak self] channelID, subToken in
            self?.rememberChannelOverride(channelID: channelID) { override in
                override.preferredSubtitleLang = subToken
            }
        }
        player.onRememberChannelCalibration = { [weak self] channelID, calibration in
            self?.rememberChannelOverride(channelID: channelID) { override in
                override.pictureCalibration = calibration.isNeutral ? nil : calibration
            }
        }
        player.onLiveActivityChanged = { [weak self] item in
            guard let self else { return }
            self.spotlight.publishNowPlayingActivity(item: item, portalID: self.activePortalID)
            if item == nil {
                self.setPlaybackHold(false, owner: "primary-player")
            }
            guard let coordinator = self.activeCoordinator else { return }
            Task {
                await coordinator.notifyPlaybackActivity(kind: item?.kind, itemID: item?.itemID)
            }
        }
        player.onPlaybackActiveChanged = { [weak self] active in
            self?.setPlaybackHold(active, owner: "primary-player")
        }
        multiView.onActiveStreamsChanged = { [weak self] active in
            self?.setPlaybackHold(active, owner: "multi-view")
        }
        player.onPlaybackDiagnostic = { [weak self] outcome, detail in
            guard let self else { return }
            let host = self.activePortal.flatMap { URL(string: $0.effectivePortalBaseURL)?.host } ?? "player"
            let entry = PortalDebugLogEntry(
                action: "player/\(outcome)",
                endpointHost: host,
                statusCode: 0,
                durationMs: 0,
                outcome: outcome,
                detail: detail
            )
            Task { @MainActor [weak self] in
                guard let self else { return }
                await self.httpClient.logStore.append(entry)
                await self.refreshDebugLogs()
            }
        }
    }

    func scheduleSearchDebounce() {
        let trimmed = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        localSearchDebounceTask?.cancel()
        remoteSearchDebounceTask?.cancel()

        if trimmed.isEmpty {
            localSearchDebounceTask = nil
            remoteSearchDebounceTask = nil
            if !debouncedSearchText.isEmpty {
                debouncedSearchText = ""
            }
            if !debouncedRemoteSearchText.isEmpty {
                debouncedRemoteSearchText = ""
            }
            return
        }

        let target = trimmed
        localSearchDebounceTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(180))
            guard !Task.isCancelled, let self else { return }
            if self.debouncedSearchText != target {
                self.debouncedSearchText = target
            }
        }
        remoteSearchDebounceTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(320))
            guard !Task.isCancelled, let self else { return }
            if self.debouncedRemoteSearchText != target {
                self.debouncedRemoteSearchText = target
            }
        }
    }

    // MARK: - Single-Owner Video Surface Routing

    /// Ensures only one `AetherPlayerSurface` binds `player.engine` across the entire app at any moment.
    var activeVideoSurfacePlacement: VideoSurfacePlacement {
        guard player.currentItem != nil else { return .none }
        if player.externalDisplay.isActive { return .externalDisplay }
        if player.pip.isFloatingPanelActive { return .floatingPiP }
        if player.isTheatreMode { return .theatre }
        if selectedSection == .liveTV { return .liveStage }
        if selectedSection == .radio { return .radioStage }
        return .cornerDock
    }

    // MARK: - External Display & Detached Cinema Window

    func sendToExternalDisplay(screenID: UInt32? = nil, detachedWindow: Bool = false) {
        guard let item = player.currentItem else { return }
        if player.pip.isFloatingPanelActive {
            closeFloatingPiP(bringMainToFront: false)
        }
        if player.isTheatreMode {
            player.isTheatreMode = false
        }
        player.externalDisplay.refreshScreens(mainWindow: player.resolveMainAppWindow())
        let targetID = screenID
            ?? player.externalDisplay.externalScreens.first?.id
            ?? player.externalDisplay.availableScreens.first?.id
            ?? 0
        player.externalDisplay.openOnScreen(
            targetID,
            detachedWindow: detachedWindow,
            title: "\(item.title) — PrismTV Cinema"
        ) {
            ExternalDisplayCinemaView(app: self)
        }
    }

    func returnFromExternalDisplay() {
        player.externalDisplay.close(bringMainToFront: true)
    }

    // MARK: - Borderless Floating PiP Coordination

    func openFloatingPiP() {
        guard player.currentItem != nil else { return }
        if player.externalDisplay.isActive {
            returnFromExternalDisplay()
        }
        if player.isTheatreMode {
            player.isTheatreMode = false
        }
        let dims = player.effectiveVideoSize
        let aspect: CGFloat = (dims.width > 0 && dims.height > 0)
            ? CGFloat(dims.width) / CGFloat(dims.height)
            : (16.0 / 9.0)
        player.pip.openFloatingPanel(aspectRatio: aspect) {
            FloatingPiPContentView(app: self)
        }
    }

    func closeFloatingPiP(bringMainToFront: Bool = false) {
        player.pip.closeFloatingPanel(bringMainToFront: bringMainToFront)
    }

    func toggleFloatingPiP() {
        if player.pip.isFloatingPanelActive {
            closeFloatingPiP(bringMainToFront: true)
        } else {
            openFloatingPiP()
        }
    }

    var activePortal: StalkerPortal? {
        guard let activePortalID else { return nil }
        return portals.first(where: { $0.id == activePortalID })
    }

    var preferredColorScheme: ColorScheme? {
        switch preferences.appearance {
        case .system: return nil
        case .dark: return .dark
        case .light: return .light
        }
    }

    /// Unified cinema color scheme (dark obsidian under System appearance, while honoring explicit Light/Dark).
    var effectiveColorScheme: ColorScheme {
        preferredColorScheme ?? .dark
    }

    // MARK: - Adaptive Live Buffer Profiles

    private func adaptiveBufferBaseline(
        channelID: String,
        health: ChannelHealthRecord?,
        channelProfile: LiveBufferProfile?,
        serverProfile: LiveBufferServerProfile?
    ) -> Double {
        let knownBitrateMbps = health?.bitrateBps.map { Double($0) / 1_000_000.0 }
        return AdaptiveLiveBufferPolicy.initialSettings(
            channelProfile: nil,
            serverProfile: serverProfile,
            healthLatencyMs: health?.latencyMs,
            knownBitrateMbps: knownBitrateMbps ?? channelProfile?.avgBitrateMbps,
            knownFPS: health?.fps
        ).cushionSeconds
    }

    func adaptiveLiveBufferSettings(
        channelID: String,
        serverIndex: Int,
        host: String?
    ) -> AdaptiveLiveBufferSettings {
        let health = activePortalID.flatMap { channelHealthByPortal[$0]?[channelID] }
        let knownBitrateMbps = health?.bitrateBps.map { Double($0) / 1_000_000.0 }
        let channelProfile = activePortalID.flatMap {
            liveBufferProfiles.channelProfiles[
                LiveBufferProfileBook.channelKey(portalID: $0, channelID: channelID, serverIndex: serverIndex)
            ]
        }
        let serverProfile = LiveBufferProfileBook.normalizedHost(host).flatMap {
            liveBufferProfiles.serverProfiles[$0]
        }
        return AdaptiveLiveBufferPolicy.initialSettings(
            channelProfile: channelProfile,
            serverProfile: serverProfile,
            healthLatencyMs: health?.latencyMs,
            knownBitrateMbps: knownBitrateMbps,
            knownFPS: health?.fps
        )
    }

    func recordLiveStall(
        channelID: String,
        serverIndex: Int,
        host: String?,
        stallDurationSeconds: Double,
        recentStallTimestamps: [Date],
        lastAutoReloadAt: Date?,
        currentCushionSeconds: Double
    ) -> (settings: AdaptiveLiveBufferSettings, updatedTimestamps: [Date], shouldReloadNow: Bool) {
        guard let portalID = activePortalID else {
            return (AdaptiveLiveBufferPolicy.defaultSettings, recentStallTimestamps, false)
        }
        let chKey = LiveBufferProfileBook.channelKey(portalID: portalID, channelID: channelID, serverIndex: serverIndex)
        let hostKey = LiveBufferProfileBook.normalizedHost(host)
        let result = AdaptiveLiveBufferPolicy.recordStall(
            profile: liveBufferProfiles.channelProfiles[chKey],
            serverProfile: hostKey.flatMap { liveBufferProfiles.serverProfiles[$0] },
            host: hostKey,
            recentStallTimestamps: recentStallTimestamps,
            stallDurationSeconds: stallDurationSeconds,
            lastAutoReloadAt: lastAutoReloadAt,
            currentCushionSeconds: currentCushionSeconds
        )
        liveBufferProfiles.channelProfiles[chKey] = result.profile
        if let hostKey, let updatedServer = result.serverProfile {
            liveBufferProfiles.serverProfiles[hostKey] = updatedServer
        }
        scheduleSaveLiveBufferProfiles()
        return (result.settings, result.updatedTimestamps, result.shouldReloadNow)
    }

    func recordLiveReconnect(
        channelID: String,
        serverIndex: Int,
        host: String?,
        currentCushionSeconds: Double
    ) -> AdaptiveLiveBufferSettings {
        guard let portalID = activePortalID else {
            return AdaptiveLiveBufferPolicy.defaultSettings
        }
        let chKey = LiveBufferProfileBook.channelKey(portalID: portalID, channelID: channelID, serverIndex: serverIndex)
        let hostKey = LiveBufferProfileBook.normalizedHost(host)
        let result = AdaptiveLiveBufferPolicy.recordReconnect(
            profile: liveBufferProfiles.channelProfiles[chKey],
            serverProfile: hostKey.flatMap { liveBufferProfiles.serverProfiles[$0] },
            host: hostKey,
            currentCushionSeconds: currentCushionSeconds
        )
        liveBufferProfiles.channelProfiles[chKey] = result.profile
        if let hostKey, let updatedServer = result.serverProfile {
            liveBufferProfiles.serverProfiles[hostKey] = updatedServer
        }
        scheduleSaveLiveBufferProfiles()
        return result.settings
    }

    func recordLiveHealthy(
        channelID: String,
        serverIndex: Int,
        host: String?,
        healthyDurationSeconds: TimeInterval,
        observedBitrateMbps: Double?,
        observedThroughputMbps: Double?
    ) {
        guard let portalID = activePortalID else { return }
        let chKey = LiveBufferProfileBook.channelKey(portalID: portalID, channelID: channelID, serverIndex: serverIndex)
        let hostKey = LiveBufferProfileBook.normalizedHost(host)
        let existingChannel = liveBufferProfiles.channelProfiles[chKey]
        let existingServer = hostKey.flatMap { liveBufferProfiles.serverProfiles[$0] }
        let health = channelHealthByPortal[portalID]?[channelID]
        let baseline = adaptiveBufferBaseline(
            channelID: channelID,
            health: health,
            channelProfile: existingChannel,
            serverProfile: existingServer
        )
        let result = AdaptiveLiveBufferPolicy.recordSustainedHealthy(
            profile: existingChannel,
            serverProfile: existingServer,
            host: hostKey,
            healthyDurationSeconds: healthyDurationSeconds,
            observedBitrateMbps: observedBitrateMbps,
            observedThroughputMbps: observedThroughputMbps,
            baselineCushion: baseline
        )
        liveBufferProfiles.channelProfiles[chKey] = result.profile
        if let hostKey, let updatedServer = result.serverProfile {
            liveBufferProfiles.serverProfiles[hostKey] = updatedServer
        }
        scheduleSaveLiveBufferProfiles()
    }

    func resetAdaptiveBuffer(channelID: String, serverIndex: Int) {
        guard let portalID = activePortalID else { return }
        let chKey = LiveBufferProfileBook.channelKey(portalID: portalID, channelID: channelID, serverIndex: serverIndex)
        liveBufferProfiles.channelProfiles.removeValue(forKey: chKey)
        scheduleSaveLiveBufferProfiles()
        if case .channel(let ch) = player.currentItem, ch.id == channelID {
            player.activeLiveBuffer = adaptiveLiveBufferSettings(
                channelID: channelID,
                serverIndex: serverIndex,
                host: player.resolvedStream?.url.host
            )
        }
    }

    func resetAllAdaptiveBuffers() {
        liveBufferProfiles = LiveBufferProfileBook()
        scheduleSaveLiveBufferProfiles()
        if case .channel(let ch) = player.currentItem {
            player.activeLiveBuffer = adaptiveLiveBufferSettings(
                channelID: ch.id,
                serverIndex: player.activeServerIndex,
                host: player.resolvedStream?.url.host
            )
        }
    }

    private func scheduleSaveLiveBufferProfiles() {
        liveBufferSaveTask?.cancel()
        liveBufferSaveTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(400))
            guard !Task.isCancelled, let self else { return }
            self.liveBufferProfiles.prune()
            let snapshot = self.liveBufferProfiles
            Task { try? await self.store.saveLiveBufferProfiles(snapshot) }
        }
    }

    // MARK: - Preferences & Diagnostics

    func savePreferences() {
        let snapshot = preferences
        Task { try? await store.savePreferences(snapshot) }
        scheduleAutoSyncMirror()
    }

    func clearAllCaches() async {
        try? await store.clearCatalogCache(for: nil)
    }

    func refreshDebugLogs() async {
        debugLogs = await httpClient.logStore.snapshot()
    }

    func clearDebugLogs() async {
        await httpClient.logStore.clear()
        debugLogs = []
    }

    // MARK: - SwiftUI Bindable Projections

    subscript<Value: Equatable>(preference keyPath: WritableKeyPath<PrismPreferences, Value>) -> Value {
        get { preferences[keyPath: keyPath] }
        set {
            guard preferences[keyPath: keyPath] != newValue else { return }
            preferences[keyPath: keyPath] = newValue
            savePreferences()
        }
    }

    var parentalLockBinding: Bool {
        get { preferences.parentalLockEnabled }
        set {
            preferences.parentalLockEnabled = newValue
            if newValue { lockParental() }
            savePreferences()
        }
    }

    var bitmapSubtitleOCRBinding: Bool {
        get { preferences.enableBitmapSubtitleOCR }
        set {
            preferences.enableBitmapSubtitleOCR = newValue
            savePreferences()
            player.setBitmapSubtitleOCREnabled(newValue)
        }
    }

    var liveClarityModeBinding: PrismPreferences.LiveClarityMode {
        get { preferences.liveClarityMode }
        set {
            preferences.liveClarityMode = newValue
            savePreferences()
            player.setLiveClarityMode(newValue, showOSD: false)
        }
    }

    var liveClarityModeOSDBinding: PrismPreferences.LiveClarityMode {
        get { player.liveClarityMode }
        set {
            preferences.liveClarityMode = newValue
            savePreferences()
            player.setLiveClarityMode(newValue, showOSD: true)
        }
    }

    var selectedSectionSelection: SidebarSection? {
        get { selectedSection }
        set { if let newValue { selectedSection = newValue } }
    }

    subscript(sortOrderFor kind: StalkerContentKind) -> StalkerSortOrder {
        get { kind == .series ? seriesSortOrder : vodSortOrder }
        set {
            if kind == .series {
                seriesSortOrder = newValue
            } else {
                vodSortOrder = newValue
            }
        }
    }

    subscript(enhancerChannel keyPath: WritableKeyPath<PrismPreferences.VideoEnhancerParameters, Double>) -> Double {
        get { player.videoEnhancer[keyPath: keyPath] }
        set {
            var params = player.videoEnhancer
            params[keyPath: keyPath] = newValue
            player.updateVideoEnhancer(params, markCustom: true)
            preferences.videoEnhancer = params
            preferences.customVideoEnhancerOverride = true
            savePreferences()
        }
    }
}
