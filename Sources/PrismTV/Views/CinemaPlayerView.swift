import AetherEngine
import AppKit
import PrismTVCore
import StalkerKit
import SwiftUI
import Translation
import UniformTypeIdentifiers

// MARK: - Main Flagship CinemaPlayerView (Geometry-Locked & 3-Tier Responsive)

struct CinemaPlayerView: View {
    @Environment(\.accessibilityReduceMotion) var reduceMotion
    @Bindable var app: AppModel
    let isEmbedded: Bool
    var ownsVideoSurface: Bool = true
    var isDeckExpanded: Bool = false
    var onToggleDeck: (() -> Void)? = nil

    @State private var showHUD: Bool = true
    @State private var hudHideTask: Task<Void, Never>?
    @State private var isHoveringTopChrome: Bool = false
    @State private var isHoveringCenterChrome: Bool = false
    @State private var isHoveringBottomChrome: Bool = false
    @State private var isHoveringPanel: Bool = false
    @State private var isInteractingWithScrubber: Bool = false
    @State private var isHoveringVolumeCluster: Bool = false
    @State private var isTrackingMenu: Bool = false
    @State private var lastHoverPoint: CGPoint? = nil
    @State private var lastWakeTime: Date = .distantPast
    @State private var measuredTopBarHeight: CGFloat = 0
    @State private var measuredBottomBarHeight: CGFloat = 0
    @State private var scrubberPreviewExtraHeight: CGFloat = 0
    @State var splitHandleCursorPushed: Bool = false

    var player: PlayerController { app.player }

    private var hasAnyFloatingPanelOpen: Bool {
        player.showTuningPopover
            || player.showUpscalePopover
            || player.showSubtitleStudio
            || player.showChannelDrawer
            || player.showStatsOverlay
            || player.showShortcutsOverlay
    }

    private var isHoveringAnyChrome: Bool {
        isHoveringTopChrome || isHoveringCenterChrome || isHoveringBottomChrome || isHoveringPanel || isInteractingWithScrubber
    }

    private var activeChannelEPG: StalkerEPGProgram? {
        if case .channel(let ch) = player.currentItem {
            return app.currentProgram(for: ch.id)
                ?? app.upcomingProgramsWithSiblingFallback(for: ch, limit: 1).first(where: { $0.isLive() })
        }
        return nil
    }

    private var nextChannelEPG: StalkerEPGProgram? {
        if case .channel(let ch) = player.currentItem {
            let upcoming = app.upcomingProgramsWithSiblingFallback(for: ch, limit: 2)
            return upcoming.first(where: { !$0.isLive() })
        }
        return nil
    }

    private var isCurrentFavorite: Bool {
        guard let item = player.currentItem else { return false }
        switch item {
        case .channel(let ch): return app.isFavorite(kind: ch.isRadio ? .radio : .liveTV, itemID: ch.id)
        case .catchup(_, let ch): return app.isFavorite(kind: ch.isRadio ? .radio : .liveTV, itemID: ch.id)
        case .movie(let vod): return app.isFavorite(kind: vod.sourceKind, itemID: vod.id)
        case .episode(_, let series): return app.isFavorite(kind: series.sourceKind, itemID: series.id)
        }
    }

    var hudVisible: Bool {
        showHUD
            || isHoveringAnyChrome
            || isTrackingMenu
            || !player.isPlaying
            || player.errorMessage != nil
            || player.currentItem?.isRadio == true
            || player.showTuningPopover
            || player.showUpscalePopover
            || player.showSubtitleStudio
            || player.upscaleCompareMode == .splitWipe
            || player.showChannelDrawer
            || player.isRoutePickerPresenting
    }

    var body: some View {
        GeometryReader { geo in
            let stageSize = CGSize(width: max(geo.size.width, 1), height: max(geo.size.height, 1))
            let safeLayout = CinemaStageSafeLayout(
                stageSize: stageSize,
                isEmbedded: isEmbedded,
                isNativeFullscreen: player.isNativeWindowFullscreen,
                hudVisible: hudVisible
            )

            baseCanvas(stageSize: stageSize, tier: safeLayout.tier)
                .frame(width: stageSize.width, height: stageSize.height)
                .clipped()
                .overlay {
                    overlayStack(safeLayout: safeLayout)
                        .frame(width: stageSize.width, height: stageSize.height)
                        .clipped()
                }
                .overlay(alignment: .bottomTrailing) {
                    if let item = player.currentItem,
                       !item.isRadio && ownsVideoSurface && !item.isLive && !player.mediaChapters.isEmpty && player.errorMessage == nil {
                        SkipIntroOverlayPill(
                            clock: player.engine.clock,
                            chapters: player.mediaChapters
                        ) { target in
                            player.seek(to: target)
                            wakeHUD()
                        }
                        .padding(.trailing, safeLayout.horizontalPadding)
                        .padding(.bottom, hudVisible ? measuredBottomBarHeight + safeLayout.bottomBarBottomInset + 16 : 28)
                    }
                }
        }
        .background(Color.black)
        .environment(\.colorScheme, .dark)
        .onContinuousHover { phase in
            switch phase {
            case .active(let location):
                handlePointerHover(at: location)
            case .ended:
                guard !isTrackingMenu else { return }
                isHoveringTopChrome = false
                isHoveringCenterChrome = false
                isHoveringBottomChrome = false
                isHoveringPanel = false
                isHoveringVolumeCluster = false
                lastHoverPoint = nil
                scheduleHUDHide(after: 0.45)
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSMenu.didBeginTrackingNotification)) { _ in
            isTrackingMenu = true
            hudHideTask?.cancel()
            showHUD = true
        }
        .onReceive(NotificationCenter.default.publisher(for: NSMenu.didEndTrackingNotification)) { _ in
            isTrackingMenu = false
            scheduleHUDHide()
        }
        .onChange(of: hasAnyFloatingPanelOpen) { _, open in
            if !open {
                isHoveringPanel = false
                scheduleHUDHide()
            }
        }
        .onChange(of: hudVisible) { _, visible in
            if !visible {
                isHoveringTopChrome = false
                isHoveringCenterChrome = false
                isHoveringBottomChrome = false
                isHoveringVolumeCluster = false
                scrubberPreviewExtraHeight = 0
            }
        }
        .onChange(of: player.currentItem?.itemID) { _, _ in
            scrubberPreviewExtraHeight = 0
        }
        .onChange(of: isHoveringAnyChrome) { _, hovering in
            if hovering {
                hudHideTask?.cancel()
                showHUD = true
            } else {
                scheduleHUDHide()
            }
        }
        .onChange(of: player.hudWakeCounter) { _, _ in
            wakeHUD()
        }
        .onChange(of: player.isPlaying) { _, playing in
            if playing {
                scheduleHUDHide()
            } else {
                hudHideTask?.cancel()
                prismAnimate(reduceMotion, .easeOut(duration: 0.16)) { showHUD = true }
            }
        }
        .onAppear {
            wakeHUD()
        }
        .onDisappear {
            hudHideTask?.cancel()
            NSCursor.setHiddenUntilMouseMoves(false)
        }
        .translationTask(
            player.subtitleTranslator.downloadConfiguration,
            action: SubtitleTranslationEngine.makeDownloadAction(for: player.subtitleTranslator)
        )
        .dropDestination(for: URL.self) { urls, _ in
            let validExts = Set(["srt", "ass", "ssa", "vtt"])
            guard let subURL = urls.first(where: { validExts.contains($0.pathExtension.lowercased()) }) else {
                return false
            }
            player.loadExternalSubtitle(url: subURL)
            player.flashOSD(symbol: "captions.bubble.fill", title: "Subtitle Loaded", subtitle: subURL.lastPathComponent)
            wakeHUD()
            return true
        }
    }

    // MARK: - Base Video / Radio / Empty Canvas (Geometry-Locked)

    @ViewBuilder
    private func baseCanvas(stageSize: CGSize, tier: CinemaChromeTier) -> some View {
        ZStack {
            Color.black

            if let item = player.currentItem {
                if item.isRadio {
                    radioVisualCanvas(item: item, stageSize: stageSize)
                } else if ownsVideoSurface {
                    videoSurfaceLayer(item: item, stageSize: stageSize)
                } else if player.externalDisplay.isActive {
                    externalDisplayPlaceholder(item: item, stageSize: stageSize)
                } else if player.pip.isFloatingPanelActive {
                    floatingPiPPlaceholder(item: item, stageSize: stageSize)
                } else {
                    // Another surface (e.g. Theatre Mode) currently owns the AetherEngine render layer.
                    Color.black
                }
            } else {
                emptyStage(stageSize: stageSize, tier: tier)
            }
        }
    }

    private func externalDisplayPlaceholder(item: NowPlayingItem, stageSize: CGSize) -> some View {
        VStack(spacing: 12) {
            Image(systemName: "display.2")
                .font(.system(size: 32, weight: .medium))
                .foregroundStyle(.cyan.opacity(0.9))
            Text("Playing on \(player.externalDisplay.activeScreenName ?? "External Display")")
                .font(.headline)
                .foregroundStyle(.white)
                .multilineTextAlignment(.center)
            Text(item.title)
                .font(.callout)
                .foregroundStyle(.white.opacity(0.72))
                .lineLimit(2)
                .multilineTextAlignment(.center)
            HStack(spacing: 8) {
                Button("Return to Mac", systemImage: "arrow.down.right.and.arrow.up.left") {
                    app.returnFromExternalDisplay()
                }
                .prismGlassButton(prominent: true)

                Button(player.isPlaying ? "Pause" : "Play", systemImage: player.isPlaying ? "pause.fill" : "play.fill") {
                    player.togglePlayPause()
                }
                .prismGlassButton()
            }
        }
        .padding(20)
        .frame(maxWidth: min(380, max(240, stageSize.width - 28)))
        .prismGlassHUD(cornerRadius: 18)
    }

    private func floatingPiPPlaceholder(item: NowPlayingItem, stageSize: CGSize) -> some View {
        VStack(spacing: 12) {
            Image(systemName: "pip.fill")
                .font(.system(size: 32, weight: .medium))
                .foregroundStyle(.white.opacity(0.78))
            Text("Playing in Floating PiP")
                .font(.headline)
                .foregroundStyle(.white)
                .multilineTextAlignment(.center)
            Text(item.title)
                .font(.callout)
                .foregroundStyle(.white.opacity(0.72))
                .lineLimit(2)
                .multilineTextAlignment(.center)
            HStack(spacing: 8) {
                Button("Dock Here", systemImage: "pip.exit") {
                    app.closeFloatingPiP(bringMainToFront: true)
                }
                .prismGlassButton(prominent: true)

                Button("Stop", systemImage: "stop.fill") {
                    player.stop()
                }
                .prismGlassButton()
            }
        }
        .padding(20)
        .frame(maxWidth: min(360, max(220, stageSize.width - 28)))
        .prismGlassHUD(cornerRadius: 18)
    }

    private func videoSurfaceLayer(item: NowPlayingItem, stageSize: CGSize) -> some View {
        ZStack {
            if let forcedRatio = player.aspectMode.forcedRatio {
                EnhancedAetherPlayerSurface(
                    engine: player.engine,
                    filterSpec: player.activeVideoFilterSpec
                )
                .aspectRatio(forcedRatio, contentMode: .fit)
                .frame(width: stageSize.width, height: stageSize.height)
                .clipped()
            } else {
                EnhancedAetherPlayerSurface(
                    engine: player.engine,
                    filterSpec: player.activeVideoFilterSpec
                )
                .frame(width: stageSize.width, height: stageSize.height)
                .clipped()
            }

            AetherStillSurface(
                stillView: player.outgoingStillView,
                videoGravity: player.aspectMode.videoGravity
            )
            .frame(width: stageSize.width, height: stageSize.height)
            .clipped()
            .allowsHitTesting(false)

            VideoStageInteractionSurface(
                onSingleClick: {
                    if player.dismissTopFloatingPanel() {
                        wakeHUD()
                        return
                    }
                    if item.isLive {
                        prismAnimate(reduceMotion, .easeInOut(duration: 0.18)) {
                            showHUD.toggle()
                        }
                        if showHUD { scheduleHUDHide() }
                    } else {
                        let willPlay = !player.isPlaying
                        player.togglePlayPause()
                        player.flashOSD(
                            symbol: willPlay ? "play.fill" : "pause.fill",
                            title: willPlay ? "Playing" : "Paused"
                        )
                        wakeHUD()
                    }
                },
                onDoubleClick: { optionHeld, win in
                    if optionHeld {
                        prismAnimate(reduceMotion, .easeInOut(duration: 0.2)) {
                            player.isTheatreMode.toggle()
                        }
                    } else {
                        player.toggleVideoFullscreen(in: win)
                    }
                    wakeHUD()
                },
                onVolumeScroll: { delta in
                    player.adjustVolume(by: delta)
                    let pct = Int((player.isMuted ? 0 : player.volume * 100).rounded())
                    player.flashOSD(
                        symbol: volumeSymbolName,
                        title: "Volume \(pct)%",
                        progress: Double(player.isMuted ? 0 : player.volume)
                    )
                },
                onSeekScroll: { step in
                    if item.isLive && player.engine.clock.seekableLiveRange == nil { return }
                    player.skip(by: step)
                    player.flashOSD(
                        symbol: step > 0 ? "goforward.5" : "gobackward.5",
                        title: step > 0 ? "+\(Int(step))s" : "\(Int(step))s"
                    )
                }
            )
            .contextMenu {
                playerContextMenu(item: item)
            }
        }
    }

