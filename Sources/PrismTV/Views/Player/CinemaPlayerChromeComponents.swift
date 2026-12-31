import AetherEngine
import PrismTVCore
import StalkerKit
import SwiftUI

// MARK: - Custom Tactile Scrubber Track (Isolated 10 Hz Clock Subscriber)

struct CinemaScrubberView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ObservedObject var clock: PlaybackClock
    let engine: AetherEngine
    let isLive: Bool
    let isCompact: Bool
    let duration: Double
    let residentRanges: [ClosedRange<Double>]
    let chapters: [ChapterInfo]
    let liveProgram: StalkerEPGProgram?
    let onSeek: (Double) -> Void
    let onJumpToLive: () -> Void
    var onInteractionChange: ((Bool) -> Void)? = nil
    var onPreviewHeightChange: ((CGFloat) -> Void)? = nil

    @State private var isDragging: Bool = false
    @State private var dragValue: Double = 0
    @State private var pendingSeekTarget: Double?
    @State private var pendingSeekSetAt: Date?
    @State private var isHoveringTrack: Bool = false
    @State private var hoverX: CGFloat?
    @State private var hoverSeconds: Double?
    @State private var hoverThumbnail: CGImage?
    @State private var thumbTask: Task<Void, Never>?
    @State private var showTotalDuration: Bool = false

    private var activePreviewExtraHeight: CGFloat {
        guard (isHoveringTrack || isDragging), hoverX != nil, let sec = hoverSeconds else {
            return 0
        }
        if hoverThumbnail != nil {
            let thumbH: CGFloat = isCompact ? 74 : 95
            let hasChapter = chapters.last(where: { $0.startSeconds <= sec })?.name.isEmpty == false
            return thumbH + (hasChapter ? 56 : 40)
        }
        return 42
    }

    var body: some View {
        Group {
            scrubberContent
        }
        .onChange(of: activePreviewExtraHeight) { _, newHeight in
            onPreviewHeightChange?(newHeight)
        }
        .onDisappear {
            onPreviewHeightChange?(0)
        }
    }

    @ViewBuilder
    private var scrubberContent: some View {
        if isLive {
            if let liveRange = clock.seekableLiveRange, liveRange.upperBound - liveRange.lowerBound > LiveTimeshiftFormatting.liveEdgeToleranceSeconds {
                let effectiveCurrent: Double = {
                    if isDragging { return dragValue }
                    if let target = pendingSeekTarget {
                        let age = pendingSeekSetAt.map { Date().timeIntervalSince($0) } ?? 99
                        if abs(clock.currentTime - target) > 2.5 && age < 2.0 {
                            return min(max(target, liveRange.lowerBound), liveRange.upperBound)
                        }
                    }
                    return min(max(clock.currentTime, liveRange.lowerBound), liveRange.upperBound)
                }()
                let effectiveBehind = max(clock.behindLiveSeconds, max(0, liveRange.upperBound - effectiveCurrent))
                HStack(spacing: isCompact ? 8 : 12) {
                    if let behindText = LiveTimeshiftFormatting.behindLiveLabel(seconds: effectiveBehind, compact: isCompact) {
                        Button {
                            pendingSeekTarget = liveRange.upperBound
                            pendingSeekSetAt = Date()
                            onJumpToLive()
                        } label: {
                            HStack(spacing: 4) {
                                Circle().fill(Color.orange).frame(width: 5.5, height: 5.5)
                                Text(isCompact ? behindText : "\(behindText) · LIVE")
                                    .font(.caption2.monospacedDigit().weight(.bold))
                                    .contentTransition(.numericText())
                                    .lineLimit(1)
                            }
                            .foregroundStyle(.white)
                            .padding(.horizontal, isCompact ? 7 : 9)
                            .padding(.vertical, 3.5)
                            .background { Capsule().fill(Color.orange.opacity(0.32)) }
                            .overlay { Capsule().strokeBorder(Color.orange.opacity(0.8), lineWidth: 0.75) }
                        }
                        .buttonStyle(.plain)
                        .fixedSize(horizontal: true, vertical: false)
                        .help("Jump to Live Edge (Cmd+L)")
                    } else {
                        liveStatusBadge
                    }

                    tactileTrack(
                        current: effectiveCurrent,
                        range: liveRange.lowerBound...liveRange.upperBound,
                        fillColor: Color.red,
                        showResident: false
                    )
                }
                .onChange(of: clock.currentTime) { _, now in
                    if let target = pendingSeekTarget {
                        let age = pendingSeekSetAt.map { Date().timeIntervalSince($0) } ?? 99
                        if abs(now - target) <= 2.5 || age >= 2.0 {
                            pendingSeekTarget = nil
                            pendingSeekSetAt = nil
                        }
                    }
                }
            } else {
                HStack(spacing: isCompact ? 8 : 12) {
                    liveStatusBadge

                    if let prog = liveProgram {
                        GeometryReader { geo in
                            let frac = min(max(prog.progress(), 0), 1)
                            ZStack(alignment: .leading) {
                                Capsule()
                                    .fill(Color.white.opacity(0.18))
                                    .frame(height: 4)
                                Capsule()
                                    .fill(
                                        LinearGradient(
                                            colors: [Color.red.opacity(0.85), Color.red],
                                            startPoint: .leading,
                                            endPoint: .trailing
                                        )
                                    )
                                    .frame(width: max(4, geo.size.width * frac), height: 4)
                            }
                            .frame(maxHeight: .infinity, alignment: .center)
                        }
                        .frame(height: 14)

                        let minsLeft = max(1, Int(ceil(prog.endTime.timeIntervalSinceNow / 60)))
                        Text("\(minsLeft)m left")
                            .font(.caption2.monospacedDigit().weight(.medium))
                            .foregroundStyle(.white.opacity(0.75))
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                    } else {
                        Capsule()
                            .fill(Color.white.opacity(0.14))
                            .frame(height: 3.5)
                            .frame(maxWidth: .infinity)

                        Text("Live")
                            .font(.caption2.weight(.medium))
                            .foregroundStyle(.white.opacity(0.6))
                            .fixedSize(horizontal: true, vertical: false)
                    }
                }
            }
        } else {
            let hasKnownDuration = duration > 0
            let effectiveDuration = max(duration, 1)
            let current = hasKnownDuration
                ? (isDragging ? dragValue : min(max(clock.currentTime, 0), effectiveDuration))
                : 0

            HStack(spacing: isCompact ? 8 : 12) {
                Text(hasKnownDuration ? TimeFormatting.playbackTime(current) : "--:--")
                    .font(.caption2.monospacedDigit().weight(.medium))
                    .foregroundStyle(.white.opacity(0.9))
                    .lineLimit(1)
                    .frame(minWidth: isCompact ? 38 : 48, alignment: .trailing)

                tactileTrack(
                    current: current,
                    range: 0...effectiveDuration,
                    fillColor: Color.accentColor,
                    showResident: true
                )
                .allowsHitTesting(hasKnownDuration)
                .opacity(hasKnownDuration ? 1 : 0.45)

                Button {
                    showTotalDuration.toggle()
                } label: {
                    let trailingLabel: String = {
                        guard hasKnownDuration else { return "--:--" }
                        return showTotalDuration
                            ? TimeFormatting.playbackTime(effectiveDuration)
                            : "-\(TimeFormatting.playbackTime(max(0, effectiveDuration - current)))"
                    }()
                    Text(trailingLabel)
                        .font(.caption2.monospacedDigit().weight(.medium))
                        .foregroundStyle(.white.opacity(0.76))
                        .lineLimit(1)
                        .frame(minWidth: isCompact ? 42 : 52, alignment: .leading)
                }
                .buttonStyle(.plain)
                .disabled(!hasKnownDuration)
                .help("Click to toggle Remaining / Total duration")
            }
        }
    }

    private func tactileTrack(
        current: Double,
        range: ClosedRange<Double>,
        fillColor: Color,
        showResident: Bool
    ) -> some View {
        let span = max(range.upperBound - range.lowerBound, 0.001)
        let progress = min(max((current - range.lowerBound) / span, 0), 1)
        let activeHeight: CGFloat = (isHoveringTrack || isDragging) ? 7.0 : 4.0

        return GeometryReader { geo in
            let width = max(geo.size.width, 1)
            let filledWidth = width * progress

            ZStack(alignment: .leading) {
                Capsule()
                    .fill(Color.white.opacity(0.20))
                    .frame(height: activeHeight)

                if showResident {
                    ForEach(residentRanges, id: \.lowerBound) { seg in
                        let startFrac = min(max((seg.lowerBound - range.lowerBound) / span, 0), 1)
                        let endFrac = min(max((seg.upperBound - range.lowerBound) / span, 0), 1)
                        if endFrac > startFrac {
                            Capsule()
                                .fill(Color.white.opacity(0.28))
                                .frame(width: max(2, (endFrac - startFrac) * width), height: activeHeight)
                                .offset(x: startFrac * width)
                        }
                    }
                }

                if let hx = hoverX, isHoveringTrack, !isDragging {
                    Capsule()
                        .fill(Color.white.opacity(0.24))
                        .frame(width: min(max(hx, 0), width), height: activeHeight)
                }

                Capsule()
                    .fill(
                        LinearGradient(
                            colors: [fillColor.opacity(0.85), fillColor],
                            startPoint: .leading,
                            endPoint: .trailing
                        )
                    )
                    .frame(width: max(activeHeight, filledWidth), height: activeHeight)

                if showResident && !chapters.isEmpty {
                    ForEach(chapters) { chap in
                        let frac = (chap.startSeconds - range.lowerBound) / span
                        if frac > 0.01 && frac < 0.99 {
                            Rectangle()
                                .fill(Color.black.opacity(0.65))
                                .frame(width: 2, height: activeHeight)
                                .offset(x: frac * width)
                        }
                    }
                }

                let thumbSize: CGFloat = (isHoveringTrack || isDragging) ? 12 : 8.0
                Circle()
                    .fill(Color.white)
                    .frame(width: thumbSize, height: thumbSize)
                    .shadow(color: .black.opacity(0.45), radius: 4, x: 0, y: 1)
                    .offset(x: min(max(filledWidth - thumbSize / 2, 0), max(0, width - thumbSize)))
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            .contentShape(Rectangle())
            .animation(reduceMotion ? nil : .spring(duration: 0.16), value: isHoveringTrack)
            .animation(reduceMotion ? nil : .spring(duration: 0.14), value: isDragging)
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        if !isDragging {
                            isDragging = true
                            onInteractionChange?(true)
                        }
                        let x = min(max(value.location.x, 0), width)
                        let sec = range.lowerBound + Double(x / width) * span
                        dragValue = sec
                        hoverX = x
                        hoverSeconds = sec
                        scheduleThumbnail(at: sec)
                    }
                    .onEnded { value in
                        let x = min(max(value.location.x, 0), width)
                        let sec = range.lowerBound + Double(x / width) * span
                        dragValue = sec
                        pendingSeekTarget = sec
                        pendingSeekSetAt = Date()
                        isDragging = false
                        onInteractionChange?(isHoveringTrack)
                        onSeek(sec)
                    }
            )
            .onContinuousHover { phase in
                switch phase {
                case .active(let loc):
                    if !isHoveringTrack {
                        isHoveringTrack = true
                        onInteractionChange?(true)
                    }
                    let x = min(max(loc.x, 0), width)
                    let sec = range.lowerBound + Double(x / width) * span
                    hoverX = x
                    hoverSeconds = sec
                    scheduleThumbnail(at: sec)
                case .ended:
                    isHoveringTrack = false
                    if !isDragging {
                        onInteractionChange?(false)
                        thumbTask?.cancel()
                        thumbTask = nil
                        hoverX = nil
                        hoverSeconds = nil
                        hoverThumbnail = nil
                        Task { await engine.releaseScrubPreviewDecoders() }
                    }
                }
            }
            .overlay(alignment: .topLeading) {
                if let hx = hoverX, let sec = hoverSeconds, (isHoveringTrack || isDragging) {
                    let hoveredChapter = chapters.last(where: { $0.startSeconds <= sec })?.name
                    let thumbW: CGFloat = isCompact ? 132 : 168
                    let thumbH: CGFloat = isCompact ? 74 : 95
                    let cardWidth: CGFloat = hoverThumbnail != nil ? (thumbW + 12) : (hoveredChapter != nil ? 136 : 70)
                    let offsetX = min(max(hx - cardWidth / 2, 0), max(0, width - cardWidth))

                    VStack(spacing: 4) {
                        if let cgImage = hoverThumbnail {
                            Image(decorative: cgImage, scale: 1.0)
                                .resizable()
                                .aspectRatio(contentMode: .fill)
                                .frame(width: thumbW, height: thumbH)
                                .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                        }
                        if let chapName = hoveredChapter, !chapName.isEmpty {
                            Text(chapName)
                                .font(.caption2.weight(.medium))
                                .foregroundStyle(.white.opacity(0.85))
                                .lineLimit(1)
                        }
                        Text(isLive
                            ? "-\(TimeFormatting.playbackTime(max(0, range.upperBound - sec)))"
                            : TimeFormatting.playbackTime(sec))
                            .font(.caption2.monospacedDigit().weight(.bold))
                            .foregroundStyle(.white)
                    }
                    .padding(6)
                    .frame(width: cardWidth)
                    .prismGlassHUD(cornerRadius: 11)
                    .offset(
                        x: offsetX,
                        y: hoverThumbnail != nil
                            ? -(thumbH + (hoveredChapter != nil ? 52 : 36))
                            : -38
                    )
                    .allowsHitTesting(false)
                }
            }
        }
        .frame(height: 15)
    }

    private func scheduleThumbnail(at seconds: Double) {
        guard engine.supportsCacheBackedStills else { return }
        thumbTask?.cancel()
        thumbTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(60))
            guard !Task.isCancelled else { return }
            let img = await engine.scrubThumbnail(atSeconds: seconds, maxWidth: 240)
            guard !Task.isCancelled else { return }
            hoverThumbnail = img
        }
    }

    private var liveStatusBadge: some View {
        HStack(spacing: 4) {
            Circle()
                .fill(Color.red)
                .frame(width: 6, height: 6)
            Text("LIVE")
                .font(.system(size: 9.5, weight: .bold, design: .rounded))
                .tracking(0.6)
        }
        .foregroundStyle(.white)
        .padding(.horizontal, isCompact ? 7 : 8.5)
        .padding(.vertical, 2.5)
        .background { Capsule().fill(Color.red.opacity(0.30)) }
        .overlay { Capsule().strokeBorder(Color.red.opacity(0.72), lineWidth: 0.75) }
        .fixedSize(horizontal: true, vertical: false)
    }
}

