import AetherEngine
import AppKit
import AVFoundation
import Combine
import Foundation
import MediaPlayer
import PrismTVCore
import StalkerKit
import SwiftUI
import Synchronization

enum NowPlayingItem: Equatable, Sendable {
    case channel(StalkerChannel)
    case catchup(StalkerEPGProgram, channel: StalkerChannel)
    case movie(StalkerVODItem)
    case episode(StalkerEpisode, series: StalkerVODItem)

    var title: String {
        switch self {
        case .channel(let ch): return ch.name
        case .catchup(let prog, _): return prog.title
        case .movie(let vod): return vod.name
        case .episode(let ep, let series): return "\(series.name) · S\(ep.seasonNumber)E\(ep.episodeNumber)"
        }
    }

    var subtitle: String? {
        switch self {
        case .channel(let ch): return ch.isRadio ? "Live Radio" : "Ch \(ch.number)"
        case .catchup(let prog, let ch): return "Catch-Up · \(ch.name) · \(TimeFormatting.timeRange(prog.startTime, prog.endTime))"
        case .movie(let vod): return vod.year
        case .episode(let ep, _): return ep.name
        }
    }

    var artworkURL: String? {
        switch self {
        case .channel(let ch): return ch.logo
        case .catchup(_, let ch): return ch.logo
        case .movie(let vod): return vod.posterURL
        case .episode(let ep, let series): return ep.posterURL ?? series.posterURL
        }
    }

    var isLive: Bool {
        if case .channel = self { return true }
        return false
    }

    var isCatchup: Bool {
        if case .catchup = self { return true }
        return false
    }

    var catchupChannel: StalkerChannel? {
        if case .catchup(_, let ch) = self { return ch }
        return nil
    }

    var isRadio: Bool {
        switch self {
        case .channel(let ch): return ch.isRadio
        case .catchup(_, let ch): return ch.isRadio
        default: return false
        }
    }

    var kind: StalkerContentKind {
        switch self {
        case .channel(let ch): return ch.isRadio ? .radio : .liveTV
        case .catchup(_, let ch): return ch.isRadio ? .radio : .liveTV
        case .movie: return .movies
        case .episode: return .series
        }
    }

    var itemID: String {
        switch self {
        case .channel(let ch): return ch.id
        case .catchup(let prog, let ch): return "catchup:\(ch.id):\(prog.id)"
        case .movie(let vod): return vod.id
        case .episode(let ep, _): return ep.id
        }
    }
}

enum VideoAspectMode: String, CaseIterable, Identifiable, Sendable {
    case fit
    case fill
    case widescreen16x9
    case classic4x3
    case stretch

    var id: String { rawValue }

    var title: String {
        switch self {
        case .fit: return "Aspect Fit"
        case .fill: return "Zoom to Fill"
        case .widescreen16x9: return "16:9 Widescreen"
        case .classic4x3: return "4:3 Classic"
        case .stretch: return "Stretch"
        }
    }

    var shortLabel: String {
        switch self {
        case .fit: return "Fit"
        case .fill: return "Fill"
        case .widescreen16x9: return "16:9"
        case .classic4x3: return "4:3"
        case .stretch: return "Stretch"
        }
    }

    var forcedRatio: CGFloat? {
        switch self {
        case .widescreen16x9: return 16.0 / 9.0
        case .classic4x3: return 4.0 / 3.0
        default: return nil
        }
    }

    var videoGravity: AVLayerVideoGravity {
        switch self {
        case .fit: return .resizeAspect
        case .fill: return .resizeAspectFill
        case .widescreen16x9, .classic4x3, .stretch: return .resize
        }
    }
}

enum PictureCropMode: String, CaseIterable, Identifiable, Sendable {
    case off
    case autoDetect
    case scope239
    case univisium200
    case pillar4x3

    var id: String { rawValue }

    var title: String {
        switch self {
        case .off: return "Off"
        case .autoDetect: return "Auto Black-Bar Crop"
        case .scope239: return "2.39:1 CinemaScope"
        case .univisium200: return "2.00:1 Univisium"
        case .pillar4x3: return "4:3 Pillarbox Zoom"
        }
    }

    var shortLabel: String {
        switch self {
        case .off: return "Off"
        case .autoDetect: return "Auto"
        case .scope239: return "2.39:1"
        case .univisium200: return "2.00:1"
        case .pillar4x3: return "4:3 Crop"
        }
    }

    var fixedRect: CGRect? {
        switch self {
        case .off, .autoDetect:
            return nil
        case .scope239:
            return CGRect(x: 0, y: 0.128, width: 1.0, height: 0.744)
        case .univisium200:
            return CGRect(x: 0, y: 0.056, width: 1.0, height: 0.889)
        case .pillar4x3:
            return CGRect(x: 0.125, y: 0, width: 0.75, height: 1.0)
        }
    }
}

struct PlayerOSDMessage: Equatable, Identifiable {
    let id = UUID()
    let symbol: String
    let title: String
    let subtitle: String?
    let progress: Double?
}

/// Owns the single app-lifetime `AetherEngine` instance and bridges its Combine publishers
/// cleanly onto `@MainActor @Observable` state without forcing unrelated views to re-render on 10 Hz clock ticks.
@MainActor
@Observable
final class PlayerController {
    let engine: AetherEngine
    let pip = PiPController()
    let externalDisplay = ExternalDisplayController()
    let outgoingStillView = AetherStillView()
    var isHoldingTransitionFrame: Bool = false

    var currentItem: NowPlayingItem?
    var resolvedStream: ResolvedStream?
    var playbackState: PlaybackState = .idle
    var playbackPhase: PlaybackPhase = .idle
    var duration: Double = 0
    var videoFormat: VideoFormat = .sdr
    var videoRoute: VideoRoute = .none
    var audioDelivery: AudioDelivery = .none
    var activeVideoDecoder: String = ""
    var activeAudioDecoder: String = ""
    var residentRanges: [ClosedRange<Double>] = []
    var mediaChapters: [ChapterInfo] = []
    var sourceVideoWidth: Int = 0
    var sourceVideoHeight: Int = 0
    var sourceFrameRate: Double?
    var sourceVideoBitrate: Int64 = 0
    var sourceVideoCodec: String = ""
    var isUpscaleActive: Bool = false
    var sourceVideoScan: VideoScan = .unknown
    var activeDeinterlace: VideoDeinterlace? = nil
    var activeUpscaleStatus: UpscaleStatus? = nil
    var rebufferProgress: RebufferProgress? = nil
    var activeServerIndex: Int = 0
    var totalServerCount: Int = 1
    var liveClarityMode: PrismPreferences.LiveClarityMode = .crystalPro
    var videoEnhancer: PrismPreferences.VideoEnhancerParameters = .preset(for: .crystalPro)
    var customVideoEnhancerOverride: Bool = false
    var upscaleCompareMode: LiveUpscaleCompareMode = .off {
        didSet { syncUpscaleLiveTuning() }
    }
    var upscaleSplitFraction: CGFloat = 0.5 {
        didSet { syncUpscaleLiveTuning() }
    }
    var showUpscalePopover: Bool = false
    var activeLiveBuffer: AdaptiveLiveBufferSettings = AdaptiveLiveBufferPolicy.defaultSettings
    var liveBufferStatusLabel: String {
        "Auto · \(Int(activeLiveBuffer.cushionSeconds.rounded()))s"
    }
    var liveBufferDetailLabel: String {
        "Auto \(Int(activeLiveBuffer.cushionSeconds.rounded()))s · \(activeLiveBuffer.reason)"
    }
    var hasFirstFrame: Bool = false
    var isResolvingStream: Bool = false
    var loadingStatusText: String = "Tuning stream..."
    var errorMessage: String?
    var errorKind: PlaybackErrorKind?

    var audioTracks: [TrackInfo] = []
    var subtitleTracks: [TrackInfo] = []
    var selectedAudioTrackID: Int?
    var selectedSubtitleTrackID: Int?
    var selectedSecondarySubtitleTrackID: Int?
    var lastActiveSubtitleTrackID: Int?
    var subtitleCues: [SubtitleCue] = []
    var secondarySubtitleCues: [SubtitleCue] = []
    var nativeLegibleTexts: [String] = []
    @ObservationIgnored let nativeLegibleBridge = NativeLegibleSubtitleBridge()
    var subtitleDelaySeconds: Double = 0
    var loadedExternalSubtitleName: String?
    var teletextPage: Int? = nil
    let subtitleTranslator = SubtitleTranslationEngine()
    var showSubtitleStudio: Bool = false
    var subtitleStudioTab: Int = 0
    var activeSubtitleTranslationPreferences: SubtitleTranslationPreferences = SubtitleTranslationPreferences()
    var activeSubtitleStripSDH: Bool = false

    var isHDRContent: Bool { videoFormat != .sdr }

    var activeSubtitleTrackLanguage: String? {
        guard let selectedID = selectedSubtitleTrackID else { return nil }
        return subtitleTracks.first(where: { $0.id == selectedID })?.language
    }

    // 1 Hz Live Telemetry & Bitrate Sparkline
    var liveTelemetry: LiveTelemetry? = nil
    var bitrateHistoryMbps: [Double] = []

    // Auto Black-Bar / Cinema Crop
    var pictureCropMode: PictureCropMode = .off
    var detectedAutoCropRect: CGRect? = nil
    var isDetectingAutoCrop: Bool = false

    // Instant Frame Snapshot
    var snapshotNotice: String? = nil
    var lastSnapshotURL: URL? = nil
    var isCapturingSnapshot: Bool = false

    // Live DVR recording
    var recordingState: RecordingState = .idle
    var isPreparingRecording: Bool = false
    var lastSavedRecordingURL: URL?
    var recordingNotice: String?

    // Broadcast Cinema tuning & picture calibration
    var audioDelaySeconds: Double = 0
    var isNightModeEnabled: Bool = false
    var dialogueBoostDB: Double = 0
    var isUpscalingEnabled: Bool = false
    var audioShapingState: AudioShapingState = .off
    var showTuningPopover: Bool = false
    var upscaleStudioTab: Int = 0
    var pictureCalibration: PictureCalibration = .neutral
    var isRoutePickerPresenting: Bool = false

    // Series Auto-Next queue
    var episodeSiblings: [StalkerEpisode] = []
    var activeSeriesForQueue: StalkerVODItem?
    var upNextCountdownDismissed: Bool = false

    // Overlays, OSD & view state
    var volume: Float = 1.0
    var isMuted: Bool = false
    var playbackRate: Float = 1.0
    var aspectMode: VideoAspectMode = .fit
    var isAlwaysOnTop: Bool = false
    var isTheatreMode: Bool = false
    var isNativeWindowFullscreen: Bool = false
    var showChannelDrawer: Bool = false
    var showStatsOverlay: Bool = false
    var showShortcutsOverlay: Bool = false
    var osdMessage: PlayerOSDMessage?
    var hudWakeCounter: Int = 0
    var retuneCount: Int = 0

    // Non-intrusive prolonged buffering helper (manual recovery only, zero auto-switch)
    var prolongedBufferingSeconds: Int = 0
    var isBufferingHelperDismissed: Bool = false
    var showProlongedBufferingHelper: Bool {
        guard !isBufferingHelperDismissed, errorMessage == nil else { return false }
        if isBuffering && hasFirstFrame && prolongedBufferingSeconds >= 8 { return true }
        if isBusy && !hasFirstFrame && prolongedBufferingSeconds >= 9 { return true }
        return false
    }

