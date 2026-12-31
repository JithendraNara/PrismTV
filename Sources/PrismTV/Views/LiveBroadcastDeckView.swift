import PrismTVCore
import StalkerKit
import SwiftUI

enum LiveBroadcastDeckMode: Equatable {
    case compact
    case expandedSchedule
    case pureCinema
}

/// Architectural Cinema-First Live Broadcast Console docked below the embedded video stage in `LiveTVView`.
/// Defaults to a sleek `116pt` compact strip so 80%+ of vertical height goes to live video, while surfacing:
/// - 1-click higher-quality sibling feed upgrades (e.g. `Switch to 4K` / `1080p`)
/// - Direct `Upscale 4K+` studio button and 1-click `A/B` live split-screen compare
/// - Inline sibling quality variant pills, server mirror switching, and anti-buffer controls
/// - Now Airing + Up Next EPG with instant expansion to full schedule or 38pt Pure Cinema strip.
struct LiveBroadcastDeckView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let app: AppModel
    let channel: StalkerChannel
    @Binding var deckMode: LiveBroadcastDeckMode
    var showChannelListRestoreButton: Bool = false
    var onRestoreChannelList: (() -> Void)? = nil

    private var player: PlayerController { app.player }

    private var variants: [ChannelVariant] {
        app.siblingQualityVariants(for: channel)
    }

    private var upgradeCandidate: ChannelVariant? {
        app.bestSiblingUpgrade(for: channel)
    }

    private var upcomingPrograms: [StalkerEPGProgram] {
        app.upcomingProgramsWithSiblingFallback(for: channel, limit: 6)
    }

    private var liveProgram: StalkerEPGProgram? {
        upcomingPrograms.first(where: { $0.isLive() })
    }

    private var nextPrograms: [StalkerEPGProgram] {
        upcomingPrograms.filter { !$0.isLive() }
    }

    private var telemetrySummary: String? {
        var parts: [String] = []
        let dims = player.effectiveVideoSize
        if dims.width > 0 && dims.height > 0 {
            parts.append("\(dims.width)×\(dims.height)")
        } else if let res = player.resolutionBadge {
            parts.append(res)
        }
        if !player.sourceVideoCodec.isEmpty {
            parts.append(player.sourceVideoCodec.uppercased())
        }
        if let fps = player.highFrameRateBadge {
            parts.append(fps)
        } else if let outFPS = player.effectiveOutputFPS {
            parts.append(TelemetryFormatting.fpsCaps(outFPS))
        }
        if let mbps = player.liveTelemetry?.instantBitrateMbps ?? player.liveTelemetry?.averageBitrateMbps, mbps > 0.1 {
            parts.append(TelemetryFormatting.mbps(mbps, decimals: 1))
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    var body: some View {
        GeometryReader { geo in
            let w = max(geo.size.width, 1)

            VStack(spacing: 0) {
                topControlStrip(stageWidth: w)

                if deckMode == .compact {
                    Divider()
                        .overlay { Color.white.opacity(0.07) }
                    compactConsoleBody(stageWidth: w)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                } else if deckMode == .expandedSchedule {
                    Divider()
                        .overlay { Color.white.opacity(0.07) }
                    expandedScheduleBody
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                }
            }
            .frame(width: w, height: geo.size.height, alignment: .top)
        }
        .background(Color(red: 0.047, green: 0.055, blue: 0.075))
        .overlay(alignment: .top) {
            Rectangle()
                .fill(Color.white.opacity(0.09))
                .frame(height: 0.75)
        }
        .environment(\.colorScheme, .dark)
    }

    // MARK: - Top Control & Signal Bar (38-40pt)

    private func topControlStrip(stageWidth: CGFloat) -> some View {
        let isCompactWidth = stageWidth < 560
        let upscaleActive = player.showUpscalePopover
            || player.upscaleCompareMode == .splitWipe
            || (player.liveClarityMode != .nativeBypass && player.upscaleCompareMode != .originalFull)

        return HStack(spacing: 7) {
            if showChannelListRestoreButton, let onRestoreChannelList {
                Button(action: onRestoreChannelList) {
                    Image(systemName: "sidebar.left")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.white.opacity(0.86))
                        .frame(width: 24, height: 24)
                        .background {
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .fill(Color.white.opacity(0.08))
                        }
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Show Channel List")
                .help("Show Channel List")
            }

            CachedArtworkView(
                urlString: channel.logo,
                fallbackText: channel.name,
                fallbackSymbol: "tv"
            )
            .frame(width: 28, height: 20)
            .clipShape(RoundedRectangle(cornerRadius: 4.5, style: .continuous))
            .background {
                RoundedRectangle(cornerRadius: 4.5, style: .continuous)
                    .fill(Color.white.opacity(0.07))
            }

            HStack(spacing: 5) {
                Text("#\(channel.number)")
                    .font(.caption2.monospacedDigit().weight(.semibold))
                    .foregroundStyle(.white.opacity(0.46))
                    .fixedSize(horizontal: true, vertical: false)

                Text(app.displayName(for: channel))
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.white.opacity(0.95))
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            .layoutPriority(1)

            if let upgrade = upgradeCandidate {
                Button {
                    app.playChannel(upgrade.channel)
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "arrow.up.right.video.fill")
                            .font(.system(size: 9.5, weight: .bold))
                        Text(isCompactWidth ? upgrade.badgeLabel : "Switch to \(upgrade.badgeLabel)")
                            .font(.system(size: 10, weight: .bold, design: .rounded))
                            .lineLimit(1)
                    }
                    .foregroundStyle(.black)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3.5)
                    .background {
                        Capsule().fill(
                            LinearGradient(
                                colors: [Color.cyan, Color(red: 0.45, green: 0.92, blue: 1.0)],
                                startPoint: .leading,
                                endPoint: .trailing
                            )
                        )
                    }
                }
                .buttonStyle(.plain)
                .fixedSize(horizontal: true, vertical: false)
                .help("Upgrade to higher-quality sibling feed: \(upgrade.channel.name)")
            } else if deckMode == .pureCinema, let now = liveProgram, !isCompactWidth {
                Text("· \(now.title)")
                    .font(.caption2)
                    .foregroundStyle(.white.opacity(0.58))
                    .lineLimit(1)
                    .truncationMode(.tail)
            }

            Spacer(minLength: 4)

            // Direct Live Upscaler & A/B Split Compare Pill Cluster
            HStack(spacing: 3) {
                Button {
                    prismAnimate(reduceMotion, .easeInOut(duration: 0.16)) {
                        player.toggleUpscalePopover()
                    }
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "wand.and.sparkles")
                            .font(.system(size: 9.5, weight: .semibold))
                        Text(isCompactWidth ? "AI" : (player.clarityHUDMicroBadge ?? "Upscale"))
                            .font(.system(size: 9.5, weight: .bold, design: .rounded))
                            .lineLimit(1)
                    }
                    .foregroundStyle(upscaleActive ? .white : .white.opacity(0.74))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3.5)
                    .background {
                        Capsule().fill(
                            player.showUpscalePopover
                                ? Color.cyan.opacity(0.82)
                                : (upscaleActive ? Color.cyan.opacity(0.24) : Color.white.opacity(0.08))
                        )
                    }
                    .overlay {
                        Capsule().strokeBorder(
                            upscaleActive ? Color.cyan.opacity(0.58) : Color.white.opacity(0.10),
                            lineWidth: 0.65
                        )
                    }
                }
                .buttonStyle(.plain)
                .fixedSize(horizontal: true, vertical: false)
                .help("Open Upscale Studio (U cycles mode · Shift+U A/B)")

                Button {
                    prismAnimate(reduceMotion, .easeInOut(duration: 0.14)) {
                        player.toggleUpscaleSplitCompare()
                    }
                } label: {
                    Text("A/B")
                        .font(.system(size: 9, weight: .bold, design: .rounded))
                        .foregroundStyle(player.upscaleCompareMode == .splitWipe ? .black : .white.opacity(0.76))
                        .padding(.horizontal, 6.5)
                        .padding(.vertical, 3.5)
                        .background {
                            Capsule().fill(
                                player.upscaleCompareMode == .splitWipe
                                    ? Color.cyan
                                    : Color.white.opacity(0.08)
                            )
                        }
                }
                .buttonStyle(.plain)
                .fixedSize(horizontal: true, vertical: false)
                .help("Toggle Live 60fps Split-Screen Compare: Bilinear Original vs Active Upscaler (Shift+U)")
            }

            if player.totalServerCount > 1 {
                serverMenu(compact: isCompactWidth)
            }

            HStack(spacing: 2.5) {
                if !isCompactWidth && channel.supportsCatchup {
                    Button {
                        app.catchupBrowserChannel = channel
                    } label: {
                        Image(systemName: "clock.arrow.trianglehead.counterclockwise.rotate.90")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.white.opacity(0.78))
                            .frame(width: 24, height: 24)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Catch-Up Archive")
                    .help("Catch-Up Archive (Shift+G)")
                }

                if !isCompactWidth {
                    Button {
                        app.assignToMultiView(channel: channel, slotIndex: nil, switchToSection: true)
                    } label: {
                        Image(systemName: "rectangle.split.2x2")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.white.opacity(0.78))
                            .frame(width: 24, height: 24)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Open in Multi-View")
                    .help("Open in Multi-View")
                }

                Button {
                    app.toggleFloatingPiP()
                } label: {
                    Image(systemName: player.pip.isFloatingPanelActive ? "pip.exit" : "pip.enter")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(player.pip.isFloatingPanelActive ? Color.cyan : .white.opacity(0.78))
                        .frame(width: 24, height: 24)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(player.pip.isFloatingPanelActive ? "Dock Floating Picture in Picture" : "Borderless Floating Picture in Picture")
                .help("Borderless Floating PiP")

                Button {
                    prismAnimate(reduceMotion, .easeInOut(duration: 0.2)) {
                        player.isTheatreMode = true
                    }
                } label: {
                    Image(systemName: "rectangle.inset.filled")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.white.opacity(0.78))
                        .frame(width: 24, height: 24)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Theatre Mode")
                .help("Theatre Mode (T)")

                Button {
                    prismAnimate(reduceMotion, .spring(duration: 0.22)) {
                        switch deckMode {
                        case .compact:
                            deckMode = .expandedSchedule
                        case .expandedSchedule:
                            deckMode = .pureCinema
                        case .pureCinema:
                            deckMode = .compact
                        }
                    }
                } label: {
                    Image(systemName: deckModeIcon)
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(.white.opacity(0.8))
                        .frame(width: 24, height: 24)
                        .background {
                            Circle().fill(Color.white.opacity(0.08))
                        }
                }
                .buttonStyle(.plain)
                .help(deckModeHelpText)
            }
            .fixedSize(horizontal: true, vertical: false)
        }
        .padding(.horizontal, 12)
        .frame(height: deckMode == .pureCinema ? 38 : 40)
    }

    private var deckModeIcon: String {
        switch deckMode {
        case .compact: return "chevron.up"
        case .expandedSchedule: return "chevron.down"
        case .pureCinema: return "chevron.up.chevron.down"
        }
    }

    private var deckModeHelpText: String {
        switch deckMode {
        case .compact: return "Expand Full Schedule & Feeds"
        case .expandedSchedule: return "Minimize to Pure Cinema Strip"
        case .pureCinema: return "Restore Broadcast Console"
        }
    }

    private func serverMenu(compact: Bool) -> some View {
        Menu {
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
            Button("Hop to Next Server (H)", systemImage: "arrow.triangle.2.circlepath") {
                player.hopToNextStreamServer()
            }
        } label: {
            HStack(spacing: 3) {
                Image(systemName: "server.rack")
                    .font(.system(size: 9, weight: .semibold))
                Text(compact
                    ? "\(player.activeServerIndex + 1)/\(player.totalServerCount)"
                    : "SRV \(player.activeServerIndex + 1)/\(player.totalServerCount)")
                    .font(.system(size: 9.5, weight: .bold, design: .rounded).monospacedDigit())
            }
            .foregroundStyle(.white.opacity(0.86))
            .padding(.horizontal, 7)
            .padding(.vertical, 3.5)
            .background { Capsule().fill(Color.white.opacity(0.09)) }
        }
        .menuStyle(.button)
        .buttonStyle(.borderless)
        .menuIndicator(.hidden)
        .fixedSize(horizontal: true, vertical: false)
        .help("Switch Stream Server (H)")
    }

    // MARK: - Sleek Compact Studio Console (~76pt body -> 80%+ Vertical Stage Priority)

    private func compactConsoleBody(stageWidth: CGFloat) -> some View {
        Group {
            if let now = liveProgram {
                HStack(spacing: 12) {
                    // Left Zone: ON NOW + Progress + Inline Sibling Feeds
                    VStack(alignment: .leading, spacing: 5) {
                        TimelineView(.periodic(from: .now, by: 30)) { context in
                            let nowDate = context.date
                            let minsLeft = max(1, Int(ceil(now.endTime.timeIntervalSince(nowDate) / 60)))
                            let frac = min(max(now.progress(at: nowDate), 0), 1)
                            HStack(spacing: 6) {
                                Text("ON NOW")
                                    .font(.system(size: 8.5, weight: .bold, design: .rounded))
                                    .tracking(0.6)
                                    .foregroundStyle(.white)
                                    .padding(.horizontal, 5.5)
                                    .padding(.vertical, 1.5)
                                    .background { Capsule().fill(Color.red) }
                                    .fixedSize(horizontal: true, vertical: false)

                                Text(now.title)
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.white.opacity(0.95))
                                    .lineLimit(1)
                                    .truncationMode(.tail)

                                Spacer(minLength: 4)

                                Text("\(minsLeft)m left")
                                    .font(.caption2.monospacedDigit())
                                    .foregroundStyle(.white.opacity(0.5))
                                    .fixedSize(horizontal: true, vertical: false)

                                if channel.supportsCatchup {
                                    Button {
                                        app.playCatchup(program: now, channel: channel)
                                    } label: {
                                        Label("Restart", systemImage: "backward.end.alt.fill")
                                            .font(.system(size: 9.5, weight: .semibold))
                                            .foregroundStyle(.white)
                                            .padding(.horizontal, 7)
                                            .padding(.vertical, 2.5)
                                            .background { Capsule().fill(Color.accentColor.opacity(0.85)) }
                                    }
                                    .buttonStyle(.plain)
                                    .fixedSize(horizontal: true, vertical: false)
                                }
                            }

                            ZStack(alignment: .leading) {
                                Capsule()
                                    .fill(Color.white.opacity(0.11))
                                Rectangle()
                                    .fill(
                                        LinearGradient(
                                            colors: [Color.accentColor, Color.cyan],
                                            startPoint: .leading,
                                            endPoint: .trailing
                                        )
                                    )
                                    .scaleEffect(x: max(0.02, frac), y: 1, anchor: .leading)
                            }
                            .frame(height: 3.5)
                            .clipShape(.capsule)
                        }

                        HStack(spacing: 8) {
                            Text(TimeFormatting.timeRange(now.startTime, now.endTime))
                                .font(.caption2.monospacedDigit())
                                .foregroundStyle(.white.opacity(0.46))
                                .fixedSize(horizontal: true, vertical: false)

                            if let summary = telemetrySummary {
                                Text("· \(summary)")
                                    .font(.caption2.monospacedDigit())
                                    .foregroundStyle(.white.opacity(0.55))
                                    .lineLimit(1)
                                    .truncationMode(.tail)
                            }

                            Spacer(minLength: 4)

                            if variants.count > 1 {
                                compactFeedPills
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)

                    // Right Zone: UP NEXT preview (on stages >= 540pt)
                    if stageWidth >= 540, let next = nextPrograms.first {
                        Rectangle()
                            .fill(Color.white.opacity(0.08))
                            .frame(width: 1, height: 48)

                        VStack(alignment: .leading, spacing: 4) {
                            HStack(spacing: 5) {
                                Text("NEXT")
                                    .font(.system(size: 8.5, weight: .bold, design: .rounded))
                                    .tracking(0.6)
                                    .foregroundStyle(.white.opacity(0.48))
                                Text(TimeFormatting.shortClock(next.startTime))
                                    .font(.caption2.monospacedDigit())
                                    .foregroundStyle(.white.opacity(0.58))
                                Spacer(minLength: 4)
                                let hasAlert = app.hasReminder(channelID: channel.id, programID: next.id)
                                Button {
                                    app.toggleReminder(program: next, channel: channel)
                                } label: {
                                    Image(systemName: hasAlert ? "bell.fill" : "bell")
                                        .font(.system(size: 10, weight: .semibold))
                                        .foregroundStyle(hasAlert ? .orange : .white.opacity(0.62))
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel(hasAlert ? "Cancel kickoff alert" : "Notify before \(next.title)")
                                .help(hasAlert ? "Cancel kickoff alert" : "Notify 2 minutes before \(next.title) starts")
                                Button("Schedule") {
                                    prismAnimate(reduceMotion, .spring(duration: 0.22)) {
                                        deckMode = .expandedSchedule
                                    }
                                }
                                .buttonStyle(.plain)
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(.cyan.opacity(0.9))
                            }

                            Text(next.title)
                                .font(.caption.weight(.medium))
                                .foregroundStyle(.white.opacity(0.84))
                                .lineLimit(1)
                                .truncationMode(.tail)

                            Button("Open Full TV Guide") {
                                app.selectedSection = .guide
                            }
                            .buttonStyle(.plain)
                            .font(.caption2)
                            .foregroundStyle(.white.opacity(0.46))
                        }
                        .frame(width: min(240, max(168, stageWidth * 0.32)), alignment: .leading)
                    }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 9)
            } else {
                // Clean Signal Telemetry + Anti-Buffer + Sibling Feeds strip when channel has no EPG
                VStack(alignment: .leading, spacing: 7) {
                    HStack(spacing: 8) {
                        Circle()
                            .fill(player.isBuffering ? Color.orange : Color.green)
                            .frame(width: 6, height: 6)

                        let pipeline = player.upscalePipelineSummary
                        Text(pipeline.source)
                            .font(.caption2.monospaced().weight(.medium))
                            .foregroundStyle(.white.opacity(0.78))
                            .lineLimit(1)

                        Image(systemName: "arrow.right")
                            .font(.system(size: 8.5, weight: .bold))
                            .foregroundStyle(.cyan.opacity(0.8))

                        Text(pipeline.output)
                            .font(.caption2.monospaced().weight(.semibold))
                            .foregroundStyle(.cyan.opacity(0.95))
                            .lineLimit(1)
                            .truncationMode(.tail)

                        Spacer(minLength: 6)

                        if variants.count > 1 {
                            compactFeedPills
                        }
                    }

                    HStack(spacing: 10) {
                        autoBufferBadge
                        Spacer(minLength: 4)
                        Button("Open TV Guide") {
                            app.selectedSection = .guide
                        }
                        .buttonStyle(.plain)
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(.cyan.opacity(0.88))
                    }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 9)
            }
        }
    }

    // MARK: - Expanded Full Schedule Mode

    private var expandedScheduleBody: some View {
        ScrollView(.vertical) {
            VStack(alignment: .leading, spacing: 11) {
                HStack(spacing: 8) {
                    if variants.count > 1 {
                        qualityVariantPills
                    }
                    Spacer(minLength: 6)
                    if let summary = telemetrySummary {
                        HStack(spacing: 5) {
                            Circle()
                                .fill(player.isBuffering ? Color.orange : Color.green)
                                .frame(width: 5.5, height: 5.5)
                            Text(summary)
                                .font(.caption2.monospacedDigit().weight(.medium))
                                .foregroundStyle(.white.opacity(0.74))
                                .lineLimit(1)
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3.5)
                        .background { Capsule().fill(Color.white.opacity(0.06)) }
                    }
                }

                if let now = liveProgram {
                    VStack(alignment: .leading, spacing: 7) {
                        HStack(spacing: 7) {
                            Text("ON NOW")
                                .font(.system(size: 9, weight: .bold, design: .rounded))
                                .tracking(0.6)
                                .foregroundStyle(.white)
                                .padding(.horizontal, 6.5)
                                .padding(.vertical, 2)
                                .background { Capsule().fill(Color.red) }

                            Text(TimeFormatting.timeRange(now.startTime, now.endTime))
                                .font(.caption2.monospacedDigit().weight(.medium))
                                .foregroundStyle(.white.opacity(0.62))

                            let minsLeft = max(1, Int(ceil(now.endTime.timeIntervalSinceNow / 60)))
                            Text("· \(minsLeft)m left")
                                .font(.caption2.monospacedDigit())
                                .foregroundStyle(.white.opacity(0.5))

                            Spacer(minLength: 4)

                            if channel.supportsCatchup {
                                Button {
                                    app.playCatchup(program: now, channel: channel)
                                } label: {
                                    Label("Restart", systemImage: "backward.end.alt.fill")
                                        .font(.caption2.weight(.semibold))
                                        .foregroundStyle(.white)
                                        .padding(.horizontal, 8)
                                        .padding(.vertical, 3)
                                        .background { Capsule().fill(Color.accentColor.opacity(0.85)) }
                                }
                                .buttonStyle(.plain)
                            }
                        }

                        Text(now.title)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.white.opacity(0.96))
                            .lineLimit(2)

                        if let desc = now.description.nilIfBlank {
                            Text(desc)
                                .font(.caption)
                                .foregroundStyle(.white.opacity(0.62))
                                .lineLimit(2)
                        }

                        GeometryReader { geo in
                            let frac = min(max(now.progress(), 0), 1)
                            ZStack(alignment: .leading) {
                                Capsule()
                                    .fill(Color.white.opacity(0.12))
                                    .frame(height: 3.5)
                                Capsule()
                                    .fill(Color.cyan)
                                    .frame(width: max(4, geo.size.width * frac), height: 3.5)
                            }
                        }
                        .frame(height: 4)
                    }
                    .padding(11)
                    .background {
                        RoundedRectangle(cornerRadius: 11, style: .continuous)
                            .fill(Color.white.opacity(0.055))
                    }
                    .overlay {
                        RoundedRectangle(cornerRadius: 11, style: .continuous)
                            .strokeBorder(Color.white.opacity(0.10), lineWidth: 0.75)
                    }
                }

                if !nextPrograms.isEmpty {
                    VStack(alignment: .leading, spacing: 5) {
                        HStack {
                            Text("UP NEXT")
                                .font(.system(size: 9.5, weight: .bold, design: .rounded))
                                .tracking(0.8)
                                .foregroundStyle(.white.opacity(0.48))
                            Spacer()
                            Button("Open TV Guide") {
                                app.selectedSection = .guide
                            }
                            .buttonStyle(.plain)
                            .font(.caption2.weight(.medium))
                            .foregroundStyle(.cyan.opacity(0.9))
                        }

                        ForEach(nextPrograms.prefix(4)) { prog in
                            let hasAlert = app.hasReminder(channelID: channel.id, programID: prog.id)
                            HStack(spacing: 10) {
                                Text(TimeFormatting.shortClock(prog.startTime))
                                    .font(.caption2.monospacedDigit().weight(.semibold))
                                    .foregroundStyle(.white.opacity(0.58))
                                    .frame(width: 58, alignment: .leading)

                                Text(prog.title)
                                    .font(.caption.weight(.medium))
                                    .foregroundStyle(.white.opacity(0.88))
                                    .lineLimit(1)
                                    .truncationMode(.tail)

                                Spacer(minLength: 4)

                                Button {
                                    app.toggleReminder(program: prog, channel: channel)
                                } label: {
                                    Image(systemName: hasAlert ? "bell.fill" : "bell")
                                        .font(.caption2.weight(.semibold))
                                        .foregroundStyle(hasAlert ? .orange : .white.opacity(0.45))
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel(hasAlert ? "Cancel kickoff alert" : "Notify 2 minutes before start")
                                .help(hasAlert ? "Cancel kickoff alert" : "Notify 2 minutes before start")

                                Text(TimeFormatting.shortClock(prog.endTime))
                                    .font(.caption2.monospacedDigit())
                                    .foregroundStyle(.white.opacity(0.4))
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background {
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .fill(Color.white.opacity(0.035))
                            }
                        }
                    }
                }

                HStack(spacing: 10) {
                    autoBufferBadge
                    Spacer(minLength: 6)
                    Text(player.upscalePipelineSummary.output)
                        .font(.caption2.monospaced())
                        .foregroundStyle(.cyan.opacity(0.88))
                        .lineLimit(1)
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 11)
        }
        .scrollIndicators(.hidden)
    }

    // MARK: - Shared Controls

    private var compactFeedPills: some View {
        HStack(spacing: 4) {
            ForEach(variants.prefix(4)) { variant in
                let isActive = variant.channel.id == channel.id
                Button {
                    if !isActive {
                        app.playChannel(variant.channel)
                    }
                } label: {
                    Text(variant.badgeLabel)
                        .font(.system(size: 9, weight: .bold, design: .rounded))
                        .lineLimit(1)
                        .foregroundStyle(isActive ? .white : .white.opacity(0.72))
                        .padding(.horizontal, 6.5)
                        .padding(.vertical, 2.5)
                        .background {
                            Capsule().fill(isActive ? Color.accentColor : Color.white.opacity(0.09))
                        }
                }
                .buttonStyle(.plain)
                .help("Switch to \(variant.channel.name)")
            }
        }
        .fixedSize(horizontal: true, vertical: false)
    }

    private var qualityVariantPills: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 5) {
                Text("FEEDS")
                    .font(.system(size: 9, weight: .bold, design: .rounded))
                    .tracking(0.6)
                    .foregroundStyle(.white.opacity(0.45))

                ForEach(variants) { variant in
                    let isActive = variant.channel.id == channel.id
                    Button {
                        if !isActive {
                            app.playChannel(variant.channel)
                        }
                    } label: {
                        HStack(spacing: 4) {
                            if let status = variant.healthStatus {
                                Circle()
                                    .fill(status.indicatorColor)
                                    .frame(width: 5, height: 5)
                            }
                            Text(variant.badgeLabel)
                                .font(.system(size: 10, weight: .bold, design: .rounded))
                                .lineLimit(1)
                        }
                        .foregroundStyle(isActive ? .white : .white.opacity(0.78))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3.5)
                        .background {
                            Capsule().fill(isActive ? Color.accentColor : Color.white.opacity(0.09))
                        }
                        .overlay {
                            Capsule().strokeBorder(
                                isActive ? Color.white.opacity(0.26) : Color.white.opacity(0.10),
                                lineWidth: 0.65
                            )
                        }
                    }
                    .buttonStyle(.plain)
                    .help("Switch to \(variant.channel.name)")
                }
            }
        }
        .scrollIndicators(.hidden)
    }

    private var autoBufferBadge: some View {
        HStack(spacing: 4.5) {
            Image(systemName: "waveform.path.ecg")
                .font(.system(size: 9.5, weight: .semibold))
                .foregroundStyle(player.activeLiveBuffer.isElevatedAboveBaseline ? .orange : .cyan.opacity(0.9))
            Text(player.liveBufferStatusLabel)
                .font(.caption2.monospacedDigit().weight(.semibold))
                .foregroundStyle(.white.opacity(0.86))
                .lineLimit(1)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 3.5)
        .background {
            Capsule().fill(Color.white.opacity(0.08))
        }
        .overlay {
            Capsule().strokeBorder(Color.white.opacity(0.12), lineWidth: 0.6)
        }
        .help("Automatic live buffer (\(player.liveBufferDetailLabel)). Adapts per channel and server.")
    }
}
