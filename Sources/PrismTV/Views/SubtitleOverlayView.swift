import AetherEngine
import AppKit
import AVFoundation
import PrismTVCore
import StalkerKit
import SwiftUI

extension SubtitleStylePreferences.FontDesign {
    var swiftUIDesign: Font.Design {
        switch self {
        case .rounded: return .rounded
        case .sans: return .default
        case .serif: return .serif
        case .monospaced: return .monospaced
        }
    }
}

extension SubtitleStylePreferences.FontWeightChoice {
    var swiftUIWeight: Font.Weight {
        switch self {
        case .regular: return .regular
        case .medium: return .medium
        case .semibold: return .semibold
        case .bold: return .bold
        case .heavy: return .heavy
        }
    }
}

extension SubtitleStylePreferences.TextColorPreset {
    var swiftUIColor: Color {
        let c = rgba
        return Color(red: c.red, green: c.green, blue: c.blue, opacity: c.alpha)
    }
}

/// SwiftUI bridge for `AetherEngine`'s `AetherStillView` so the outgoing broadcast frame stays visible
/// across live channel zaps and server hops instead of dropping to a black flash.
struct AetherStillSurface: NSViewRepresentable {
    let stillView: AetherStillView
    let videoGravity: AVLayerVideoGravity

    func makeNSView(context: Context) -> AetherStillView {
        stillView.videoGravity = videoGravity
        return stillView
    }

    func updateNSView(_ nsView: AetherStillView, context: Context) {
        nsView.videoGravity = videoGravity
    }
}