// MARK: - Sleek Custom Volume Bar

struct CinemaVolumeBar: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let value: Float
    let width: CGFloat
    let onChange: (Float) -> Void

    @State private var isHovered: Bool = false

    var body: some View {
        GeometryReader { geo in
            let w = max(geo.size.width, 1)
            let frac = CGFloat(min(max(value, 0), 1))
            let barH: CGFloat = isHovered ? 6.0 : 4.2

            ZStack(alignment: .leading) {
                Capsule()
                    .fill(Color.white.opacity(0.22))
                    .frame(height: barH)
                Capsule()
                    .fill(Color.white.opacity(0.92))
                    .frame(width: max(barH, w * frac), height: barH)
                if isHovered {
                    Circle()
                        .fill(Color.white)
                        .frame(width: 10.5, height: 10.5)
                        .shadow(color: .black.opacity(0.4), radius: 3)
                        .offset(x: min(max(w * frac - 5.25, 0), max(0, w - 10.5)))
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            .contentShape(Rectangle())
            .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: isHovered)
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { drag in
                        let pct = Float(min(max(drag.location.x / w, 0), 1))
                        onChange(pct)
                    }
            )
            .onHover { isHovered = $0 }
        }
        .frame(width: width, height: 20)
    }
}

// MARK: - Isolated Auto-Next Episode Countdown

