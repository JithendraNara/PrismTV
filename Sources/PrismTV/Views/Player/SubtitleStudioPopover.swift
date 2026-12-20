import AetherEngine
import PrismTVCore
import StalkerKit
import SwiftUI

/// Floating Liquid Glass in-player Subtitle Studio:
/// Tab 0: On-Device AI Live Translate | Tab 1: Broadcast Appearance Studio | Tab 2: Tracks, OCR & Sync.
struct SubtitleStudioPopover: View {
    @Bindable var app: AppModel
    @Bindable var player: PlayerController
    let item: NowPlayingItem
    let safeLayout: CinemaStageSafeLayout
    let onOpenExternalSubtitlePanel: () -> Void
    let onClose: () -> Void

    @State private var previewHDRMode: Bool = false

    private var translator: SubtitleTranslationEngine { player.subtitleTranslator }

    var body: some View {
        let cardWidth = safeLayout.popoverWidth(preferred: 344)
        let tabBody = VStack(alignment: .leading, spacing: 11) {
            switch player.subtitleStudioTab {
            case 0:
                aiTranslateTab
            case 1:
                appearanceStudioTab
            default:
                tracksAndSyncTab
            }
        }
        .padding(.trailing, 2)

        let compactCard = VStack(alignment: .leading, spacing: 10) {
            headerRow

            Picker("", selection: $player.subtitleStudioTab) {
                Text("AI Translate").tag(0)
                Text("Style").tag(1)
                Text("Tracks & Sync").tag(2)
            }
            .pickerStyle(.segmented)
            .controlSize(.small)
            .labelsHidden()

            tabBody
        }
        .padding(14)

        let scrollableCard = VStack(alignment: .leading, spacing: 10) {
            headerRow

            Picker("", selection: $player.subtitleStudioTab) {
                Text("AI Translate").tag(0)
                Text("Style").tag(1)
                Text("Tracks & Sync").tag(2)
            }
            .pickerStyle(.segmented)
            .controlSize(.small)
            .labelsHidden()

            ScrollView(.vertical, showsIndicators: true) {
                tabBody
            }
        }
        .padding(14)

        return ViewThatFits(in: .vertical) {
            compactCard
                .frame(width: cardWidth)
                .fixedSize(horizontal: false, vertical: true)
                .prismGlassHUD(cornerRadius: 16)

            scrollableCard
                .frame(width: cardWidth, height: safeLayout.maxPopoverHeight)
                .prismGlassHUD(cornerRadius: 16)
        }
        .onAppear {
            previewHDRMode = player.isHDRContent
            translator.refreshSupportedLanguages()
            if app.preferences.subtitleTranslation.isEnabled && translator.status == .off {
                player.refreshSubtitleTranslation(
                    preferences: app.preferences.subtitleTranslation,
                    stripSDH: app.preferences.subtitleStyle.stripSDHAnnotations
                )
            }
        }
    }

    // MARK: - Header

    private var headerRow: some View {
        HStack(spacing: 8) {
            Label("Subtitle Studio", systemImage: "captions.bubble.fill")
                .font(.caption.weight(.bold))
                .foregroundStyle(.white)

            if app.preferences.subtitleTranslation.isEnabled {
                Text(translator.status.shortBadge)
                    .font(.system(size: 9.5, weight: .bold, design: .rounded))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 6.5)
                    .padding(.vertical, 2)
                    .background {
                        Capsule().fill(statusAccentColor.opacity(0.82))
                    }
            }

            Spacer()

            Button(action: onClose) {
                Image(systemName: "xmark")
                    .font(.caption2.weight(.bold))
                    .foregroundStyle(.white.opacity(0.72))
                    .frame(width: 20, height: 20)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Close Subtitle Studio")
            .help("Close Subtitle Studio (Esc)")
        }
    }

    private var statusAccentColor: Color {
        switch translator.status {
        case .ready, .translating: return .cyan
        case .needsDownload, .downloading: return .orange
        case .unsupported: return .red
        default: return .white.opacity(0.35)
        }
    }

    // MARK: - Tab 0: On-Device AI Translate

