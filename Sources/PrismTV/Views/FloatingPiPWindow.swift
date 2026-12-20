import AetherEngine
import AppKit
import StalkerKit
import SwiftUI

/// Borderless Floating PiP video stage with hover Liquid Glass micro-HUD, drag-anywhere movement
/// with 4-corner magnetic snap (hold Command for free placement), direct edge/corner aspect-locked resize,
/// trackpad pinch-to-zoom, scroll-to-volume, double-click to dock back, live zap, and server hop.
struct FloatingPiPContentView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let app: AppModel

    @State private var isHovered: Bool = false
    @State private var hoveredResizeHandle: MiniPlayerResizeHandle? = nil
    @State private var activeResizeHandle: MiniPlayerResizeHandle? = nil

    private var player: PlayerController { app.player }

    var body: some View {
        GeometryReader { geo in
            let w = max(geo.size.width, 1)
            let h = max(geo.size.height, 1)

            ZStack {
                Color.black

                if let item = player.currentItem {
                    if item.isRadio {
                        LinearGradient(
                            colors: [Color.indigo.opacity(0.65), Color.black, Color.teal.opacity(0.4)],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                        VStack(spacing: 8) {
                            CachedArtworkView(urlString: item.artworkURL, fallbackText: item.title, fallbackSymbol: "radio")
                                .frame(width: 58, height: 58)
                                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                            Text(item.title)
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(.white)
                                .lineLimit(1)
                        }
                    } else if app.activeVideoSurfacePlacement == .floatingPiP {
                        EnhancedAetherPlayerSurface(
                            engine: player.engine,
                            filterSpec: player.activeVideoFilterSpec
                        )
                        .frame(width: w, height: h)
                        .clipped()

                        AetherStillSurface(
                            stillView: player.outgoingStillView,
                            videoGravity: player.aspectMode.videoGravity
                        )
                        .frame(width: w, height: h)
                        .clipped()
                        .allowsHitTesting(false)
                    }

                    if app.activeVideoSurfacePlacement == .floatingPiP {
                        VideoStageInteractionSurface(
                            onSingleClick: {
                                player.togglePlayPause()
                            },
                            onDoubleClick: { _, _ in
                                app.closeFloatingPiP(bringMainToFront: true)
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
                                player.pip.updatePanelDrag(translation: translation)
                            },
                            onDragEnded: { translation, velocity, commandHeld in
                                player.pip.endPanelDrag(
                                    translation: translation,
                                    velocity: velocity,
                                    commandHeld: commandHeld
                                )
                            },
                            onMagnifyChanged: { magnification in
                                player.pip.pinchResizeFloatingPanel(magnification: magnification, ended: false)
                            },
                            onMagnifyEnded: {
                                player.pip.pinchResizeFloatingPanel(magnification: 0, ended: true)
                            }
                        )
                    }
                }
            }
            .frame(width: w, height: h)
            .clipped()
            .overlay {
                if let item = player.currentItem {
                    GlassEffectContainer(spacing: 10) {
                        ZStack {
                            if !item.isRadio && app.activeVideoSurfacePlacement == .floatingPiP {
                                let hudShown = isHovered || item.isRadio
                                SubtitleOverlayView(
                                    clock: player.engine.clock,
                                    primaryCues: player.subtitleCues,
                                    secondaryCues: player.secondarySubtitleCues,
                                    liveNativeTexts: player.nativeLegibleTexts,
                                    delaySeconds: player.subtitleDelaySeconds,
                                    preferOCRText: app.preferences.enableBitmapSubtitleOCR,
                                    fontSize: w < 380 ? 12 : 14,
                                    style: app.preferences.subtitleStyle,
                                    isHDRContent: player.isHDRContent,
                                    translationEnabled: app.preferences.subtitleTranslation.isEnabled,
                                    translationMode: app.preferences.subtitleTranslation.displayMode,
                                    translatedTexts: player.subtitleTranslator.translatedTexts,
                                    bottomInset: hudShown ? 56 : 12,
                                    topInset: hudShown ? 44 : 10,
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

                            // 4-corner direct resize hit targets (above video surface, below hover HUD buttons)
                            cornerResizeHandlesOverlay

                            if isHovered || item.isRadio {
                                hoverHUD(item: item, width: w)
                                    .transition(.opacity)
                            }

                            // Subtle curved corner resize cue
                            cornerGripIndicators

                            // Live dimension badge shown ONLY while actively resizing or pinching
                            if let badgeText = player.pip.liveSizeBadgeText {
                                Text(badgeText)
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
                    .frame(width: w, height: h)
                    .clipped()
                }
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .environment(\.colorScheme, .dark)
        .overlay {
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(
                    Color.white.opacity(player.pip.isActivelyResizing ? 0.48 : (isHovered ? 0.28 : 0.14)),
                    lineWidth: player.pip.isActivelyResizing ? 1.5 : 1
                )
        }
        .onHover { hovering in
            withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.15)) {
                isHovered = hovering
            }
        }
    }

    private func hoverHUD(item: NowPlayingItem, width: CGFloat) -> some View {
        let isCompact = width < 340
        let showServerPill = width >= 360 && item.isLive && player.totalServerCount > 1

        return VStack(spacing: 0) {
            // Top micro-bar: title + badges on left, optional SRV + dock + close on right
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
                            .font(.system(size: 8.5, weight: .bold))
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

                HStack(spacing: 3) {
                    if showServerPill {
                        Button {
                            player.hopToNextStreamServer()
                        } label: {
                            Text("SRV \(player.activeServerIndex + 1)/\(player.totalServerCount)")
                                .font(.system(size: 9, weight: .bold, design: .monospaced))
                                .lineLimit(1)
                                .fixedSize(horizontal: true, vertical: false)
                                .foregroundStyle(.white)
                                .padding(.horizontal, 5)
                                .padding(.vertical, 3)
                        }
                        .buttonStyle(.plain)
                        .help("Next Stream Server")
                    }

                    Button {
                        app.closeFloatingPiP(bringMainToFront: true)
                    } label: {
                        Image(systemName: "pip.exit")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(.white)
                            .frame(width: 22, height: 22)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Dock Back to Main Window")
                    .help("Dock Back to Main Window")

                    Button {
                        player.stop()
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 10, weight: .bold))
                            .foregroundStyle(.white.opacity(0.85))
                            .frame(width: 22, height: 22)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Stop Playback")
                    .help("Stop Playback")
                }
                .padding(.horizontal, 5)
                .padding(.vertical, 3)
                .prismGlassHUD(cornerRadius: 9)
                .fixedSize(horizontal: true, vertical: false)
                .layoutPriority(1)
            }
            .padding(9)

            Spacer()

            // Bottom transport pill
            HStack(spacing: isCompact ? 7 : 10) {
                if item.isLive {
                    Button {
                        app.zapChannel(offset: -1)
                    } label: {
                        Image(systemName: "backward.end.fill")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(.white)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Previous Channel")
                    .help("Previous Channel")
                }

                Button {
                    player.togglePlayPause()
                } label: {
                    Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                        .font(.system(size: 13, weight: .bold))
                        .foregroundStyle(.white)
                        .frame(width: 26, height: 26)
                        .background { Circle().fill(Color.white.opacity(0.22)) }
                }
                .buttonStyle(.plain)
                .accessibilityLabel(player.isPlaying ? "Pause" : "Play")
                .help(player.isPlaying ? "Pause" : "Play")

                if item.isLive {
                    Button {
                        app.zapChannel(offset: 1)
                    } label: {
                        Image(systemName: "forward.end.fill")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(.white)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Next Channel")
                    .help("Next Channel")
                }

                Divider()
                    .frame(height: 14)
                    .overlay { Color.white.opacity(0.2) }

                Button {
                    player.toggleMute()
                } label: {
                    Image(systemName: player.isMuted ? "speaker.slash.fill" : "speaker.wave.2.fill")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.white)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(player.isMuted ? "Unmute" : "Mute")
                .help(player.isMuted ? "Unmute" : "Mute")

                Slider(value: Bindable(player).effectiveVolumeBinding, in: 0...1)
                .controlSize(.mini)
                .frame(width: isCompact ? 52 : 72)
                .tint(.white)
            }
            .padding(.horizontal, 11)
            .padding(.vertical, 6)
            .prismGlassHUD(cornerRadius: 14)
            .padding(.bottom, 9)
        }
    }

    private var cornerResizeHandlesOverlay: some View {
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
                                activeResizeHandle = handle
                                player.pip.beginCornerResize()
                            },
                            onResizeChanged: { translation in
                                player.pip.updateCornerResize(handle: handle, translation: translation)
                            },
                            onResizeEnded: {
                                activeResizeHandle = nil
                                player.pip.endCornerResize(handle: handle)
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

    private var cornerGripIndicators: some View {
        let highlightedCorner: MiniPlayerCorner? = activeResizeHandle?.corner
            ?? hoveredResizeHandle?.corner
            ?? ((isHovered || player.pip.isActivelyResizing) ? player.pip.activeCorner.inwardResizeCorner : nil)

        return ZStack {
            if let corner = highlightedCorner {
                let isEmphasized = activeResizeHandle?.corner == corner
                    || hoveredResizeHandle?.corner == corner
                    || player.pip.isActivelyResizing
                VStack(spacing: 0) {
                    if !corner.isTop { Spacer(minLength: 0) }
                    HStack(spacing: 0) {
                        if !corner.isLeading { Spacer(minLength: 0) }
                        CornerGripArc(
                            corner: corner,
                            isEmphasized: isEmphasized,
                            inset: 5,
                            armLength: 12
                        )
                        if corner.isLeading { Spacer(minLength: 0) }
                    }
                    if corner.isTop { Spacer(minLength: 0) }
                }
                .transition(.opacity)
            }
        }
        .allowsHitTesting(false)
    }
}
