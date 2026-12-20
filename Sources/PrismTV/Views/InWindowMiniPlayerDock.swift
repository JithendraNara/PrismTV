import AetherEngine
import AppKit
import StalkerKit
import SwiftUI

/// Persistent in-window Picture-in-Window stage mounted over `MainSplitView`'s detail pane
/// whenever playback is active and the user browses away from `Live TV` / `Radio`.
/// Supports direct dragging with 4-corner magnetic spring snap (hold Command for free placement),
/// direct aspect-locked corner resizing from all 4 corners, trackpad pinch-to-zoom, and persisted layout.
struct InWindowMiniPlayerDock: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private static let placementStorageKey = "prismtv.dock.placement"
    private static let widthStorageKey = "prismtv.dock.width"
    private static let margin: CGFloat = 16
    private static let minWidth: CGFloat = 240
    private static let maxWidth: CGFloat = 680
    private static let defaultWidth: CGFloat = 360

    let app: AppModel

    @State private var placement: MiniPlayerPlacement
    @State private var dockWidth: CGFloat
    @State private var dragTranslation: CGSize = .zero
    @State private var isDragging: Bool = false
    @State private var activeResizeHandle: MiniPlayerResizeHandle? = nil
    @State private var hoveredResizeHandle: MiniPlayerResizeHandle? = nil
    @State private var resizeStartFrame: CGRect? = nil
    @State private var liveResizeFrame: CGRect? = nil
    @State private var pinchStartFrame: CGRect? = nil
    @State private var isCollapsedToPill: Bool = false
    @State private var isHovered: Bool = false
    @State private var pillSize: CGSize = CGSize(width: 268, height: 42)

    init(app: AppModel) {
        self.app = app
        _placement = State(initialValue: Self.loadPlacement())
        _dockWidth = State(initialValue: Self.loadWidth())
    }

    private var player: PlayerController { app.player }

    private var currentAspect: CGFloat {
        let dims = player.effectiveVideoSize
        if dims.width > 0 && dims.height > 0 {
            return MiniPlayerGeometry.clampedAspectRatio(CGFloat(dims.width) / CGFloat(dims.height))
        }
        return 16.0 / 9.0
    }

    private var isInteractivelySizing: Bool {
        activeResizeHandle != nil || pinchStartFrame != nil
    }

    var body: some View {
        if let item = player.currentItem, app.activeVideoSurfacePlacement == .cornerDock {
            GeometryReader { geo in
                let bounds = CGRect(origin: .zero, size: geo.size)
                let aspect = currentAspect
                let maxAllowed = MiniPlayerGeometry.maxAllowedWidth(
                    in: geo.size,
                    aspectRatio: aspect,
                    minWidth: Self.minWidth,
                    maxWidth: Self.maxWidth,
                    margin: Self.margin
                )
                let clampedW = MiniPlayerGeometry.clampedWidth(
                    dockWidth,
                    in: geo.size,
                    aspectRatio: aspect,
                    minWidth: Self.minWidth,
                    maxWidth: Self.maxWidth,
                    margin: Self.margin
                )
                let cardSize = MiniPlayerGeometry.size(forWidth: clampedW, aspectRatio: aspect)
                let activeSize = isCollapsedToPill ? pillSize : cardSize
                let restingOrigin = MiniPlayerGeometry.origin(
                    for: placement,
                    itemSize: activeSize,
                    in: bounds,
                    margin: Self.margin,
                    flippedY: true
                )
                let currentFrame: CGRect = if !isCollapsedToPill, let live = liveResizeFrame {
                    live
                } else {
                    CGRect(
                        origin: CGPoint(
                            x: restingOrigin.x + dragTranslation.width,
                            y: restingOrigin.y + dragTranslation.height
                        ),
                        size: activeSize
                    )
                }
                let effectiveCorner = resolvedCorner(
                    for: currentFrame.origin,
                    itemSize: currentFrame.size,
                    in: bounds
                )

                Group {
                    if isCollapsedToPill {
                        collapsedPill(item: item, restingOrigin: restingOrigin, bounds: bounds)
                            .onGeometryChange(for: CGSize.self) { proxy in
                                proxy.size
                            } action: { newSize in
                                if newSize.width > 1, newSize.height > 1 {
                                    pillSize = newSize
                                }
                            }
                            .transition(.scale(scale: 0.92).combined(with: .opacity))
                    } else {
                        videoCard(
                            item: item,
                            frame: currentFrame,
                            restingOrigin: restingOrigin,
                            bounds: bounds,
                            aspect: aspect,
                            maxAllowedWidth: maxAllowed,
                            activeCorner: effectiveCorner
                        )
                        .transition(.scale(scale: 0.94).combined(with: .opacity))
                    }
                }
                .offset(x: currentFrame.origin.x, y: currentFrame.origin.y)
                .animation(
                    (isDragging || isInteractivelySizing || reduceMotion) ? nil : .spring(duration: 0.30, bounce: 0.18),
                    value: placement
                )
                .animation(reduceMotion ? nil : .spring(duration: 0.24, bounce: 0.12), value: isCollapsedToPill)
            }
            .coordinateSpace(.named("dockStage"))
            .environment(\.colorScheme, .dark)
        }
    }

    // MARK: - Resizable, Draggable Live Video Card

    private func videoCard(
        item: NowPlayingItem,
        frame: CGRect,
        restingOrigin: CGPoint,
        bounds: CGRect,
        aspect: CGFloat,
        maxAllowedWidth: CGFloat,
        activeCorner: MiniPlayerCorner
    ) -> some View {
        let cardW = frame.width
        let cardH = frame.height
        let isCompact = cardW < 310

        return ZStack {
            Color.black

            if item.isRadio {
                LinearGradient(
                    colors: [Color.indigo.opacity(0.65), Color.black, Color.teal.opacity(0.4)],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
                VStack(spacing: 8) {
                    CachedArtworkView(urlString: item.artworkURL, fallbackText: item.title, fallbackSymbol: "radio")
                        .frame(width: 52, height: 52)
                        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                    Text(item.title)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                }
                .padding(14)
                .frame(width: cardW, height: cardH)
                .contentShape(Rectangle())
                .gesture(swiftUIDragGesture(restingOrigin: restingOrigin, itemSize: frame.size, bounds: bounds))
            } else {
                EnhancedAetherPlayerSurface(
                    engine: player.engine,
                    filterSpec: player.activeVideoFilterSpec
                )
                .frame(width: cardW, height: cardH)
                .clipped()

                AetherStillSurface(
                    stillView: player.outgoingStillView,
                    videoGravity: player.aspectMode.videoGravity
                )
                .frame(width: cardW, height: cardH)
                .clipped()
                .allowsHitTesting(false)

                VideoStageInteractionSurface(
                    onSingleClick: {
                        player.togglePlayPause()
                    },
                    onDoubleClick: { _, win in
                        player.enterVideoFullscreen(in: win)
                    },
                    onVolumeScroll: { delta in
                        player.adjustVolume(by: delta)
                    },
                    onSeekScroll: { step in
                        if !item.isLive {
                            player.skip(by: step)
                        }
                    },
                    onDragChanged: { translation in
                        if !isDragging {
                            isDragging = true
                        }
                        dragTranslation = translation
                    },
                    onDragEnded: { translation, velocity, commandHeld in
                        finishDrag(
                            restingOrigin: restingOrigin,
                            translation: translation,
                            velocity: velocity,
                            itemSize: frame.size,
                            bounds: bounds,
                            commandHeld: commandHeld
                        )
                    },
                    onMagnifyChanged: { magnification in
                        handlePinchChanged(
                            magnification: magnification,
                            currentFrame: frame,
                            activeCorner: activeCorner,
                            aspect: aspect,
                            maxAllowedWidth: maxAllowedWidth,
                            bounds: bounds
                        )
                    },
                    onMagnifyEnded: {
                        finishPinch(bounds: bounds)
                    }
                )
            }
        }
        .frame(width: cardW, height: cardH)
        .clipped()
        .overlay {
            GlassEffectContainer(spacing: 10) {
                ZStack {
                    if !item.isRadio {
                        let hudShown = (isHovered || item.isRadio || !player.isPlaying) && !isDragging
                        SubtitleOverlayView(
                            clock: player.engine.clock,
                            primaryCues: player.subtitleCues,
                            secondaryCues: player.secondarySubtitleCues,
                            liveNativeTexts: player.nativeLegibleTexts,
                            delaySeconds: player.subtitleDelaySeconds,
                            preferOCRText: app.preferences.enableBitmapSubtitleOCR,
                            fontSize: isCompact ? 11 : 12.5,
                            style: app.preferences.subtitleStyle,
                            isHDRContent: player.isHDRContent,
                            translationEnabled: app.preferences.subtitleTranslation.isEnabled,
                            translationMode: app.preferences.subtitleTranslation.displayMode,
                            translatedTexts: player.subtitleTranslator.translatedTexts,
                            bottomInset: hudShown ? 54 : 10,
                            topInset: hudShown ? 42 : 8,
                            respectStyleVerticalOffset: false,
                            onActiveCueTexts: { texts in
                                player.translateActiveSubtitleTexts(
                                    texts,
                                    preferences: app.preferences.subtitleTranslation
                                )
                            }
                        )
                    }

                    if player.isBusy && !player.hasFirstFrame && !item.isRadio {
                        HStack(spacing: 6) {
                            ProgressView()
                                .controlSize(.small)
                                .tint(.white)
                            Text(player.effectiveLoadingText)
                                .font(.caption2.weight(.medium))
                                .foregroundStyle(.white)
                                .lineLimit(1)
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .prismGlassHUD(cornerRadius: 10)
                    }

                    // 4-corner direct resize hit targets (below hover HUD buttons so action buttons always win clicks)
                    cornerResizeHandlesOverlay(
                        currentFrame: frame,
                        bounds: bounds,
                        aspect: aspect,
                        maxAllowedWidth: maxAllowedWidth,
                        activeCorner: activeCorner
                    )

                    if (isHovered || item.isRadio || !player.isPlaying) && !isDragging {
                        hoverHUD(item: item, isCompact: isCompact)
                            .transition(.opacity)
                    }

                    // Subtle curved corner grip arc cues
                    cornerGripIndicators(activeCorner: activeCorner)

                    // Live dimension readout shown ONLY during active resize or pinch
                    if isInteractivelySizing {
                        Text("\(Int(cardW.rounded())) × \(Int(cardH.rounded()))")
                            .font(.system(size: 11, weight: .semibold, design: .rounded).monospacedDigit())
                            .foregroundStyle(.white)
                            .padding(.horizontal, 9)
                            .padding(.vertical, 4)
                            .prismGlassHUD(cornerRadius: 8)
                            .allowsHitTesting(false)
                            .transition(.opacity)
                    }
                }
            }
            .frame(width: cardW, height: cardH)
            .clipped()
        }
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(
                    Color.white.opacity(isInteractivelySizing ? 0.48 : (isHovered ? 0.30 : 0.16)),
                    lineWidth: isInteractivelySizing ? 1.5 : 1
                )
        }
        .scaleEffect(isDragging ? 1.015 : 1.0)
        .shadow(
            color: .black.opacity(isDragging ? 0.58 : 0.45),
            radius: isDragging ? 28 : 22,
            x: 0,
            y: isDragging ? 14 : 10
        )
        .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: isDragging)
        .onHover { hovering in
            prismAnimate(reduceMotion, .easeInOut(duration: 0.15)) {
                isHovered = hovering
            }
        }
    }

    // MARK: - Minimalist Hover Chrome

    private func hoverHUD(item: NowPlayingItem, isCompact: Bool) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: 5) {
                HStack(spacing: 4) {
                    if item.isLive {
                        Circle().fill(.red).frame(width: 5.5, height: 5.5)
                    }
                    Text(item.title)
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                    if !isCompact, let res = player.resolutionBadge {
                        Text(res)
                            .font(.system(size: 8.5, weight: .bold, design: .rounded))
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                            .foregroundStyle(.white.opacity(0.92))
                            .padding(.horizontal, 4.5)
                            .padding(.vertical, 1)
                            .background { Capsule().fill(Color.white.opacity(0.20)) }
                    }
                }
                .padding(.horizontal, 7)
                .padding(.vertical, 4)
                .prismGlassHUD(cornerRadius: 9)
                .layoutPriority(0)
                .allowsHitTesting(false)

                Spacer(minLength: 4)

                HStack(spacing: 2) {
                    miniIconButton(
                        systemImage: "minus",
                        help: "Minimize to Audio Pill"
                    ) {
                        isCollapsedToPill = true
                    }

                    miniIconButton(
                        systemImage: "pip.enter",
                        help: "Pop Out to Floating PiP Window"
                    ) {
                        app.openFloatingPiP()
                    }

                    miniIconButton(
                        systemImage: "xmark",
                        help: "Stop Playback"
                    ) {
                        player.stop()
                    }
                }
                .padding(.horizontal, 4)
                .padding(.vertical, 3)
                .prismGlassHUD(cornerRadius: 9)
                .fixedSize(horizontal: true, vertical: false)
                .layoutPriority(1)
            }
            .padding(9)

            Spacer()

            HStack(spacing: isCompact ? 6 : 8) {
                if item.isLive {
                    miniIconButton(systemImage: "backward.end.fill", help: "Previous Channel") {
                        app.zapChannel(offset: -1)
                    }
                }

                Button {
                    player.togglePlayPause()
                } label: {
                    Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                        .font(.system(size: 12.5, weight: .bold))
                        .foregroundStyle(.black)
                        .frame(width: 26, height: 26)
                        .background { Circle().fill(Color.white.opacity(0.94)) }
                }
                .buttonStyle(.plain)
                .accessibilityLabel(player.isPlaying ? "Pause" : "Play")
                .help(player.isPlaying ? "Pause" : "Play")

                if item.isLive {
                    miniIconButton(systemImage: "forward.end.fill", help: "Next Channel") {
                        app.zapChannel(offset: 1)
                    }
                }

                Divider()
                    .frame(height: 13)
                    .overlay { Color.white.opacity(0.22) }

                miniIconButton(
                    systemImage: player.isMuted ? "speaker.slash.fill" : "speaker.wave.2.fill",
                    help: player.isMuted ? "Unmute" : "Mute"
                ) {
                    player.toggleMute()
                }

                if item.isLive && !isCompact {
                    miniIconButton(systemImage: "tv", help: "Return to Live TV") {
                        app.selectedSection = item.isRadio ? .radio : .liveTV
                    }
                }

                miniIconButton(systemImage: "arrow.up.left.and.arrow.down.right", help: "Expand to Theatre Mode (T)") {
                    prismAnimate(reduceMotion, .easeInOut(duration: 0.2)) {
                        player.isTheatreMode = true
                    }
                }
            }
            .padding(.horizontal, isCompact ? 8 : 10)
            .padding(.vertical, 5)
            .prismGlassHUD(cornerRadius: 14)
            .padding(.bottom, 9)
        }
    }

    // MARK: - Direct Corner Resize Handles & Curved Arc Cues

    private func cornerResizeHandlesOverlay(
        currentFrame: CGRect,
        bounds: CGRect,
        aspect: CGFloat,
        maxAllowedWidth: CGFloat,
        activeCorner: MiniPlayerCorner
    ) -> some View {
        ZStack {
            ForEach(MiniPlayerResizeHandle.allCases, id: \.self) { handle in
                VStack(spacing: 0) {
                    if !handle.isTop { Spacer(minLength: 0) }
                    HStack(spacing: 0) {
                        if !handle.isLeading { Spacer(minLength: 0) }
                        CornerResizeHandleHitView(
                            handle: handle,
                            onHoverChanged: { hovering in
                                if hovering {
                                    hoveredResizeHandle = handle
                                } else if hoveredResizeHandle == handle {
                                    hoveredResizeHandle = nil
                                }
                            },
                            onResizeStarted: {
                                resizeStartFrame = currentFrame
                                liveResizeFrame = currentFrame
                                activeResizeHandle = handle
                            },
                            onResizeChanged: { translation in
                                guard let start = resizeStartFrame else { return }
                                let resized = MiniPlayerGeometry.resizedFrame(
                                    from: start,
                                    handle: handle,
                                    translation: translation,
                                    aspectRatio: aspect,
                                    minWidth: Self.minWidth,
                                    maxWidth: maxAllowedWidth,
                                    in: bounds,
                                    margin: Self.margin,
                                    flippedY: true
                                )
                                liveResizeFrame = resized
                                dockWidth = resized.width
                            },
                            onResizeEnded: {
                                finishCornerResize(handle: handle, bounds: bounds, activeCorner: activeCorner)
                            }
                        )
                        .frame(width: 20, height: 20)
                        if handle.isLeading { Spacer(minLength: 0) }
                    }
                    if handle.isTop { Spacer(minLength: 0) }
                }
            }
        }
    }

    private func cornerGripIndicators(activeCorner: MiniPlayerCorner) -> some View {
        let highlightedCorner: MiniPlayerCorner? = activeResizeHandle?.corner
            ?? hoveredResizeHandle?.corner
            ?? (isHovered ? activeCorner.inwardResizeCorner : nil)

        return ZStack {
            if let corner = highlightedCorner, !isDragging {
                let isEmphasized = activeResizeHandle?.corner == corner || hoveredResizeHandle?.corner == corner
                VStack(spacing: 0) {
                    if !corner.isTop { Spacer(minLength: 0) }
                    HStack(spacing: 0) {
                        if !corner.isLeading { Spacer(minLength: 0) }
                        CornerGripArc(corner: corner, isEmphasized: isEmphasized)
                        if corner.isLeading { Spacer(minLength: 0) }
                    }
                    if corner.isTop { Spacer(minLength: 0) }
                }
                .transition(.opacity)
            }
        }
        .allowsHitTesting(false)
    }

    // MARK: - Collapsed Audio Pill Mode (Draggable Across All 4 Corners)

    private func collapsedPill(item: NowPlayingItem, restingOrigin: CGPoint, bounds: CGRect) -> some View {
        HStack(spacing: 8) {
            if item.isLive {
                Circle().fill(.red).frame(width: 6.5, height: 6.5)
            } else {
                Image(systemName: "play.fill")
                    .font(.caption2)
                    .foregroundStyle(Color.accentColor)
            }

            Text(item.title)
                .font(.caption.weight(.semibold))
                .foregroundStyle(.white)
                .lineLimit(1)
                .frame(maxWidth: 160, alignment: .leading)

            Button {
                player.togglePlayPause()
            } label: {
                Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(.white)
                    .frame(width: 24, height: 24)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(player.isPlaying ? "Pause" : "Play")
            .help(player.isPlaying ? "Pause" : "Play")

            Button {
                isCollapsedToPill = false
            } label: {
                Image(systemName: "pip.swap")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.white.opacity(0.9))
                    .frame(width: 24, height: 24)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Restore Mini Video Player")
            .help("Restore Mini Video Player")

            Button {
                prismAnimate(reduceMotion, .easeInOut(duration: 0.2)) {
                    player.isTheatreMode = true
                }
            } label: {
                Image(systemName: "arrow.up.left.and.arrow.down.right")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.white.opacity(0.9))
                    .frame(width: 22, height: 22)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Expand to Theatre Mode")
            .help("Expand to Theatre Mode (T)")

            Button {
                player.stop()
            } label: {
                Image(systemName: "xmark")
                    .font(.caption2.weight(.bold))
                    .foregroundStyle(.white.opacity(0.75))
                    .frame(width: 22, height: 22)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Stop Playback")
            .help("Stop Playback")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .prismFloatingCinemaBar(cornerRadius: 16)
        .scaleEffect(isDragging ? 1.02 : 1.0)
        .gesture(swiftUIDragGesture(restingOrigin: restingOrigin, itemSize: pillSize, bounds: bounds))
    }

    // MARK: - Gesture Handlers & Persistence

    private func swiftUIDragGesture(restingOrigin: CGPoint, itemSize: CGSize, bounds: CGRect) -> some Gesture {
        DragGesture(minimumDistance: 4, coordinateSpace: .named("dockStage"))
            .onChanged { value in
                if !isDragging {
                    isDragging = true
                }
                dragTranslation = value.translation
            }
            .onEnded { value in
                let commandHeld = NSEvent.modifierFlags.contains(.command)
                let velocity = CGSize(
                    width: value.predictedEndTranslation.width - value.translation.width,
                    height: value.predictedEndTranslation.height - value.translation.height
                )
                finishDrag(
                    restingOrigin: restingOrigin,
                    translation: value.translation,
                    velocity: CGSize(width: velocity.width * 4.5, height: velocity.height * 4.5),
                    itemSize: itemSize,
                    bounds: bounds,
                    commandHeld: commandHeld
                )
            }
    }

    private func finishDrag(
        restingOrigin: CGPoint,
        translation: CGSize,
        velocity: CGSize,
        itemSize: CGSize,
        bounds: CGRect,
        commandHeld: Bool
    ) {
        let droppedOrigin = CGPoint(
            x: restingOrigin.x + translation.width,
            y: restingOrigin.y + translation.height
        )
        let nextPlacement = MiniPlayerGeometry.placementAfterDrag(
            droppedOrigin: droppedOrigin,
            velocity: velocity,
            itemSize: itemSize,
            in: bounds,
            margin: Self.margin,
            flippedY: true,
            freePlacementHeld: commandHeld
        )
        withAnimation(reduceMotion ? nil : .spring(duration: 0.30, bounce: 0.18)) {
            placement = nextPlacement
            dragTranslation = .zero
            isDragging = false
        }
        Self.savePlacement(nextPlacement)
    }

    private func finishCornerResize(
        handle: MiniPlayerResizeHandle,
        bounds: CGRect,
        activeCorner: MiniPlayerCorner
    ) {
        if let finalFrame = liveResizeFrame {
            dockWidth = finalFrame.width
            switch placement {
            case .corner(let corner):
                if handle.corner != corner.inwardResizeCorner {
                    let nearest = MiniPlayerGeometry.nearestCorner(
                        for: finalFrame.origin,
                        itemSize: finalFrame.size,
                        in: bounds,
                        margin: Self.margin,
                        flippedY: true
                    )
                    let nearestOrigin = MiniPlayerGeometry.cornerOrigin(
                        for: nearest,
                        itemSize: finalFrame.size,
                        in: bounds,
                        margin: Self.margin,
                        flippedY: true
                    )
                    if hypot(finalFrame.origin.x - nearestOrigin.x, finalFrame.origin.y - nearestOrigin.y) <= 24 {
                        placement = .corner(nearest)
                    } else {
                        placement = MiniPlayerGeometry.normalizedFreePlacement(
                            for: finalFrame.origin,
                            itemSize: finalFrame.size,
                            in: bounds,
                            margin: Self.margin,
                            flippedY: true
                        )
                    }
                }
            case .free:
                placement = MiniPlayerGeometry.normalizedFreePlacement(
                    for: finalFrame.origin,
                    itemSize: finalFrame.size,
                    in: bounds,
                    margin: Self.margin,
                    flippedY: true
                )
            }
            Self.saveWidth(dockWidth)
            Self.savePlacement(placement)
        }
        activeResizeHandle = nil
        resizeStartFrame = nil
        liveResizeFrame = nil
    }

    private func handlePinchChanged(
        magnification: CGFloat,
        currentFrame: CGRect,
        activeCorner: MiniPlayerCorner,
        aspect: CGFloat,
        maxAllowedWidth: CGFloat,
        bounds: CGRect
    ) {
        let start = pinchStartFrame ?? currentFrame
        if pinchStartFrame == nil {
            pinchStartFrame = start
        }
        let scaled = MiniPlayerGeometry.pinchScaledFrame(
            from: start,
            magnification: magnification,
            anchorCorner: activeCorner,
            aspectRatio: aspect,
            minWidth: Self.minWidth,
            maxWidth: maxAllowedWidth,
            in: bounds,
            margin: Self.margin,
            flippedY: true
        )
        liveResizeFrame = scaled
        dockWidth = scaled.width
    }

    private func finishPinch(bounds: CGRect) {
        if let finalFrame = liveResizeFrame {
            dockWidth = finalFrame.width
            if case .free = placement {
                placement = MiniPlayerGeometry.normalizedFreePlacement(
                    for: finalFrame.origin,
                    itemSize: finalFrame.size,
                    in: bounds,
                    margin: Self.margin,
                    flippedY: true
                )
            }
            Self.saveWidth(dockWidth)
            Self.savePlacement(placement)
        }
        pinchStartFrame = nil
        liveResizeFrame = nil
    }

    private func resolvedCorner(for origin: CGPoint, itemSize: CGSize, in bounds: CGRect) -> MiniPlayerCorner {
        switch placement {
        case .corner(let corner):
            return corner
        case .free:
            return MiniPlayerGeometry.nearestCorner(
                for: origin,
                itemSize: itemSize,
                in: bounds,
                margin: Self.margin,
                flippedY: true
            )
        }
    }

    private static func loadPlacement() -> MiniPlayerPlacement {
        guard let data = UserDefaults.standard.data(forKey: placementStorageKey),
              let decoded = try? JSONDecoder().decode(MiniPlayerPlacement.self, from: data) else {
            return .corner(.bottomTrailing)
        }
        return decoded
    }

    private static func savePlacement(_ placement: MiniPlayerPlacement) {
        if let data = try? JSONEncoder().encode(placement) {
            UserDefaults.standard.set(data, forKey: placementStorageKey)
        }
    }

    private static func loadWidth() -> CGFloat {
        let stored = UserDefaults.standard.double(forKey: widthStorageKey)
        guard stored >= Double(minWidth) && stored <= Double(maxWidth) else {
            return defaultWidth
        }
        return CGFloat(stored)
    }

    private static func saveWidth(_ width: CGFloat) {
        UserDefaults.standard.set(Double(width), forKey: widthStorageKey)
    }

    private func miniIconButton(systemImage: String, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundStyle(.white.opacity(0.92))
                .frame(width: 22, height: 22)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(help)
        .help(help)
    }
}