    @ViewBuilder
    private var aiTranslateTab: some View {
        VStack(alignment: .leading, spacing: 10) {
            Toggle(isOn: translationBinding(\.isEnabled)) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Live On-Device AI Translation")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.white)
                    Text("Private Apple Translation · Zero API keys · Works with OCR")
                        .font(.caption2)
                        .foregroundStyle(.white.opacity(0.60))
                }
            }
            .toggleStyle(.switch)
            .controlSize(.small)

            // Status Banner + 1-Click macOS Language Pack Download
            HStack(spacing: 8) {
                Circle()
                    .fill(statusAccentColor)
                    .frame(width: 7, height: 7)
                Text(translator.status.label)
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(.white.opacity(0.88))
                    .lineLimit(2)
                Spacer(minLength: 4)
                if translator.status.isNeedsDownload {
                    Button("Download") {
                        translator.requestLanguagePackDownload(
                            preferences: app.preferences.subtitleTranslation,
                            isLive: item.isLive
                        )
                    }
                    .font(.caption2.weight(.bold))
                    .foregroundStyle(.black)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 4)
                    .background { Capsule().fill(Color.orange) }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .background {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(Color.white.opacity(0.08))
            }

            // Source & Target Language Pickers
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("Source")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.white.opacity(0.72))
                    if app.preferences.subtitleTranslation.sourceLanguageCode == "auto",
                       let detected = translator.detectedSourceCode {
                        Text("Detected: \(SubtitleTranslationPreferences.displayName(for: detected))")
                            .font(.system(size: 9.5, weight: .semibold))
                            .foregroundStyle(.cyan)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 1.5)
                            .background { Capsule().fill(Color.cyan.opacity(0.18)) }
                    }
                    Spacer()
                    Picker("Source", selection: translationBinding(\.sourceLanguageCode)) {
                        Text("Auto-Detect").tag("auto")
                        ForEach(SubtitleTranslationPreferences.commonLanguages) { lang in
                            Text(lang.name).tag(lang.code)
                        }
                    }
                    .labelsHidden()
                    .controlSize(.small)
                    .frame(width: 158)
                }

                HStack {
                    Text("Translate To")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.white.opacity(0.72))
                    Spacer()
                    Picker("Target", selection: translationBinding(\.targetLanguageCode)) {
                        ForEach(SubtitleTranslationPreferences.commonLanguages) { lang in
                            Text(lang.name).tag(lang.code)
                        }
                    }
                    .labelsHidden()
                    .controlSize(.small)
                    .frame(width: 158)
                }
            }

            Divider().overlay { Color.white.opacity(0.12) }

            // Display Mode (Translated Only vs Dual Bilingual Stack)
            VStack(alignment: .leading, spacing: 5) {
                Text("Display Layout")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.white.opacity(0.72))
                Picker("Layout", selection: translationBinding(\.displayMode)) {
                    ForEach(SubtitleTranslationPreferences.DisplayMode.allCases, id: \.self) { mode in
                        Text(mode.displayName).tag(mode)
                    }
                }
                .pickerStyle(.segmented)
                .controlSize(.small)
                .labelsHidden()
            }

            // Strategy (macOS 26.4+ Low Latency vs High Fidelity)
            VStack(alignment: .leading, spacing: 5) {
                HStack {
                    Text("Translation Strategy")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.white.opacity(0.72))
                    Spacer()
                    Text(item.isLive ? "Live favors Low Latency" : "VOD favors High Fidelity")
                        .font(.system(size: 9.5))
                        .foregroundStyle(.white.opacity(0.50))
                }
                Picker("Strategy", selection: translationBinding(\.latencyMode)) {
                    ForEach(SubtitleTranslationPreferences.LatencyMode.allCases, id: \.self) { mode in
                        Text(mode.displayName).tag(mode)
                    }
                }
                .pickerStyle(.segmented)
                .controlSize(.small)
                .labelsHidden()
            }

            Divider().overlay { Color.white.opacity(0.12) }

            HStack(spacing: 8) {
                Text("Cached cues: \(translator.cachedCount)")
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.white.opacity(0.62))
                Spacer()
                if translator.cachedCount > 0 {
                    Button("Clear Cache") {
                        translator.clearCache()
                        player.refreshSubtitleTranslation(preferences: app.preferences.subtitleTranslation)
                    }
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.white.opacity(0.82))
                    .buttonStyle(.plain)
                }
            }

            HStack(spacing: 8) {
                Button {
                    app.showingOnlineSubtitlesSheet = true
                    onClose()
                } label: {
                    Label("Search Online…", systemImage: "globe.americas.fill")
                        .font(.caption2.weight(.semibold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 6)
                        .background { RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.white.opacity(0.12)) }
                }
                .buttonStyle(.plain)

                Button {
                    onOpenExternalSubtitlePanel()
                } label: {
                    Label("Load .srt/.ass…", systemImage: "doc.badge.plus")
                        .font(.caption2.weight(.semibold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 6)
                        .background { RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.white.opacity(0.12)) }
                }
                .buttonStyle(.plain)
            }
        }
    }

    // MARK: - Tab 1: Broadcast Appearance Studio

    @ViewBuilder
    private var appearanceStudioTab: some View {
        VStack(alignment: .leading, spacing: 10) {
            SubtitleStylePreviewView(
                style: app.preferences.subtitleStyle,
                basePointSize: app.preferences.subtitleSize.pointSize,
                translation: app.preferences.subtitleTranslation,
                isHDRPreview: previewHDRMode,
                height: 92
            )

            // Presets Row
            VStack(alignment: .leading, spacing: 5) {
                HStack {
                    Text("Broadcast Presets")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.white.opacity(0.72))
                    Spacer()
                    Toggle("HDR Preview", isOn: $previewHDRMode)
                        .toggleStyle(.checkbox)
                        .controlSize(.mini)
                        .font(.caption2)
                        .foregroundStyle(.white.opacity(0.72))
                }
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(SubtitleStylePreferences.StylePreset.allCases, id: \.self) { preset in
                            let selected = app.preferences.subtitleStyle.matchedPreset == preset
                            Button(preset.displayName) {
                                let prevSDH = app.preferences.subtitleStyle.stripSDHAnnotations
                                let prevTop = app.preferences.subtitleStyle.honorTopAlignmentTags
                                var next = SubtitleStylePreferences.preset(preset)
                                next.stripSDHAnnotations = prevSDH
                                next.honorTopAlignmentTags = prevTop
                                app.preferences.subtitleStyle = next
                                app.savePreferences()
                            }
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(selected ? .black : .white.opacity(0.9))
                            .padding(.horizontal, 9)
                            .padding(.vertical, 4.5)
                            .background {
                                Capsule().fill(selected ? Color.white : Color.white.opacity(0.13))
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }

            // Font Design & Weight
            HStack(spacing: 8) {
                Picker("Font", selection: styleBinding(\.fontDesign)) {
                    ForEach(SubtitleStylePreferences.FontDesign.allCases, id: \.self) { d in
                        Text(d.displayName).tag(d)
                    }
                }
                .controlSize(.small)
                .labelsHidden()

                Picker("Weight", selection: styleBinding(\.fontWeight)) {
                    ForEach(SubtitleStylePreferences.FontWeightChoice.allCases, id: \.self) { w in
                        Text(w.displayName).tag(w)
                    }
                }
                .controlSize(.small)
                .labelsHidden()
            }

            // Text Color Swatches
            HStack(spacing: 8) {
                Text("Color")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.white.opacity(0.72))
                Spacer()
                ForEach(SubtitleStylePreferences.TextColorPreset.allCases, id: \.self) { colorPreset in
                    let isSelected = app.preferences.subtitleStyle.textColor == colorPreset
                    Button {
                        app.preferences.subtitleStyle.textColor = colorPreset
                        app.savePreferences()
                    } label: {
                        Circle()
                            .fill(colorPreset.swiftUIColor)
                            .frame(width: 18, height: 18)
                            .overlay {
                                Circle().strokeBorder(isSelected ? Color.cyan : Color.white.opacity(0.35), lineWidth: isSelected ? 2.2 : 0.8)
                            }
                    }
                    .buttonStyle(.plain)
                    .help(colorPreset.displayName)
                }
            }

            // Edge & Background
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("Edge")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.65))
                    Picker("Edge", selection: styleBinding(\.edgeStyle)) {
                        ForEach(SubtitleStylePreferences.EdgeStyle.allCases, id: \.self) { edge in
                            Text(edge.displayName).tag(edge)
                        }
                    }
                    .controlSize(.small)
                    .labelsHidden()
                }
                VStack(alignment: .leading, spacing: 3) {
                    Text("Backdrop")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.65))
                    Picker("Backdrop", selection: styleBinding(\.backgroundStyle)) {
                        ForEach(SubtitleStylePreferences.BackgroundStyle.allCases, id: \.self) { bg in
                            Text(bg.displayName).tag(bg)
                        }
                    }
                    .controlSize(.small)
                    .labelsHidden()
                }
            }

            // Sliders: Scale, Backdrop Opacity, Bottom Offset, HDR Dimming
            compactSlider(
                title: "Text Scale",
                value: styleBinding(\.fontScale),
                range: 0.70...1.60,
                display: "\(Int((app.preferences.subtitleStyle.fontScale * 100).rounded()))%"
            )

            if app.preferences.subtitleStyle.backgroundStyle != .none {
                compactSlider(
                    title: "Backdrop Opacity",
                    value: styleBinding(\.backgroundOpacity),
                    range: 0.0...0.95,
                    display: "\(Int((app.preferences.subtitleStyle.backgroundOpacity * 100).rounded()))%"
                )
            }

            compactSlider(
                title: "Vertical Position",
                value: styleBinding(\.bottomOffsetPoints),
                range: 12...140,
                display: "\(Int(app.preferences.subtitleStyle.bottomOffsetPoints.rounded())) pt"
            )

            compactSlider(
                title: "HDR Dimming",
                value: styleBinding(\.hdrDimming),
                range: 0.50...1.0,
                display: "\(Int((app.preferences.subtitleStyle.hdrDimming * 100).rounded()))%"
            )

            Divider().overlay { Color.white.opacity(0.12) }

            Toggle("Clean SDH cues ([music], SPEAKER:)", isOn: styleBinding(\.stripSDHAnnotations))
                .toggleStyle(.switch)
                .controlSize(.mini)
                .font(.caption2)

            Toggle("Honor ASS top-aligned signs (\\an8)", isOn: styleBinding(\.honorTopAlignmentTags))
                .toggleStyle(.switch)
                .controlSize(.mini)
                .font(.caption2)
        }
    }

    // MARK: - Tab 2: Tracks, Vision OCR & Timing Sync

    @ViewBuilder
    private var tracksAndSyncTab: some View {
        VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 5) {
                Text("Primary Subtitle Track")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.white.opacity(0.72))

                trackRow(title: "Off", isSelected: player.selectedSubtitleTrackID == nil && player.loadedExternalSubtitleName == nil) {
                    player.selectSubtitleTrack(id: nil)
                }

                ForEach(player.subtitleTracks) { track in
                    trackRow(
                        title: PlayerController.subtitleTrackDisplayName(track),
                        isSelected: track.id == player.selectedSubtitleTrackID
                    ) {
                        player.selectSubtitleTrack(id: track.id)
                    }
                }

                if let extName = player.loadedExternalSubtitleName {
                    HStack {
                        Label("External: \(extName)", systemImage: "doc.text.fill")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.cyan)
                            .lineLimit(1)
                        Spacer()
                        Button("Remove", role: .destructive) {
                            app.clearPersistedExternalSubtitle()
                        }
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.red.opacity(0.9))
                        .buttonStyle(.plain)
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 5)
                    .background { RoundedRectangle(cornerRadius: 8).fill(Color.cyan.opacity(0.12)) }
                }
            }

            if player.subtitleTracks.count >= 2 {
                Divider().overlay { Color.white.opacity(0.12) }
                HStack {
                    Text("Secondary Top Track")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.white.opacity(0.72))
                    Spacer()
                    Picker(
                        "Secondary",
                        selection: Binding(
                            get: { player.selectedSecondarySubtitleTrackID ?? -1 },
                            set: { player.selectSecondarySubtitleTrack(id: $0 == -1 ? nil : $0) }
                        )
                    ) {
                        Text("Off").tag(-1)
                        ForEach(player.subtitleTracks) { track in
                            Text(PlayerController.subtitleTrackDisplayName(track)).tag(track.id)
                        }
                    }
                    .labelsHidden()
                    .controlSize(.small)
                    .frame(width: 158)
                }
            }

            if item.isLive || player.hasTeletextTrack {
                HStack {
                    Text("Teletext Page")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.white.opacity(0.72))
                    Spacer()
                    Picker(
                        "Teletext",
                        selection: Binding(
                            get: { player.teletextPage ?? 0 },
                            set: { player.setTeletextPage($0 == 0 ? nil : $0) }
                        )
                    ) {
                        Text("Auto").tag(0)
                        Text("888 (UK/AU)").tag(888)
                        Text("801 (EU)").tag(801)
                        Text("150 (DE)").tag(150)
                        Text("777 (Nordic)").tag(777)
                    }
                    .labelsHidden()
                    .controlSize(.small)
                    .frame(width: 158)
                }
            }

            Divider().overlay { Color.white.opacity(0.12) }

            // Timing Sync Offset
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("Timing Sync")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.white.opacity(0.72))
                    Spacer()
                    Text(TelemetryFormatting.signedSeconds(player.subtitleDelaySeconds))
                        .font(.caption2.monospacedDigit().weight(.bold))
                        .foregroundStyle(abs(player.subtitleDelaySeconds) > 0.01 ? .cyan : .white.opacity(0.85))
                }
                HStack(spacing: 5) {
                    syncButton("-250ms") { player.stepSubtitleDelay(delta: -0.25) }
                    syncButton("-50ms") { player.stepSubtitleDelay(delta: -0.05) }
                    syncButton("Reset") { player.resetSubtitleDelay() }
                    syncButton("+50ms") { player.stepSubtitleDelay(delta: 0.05) }
                    syncButton("+250ms") { player.stepSubtitleDelay(delta: 0.25) }
                }
            }

            Divider().overlay { Color.white.opacity(0.12) }

            Toggle("Vision OCR for DVB/PGS Bitmaps", isOn: $app.bitmapSubtitleOCRBinding)
                .toggleStyle(.switch)
                .controlSize(.mini)
                .font(.caption2)

            Button {
                player.copyActiveSubtitleText()
            } label: {
                Label("Copy Current Subtitle (Shift+C)", systemImage: "doc.on.clipboard")
                    .font(.caption2.weight(.semibold))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 6)
                    .background { RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.white.opacity(0.12)) }
            }
            .buttonStyle(.plain)
        }
    }

    // MARK: - Helpers

    private func trackRow(title: String, isSelected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                    .font(.caption2)
                    .foregroundStyle(isSelected ? .cyan : .white.opacity(0.38))
                Text(title)
                    .font(.caption2.weight(isSelected ? .semibold : .regular))
                    .foregroundStyle(.white.opacity(isSelected ? 1.0 : 0.84))
                    .lineLimit(1)
                Spacer()
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .background {
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(isSelected ? Color.cyan.opacity(0.16) : Color.white.opacity(0.05))
            }
        }
        .buttonStyle(.plain)
    }

    private func syncButton(_ title: String, action: @escaping () -> Void) -> some View {
        Button(title, action: action)
            .font(.system(size: 10, weight: .semibold, design: .rounded).monospacedDigit())
            .foregroundStyle(.white)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 5)
            .background { RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Color.white.opacity(0.12)) }
            .buttonStyle(.plain)
    }

    private func compactSlider(
        title: String,
        value: Binding<Double>,
        range: ClosedRange<Double>,
        display: String
    ) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                Text(title)
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.white.opacity(0.74))
                Spacer()
                Text(display)
                    .font(.caption2.monospacedDigit().weight(.semibold))
                    .foregroundStyle(.white.opacity(0.86))
            }
            Slider(value: value, in: range)
                .controlSize(.mini)
        }
    }

    private func styleBinding<Value>(_ keyPath: WritableKeyPath<SubtitleStylePreferences, Value>) -> Binding<Value> {
        Binding(
            get: { app.preferences.subtitleStyle[keyPath: keyPath] },
            set: { newValue in
                app.preferences.subtitleStyle[keyPath: keyPath] = newValue
                app.preferences.subtitleStyle = app.preferences.subtitleStyle.clamped()
                app.savePreferences()
            }
        )
    }

    private func translationBinding<Value>(_ keyPath: WritableKeyPath<SubtitleTranslationPreferences, Value>) -> Binding<Value> {
        Binding(
            get: { app.preferences.subtitleTranslation[keyPath: keyPath] },
            set: { newValue in
                app.preferences.subtitleTranslation[keyPath: keyPath] = newValue
                app.savePreferences()
                player.refreshSubtitleTranslation(preferences: app.preferences.subtitleTranslation)
            }
        )
    }
}