    // MARK: - Stage-Bounded Overlay Stack (Zero Influence on Video Frame Size)

    @ViewBuilder
    private func overlayStack(safeLayout: CinemaStageSafeLayout) -> some View {
        let stageSize = safeLayout.stageSize
        let tier = safeLayout.tier

        ZStack {
            if let item = player.currentItem {
                // Ambient cinematic scrims for bright daylight broadcast legibility (strictly BELOW subtitles)
                if hudVisible && !item.isRadio && ownsVideoSurface {
                    VStack(spacing: 0) {
                        LinearGradient(
                            colors: [Color.black.opacity(0.62), Color.black.opacity(0.16), .clear],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                        .frame(height: min(stageSize.height * 0.34, tier == .compact ? 74 : 112))

                        Spacer(minLength: 0)

                        LinearGradient(
                            colors: [.clear, Color.black.opacity(0.22), Color.black.opacity(0.68)],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                        .frame(height: min(stageSize.height * 0.24, tier == .compact ? 72 : 96))
                    }
                    .allowsHitTesting(false)
                    .transition(.opacity)
                    .zIndex(1)
                }

                // Canvas-fitted subtitles (ABOVE ambient scrim so never dimmed, glides smoothly above control bar)
                if !item.isRadio && ownsVideoSurface {
                    let placement = subtitlePlacement(safeLayout: safeLayout)
                    SubtitleOverlayView(
                        clock: player.engine.clock,
                        primaryCues: player.subtitleCues,
                        secondaryCues: player.secondarySubtitleCues,
                        liveNativeTexts: player.nativeLegibleTexts,
                        delaySeconds: player.subtitleDelaySeconds,
                        preferOCRText: app.preferences.enableBitmapSubtitleOCR,
                        fontSize: adaptiveSubtitleFontSize(for: stageSize),
                        style: app.preferences.subtitleStyle,
                        isHDRContent: player.isHDRContent,
                        translationEnabled: app.preferences.subtitleTranslation.isEnabled,
                        translationMode: app.preferences.subtitleTranslation.displayMode,
                        translatedTexts: player.subtitleTranslator.translatedTexts,
                        bottomInset: placement.bottomInset,
                        topInset: placement.topInset,
                        respectStyleVerticalOffset: false,
                        onActiveCueTexts: { texts in
                            player.translateActiveSubtitleTexts(
                                texts,
                                preferences: app.preferences.subtitleTranslation
                            )
                        }
                    )
                    .zIndex(13)
                }

                // Centered blocking loading or buffering indicator (only when NOT holding previous frame)
                if player.isBusy && !player.hasFirstFrame && !item.isRadio && !player.isHoldingTransitionFrame && ownsVideoSurface {
                    VStack(spacing: 10) {
                        ProgressView()
                            .controlSize(tier == .compact ? .regular : .large)
                            .tint(.white)
                        Text(player.effectiveLoadingText)
                            .font(.callout.weight(.medium))
                            .foregroundStyle(.white.opacity(0.92))
                            .lineLimit(2)
                            .multilineTextAlignment(.center)
                        if player.showProlongedBufferingHelper {
                            HStack(spacing: 7) {
                                Button {
                                    Task { await player.retryCurrentItem() }
                                } label: {
                                    Label("Retry", systemImage: "arrow.clockwise")
                                        .font(.caption2.weight(.semibold))
                                        .lineLimit(1)
                                }
                                .foregroundStyle(.white)
                                .padding(.horizontal, 9)
                                .padding(.vertical, 4.5)
                                .background { Capsule().fill(Color.white.opacity(0.18)) }
                                .buttonStyle(.plain)

                                if item.isLive && player.totalServerCount > 1 {
                                    Button("Next Server") {
                                        player.hopToNextStreamServer()
                                    }
                                    .font(.caption2.weight(.semibold))
                                    .lineLimit(1)
                                    .foregroundStyle(.white)
                                    .padding(.horizontal, 9)
                                    .padding(.vertical, 4.5)
                                    .background { Capsule().fill(Color.accentColor.opacity(0.88)) }
                                    .buttonStyle(.plain)
                                }

                                Button {
                                    player.dismissBufferingHelper()
                                } label: {
                                    Image(systemName: "xmark")
                                        .font(.system(size: 9.5, weight: .bold))
                                        .foregroundStyle(.white.opacity(0.7))
                                        .frame(width: 20, height: 20)
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel("Dismiss")
                                .help("Dismiss")
                            }
                            .transition(.opacity.combined(with: .scale(scale: 0.94)))
                        }
                    }
                    .padding(.horizontal, 20)
                    .padding(.vertical, 16)
                    .fixedSize(horizontal: false, vertical: true)
                    .prismGlassHUD(cornerRadius: 16)
                    .frame(maxWidth: min(320, max(190, stageSize.width - 32)))
                    .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: player.showProlongedBufferingHelper)
                    .zIndex(12)
                } else if player.isBuffering && player.hasFirstFrame && !item.isRadio && ownsVideoSurface {
                    HStack(spacing: 8) {
                        ProgressView()
                            .controlSize(.small)
                            .tint(.white)
                        if let frac = player.rebufferProgress?.fraction {
                            let pct = Int((min(max(frac, 0), 1) * 100).rounded())
                            Text("Buffering \(pct)%")
                                .font(.caption.monospacedDigit().weight(.medium))
                                .foregroundStyle(.white.opacity(0.92))
                                .lineLimit(1)
                        } else {
                            Text("Buffering...")
                                .font(.caption.weight(.medium))
                                .foregroundStyle(.white.opacity(0.92))
                                .lineLimit(1)
                        }
                        if player.showProlongedBufferingHelper {
                            Button {
                                Task { await player.retryCurrentItem() }
                            } label: {
                                Label("Retry", systemImage: "arrow.clockwise")
                                    .font(.caption2.weight(.semibold))
                                    .lineLimit(1)
                            }
                            .foregroundStyle(.white)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3.5)
                            .background { Capsule().fill(Color.white.opacity(0.18)) }
                            .buttonStyle(.plain)

                            if item.isLive && player.totalServerCount > 1 {
                                Button("Next Server") {
                                    player.hopToNextStreamServer()
                                }
                                .font(.caption2.weight(.semibold))
                                .lineLimit(1)
                                .foregroundStyle(.white)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 3.5)
                                .background { Capsule().fill(Color.accentColor.opacity(0.88)) }
                                .buttonStyle(.plain)
                            }

                            Button {
                                player.dismissBufferingHelper()
                            } label: {
                                Image(systemName: "xmark")
                                    .font(.system(size: 9.5, weight: .bold))
                                    .foregroundStyle(.white.opacity(0.72))
                                    .frame(width: 18, height: 18)
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("Dismiss Helper")
                            .help("Dismiss Helper")
                        }
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 7)
                    .prismGlassHUD(cornerRadius: 12)
                    .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: player.showProlongedBufferingHelper)
                    .zIndex(12)
                }

                // Error overlay (clamped to stage size)
                if let errorMessage = player.errorMessage {
                    errorOverlay(item: item, message: errorMessage, stageSize: stageSize)
                        .zIndex(28)
                }

                // Unified Top-Center Notification Stack (mounted only when an alert/OSD is active)
                let hasInteractiveToast = player.upscaleCompareMode == .originalFull
                    || player.recordingNotice != nil
                    || player.snapshotNotice != nil
                if hasInteractiveToast || player.osdMessage != nil {
                    topNotificationStack(item: item, safeLayout: safeLayout)
                        .allowsHitTesting(hasInteractiveToast)
                        .zIndex(21)
                }

                // Direct Numeric Channel Tuner OSD (top-trailing)
                if !app.numericChannelBuffer.isEmpty {
                    VStack {
                        HStack {
                            Spacer()
                            numericChannelOSD
                        }
                        .padding(.top, safeLayout.popoverTopInset)
                        .padding(.trailing, safeLayout.horizontalPadding)
                        Spacer()
                    }
                    .allowsHitTesting(false)
                    .transition(.move(edge: .top).combined(with: .opacity))
                    .zIndex(22)
                }

                // Interactive 60fps Draggable Split-Screen A/B Wipe (Original Left | Upscaled 4K+ Right)
                if player.upscaleCompareMode == .splitWipe && !item.isRadio && ownsVideoSurface {
                    upscaleSplitCompareOverlay(safeLayout: safeLayout)
                        .zIndex(14)
                }

                // Floating HUD (Top Split Pills + Center Hero Transport + Bottom Liquid Glass Bar)
                if hudVisible && (ownsVideoSurface || item.isRadio) {
                    hudOverlay(item: item, safeLayout: safeLayout)
                        .transition(.opacity)
                        .zIndex(15)
                }

                // Floating "Stats for Nerds" Card (suppressed on narrow stages while right inspector is open)
                let hideStatsForNarrowPanel = stageSize.width < 700
                    && (player.showTuningPopover || player.showUpscalePopover || player.showSubtitleStudio || player.showChannelDrawer)
                if player.showStatsOverlay && !hideStatsForNarrowPanel && (ownsVideoSurface || item.isRadio) {
                    VStack {
                        HStack {
                            statsForNerdsCard(safeLayout: safeLayout)
                                .onHover { isHoveringPanel = $0 }
                            Spacer(minLength: 0)
                        }
                        .padding(.top, safeLayout.popoverTopInset)
                        .padding(.bottom, safeLayout.popoverBottomInset)
                        .padding(.leading, safeLayout.horizontalPadding)
                        Spacer(minLength: 0)
                    }
                    .transition(.move(edge: .leading).combined(with: .opacity))
                    .zIndex(23)
                }

                // Floating Dark Glass Live Upscale & Clarity Studio Card
                if player.showUpscalePopover && !item.isRadio && ownsVideoSurface {
                    VStack {
                        HStack {
                            Spacer(minLength: 0)
                            upscaleStudioCard(safeLayout: safeLayout)
                                .onHover { isHoveringPanel = $0 }
                        }
                        .padding(.top, safeLayout.popoverTopInset)
                        .padding(.bottom, safeLayout.popoverBottomInset)
                        .padding(.trailing, safeLayout.horizontalPadding)
                        Spacer(minLength: 0)
                    }
                    .transition(.move(edge: .trailing).combined(with: .opacity))
                    .zIndex(24)
                }

                // Floating Dark Glass Broadcast Tuning Card (scroll-safe & stage-clamped)
                if player.showTuningPopover && (ownsVideoSurface || item.isRadio) {
                    VStack {
                        HStack {
                            Spacer(minLength: 0)
                            broadcastTuningCard(item: item, safeLayout: safeLayout)
                                .onHover { isHoveringPanel = $0 }
                        }
                        .padding(.top, safeLayout.popoverTopInset)
                        .padding(.bottom, safeLayout.popoverBottomInset)
                        .padding(.trailing, safeLayout.horizontalPadding)
                        Spacer(minLength: 0)
                    }
                    .transition(.move(edge: .trailing).combined(with: .opacity))
                    .zIndex(24)
                }

                // Floating Liquid Glass Subtitle Studio (AI Translate | Appearance | Tracks & Sync)
                if player.showSubtitleStudio && !item.isRadio && ownsVideoSurface {
                    VStack {
                        HStack {
                            Spacer(minLength: 0)
                            SubtitleStudioPopover(
                                app: app,
                                player: player,
                                item: item,
                                safeLayout: safeLayout,
                                onOpenExternalSubtitlePanel: {
                                    openExternalSubtitlePanel()
                                },
                                onClose: {
                                    prismAnimate(reduceMotion, .easeInOut(duration: 0.14)) {
                                        player.showSubtitleStudio = false
                                    }
                                }
                            )
                            .onHover { isHoveringPanel = $0 }
                        }
                        .padding(.top, safeLayout.popoverTopInset)
                        .padding(.bottom, safeLayout.popoverBottomInset)
                        .padding(.trailing, safeLayout.horizontalPadding)
                        Spacer(minLength: 0)
                    }
                    .transition(.move(edge: .trailing).combined(with: .opacity))
                    .zIndex(24)
                }

                // Series Auto-Next Countdown Card
                if case .episode = item, ownsVideoSurface {
                    VStack {
                        Spacer()
                        HStack {
                            Spacer()
                            AutoNextEpisodeOverlay(
                                clock: player.engine.clock,
                                player: player,
                                enabled: app.preferences.autoPlayNextEpisode,
                                maxWidth: stageSize.width - safeLayout.horizontalPadding * 2
                            )
                        }
                        .padding(.trailing, safeLayout.horizontalPadding)
                        .padding(.bottom, safeLayout.popoverBottomInset)
                    }
                    .zIndex(18)
                }

                // Slide-over Quick Channel & EPG Drawer (G key) — bounded cleanly between top & bottom HUD bars
                if player.showChannelDrawer && item.isLive {
                    HStack {
                        Spacer(minLength: 0)
                        QuickChannelDrawer(
                            app: app,
                            onSelect: { ch in
                                app.playChannel(ch)
                                wakeHUD()
                            },
                            onClose: {
                                prismAnimate(reduceMotion, .spring(duration: 0.25)) {
                                    player.showChannelDrawer = false
                                }
                            },
                            drawerWidth: safeLayout.popoverWidth(preferred: 326)
                        )
                        .onHover { isHoveringPanel = $0 }
                    }
                    .padding(.top, max(0, safeLayout.popoverTopInset - 12))
                    .padding(.bottom, max(0, safeLayout.popoverBottomInset - 12))
                    .transition(.move(edge: .trailing).combined(with: .opacity))
                    .zIndex(25)
                }
            }

            // Responsive Keyboard Shortcuts Cheat Sheet (? or Cmd+/)
            if player.showShortcutsOverlay {
                ZStack {
                    Color.black.opacity(0.52)
                        .contentShape(Rectangle())
                        .onTapGesture {
                            prismAnimate(reduceMotion, .easeInOut(duration: 0.16)) {
                                player.showShortcutsOverlay = false
                            }
                        }
                    keyboardShortcutsCard(stageSize: stageSize)
                }
                .transition(.opacity)
                .zIndex(40)
            }
        }
    }