    // Native Sleep Timer
    var sleepTimerTargetDate: Date? = nil
    var sleepTimerRemainingSeconds: Int? = nil
    var sleepTimerModeLabel: String? = nil

    var formattedSleepTimerRemaining: String? {
        guard let rem = sleepTimerRemainingSeconds, rem > 0 else { return nil }
        let hours = rem / 3600
        let mins = (rem % 3600) / 60
        let secs = rem % 60
        if hours > 0 {
            return String(format: "%d:%02d:%02d", hours, mins, secs)
        }
        return String(format: "%d:%02d", mins, secs)
    }

    // Internal coordination
    @ObservationIgnored var lastNonZeroVolume: Float = 1.0
    @ObservationIgnored var cancellables: Set<AnyCancellable> = []
    @ObservationIgnored var retuneInFlight: Bool = false
    @ObservationIgnored var lastRetuneAt: Date?
    @ObservationIgnored var headerAttempt: Int = 0
    @ObservationIgnored var backupURLIndex: Int = 0
    @ObservationIgnored var forceFFmpegIngest: Bool = false
    @ObservationIgnored var forceNativeRemoteHLSFallback: Bool = false
    @ObservationIgnored var forceSequentialOrigin: Bool = false
    @ObservationIgnored var usedNativeRemoteHLS: Bool = false
    @ObservationIgnored var resolveClosure: (@MainActor () async throws -> ResolvedStream)?
    @ObservationIgnored var resolveIndexedClosure: (@MainActor (Int, Bool) async throws -> ResolvedStream)?
    @ObservationIgnored var requestedServerIndex: Int = 0
    @ObservationIgnored var loadAttemptGeneration: UInt64 = 0
    @ObservationIgnored var liveReconnectTracker = LiveReconnectTracker()
    @ObservationIgnored var liveReconnectTask: Task<Void, Never>?
    @ObservationIgnored var inSessionLiveRecoveryTask: Task<Void, Never>?
    @ObservationIgnored var liveSourceRecoveryBudget = LiveSourceRecoveryBudget()
    @ObservationIgnored var liveSourceRecoveryIsChecking: Bool = false
    @ObservationIgnored var unrequestedPauseTask: Task<Void, Never>?
    @ObservationIgnored var startupWatchdogTask: Task<Void, Never>?
    var isPauseRequested: Bool = false
    var isShowingUnrequestedPauseBuffering: Bool = false
    @ObservationIgnored var isWindowSeekPending: Bool = false
    @ObservationIgnored var didAttemptAudioDropRecovery: Bool = false
    @ObservationIgnored var registeredLogSecrets: Set<String> = []
    @ObservationIgnored var trackCarry = TrackCarryOver()
    @ObservationIgnored var pendingCarriedTrackApplication: Bool = false
    @ObservationIgnored var healthyPlaybackResetTask: Task<Void, Never>?
    @ObservationIgnored var recentLiveStallTimestamps: [Date] = []
    @ObservationIgnored var activeLiveStallStartedAt: Date?
    @ObservationIgnored var prolongedStallAdaptTask: Task<Void, Never>?
    @ObservationIgnored var lastAutoBufferReloadAt: Date?
    @ObservationIgnored var lastReconnectBufferBumpAt: Date?
    @ObservationIgnored var healthyBufferDecayTask: Task<Void, Never>?
    @ObservationIgnored var healthyPlaybackSince: Date?
    @ObservationIgnored var hadPlayedFrameForCurrentItem: Bool = false
    @ObservationIgnored var activePreferences: PrismPreferences = PrismPreferences()
    @ObservationIgnored var activeStartPosition: Double = 0
    @ObservationIgnored var progressTimerTask: Task<Void, Never>?
    @ObservationIgnored var bufferingTimerTask: Task<Void, Never>?
    @ObservationIgnored var sleepTimerTask: Task<Void, Never>?
    @ObservationIgnored var sleepTimerWarnedOneMinute: Bool = false
    @ObservationIgnored var channelPreferredAudioToken: String? = nil
    @ObservationIgnored var channelPreferredSubtitleToken: String? = nil
    @ObservationIgnored var didApplyInitialChannelTrackPrefs: Bool = false
    @ObservationIgnored var osdDismissTask: Task<Void, Never>?
    @ObservationIgnored var autoCropTask: Task<Void, Never>?
    @ObservationIgnored var snapshotNoticeTask: Task<Void, Never>?
    @ObservationIgnored var lastReportedVerifiedKey: String?
    @ObservationIgnored var prewarmedEpisodeID: String?
    @ObservationIgnored var enteredNativeFullscreenFromPlayer: Bool = false
    @ObservationIgnored var wasInTheatreBeforePlayerFullscreen: Bool = false
    @ObservationIgnored var windowFullscreenObservers: [NSObjectProtocol] = []

    /// (item, position, duration, wall-clock seconds watched since the item started).
    @ObservationIgnored var onSaveProgress: (@MainActor (NowPlayingItem, Double, Double, Double) -> Void)?
    /// When the current item started playing; used to ignore brief channel zaps in history.
    var currentItemStartedAt: Date?
    @ObservationIgnored var onZapChannel: (@MainActor (Int) -> Void)?
    @ObservationIgnored var onPlaySiblingEpisode: (@MainActor (StalkerEpisode, StalkerVODItem) -> Void)?
    @ObservationIgnored var onVerifiedStreamMetrics: (@MainActor (String, Int, Int, Double?, Int64?) -> Void)?
    @ObservationIgnored var onPrewarmNextEpisode: (@MainActor (StalkerEpisode, StalkerVODItem) -> Void)?
    /// Lets Next/Previous Episode skip episodes whose links were all verified dead (HTTP 404/410).
    @ObservationIgnored var isEpisodeKnownUnavailable: (@MainActor (StalkerEpisode) -> Bool)?
    @ObservationIgnored var onToggleFloatingPiP: (@MainActor () -> Void)?
    @ObservationIgnored var onRememberChannelServer: (@MainActor (String, Int) -> Void)?
    @ObservationIgnored var resolveAdaptiveLiveBuffer: (@MainActor (String, Int, String?) -> AdaptiveLiveBufferSettings)?
    @ObservationIgnored var onRecordLiveStall: (@MainActor (String, Int, String?, Double, [Date], Date?, Double) -> (settings: AdaptiveLiveBufferSettings, updatedTimestamps: [Date], shouldReloadNow: Bool))?
    @ObservationIgnored var onRecordLiveReconnect: (@MainActor (String, Int, String?, Double) -> AdaptiveLiveBufferSettings)?
    @ObservationIgnored var onRecordLiveHealthy: (@MainActor (String, Int, String?, TimeInterval, Double?, Double?) -> Void)?
    @ObservationIgnored var onRememberChannelAspect: (@MainActor (String, VideoAspectMode) -> Void)?
    @ObservationIgnored var onRememberChannelCrop: (@MainActor (String, PictureCropMode) -> Void)?
    @ObservationIgnored var onRememberChannelAudioLang: (@MainActor (String, String?) -> Void)?
    @ObservationIgnored var onRememberChannelSubtitleLang: (@MainActor (String, String?) -> Void)?
    @ObservationIgnored var onRememberChannelCalibration: (@MainActor (String, PictureCalibration) -> Void)?
    @ObservationIgnored var onLiveActivityChanged: (@MainActor (NowPlayingItem?) -> Void)?
    @ObservationIgnored var onPlaybackActiveChanged: (@MainActor (Bool) -> Void)?
    @ObservationIgnored var onVolumeChanged: (@MainActor (Float, Bool) -> Void)?
    @ObservationIgnored var onPlaybackDiagnostic: (@MainActor (_ outcome: String, _ detail: String) -> Void)?

    @ObservationIgnored let engineLogBuffer = EngineLogBuffer()

    init() {
        AetherAbandonedCaches.markSessionCreated()
        do {
            let eng = try AetherEngine()
            eng.nativeAudioSessionActivationEnabled = true
            eng.ownsSoftwareNowPlaying = true
            eng.ownsVideoNowPlayingSession = true
            eng.ownsVideoNowPlayingCommands = true
            eng.ownsAudioNowPlaying = true
            self.engine = eng
        } catch {
            fatalError("Failed to initialize AetherEngine: \(error)")
        }
        pip.onPiPStateChange = { [weak self] active in
            self?.engine.pictureInPictureActive = active
            self?.nativeLegibleBridge.setSuppressesNativeRendering(!active)
        }
        engineLogBuffer.installOnAetherEngine()
        bindEnginePublishers()
        installWindowFullscreenObservers()
    }

    func latestEngineDiagnosticSummary(fallback: String) -> String {
        engineLogBuffer.latestSummary(fallback: fallback)
    }

    // MARK: - Unified Video Fullscreen & Theatre Coordination

    private func installWindowFullscreenObservers() {
        let nc = NotificationCenter.default
        let enterToken = nc.addObserver(
            forName: NSWindow.didEnterFullScreenNotification,
            object: nil,
            queue: .main
        ) { [weak self] note in
            let isPanel = (note.object as? NSPanel) != nil
            guard !isPanel else { return }
            MainActor.assumeIsolated {
                self?.isNativeWindowFullscreen = true
            }
        }

        let willExitToken = nc.addObserver(
            forName: NSWindow.willExitFullScreenNotification,
            object: nil,
            queue: .main
        ) { [weak self] note in
            let isPanel = (note.object as? NSPanel) != nil
            guard !isPanel else { return }
            MainActor.assumeIsolated {
                guard let self else { return }
                self.isNativeWindowFullscreen = false
                if self.enteredNativeFullscreenFromPlayer {
                    self.enteredNativeFullscreenFromPlayer = false
                    let restoreTheatre = self.wasInTheatreBeforePlayerFullscreen
                    self.wasInTheatreBeforePlayerFullscreen = false
                    self.isTheatreMode = restoreTheatre
                    NSCursor.setHiddenUntilMouseMoves(false)
                }
            }
        }

        let didExitToken = nc.addObserver(
            forName: NSWindow.didExitFullScreenNotification,
            object: nil,
            queue: .main
        ) { [weak self] note in
            let isPanel = (note.object as? NSPanel) != nil
            guard !isPanel else { return }
            MainActor.assumeIsolated {
                self?.isNativeWindowFullscreen = false
            }
        }

        windowFullscreenObservers = [enterToken, willExitToken, didExitToken]
    }

    func resolveMainAppWindow(preferred window: NSWindow? = nil) -> NSWindow? {
        func isMainContentWindow(_ w: NSWindow) -> Bool {
            !(w is NSPanel) && (w.styleMask.contains(.resizable) || w.styleMask.contains(.fullScreen))
        }
        if let w = window, isMainContentWindow(w) { return w }
        if let main = NSApp.mainWindow, isMainContentWindow(main) { return main }
        if let key = NSApp.keyWindow, isMainContentWindow(key) { return key }
        return NSApp.windows.first(where: isMainContentWindow)
    }

    var isVideoFullscreen: Bool {
        let winFull = isNativeWindowFullscreen || (resolveMainAppWindow()?.styleMask.contains(.fullScreen) == true)
        return isTheatreMode && winFull
    }