struct AutoNextEpisodeOverlay: View {
    @ObservedObject var clock: PlaybackClock
    let player: PlayerController
    let enabled: Bool
    let maxWidth: CGFloat

    @State private var hasTriggeredAutoAdvance: Bool = false

    var body: some View {
        let nextEp = player.nextEpisode
        let remaining = player.duration > 30 ? max(0, player.duration - clock.currentTime) : .infinity
        let shouldShow = enabled
            && !player.upNextCountdownDismissed
            && nextEp != nil
            && (player.playbackState == .ended || remaining <= 15)

        Group {
            if shouldShow, let next = nextEp {
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 8) {
                        Image(systemName: "play.square.stack.fill")
                            .foregroundStyle(Color.accentColor)
                        Text("UP NEXT")
                            .font(.caption2.weight(.bold))
                            .tracking(0.8)
                            .foregroundStyle(.white.opacity(0.75))
                        Spacer()
                        if remaining.isFinite && remaining > 0.5 && player.playbackState != .ended {
                            Text("in \(Int(ceil(remaining)))s")
                                .font(.caption.monospacedDigit().weight(.semibold))
                                .foregroundStyle(.white)
                        }
                    }

                    Text("S\(next.seasonNumber)E\(next.episodeNumber) · \(next.name)")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.white)
                        .lineLimit(2)

                    HStack(spacing: 8) {
                        Button("Play Now", systemImage: "play.fill") {
                            hasTriggeredAutoAdvance = true
                            player.playNextEpisode()
                        }
                        .prismGlassButton(prominent: true)

                        Button("Cancel") {
                            player.upNextCountdownDismissed = true
                        }
                        .prismGlassButton()
                    }
                }
                .padding(14)
                .frame(width: min(280, max(200, maxWidth)))
                .prismGlassHUD(cornerRadius: 16)
                .transition(.move(edge: .trailing).combined(with: .opacity))
            }
        }
        .onChange(of: player.currentItem?.itemID) { _, _ in
            hasTriggeredAutoAdvance = false
        }
        .onChange(of: player.playbackState) { _, newState in
            if newState == .ended, enabled, !player.upNextCountdownDismissed,
               player.nextEpisode != nil, !hasTriggeredAutoAdvance {
                hasTriggeredAutoAdvance = true
                player.playNextEpisode()
            }
        }
    }
}