    // MARK: - Unified Top Notification Stack (Zero Pill Overlap)

    @ViewBuilder
    private func topNotificationStack(item: NowPlayingItem, safeLayout: CinemaStageSafeLayout) -> some View {
        let topPad = safeLayout.popoverTopInset
        let maxPillWidth = safeLayout.notificationMaxWidth

        VStack(spacing: 6) {
            if player.isBusy && !player.hasFirstFrame && player.isHoldingTransitionFrame && !item.isRadio {
                HStack(spacing: 8) {
                    ProgressView()
                        .controlSize(.small)
                        .tint(.white)
                    Text(player.effectiveLoadingText)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.white.opacity(0.95))
                        .lineLimit(1)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 7)
                .fixedSize(horizontal: false, vertical: true)
                .prismGlassHUD(cornerRadius: 12)
                .frame(maxWidth: maxPillWidth)
                .allowsHitTesting(false)
                .transition(.opacity)
            }

            if player.upscaleCompareMode == .originalFull && !item.isRadio {
                HStack(spacing: 8) {
                    Image(systemName: "eye")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.orange)
                    Text("Viewing Original Source")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                    Button("Resume Upscale") {
                        player.setUpscaleCompareMode(.off, showOSD: false)
                    }
                    .font(.caption2.weight(.bold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background { Capsule().fill(Color.cyan.opacity(0.75)) }
                    .buttonStyle(.plain)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 7)
                .fixedSize(horizontal: false, vertical: true)
                .prismGlassHUD(cornerRadius: 13)
                .frame(maxWidth: maxPillWidth)
                .transition(.move(edge: .top).combined(with: .opacity))
            }

            if let osd = player.osdMessage {
                osdPill(osd, maxWidth: maxPillWidth)
                    .allowsHitTesting(false)
                    .transition(.scale(scale: 0.94).combined(with: .opacity))
            }

            if let notice = player.recordingNotice {
                actionToastBanner(
                    symbol: player.lastSavedRecordingURL != nil ? "checkmark.circle.fill" : "record.circle",
                    symbolColor: player.lastSavedRecordingURL != nil ? .green : .red,
                    text: notice,
                    revealURL: player.lastSavedRecordingURL,
                    maxWidth: maxPillWidth,
                    onDismiss: { player.recordingNotice = nil }
                )
            }

            if let snapNotice = player.snapshotNotice {
                actionToastBanner(
                    symbol: "camera.viewfinder",
                    symbolColor: .green,
                    text: snapNotice,
                    revealURL: player.lastSnapshotURL,
                    maxWidth: maxPillWidth,
                    onDismiss: { player.snapshotNotice = nil }
                )
            }

            Spacer(minLength: 0)
        }
        .padding(.top, topPad)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    private func actionToastBanner(
        symbol: String,
        symbolColor: Color,
        text: String,
        revealURL: URL?,
        maxWidth: CGFloat,
        onDismiss: @escaping () -> Void
    ) -> some View {
        HStack(spacing: 8) {
            Image(systemName: symbol)
                .foregroundStyle(symbolColor)
            Text(text)
                .font(.caption.weight(.medium))
                .foregroundStyle(.white)
                .lineLimit(1)
            if let url = revealURL {
                Button("Reveal") {
                    NSWorkspace.shared.activateFileViewerSelecting([url])
                }
                .font(.caption2.weight(.semibold))
                .prismGlassButton(prominent: true)
            }
            Button("Dismiss", systemImage: "xmark", action: onDismiss)
                .labelStyle(.iconOnly)
                .buttonStyle(.plain)
                .foregroundStyle(.white.opacity(0.75))
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
        .fixedSize(horizontal: false, vertical: true)
        .prismGlassHUD(cornerRadius: 13)
        .frame(maxWidth: maxWidth)
        .transition(.move(edge: .top).combined(with: .opacity))
    }

    // MARK: - Floating Liquid Glass HUD (3-Tier Responsive, Zero Clipping, Zero Overlap)

    private func hudOverlay(item: NowPlayingItem, safeLayout: CinemaStageSafeLayout) -> some View {
        let tier = safeLayout.tier
        let hPad = safeLayout.horizontalPadding
        let showInlineDeckDuplicates = !isEmbedded || !isDeckExpanded

        return VStack(spacing: 0) {
            GlassEffectContainer(spacing: 10) {
                HStack(alignment: .center, spacing: tier == .compact ? 6 : 10) {
                    topIdentityCapsule(
                        item: item,
                        stageSize: safeLayout.stageSize,
                        tier: tier,
                        showExpandedMeta: showInlineDeckDuplicates
                    )
                    .layoutPriority(0)

                    Spacer(minLength: 4)

                    topActionCapsule(
                        item: item,
                        stageSize: safeLayout.stageSize,
                        tier: tier,
                        showDeckDuplicates: showInlineDeckDuplicates
                    )
                    .fixedSize(horizontal: true, vertical: false)
                    .layoutPriority(1)
                }
            }
            .onGeometryChange(for: CGFloat.self) { proxy in
                proxy.size.height
            } action: { newHeight in
                if newHeight > 1, abs(measuredTopBarHeight - newHeight) > 0.5 {
                    measuredTopBarHeight = newHeight
                }
            }
            .padding(.horizontal, hPad)
            .padding(.top, safeLayout.topBarTopInset)
            .onHover { isHoveringTopChrome = $0 }

            Spacer(minLength: 4)

            if tier >= .regular
                && !item.isRadio
                && ownsVideoSurface
                && !player.isBusy
                && !player.isBuffering
                && player.errorMessage == nil
                && !player.showChannelDrawer
                && !player.showStatsOverlay
                && !player.showShortcutsOverlay {
                centerLiquidGlassTransport(item: item, tier: tier)
                    .onHover { isHoveringCenterChrome = $0 }
                    .transition(.opacity.combined(with: .scale(scale: 0.94)))
            }

            Spacer(minLength: 4)

            if tier >= .regular && !item.isRadio && ownsVideoSurface {
                HStack {
                    StreamInfoChipRow(player: player)
                    Spacer(minLength: 0)
                }
                .frame(maxWidth: safeLayout.bottomControllerMaxWidth)
                .padding(.horizontal, hPad)
                .padding(.bottom, 6)
            }

            bottomFloatingController(item: item, tier: tier)
                .onGeometryChange(for: CGFloat.self) { proxy in
                    proxy.size.height
                } action: { newHeight in
                    if newHeight > 1, abs(measuredBottomBarHeight - newHeight) > 0.5 {
                        measuredBottomBarHeight = newHeight
                    }
                }
                .frame(maxWidth: safeLayout.bottomControllerMaxWidth)
                .padding(.horizontal, hPad)
                .padding(.bottom, safeLayout.bottomBarBottomInset)
                .onHover { isHoveringBottomChrome = $0 }
        }
    }

    private func topIdentityCapsule(
        item: NowPlayingItem,
        stageSize: CGSize,
        tier: CinemaChromeTier,
        showExpandedMeta: Bool
    ) -> some View {
        let badges = prioritizedBadges(for: tier, compactDeckMode: !showExpandedMeta)
        let showSubtitleLine = showExpandedMeta && stageSize.height >= 220
        let logoW: CGFloat = tier == .compact ? 24 : 30
        let logoH: CGFloat = tier == .compact ? 17 : 21
        let minPillH: CGFloat = tier == .compact ? 36 : 40

        return HStack(spacing: tier == .compact ? 7 : 9) {
            if !isEmbedded {
                Button {
                    player.exitVideoFullscreen()
                } label: {
                    Image(systemName: "chevron.left")
                }
                .cinemaHUDButton(size: tier == .compact ? 26 : 28)
                .accessibilityLabel("Exit Full Screen or Theatre")
                .help("Exit Full Screen / Theatre (Esc)")
            }

            if stageSize.width >= 400 {
                CachedArtworkView(
                    urlString: item.artworkURL,
                    fallbackText: item.title,
                    fallbackSymbol: item.isRadio ? "radio" : "tv"
                )
                .frame(width: logoW, height: logoH)
                .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
            }

            VStack(alignment: .leading, spacing: 1.5) {
                HStack(spacing: 5) {
                    Text(item.title)
                        .font(tier == .compact ? .caption.weight(.semibold) : .subheadline.weight(.semibold))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .layoutPriority(1)

                    ForEach(badges, id: \.label) { badge in
                        microBadge(badge.label, tint: badge.tint)
                    }
                }

                if showSubtitleLine {
                    if let now = activeChannelEPG {
                        HStack(spacing: 4) {
                            Text(now.title)
                                .lineLimit(1)
                                .truncationMode(.tail)
                            if tier >= .cinema, let next = nextChannelEPG {
                                Text("· Next: \(next.title)")
                                    .foregroundStyle(.white.opacity(0.58))
                                    .lineLimit(1)
                                    .truncationMode(.tail)
                            }
                        }
                        .font(.caption2)
                        .foregroundStyle(.white.opacity(0.82))
                    } else if let sub = item.subtitle {
                        Text(sub)
                            .font(.caption2)
                            .foregroundStyle(.white.opacity(0.72))
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }
                }
            }
        }
        .padding(.leading, tier == .compact ? 8 : 11)
        .padding(.trailing, tier == .compact ? 10 : 13)
        .padding(.vertical, showSubtitleLine ? 5.5 : 6)
        .frame(minHeight: minPillH)
        .prismGlassHUD(cornerRadius: tier == .compact ? 14 : 16)
        .frame(maxWidth: isEmbedded ? 340 : 520, alignment: .leading)
    }

    private func prioritizedBadges(for tier: CinemaChromeTier, compactDeckMode: Bool) -> [(label: String, tint: Color)] {
        var list: [(String, Color)] = []
        if let res = player.resolutionBadge {
            list.append((res, .white.opacity(0.22)))
        }
        if let hdr = player.videoFormatBadge {
            list.append((hdr, .purple.opacity(0.68)))
        }
        if let hfr = player.highFrameRateBadge {
            list.append((hfr, .teal.opacity(0.68)))
        }
        if !compactDeckMode, let clarity = player.clarityHUDMicroBadge {
            list.append((clarity, .blue.opacity(0.64)))
        }
        if player.pictureCropMode != .off {
            list.append(("Crop \(player.pictureCropMode.shortLabel)", .orange.opacity(0.7)))
        }
        if player.hasClosedCaptionsOrTeletext {
            list.append(("CC", .white.opacity(0.24)))
        }

        let maxCount: Int
        if compactDeckMode {
            maxCount = 1
        } else {
            switch tier {
            case .compact: maxCount = 1
            case .regular: maxCount = 2
            case .cinema: maxCount = 4
            }
        }
        return Array(list.prefix(maxCount))
    }

    private func topActionCapsule(
        item: NowPlayingItem,
        stageSize: CGSize,
        tier: CinemaChromeTier,
        showDeckDuplicates: Bool
    ) -> some View {
        let btnSize: CGFloat = tier == .compact ? 26 : 29
        let minPillH: CGFloat = tier == .compact ? 36 : 40

        return HStack(spacing: tier == .compact ? 2 : 4) {
            if item.isCatchup, let liveChannel = item.catchupChannel {
                Button {
                    app.playChannel(liveChannel)
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "dot.radiowaves.left.and.right")
                            .font(.caption2.weight(.semibold))
                        Text(tier == .compact ? "Live" : "Return to Live")
                            .font(.caption2.weight(.semibold))
                            .lineLimit(1)
                    }
                    .foregroundStyle(.white)
                    .padding(.horizontal, tier == .compact ? 7 : 9)
                    .padding(.vertical, 5)
                    .background { Capsule().fill(Color.accentColor) }
                }
                .buttonStyle(.plain)
            } else if case .channel = item {
                if !isEmbedded || tier == .cinema {
                    Button {
                        prismAnimate(reduceMotion, .spring(duration: 0.25)) {
                            player.toggleChannelDrawer()
                        }
                        wakeHUD()
                    } label: {
                        Image(systemName: "sidebar.right")
                    }
                    .cinemaHUDButton(size: btnSize, active: player.showChannelDrawer)
                    .accessibilityLabel("Channel Zapper")
                    .help("Channel Zapper (G)")
                }

                // Server switcher pill shown in Theatre / Pure Cinema (Broadcast Deck already has SRV in embedded mode)
                if showDeckDuplicates && player.totalServerCount > 1 {
                    serverSwitcherMenu(tier: tier)
                }
            }

            // Live Upscale & Clarity Studio button shown in Theatre / Pure Cinema (Broadcast Deck already has 4K+ & A/B)
            if !item.isRadio && showDeckDuplicates {
                let upscaleActive = player.showUpscalePopover
                    || player.upscaleCompareMode == .splitWipe
                    || !player.pictureCalibration.isNeutral
                    || (player.liveClarityMode != .nativeBypass && player.upscaleCompareMode != .originalFull)
                if tier >= .regular {
                    Button {
                        prismAnimate(reduceMotion, .easeInOut(duration: 0.16)) {
                            player.toggleUpscalePopover()
                        }
                        wakeHUD()
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "wand.and.sparkles")
                                .font(.system(size: 11, weight: .semibold))
                            Text(player.upscaleCompareMode == .splitWipe ? "A/B" : (player.clarityHUDMicroBadge ?? "Upscale"))
                                .font(.system(size: 10, weight: .bold, design: .rounded))
                                .lineLimit(1)
                        }
                        .foregroundStyle(.white)
                        .padding(.horizontal, 8.5)
                        .padding(.vertical, 5)
                        .background {
                            Capsule().fill(
                                player.showUpscalePopover || player.upscaleCompareMode == .splitWipe
                                    ? Color.cyan.opacity(0.82)
                                    : (upscaleActive ? Color.cyan.opacity(0.32) : Color.white.opacity(0.12))
                            )
                        }
                        .overlay {
                            Capsule().strokeBorder(
                                upscaleActive ? Color.cyan.opacity(0.75) : Color.white.opacity(0.16),
                                lineWidth: 0.75
                            )
                        }
                    }
                    .buttonStyle(.plain)
                    .fixedSize(horizontal: true, vertical: false)
                    .help("Live AI & Metal Upscaler + Split Compare (U / Shift+U)")
                } else {
                    Button {
                        prismAnimate(reduceMotion, .easeInOut(duration: 0.16)) {
                            player.toggleUpscalePopover()
                        }
                        wakeHUD()
                    } label: {
                        Image(systemName: "wand.and.sparkles")
                    }
                    .cinemaHUDButton(size: btnSize, active: upscaleActive, tint: .cyan)
                    .accessibilityLabel("Live AI & Metal Upscaler")
                    .help("Live AI & Metal Upscaler (U / Shift+U)")
                }
            }

