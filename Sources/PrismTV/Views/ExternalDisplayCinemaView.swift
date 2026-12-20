import AetherEngine
import PrismTVCore
import StalkerKit
import SwiftUI

/// Dedicated Cinema stage rendered inside secondary-display fullscreen or a detached cinema window.
struct ExternalDisplayCinemaView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let app: AppModel

    @State private var isHovering: Bool = false

    private var player: PlayerController { app.player }

    var body: some View {
        GeometryReader { geo in
            let w = max(geo.size.width, 1)
            let h = max(geo.size.height, 1)

            ZStack {
                Color.black

                if let item = player.currentItem {
                    if item.isRadio {
                        VStack(spacing: 14) {
                            CachedArtworkView(urlString: item.artworkURL, fallbackText: item.title, fallbackSymbol: "radio")
                                .frame(width: 160, height: 160)
                                .clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
                            Text(item.title)
                                .font(.title2.weight(.bold))
                                .foregroundStyle(.white)
                            if let sub = item.subtitle {
                                Text(sub)
                                    .font(.callout)
                                    .foregroundStyle(.white.opacity(0.7))
                            }
                        }
                    } else if app.activeVideoSurfacePlacement == .externalDisplay {
                        if let forcedRatio = player.aspectMode.forcedRatio {
                            EnhancedAetherPlayerSurface(
                                engine: player.engine,
                                filterSpec: player.activeVideoFilterSpec
                            )
                            .aspectRatio(forcedRatio, contentMode: .fit)
                            .frame(width: w, height: h)
                            .clipped()
                        } else {
                            EnhancedAetherPlayerSurface(
                                engine: player.engine,
                                filterSpec: player.activeVideoFilterSpec
                            )
                            .frame(width: w, height: h)
                            .clipped()
                        }

                        AetherStillSurface(
                            stillView: player.outgoingStillView,
                            videoGravity: player.aspectMode.videoGravity
                        )
                        .frame(width: w, height: h)
                        .clipped()
                        .allowsHitTesting(false)

                        let controlsVisible = isHovering || !player.isPlaying || player.isRoutePickerPresenting
                        SubtitleOverlayView(
                            clock: player.engine.clock,
                            primaryCues: player.subtitleCues,
                            secondaryCues: player.secondarySubtitleCues,
                            liveNativeTexts: player.nativeLegibleTexts,
                            delaySeconds: player.subtitleDelaySeconds,
                            preferOCRText: app.preferences.enableBitmapSubtitleOCR,
                            fontSize: max(22, min(42, h * 0.042)),
                            style: app.preferences.subtitleStyle,
                            isHDRContent: player.isHDRContent,
                            translationEnabled: app.preferences.subtitleTranslation.isEnabled,
                            translationMode: app.preferences.subtitleTranslation.displayMode,
                            translatedTexts: player.subtitleTranslator.translatedTexts,
                            bottomInset: 44,
                            topInset: controlsVisible ? 104 : 24,
                            respectStyleVerticalOffset: true,
                            onActiveCueTexts: { texts in
                                player.translateActiveSubtitleTexts(
                                    texts,
                                    preferences: app.preferences.subtitleTranslation
                                )
                            }
                        )
                    }

                    if let osd = player.osdMessage {
                        PlayerOSDBezelView(osd: osd, maxWidth: 420)
                            .zIndex(20)
                    }

                    if isHovering || !player.isPlaying || player.isRoutePickerPresenting {
                        VStack {
                            HStack(spacing: 12) {
                                Text(item.title)
                                    .font(.headline)
                                    .foregroundStyle(.white)
                                    .lineLimit(1)
                                if let screenLabel = player.externalDisplay.activeScreenName {
                                    Text(screenLabel)
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(.cyan)
                                        .padding(.horizontal, 8)
                                        .padding(.vertical, 3)
                                        .background { Capsule().fill(Color.cyan.opacity(0.20)) }
                                }
                                Spacer()
                                GlassEffectContainer(spacing: 8) {
                                    HStack(spacing: 8) {
                                        Button(player.isPlaying ? "Pause" : "Play", systemImage: player.isPlaying ? "pause.fill" : "play.fill") {
                                            player.togglePlayPause()
                                        }
                                        .prismGlassButton()

                                        AirPlayRoutePickerButton(
                                            engine: player.engine,
                                            onPresentationChanged: { player.isRoutePickerPresenting = $0 }
                                        )
                                        .frame(width: 28, height: 28)

                                        Button("Return to Mac", systemImage: "arrow.down.right.and.arrow.up.left") {
                                            app.returnFromExternalDisplay()
                                        }
                                        .prismGlassButton(prominent: true)
                                    }
                                }
                            }
                            .padding(.horizontal, 18)
                            .padding(.vertical, 12)
                            .prismFloatingCinemaBar(cornerRadius: 16)
                            .padding(20)
                            Spacer()
                        }
                        .transition(.opacity)
                    }
                }
            }
            .frame(width: w, height: h)
            .contentShape(Rectangle())
            .onTapGesture(count: 2) {
                app.returnFromExternalDisplay()
            }
        }
        .background(Color.black)
        .environment(\.colorScheme, .dark)
        .onContinuousHover { phase in
            switch phase {
            case .active:
                if !isHovering {
                    prismAnimate(reduceMotion, .easeInOut(duration: 0.16)) { isHovering = true }
                }
            case .ended:
                if isHovering {
                    prismAnimate(reduceMotion, .easeInOut(duration: 0.2)) { isHovering = false }
                }
            }
        }
    }
}