/// Isolated 10 Hz `PlaybackClock` observer rendering broadcast-grade primary (bottom/top),
/// secondary (top) dual subtitles, ASS top-alignment (`\an8`), HTML inline spans, SDH cleaning,
/// Apple Vision OCR text for DVB-SUB / PGS bitmaps, HDR subtitle dimming, and on-device AI bilingual translation.
struct SubtitleOverlayView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ObservedObject var clock: PlaybackClock
    let primaryCues: [SubtitleCue]
    let secondaryCues: [SubtitleCue]
    var liveNativeTexts: [String] = []
    var delaySeconds: Double = 0
    var preferOCRText: Bool = true
    var fontSize: CGFloat = 22
    var style: SubtitleStylePreferences = SubtitleStylePreferences()
    var isHDRContent: Bool = false
    var translationEnabled: Bool = false
    var translationMode: SubtitleTranslationPreferences.DisplayMode = .bilingualStack
    var translatedTexts: [String: String] = [:]
    var bottomInset: CGFloat = 44
    var topInset: CGFloat = 34
    var respectStyleVerticalOffset: Bool = true
    var onActiveCueTexts: (([String]) -> Void)? = nil

    static func activeCues(
        from cues: [SubtitleCue],
        sourceTime: Double,
        delaySeconds: Double,
        followsPicture: Bool
    ) -> [SubtitleCue] {
        guard followsPicture, !cues.isEmpty else { return [] }
        let subtitleTime = sourceTime - delaySeconds
        guard sourceTime.isFinite, delaySeconds.isFinite, subtitleTime.isFinite else { return [] }
        return cues.filter { $0.startTime <= subtitleTime && subtitleTime < $0.endTime }
    }

    static func extractCopyableText(from cues: [SubtitleCue]) -> String {
        let pieces: [String] = cues.compactMap { extractRawText(from: $0, preferOCRText: true) }
        return pieces.filter { !$0.isEmpty }.joined(separator: "\n")
    }

    static func extractRawText(from cue: SubtitleCue, preferOCRText: Bool) -> String? {
        switch cue.body {
        case .text(let plain):
            let trimmed = plain.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : trimmed
        case .richText(let runs):
            let joined = runs.map(\.text).joined().trimmingCharacters(in: .whitespacesAndNewlines)
            return joined.isEmpty ? nil : joined
        case .image(let bitmap):
            guard preferOCRText, let lines = bitmap.recognizedText?.lines, !lines.isEmpty else { return nil }
            let joined = lines.map(\.text).joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
            return joined.isEmpty ? nil : joined
        }
    }

    var body: some View {
        let activePrimary = Self.activeCues(
            from: primaryCues,
            sourceTime: clock.sourceTime,
            delaySeconds: delaySeconds,
            followsPicture: clock.sourceTimeFollowsPicture
        )
        let activeSecondary = Self.activeCues(
            from: secondaryCues,
            sourceTime: clock.sourceTime,
            delaySeconds: delaySeconds,
            followsPicture: clock.sourceTimeFollowsPicture
        )

        let effectiveNativeTexts: [String] = activePrimary.isEmpty ? liveNativeTexts : []
        let parsedNativeCues: [ParsedSubtitleCue] = effectiveNativeTexts.compactMap { raw in
            let parsed = SubtitleCueFormatter.parse(
                raw,
                stripSDH: style.stripSDHAnnotations,
                honorTopAlignment: style.honorTopAlignmentTags
            )
            return parsed.isEmpty ? nil : parsed
        }
        let topNativeParsed = parsedNativeCues.filter { $0.alignment == .top }
        let bottomNativeParsed = parsedNativeCues.filter { $0.alignment != .top }

        let activeTranslationKeys: [String] = {
            guard translationEnabled else { return [] }
            if !activePrimary.isEmpty {
                return activePrimary.compactMap { cue in
                    guard let raw = Self.extractRawText(from: cue, preferOCRText: preferOCRText) else { return nil }
                    let parsed = SubtitleCueFormatter.parse(
                        raw,
                        stripSDH: style.stripSDHAnnotations,
                        honorTopAlignment: style.honorTopAlignmentTags
                    )
                    return parsed.isEmpty ? nil : parsed.plainText
                }
            }
            return parsedNativeCues.map(\.plainText)
        }()

        let resolvedBottomInset = respectStyleVerticalOffset
            ? max(bottomInset, CGFloat(style.bottomOffsetPoints))
            : bottomInset

        // Partition primary cues so ASS {\an8} top-aligned cues render cleanly in the top slot.
        let topPrimaryCues = activePrimary.filter { cue in
            guard style.honorTopAlignmentTags,
                  let raw = Self.extractRawText(from: cue, preferOCRText: preferOCRText) else {
                return false
            }
            return SubtitleCueFormatter.parse(raw, stripSDH: style.stripSDHAnnotations, honorTopAlignment: true).alignment == .top
        }
        let bottomPrimaryCues = activePrimary.filter { cue in
            !topPrimaryCues.contains(where: { $0.id == cue.id })
        }

        GeometryReader { geo in
            let maxCueWidth = max(180, geo.size.width * CGFloat(style.maxWidthFraction))

            ZStack {
                // Top subtitle slot: Secondary track (Dual Subtitles) + ASS {\an8} top-aligned primary cues
                if !activeSecondary.isEmpty || !topPrimaryCues.isEmpty || !topNativeParsed.isEmpty {
                    VStack(spacing: 6) {
                        ForEach(activeSecondary) { cue in
                            renderCue(
                                cue,
                                in: geo.size,
                                maxCueWidth: maxCueWidth,
                                resolvedBottomInset: resolvedBottomInset,
                                isSecondary: true,
                                allowTranslation: false
                            )
                        }
                        ForEach(topPrimaryCues) { cue in
                            renderCue(
                                cue,
                                in: geo.size,
                                maxCueWidth: maxCueWidth,
                                resolvedBottomInset: resolvedBottomInset,
                                isSecondary: false,
                                allowTranslation: translationEnabled
                            )
                        }
                        ForEach(Array(topNativeParsed.enumerated()), id: \.offset) { _, parsed in
                            renderFormattedBlock(
                                parsed: parsed,
                                customRichRuns: nil,
                                size: max(11, fontSize * CGFloat(style.fontScale)),
                                tint: style.textColor.swiftUIColor,
                                maxCueWidth: maxCueWidth,
                                allowTranslation: translationEnabled
                            )
                        }
                        Spacer(minLength: 0)
                    }
                    .padding(.top, topInset)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }

                // Bottom primary subtitle slot (text/OCR + native HLS legible strictly bottom-pinned; bitmap cues in stage coords)
                if !bottomPrimaryCues.isEmpty || !bottomNativeParsed.isEmpty {
                    ZStack {
                        VStack(spacing: 0) {
                            Spacer(minLength: 0)
                            VStack(spacing: 6) {
                                ForEach(bottomPrimaryCues) { cue in
                                    if !isNativeBitmapCue(cue) {
                                        renderCue(
                                            cue,
                                            in: geo.size,
                                            maxCueWidth: maxCueWidth,
                                            resolvedBottomInset: resolvedBottomInset,
                                            isSecondary: false,
                                            allowTranslation: translationEnabled
                                        )
                                    }
                                }
                                ForEach(Array(bottomNativeParsed.enumerated()), id: \.offset) { _, parsed in
                                    renderFormattedBlock(
                                        parsed: parsed,
                                        customRichRuns: nil,
                                        size: max(11, fontSize * CGFloat(style.fontScale)),
                                        tint: style.textColor.swiftUIColor,
                                        maxCueWidth: maxCueWidth,
                                        allowTranslation: translationEnabled
                                    )
                                }
                            }
                            .padding(.bottom, resolvedBottomInset)
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)

                        ForEach(bottomPrimaryCues) { cue in
                            if isNativeBitmapCue(cue) {
                                renderCue(
                                    cue,
                                    in: geo.size,
                                    maxCueWidth: maxCueWidth,
                                    resolvedBottomInset: resolvedBottomInset,
                                    isSecondary: false,
                                    allowTranslation: false
                                )
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .opacity(isHDRContent ? style.hdrDimming : 1.0)
            .animation(reduceMotion ? nil : .spring(response: 0.28, dampingFraction: 0.86), value: resolvedBottomInset)
            .animation(reduceMotion ? nil : .spring(response: 0.28, dampingFraction: 0.86), value: topInset)
        }
        .allowsHitTesting(false)
        .task(id: activeTranslationKeys) {
            guard translationEnabled, !activeTranslationKeys.isEmpty else { return }
            onActiveCueTexts?(activeTranslationKeys)
        }
    }

    private func isNativeBitmapCue(_ cue: SubtitleCue) -> Bool {
        if case .image(let bitmap) = cue.body {
            return !(preferOCRText && !(bitmap.recognizedText?.lines.isEmpty ?? true))
        }
        return false
    }

    @ViewBuilder
    private func renderCue(
        _ cue: SubtitleCue,
        in stageSize: CGSize,
        maxCueWidth: CGFloat,
        resolvedBottomInset: CGFloat,
        isSecondary: Bool,
        allowTranslation: Bool
    ) -> some View {
        let baseScaled = max(11, fontSize * CGFloat(style.fontScale))
        let effectiveSize = isSecondary ? max(11, baseScaled * 0.84) : baseScaled
        let primaryTint = isSecondary ? style.secondaryTextColor.swiftUIColor : style.textColor.swiftUIColor

        switch cue.body {
        case .text(let plain):
            let parsed = SubtitleCueFormatter.parse(
                plain,
                stripSDH: style.stripSDHAnnotations,
                honorTopAlignment: style.honorTopAlignmentTags
            )
            if !parsed.isEmpty {
                renderFormattedBlock(
                    parsed: parsed,
                    customRichRuns: nil,
                    size: effectiveSize,
                    tint: primaryTint,
                    maxCueWidth: maxCueWidth,
                    allowTranslation: allowTranslation
                )
            }

        case .richText(let runs):
            let rawJoined = runs.map(\.text).joined()
            let parsed = SubtitleCueFormatter.parse(
                rawJoined,
                stripSDH: style.stripSDHAnnotations,
                honorTopAlignment: style.honorTopAlignmentTags
            )
            if !parsed.isEmpty {
                let useRichRuns = !style.stripSDHAnnotations && !rawJoined.contains("{\\")
                renderFormattedBlock(
                    parsed: parsed,
                    customRichRuns: useRichRuns ? runs : nil,
                    size: effectiveSize,
                    tint: primaryTint,
                    maxCueWidth: maxCueWidth,
                    allowTranslation: allowTranslation
                )
            }

        case .image(let bitmap):
            if preferOCRText, let recognized = bitmap.recognizedText, !recognized.lines.isEmpty {
                let rawText = recognized.lines.map(\.text).joined(separator: "\n")
                let parsed = SubtitleCueFormatter.parse(
                    rawText,
                    stripSDH: style.stripSDHAnnotations,
                    honorTopAlignment: style.honorTopAlignmentTags
                )
                if !parsed.isEmpty {
                    renderFormattedBlock(
                        parsed: parsed,
                        customRichRuns: nil,
                        size: effectiveSize,
                        tint: primaryTint,
                        maxCueWidth: maxCueWidth,
                        allowTranslation: allowTranslation
                    )
                }
            } else {
                let rect = mappedBitmapRect(
                    bitmap: bitmap,
                    stageSize: stageSize,
                    topInset: topInset,
                    bottomInset: resolvedBottomInset
                )
                Image(decorative: bitmap.cgImage, scale: 1.0)
                    .resizable()
                    .interpolation(.high)
                    .frame(width: rect.width, height: rect.height)
                    .position(x: rect.midX, y: rect.midY)
            }
        }
    }

    @ViewBuilder
    private func renderFormattedBlock(
        parsed: ParsedSubtitleCue,
        customRichRuns: [SubtitleTextRun]?,
        size: CGFloat,
        tint: Color,
        maxCueWidth: CGFloat,
        allowTranslation: Bool
    ) -> some View {
        let translated = allowTranslation ? translatedTexts[parsed.plainText] : nil

        SubtitleStyledBlockView(
            style: style,
            primaryText: {
                if let translated, !translated.isEmpty {
                    return Text(translated)
                }
                if let runs = customRichRuns {
                    return Self.buildRichText(runs, size: size, style: style)
                }
                return Self.buildParsedText(parsed.spans, size: size, style: style)
            }(),
            secondaryText: {
                guard let translated, !translated.isEmpty, translationMode == .bilingualStack else {
                    return nil
                }
                return Self.buildParsedText(parsed.spans, size: max(10, size * 0.80), style: style)
            }(),
            primarySize: size,
            primaryTint: tint,
            secondaryTint: style.secondaryTextColor.swiftUIColor.opacity(0.90),
            maxWidth: maxCueWidth
        )
    }

    private func mappedBitmapRect(
        bitmap: SubtitleImage,
        stageSize: CGSize,
        topInset: CGFloat,
        bottomInset: CGFloat
    ) -> CGRect {
        let pos = bitmap.position
        let canvas = bitmap.canvasSize
        let rawRect: CGRect
        if canvas.width > 0 && canvas.height > 0 && stageSize.width > 0 && stageSize.height > 0 {
            let canvasAspect = canvas.width / canvas.height
            let stageAspect = stageSize.width / stageSize.height
            let drawSize: CGSize
            if canvasAspect > stageAspect {
                drawSize = CGSize(width: stageSize.width, height: stageSize.width / canvasAspect)
            } else {
                drawSize = CGSize(width: stageSize.height * canvasAspect, height: stageSize.height)
            }
            let originX = (stageSize.width - drawSize.width) / 2
            let originY = (stageSize.height - drawSize.height) / 2
            rawRect = CGRect(
                x: originX + pos.minX * drawSize.width,
                y: originY + pos.minY * drawSize.height,
                width: max(1, pos.width * drawSize.width),
                height: max(1, pos.height * drawSize.height)
            )
        } else {
            rawRect = CGRect(
                x: pos.minX * stageSize.width,
                y: pos.minY * stageSize.height,
                width: max(1, pos.width * stageSize.width),
                height: max(1, pos.height * stageSize.height)
            )
        }
        return SubtitleSafePlacement.adjustedBitmapRect(
            rawRect,
            stageSize: stageSize,
            topInset: topInset,
            bottomInset: bottomInset
        )
    }

    static func buildParsedText(
        _ spans: [FormattedSubtitleSpan],
        size: CGFloat,
        style: SubtitleStylePreferences
    ) -> Text {
        if spans.count == 1, let only = spans.first, !only.isBold, !only.isItalic, !only.isUnderlined {
            return Text(only.text)
        }
        var attributed = AttributedString()
        for span in spans {
            var part = AttributedString(span.text)
            let weight: Font.Weight = span.isBold ? .heavy : style.fontWeight.swiftUIWeight
            var font = Font.system(size: size, weight: weight, design: style.fontDesign.swiftUIDesign)
            if span.isItalic {
                font = font.italic()
            }
            part.font = font
            if span.isUnderlined {
                part.underlineStyle = .single
            }
            attributed.append(part)
        }
        return Text(attributed)
    }

    static func buildRichText(
        _ runs: [SubtitleTextRun],
        size: CGFloat,
        style: SubtitleStylePreferences
    ) -> Text {
        var attributed = AttributedString()
        for run in runs {
            var part = AttributedString(run.text)
            if let col = run.color {
                part.foregroundColor = Color(
                    red: Double(col.r) / 255.0,
                    green: Double(col.g) / 255.0,
                    blue: Double(col.b) / 255.0
                )
            }
            var font = Font.system(
                size: size,
                weight: run.isBold ? .bold : style.fontWeight.swiftUIWeight,
                design: style.fontDesign.swiftUIDesign
            )
            if run.isItalic {
                font = font.italic()
            }
            part.font = font
            if run.isUnderlined {
                part.underlineStyle = .single
            }
            if run.isStruckThrough {
                part.strikethroughStyle = .single
            }
            attributed.append(part)
        }
        return Text(attributed)
    }
}

/// Shared broadcast caption block renderer used by both the live player overlay and preview stages.
struct SubtitleStyledBlockView: View {
    let style: SubtitleStylePreferences
    let primaryText: Text
    var secondaryText: Text? = nil
    let primarySize: CGFloat
    let primaryTint: Color
    var secondaryTint: Color = Color(red: 0.98, green: 0.95, blue: 0.86).opacity(0.90)
    var maxWidth: CGFloat = 720

    var body: some View {
        VStack(spacing: max(3, CGFloat(style.lineSpacing))) {
            strokedText(
                primaryText
                    .font(.system(size: primarySize, weight: style.fontWeight.swiftUIWeight, design: style.fontDesign.swiftUIDesign))
                    .lineSpacing(CGFloat(style.lineSpacing))
                    .multilineTextAlignment(.center),
                tint: primaryTint
            )

            if let secondaryText {
                strokedText(
                    secondaryText
                        .font(.system(size: max(10, primarySize * 0.80), weight: .medium, design: style.fontDesign.swiftUIDesign))
                        .lineSpacing(max(1, CGFloat(style.lineSpacing) * 0.7))
                        .multilineTextAlignment(.center),
                    tint: secondaryTint
                )
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(.horizontal, horizontalPadding)
        .padding(.vertical, verticalPadding)
        .background {
            backgroundLayer
        }
        .frame(maxWidth: maxWidth)
        .padding(.horizontal, 18)
    }

    private var horizontalPadding: CGFloat {
        style.backgroundStyle == .none ? 4 : 12
    }

    private var verticalPadding: CGFloat {
        style.backgroundStyle == .none ? 2 : 5
    }

    @ViewBuilder
    private func strokedText<Content: View>(_ text: Content, tint: Color) -> some View {
        switch style.edgeStyle {
        case .none:
            text.foregroundStyle(tint)
        case .dropShadow:
            text
                .foregroundStyle(tint)
                .shadow(color: .black.opacity(0.94), radius: 3.5, x: 0, y: 2.0)
        case .crispOutline:
            ZStack {
                outlinePass(text, radius: 1.25, opacity: 0.92)
                text
                    .foregroundStyle(tint)
                    .shadow(color: .black.opacity(0.70), radius: 2.0, x: 0, y: 1.2)
            }
        case .heavyOutline:
            ZStack {
                outlinePass(text, radius: 2.1, opacity: 0.96)
                outlinePass(text, radius: 1.1, opacity: 0.96)
                text
                    .foregroundStyle(tint)
                    .shadow(color: .black.opacity(0.85), radius: 3.0, x: 0, y: 1.8)
            }
        }
    }

    @ViewBuilder
    private func outlinePass<Content: View>(_ text: Content, radius: CGFloat, opacity: Double) -> some View {
        let diag = radius * 0.72
        let strokeColor = Color.black.opacity(opacity)
        ZStack {
            text.foregroundStyle(strokeColor).offset(x: -radius, y: 0)
            text.foregroundStyle(strokeColor).offset(x: radius, y: 0)
            text.foregroundStyle(strokeColor).offset(x: 0, y: -radius)
            text.foregroundStyle(strokeColor).offset(x: 0, y: radius)
            text.foregroundStyle(strokeColor).offset(x: -diag, y: -diag)
            text.foregroundStyle(strokeColor).offset(x: diag, y: -diag)
            text.foregroundStyle(strokeColor).offset(x: -diag, y: diag)
            text.foregroundStyle(strokeColor).offset(x: diag, y: diag)
        }
    }

    @ViewBuilder
    private var backgroundLayer: some View {
        switch style.backgroundStyle {
        case .none:
            Color.clear
        case .translucentPill:
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(Color.black.opacity(style.backgroundOpacity))
        case .liquidGlass:
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(.ultraThinMaterial)
                .overlay {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(Color.black.opacity(min(0.82, style.backgroundOpacity * 0.65)))
                }
                .overlay {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(Color.white.opacity(0.16), lineWidth: 0.75)
                }
        case .broadcastBox:
            RoundedRectangle(cornerRadius: 4, style: .continuous)
                .fill(Color.black.opacity(max(0.25, style.backgroundOpacity)))
        }
    }
}

/// Interactive split dark/bright cinema preview stage for Subtitle Studio & Settings.
struct SubtitleStylePreviewView: View {
    let style: SubtitleStylePreferences
    let basePointSize: CGFloat
    let translation: SubtitleTranslationPreferences
    var isHDRPreview: Bool = false
    var height: CGFloat = 112

    var body: some View {
        let effectiveSize = max(12, min(28, basePointSize * CGFloat(style.fontScale) * 0.78))
        let sampleRaw = "[dramatic music] CAPTAIN: <i>We cross the ridge</i> at dawn."
        let parsed = SubtitleCueFormatter.parse(
            sampleRaw,
            stripSDH: style.stripSDHAnnotations,
            honorTopAlignment: style.honorTopAlignmentTags
        )

        ZStack(alignment: .bottom) {
            // Split dark night / bright daylight backdrop to test outline & contrast immediately.
            HStack(spacing: 0) {
                LinearGradient(
                    colors: [Color(red: 0.06, green: 0.08, blue: 0.14), Color(red: 0.14, green: 0.16, blue: 0.24)],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
                LinearGradient(
                    colors: [Color(red: 0.78, green: 0.85, blue: 0.94), Color(red: 0.94, green: 0.92, blue: 0.84)],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
            }

            VStack {
                HStack {
                    Text("DARK SCENE")
                        .font(.system(size: 8.5, weight: .bold, design: .rounded))
                        .foregroundStyle(.white.opacity(0.55))
                    Spacer()
                    if isHDRPreview {
                        Text("HDR \(Int((style.hdrDimming * 100).rounded()))%")
                            .font(.system(size: 8.5, weight: .bold, design: .rounded))
                            .foregroundStyle(.black.opacity(0.75))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background { Capsule().fill(Color.yellow.opacity(0.75)) }
                    }
                    Text("DAYLIGHT")
                        .font(.system(size: 8.5, weight: .bold, design: .rounded))
                        .foregroundStyle(.black.opacity(0.52))
                }
                .padding(.horizontal, 10)
                .padding(.top, 7)
                Spacer()
            }

            SubtitleStyledBlockView(
                style: style,
                primaryText: {
                    if translation.isEnabled {
                        return Text("Cruzamos la cresta al amanecer.")
                    }
                    return SubtitleOverlayView.buildParsedText(parsed.spans, size: effectiveSize, style: style)
                }(),
                secondaryText: {
                    guard translation.isEnabled && translation.displayMode == .bilingualStack else {
                        return nil
                    }
                    return SubtitleOverlayView.buildParsedText(parsed.spans, size: max(10, effectiveSize * 0.80), style: style)
                }(),
                primarySize: effectiveSize,
                primaryTint: style.textColor.swiftUIColor,
                secondaryTint: style.secondaryTextColor.swiftUIColor.opacity(0.90),
                maxWidth: 460
            )
            .opacity(isHDRPreview ? style.hdrDimming : 1.0)
            .padding(.bottom, 10)
        }
        .frame(height: height)
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(Color.white.opacity(0.16), lineWidth: 0.75)
        }
    }
}