            // Broadcast Tuning, Clarity & Buffer
            Button {
                prismAnimate(reduceMotion, .easeInOut(duration: 0.16)) {
                    player.toggleTuningPopover()
                }
                wakeHUD()
            } label: {
                Image(systemName: "slider.horizontal.3")
            }
            .cinemaHUDButton(
                size: btnSize,
                active: player.showTuningPopover
                    || player.currentAudioShaping.isActive
                    || abs(player.audioDelaySeconds) > 0.001
            )
            .accessibilityLabel("Broadcast Audio, Crop & Buffer Tuning")
            .help("Broadcast Audio, Crop & Buffer Tuning")

            if !isEmbedded && stageSize.width >= 1040 {
                Button {
                    prismAnimate(reduceMotion, .easeInOut(duration: 0.16)) {
                        player.toggleStatsOverlay()
                    }
                    wakeHUD()
                } label: {
                    Image(systemName: "waveform.path.ecg")
                }
                .cinemaHUDButton(size: btnSize, active: player.showStatsOverlay)
                .accessibilityLabel("Stats for Nerds")
                .help("Stats for Nerds (I)")
            }

            if let remaining = player.formattedSleepTimerRemaining {
                Menu {
                    Button("Extend +15 Minutes", systemImage: "plus.circle") {
                        player.extendSleepTimer(byMinutes: 15)
                    }
                    Button("Cancel Sleep Timer", systemImage: "xmark.circle", role: .destructive) {
                        player.cancelSleepTimer()
                    }
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "moon.zzz.fill")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(.indigo)
                        Text(remaining)
                            .font(.system(size: 10, weight: .bold, design: .rounded).monospacedDigit())
                            .foregroundStyle(.white.opacity(0.95))
                            .lineLimit(1)
                    }
                    .padding(.horizontal, 7.5)
                    .padding(.vertical, 4)
                    .background { Capsule().fill(Color.indigo.opacity(0.32)) }
                    .overlay { Capsule().strokeBorder(Color.indigo.opacity(0.65), lineWidth: 0.75) }
                }
                .menuStyle(.button)
                .buttonStyle(.borderless)
                .menuIndicator(.hidden)
                .fixedSize()
                .help("Sleep Timer Active (\(player.sleepTimerModeLabel ?? remaining))")
            }

            if !item.isRadio && tier >= .regular {
                AirPlayRoutePickerButton(
                    engine: player.engine,
                    onPresentationChanged: { presenting in
                        player.isRoutePickerPresenting = presenting
                        wakeHUD()
                    }
                )
                .frame(width: btnSize, height: btnSize)
                .accessibilityLabel("AirPlay & Audio Output")
                .help("AirPlay & Audio Output")

                if !isEmbedded && stageSize.width >= 1040 {
                    externalDisplayToolbarMenu(size: btnSize)
                }

                Button {
                    player.togglePiP()
                } label: {
                    Image(systemName: player.pip.isFloatingPanelActive ? "pip.exit" : "pip.enter")
                }
                .cinemaHUDButton(size: btnSize, active: player.pip.isFloatingPanelActive)
                .accessibilityLabel(player.pip.isFloatingPanelActive ? "Dock Floating Picture in Picture" : "Floating Picture in Picture")
                .help(player.pip.isFloatingPanelActive ? "Dock Floating PiP (P)" : "Floating PiP (P)")
            }

            moreOptionsMenu(item: item, tier: tier, size: btnSize)

            Divider()
                .frame(height: 14)
                .overlay { Color.white.opacity(0.18) }
                .padding(.horizontal, 1)

            Button {
                player.stop()
            } label: {
                Image(systemName: "xmark")
            }
            .cinemaHUDButton(size: btnSize)
            .accessibilityLabel("Stop Playback")
            .help("Stop Playback (Cmd+.)")
        }
        .padding(.horizontal, tier == .compact ? 7 : 9)
        .padding(.vertical, tier == .compact ? 4.5 : 5.5)
        .frame(minHeight: minPillH)
        .prismGlassHUD(cornerRadius: tier == .compact ? 14 : 16)
    }

    private func serverSwitcherMenu(tier: CinemaChromeTier) -> some View {
        Menu {
            ForEach(0..<player.totalServerCount, id: \.self) { idx in
                Button {
                    player.selectStreamServer(index: idx)
                    wakeHUD()
                } label: {
                    let title = idx == 0 ? "Server 1 (Primary)" : "Server \(idx + 1)"
                    if idx == player.activeServerIndex {
                        Label(title, systemImage: "checkmark")
                    } else {
                        Text(title)
                    }
                }
            }
            Divider()
            Button("Hop to Next Server (H)", systemImage: "arrow.triangle.2.circlepath") {
                player.hopToNextStreamServer()
                wakeHUD()
            }
        } label: {
            HStack(spacing: 3.5) {
                Image(systemName: "server.rack")
                    .font(.system(size: 10, weight: .semibold))
                Text(tier == .compact
                    ? "\(player.activeServerIndex + 1)/\(player.totalServerCount)"
                    : "SRV \(player.activeServerIndex + 1)/\(player.totalServerCount)")
                    .font(.system(size: 9.5, weight: .bold, design: .rounded).monospacedDigit())
                    .lineLimit(1)
            }
            .fixedSize(horizontal: true, vertical: false)
            .foregroundStyle(.white.opacity(0.95))
            .padding(.horizontal, tier == .compact ? 6.5 : 8)
            .padding(.vertical, 4.5)
            .background {
                Capsule().fill(Color.white.opacity(0.16))
            }
        }
        .menuStyle(.button)
        .buttonStyle(.borderless)
        .menuIndicator(.hidden)
        .fixedSize(horizontal: true, vertical: false)
        .help("Switch Stream Server (H)")
    }

    private func moreOptionsMenu(item: NowPlayingItem, tier: CinemaChromeTier, size: CGFloat) -> some View {
        Menu {
            if case .channel(let ch) = item {
                let variants = app.siblingQualityVariants(for: ch)
                if variants.count > 1 {
                    Menu("Quality Feed", systemImage: "4k.tv") {
                        ForEach(variants) { variant in
                            Button {
                                app.switchChannelViaSwapper(variant.channel)
                                wakeHUD()
                            } label: {
                                let label = "\(variant.badgeLabel) · \(variant.channel.name)"
                                if variant.channel.id == ch.id {
                                    Label(label, systemImage: "checkmark")
                                } else {
                                    Text(label)
                                }
                            }
                        }
                    }
                    Divider()
                }

                if ch.supportsCatchup {
                    Button("Catch-Up Archive (Shift+G)", systemImage: "clock.arrow.trianglehead.counterclockwise.rotate.90") {
                        app.catchupBrowserChannel = ch
                    }
                }
                Button("Channel Zapper (G)", systemImage: "sidebar.right") {
                    prismAnimate(reduceMotion, .spring(duration: 0.25)) {
                        player.toggleChannelDrawer()
                    }
                    wakeHUD()
                }
                Button("Send to Multi-View", systemImage: "rectangle.split.2x2") {
                    app.assignToMultiView(channel: ch, slotIndex: nil, switchToSection: true)
                }
                Button("Link Guide...", systemImage: "calendar.badge.plus") {
                    app.epgLinkTargetChannel = ch
                }
                Divider()
            }

            if !item.isLive && tier == .compact {
                Menu("Playback Speed (\(TelemetryFormatting.speed(Double(player.playbackRate))))", systemImage: "speedometer") {
                    ForEach([Float(0.5), 0.75, 1.0, 1.25, 1.5, 1.75, 2.0], id: \.self) { rate in
                        Button {
                            player.setRate(rate)
                        } label: {
                            let label = TelemetryFormatting.speed(Double(rate))
                            if abs(player.playbackRate - rate) < 0.01 {
                                Label(label, systemImage: "checkmark")
                            } else {
                                Text(label)
                            }
                        }
                    }
                }
            }

            if !item.isRadio {
                Button(
                    player.pip.isFloatingPanelActive ? "Dock Floating PiP (P)" : "Floating PiP (P)",
                    systemImage: player.pip.isFloatingPanelActive ? "pip.exit" : "pip.enter"
                ) {
                    player.togglePiP()
                }
                Button(
                    player.isAlwaysOnTop ? "Unpin Window" : "Pin Window on Top",
                    systemImage: player.isAlwaysOnTop ? "pin.slash" : "pin"
                ) {
                    toggleAlwaysOnTop()
                }
                if isEmbedded, let onToggleDeck {
                    Button(
                        isDeckExpanded ? "Pure Cinema Stage (Hide Schedule)" : "Show Live Schedule Deck",
                        systemImage: isDeckExpanded ? "arrow.up.and.down.text.horizontal" : "calendar.day.timeline.left"
                    ) {
                        onToggleDeck()
                    }
                }
                Divider()
                Menu("Aspect Ratio (\(player.aspectMode.shortLabel))") {
                    ForEach(VideoAspectMode.allCases) { mode in
                        Button {
                            player.setAspectMode(mode)
                        } label: {
                            if player.aspectMode == mode {
                                Label(mode.title, systemImage: "checkmark")
                            } else {
                                Text(mode.title)
                            }
                        }
                    }
                }
                Menu("Cinema Crop (\(player.pictureCropMode.shortLabel))") {
                    ForEach(PictureCropMode.allCases) { mode in
                        Button {
                            player.setPictureCropMode(mode)
                        } label: {
                            if player.pictureCropMode == mode {
                                Label(mode.title, systemImage: "checkmark")
                            } else {
                                Text(mode.title)
                            }
                        }
                    }
                }
                Button("Save PNG Snapshot (Shift+P)", systemImage: "camera.viewfinder") {
                    player.captureVideoSnapshot()
                }
                Button("Search Online Subtitles...", systemImage: "globe.americas.fill") {
                    app.showingOnlineSubtitlesSheet = true
                }
                if let streamURL = player.resolvedStream?.url {
                    let externalApps = ExternalPlayerLauncher.installedPlayers()
                    Menu("Open in External Player", systemImage: "arrow.up.forward.app") {
                        ForEach(externalApps) { extApp in
                            Button(extApp.displayName, systemImage: "play.circle") {
                                if player.isPlaying {
                                    player.togglePlayPause()
                                }
                                if ExternalPlayerLauncher.open(streamURL: streamURL, in: extApp) {
                                    player.flashOSD(symbol: "arrow.up.forward.app", title: "Opened in \(extApp.displayName)")
                                }
                            }
                        }
                        if !externalApps.isEmpty {
                            Divider()
                        }
                        Button("Copy Stream URL", systemImage: "doc.on.doc") {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(streamURL.absoluteString, forType: .string)
                            player.flashOSD(symbol: "doc.on.doc", title: "Copied Stream URL")
                        }
                    }
                }
                externalDisplaySubmenu()
            }

            Divider()
            sleepTimerSubmenu(item: item)
            Button(player.showStatsOverlay ? "Hide Stats for Nerds (I)" : "Stats for Nerds (I)", systemImage: "waveform.path.ecg") {
                prismAnimate(reduceMotion, .easeInOut(duration: 0.16)) {
                    player.toggleStatsOverlay()
                }
            }
            Button("Keyboard Shortcuts (?)", systemImage: "keyboard") {
                prismAnimate(reduceMotion, .easeInOut(duration: 0.16)) {
                    player.toggleShortcutsOverlay()
                }
            }
        } label: {
            CinemaHUDMenuIcon(systemName: "ellipsis", size: size)
        }
        .menuStyle(.button)
        .buttonStyle(.borderless)
        .menuIndicator(.hidden)
        .frame(width: size, height: size)
        .help("More Player Options")
    }

    // MARK: - Bottom Floating Liquid Glass Controller (Mathematically Centered, Zero Overlap)

    private func bottomFloatingController(item: NowPlayingItem, tier: CinemaChromeTier) -> some View {
        let btnSize: CGFloat = tier == .compact ? 24 : 26
        let isHighlighted = isHoveringBottomChrome || isInteractingWithScrubber

        return GlassEffectContainer(spacing: 8) {
            VStack(spacing: tier == .compact ? 2.5 : 3.5) {
                CinemaScrubberView(
                    clock: player.engine.clock,
                    engine: player.engine,
                    isLive: item.isLive,
                    isCompact: tier == .compact,
                    duration: player.duration,
                    residentRanges: player.residentRanges,
                    chapters: player.mediaChapters,
                    liveProgram: activeChannelEPG,
                    onSeek: { player.seek(to: $0) },
                    onJumpToLive: { player.jumpToLiveEdge() },
                    onInteractionChange: { interacting in
                        isInteractingWithScrubber = interacting
                    },
                    onPreviewHeightChange: { extra in
                        scrubberPreviewExtraHeight = extra
                    }
                )

                // Symmetric 3-column HStack: Leading and Trailing receive strictly equal width,
                // guaranteeing the Hero Play/Pause cluster stays mathematically centered and NEVER collides.
                HStack(spacing: tier == .compact ? 4 : 10) {
                    bottomLeadingControls(item: item, tier: tier, btnSize: btnSize)
                        .frame(maxWidth: .infinity, alignment: .leading)

                    bottomCenterHeroControls(item: item, tier: tier)
                        .fixedSize(horizontal: true, vertical: false)

                    bottomTrailingControls(item: item, tier: tier, btnSize: btnSize)
                        .frame(maxWidth: .infinity, alignment: .trailing)
                }
            }
            .padding(.horizontal, tier == .compact ? 10 : 14)
            .padding(.vertical, tier == .compact ? 4.5 : 5.5)
            .prismFloatingCinemaBar(
                cornerRadius: tier == .compact ? 14 : 16,
                highlighted: isHighlighted
            )
        }
    }

    private func bottomLeadingControls(item: NowPlayingItem, tier: CinemaChromeTier, btnSize: CGFloat) -> some View {
        HStack(spacing: tier == .compact ? 3 : 5) {
            HStack(spacing: 4) {
                Button {
                    player.toggleMute()
                    wakeHUD()
                } label: {
                    Image(systemName: volumeSymbolName)
                }
                .cinemaHUDButton(size: btnSize)
                .accessibilityLabel(player.isMuted ? "Unmute" : "Mute")
                .help(player.isMuted ? "Unmute (M)" : "Mute (M)")

                if tier >= .regular || isHoveringVolumeCluster {
                    CinemaVolumeBar(
                        value: player.isMuted ? 0 : player.volume,
                        width: tier == .cinema ? 74 : (tier == .regular ? 54 : 46),
                        onChange: { player.setVolume($0) }
                    )
                    .transition(.opacity.combined(with: .scale(scale: 0.9, anchor: .leading)))
                }
            }
            .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: isHoveringVolumeCluster)
            .onHover { isHoveringVolumeCluster = $0 }

            if !(tier == .compact && isHoveringVolumeCluster) {
                Button {
                    app.toggleFavoriteCurrentPlaying()
                    wakeHUD()
                } label: {
                    Image(systemName: isCurrentFavorite ? "star.fill" : "star")
                        .foregroundStyle(isCurrentFavorite ? .yellow : .white.opacity(0.85))
                }
                .cinemaHUDButton(size: btnSize)
                .accessibilityLabel(isCurrentFavorite ? "Remove Favorite" : "Add Favorite")
                .help(isCurrentFavorite ? "Remove Favorite (D)" : "Add Favorite (D)")
            }

            if tier >= .regular && item.isLive && app.previousLiveChannel != nil {
                Button {
                    app.recallPreviousChannel()
                    wakeHUD()
                } label: {
                    Image(systemName: "arrow.uturn.backward")
                }
                .cinemaHUDButton(size: btnSize)
                .accessibilityLabel("Last Channel: \(app.previousLiveChannel?.name ?? "")")
                .help("Last Channel: \(app.previousLiveChannel?.name ?? "") (B)")
            }
        }
    }

    private func bottomCenterHeroControls(item: NowPlayingItem, tier: CinemaChromeTier) -> some View {
        let canSeek = !item.isLive || (player.engine.clock.seekableLiveRange.map { $0.upperBound - $0.lowerBound > 3 } ?? false)
        let heroSize: CGFloat = tier == .compact ? 28 : (tier == .regular ? 31 : 32)
        let sideSize: CGFloat = tier == .compact ? 24 : 26
        let skipSec = app.preferences.skipIntervalSeconds
        // Strictly cap center button count per tier so leading/trailing icons NEVER clip off-edge:
        // compact: max 3 | regular: max 5 | cinema: full broadcast suite (replay + frame step).
        let showChannelEnds = item.isLive && (!canSeek || tier >= .regular)
        let showEpisodeEnds: Bool = {
            if case .episode = item, tier >= .regular { return true }
            return false
        }()
        let showInstantReplay = item.isLive && canSeek && tier == .cinema
        let showFrameStep = canSeek
            && !item.isRadio
            && !player.isPlaying
            && player.hasFirstFrame
            && player.errorMessage == nil
            && tier == .cinema

        return HStack(spacing: tier == .compact ? 6 : 7) {
            if showChannelEnds {
                Button {
                    app.zapChannel(offset: -1)
                    wakeHUD()
                } label: {
                    Image(systemName: "backward.end.fill")
                }
                .cinemaHUDButton(size: sideSize)
                .accessibilityLabel("Previous Channel")
                .help("Previous Channel ([ / PageUp)")
            } else if showEpisodeEnds {
                Button {
                    player.playPreviousEpisode()
                } label: {
                    Image(systemName: "backward.end.fill")
                }
                .cinemaHUDButton(size: sideSize)
                .disabled(player.previousEpisode == nil)
                .opacity(player.previousEpisode == nil ? 0.35 : 1)
                .accessibilityLabel("Previous Episode")
                .help("Previous Episode")
            }

            if showInstantReplay {
                Button {
                    player.instantReplay(seconds: 15)
                    wakeHUD()
                } label: {
                    Image(systemName: "gobackward.15")
                }
                .cinemaHUDButton(size: sideSize)
                .contextMenu {
                    Button("Replay -15s", systemImage: "gobackward.15") {
                        player.instantReplay(seconds: 15)
                    }
                    Button("Replay -30s", systemImage: "gobackward.30") {
                        player.instantReplay(seconds: 30)
                    }
                }
                .accessibilityLabel("Instant Replay 15 seconds")
                .help("Instant Replay -15s (R · Shift+R for -30s)")
            }

            if showFrameStep {
                Button {
                    player.stepFrame(forward: false)
                    wakeHUD()
                } label: {
                    Image(systemName: "backward.frame.fill")
                }
                .cinemaHUDButton(size: sideSize - 2)
                .accessibilityLabel("Step Back One Frame")
                .help("Step Back One Frame (,)")
            }

            if canSeek {
                Button {
                    player.skip(by: -Double(skipSec))
                    wakeHUD()
                } label: {
                    Image(systemName: skipSymbolName(seconds: skipSec, forward: false))
                }
                .cinemaHUDButton(size: sideSize + 1)
                .accessibilityLabel("Skip Back \(skipSec) seconds")
                .help("Skip Back \(skipSec)s (Left / J)")
            }

            Button {
                player.togglePlayPause()
                wakeHUD()
            } label: {
                Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                    .offset(x: player.isPlaying ? 0 : 1.5)
            }
            .cinemaHUDButton(size: heroSize, hero: true)
            .accessibilityLabel(player.isPlaying ? "Pause" : "Play")
            .help(player.isPlaying ? "Pause (Space)" : "Play (Space)")

            if canSeek {
                Button {
                    player.skip(by: Double(skipSec))
                    wakeHUD()
                } label: {
                    Image(systemName: skipSymbolName(seconds: skipSec, forward: true))
                }
                .cinemaHUDButton(size: sideSize + 1)
                .accessibilityLabel("Skip Forward \(skipSec) seconds")
                .help("Skip Forward \(skipSec)s (Right / L)")
            }

            if showFrameStep {
                Button {
                    player.stepFrame(forward: true)
                    wakeHUD()
                } label: {
                    Image(systemName: "forward.frame.fill")
                }
                .cinemaHUDButton(size: sideSize - 2)
                .accessibilityLabel("Step Forward One Frame")
                .help("Step Forward One Frame (.)")
            }

            if showChannelEnds {
                Button {
                    app.zapChannel(offset: 1)
                    wakeHUD()
                } label: {
                    Image(systemName: "forward.end.fill")
                }
                .cinemaHUDButton(size: sideSize)
                .accessibilityLabel("Next Channel")
                .help("Next Channel (] / PageDown)")
            } else if showEpisodeEnds {
                Button {
                    player.playNextEpisode()
                } label: {
                    Image(systemName: "forward.end.fill")
                }
                .cinemaHUDButton(size: sideSize)
                .disabled(player.nextEpisode == nil)
                .opacity(player.nextEpisode == nil ? 0.35 : 1)
                .accessibilityLabel("Next Episode")
                .help("Next Episode")
            }
        }
    }

    private func centerLiquidGlassTransport(item: NowPlayingItem, tier: CinemaChromeTier) -> some View {
        let canSeek = !item.isLive || (player.engine.clock.seekableLiveRange.map { $0.upperBound - $0.lowerBound > 3 } ?? false)
        let skipSec = app.preferences.skipIntervalSeconds

        return GlassEffectContainer(spacing: 18) {
            HStack(spacing: 18) {
                Button {
                    if canSeek {
                        player.skip(by: Double(-skipSec))
                    } else if item.isLive {
                        app.zapChannel(offset: -1)
                    }
                    wakeHUD()
                } label: {
                    Image(systemName: canSeek ? skipSymbolName(seconds: skipSec, forward: false) : "backward.end.fill")
                        .font(.system(size: 18, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(width: 44, height: 44)
                }
                .buttonStyle(.plain)
                .glassEffect(.regular.interactive(), in: .circle)
                .accessibilityLabel(canSeek ? "Skip back \(skipSec) seconds" : "Previous Channel")

                Button {
                    player.togglePlayPause()
                    wakeHUD()
                } label: {
                    Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                        .font(.system(size: 24, weight: .bold))
                        .foregroundStyle(.white)
                        .frame(width: 58, height: 58)
                }
                .buttonStyle(.plain)
                .glassEffect(.regular.interactive(), in: .circle)
                .accessibilityLabel(player.isPlaying ? "Pause" : "Play")

                Button {
                    if canSeek {
                        player.skip(by: Double(skipSec))
                    } else if item.isLive {
                        app.zapChannel(offset: 1)
                    }
                    wakeHUD()
                } label: {
                    Image(systemName: canSeek ? skipSymbolName(seconds: skipSec, forward: true) : "forward.end.fill")
                        .font(.system(size: 18, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(width: 44, height: 44)
                }
                .buttonStyle(.plain)
                .glassEffect(.regular.interactive(), in: .circle)
                .accessibilityLabel(canSeek ? "Skip forward \(skipSec) seconds" : "Next Channel")
            }
        }
    }

    private func bottomTrailingControls(item: NowPlayingItem, tier: CinemaChromeTier, btnSize: CGFloat) -> some View {
        HStack(spacing: tier == .compact ? 2 : 4) {
            if case .channel(let ch) = item, tier >= .regular {
                let variants = app.siblingQualityVariants(for: ch)
                if variants.count > 1,
                   let activeVariant = variants.first(where: { $0.channel.id == ch.id }) {
                    Menu {
                        ForEach(variants) { variant in
                            Button {
                                app.switchChannelViaSwapper(variant.channel)
                                wakeHUD()
                            } label: {
                                let label = "\(variant.badgeLabel) · \(variant.channel.name)"
                                if variant.channel.id == ch.id {
                                    Label(label, systemImage: "checkmark")
                                } else {
                                    Text(label)
                                }
                            }
                        }
                    } label: {
                        Text(activeVariant.badgeLabel)
                            .font(.caption2.weight(.bold))
                            .foregroundStyle(.white.opacity(0.95))
                            .lineLimit(1)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 3.5)
                            .glassEffect(.regular.interactive(), in: .capsule)
                    }
                    .menuStyle(.button)
                    .buttonStyle(.borderless)
                    .menuIndicator(.hidden)
                    .fixedSize(horizontal: true, vertical: false)
                    .help("Switch Channel Quality Variant")
                }
            }

            if !player.audioTracks.isEmpty && (tier >= .regular || player.audioTracks.count > 1) {
                audioTrackMenu(size: btnSize)
            }

            if !item.isRadio {
                subtitleTrackMenu(item: item, size: btnSize)
            }

            if !item.isLive && tier >= .regular {
                Menu {
                    ForEach([Float(0.5), 0.75, 1.0, 1.25, 1.5, 1.75, 2.0], id: \.self) { rate in
                        Button {
                            player.setRate(rate)
                        } label: {
                            let label = TelemetryFormatting.speed(Double(rate))
                            if abs(player.playbackRate - rate) < 0.01 {
                                Label(label, systemImage: "checkmark")
                            } else {
                                Text(label)
                            }
                        }
                    }
                } label: {
                    Text(TelemetryFormatting.speed(Double(player.playbackRate)))
                        .font(.caption2.monospacedDigit().weight(.bold))
                        .foregroundStyle(abs(player.playbackRate - 1.0) > 0.01 ? Color.accentColor : Color.white.opacity(0.9))
                        .frame(minWidth: 32, minHeight: btnSize)
                }
                .menuStyle(.button)
                .buttonStyle(.borderless)
                .menuIndicator(.hidden)
                .frame(width: 34, height: btnSize)
                .help("Playback Speed ([ / ] / \\)")
            }

            if !item.isRadio && tier == .cinema {
                Button {
                    player.cycleAspectMode()
                    wakeHUD()
                } label: {
                    Image(systemName: "aspectratio")
                }
                .cinemaHUDButton(size: btnSize, active: player.aspectMode != .fit)
                .accessibilityLabel("Aspect Ratio: \(player.aspectMode.title)")
                .help("Aspect: \(player.aspectMode.title) (V)")
            }

            if !item.isRadio {
                let inVideoFS = player.isVideoFullscreen
                if !player.isNativeWindowFullscreen {
                    Button {
                        prismAnimate(reduceMotion, .easeInOut(duration: 0.2)) {
                            player.isTheatreMode.toggle()
                        }
                    } label: {
                        Image(systemName: isEmbedded ? "rectangle.inset.filled" : "rectangle.split.2x1")
                    }
                    .cinemaHUDButton(size: btnSize, active: !isEmbedded)
                    .accessibilityLabel(isEmbedded ? "Enter Theatre Mode" : "Exit Theatre Mode")
                    .help(isEmbedded ? "Theatre Mode (T)" : "Exit Theatre Mode (T)")
                }

                Button {
                    player.toggleVideoFullscreen()
                    wakeHUD()
                } label: {
                    Image(systemName: inVideoFS ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right")
                }
                .cinemaHUDButton(size: btnSize, active: inVideoFS)
                .accessibilityLabel(inVideoFS ? "Exit Full Screen" : "Enter Full Screen")
                .help(inVideoFS ? "Exit Full Screen (Double-Click / F / Esc)" : "Full Screen (Double-Click / F)")
            }
        }
    }

    @ViewBuilder
    private func externalDisplaySubmenu() -> some View {
        Menu("Output Display", systemImage: "display.2") {
            externalDisplayMenuItems()
        }
    }

    private func externalDisplayToolbarMenu(size: CGFloat) -> some View {
        Menu {
            externalDisplayMenuItems()
        } label: {
            CinemaHUDMenuIcon(
                systemName: "display.2",
                size: size,
                foreground: player.externalDisplay.isActive ? .cyan : .white.opacity(0.9),
                isActive: player.externalDisplay.isActive,
                tint: .cyan
            )
        }
        .menuStyle(.button)
        .buttonStyle(.borderless)
        .menuIndicator(.hidden)
        .frame(width: size, height: size)
        .accessibilityLabel("External Display & Detached Cinema")
        .help("External Display & Detached Cinema")
    }

    @ViewBuilder
    private func externalDisplayMenuItems() -> some View {
        if player.externalDisplay.isActive {
            Button("Return Video to Main Window", systemImage: "arrow.down.right.and.arrow.up.left") {
                app.returnFromExternalDisplay()
            }
            Divider()
        }
        let external = player.externalDisplay.externalScreens
        if external.isEmpty {
            Text("No Secondary Display Connected")
        } else {
            ForEach(external) { screen in
                Button {
                    app.sendToExternalDisplay(screenID: screen.id, detachedWindow: false)
                } label: {
                    let title = "\(screen.name) (\(screen.resolutionLabel))"
                    if player.externalDisplay.isActive && !player.externalDisplay.isDetachedWindowMode && player.externalDisplay.activeScreenID == screen.id {
                        Label(title, systemImage: "checkmark")
                    } else {
                        Label(title, systemImage: "tv")
                    }
                }
            }
        }
        Divider()
        Button {
            app.sendToExternalDisplay(screenID: nil, detachedWindow: true)
        } label: {
            Label("Open in Detached Cinema Window", systemImage: "macwindow.on.rectangle")
        }
    }

    private func audioTrackMenu(size: CGFloat) -> some View {
        Menu {
            ForEach(player.audioTracks) { track in
                Button {
                    player.selectAudioTrack(id: track.id)
                } label: {
                    let label = trackLabel(track)
                    if track.id == player.selectedAudioTrackID {
                        Label(label, systemImage: "checkmark")
                    } else {
                        Text(label)
                    }
                }
            }
        } label: {
            CinemaHUDMenuIcon(systemName: "waveform", size: size, foreground: .white.opacity(0.9))
        }
        .menuStyle(.button)
        .buttonStyle(.borderless)
        .menuIndicator(.hidden)
        .frame(width: size, height: size)
        .help("Audio Tracks (A)")
    }

    private func subtitleTrackMenu(item: NowPlayingItem, size: CGFloat) -> some View {
        let isActive = player.selectedSubtitleTrackID != nil || player.loadedExternalSubtitleName != nil
        let isAITranslating = app.preferences.subtitleTranslation.isEnabled
        return Menu {
            Button("Subtitle Studio & AI Translate… (⌥S)", systemImage: "sparkles.rectangle.stack") {
                prismAnimate(reduceMotion, .easeInOut(duration: 0.16)) {
                    player.toggleSubtitleStudio(tab: 0)
                }
                wakeHUD()
            }
            Button("Subtitle Appearance & Style…", systemImage: "textformat.size") {
                prismAnimate(reduceMotion, .easeInOut(duration: 0.16)) {
                    player.toggleSubtitleStudio(tab: 1)
                }
                wakeHUD()
            }
            Toggle(
                isOn: Binding(
                    get: { app.preferences.subtitleTranslation.isEnabled },
                    set: { enabled in
                        app.preferences.subtitleTranslation.isEnabled = enabled
                        app.savePreferences()
                        player.refreshSubtitleTranslation(preferences: app.preferences.subtitleTranslation)
                        player.flashOSD(
                            symbol: enabled ? "translate" : "captions.bubble",
                            title: enabled ? "AI Subtitle Translate On" : "AI Subtitle Translate Off",
                            subtitle: enabled ? "Target: \(SubtitleTranslationPreferences.displayName(for: app.preferences.subtitleTranslation.targetLanguageCode))" : nil
                        )
                    }
                )
            ) {
                Label(
                    "Live AI Translate → \(SubtitleTranslationPreferences.displayName(for: app.preferences.subtitleTranslation.targetLanguageCode))",
                    systemImage: "translate"
                )
            }
            Divider()
            Button {
                player.selectSubtitleTrack(id: nil)
            } label: {
                if !isActive {
                    Label("Off", systemImage: "checkmark")
                } else {
                    Text("Off")
                }
            }
            if !player.subtitleTracks.isEmpty {
                Divider()
                ForEach(player.subtitleTracks) { track in
                    Button {
                        player.selectSubtitleTrack(id: track.id)
                    } label: {
                        let label = PlayerController.subtitleTrackDisplayName(track)
                        if track.id == player.selectedSubtitleTrackID {
                            Label(label, systemImage: "checkmark")
                        } else {
                            Text(label)
                        }
                    }
                }
                if player.subtitleTracks.count >= 2 {
                    Divider()
                    Menu("Secondary Subtitle (Top)") {
                        Button {
                            player.selectSecondarySubtitleTrack(id: nil)
                        } label: {
                            if player.selectedSecondarySubtitleTrackID == nil {
                                Label("Off", systemImage: "checkmark")
                            } else {
                                Text("Off")
                            }
                        }
                        Divider()
                        ForEach(player.subtitleTracks) { track in
                            Button {
                                player.selectSecondarySubtitleTrack(id: track.id)
                            } label: {
                                let label = PlayerController.subtitleTrackDisplayName(track)
                                if track.id == player.selectedSecondarySubtitleTrackID {
                                    Label(label, systemImage: "checkmark")
                                } else {
                                    Text(label)
                                }
                            }
                        }
                    }
                }
            }
            if item.isLive || player.hasTeletextTrack {
                Divider()
                Menu("Teletext Page (\(player.teletextPage.map(String.init) ?? "Auto"))") {
                    teletextPageMenuItem(page: nil, title: "Auto (Broadcast Default)")
                    teletextPageMenuItem(page: 888, title: "Page 888 (UK / AU Subtitles)")
                    teletextPageMenuItem(page: 801, title: "Page 801 (EU Subtitles)")
                    teletextPageMenuItem(page: 150, title: "Page 150 (German Subtitles)")
                    teletextPageMenuItem(page: 777, title: "Page 777 (Nordic / NL)")
                }
            }
            Divider()
            Toggle(
                "Vision OCR for Bitmap Subtitles",
                isOn: $app.bitmapSubtitleOCRBinding
            )
            Button("Copy Current Subtitle Text (Shift+C)", systemImage: "doc.on.clipboard") {
                player.copyActiveSubtitleText()
            }
            Divider()
            Menu("Subtitle Size (\(app.preferences.subtitleSize.displayName))") {
                ForEach(PrismPreferences.SubtitleSize.allCases, id: \.self) { sz in
                    Button {
                        app.preferences.subtitleSize = sz
                        app.savePreferences()
                    } label: {
                        if app.preferences.subtitleSize == sz {
                            Label(sz.displayName, systemImage: "checkmark")
                        } else {
                            Text(sz.displayName)
                        }
                    }
                }
            }
            if let extName = player.loadedExternalSubtitleName {
                Label("External: \(extName)", systemImage: "checkmark.circle.fill")
                Button("Remove External Subtitle", systemImage: "trash", role: .destructive) {
                    app.clearPersistedExternalSubtitle()
                }
            }
            Divider()
            Menu("Subtitle Timing (\(TelemetryFormatting.signedSeconds(player.subtitleDelaySeconds)))") {
                Button("Earlier -0.25s ({)", systemImage: "gobackward") {
                    player.stepSubtitleDelay(delta: -0.25)
                }
                Button("Later +0.25s (})", systemImage: "goforward") {
                    player.stepSubtitleDelay(delta: 0.25)
                }
                if abs(player.subtitleDelaySeconds) > 0.01 {
                    Divider()
                    Button("Reset Sync (0.00s)", systemImage: "arrow.counterclockwise") {
                        player.resetSubtitleDelay()
                    }
                }
            }
            Button("Search Online Subtitles...", systemImage: "globe.americas.fill") {
                app.showingOnlineSubtitlesSheet = true
            }
            Button("Load Subtitle File (.srt/.ass/.vtt)...", systemImage: "doc.badge.plus") {
                openExternalSubtitlePanel()
            }
        } label: {
            CinemaHUDMenuIcon(
                systemName: (isActive || isAITranslating) ? "captions.bubble.fill" : "captions.bubble",
                size: size,
                foreground: isAITranslating
                    ? Color.cyan
                    : (isActive ? Color.accentColor : Color.white.opacity(0.9)),
                isActive: isActive || isAITranslating || player.showSubtitleStudio,
                tint: isAITranslating ? .cyan : .accentColor
            )
        }
        .menuStyle(.button)
        .buttonStyle(.borderless)
        .menuIndicator(.hidden)
        .frame(width: size, height: size)
        .help("Subtitles & AI Translate (S / Shift+S / Option+S)")
    }

    // MARK: - Context Menu

    @ViewBuilder
    func playerContextMenu(item: NowPlayingItem) -> some View {
        Button(player.isPlaying ? "Pause" : "Play", systemImage: player.isPlaying ? "pause.fill" : "play.fill") {
            player.togglePlayPause()
        }
        Button(player.isMuted ? "Unmute" : "Mute", systemImage: player.isMuted ? "speaker.wave.2" : "speaker.slash") {
            player.toggleMute()
        }
        Divider()
        if case .channel(let ch) = item {
            let variants = app.siblingQualityVariants(for: ch)
            if variants.count > 1 {
                Menu("Quality Feed") {
                    ForEach(variants) { variant in
                        Button {
                            app.playChannel(variant.channel)
                        } label: {
                            let label = "\(variant.badgeLabel) · \(variant.channel.name)"
                            if variant.channel.id == ch.id {
                                Label(label, systemImage: "checkmark")
                            } else {
                                Text(label)
                            }
                        }
                    }
                }
            }
            if player.totalServerCount > 1 {
                Menu("Stream Server (\(player.activeServerIndex + 1)/\(player.totalServerCount))") {
                    ForEach(0..<player.totalServerCount, id: \.self) { idx in
                        Button {
                            player.selectStreamServer(index: idx)
                        } label: {
                            let label = idx == 0 ? "Server 1 (Primary)" : "Server \(idx + 1)"
                            if idx == player.activeServerIndex {
                                Label(label, systemImage: "checkmark")
                            } else {
                                Text(label)
                            }
                        }
                    }
                    Divider()
                    Button("Hop to Next Server (H)") {
                        player.hopToNextStreamServer()
                    }
                }
            }
            if ch.supportsCatchup {
                Button("Browse Catch-Up Archive...", systemImage: "clock.arrow.trianglehead.counterclockwise.rotate.90") {
                    app.catchupBrowserChannel = ch
                }
            }
            Button("Send to Multi-View", systemImage: "rectangle.split.2x2") {
                app.assignToMultiView(channel: ch, slotIndex: nil, switchToSection: true)
            }
            Button("Link Guide...", systemImage: "calendar.badge.plus") {
                app.epgLinkTargetChannel = ch
            }
            Divider()
        }
        Button("Cycle Aspect Ratio (\(player.aspectMode.shortLabel))", systemImage: "aspectratio") {
            player.cycleAspectMode()
        }
        Button("Broadcast Tuning...", systemImage: "slider.horizontal.3") {
            player.toggleTuningPopover()
        }
        Button("Load External Subtitle...", systemImage: "captions.bubble") {
            openExternalSubtitlePanel()
        }
        Divider()
        Button(
            player.pip.isFloatingPanelActive ? "Dock Floating PiP" : "Floating PiP",
            systemImage: player.pip.isFloatingPanelActive ? "pip.exit" : "pip.enter"
        ) {
            player.togglePiP()
        }
        sleepTimerSubmenu(item: item)
        Button(
            player.isVideoFullscreen ? "Exit Full Screen" : "Full Screen",
            systemImage: player.isVideoFullscreen ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right"
        ) {
            player.toggleVideoFullscreen()
        }
        Button("Toggle Theatre Mode", systemImage: "rectangle.inset.filled") {
            player.isTheatreMode.toggle()
        }
        Button("Stats for Nerds", systemImage: "waveform.path.ecg") {
            player.toggleStatsOverlay()
        }
        Button("Keyboard Shortcuts...", systemImage: "keyboard") {
            player.toggleShortcutsOverlay()
        }
    }

    // MARK: - Responsive Empty Stage, Radio Canvas & Error Overlay

    private func emptyStage(stageSize: CGSize, tier: CinemaChromeTier) -> some View {
        let lastLive = app.history.first(where: { $0.portalID == app.activePortalID && $0.channel != nil })?.channel
        let quickFavs = app.favorites
            .filter { $0.portalID == app.activePortalID && $0.kind == .liveTV }
            .compactMap(\.channel)
            .prefix(tier == .compact ? 2 : 4)

        return ZStack {
            RadialGradient(
                colors: [Color.accentColor.opacity(0.14), Color(white: 0.05), Color.black],
                center: .center,
                startRadius: 20,
                endRadius: max(stageSize.width, stageSize.height) * 0.75
            )

            VStack(spacing: tier == .compact ? 14 : 18) {
                ZStack {
                    Circle()
                        .fill(Color.white.opacity(0.06))
                        .frame(width: tier == .compact ? 60 : 74, height: tier == .compact ? 60 : 74)
                    Image(systemName: "play.tv.fill")
                        .font(.system(size: tier == .compact ? 24 : 30, weight: .medium))
                        .foregroundStyle(.white.opacity(0.78))
                }

                VStack(spacing: 5) {
                    Text("Ready to Watch")
                        .font(tier == .compact ? .title3.weight(.semibold) : .title2.weight(.semibold))
                        .foregroundStyle(.white)
                    Text("Pick any channel on the left, type a channel number, or press Cmd+K to search.")
                        .font(.callout)
                        .foregroundStyle(.white.opacity(0.55))
                        .multilineTextAlignment(.center)
                }

                if let lastLive {
                    Button {
                        app.playChannel(lastLive)
                    } label: {
                        HStack(spacing: 10) {
                            CachedArtworkView(urlString: lastLive.logo, fallbackText: lastLive.name, fallbackSymbol: "tv")
                                .frame(width: 30, height: 21)
                                .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
                            VStack(alignment: .leading, spacing: 1) {
                                Text("Resume \(app.displayName(for: lastLive))")
                                    .font(.subheadline.weight(.semibold))
                                    .lineLimit(1)
                                if let prog = app.currentProgram(for: lastLive.id)?.title {
                                    Text(prog)
                                        .font(.caption2)
                                        .foregroundStyle(.white.opacity(0.72))
                                        .lineLimit(1)
                                }
                            }
                            Image(systemName: "play.fill")
                                .font(.caption)
                                .padding(.leading, 4)
                        }
                        .foregroundStyle(.white)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 9)
                        .prismGlassHUD(cornerRadius: 14)
                    }
                    .buttonStyle(.plain)
                }

                if !quickFavs.isEmpty {
                    GlassEffectContainer(spacing: 8) {
                        HStack(spacing: 6) {
                            ForEach(Array(quickFavs)) { fav in
                                Button {
                                    app.playChannel(fav)
                                } label: {
                                    HStack(spacing: 5) {
                                        Image(systemName: "star.fill")
                                            .font(.caption2)
                                            .foregroundStyle(.yellow)
                                        Text(app.displayName(for: fav))
                                            .font(.caption.weight(.medium))
                                            .lineLimit(1)
                                    }
                                    .foregroundStyle(.white.opacity(0.88))
                                    .padding(.horizontal, 4)
                                    .padding(.vertical, 1)
                                }
                                .prismGlassButton()
                                .controlSize(.small)
                            }
                        }
                    }
                }

                if stageSize.width >= 380 {
                    HStack(spacing: 10) {
                        keyHintPill("Space", "Play")
                        keyHintPill("T", "Theatre")
                        if tier >= .regular {
                            keyHintPill("I", "Stats")
                        }
                        Button {
                            prismAnimate(reduceMotion, .easeInOut(duration: 0.16)) {
                                player.toggleShortcutsOverlay()
                            }
                        } label: {
                            keyHintPill("?", "Shortcuts")
                        }
                        .buttonStyle(.plain)
                    }
                    .padding(.top, 4)
                }
            }
            .padding(24)
            .frame(maxWidth: min(460, max(240, stageSize.width - 24)))
        }
    }

    private func keyHintPill(_ key: String, _ label: String) -> some View {
        HStack(spacing: 4) {
            Text(key)
                .font(.caption2.monospaced().weight(.bold))
                .foregroundStyle(.white.opacity(0.85))
                .padding(.horizontal, 5.5)
                .padding(.vertical, 2)
                .background {
                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                        .fill(Color.white.opacity(0.12))
                }
            Text(label)
                .font(.caption2)
                .foregroundStyle(.white.opacity(0.52))
                .lineLimit(1)
        }
    }

    private func radioVisualCanvas(item: NowPlayingItem, stageSize: CGSize) -> some View {
        let artSize: CGFloat = min(112, max(64, min(stageSize.width, stageSize.height) * 0.24))
        return ZStack {
            LinearGradient(
                colors: [Color.indigo.opacity(0.55), Color.black, Color.teal.opacity(0.35)],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            VStack(spacing: 14) {
                CachedArtworkView(
                    urlString: item.artworkURL,
                    fallbackText: item.title,
                    fallbackSymbol: "radio"
                )
                .frame(width: artSize, height: artSize)
                .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
                .shadow(radius: 16)

                Text(item.title)
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(.white)
                    .lineLimit(2)
                    .multilineTextAlignment(.center)
                Label(player.isPlaying ? "Playing Live Radio" : "Paused", systemImage: "waveform")
                    .font(.subheadline)
                    .foregroundStyle(.white.opacity(0.75))
            }
            .padding(20)
            .frame(maxWidth: max(220, stageSize.width - 28))
        }
        .contentShape(Rectangle())
        .onTapGesture(count: 2) {
            player.toggleVideoFullscreen()
        }
    }

    private func errorOverlay(item: NowPlayingItem, message: String, stageSize: CGSize) -> some View {
        let alternates: [StalkerChannel] = {
            if case .channel(let ch) = item {
                return app.alternateChannels(for: ch, limit: 4)
            }
            return []
        }()
        let cardWidth = min(460, max(240, stageSize.width - 28))
        let maxHeight = max(180, stageSize.height - 28)

        let body = VStack(spacing: 11) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.title2)
                .foregroundStyle(.yellow)
            Text("Playback Error")
                .font(.headline)
                .foregroundStyle(.white)
            Text(message)
                .font(.callout)
                .foregroundStyle(.white.opacity(0.85))
                .multilineTextAlignment(.center)

            HStack(spacing: 8) {
                Button("Retry") {
                    Task { await player.retryCurrentItem() }
                }
                .prismGlassButton(prominent: true)

                if item.isLive && player.totalServerCount > 1 {
                    let nextNum = (player.activeServerIndex + 1) % player.totalServerCount + 1
                    Button("Server \(nextNum)/\(player.totalServerCount)") {
                        player.hopToNextStreamServer()
                    }
                    .prismGlassButton()
                } else if case .episode = item, player.nextEpisode != nil {
                    Button("Next Episode", systemImage: "forward.end.fill") {
                        player.playNextEpisode()
                    }
                    .prismGlassButton()
                }

                Button("Dismiss") {
                    player.errorMessage = nil
                }
                .prismGlassButton()
            }

            if !alternates.isEmpty {
                Divider().overlay { Color.white.opacity(0.14) }
                VStack(spacing: 7) {
                    Text("TRY ALTERNATE FEED")
                        .font(.caption2.weight(.bold))
                        .tracking(0.8)
                        .foregroundStyle(.white.opacity(0.58))

                    LazyVGrid(
                        columns: [GridItem(.adaptive(minimum: 150), spacing: 7)],
                        spacing: 7
                    ) {
                        ForEach(alternates) { alt in
                            Button {
                                app.playChannel(alt)
                            } label: {
                                HStack(spacing: 6) {
                                    Image(systemName: "play.fill")
                                        .font(.caption2)
                                        .foregroundStyle(Color.accentColor)
                                    Text(alt.name)
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(.white.opacity(0.94))
                                        .lineLimit(1)
                                    Spacer(minLength: 2)
                                    if alt.streamServerCount > 1 {
                                        Text("\(alt.streamServerCount) srv")
                                            .font(.system(size: 9, weight: .bold, design: .rounded).monospacedDigit())
                                            .foregroundStyle(.white.opacity(0.72))
                                            .padding(.horizontal, 5)
                                            .padding(.vertical, 1.5)
                                            .background { Capsule().fill(Color.white.opacity(0.12)) }
                                    }
                                }
                                .padding(.horizontal, 9)
                                .padding(.vertical, 6)
                                .background {
                                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                                        .fill(Color.white.opacity(0.10))
                                }
                                .overlay {
                                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                                        .strokeBorder(Color.white.opacity(0.16), lineWidth: 0.75)
                                }
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
        }
        .padding(18)

        return ViewThatFits(in: .vertical) {
            body
                .frame(width: cardWidth)
                .fixedSize(horizontal: false, vertical: true)
                .prismGlassHUD(cornerRadius: 18)

            ScrollView(.vertical) {
                body
            }
            .scrollIndicators(.hidden)
            .frame(width: cardWidth, height: maxHeight)
            .prismGlassHUD(cornerRadius: 18)
        }
    }

    // MARK: - Helpers

    private func subtitlePlacement(safeLayout: CinemaStageSafeLayout) -> SubtitleSafePlacement {
        let stageSize = safeLayout.stageSize
        let letterboxTop: CGFloat
        let letterboxBottom: CGFloat
        let dims = player.effectiveVideoSize
        let aspect: CGFloat? = player.aspectMode.forcedRatio ?? (
            player.aspectMode == .fit && dims.width > 0 && dims.height > 0
                ? CGFloat(dims.width) / CGFloat(dims.height)
                : nil
        )
        if let aspect, aspect > 0, stageSize.width > 0, stageSize.height > 0 {
            let stageAspect = stageSize.width / stageSize.height
            if aspect > stageAspect {
                let fittedH = stageSize.width / aspect
                let margin = max(0, (stageSize.height - fittedH) / 2)
                letterboxTop = margin
                letterboxBottom = margin
            } else {
                letterboxTop = 0
                letterboxBottom = 0
            }
        } else {
            letterboxTop = 0
            letterboxBottom = 0
        }

        let effectiveTopBarHeight = measuredTopBarHeight > 1 ? measuredTopBarHeight : safeLayout.topBarEstimatedHeight
        let effectiveBottomBarHeight = measuredBottomBarHeight > 1 ? measuredBottomBarHeight : safeLayout.bottomBarEstimatedHeight
        let topOccupied = safeLayout.topBarTopInset + effectiveTopBarHeight
        let bottomOccupied = safeLayout.bottomBarBottomInset + effectiveBottomBarHeight

        let isBarHighlighted = isHoveringBottomChrome || isInteractingWithScrubber

        return SubtitleSafePlacement(
            stageSize: stageSize,
            letterboxTop: letterboxTop,
            letterboxBottom: letterboxBottom,
            userBottomOffset: CGFloat(app.preferences.subtitleStyle.bottomOffsetPoints),
            respectUserBottomOffset: true,
            hudVisible: hudVisible,
            topBarOccupiedHeight: topOccupied,
            bottomBarOccupiedHeight: bottomOccupied,
            highlightedExtraClearance: isBarHighlighted ? 4 : 0,
            scrubberPreviewExtraHeight: scrubberPreviewExtraHeight,
            clearanceGap: 14
        )
    }

    private func adaptiveSubtitleFontSize(for stageSize: CGSize) -> CGFloat {
        let base = app.preferences.subtitleSize.pointSize
        if stageSize.width < 520 {
            return max(13, base * 0.72)
        }
        if stageSize.width < 760 {
            return max(15, base * 0.86)
        }
        return base
    }

    func microBadge(_ text: String, tint: Color) -> some View {
        Text(text)
            .font(.system(size: 9, weight: .bold, design: .rounded))
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)
            .foregroundStyle(.white)
            .padding(.horizontal, 5.5)
            .padding(.vertical, 1.8)
            .background { Capsule().fill(tint) }
    }

    private func trackLabel(_ track: TrackInfo) -> String {
        var parts: [String] = []
        if !track.name.isEmpty {
            parts.append(track.name)
        } else if let lang = track.language {
            parts.append(lang.uppercased())
        } else {
            parts.append("Track \(track.id)")
        }
        if track.isAtmos {
            parts.append("Atmos")
        } else if track.channels >= 6 {
            parts.append("\(track.channels == 8 ? "7.1" : "5.1")")
        }
        if !track.codec.isEmpty {
            parts.append(track.codec.uppercased())
        }
        return parts.joined(separator: " · ")
    }

    private var volumeSymbolName: String {
        if player.isMuted || player.volume <= 0.01 { return "speaker.slash.fill" }
        if player.volume < 0.35 { return "speaker.wave.1.fill" }
        if player.volume < 0.7 { return "speaker.wave.2.fill" }
        return "speaker.wave.3.fill"
    }

    private func skipSymbolName(seconds: Int, forward: Bool) -> String {
        let dir = forward ? "goforward" : "gobackward"
        switch seconds {
        case 5, 10, 15, 30, 45, 60: return "\(dir).\(seconds)"
        default: return "\(dir).10"
        }
    }

    private func handlePointerHover(at location: CGPoint) {
        if !showHUD {
            if let prev = lastHoverPoint {
                let dx = location.x - prev.x
                let dy = location.y - prev.y
                if hypot(dx, dy) < 6 {
                    return
                }
            }
            lastHoverPoint = location
            wakeHUD()
            return
        }

        lastHoverPoint = location
        let now = Date()
        if now.timeIntervalSince(lastWakeTime) >= 0.20 {
            lastWakeTime = now
            scheduleHUDHide()
        }
    }

    func wakeHUD() {
        lastWakeTime = Date()
        if !showHUD {
            NSCursor.setHiddenUntilMouseMoves(false)
            prismAnimate(reduceMotion, .easeOut(duration: 0.16)) {
                showHUD = true
            }
        }
        scheduleHUDHide()
    }

    private func scheduleHUDHide(after seconds: Double = 2.8) {
        hudHideTask?.cancel()
        hudHideTask = Task {
            try? await Task.sleep(for: .seconds(seconds))
            guard !Task.isCancelled else { return }
            await MainActor.run {
                if player.isPlaying
                    && !isHoveringAnyChrome
                    && !isTrackingMenu
                    && !player.showTuningPopover
                    && !player.showUpscalePopover
                    && !player.showSubtitleStudio
                    && !player.showChannelDrawer
                    && !player.showShortcutsOverlay
                    && !player.isRoutePickerPresenting
                    && player.errorMessage == nil {
                    prismAnimate(reduceMotion, .easeIn(duration: 0.24)) {
                        showHUD = false
                    }
                    let isFullscreen = player.isNativeWindowFullscreen
                        || (NSApp.keyWindow?.styleMask.contains(.fullScreen) == true)
                    if !isEmbedded || isFullscreen {
                        NSCursor.setHiddenUntilMouseMoves(true)
                    }
                }
            }
        }
    }

    private func toggleWindowFullscreen() {
        player.toggleVideoFullscreen()
    }

    private func toggleAlwaysOnTop() {
        player.isAlwaysOnTop.toggle()
        NSApp.keyWindow?.level = player.isAlwaysOnTop ? .floating : .normal
    }

    func openExternalSubtitlePanel() {
        let panel = NSOpenPanel()
        panel.title = "Choose Subtitle File"
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = ["srt", "ass", "ssa", "vtt"].compactMap { UTType(filenameExtension: $0) }
        if panel.runModal() == .OK, let url = panel.url {
            Task {
                await app.attachAndPersistExternalSubtitle(from: url)
                player.flashOSD(symbol: "captions.bubble.fill", title: "Subtitle Loaded", subtitle: url.lastPathComponent)
                wakeHUD()
            }
        }
    }
}