    func enterVideoFullscreen(in preferredWindow: NSWindow? = nil) {
        if pip.isFloatingPanelActive {
            pip.closeFloatingPanel(bringMainToFront: true)
        }
        if externalDisplay.isActive {
            externalDisplay.close(bringMainToFront: true)
        }
        guard let win = resolveMainAppWindow(preferred: preferredWindow) else {
            withAnimation(.easeInOut(duration: 0.18)) {
                isTheatreMode = true
            }
            return
        }

        win.makeFirstResponder(nil)
        let winIsFull = win.styleMask.contains(.fullScreen)
        isNativeWindowFullscreen = winIsFull
        if winIsFull {
            // App window is already inside a macOS Fullscreen Space: expand video edge-to-edge
            // without toggling the window out of its macOS Fullscreen Space.
            if !isTheatreMode {
                enteredNativeFullscreenFromPlayer = false
                wasInTheatreBeforePlayerFullscreen = false
                withAnimation(.easeInOut(duration: 0.18)) {
                    isTheatreMode = true
                }
            }
        } else {
            // Desktop window: hide sidebars/toolbar/deck via Theatre overlay AND enter native macOS Fullscreen.
            wasInTheatreBeforePlayerFullscreen = isTheatreMode
            enteredNativeFullscreenFromPlayer = true
            isTheatreMode = true
            isNativeWindowFullscreen = true
            win.toggleFullScreen(nil)
        }
    }

    func exitVideoFullscreen(in preferredWindow: NSWindow? = nil) {
        showChannelDrawer = false
        showTuningPopover = false
        showUpscalePopover = false
        showSubtitleStudio = false
        NSCursor.setHiddenUntilMouseMoves(false)

        let win = resolveMainAppWindow(preferred: preferredWindow)
        let winIsFull = win?.styleMask.contains(.fullScreen) == true
        isNativeWindowFullscreen = winIsFull

        if winIsFull {
            if enteredNativeFullscreenFromPlayer {
                enteredNativeFullscreenFromPlayer = false
                let restoreTheatre = wasInTheatreBeforePlayerFullscreen
                wasInTheatreBeforePlayerFullscreen = false
                isTheatreMode = restoreTheatre
                isNativeWindowFullscreen = false
                win?.toggleFullScreen(nil)
            } else {
                // Keep the user's app inside its macOS Fullscreen Space; only exit edge-to-edge video mode.
                withAnimation(.easeInOut(duration: 0.18)) {
                    isTheatreMode = false
                }
            }
        } else {
            enteredNativeFullscreenFromPlayer = false
            wasInTheatreBeforePlayerFullscreen = false
            if isTheatreMode {
                withAnimation(.easeInOut(duration: 0.18)) {
                    isTheatreMode = false
                }
            }
        }
    }

    func toggleVideoFullscreen(in preferredWindow: NSWindow? = nil) {
        let win = resolveMainAppWindow(preferred: preferredWindow)
        let winIsFull = win?.styleMask.contains(.fullScreen) == true
        isNativeWindowFullscreen = winIsFull

        if isTheatreMode && winIsFull {
            exitVideoFullscreen(in: win)
        } else {
            enterVideoFullscreen(in: win)
        }
    }

