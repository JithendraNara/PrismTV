import AetherEngine
import AppKit
import PrismTVCore
import StalkerKit
import SwiftUI

extension CinemaPlayerView {
    // MARK: - Signature Overlays (OSD Bezel, Numeric Tuner, Stats for Nerds, Dark Tuning Card, Shortcuts)

    func osdPill(_ osd: PlayerOSDMessage, maxWidth: CGFloat) -> some View {
        PlayerOSDBezelView(osd: osd, maxWidth: maxWidth)
    }

    var numericChannelOSD: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text("CH \(app.numericChannelBuffer)")
                    .font(.system(size: 22, weight: .bold, design: .rounded).monospacedDigit())
                    .foregroundStyle(.white)
                if let match = app.numericMatchedChannel {
                    Text(match.name)
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.white.opacity(0.82))
                        .lineLimit(1)
                } else {
                    Text("No matching channel")
                        .font(.caption)
                        .foregroundStyle(.white.opacity(0.55))
                }
            }
            if let match = app.numericMatchedChannel {
                CachedArtworkView(urlString: match.logo, fallbackText: match.name, fallbackSymbol: "tv")
                    .frame(width: 40, height: 28)
                    .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .prismGlassHUD(cornerRadius: 15)
    }

    func statsForNerdsCard(safeLayout: CinemaStageSafeLayout) -> some View {
        let cardWidth = safeLayout.popoverWidth(preferred: 344)
        let maxBodyHeight = safeLayout.maxPopoverHeight

        let content = VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label("Stats for Nerds", systemImage: "waveform.path.ecg")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(.white)
                Spacer()
                Button("Retune") {
                    Task { await player.retryCurrentItem() }
                }
                .font(.caption2.weight(.semibold))
                .foregroundStyle(.white)
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background { Capsule().fill(Color.accentColor.opacity(0.85)) }
                .buttonStyle(.plain)

                Button {
                    prismAnimate(reduceMotion, .easeInOut(duration: 0.14)) {
                        player.showStatsOverlay = false
                    }
                } label: {
                    Image(systemName: "xmark")
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(.white.opacity(0.7))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Close Stats for Nerds")
                .help("Close Stats for Nerds")
            }

            Divider().overlay { Color.white.opacity(0.14) }

            let dims = player.effectiveVideoSize
            let resText: String = {
                if dims.width > 0 && dims.height > 0 {
                    if let fps = player.sourceFrameRate, fps > 1 {
                        return "\(dims.width)×\(dims.height) @ \(TelemetryFormatting.fps(fps, decimals: 2))"
                    }
                    return "\(dims.width)×\(dims.height)"
                }
                return "—"
            }()

            let tel = player.liveTelemetry
            Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 4) {
                statRow("Resolution", resText)
                statRow("Scan / Motion", player.scanAndMotionSummary)
                statRow("Upscaler", player.upscaleDetailSummary, maxLines: 2)
                statRow("Dynamic Range", String(describing: player.videoFormat).uppercased())
                statRow("Video Codec", player.sourceVideoCodec.isEmpty ? "—" : player.sourceVideoCodec.uppercased())
                if let instant = tel?.instantBitrateMbps ?? tel?.averageBitrateMbps, instant > 0 {
                    let avgPart = tel?.averageBitrateMbps.map { " (avg \(TelemetryFormatting.decimal($0)))" } ?? ""
                    statRow("Live Bitrate", "\(TelemetryFormatting.mbps(instant))\(avgPart)")
                } else if player.sourceVideoBitrate > 0 {
                    statRow("Bitrate", TelemetryFormatting.mbps(Double(player.sourceVideoBitrate) / 1_000_000))
                }
                if let netMbps = tel?.networkThroughputMbps, netMbps > 0 {
                    statRow("CDN Speed", TelemetryFormatting.mbps(netMbps))
                }
                if let obsFps = tel?.observedFps, obsFps > 0 {
                    statRow("Rendered FPS", TelemetryFormatting.fps(obsFps, decimals: 1))
                }
                if let dropped = tel?.droppedFrameCount {
                    statRow("Dropped", "\(dropped) frames")
                }
                statRow("Video Decoder", player.activeVideoDecoder.isEmpty ? "—" : player.activeVideoDecoder)
                statRow("Audio", "\(String(describing: player.audioDelivery)) · \(player.activeAudioDecoder.isEmpty ? "—" : player.activeAudioDecoder)")
                statRow("Route", String(describing: player.videoRoute))
                if player.currentItem?.isLive == true {
                    let behind = player.engine.clock.behindLiveSeconds
                    let behindText = behind > 0.2 ? " · -\(TelemetryFormatting.seconds(behind)) edge" : ""
                    statRow("Live Cushion", "Auto \(Int(player.activeLiveBuffer.cushionSeconds.rounded()))s · \(player.activeLiveBuffer.reason)\(behindText)")
                    let host = player.resolvedStream?.url.host ?? "—"
                    statRow("Server", "\(player.activeServerIndex + 1)/\(player.totalServerCount) · \(host)")
                } else {
                    statRow("Host", player.resolvedStream?.url.host ?? "—")
                }
                statRow("DSP / Sync", "\(player.audioShapingState.rawValue) · \(Int((player.audioDelaySeconds * 1000).rounded())) ms")
                if let rss = tel?.rssMb, rss > 0 {
                    statRow("Memory / Retunes", "\(rss) MB · \(player.retuneCount) retunes")
                } else {
                    statRow("Retunes", "\(player.retuneCount)")
                }
            }

            if !player.bitrateHistoryMbps.isEmpty {
                Divider().overlay { Color.white.opacity(0.14) }
                bitrateSparklineView(samples: player.bitrateHistoryMbps)
            }
        }
        .padding(14)

        return ViewThatFits(in: .vertical) {
            content
                .frame(width: cardWidth)
                .fixedSize(horizontal: false, vertical: true)
                .prismGlassHUD(cornerRadius: 16)

            ScrollView(.vertical) {
                content
            }
            .scrollIndicators(.hidden)
            .frame(width: cardWidth, height: maxBodyHeight)
            .prismGlassHUD(cornerRadius: 16)
        }
    }

    func bitrateSparklineView(samples: [Double]) -> some View {
        let peak = max(samples.max() ?? 1.0, 1.0)
        let latest = samples.last ?? 0
        return VStack(alignment: .leading, spacing: 5) {
            HStack {
                Text("Bitrate History (24s)")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.white.opacity(0.62))
                Spacer()
                Text("\(TelemetryFormatting.mbps(latest)) · peak \(TelemetryFormatting.decimal(peak))")
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.white.opacity(0.84))
            }

            HStack(alignment: .bottom, spacing: 2.5) {
                ForEach(0..<24, id: \.self) { idx in
                    let offset = 24 - samples.count
                    let sampleIdx = idx - offset
                    let val = sampleIdx >= 0 ? samples[sampleIdx] : 0
                    let frac = min(max(val / peak, sampleIdx >= 0 ? 0.12 : 0.05), 1.0)
                    RoundedRectangle(cornerRadius: 2, style: .continuous)
                        .fill(
                            sampleIdx >= 0
                                ? AnyShapeStyle(LinearGradient(
                                    colors: [Color.cyan.opacity(0.85), Color.accentColor],
                                    startPoint: .bottom,
                                    endPoint: .top
                                ))
                                : AnyShapeStyle(Color.white.opacity(0.10))
                        )
                        .frame(maxWidth: .infinity)
                        .frame(height: max(2, 24 * frac))
                }
            }
            .frame(height: 26, alignment: .bottom)
        }
    }

    @ViewBuilder
    func teletextPageMenuItem(page: Int?, title: String) -> some View {
        Button {
            player.setTeletextPage(page)
        } label: {
            if player.teletextPage == page {
                Label(title, systemImage: "checkmark")
            } else {
                Text(title)
            }
        }
    }

    func statRow(_ label: String, _ value: String, maxLines: Int = 1) -> some View {
        GridRow {
            Text(label)
                .font(.caption2)
                .foregroundStyle(.white.opacity(0.58))
            Text(value)
                .font(.caption2.monospaced())
                .foregroundStyle(.white.opacity(0.92))
                .lineLimit(maxLines)
                .truncationMode(.middle)
                .fixedSize(horizontal: false, vertical: maxLines > 1)
        }
    }

    // MARK: - Live AI & Metal Upscaler Studio Card & Interactive 60fps Split-Screen Wipe

    func upscaleSplitCompareOverlay(safeLayout: CinemaStageSafeLayout) -> some View {
        let stageSize = safeLayout.stageSize
        let clamped = min(max(player.upscaleSplitFraction, 0.08), 0.92)
        let splitX = (stageSize.width * clamped).rounded()
        let hasTopBanner = player.osdMessage != nil || player.recordingNotice != nil || player.snapshotNotice != nil
        let labelTop: CGFloat = safeLayout.popoverTopInset + (hasTopBanner ? 48 : 0)

        return ZStack(alignment: .topLeading) {
            // Vertical luminous divider line
            Rectangle()
                .fill(
                    LinearGradient(
                        colors: [Color.white.opacity(0.65), Color.cyan, Color.white.opacity(0.65)],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                )
                .frame(width: 1.5, height: stageSize.height)
                .shadow(color: .black.opacity(0.75), radius: 4, x: 0, y: 0)
                .position(x: splitX, y: stageSize.height / 2)
                .allowsHitTesting(false)

            // Flanking ORIGINAL / active engine floating badges
            HStack(spacing: 0) {
                HStack {
                    Spacer(minLength: 6)
                    Text("ORIGINAL")
                        .font(.system(size: 9.5, weight: .bold, design: .rounded))
                        .tracking(0.8)
                        .foregroundStyle(.white.opacity(0.92))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background { Capsule().fill(Color.black.opacity(0.66)) }
                        .overlay { Capsule().strokeBorder(Color.white.opacity(0.24), lineWidth: 0.75) }
                        .padding(.trailing, 10)
                }
                .frame(width: max(84, splitX), alignment: .trailing)

                HStack(spacing: 6) {
                    Text(player.upscaleSplitBadgeLabel)
                        .font(.system(size: 9.5, weight: .bold, design: .rounded))
                        .tracking(0.8)
                        .foregroundStyle(.white)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background { Capsule().fill(Color.cyan.opacity(0.72)) }
                        .overlay { Capsule().strokeBorder(Color.white.opacity(0.36), lineWidth: 0.75) }

                    Button {
                        prismAnimate(reduceMotion, .easeInOut(duration: 0.16)) {
                            player.setUpscaleCompareMode(.off, showOSD: false)
                        }
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 9, weight: .bold))
                            .foregroundStyle(.white)
                            .frame(width: 20, height: 20)
                            .background { Circle().fill(Color.black.opacity(0.68)) }
                            .overlay { Circle().strokeBorder(Color.white.opacity(0.25), lineWidth: 0.75) }
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Exit Split Compare")
                    .help("Exit Split Compare (Shift+U)")

                    Spacer(minLength: 6)
                }
                .padding(.leading, 10)
                .frame(width: max(120, stageSize.width - splitX), alignment: .leading)
            }
            .padding(.top, labelTop)

            // Full-height 28pt tactile drag strip + center circular glass grip
            ZStack {
                Color.clear
                    .frame(width: 28, height: stageSize.height)
                    .contentShape(Rectangle())

                Circle()
                    .fill(Color.black.opacity(0.72))
                    .frame(width: 30, height: 30)
                    .overlay {
                        Circle().strokeBorder(Color.cyan.opacity(0.92), lineWidth: 1.25)
                    }
                    .overlay {
                        Image(systemName: "arrow.left.and.right")
                            .font(.system(size: 11, weight: .bold))
                            .foregroundStyle(.white)
                    }
                    .shadow(color: .black.opacity(0.65), radius: 8, x: 0, y: 2)
            }
            .position(x: splitX, y: stageSize.height / 2)
            .gesture(
                DragGesture(minimumDistance: 0, coordinateSpace: .named("prismSplitStage"))
                    .onChanged { value in
                        let frac = min(max(value.location.x / max(stageSize.width, 1), 0.08), 0.92)
                        player.upscaleSplitFraction = frac
                    }
            )
            .onHover { hovering in
                if hovering && !splitHandleCursorPushed {
                    NSCursor.resizeLeftRight.push()
                    splitHandleCursorPushed = true
                } else if !hovering && splitHandleCursorPushed {
                    NSCursor.pop()
                    splitHandleCursorPushed = false
                }
            }
            .onDisappear {
                if splitHandleCursorPushed {
                    NSCursor.pop()
                    splitHandleCursorPushed = false
                }
            }
        }
        .coordinateSpace(.named("prismSplitStage"))
        .frame(width: stageSize.width, height: stageSize.height)
    }

    func upscaleStudioCard(safeLayout: CinemaStageSafeLayout) -> some View {
        let cardWidth = safeLayout.popoverWidth(preferred: 344)
        let maxBodyHeight = safeLayout.maxPopoverHeight
        let pipeline = player.upscalePipelineSummary
        let isHDRProtected = (player.videoFormat != .sdr)

        let bodyContent = VStack(alignment: .leading, spacing: 11) {
            HStack(spacing: 8) {
                Label("Clarity & Picture", systemImage: "wand.and.sparkles")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.white)
                Spacer()
                if !player.pictureCalibration.isNeutral {
                    microBadge("CAL", tint: .orange.opacity(0.8))
                }
                if let badge = player.clarityHUDMicroBadge {
                    microBadge(badge, tint: .cyan.opacity(0.72))
                }
                Button {
                    prismAnimate(reduceMotion, .easeInOut(duration: 0.14)) {
                        player.showUpscalePopover = false
                    }
                } label: {
                    Image(systemName: "xmark")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(.white.opacity(0.72))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Close Upscaler Studio")
                .help("Close Upscaler Studio")
            }

            HStack(spacing: 5) {
                studioTabButton(title: "Upscaler", index: 0, systemImage: "wand.and.sparkles")
                studioTabButton(title: "Picture", index: 1, systemImage: "paintpalette.fill")
            }

            if player.upscaleStudioTab == 0 {
                // Live Signal Pipeline Readout Card
                VStack(alignment: .leading, spacing: 5) {
                    HStack(spacing: 6) {
                        Text("SOURCE")
                            .font(.system(size: 8.5, weight: .bold, design: .rounded))
                            .tracking(0.6)
                            .foregroundStyle(.white.opacity(0.48))
                            .frame(width: 48, alignment: .leading)
                        Text(pipeline.source)
                            .font(.caption2.monospaced().weight(.medium))
                            .foregroundStyle(.white.opacity(0.84))
                            .lineLimit(1)
                    }
                    HStack(spacing: 6) {
                        Text("OUTPUT")
                            .font(.system(size: 8.5, weight: .bold, design: .rounded))
                            .tracking(0.6)
                            .foregroundStyle(.cyan.opacity(0.9))
                            .frame(width: 48, alignment: .leading)
                        Text(pipeline.output)
                            .font(.caption2.monospaced().weight(.semibold))
                            .foregroundStyle(.white)
                            .lineLimit(2)
                    }
                }
                .padding(9)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(Color.white.opacity(0.06))
                }
                .overlay {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(Color.cyan.opacity(0.24), lineWidth: 0.75)
                }

                // 4 Tactile Upscaler Presets (2x2 Grid)
                VStack(alignment: .leading, spacing: 6) {
                    Text("UPSCALE ENGINE PRESET")
                        .font(.system(size: 9, weight: .bold, design: .rounded))
                        .tracking(0.7)
                        .foregroundStyle(.white.opacity(0.5))

                    LazyVGrid(columns: [GridItem(.flexible(), spacing: 6), GridItem(.flexible(), spacing: 6)], spacing: 6) {
                        upscalePresetButton(mode: .crystalPro, title: "Neural Pro", subtitle: "FSRCNNX 2×", icon: "sparkles.tv")
                        upscalePresetButton(mode: .balanced, title: "Cinema EWA", subtitle: "Jinc + Sigmoid", icon: "film")
                        upscalePresetButton(mode: .animeLineArt, title: "Anime 2×", subtitle: "Animation Only", icon: "cpu")
                        upscalePresetButton(mode: .nativeBypass, title: "Original", subtitle: "Bypass Off", icon: "slash.circle")
                    }
                }

                Divider().overlay { Color.white.opacity(0.12) }

                // 3 Real-Time 60fps WindowServer GPU Sliders (Zero Stream Reload)
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text("REAL-TIME GPU DETAIL (0MS LIVE)")
                            .font(.system(size: 9, weight: .bold, design: .rounded))
                            .tracking(0.7)
                            .foregroundStyle(.white.opacity(0.5))
                        Spacer()
                        if player.customVideoEnhancerOverride {
                            Button("Reset") {
                                player.resetVideoEnhancerToPreset()
                                app.preferences.videoEnhancer = player.videoEnhancer
                                app.preferences.customVideoEnhancerOverride = false
                                app.savePreferences()
                            }
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.cyan)
                            .buttonStyle(.plain)
                        }
                    }

                    if isHDRProtected {
                        Label("HDR / Dolby Vision active: GPU tone filter bypassed to preserve full EDR brightness.", systemImage: "sun.max.fill")
                            .font(.caption2)
                            .foregroundStyle(.orange.opacity(0.9))
                    } else {
                        enhancerSliderRow(
                            title: "RCAS Clarity",
                            value: $app[enhancerChannel: \.sharpness]
                        )

                        enhancerSliderRow(
                            title: "Anti-Banding",
                            value: $app[enhancerChannel: \.microContrast]
                        )

                        enhancerSliderRow(
                            title: "Vibrancy",
                            value: $app[enhancerChannel: \.denoiseAndPop]
                        )
                    }
                }
            } else {
                pictureCalibrationSection(isHDRProtected: isHDRProtected)
            }

            Divider().overlay { Color.white.opacity(0.12) }

            // Interactive Live A/B Visual Proof Selector
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("LIVE A/B COMPARE (SHIFT+U)")
                        .font(.system(size: 9, weight: .bold, design: .rounded))
                        .tracking(0.7)
                        .foregroundStyle(.white.opacity(0.5))
                    Spacer()
                }

                HStack(spacing: 5) {
                    ForEach(LiveUpscaleCompareMode.allCases, id: \.self) { mode in
                        let selected = player.upscaleCompareMode == mode
                        Button {
                            prismAnimate(reduceMotion, .easeInOut(duration: 0.14)) {
                                player.setUpscaleCompareMode(mode, showOSD: false)
                            }
                        } label: {
                            Text(mode.shortLabel)
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(selected ? .white : .white.opacity(0.72))
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 5.5)
                                .background {
                                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                                        .fill(selected ? Color.cyan.opacity(0.78) : Color.white.opacity(0.08))
                                }
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
        .padding(14)

        return ViewThatFits(in: .vertical) {
            bodyContent
                .frame(width: cardWidth)
                .fixedSize(horizontal: false, vertical: true)
                .prismGlassHUD(cornerRadius: 16)

            ScrollView(.vertical) {
                bodyContent
            }
            .scrollIndicators(.hidden)
            .frame(width: cardWidth, height: maxBodyHeight)
            .prismGlassHUD(cornerRadius: 16)
        }
    }

    func upscalePresetButton(
        mode: PrismPreferences.LiveClarityMode,
        title: String,
        subtitle: String,
        icon: String
    ) -> some View {
        let selected = player.liveClarityMode == mode && !player.customVideoEnhancerOverride
        return Button {
            app.preferences.liveClarityMode = mode
            app.preferences.customVideoEnhancerOverride = false
            app.preferences.videoEnhancer = .preset(for: mode)
            app.savePreferences()
            player.setLiveClarityMode(mode)
        } label: {
            HStack(spacing: 7) {
                Image(systemName: icon)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(selected ? .white : .cyan.opacity(0.85))
                    .frame(width: 16)
                VStack(alignment: .leading, spacing: 1) {
                    Text(title)
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                    Text(subtitle)
                        .font(.system(size: 9.5))
                        .foregroundStyle(selected ? .white.opacity(0.86) : .white.opacity(0.55))
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 7)
            .background {
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(selected ? Color.cyan.opacity(0.72) : Color.white.opacity(0.07))
            }
            .overlay {
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .strokeBorder(selected ? Color.white.opacity(0.32) : Color.white.opacity(0.10), lineWidth: 0.75)
            }
        }
        .buttonStyle(.plain)
    }

    func enhancerSliderRow(title: String, value: Binding<Double>) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                Text(title)
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(.white.opacity(0.86))
                Spacer()
                Text("\(Int((value.wrappedValue * 100).rounded()))%")
                    .font(.caption2.monospacedDigit().weight(.semibold))
                    .foregroundStyle(.cyan.opacity(0.95))
            }
            Slider(value: value, in: 0.0...1.0, step: 0.02)
                .controlSize(.mini)
                .tint(.cyan)
        }
    }

    private func studioTabButton(title: String, index: Int, systemImage: String) -> some View {
        let selected = player.upscaleStudioTab == index
        return Button {
            prismAnimate(reduceMotion, .easeInOut(duration: 0.14)) {
                player.upscaleStudioTab = index
            }
        } label: {
            Label(title, systemImage: systemImage)
                .font(.caption2.weight(.semibold))
                .foregroundStyle(selected ? .white : .white.opacity(0.68))
                .frame(maxWidth: .infinity)
                .padding(.vertical, 5.5)
                .background {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(selected ? Color.cyan.opacity(0.68) : Color.white.opacity(0.07))
                }
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder
    private func pictureCalibrationSection(isHDRProtected: Bool) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(player.currentItem?.isLive == true ? "CHANNEL PICTURE CALIBRATION" : "PICTURE CALIBRATION")
                    .font(.system(size: 9, weight: .bold, design: .rounded))
                    .tracking(0.7)
                    .foregroundStyle(.white.opacity(0.5))
                Spacer()
                if !player.pictureCalibration.isNeutral {
                    Button("Reset Picture") {
                        player.resetPictureCalibration()
                    }
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.orange)
                    .buttonStyle(.plain)
                }
            }

            if isHDRProtected {
                Label("HDR / Dolby Vision active: GPU tone calibration bypassed to preserve full EDR range.", systemImage: "sun.max.fill")
                    .font(.caption2)
                    .foregroundStyle(.orange.opacity(0.9))
            } else {
                LazyVGrid(columns: [GridItem(.flexible(), spacing: 5), GridItem(.flexible(), spacing: 5)], spacing: 5) {
                    ForEach(PictureCalibration.Preset.allCases) { preset in
                        let isActive = player.pictureCalibration == preset.calibration
                        Button {
                            player.applyPicturePreset(preset)
                        } label: {
                            Text(preset.title)
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(.white)
                                .lineLimit(1)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 5)
                                .background {
                                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                                        .fill(isActive ? Color.orange.opacity(0.72) : Color.white.opacity(0.07))
                                }
                        }
                        .buttonStyle(.plain)
                    }
                }

                Divider().overlay { Color.white.opacity(0.12) }

                calibrationSliderRow(
                    title: "Brightness",
                    valueText: TelemetryFormatting.decimal(player.pictureCalibration.brightness * 100, decimals: 0) + "%",
                    range: -0.25...0.25,
                    step: 0.01,
                    binding: Binding(
                        get: { player.pictureCalibration.brightness },
                        set: { val in
                            var cal = player.pictureCalibration
                            cal.brightness = val
                            player.setPictureCalibration(cal)
                        }
                    )
                )
                calibrationSliderRow(
                    title: "Contrast",
                    valueText: TelemetryFormatting.decimal(player.pictureCalibration.contrast, decimals: 2) + "×",
                    range: 0.75...1.35,
                    step: 0.02,
                    binding: Binding(
                        get: { player.pictureCalibration.contrast },
                        set: { val in
                            var cal = player.pictureCalibration
                            cal.contrast = val
                            player.setPictureCalibration(cal)
                        }
                    )
                )
                calibrationSliderRow(
                    title: "Saturation",
                    valueText: TelemetryFormatting.decimal(player.pictureCalibration.saturation * 100, decimals: 0) + "%",
                    range: 0.0...1.60,
                    step: 0.02,
                    binding: Binding(
                        get: { player.pictureCalibration.saturation },
                        set: { val in
                            var cal = player.pictureCalibration
                            cal.saturation = val
                            player.setPictureCalibration(cal)
                        }
                    )
                )
                calibrationSliderRow(
                    title: "Gamma",
                    valueText: TelemetryFormatting.decimal(player.pictureCalibration.gamma, decimals: 2),
                    range: 0.70...1.45,
                    step: 0.02,
                    binding: Binding(
                        get: { player.pictureCalibration.gamma },
                        set: { val in
                            var cal = player.pictureCalibration
                            cal.gamma = val
                            player.setPictureCalibration(cal)
                        }
                    )
                )
                calibrationSliderRow(
                    title: "Warmth",
                    valueText: TelemetryFormatting.decimal(player.pictureCalibration.warmth * 100, decimals: 0),
                    range: -1.0...1.0,
                    step: 0.05,
                    binding: Binding(
                        get: { player.pictureCalibration.warmth },
                        set: { val in
                            var cal = player.pictureCalibration
                            cal.warmth = val
                            player.setPictureCalibration(cal)
                        }
                    )
                )

                if player.currentItem?.isLive == true {
                    Text("Saved automatically per channel.")
                        .font(.system(size: 10))
                        .foregroundStyle(.white.opacity(0.45))
                }
            }
        }
    }

    private func calibrationSliderRow(
        title: String,
        valueText: String,
        range: ClosedRange<Double>,
        step: Double,
        binding: Binding<Double>
    ) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                Text(title)
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(.white.opacity(0.86))
                Spacer()
                Text(valueText)
                    .font(.caption2.monospacedDigit().weight(.semibold))
                    .foregroundStyle(.orange.opacity(0.95))
            }
            Slider(value: binding, in: range, step: step)
                .controlSize(.mini)
                .tint(.orange)
        }
    }

    func broadcastTuningCard(item: NowPlayingItem, safeLayout: CinemaStageSafeLayout) -> some View {
        let cardWidth = safeLayout.popoverWidth(preferred: 330)
        let maxBodyHeight = safeLayout.maxPopoverHeight

        let content = VStack(alignment: .leading, spacing: 11) {
            HStack {
                Label("Broadcast Tuning", systemImage: "slider.horizontal.3")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.white)
                Spacer()
                if player.audioShapingState == .applied {
                    microBadge("DSP Active", tint: .green.opacity(0.75))
                }
                Button {
                    prismAnimate(reduceMotion, .easeInOut(duration: 0.14)) {
                        player.showTuningPopover = false
                    }
                } label: {
                    Image(systemName: "xmark")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(.white.opacity(0.7))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Close Broadcast Tuning")
                .help("Close Broadcast Tuning")
            }

            Divider().overlay { Color.white.opacity(0.14) }

            if !item.isRadio {
                VStack(alignment: .leading, spacing: 5) {
                    HStack {
                        Text("Picture Clarity")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(.white.opacity(0.88))
                        Spacer()
                        Picker("Picture Clarity", selection: $app.liveClarityModeOSDBinding) {
                            ForEach(PrismPreferences.LiveClarityMode.allCases, id: \.self) { mode in
                                Text(mode.shortLabel).tag(mode)
                            }
                        }
                        .labelsHidden()
                        .frame(width: 136)
                    }
                    Text("\(player.upscaleDetailSummary) · \(player.scanAndMotionSummary)")
                        .font(.caption2)
                        .foregroundStyle(.white.opacity(0.62))
                        .lineLimit(2)
                }

                HStack {
                    HStack(spacing: 5) {
                        Text("Cinema Crop")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(.white.opacity(0.88))
                        if player.isDetectingAutoCrop {
                            ProgressView()
                                .controlSize(.mini)
                                .tint(.white)
                        }
                    }
                    Spacer()
                    Picker("Cinema Crop", selection: Bindable(player).pictureCropBinding) {
                        ForEach(PictureCropMode.allCases) { mode in
                            Text(mode.shortLabel).tag(mode)
                        }
                    }
                    .labelsHidden()
                    .frame(width: 136)
                }

                if item.isLive {
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 6) {
                            Text("Live Buffer")
                                .font(.caption.weight(.medium))
                                .foregroundStyle(.white.opacity(0.88))
                            Spacer()
                            if player.activeLiveBuffer.isElevatedAboveBaseline,
                               case .channel(let ch) = item {
                                Button("Reset") {
                                    app.resetAdaptiveBuffer(channelID: ch.id, serverIndex: player.activeServerIndex)
                                }
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(Color.accentColor)
                                .buttonStyle(.plain)
                            }
                            Text(player.liveBufferStatusLabel)
                                .font(.caption2.monospacedDigit().weight(.semibold))
                                .foregroundStyle(.white.opacity(0.88))
                                .padding(.horizontal, 7)
                                .padding(.vertical, 2.5)
                                .background { Capsule().fill(Color.white.opacity(0.10)) }
                        }
                        Text("Adapts automatically per channel & server · \(player.activeLiveBuffer.reason)")
                            .font(.caption2)
                            .foregroundStyle(.white.opacity(0.62))
                    }
                }

                Divider().overlay { Color.white.opacity(0.14) }
            }

            VStack(alignment: .leading, spacing: 5) {
                HStack {
                    Text("Audio Sync Delay")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.white.opacity(0.88))
                    Spacer()
                    let ms = Int((player.audioDelaySeconds * 1000).rounded())
                    Text(TelemetryFormatting.signedMilliseconds(ms))
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.white.opacity(0.72))
                    if ms != 0 {
                        Button("Reset") { player.setAudioDelay(0) }
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(Color.accentColor)
                            .buttonStyle(.plain)
                    }
                }
                Slider(
                    value: Bindable(player).audioDelayBinding,
                    in: -0.5...0.5,
                    step: 0.025
                )
                .tint(.accentColor)
            }

            Divider().overlay { Color.white.opacity(0.14) }

            Toggle(isOn: Bindable(player).nightModeBinding) {
                Text("Night Mode & Loudness Normalization")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.white.opacity(0.92))
            }
            .toggleStyle(.switch)
            .controlSize(.small)

            if item.isRadio, let summary = player.engine.normalizationGainReport?.summary {
                Text(summary)
                    .font(.caption2.monospaced())
                    .foregroundStyle(.white.opacity(0.62))
            }

            if !item.isRadio {
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text("Dialogue Boost")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(.white.opacity(0.88))
                        Spacer()
                        Text(TelemetryFormatting.decibels(player.dialogueBoostDB))
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.white.opacity(0.72))
                    }
                    Slider(
                        value: Bindable(player).dialogueBoostBinding,
                        in: 0...12,
                        step: 1
                    )
                    .tint(.accentColor)
                }

                Divider().overlay { Color.white.opacity(0.14) }

                Button {
                    prismAnimate(reduceMotion, .easeInOut(duration: 0.16)) {
                        player.toggleSubtitleStudio(tab: 0)
                    }
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "captions.bubble.fill")
                            .foregroundStyle(.cyan)
                        Text("Subtitle Studio & AI Translate…")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.white)
                        Spacer()
                        Text("⌥S")
                            .font(.caption2.monospaced().weight(.semibold))
                            .foregroundStyle(.white.opacity(0.6))
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 7)
                    .background {
                        RoundedRectangle(cornerRadius: 9, style: .continuous)
                            .fill(Color.white.opacity(0.09))
                    }
                }
                .buttonStyle(.plain)
            }
        }
        .padding(14)

        return ViewThatFits(in: .vertical) {
            content
                .frame(width: cardWidth)
                .fixedSize(horizontal: false, vertical: true)
                .prismGlassHUD(cornerRadius: 16)

            ScrollView(.vertical) {
                content
            }
            .scrollIndicators(.hidden)
            .frame(width: cardWidth, height: maxBodyHeight)
            .prismGlassHUD(cornerRadius: 16)
        }
    }

    func keyboardShortcutsCard(stageSize: CGSize) -> some View {
        let twoColumn = stageSize.width >= 630
        let cardWidth = min(twoColumn ? 640 : 420, max(250, stageSize.width - 28))
        let maxCardHeight = max(200, stageSize.height - 32)

        let leftColumn = VStack(alignment: .leading, spacing: 14) {
            shortcutSection("Playback & Seeking", items: [
                ("Space / K", "Play or Pause"),
                ("← / → or J / L", "Skip ±\(app.preferences.skipIntervalSeconds) seconds"),
                ("R / Shift + R", "Instant Replay -15s / -30s"),
                (", / .", "Frame Step Back / Forward"),
                ("Shift + ← / →", "Skip ±1 minute"),
                ("Opt + ← / →", "Chapter or ±5 seconds"),
                ("0 - 9", "Jump to 0%-90% (VOD)"),
                ("[ / ] / \\", "Speed down / up / reset (VOD)"),
                ("↑ / ↓ or Scroll", "Adjust Volume ±5%"),
                ("M", "Mute / Unmute"),
            ])

            shortcutSection("Audio, Subtitles & Video", items: [
                ("A", "Cycle Audio Track"),
                ("S / C", "Cycle Subtitles / CC"),
                ("Option + S", "Subtitle Studio & AI Translate"),
                ("Shift + S", "Toggle Subtitles On/Off"),
                ("Shift + [ / ]", "Subtitle Sync -/+50ms"),
                ("Shift + C", "Copy Subtitle / OCR Text"),
                ("V / Z", "Cycle Aspect Ratio"),
                ("Shift + V", "Cycle Cinema Crop"),
                ("Shift + P", "Save PNG Snapshot"),
                ("U", "Cycle Live Upscale Preset"),
                ("Shift + U", "Live A/B Split Wipe Compare"),
            ])
        }

        let rightColumn = VStack(alignment: .leading, spacing: 14) {
            shortcutSection("Live TV & Zapping", items: [
                ("0 - 9", "Direct Channel Number"),
                ("[ / ] or PgUp/Dn", "Previous / Next Channel"),
                ("B / Backspace", "Last Channel Recall"),
                ("H", "Switch Stream Server"),
                ("G / E", "Channel & EPG Zapper"),
                ("Shift + G", "Catch-Up Archive"),
                ("D", "Toggle Favorite"),
                ("Cmd + L", "Jump to Live Edge"),
            ])

            shortcutSection("Window & Navigation", items: [
                ("T / F", "Theatre Mode / Fullscreen"),
                ("P", "Floating PiP"),
                ("I", "Stats for Nerds HUD"),
                ("Cmd + K", "Global Spotlight Search"),
                ("Cmd + 0 - 7", "On Now & Sidebar Tabs"),
                ("Esc", "Dismiss / Dock PiP / Exit"),
            ])

            shortcutSection("Mini-Player & PiP", items: [
                ("Drag", "Move & 4-Corner Snap"),
                ("Cmd + Drag", "Free Placement"),
                ("Corner / Pinch", "Aspect-Locked Resize"),
            ])

            shortcutSection("Gamepad / Couch Mode", items: [
                ("A / B", "Play-Pause / Back-Dismiss"),
                ("X / Y", "Subtitles / Zapper or Fav"),
                ("LB / RB", "Replay-Live (or Skip)"),
                ("D-Pad", "Zap Live · Step Paused"),
                ("L / R Stick", "Scrub Seek / Volume"),
                ("Menu / Opt", "Theatre / Stats HUD"),
            ])
        }

        let body = VStack(alignment: .leading, spacing: 14) {
            HStack {
                Label("Keyboard Shortcuts", systemImage: "keyboard")
                    .font(.headline)
                    .foregroundStyle(.white)
                Spacer()
                Button {
                    prismAnimate(reduceMotion, .easeInOut(duration: 0.16)) {
                        player.showShortcutsOverlay = false
                    }
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.title3)
                        .foregroundStyle(.white.opacity(0.75))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Close Keyboard Shortcuts")
                .help("Close Keyboard Shortcuts")
            }

            Divider().overlay { Color.white.opacity(0.16) }

            if twoColumn {
                HStack(alignment: .top, spacing: 24) {
                    leftColumn.frame(maxWidth: .infinity, alignment: .leading)
                    rightColumn.frame(maxWidth: .infinity, alignment: .leading)
                }
            } else {
                VStack(alignment: .leading, spacing: 14) {
                    leftColumn
                    rightColumn
                }
            }
        }
        .padding(18)

        return ViewThatFits(in: .vertical) {
            body
                .frame(width: cardWidth)
                .fixedSize(horizontal: false, vertical: true)
                .prismFloatingCinemaBar(cornerRadius: 20)

            ScrollView(.vertical) {
                body
            }
            .scrollIndicators(.hidden)
            .frame(width: cardWidth, height: maxCardHeight)
            .prismFloatingCinemaBar(cornerRadius: 20)
        }
    }

    func shortcutSection(_ title: String, items: [(String, String)]) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(title.uppercased())
                .font(.caption2.weight(.bold))
                .tracking(0.8)
                .foregroundStyle(.white.opacity(0.5))
            ForEach(items, id: \.0) { key, desc in
                HStack {
                    Text(desc)
                        .font(.caption)
                        .foregroundStyle(.white.opacity(0.88))
                    Spacer(minLength: 8)
                    Text(key)
                        .font(.caption2.monospaced().weight(.semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 6.5)
                        .padding(.vertical, 2)
                        .background {
                            RoundedRectangle(cornerRadius: 5.5, style: .continuous)
                                .fill(Color.white.opacity(0.14))
                        }
                        .overlay {
                            RoundedRectangle(cornerRadius: 5.5, style: .continuous)
                                .strokeBorder(Color.white.opacity(0.18), lineWidth: 0.6)
                        }
                }
            }
        }
    }

    @ViewBuilder
    func sleepTimerSubmenu(item: NowPlayingItem) -> some View {
        let label = player.formattedSleepTimerRemaining.map { "Sleep Timer (\($0))" } ?? "Sleep Timer"
        Menu(label, systemImage: player.sleepTimerTargetDate != nil ? "moon.zzz.fill" : "moon.zzz") {
            ForEach([15, 30, 60, 90], id: \.self) { mins in
                Button("\(mins) Minutes") {
                    player.setSleepTimer(minutes: mins)
                }
            }
            if case .channel(let ch) = item,
               let prog = app.currentProgram(for: ch.id),
               prog.endTime > Date().addingTimeInterval(30) {
                Divider()
                Button("End of \"\(prog.title)\"") {
                    player.setSleepTimerEndOfProgram(endDate: prog.endTime, programTitle: prog.title)
                }
            }
            if player.sleepTimerTargetDate != nil {
                Divider()
                Button("Extend +15 Minutes", systemImage: "plus.circle") {
                    player.extendSleepTimer(byMinutes: 15)
                }
                Button("Cancel Sleep Timer", systemImage: "xmark.circle", role: .destructive) {
                    player.cancelSleepTimer()
                }
            }
        }
    }

}