struct PlayerOSDBezelView: View {
    let osd: PlayerOSDMessage
    var maxWidth: CGFloat = 420

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: osd.symbol)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(.white)
            VStack(alignment: .leading, spacing: 2) {
                Text(osd.title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                if let sub = osd.subtitle {
                    Text(sub)
                        .font(.caption)
                        .foregroundStyle(.white.opacity(0.75))
                        .lineLimit(1)
                }
                if let prog = osd.progress {
                    let frac = min(max(prog, 0), 1)
                    ZStack(alignment: .leading) {
                        Capsule().fill(Color.white.opacity(0.22))
                        Capsule()
                            .fill(Color.white)
                            .scaleEffect(x: max(0.03, frac), y: 1, anchor: .leading)
                    }
                    .frame(width: 106, height: 4)
                    .clipShape(Capsule())
                    .padding(.top, 2)
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
        .fixedSize(horizontal: false, vertical: true)
        .prismGlassHUD(cornerRadius: 14)
        .frame(maxWidth: maxWidth)
    }
}

/// Isolated 10 Hz clock leaf that surfaces a Liquid Glass "Skip Intro" / "Skip Recap"
/// capsule only while playback sits inside a skippable chapter span.
struct SkipIntroOverlayPill: View {
    @ObservedObject var clock: PlaybackClock
    let chapters: [ChapterInfo]
    let onSkip: (Double) -> Void

    private var activeOffer: IntroSkipOffer? {
        let spans = chapters.map {
            MediaChapterSpan(
                startSeconds: $0.startSeconds,
                endSeconds: $0.startSeconds + $0.durationSeconds,
                title: $0.name
            )
        }
        return IntroOutroPolicy.introSkipOffer(currentTime: clock.currentTime, chapters: spans)
    }

    var body: some View {
        if let offer = activeOffer {
            Button {
                onSkip(offer.targetSeconds)
            } label: {
                HStack(spacing: 6) {
                    Text(offer.label)
                        .font(.callout.weight(.semibold))
                    Image(systemName: "forward.fill")
                        .font(.caption.weight(.bold))
                }
                .foregroundStyle(.white)
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .glassEffect(.regular.interactive(), in: .capsule)
            }
            .buttonStyle(.plain)
            .shadow(color: .black.opacity(0.4), radius: 8, y: 2)
            .transition(.opacity.combined(with: .move(edge: .trailing)))
        }
    }
}