    func bindEnginePublishers() {
        engine.$state
            .receive(on: DispatchQueue.main)
            .sink { [weak self] state in
                guard let self else { return }
                self.playbackState = state
                if case .error(let msg) = state {
                    self.handleEngineError(message: msg)
                } else if state == .ended,
                          let item = self.currentItem,
                          item.isLive,
                          !self.isResolvingStream,
                          !self.retuneInFlight {
                    if !self.scheduleLiveReconnect(isRateLimited: false, allowHeaderRotation: false) {
                        self.errorMessage = self.formattedPlaybackError(rawMessage: "Live stream ended.")
                    }
                }
            }
            .store(in: &cancellables)

        engine.$playbackPhase
            .receive(on: DispatchQueue.main)
            .sink { [weak self] phase in
                guard let self else { return }
                let previousPhase = self.playbackPhase
                self.playbackPhase = phase
                self.updateBufferingHelperTimer(for: phase)
                self.handleLiveAdaptiveBufferPhaseChange(from: previousPhase, to: phase)
                if phase == .paused {
                    if LivePauseRecoveryPolicy.isUnrequestedLivePause(
                        isLive: self.currentItem?.isLive == true,
                        hasFirstFrame: self.hasFirstFrame,
                        isPauseRequested: self.isPauseRequested,
                        isPiPActive: self.pip.isPiPActive,
                        hasError: self.errorMessage != nil
                    ) {
                        self.recoverUnrequestedLivePause()
                    }
                } else if phase == .playing {
                    self.cancelUnrequestedLivePauseRecovery()
                    self.isShowingUnrequestedPauseBuffering = false
                    self.isWindowSeekPending = false
                }
                switch phase {
                case .playing, .loading, .rebuffering, .seeking, .stalled:
                    self.onPlaybackActiveChanged?(true)
                case .idle, .paused, .ended, .error:
                    if !self.isShowingUnrequestedPauseBuffering {
                        self.onPlaybackActiveChanged?(false)
                    }
                }
            }
            .store(in: &cancellables)

        engine.$errorInfo
            .receive(on: DispatchQueue.main)
            .sink { [weak self] info in
                self?.errorKind = info?.kind
            }
            .store(in: &cancellables)

        engine.$duration
            .receive(on: DispatchQueue.main)
            .sink { [weak self] dur in
                self?.duration = dur
            }
            .store(in: &cancellables)

        engine.$videoFormat
            .receive(on: DispatchQueue.main)
            .sink { [weak self] fmt in
                self?.videoFormat = fmt
                self?.syncUpscaleLiveTuning()
            }
            .store(in: &cancellables)

        engine.$videoRoute
            .receive(on: DispatchQueue.main)
            .sink { [weak self] route in
                self?.videoRoute = route
            }
            .store(in: &cancellables)

        engine.$audioDelivery
            .removeDuplicates()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] delivery in
                guard let self else { return }
                self.audioDelivery = delivery
                if delivery == .droppedNoPipeline {
                    self.handleAudioDroppedIfNeeded()
                }
            }
            .store(in: &cancellables)

        engine.$activeVideoDecoder
            .receive(on: DispatchQueue.main)
            .sink { [weak self] dec in
                self?.activeVideoDecoder = dec ?? ""
            }
            .store(in: &cancellables)

        engine.$activeAudioDecoder
            .receive(on: DispatchQueue.main)
            .sink { [weak self] dec in
                self?.activeAudioDecoder = dec ?? ""
            }
            .store(in: &cancellables)

        engine.$hasFirstFrameReadyForDisplay
            .receive(on: DispatchQueue.main)
            .sink { [weak self] ready in
                guard let self else { return }
                self.hasFirstFrame = ready
                if ready {
                    self.hadPlayedFrameForCurrentItem = true
                    self.startupWatchdogTask?.cancel()
                    self.startupWatchdogTask = nil
                    self.resetBufferingHelperTimer()
                    if self.isHoldingTransitionFrame {
                        self.engine.releaseOutgoingPicture()
                        self.isHoldingTransitionFrame = false
                    }
                    self.refreshTrackLists()
                    if case .channel(let ch) = self.currentItem, self.totalServerCount > 1 {
                        self.onRememberChannelServer?(ch.id, self.activeServerIndex)
                    }
                    if self.currentItem?.isLive == true {
                        self.armHealthyPlaybackReconnectReset()
                        self.armHealthyBufferDecayTimer()
                    }
                }
            }
            .store(in: &cancellables)

        engine.$subtitleCues
            .receive(on: DispatchQueue.main)
            .sink { [weak self] cues in
                guard let self else { return }
                self.subtitleCues = cues
                if self.activeSubtitleTranslationPreferences.isEnabled {
                    self.pretranslateUpcomingCues()
                }
            }
            .store(in: &cancellables)

        engine.$recordingState
            .receive(on: DispatchQueue.main)
            .sink { [weak self] state in
                guard let self else { return }
                self.recordingState = state
                if case .failed(let failure) = state {
                    self.recordingNotice = "Recording failed: \(failure)"
                }
            }
            .store(in: &cancellables)

        engine.$audioShapingState
            .receive(on: DispatchQueue.main)
            .sink { [weak self] state in
                self?.audioShapingState = state
            }
            .store(in: &cancellables)

        engine.$residentRanges
            .receive(on: DispatchQueue.main)
            .sink { [weak self] ranges in
                self?.residentRanges = ranges
            }
            .store(in: &cancellables)

        engine.$mediaChapters
            .receive(on: DispatchQueue.main)
            .sink { [weak self] chapters in
                self?.mediaChapters = chapters
            }
            .store(in: &cancellables)

        engine.$sourceVideoWidth
            .receive(on: DispatchQueue.main)
            .sink { [weak self] w in
                self?.sourceVideoWidth = Int(w)
                self?.emitVerifiedMetricsIfReady()
            }
            .store(in: &cancellables)

        engine.$sourceVideoHeight
            .receive(on: DispatchQueue.main)
            .sink { [weak self] h in
                self?.sourceVideoHeight = Int(h)
                self?.emitVerifiedMetricsIfReady()
            }
            .store(in: &cancellables)

        engine.$sourceVideoFrameRate
            .receive(on: DispatchQueue.main)
            .sink { [weak self] fps in
                self?.sourceFrameRate = fps
                self?.emitVerifiedMetricsIfReady()
            }
            .store(in: &cancellables)

        engine.$sourceVideoBitrate
            .receive(on: DispatchQueue.main)
            .sink { [weak self] bps in
                self?.sourceVideoBitrate = bps
                self?.emitVerifiedMetricsIfReady()
            }
            .store(in: &cancellables)

        engine.$sourceVideoCodecName
            .receive(on: DispatchQueue.main)
            .sink { [weak self] codec in
                self?.sourceVideoCodec = codec ?? ""
            }
            .store(in: &cancellables)

        engine.$activeUpscale
            .receive(on: DispatchQueue.main)
            .sink { [weak self] status in
                self?.activeUpscaleStatus = status
                self?.isUpscaleActive = (status != nil && status?.disabledReason == nil)
            }
            .store(in: &cancellables)

        engine.$sourceVideoScan
            .receive(on: DispatchQueue.main)
            .sink { [weak self] scan in
                self?.sourceVideoScan = scan
            }
            .store(in: &cancellables)

        engine.$decodedVideoFormat
            .receive(on: DispatchQueue.main)
            .sink { [weak self] fmt in
                self?.activeDeinterlace = fmt?.deinterlace
            }
            .store(in: &cancellables)

        engine.$rebufferProgress
            .receive(on: DispatchQueue.main)
            .sink { [weak self] prog in
                self?.rebufferProgress = prog
            }
            .store(in: &cancellables)

        // Reactive audio/subtitle tracks so lazy CEA-608/708 Closed Captions appear mid-playback.
        engine.$audioTracks
            .receive(on: DispatchQueue.main)
            .sink { [weak self] tracks in
                guard let self else { return }
                self.audioTracks = tracks
                if self.selectedAudioTrackID == nil || !tracks.contains(where: { $0.id == self.selectedAudioTrackID }) {
                    self.selectedAudioTrackID = tracks.first(where: \.isDefault)?.id ?? tracks.first?.id
                }
            }
            .store(in: &cancellables)

        engine.$subtitleTracks
            .receive(on: DispatchQueue.main)
            .sink { [weak self] tracks in
                guard let self else { return }
                self.subtitleTracks = tracks
                if let selected = self.selectedSubtitleTrackID,
                   !tracks.contains(where: { $0.id == selected }) {
                    self.selectedSubtitleTrackID = nil
                }
                if let secSelected = self.selectedSecondarySubtitleTrackID,
                   !tracks.contains(where: { $0.id == secSelected }) {
                    self.selectedSecondarySubtitleTrackID = nil
                }
            }
            .store(in: &cancellables)

        engine.$secondarySubtitleCues
            .receive(on: DispatchQueue.main)
            .sink { [weak self] cues in
                self?.secondarySubtitleCues = cues
            }
            .store(in: &cancellables)

        nativeLegibleBridge.onCuesChanged = { [weak self] texts in
            guard let self else { return }
            self.nativeLegibleTexts = texts
            if self.activeSubtitleTranslationPreferences.isEnabled, !texts.isEmpty {
                self.translateActiveSubtitleTexts(
                    texts,
                    preferences: self.activeSubtitleTranslationPreferences
                )
            }
        }

        engine.$currentAVPlayer
            .receive(on: DispatchQueue.main)
            .sink { [weak self] avPlayer in
                guard let self else { return }
                self.nativeLegibleBridge.attach(
                    to: avPlayer,
                    suppressNativeRendering: !self.pip.isPiPActive
                )
            }
            .store(in: &cancellables)

        engine.$activeSubtitleTrackIndex
            .receive(on: DispatchQueue.main)
            .sink { [weak self] idx in
                guard let self else { return }
                self.selectedSubtitleTrackID = idx
                if let idx {
                    self.lastActiveSubtitleTrackID = idx
                }
            }
            .store(in: &cancellables)

        engine.$activeSecondarySubtitleTrackIndex
            .receive(on: DispatchQueue.main)
            .sink { [weak self] idx in
                self?.selectedSecondarySubtitleTrackID = idx
            }
            .store(in: &cancellables)

        engine.diagnostics.$liveTelemetry
            .receive(on: DispatchQueue.main)
            .sink { [weak self] snapshot in
                guard let self else { return }
                self.liveTelemetry = snapshot
                if let sample = snapshot?.instantBitrateMbps
                    ?? snapshot?.averageBitrateMbps
                    ?? snapshot?.networkThroughputMbps,
                   sample.isFinite, sample > 0 {
                    self.bitrateHistoryMbps.append(sample)
                    if self.bitrateHistoryMbps.count > 24 {
                        self.bitrateHistoryMbps.removeFirst(self.bitrateHistoryMbps.count - 24)
                    }
                }
                self.emitVerifiedMetricsIfReady()
            }
            .store(in: &cancellables)

        // Live TV retune contract: subscribe once per engine lifetime.
        engine.liveSourceReset
            .receive(on: DispatchQueue.main)
            .sink { [weak self] in
                self?.handleLiveSourceReset()
            }
            .store(in: &cancellables)

        // In-session recovery contract: try retryLiveSourceRecovery() before tearing down for a full retune.
        engine.liveSourceReplayExhausted
            .receive(on: DispatchQueue.main)
            .sink { [weak self] in
                self?.handleLiveSourceReplayExhausted()
            }
            .store(in: &cancellables)

        engine.liveResumeClamped
            .receive(on: DispatchQueue.main)
            .sink { [weak self] clamp in
                guard let self, clamp.skippedSeconds >= 60 else { return }
                let minutes = max(1, Int((clamp.skippedSeconds / 60.0).rounded()))
                self.flashOSD(
                    symbol: "clock.arrow.2.circlepath",
                    title: "Live Window Updated",
                    subtitle: "Skipped \(minutes)m forward"
                )
            }
            .store(in: &cancellables)

        // AE#792: mid-session HTTP 401/403 refusal on rotating tokens -> proactively refresh link.
        engine.sourceAuthorizationRefused
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                guard let self,
                      self.currentItem?.isLive == true,
                      !self.isResolvingStream,
                      !self.retuneInFlight else {
                    return
                }
                _ = self.scheduleLiveReconnect(
                    isRateLimited: true,
                    allowHeaderRotation: true,
                    shouldAdaptBuffer: false
                )
            }
            .store(in: &cancellables)
    }

    // MARK: - Loading & Playback

    func play(
        item: NowPlayingItem,
        preferences: PrismPreferences,
        startPosition: Double = 0,
        episodeQueue: [StalkerEpisode] = [],
        seriesForQueue: StalkerVODItem? = nil,
        initialServerIndex: Int = 0,
        knownServerCount: Int = 1,
        preferredAudioLang: String? = nil,
        preferredSubtitleLang: String? = nil,
        initialPictureCalibration: PictureCalibration = .neutral,
        resolveIndexedStream: (@MainActor (Int, Bool) async throws -> ResolvedStream)? = nil,
        resolveStream: @escaping @MainActor () async throws -> ResolvedStream
    ) async {
        // Hold the outgoing broadcast frame across channel zaps so the stage never flashes black.
        // Do not combine holdOutgoingPicture(on:) with prepareForItemReplacement() on the same swap.
        if hasFirstFrame, currentItem?.isRadio == false, !item.isRadio, !pip.isPiPActive {
            outgoingStillView.videoGravity = aspectMode.videoGravity
            isHoldingTransitionFrame = await engine.holdOutgoingPicture(on: outgoingStillView)
            if !isHoldingTransitionFrame {
                engine.prepareForItemReplacement()
            }
        } else {
            engine.releaseOutgoingPicture()
            isHoldingTransitionFrame = false
            if currentItem != nil, currentItem?.isRadio == false, !item.isRadio, !pip.isPiPActive {
                engine.prepareForItemReplacement()
            }
        }

        // Save progress of previous item and finalize any active recording before switching.
        commitCurrentProgress()
        autoCropTask?.cancel()
        autoCropTask = nil
        snapshotNoticeTask?.cancel()
        snapshotNoticeTask = nil
        if isRecording {
            await engine.stopRecording()
        }

        // Server hops / retunes of the same item keep the original start time.
        let isSameItemAndServer = currentItem?.itemID == item.itemID && requestedServerIndex == max(0, initialServerIndex)
        let isSameChannel = currentItem?.itemID == item.itemID
        let isSameSeriesEpisode: Bool
        if case .episode = item, let prevSeries = activeSeriesForQueue, let nextSeries = seriesForQueue {
            isSameSeriesEpisode = prevSeries.id == nextSeries.id
        } else {
            isSameSeriesEpisode = false
        }
        if isSameChannel || isSameSeriesEpisode {
            pendingCarriedTrackApplication = (trackCarry.audio != nil || trackCarry.subtitle != nil)
        } else {
            trackCarry = TrackCarryOver()
            pendingCarriedTrackApplication = false
        }
        if currentItem?.itemID != item.itemID || currentItemStartedAt == nil {
            currentItemStartedAt = Date()
        }
        if !isSameItemAndServer {
            resetAdaptiveBufferSessionState()
        }
        currentItem = item
        activePreferences = preferences
        activeStartPosition = startPosition
        resolveClosure = resolveStream
        resolveIndexedClosure = resolveIndexedStream
        requestedServerIndex = max(0, initialServerIndex)
        activeServerIndex = max(0, initialServerIndex)
        totalServerCount = max(1, knownServerCount)
        channelPreferredAudioToken = preferredAudioLang?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased().nilIfBlank
        channelPreferredSubtitleToken = preferredSubtitleLang?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased().nilIfBlank
        didApplyInitialChannelTrackPrefs = false
        resetBufferingHelperTimer()
        cancelLiveReconnectTasks(resetTracker: true)
        resetAdaptiveBufferSessionState()
        hadPlayedFrameForCurrentItem = false
        didAttemptAudioDropRecovery = false
        isPauseRequested = false
        isShowingUnrequestedPauseBuffering = false
        isWindowSeekPending = false
        prewarmedEpisodeID = nil
        retuneCount = 0
        lastRetuneAt = nil
        headerAttempt = 0
        backupURLIndex = 0
        forceFFmpegIngest = false
        forceNativeRemoteHLSFallback = false
        forceSequentialOrigin = false
        usedNativeRemoteHLS = false
        errorMessage = nil
        errorKind = nil
        hasFirstFrame = false
        sourceVideoWidth = 0
        sourceVideoHeight = 0
        sourceFrameRate = nil
        sourceVideoBitrate = 0
        sourceVideoCodec = ""
        sourceVideoScan = .unknown
        activeDeinterlace = nil
        activeUpscaleStatus = nil
        isUpscaleActive = false
        rebufferProgress = nil
        playbackRate = 1.0
        audioTracks = []
        subtitleTracks = []
        selectedAudioTrackID = nil
        selectedSubtitleTrackID = nil
        selectedSecondarySubtitleTrackID = nil
        secondarySubtitleCues = []
        nativeLegibleTexts = []
        nativeLegibleBridge.clearCurrentTexts()
        subtitleDelaySeconds = 0
        engine.setSoftwareSubtitleDelay(0)
        loadedExternalSubtitleName = nil
        subtitleTranslator.resetForNewItem()
        activeSubtitleTranslationPreferences = preferences.subtitleTranslation
        activeSubtitleStripSDH = preferences.subtitleStyle.stripSDHAnnotations
        if preferences.subtitleTranslation.isEnabled {
            refreshSubtitleTranslation(
                preferences: preferences.subtitleTranslation,
                stripSDH: preferences.subtitleStyle.stripSDHAnnotations
            )
        }
        liveTelemetry = nil
        bitrateHistoryMbps = []
        pictureCropMode = .off
        detectedAutoCropRect = nil
        isDetectingAutoCrop = false
        engine.setFillPictureArea(nil)
        snapshotNotice = nil
        lastReportedVerifiedKey = nil
        recordingNotice = nil
        upNextCountdownDismissed = false
        isNightModeEnabled = preferences.enableLoudnessNormalization
        liveClarityMode = preferences.liveClarityMode
        customVideoEnhancerOverride = preferences.customVideoEnhancerOverride
        videoEnhancer = preferences.customVideoEnhancerOverride
            ? preferences.videoEnhancer
            : .preset(for: preferences.liveClarityMode)
        upscaleCompareMode = .off
        pictureCalibration = initialPictureCalibration.clamped()
        isUpscalingEnabled = (preferences.liveClarityMode != .nativeBypass)
        syncUpscaleLiveTuning()

        if case .episode = item {
            episodeSiblings = episodeQueue
            activeSeriesForQueue = seriesForQueue
        } else {
            episodeSiblings = []
            activeSeriesForQueue = nil
        }

        onLiveActivityChanged?(item)
        await resolveAndLoad(reuseResolvedStream: false)
        startProgressTimer()
    }

    func retryCurrentItem() async {
        guard currentItem != nil else { return }
        cancelLiveReconnectTasks(resetTracker: true)
        resetAdaptiveBufferSessionState()
        hadPlayedFrameForCurrentItem = false
        isPauseRequested = false
        isShowingUnrequestedPauseBuffering = false
        isWindowSeekPending = false
        retuneCount = 0
        headerAttempt = 0
        backupURLIndex = 0
        forceFFmpegIngest = false
        forceNativeRemoteHLSFallback = false
        forceSequentialOrigin = false
        usedNativeRemoteHLS = false
        errorMessage = nil
        errorKind = nil
        await resolveAndLoad(reuseResolvedStream: false)
    }

    func selectStreamServer(index: Int, customOSD: String? = nil) {
        guard currentItem?.isLive == true else { return }
        let count = max(1, totalServerCount)
        let normalized = ((index % count) + count) % count
        cancelLiveReconnectTasks(resetTracker: true)
        resetAdaptiveBufferSessionState()
        hadPlayedFrameForCurrentItem = false
        retuneCount = 0
        requestedServerIndex = normalized
        activeServerIndex = normalized
        headerAttempt = 0
        backupURLIndex = 0
        forceFFmpegIngest = false
        forceNativeRemoteHLSFallback = false
        errorMessage = nil
        errorKind = nil
        hasFirstFrame = false
        flashOSD(
            symbol: "server.rack",
            title: customOSD ?? "Server \(normalized + 1) of \(count)",
            subtitle: currentItem?.title
        )
        Task { @MainActor [weak self] in
            guard let self else { return }
            if self.currentItem?.isRadio == false, !self.pip.isPiPActive {
                self.outgoingStillView.videoGravity = self.aspectMode.videoGravity
                self.isHoldingTransitionFrame = await self.engine.holdOutgoingPicture(on: self.outgoingStillView)
            }
            await self.resolveAndLoad(reuseResolvedStream: false, validateReachability: false)
        }
    }

    func hopToNextStreamServer() {
        guard currentItem?.isLive == true else { return }
        let count = max(1, totalServerCount)
        guard count > 1 else {
            flashOSD(symbol: "server.rack", title: "Single Stream Server (1/1)")
            return
        }
        let next = (activeServerIndex + 1) % count
        selectStreamServer(
            index: next,
            customOSD: "Server \(next + 1) of \(count)"
        )
    }

    func setLiveClarityMode(_ mode: PrismPreferences.LiveClarityMode, showOSD: Bool = true) {
        let previousMode = liveClarityMode
        guard previousMode != mode || customVideoEnhancerOverride || upscaleCompareMode != .off else { return }
        liveClarityMode = mode
        activePreferences.liveClarityMode = mode
        customVideoEnhancerOverride = false
        activePreferences.customVideoEnhancerOverride = false
        videoEnhancer = .preset(for: mode)
        activePreferences.videoEnhancer = videoEnhancer
        upscaleCompareMode = .off
        isUpscalingEnabled = (mode != .nativeBypass)
        forceNativeRemoteHLSFallback = false
        if showOSD {
            flashOSD(symbol: "wand.and.sparkles", title: "Upscale: \(mode.shortLabel)", subtitle: mode.displayName)
        }
        syncUpscaleLiveTuning()
        guard let item = currentItem, !item.isRadio else { return }

        if previousMode == mode {
            return
        }

        let pos = engine.clock.currentTime
        if !item.isLive && pos > 2 {
            activeStartPosition = pos
        }
        Task { @MainActor [weak self] in
            guard let self else { return }
            if self.currentItem?.isRadio == false, !self.pip.isPiPActive, self.hasFirstFrame {
                self.outgoingStillView.videoGravity = self.aspectMode.videoGravity
                self.isHoldingTransitionFrame = await self.engine.holdOutgoingPicture(on: self.outgoingStillView)
            }
            await self.resolveAndLoad(reuseResolvedStream: !item.isLive)
        }
    }

    func syncUpscaleLiveTuning() {
        let isHDR = (videoFormat != .sdr)
        guard !isHDR, !pip.isPiPActive else {
            engine.setUpscaleLiveTuning(.neutral)
            return
        }
        let isBypassMode = (liveClarityMode == .nativeBypass && !customVideoEnhancerOverride)
        if isBypassMode && upscaleCompareMode != .splitWipe {
            engine.setUpscaleLiveTuning(.neutral)
            return
        }
        let effectiveParams: PrismPreferences.VideoEnhancerParameters
        if isBypassMode {
            effectiveParams = .preset(for: .crystalPro)
        } else {
            effectiveParams = videoEnhancer
        }
        engine.setUpscaleLiveTuning(
            UpscaleLiveTuning(
                rcasStrength: Float(effectiveParams.sharpness),
                debandStrength: Float(effectiveParams.microContrast),
                compareMode: upscaleCompareMode.engineCode,
                splitFraction: Float(upscaleSplitFraction)
            )
        )
    }

    func cycleLiveClarityMode() {
        let all = PrismPreferences.LiveClarityMode.allCases
        let idx = all.firstIndex(of: liveClarityMode) ?? 0
        let next = all[(idx + 1) % all.count]
        setLiveClarityMode(next, showOSD: true)
    }

    func updateVideoEnhancer(_ params: PrismPreferences.VideoEnhancerParameters, markCustom: Bool = true) {
        videoEnhancer = params
        customVideoEnhancerOverride = markCustom
        activePreferences.videoEnhancer = params
        activePreferences.customVideoEnhancerOverride = markCustom
        if upscaleCompareMode == .originalFull {
            upscaleCompareMode = .off
        }
        syncUpscaleLiveTuning()
    }

    func resetVideoEnhancerToPreset() {
        customVideoEnhancerOverride = false
        videoEnhancer = .preset(for: liveClarityMode)
        activePreferences.customVideoEnhancerOverride = false
        activePreferences.videoEnhancer = videoEnhancer
        syncUpscaleLiveTuning()
        flashOSD(symbol: "arrow.counterclockwise", title: "Enhancer Reset", subtitle: liveClarityMode.shortLabel)
    }

    func setUpscaleCompareMode(_ mode: LiveUpscaleCompareMode, showOSD: Bool = false) {
        upscaleCompareMode = mode
        syncUpscaleLiveTuning()
        if showOSD {
            switch mode {
            case .splitWipe:
                flashOSD(symbol: "rectangle.split.2x1.fill", title: "Live A/B Split Compare", subtitle: "Bilinear Original | \(upscaleSplitBadgeLabel)")
            case .originalFull:
                flashOSD(symbol: "eye", title: "Viewing Original Source", subtitle: "Neural Upscaler & RCAS Paused")
            case .off:
                flashOSD(symbol: "wand.and.sparkles", title: "Live Upscale Active", subtitle: liveClarityMode.shortLabel)
            }
        }
    }

    func toggleUpscaleSplitCompare() {
        guard currentItem != nil, currentItem?.isRadio != true else { return }
        if upscaleCompareMode == .splitWipe {
            setUpscaleCompareMode(.off, showOSD: true)
        } else {
            // The live split-wipe overlay renders its own flanking ORIGINAL | UPSCALED 4K+ badges directly.
            setUpscaleCompareMode(.splitWipe, showOSD: false)
        }
    }

    /// Active WindowServer Metal clarity specification for `EnhancedAetherPlayerSurface`.
    /// Automatically protects HDR10/HDR10+/HLG/Dolby Vision EDR headroom and native system PiP transitions.
    var activeVideoFilterSpec: EnhancedVideoFilterSpec {
        let isHDR = (videoFormat != .sdr)
        guard !isHDR, !pip.isPiPActive else {
            return .bypass
        }
        let isBypassMode = (liveClarityMode == .nativeBypass && !customVideoEnhancerOverride)
        let hasCalibration = !pictureCalibration.isNeutral
        if isBypassMode && !hasCalibration && upscaleCompareMode != .splitWipe {
            return .bypass
        }
        let effectiveParams: PrismPreferences.VideoEnhancerParameters
        if isBypassMode && upscaleCompareMode != .splitWipe {
            effectiveParams = PrismPreferences.VideoEnhancerParameters(sharpness: 0, microContrast: 0, denoiseAndPop: 0)
        } else if isBypassMode {
            effectiveParams = .preset(for: .crystalPro)
        } else {
            effectiveParams = videoEnhancer
        }
        let engineOwnsUpscale = (activeUpscaleStatus != nil && activeUpscaleStatus?.disabledReason == nil)
        return EnhancedVideoFilterSpec(
            isEnabled: true,
            sharpness: effectiveParams.sharpness,
            microContrast: effectiveParams.microContrast,
            denoiseAndPop: effectiveParams.denoiseAndPop,
            compareMode: upscaleCompareMode,
            splitFraction: upscaleSplitFraction,
            calibration: pictureCalibration,
            engineHandlesUpscaleAndRCAS: engineOwnsUpscale
        )
    }

    func resetAdaptiveBufferSessionState() {
        recentLiveStallTimestamps = []
        activeLiveStallStartedAt = nil
        prolongedStallAdaptTask?.cancel()
        prolongedStallAdaptTask = nil
        lastAutoBufferReloadAt = nil
        lastReconnectBufferBumpAt = nil
        healthyBufferDecayTask?.cancel()
        healthyBufferDecayTask = nil
        healthyPlaybackSince = nil
    }

    private func isBufferingPhase(_ phase: PlaybackPhase) -> Bool {
        switch phase {
        case .rebuffering, .stalled:
            return true
        default:
            return false
        }
    }

    private func handleLiveAdaptiveBufferPhaseChange(from previous: PlaybackPhase, to next: PlaybackPhase) {
        guard case .channel = currentItem,
              hasFirstFrame,
              !retuneInFlight,
              !isPauseRequested,
              !isWindowSeekPending else { return }
        let wasBuffering = isBufferingPhase(previous)
        let nowBuffering = isBufferingPhase(next)

        if nowBuffering && !wasBuffering {
            activeLiveStallStartedAt = Date()
            healthyBufferDecayTask?.cancel()
            healthyBufferDecayTask = nil
            healthyPlaybackSince = nil
            prolongedStallAdaptTask?.cancel()
            let gen = loadAttemptGeneration
            prolongedStallAdaptTask = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .seconds(6))
                guard !Task.isCancelled,
                      let self,
                      self.loadAttemptGeneration == gen,
                      self.currentItem?.isLive == true,
                      self.hasFirstFrame,
                      !self.retuneInFlight,
                      self.isBufferingPhase(self.playbackPhase) else {
                    return
                }
                let elapsed = self.activeLiveStallStartedAt.map { Date().timeIntervalSince($0) } ?? 6.0
                self.activeLiveStallStartedAt = nil
                self.handleObservedLiveStall(duration: max(6.0, elapsed))
            }
        } else if !nowBuffering && wasBuffering {
            prolongedStallAdaptTask?.cancel()
            prolongedStallAdaptTask = nil
            if let started = activeLiveStallStartedAt {
                activeLiveStallStartedAt = nil
                let elapsed = Date().timeIntervalSince(started)
                if elapsed >= 0.6 {
                    handleObservedLiveStall(duration: elapsed)
                }
            }
            if next == .playing {
                armHealthyBufferDecayTimer()
            }
        }
    }

    private func armHealthyBufferDecayTimer() {
        healthyBufferDecayTask?.cancel()
        let now = Date()
        if healthyPlaybackSince == nil {
            healthyPlaybackSince = now
        }
        let gen = loadAttemptGeneration
        healthyBufferDecayTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(AdaptiveLiveBufferPolicy.healthyDecayIntervalSeconds))
            guard !Task.isCancelled,
                  let self,
                  self.loadAttemptGeneration == gen,
                  case .channel(let ch) = self.currentItem,
                  self.hasFirstFrame,
                  self.errorMessage == nil,
                  !self.isBufferingPhase(self.playbackPhase) else {
                return
            }
            let elapsed = self.healthyPlaybackSince.map { Date().timeIntervalSince($0) }
                ?? AdaptiveLiveBufferPolicy.healthyDecayIntervalSeconds
            let bitrateMbps = self.liveTelemetry?.averageBitrateMbps ?? self.liveTelemetry?.instantBitrateMbps
            let throughputMbps = self.liveTelemetry?.networkThroughputMbps
            self.onRecordLiveHealthy?(
                ch.id,
                self.activeServerIndex,
                self.resolvedStream?.url.host,
                elapsed,
                bitrateMbps,
                throughputMbps
            )
            // Passive decay only: next tune picks up the relaxed cushion with zero mid-stream disruption.
            self.healthyPlaybackSince = Date()
        }
    }

    private func handleObservedLiveStall(duration: Double) {
        guard case .channel(let ch) = currentItem,
              !retuneInFlight,
              !isResolvingStream,
              let recordResult = onRecordLiveStall?(
                  ch.id,
                  activeServerIndex,
                  resolvedStream?.url.host,
                  duration,
                  recentLiveStallTimestamps,
                  lastAutoBufferReloadAt,
                  activeLiveBuffer.cushionSeconds
              ) else {
            return
        }
        activeLiveBuffer = recordResult.settings
        recentLiveStallTimestamps = recordResult.updatedTimestamps
        guard recordResult.shouldReloadNow else { return }

        lastAutoBufferReloadAt = Date()
        let updated = recordResult.settings
        let gen = loadAttemptGeneration
        flashOSD(
            symbol: "waveform.path.ecg",
            title: "Auto Buffer → \(Int(updated.cushionSeconds.rounded()))s",
            subtitle: "Adapted for this channel & server"
        )
        Task { @MainActor [weak self] in
            guard let self,
                  self.loadAttemptGeneration == gen,
                  self.currentItem?.isLive == true,
                  !self.retuneInFlight,
                  !self.isResolvingStream else {
                return
            }
            if !self.pip.isPiPActive, self.currentItem?.isRadio == false {
                self.outgoingStillView.videoGravity = self.aspectMode.videoGravity
                self.isHoldingTransitionFrame = await self.engine.holdOutgoingPicture(on: self.outgoingStillView)
            }
            do {
                try await self.engine.reloadAtCurrentPosition { opts in
                    opts.liveEdgeCushionSeconds = updated.cushionSeconds
                    opts.liveRebufferResumeSeconds = updated.rebufferResumeSeconds
                    opts.liveJoinProfile = updated.useFastZapJoin ? .fastZap : .standard
                    opts.liveJoinStartsImmediately = updated.startImmediatelyAtJoin
                }
            } catch {
                guard self.loadAttemptGeneration == gen else { return }
                await self.resolveAndLoad(reuseResolvedStream: false, validateReachability: false)
            }
        }
    }

    func headersForCurrentAttempt(stream: ResolvedStream) -> [String: String] {
        switch headerAttempt {
        case 0:
            return stream.headers
        case 1:
            return stream.alternateHeaders
        default:
            var vlcHeaders = stream.alternateHeaders
            vlcHeaders["User-Agent"] = StalkerIdentity.vlcStreamUserAgent
            return vlcHeaders
        }
    }

    func urlForCurrentAttempt(stream: ResolvedStream) -> URL {
        if backupURLIndex > 0, backupURLIndex <= stream.backupURLs.count {
            return stream.backupURLs[backupURLIndex - 1]
        }
        return stream.url
    }

    func resolveAndLoad(reuseResolvedStream: Bool, validateReachability: Bool = false) async {
        guard resolveIndexedClosure != nil || resolveClosure != nil else { return }
        loadAttemptGeneration &+= 1
        let attemptGen = loadAttemptGeneration
        isResolvingStream = true
        if retuneCount > 0 {
            loadingStatusText = "Reconnecting..."
        } else if backupURLIndex > 0 {
            loadingStatusText = "Trying backup stream..."
        } else if forceFFmpegIngest {
            loadingStatusText = "Switching to FFmpeg ingest..."
        } else if totalServerCount > 1 {
            loadingStatusText = "Checking Server \(requestedServerIndex + 1)/\(totalServerCount)..."
        } else {
            loadingStatusText = "Resolving stream link..."
        }
        defer { isResolvingStream = false }

        do {
            let stream: ResolvedStream
            if reuseResolvedStream, let existing = resolvedStream {
                stream = existing
            } else if let indexed = resolveIndexedClosure {
                stream = try await indexed(requestedServerIndex, validateReachability)
                resolvedStream = stream
            } else if let plain = resolveClosure {
                stream = try await plain()
                resolvedStream = stream
            } else {
                return
            }

            guard attemptGen == loadAttemptGeneration else { return }
            activeServerIndex = stream.activeSourceIndex
            requestedServerIndex = stream.activeSourceIndex
            totalServerCount = max(totalServerCount, stream.totalSources)

            if case .channel(let ch) = currentItem {
                activeLiveBuffer = resolveAdaptiveLiveBuffer?(ch.id, activeServerIndex, stream.url.host)
                    ?? AdaptiveLiveBufferPolicy.defaultSettings
            }

            let targetURL = urlForCurrentAttempt(stream: stream)
            loadingStatusText = totalServerCount > 1
                ? "Connecting (Server \(activeServerIndex + 1)/\(totalServerCount))..."
                : "Connecting to stream..."
            let headers = headersForCurrentAttempt(stream: stream)

            var options = LoadOptions()
            options.httpHeaders = headers
            options.isLive = stream.isLive
            options.audioOnly = stream.isAudioOnly
            options.sequentialOrigin = forceSequentialOrigin || stream.requiresSequentialOrigin
            options.audioDelaySeconds = audioDelaySeconds
            options.teletextPage = teletextPage
            options.recognizesBitmapSubtitleText = activePreferences.enableBitmapSubtitleOCR

            let clarityActive = !stream.isAudioOnly
                && liveClarityMode != .nativeBypass
                && !forceNativeRemoteHLSFallback
            if clarityActive {
                options.upscalesLowResolutionVideo = true
                options.upscalesFullHDVideo = (liveClarityMode == .crystalPro || liveClarityMode == .balanced)
                switch liveClarityMode {
                case .crystalPro:
                    // Native Y-plane neural 2x super-resolution (FSRCNNX_x2_8-0-4-1) + Lanczos chroma;
                    // fallback EWA Lanczos Sharp keeps 1080p->4K smooth if FSRCNNX ever overruns budget.
                    options.upscaleScaler = .fsrcnnx
                    options.ewaLanczos = EWALanczosSettings(
                        filter: .ewaLanczosSharp,
                        antiringing: 0.75,
                        sigmoid: false
                    )
                case .balanced:
                    // Cinema EWA: VT Neural 2x on SD, EWA Lanczos Sharp + Sigmoid on 720p/1080p (capped to 4K).
                    options.upscaleScaler = .automatic
                    options.ewaLanczos = EWALanczosSettings(
                        filter: .ewaLanczosSharp,
                        antiringing: 0.75,
                        sigmoid: true
                    )
                case .animeLineArt:
                    options.upscaleScaler = .lineArt
                    options.ewaLanczos = nil
                case .nativeBypass:
                    options.upscaleScaler = .automatic
                    options.ewaLanczos = nil
                }
                options.deinterlaceMode = .auto
                options.deinterlaceFieldRate = .field
                options.deinterlaceDecomb = false
                options.softwarePathHardwareDecode = true
                syncUpscaleLiveTuning()
            } else {
                options.upscalesLowResolutionVideo = false
                options.upscalesFullHDVideo = false
                options.ewaLanczos = nil
                syncUpscaleLiveTuning()
            }

            let shaping = currentAudioShaping
            options.audioShaping = shaping
            if stream.isAudioOnly && isNightModeEnabled {
                options.normalizationGainDB = 4.0
            }
            if let declared = stream.declaredDurationSeconds, declared > 0 {
                options.declaredDurationSeconds = declared
            }
            if !stream.externalSubtitles.isEmpty {
                options.externalSubtitles = stream.externalSubtitles.map { sub in
                    ExternalSubtitleTrack(url: sub.url, name: sub.label, language: sub.language)
                }
            }

            // Keep nativeRemoteHLS off by default for Live TV (AVPlayer plays some IPTV HLS channels
            // as audio-only, whereas AetherEngine's ingest decodes them). Automatic fallback in
            // attemptAutomaticRecovery promotes to nativeRemoteHLS only when ingest explicitly refuses.
            // For VOD/Catch-Up .m3u8 playlists, keep native HLS unless FFmpeg ingest or DSP shaping is required.
            let isM3U8 = targetURL.pathExtension.lowercased() == "m3u8"
            let shouldUseNativeHLS: Bool
            if forceNativeRemoteHLSFallback && isM3U8 && !stream.isAudioOnly {
                shouldUseNativeHLS = true
            } else if stream.isLive {
                shouldUseNativeHLS = false
            } else {
                let needsVODEnginePipeline = forceFFmpegIngest || shaping.isActive
                shouldUseNativeHLS = !needsVODEnginePipeline && !stream.isAudioOnly && isM3U8
            }
            usedNativeRemoteHLS = shouldUseNativeHLS
            if shouldUseNativeHLS {
                options.nativeRemoteHLS = true
            }

            if stream.isLive {
                options.liveEdgeCushionSeconds = activeLiveBuffer.cushionSeconds
                options.liveRebufferResumeSeconds = activeLiveBuffer.rebufferResumeSeconds
                options.liveJoinProfile = activeLiveBuffer.useFastZapJoin ? .fastZap : .standard
                options.liveJoinStartsImmediately = activeLiveBuffer.startImmediatelyAtJoin
                options.nativeRemoteHLSReadinessBudgetSeconds = 10.0
                options.hostRetriesExhaustedLiveReplay = true
                if isM3U8 {
                    // Single-connection IPTV origins can kick parallel HLS segment prefetchers (403/509),
                    // and waiting one extra segment avoids the immediate ~2s post-start rebuffer on .fastZap.
                    options.maxConcurrentSourceRequests = 1
                    options.liveStartupGraceSeconds = 1.0
                }
                if activePreferences.liveDVRWindowSeconds > 0 {
                    options.dvrWindowSeconds = Double(activePreferences.liveDVRWindowSeconds)
                    options.liveDVRByteBudget = 2 << 30
                }
            } else {
                if activePreferences.vodForwardBufferSegments > 0 {
                    options.forwardBufferSegments = activePreferences.vodForwardBufferSegments
                }
                // Cap VOD tmp/ session cache at 512 MiB unless a larger forward buffer was requested.
                options.sessionCacheByteBudget = activePreferences.vodForwardBufferSegments > 40 ? nil : (512 << 20)
            }

            switch activePreferences.untaggedVideoColor {
            case .standard: options.untaggedVideoColor = .standard
            case .hdr10: options.untaggedVideoColor = .hdr10
            case .hlg: options.untaggedVideoColor = .hlg
            }
            switch activePreferences.dolbyVisionMode {
            case .automatic: options.dolbyVisionHandling = .automatic
            case .baseLayerOnlyForProfile7: options.dolbyVisionHandling = .baseLayerOnlyForProfile7
            case .baseLayerOnly: options.dolbyVisionHandling = .baseLayerOnly
            }
            switch activePreferences.audioBridgePreference {
            case .surroundCompat: options.audioBridgeMode = .surroundCompat
            case .lossless: options.audioBridgeMode = .lossless
            }
            if let probeSize = activePreferences.streamProbeProfile.probesizeBytes {
                options.probesize = probeSize
            }
            if let analyzeDuration = activePreferences.streamProbeProfile.maxAnalyzeDurationMicroseconds {
                options.maxAnalyzeDuration = analyzeDuration
            }

            updateRegisteredLogSecrets(url: targetURL, headers: headers)
            if trackCarry.audio != nil || trackCarry.subtitle != nil {
                pendingCarriedTrackApplication = true
            }
            if let audioLang = channelPreferredAudioToken ?? activePreferences.preferredAudioLanguage.nilIfBlank {
                options.preferredAudioLanguages = [audioLang]
            }
            if channelPreferredSubtitleToken == "off" {
                options.preferredSubtitleLanguages = []
            } else if let subLang = channelPreferredSubtitleToken ?? activePreferences.preferredSubtitleLanguage.nilIfBlank {
                options.preferredSubtitleLanguages = [subLang]
            }

            startBufferingHelperTimerIfNeeded()
            isPauseRequested = false
            isShowingUnrequestedPauseBuffering = false
            isWindowSeekPending = false

            let watchdogTimeout = StartupWatchdogPolicy.timeoutSeconds(
                isLive: stream.isLive,
                usesFastZap: options.liveJoinProfile == .fastZap
            )
            startupWatchdogTask?.cancel()
            startupWatchdogTask = StartupWatchdogPolicy.start(
                timeout: watchdogTimeout,
                pollIntervalSeconds: 1.0,
                progress: { [weak self] in
                    await MainActor.run {
                        Int64(self?.engine.startupProgress?.completed ?? 0)
                    }
                },
                hasStarted: { [weak self] in
                    await MainActor.run {
                        guard let self else { return true }
                        return self.loadAttemptGeneration != attemptGen || self.hasFirstFrame
                    }
                },
                onTimeout: { [weak self] lastCheckpoint in
                    await MainActor.run {
                        self?.handleStartupWatchdogTimeout(
                            generation: attemptGen,
                            isLive: stream.isLive,
                            lastCheckpoint: lastCheckpoint
                        )
                    }
                }
            )

            let resumePos = stream.isLive ? nil : (activeStartPosition > 5 ? activeStartPosition : nil)
            if let resumePos {
                try await engine.load(url: targetURL, startPosition: resumePos, options: options)
            } else {
                try await engine.load(url: targetURL, options: options)
            }

            guard attemptGen == loadAttemptGeneration else { return }
            engine.volume = isMuted ? 0 : PlayerVolumeCurve.sliderToGain(volume)
            engine.videoGravity = aspectMode.videoGravity
            if let fixedRect = pictureCropMode.fixedRect {
                engine.setFillPictureArea(fixedRect, scaling: .cover)
            } else if pictureCropMode == .autoDetect, let detected = detectedAutoCropRect {
                engine.setFillPictureArea(detected, scaling: .cover)
            } else {
                engine.setFillPictureArea(nil)
            }
            updateNowPlayingMetadata()
            refreshTrackLists()
        } catch is CancellationError {
            // Superseded by a newer load or stop — not an error.
            return
        } catch {
            guard attemptGen == loadAttemptGeneration else { return }
            if await attemptAutomaticRecovery(errorMessage: error.localizedDescription) {
                return
            }
            if isHoldingTransitionFrame {
                engine.releaseOutgoingPicture()
                isHoldingTransitionFrame = false
            }
            errorMessage = formattedPlaybackError(rawMessage: error.localizedDescription)
        }
    }

    func formattedPlaybackError(rawMessage: String) -> String {
        let isLive = currentItem?.isLive ?? false
        let exhausted = isLive
            && liveReconnectTracker.consecutiveAttempts >= liveReconnectTracker.maxConsecutiveAttempts
        return LiveReconnectPolicy.friendlyErrorMessage(
            errorKindRawValue: engine.errorInfo?.kind.rawValue,
            ffmpegErrorCode: engine.errorInfo?.ffmpegErrorCode,
            rawMessage: rawMessage,
            isLive: isLive,
            exhaustedRetries: exhausted
        )
    }

    func cancelLiveReconnectTasks(resetTracker: Bool) {
        liveReconnectTask?.cancel()
        liveReconnectTask = nil
        inSessionLiveRecoveryTask?.cancel()
        inSessionLiveRecoveryTask = nil
        liveSourceRecoveryIsChecking = false
        cancelUnrequestedLivePauseRecovery()
        startupWatchdogTask?.cancel()
        startupWatchdogTask = nil
        healthyPlaybackResetTask?.cancel()
        healthyPlaybackResetTask = nil
        retuneInFlight = false
        if resetTracker {
            liveReconnectTracker.reset()
            liveSourceRecoveryBudget.reset()
        }
    }

    func recoverUnrequestedLivePause() {
        isShowingUnrequestedPauseBuffering = true
        guard unrequestedPauseTask == nil else { return }
        onPlaybackDiagnostic?(
            "unrequested_live_pause",
            "Live channel paused without user request; re-asserting play()"
        )
        engine.play()
        let gen = loadAttemptGeneration
        unrequestedPauseTask = Task { @MainActor [weak self] in
            let deadline = Date().addingTimeInterval(LivePauseRecoveryPolicy.escalationWindowSeconds)
            while Date() < deadline {
                try? await Task.sleep(for: .seconds(LivePauseRecoveryPolicy.reassertIntervalSeconds))
                guard let self, !Task.isCancelled, gen == self.loadAttemptGeneration else { return }
                guard !self.isPauseRequested else {
                    self.cancelUnrequestedLivePauseRecovery()
                    self.isShowingUnrequestedPauseBuffering = false
                    return
                }
                guard self.playbackPhase == .paused else { continue }
                self.engine.play()
            }
            guard let self, !Task.isCancelled, gen == self.loadAttemptGeneration else { return }
            self.unrequestedPauseTask = nil
            self.isShowingUnrequestedPauseBuffering = false
            guard !self.isPauseRequested, self.playbackPhase == .paused else { return }
            self.onPlaybackDiagnostic?(
                "unrequested_live_pause_escalate",
                "Live channel stayed paused for \(Int(LivePauseRecoveryPolicy.escalationWindowSeconds))s; reconnecting"
            )
            _ = self.scheduleLiveReconnect(
                isRateLimited: false,
                allowHeaderRotation: false,
                shouldAdaptBuffer: true
            )
        }
    }

    func cancelUnrequestedLivePauseRecovery() {
        unrequestedPauseTask?.cancel()
        unrequestedPauseTask = nil
    }

    private func handleStartupWatchdogTimeout(generation: UInt64, isLive: Bool, lastCheckpoint: Int64) {
        guard generation == loadAttemptGeneration, !hasFirstFrame, errorMessage == nil else { return }
        startupWatchdogTask = nil
        onPlaybackDiagnostic?(
            "startup_watchdog_timeout",
            "Startup stalled at checkpoint \(lastCheckpoint) (isLive=\(isLive))"
        )
        if isLive {
            if !scheduleLiveReconnect(
                isRateLimited: false,
                allowHeaderRotation: true,
                shouldAdaptBuffer: false
            ) {
                errorMessage = formattedPlaybackError(rawMessage: "Live stream timed out while starting.")
            }
        } else {
            errorMessage = formattedPlaybackError(rawMessage: "Stream timed out while starting. Press Retry.")
        }
    }

    func armHealthyPlaybackReconnectReset() {
        liveReconnectTracker.markHealthyPlaybackStarted()
        healthyPlaybackResetTask?.cancel()
        let gen = loadAttemptGeneration
        let resetInterval = liveReconnectTracker.healthyResetInterval
        healthyPlaybackResetTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(resetInterval))
            guard !Task.isCancelled,
                  let self,
                  self.loadAttemptGeneration == gen,
                  self.hasFirstFrame,
                  self.errorMessage == nil else {
                return
            }
            if self.liveReconnectTracker.resetIfSustainedHealthy() {
                self.retuneCount = 0
                self.liveSourceRecoveryBudget.reset()
                self.didAttemptAudioDropRecovery = false
            }
        }
    }

    @discardableResult
    func scheduleLiveReconnect(
        isRateLimited: Bool,
        allowHeaderRotation: Bool,
        shouldAdaptBuffer: Bool = true
    ) -> Bool {
        guard let item = currentItem, item.isLive else { return false }
        if retuneInFlight {
            return true
        }

        let decision = liveReconnectTracker.nextDecision(
            now: Date(),
            isRateLimited: isRateLimited
        )
        switch decision {
        case .exhausted:
            return false
        case .reconnect(let attempt, let delay):
            retuneInFlight = true
            retuneCount = attempt
            lastRetuneAt = Date()
            errorMessage = nil
            errorKind = nil
            healthyPlaybackResetTask?.cancel()
            healthyPlaybackResetTask = nil
            let now = Date()
            let reconnectCooldownClear = lastReconnectBufferBumpAt.map {
                now.timeIntervalSince($0) >= AdaptiveLiveBufferPolicy.reconnectStepUpCooldownSeconds
            } ?? true
            if shouldAdaptBuffer && hadPlayedFrameForCurrentItem && !isRateLimited && reconnectCooldownClear,
               case .channel(let ch) = item,
               let updated = onRecordLiveReconnect?(
                   ch.id,
                   activeServerIndex,
                   resolvedStream?.url.host,
                   activeLiveBuffer.cushionSeconds
               ) {
                lastReconnectBufferBumpAt = now
                activeLiveBuffer = updated
            }

            if allowHeaderRotation
                && attempt >= 2
                && activePreferences.autoRetryAlternateUserAgent
                && headerAttempt < 2 {
                headerAttempt += 1
            }

            loadingStatusText = attempt == 1
                ? "Reconnecting..."
                : "Reconnecting (attempt \(attempt)/\(liveReconnectTracker.maxConsecutiveAttempts))..."
            if attempt >= 2 {
                flashOSD(
                    symbol: "arrow.triangle.2.circlepath",
                    title: "Reconnecting Live Stream",
                    subtitle: "Attempt \(attempt) of \(liveReconnectTracker.maxConsecutiveAttempts)"
                )
            }

            let gen = loadAttemptGeneration
            let isRadio = item.isRadio
            let diagSummary = latestEngineDiagnosticSummary(
                fallback: engine.errorInfo?.message ?? "Live stream drop"
            )
            onPlaybackDiagnostic?(
                "live_reconnect_\(attempt)",
                "Attempt \(attempt)/\(liveReconnectTracker.maxConsecutiveAttempts) (delay \(TelemetryFormatting.seconds(delay))): \(diagSummary)"
            )
            liveReconnectTask?.cancel()
            liveReconnectTask = Task { @MainActor [weak self] in
                guard let self else { return }
                if self.hasFirstFrame, !self.isHoldingTransitionFrame, !isRadio, !self.pip.isPiPActive {
                    self.outgoingStillView.videoGravity = self.aspectMode.videoGravity
                    self.isHoldingTransitionFrame = await self.engine.holdOutgoingPicture(on: self.outgoingStillView)
                }
                self.hasFirstFrame = false
                if delay > 0 {
                    try? await Task.sleep(for: .seconds(delay))
                }
                guard !Task.isCancelled, gen == self.loadAttemptGeneration else {
                    self.retuneInFlight = false
                    return
                }
                self.liveReconnectTask = nil
                self.retuneInFlight = false
                await self.resolveAndLoad(reuseResolvedStream: false, validateReachability: false)
            }
            return true
        }
    }

    func attemptAutomaticRecovery(errorMessage rawMessage: String) async -> Bool {
        let kind = engine.errorInfo?.kind
        let ffmpegCode = engine.errorInfo?.ffmpegErrorCode
        let isLive = currentItem?.isLive ?? resolvedStream?.isLive ?? false

        if let stream = resolvedStream {
            // 1. IPTV catch-up/archive origin lies about HTTP byte ranges -> reload sequentialOrigin.
            if kind == .sourceFabricatesRanges && !forceSequentialOrigin {
                forceSequentialOrigin = true
                await resolveAndLoad(reuseResolvedStream: !stream.isLive, validateReachability: false)
                return true
            }

            // 2a. Bidirectional fallback: engine ingest refused (demuxed live audio / DV P5 / SAMPLE-AES) -> native HLS.
            let isM3U8 = urlForCurrentAttempt(stream: stream).pathExtension.lowercased() == "m3u8"
            if !usedNativeRemoteHLS
                && isM3U8
                && !forceNativeRemoteHLSFallback
                && (kind == .demuxedAudioLiveUnsupported
                    || kind == .dolbyVisionRequiresHardware
                    || kind == .customSourceProbeFailed) {
                forceNativeRemoteHLSFallback = true
                await resolveAndLoad(reuseResolvedStream: !stream.isLive, validateReachability: false)
                return true
            }

            // 2b. Native remote HLS rejected by AVFoundation (custom UA, MP2/AC-3 in TS, self-signed TLS) -> FFmpeg ingest.
            if usedNativeRemoteHLS && !forceFFmpegIngest {
                forceFFmpegIngest = true
                forceNativeRemoteHLSFallback = false
                await resolveAndLoad(reuseResolvedStream: !stream.isLive, validateReachability: false)
                return true
            }
        }

        // 3. Universal live stream drop / token expiry / HLS stall / Demuxer read failed (-1) recovery:
        // silently fetch a fresh link on the exact same channel & server with bounded backoff.
        if LiveReconnectPolicy.isRecoverableLiveError(
            errorKindRawValue: kind?.rawValue,
            ffmpegErrorCode: ffmpegCode,
            message: rawMessage,
            isLive: isLive,
            hasPlayedFirstFrame: hadPlayedFrameForCurrentItem
        ) {
            let isAuthOrRateRefusal = kind == .sourceRateLimited || kind == .sourceRefused
            if scheduleLiveReconnect(
                isRateLimited: isAuthOrRateRefusal,
                allowHeaderRotation: kind == .sourceRefused,
                shouldAdaptBuffer: !isAuthOrRateRefusal
            ) {
                return true
            }
        }

        guard let stream = resolvedStream else { return false }

        // 4. Non-live source refused / HTTP 401/403/404 -> cycle alternate header profiles (Lavf / MAG / VLC).
        // For HTTP 404, try 1 alternate header (MAG STB User-Agent) before immediately failing over to backupURLs.
        let isHTTP404 = engine.errorInfo?.underlyingCode == 404
            || rawMessage.localizedCaseInsensitiveContains("HTTP 404")
        let looksAuthRefusal = kind == .sourceRefused
            || rawMessage.localizedCaseInsensitiveContains("permission")
            || rawMessage.localizedCaseInsensitiveContains("permitted")
            || rawMessage.localizedCaseInsensitiveContains("403")
            || rawMessage.localizedCaseInsensitiveContains("401")
            || isHTTP404
        let maxHeaderAttempts = isHTTP404 ? 1 : 2
        if !isLive && activePreferences.autoRetryAlternateUserAgent && looksAuthRefusal && headerAttempt < maxHeaderAttempts {
            headerAttempt += 1
            let shouldReuseStream = isHTTP404 && !LiveReconnectPolicy.hasEphemeralTokenQuery(urlForCurrentAttempt(stream: stream))
            await resolveAndLoad(reuseResolvedStream: shouldReuseStream, validateReachability: false)
            return true
        }

        // 5. Backup stream failover (direct backupURLs for non-live VOD/episode items only).
        if !isLive && backupURLIndex < stream.backupURLs.count {
            backupURLIndex += 1
            headerAttempt = 0
            forceFFmpegIngest = false
            forceNativeRemoteHLSFallback = false
            await resolveAndLoad(reuseResolvedStream: true, validateReachability: false)
            return true
        }

        // Never auto-switch servers or sibling channels — stay on the user's chosen channel and
        // let them manually pick another server (H / SRV) or sibling if desired.
        return false
    }

    func handleEngineError(message: String) {
        let gen = loadAttemptGeneration
        Task { @MainActor [weak self] in
            guard let self, gen == self.loadAttemptGeneration else { return }
            if await self.attemptAutomaticRecovery(errorMessage: message) {
                return
            }
            guard gen == self.loadAttemptGeneration else { return }
            if self.isHoldingTransitionFrame {
                self.engine.releaseOutgoingPicture()
                self.isHoldingTransitionFrame = false
            }
            let summary = self.latestEngineDiagnosticSummary(fallback: message)
            self.onPlaybackDiagnostic?("playback_error", "\(message) | \(summary)")
            self.errorMessage = self.formattedPlaybackError(rawMessage: message)
        }
    }

    func updateRegisteredLogSecrets(url: URL?, headers: [String: String] = [:]) {
        for secret in registeredLogSecrets {
            EngineLog.unregisterSecret(secret)
        }
        registeredLogSecrets.removeAll(keepingCapacity: true)
        guard let url else { return }
        let extracted = EngineLogSecretExtractor.secrets(for: url, headers: headers)
        for secret in extracted where EngineLog.registerSecret(secret) {
            registeredLogSecrets.insert(secret)
        }
    }

    func handleLiveSourceReplayExhausted() {
        guard let item = currentItem,
              item.isLive,
              !isResolvingStream,
              !retuneInFlight else {
            return
        }
        guard hasFirstFrame, errorMessage == nil else {
            escalateLiveSourceRetune()
            return
        }
        // Absorb duplicate resets while an in-place retry is queued.
        if inSessionLiveRecoveryTask != nil, !liveSourceRecoveryIsChecking {
            return
        }
        inSessionLiveRecoveryTask?.cancel()
        guard let backoff = liveSourceRecoveryBudget.admit(at: Date()) else {
            onPlaybackDiagnostic?(
                "live_in_session_recovery_exhausted",
                "In-place recovery budget spent (\(LiveSourceRecoveryBudget.maxAttempts) attempts); escalating to retune"
            )
            escalateLiveSourceRetune()
            return
        }
        let attempt = liveSourceRecoveryBudget.attempts
        let gen = loadAttemptGeneration
        loadingStatusText = "Recovering live stream..."
        liveSourceRecoveryIsChecking = false
        inSessionLiveRecoveryTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(backoff))
            guard let self,
                  !Task.isCancelled,
                  gen == self.loadAttemptGeneration,
                  self.currentItem?.isLive == true,
                  !self.isResolvingStream,
                  !self.retuneInFlight else {
                return
            }
            guard self.engine.retryLiveSourceRecovery() else {
                self.inSessionLiveRecoveryTask = nil
                self.liveSourceRecoveryIsChecking = false
                self.escalateLiveSourceRetune()
                return
            }
            self.onPlaybackDiagnostic?(
                "live_in_session_recovery_\(attempt)",
                "Attempt \(attempt)/\(LiveSourceRecoveryBudget.maxAttempts) via retryLiveSourceRecovery (delay \(TelemetryFormatting.seconds(backoff)))"
            )
            self.liveSourceRecoveryIsChecking = true
            let positionAtRetry = self.engine.clock.currentTime
            try? await Task.sleep(for: .seconds(LiveSourceRecoveryEvaluator.checkWindowSeconds))
            guard !Task.isCancelled, gen == self.loadAttemptGeneration, self.errorMessage == nil else { return }

            var verdict = self.evaluateCurrentLiveSourceRecovery(since: positionAtRetry)
            if verdict == .refilling {
                try? await Task.sleep(for: .seconds(LiveSourceRecoveryEvaluator.refillGraceSeconds))
                guard !Task.isCancelled, gen == self.loadAttemptGeneration, self.errorMessage == nil else { return }
                verdict = self.evaluateCurrentLiveSourceRecovery(since: positionAtRetry)
            }
            self.inSessionLiveRecoveryTask = nil
            self.liveSourceRecoveryIsChecking = false
            switch verdict {
            case .recovered, .pausedByViewer:
                break
            case .refilling, .frozen:
                self.onPlaybackDiagnostic?(
                    "live_in_session_recovery_frozen",
                    "Live playhead did not advance after in-place retry; escalating to retune"
                )
                self.escalateLiveSourceRetune()
            }
        }
    }

    private func evaluateCurrentLiveSourceRecovery(since positionAtRetry: Double) -> LiveSourceRecoveryVerdict {
        let isRefilling: Bool
        switch playbackPhase {
        case .rebuffering, .loading, .seeking:
            isRefilling = true
        default:
            isRefilling = false
        }
        return LiveSourceRecoveryEvaluator.evaluate(
            isPlaying: playbackPhase == .playing,
            isRefilling: isRefilling,
            isPauseRequested: isPauseRequested,
            hasLiveWindow: engine.clock.seekableLiveRange != nil,
            positionAtRetry: positionAtRetry,
            positionNow: engine.clock.currentTime
        )
    }

    private func escalateLiveSourceRetune() {
        if !scheduleLiveReconnect(isRateLimited: false, allowHeaderRotation: false, shouldAdaptBuffer: true) {
            onPlaybackDiagnostic?(
                "live_reconnect_exhausted",
                latestEngineDiagnosticSummary(fallback: "Live stream reset repeatedly.")
            )
            errorMessage = formattedPlaybackError(rawMessage: "Live stream reset repeatedly.")
        }
    }

    func handleAudioDroppedIfNeeded() {
        guard let item = currentItem,
              item.isLive,
              hasFirstFrame,
              !isResolvingStream,
              !retuneInFlight,
              !didAttemptAudioDropRecovery,
              !audioTracks.isEmpty else {
            return
        }
        didAttemptAudioDropRecovery = true
        onPlaybackDiagnostic?(
            "audio_dropped_recovery",
            "audioDelivery reported droppedNoPipeline with \(audioTracks.count) audio track(s)"
        )
        flashOSD(
            symbol: "speaker.slash",
            title: "Audio Interrupted",
            subtitle: "Recovering audio pipeline..."
        )
        if usedNativeRemoteHLS && !forceFFmpegIngest {
            forceFFmpegIngest = true
            forceNativeRemoteHLSFallback = false
            let gen = loadAttemptGeneration
            Task { @MainActor [weak self] in
                guard let self, gen == self.loadAttemptGeneration else { return }
                await self.resolveAndLoad(reuseResolvedStream: false, validateReachability: false)
            }
        } else {
            _ = scheduleLiveReconnect(
                isRateLimited: false,
                allowHeaderRotation: false,
                shouldAdaptBuffer: false
            )
        }
    }

    func handleLiveSourceReset() {
        guard let item = currentItem,
              item.isLive,
              !isResolvingStream,
              !retuneInFlight else {
            return
        }
        if hasFirstFrame && errorMessage == nil {
            handleLiveSourceReplayExhausted()
            return
        }
        escalateLiveSourceRetune()
    }

}
