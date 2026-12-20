import AetherEngine
import AVFoundation
import CoreImage
import Dispatch
import Foundation
import PrismTVCore
import StalkerKit
import Testing

@Suite("PrismTVCore Engine, Video Filters & Display Helpers")
struct PrismTVCoreTests {
    @Test func engineLogBufferCapturesConcurrentBackgroundLogsSafelyAndEnforcesCap() async {
        let buffer = EngineLogBuffer(capacity: 80)
        buffer.installOnAetherEngine()

        await withCheckedContinuation { continuation in
            let group = DispatchGroup()
            for i in 0..<120 {
                group.enter()
                DispatchQueue.global(qos: .userInitiated).async {
                    EngineLog.emit("[HLSIngest] concurrent frame \(i)")
                    EngineLog.emit("[UnrelatedCategory] should be ignored \(i)")
                    group.leave()
                }
            }
            group.notify(queue: DispatchQueue.global()) {
                continuation.resume()
            }
        }

        EngineLog.handler = nil

        let captured = buffer.snapshot()
        #expect(captured.count == 80)
        #expect(captured.allSatisfy { $0.contains("[HLSIngest]") })
        let summary = buffer.latestSummary(fallback: "fallback")
        #expect(summary.contains("[HLSIngest]"))
    }

    @Test func enhancedVideoFilterSpecNeutralBypassAndCalibrationChains() {
        let bypassSpec = EnhancedVideoFilterSpec.bypass
        #expect(bypassSpec.hasNonZeroFilter == false)
        #expect(bypassSpec.makeCIFilters().isEmpty)

        // Calibration alone produces CIColorControls + CIGammaAdjust + CITemperatureAndTint
        let cal = PictureCalibration(
            brightness: 0.08,
            contrast: 1.14,
            saturation: 1.22,
            gamma: 0.90,
            warmth: 0.35
        )
        let calOnly = EnhancedVideoFilterSpec(
            isEnabled: true,
            sharpness: 0,
            microContrast: 0,
            denoiseAndPop: 0,
            calibration: cal
        )
        #expect(calOnly.hasNonZeroFilter == true)
        let calFilters = calOnly.makeCIFilters()
        #expect(calFilters.map(\.name) == ["CIColorControls", "CIGammaAdjust", "CITemperatureAndTint"])

        // Combined native-HLS fallback (engineHandlesUpscaleAndRCAS = false) uses PrismRCASFilter + single CIColorControls
        let combined = EnhancedVideoFilterSpec(
            isEnabled: true,
            sharpness: 0.30,
            microContrast: 0.20,
            denoiseAndPop: 0.08,
            calibration: cal,
            engineHandlesUpscaleAndRCAS: false
        )
        let combinedFilters = combined.makeCIFilters()
        #expect(PrismRCASFilter.isAvailable)
        #expect(combinedFilters.contains(where: { $0 is PrismRCASFilter }))
        #expect(combinedFilters.count(where: { $0.name == "CIColorControls" }) == 1)
        #expect(!combinedFilters.contains(where: { $0.name == "CISharpenLuminance" }))
        #expect(!combinedFilters.contains(where: { $0.name == "CIUnsharpMask" }))
        #expect(!combinedFilters.contains(where: { $0.name == "CINoiseReduction" }))

        // When FrameUpscaler handles RCAS/Deband/Split A/B and vibrancy/calibration are neutral, CALayer stays zero-overhead.
        let engineHandled = EnhancedVideoFilterSpec(
            isEnabled: true,
            sharpness: 0.30,
            microContrast: 0.20,
            denoiseAndPop: 0.0,
            compareMode: .splitWipe,
            splitFraction: 0.5,
            calibration: .neutral,
            engineHandlesUpscaleAndRCAS: true
        )
        #expect(engineHandled.hasNonZeroFilter == false)
        #expect(engineHandled.makeCIFilters().isEmpty)

        var mutated = combined
        mutated.calibration.gamma = 1.15
        #expect(mutated.chainKey != combined.chainKey)
    }

    @Test func telemetryAndTimeFormattingOutputsCleanStrings() {
        #expect(TimeFormatting.playbackTime(-1) == "--:--")
        #expect(TimeFormatting.playbackTime(65) == "01:05")
        #expect(TimeFormatting.playbackTime(3665) == "1:01:05")

        #expect(TelemetryFormatting.speed(1.0) == "1x")
        #expect(TelemetryFormatting.speed(1.25) == "1.25x")
        #expect(TelemetryFormatting.signedMilliseconds(0) == "0 ms")
        #expect(TelemetryFormatting.signedMilliseconds(42) == "+42 ms")
        #expect(TelemetryFormatting.decibels(4.0) == "+4 dB")
        #expect(TelemetryFormatting.fpsCaps(59.94) == "60 FPS")
    }

    @Test func displayScreenInfoFiltersExternalDisplaysAndFormatsResolution() {
        let screens = [
            DisplayScreenInfo(id: 1, name: "Built-in Retina Display", pixelWidth: 3024, pixelHeight: 1964, isMainWindowDisplay: true),
            DisplayScreenInfo(id: 2, name: "LG OLED C4", pixelWidth: 3840, pixelHeight: 2160, isMainWindowDisplay: false),
        ]
        let external = DisplayScreenInfo.externalDisplays(from: screens)
        #expect(external.count == 1)
        #expect(external.first?.name == "LG OLED C4")
        #expect(external.first?.resolutionLabel == "3840×2160")
    }

    @Test func subtitleCueFormatterHandlesASSHTMLTopAlignmentAndSDHCleaning() {
        let topASS = SubtitleCueFormatter.parse(#"{\an8}{\pos(400,40)}Opening\NCredits"#, stripSDH: false, honorTopAlignment: true)
        #expect(topASS.alignment == .top)
        #expect(topASS.plainText == "Opening\nCredits")

        let ignoredTop = SubtitleCueFormatter.parse(#"{\an8}Banner"#, stripSDH: false, honorTopAlignment: false)
        #expect(ignoredTop.alignment == .bottom)
        #expect(ignoredTop.plainText == "Banner")

        let html = SubtitleCueFormatter.parse(
            ##"<i>Whisper</i> and <b>Shout</b><br/><u>Now</u> <font color="#ffff00">clean</font>"##,
            stripSDH: false
        )
        #expect(html.plainText == "Whisper and Shout\nNow clean")
        #expect(html.spans.contains(where: { $0.text == "Whisper" && $0.isItalic }))
        #expect(html.spans.contains(where: { $0.text == "Shout" && $0.isBold }))
        #expect(html.spans.contains(where: { $0.text == "Now" && $0.isUnderlined }))

        let sdhRaw = """
        [dramatic music]
        ♪ Singing softly ♪
        CAPTAIN: (sighs) Hold the line!
        - [coughs]
        - Copy that.
        """
        let cleaned = SubtitleCueFormatter.parse(sdhRaw, stripSDH: true)
        #expect(cleaned.plainText == "Hold the line!\n- Copy that.")

        let normalDialogue = SubtitleCueFormatter.parse("Time: 10:30 sharp.", stripSDH: true)
        #expect(normalDialogue.plainText == "Time: 10:30 sharp.")
    }

    @Test func subtitleTranslationCacheLRUAndConcurrentSafety() async {
        let cache = SubtitleTranslationCache(capacity: 16)
        for i in 0..<16 {
            cache.store("val-\(i)", forKey: "key-\(i)")
        }
        // Touch key-0 so it becomes most recently used before eviction
        #expect(cache.lookup(forKey: "key-0") == "val-0")
        cache.store("val-16", forKey: "key-16")

        #expect(cache.count == 16)
        #expect(cache.lookup(forKey: "key-0") == "val-0")
        #expect(cache.lookup(forKey: "key-1") == nil)

        await withCheckedContinuation { continuation in
            let group = DispatchGroup()
            for i in 0..<100 {
                group.enter()
                DispatchQueue.global(qos: .userInitiated).async {
                    let key = SubtitleCueFormatter.normalizedCacheKey(source: "es", target: "en", text: "hola \(i)")
                    cache.store("hello \(i)", forKey: key)
                    _ = cache.lookup(forKey: key)
                    group.leave()
                }
            }
            group.notify(queue: DispatchQueue.global()) {
                continuation.resume()
            }
        }
        #expect(cache.count <= 16)
    }

    @Test func gamepadAnalogFilterDeadzoneThrottleAndContextMapping() {
        var filter = GamepadAnalogFilter(deadzone: 0.22, repeatIntervalSeconds: 0.25)

        // Inside deadzone produces no action
        #expect(filter.processLeftStick(x: 0.15, now: 1.0) == nil)
        #expect(filter.processLeftStick(x: -0.20, now: 1.0) == nil)

        // Outside deadzone fires immediately, then throttles until repeatIntervalSeconds elapses
        #expect(filter.processLeftStick(x: -0.75, now: 1.0) == .skipBackward)
        #expect(filter.processLeftStick(x: -0.80, now: 1.12) == nil)
        #expect(filter.processLeftStick(x: 0.85, now: 1.30) == .skipForward)

        // Right stick vertical adjusts volume cleanly
        if case .adjustVolume(let upDelta) = filter.processRightStick(y: 0.90, now: 2.0) {
            #expect(upDelta > 0 && upDelta <= 0.12)
        } else {
            Issue.record("Expected positive adjustVolume action")
        }
        #expect(filter.processRightStick(y: -0.90, now: 2.10) == nil)
        if case .adjustVolume(let downDelta) = filter.processRightStick(y: -0.90, now: 2.40) {
            #expect(downDelta < 0 && downDelta >= -0.12)
        } else {
            Issue.record("Expected negative adjustVolume action")
        }

        // Context-aware discrete button mapping
        let liveCtx = GamepadPlaybackContext(isLive: true, isPaused: false)
        let vodCtx = GamepadPlaybackContext(isLive: false, isPaused: false)
        let pausedCtx = GamepadPlaybackContext(isLive: false, isPaused: true)

        #expect(GamepadAnalogFilter.action(for: .buttonA, context: liveCtx) == .togglePlayPause)
        #expect(GamepadAnalogFilter.action(for: .buttonB, context: liveCtx) == .backOrDismiss)
        #expect(GamepadAnalogFilter.action(for: .buttonX, context: liveCtx) == .cycleSubtitles)
        #expect(GamepadAnalogFilter.action(for: .buttonY, context: liveCtx) == .toggleChannelDrawer)
        #expect(GamepadAnalogFilter.action(for: .buttonY, context: vodCtx) == .toggleFavorite)
        #expect(GamepadAnalogFilter.action(for: .leftShoulder, context: liveCtx) == .instantReplay)
        #expect(GamepadAnalogFilter.action(for: .rightShoulder, context: liveCtx) == .jumpToLive)
        #expect(GamepadAnalogFilter.action(for: .leftShoulder, context: vodCtx) == .skipBackward)
        #expect(GamepadAnalogFilter.action(for: .rightShoulder, context: vodCtx) == .skipForward)
        #expect(GamepadAnalogFilter.action(for: .dpadUp, context: liveCtx) == .zapChannel(-1))
        #expect(GamepadAnalogFilter.action(for: .dpadDown, context: liveCtx) == .zapChannel(1))
        #expect(GamepadAnalogFilter.action(for: .dpadLeft, context: pausedCtx) == .stepFrame(forward: false))
        #expect(GamepadAnalogFilter.action(for: .dpadRight, context: pausedCtx) == .stepFrame(forward: true))
        #expect(GamepadAnalogFilter.action(for: .menu, context: liveCtx) == .toggleTheatre)
        #expect(GamepadAnalogFilter.action(for: .options, context: liveCtx) == .toggleStats)
    }

    @Test func cinemaStageSafeLayoutGuaranteesZeroOverlapAcrossAllStageModes() {
        #expect(CinemaChromeTier(width: 480) == .compact)
        #expect(CinemaChromeTier(width: 579) == .compact)
        #expect(CinemaChromeTier(width: 580) == .regular)
        #expect(CinemaChromeTier(width: 859) == .regular)
        #expect(CinemaChromeTier(width: 860) == .cinema)

        let scenarios: [(CGSize, Bool, Bool)] = [
            (CGSize(width: 480, height: 420), true, false),   // Compact embedded
            (CGSize(width: 620, height: 540), true, false),   // Regular embedded
            (CGSize(width: 1360, height: 860), false, false), // Windowed Theatre
            (CGSize(width: 1920, height: 1080), false, true), // Native Fullscreen
        ]

        for (size, embedded, fullscreen) in scenarios {
            let hudOn = CinemaStageSafeLayout(
                stageSize: size,
                isEmbedded: embedded,
                isNativeFullscreen: fullscreen,
                hudVisible: true
            )
            // Popovers must clear BOTH top bar and bottom bar with positive margin
            #expect(hudOn.popoverTopInset > hudOn.topBarTopInset + hudOn.topBarEstimatedHeight)
            #expect(hudOn.popoverBottomInset > hudOn.bottomBarBottomInset + hudOn.bottomBarEstimatedHeight)
            #expect(hudOn.popoverTopInset + hudOn.maxPopoverHeight + hudOn.popoverBottomInset <= size.height)
            #expect(hudOn.popoverWidth(preferred: 344) <= size.width - hudOn.horizontalPadding * 2)
            #expect(hudOn.bottomControllerMaxWidth <= size.width - hudOn.horizontalPadding * 2)

            let hudOff = CinemaStageSafeLayout(
                stageSize: size,
                isEmbedded: embedded,
                isNativeFullscreen: fullscreen,
                hudVisible: false
            )
            #expect(hudOff.popoverTopInset == 14)
            #expect(hudOff.popoverBottomInset == 14)
            #expect(hudOff.maxPopoverHeight > hudOn.maxPopoverHeight)
        }
    }

    @Test func subtitleSafePlacementLiftsAboveControlBarScrubberPreviewAndBitmaps() {
        let stage = CGSize(width: 1360, height: 860)

        // 1) Resting (HUD hidden): honors userBottomOffset when larger than letterbox margin
        let resting = SubtitleSafePlacement(
            stageSize: stage,
            letterboxTop: 0,
            letterboxBottom: 0,
            userBottomOffset: 34,
            respectUserBottomOffset: true,
            hudVisible: false,
            topBarOccupiedHeight: 82,
            bottomBarOccupiedHeight: 104
        )
        #expect(resting.bottomInset == 34)
        #expect(resting.topInset == 14)

        // 2) HUD open: subtitles lift cleanly above control bar + 14pt gap
        let hudOpen = SubtitleSafePlacement(
            stageSize: stage,
            letterboxTop: 0,
            letterboxBottom: 0,
            userBottomOffset: 34,
            respectUserBottomOffset: true,
            hudVisible: true,
            topBarOccupiedHeight: 82,
            bottomBarOccupiedHeight: 70
        )
        #expect(hudOpen.bottomInset == 84)
        #expect(hudOpen.bottomInset > resting.bottomInset)
        #expect(hudOpen.topInset == 94)

        // 2b) Control bar highlighted/hovered: adds extra 4pt breathing clearance
        let barHighlighted = SubtitleSafePlacement(
            stageSize: stage,
            letterboxTop: 0,
            letterboxBottom: 0,
            userBottomOffset: 34,
            respectUserBottomOffset: true,
            hudVisible: true,
            topBarOccupiedHeight: 82,
            bottomBarOccupiedHeight: 70,
            highlightedExtraClearance: 4
        )
        #expect(barHighlighted.bottomInset == hudOpen.bottomInset + 4)

        // 3) Scrubber hover tooltip active: lifts even further above time pill / thumbnail preview
        let scrubberHover = SubtitleSafePlacement(
            stageSize: stage,
            letterboxTop: 0,
            letterboxBottom: 0,
            userBottomOffset: 34,
            respectUserBottomOffset: true,
            hudVisible: true,
            topBarOccupiedHeight: 82,
            bottomBarOccupiedHeight: 70,
            highlightedExtraClearance: 4,
            scrubberPreviewExtraHeight: 135
        )
        #expect(scrubberHover.bottomInset == 223)
        #expect(scrubberHover.bottomInset > barHighlighted.bottomInset)

        // 4) Letterboxed video: opening HUD must NEVER drop subtitles lower than resting letterbox offset
        let letterboxHidden = SubtitleSafePlacement(
            stageSize: CGSize(width: 600, height: 540),
            letterboxTop: 100,
            letterboxBottom: 100,
            userBottomOffset: 34,
            respectUserBottomOffset: true,
            hudVisible: false,
            topBarOccupiedHeight: 56,
            bottomBarOccupiedHeight: 68
        )
        let letterboxHUD = SubtitleSafePlacement(
            stageSize: CGSize(width: 600, height: 540),
            letterboxTop: 100,
            letterboxBottom: 100,
            userBottomOffset: 34,
            respectUserBottomOffset: true,
            hudVisible: true,
            topBarOccupiedHeight: 56,
            bottomBarOccupiedHeight: 68
        )
        #expect(letterboxHUD.bottomInset >= letterboxHidden.bottomInset)
        #expect(letterboxHUD.bottomInset >= 68 + 14)

        // 5) Short stage clamping: top + bottom insets never cross
        let tinyStage = SubtitleSafePlacement(
            stageSize: CGSize(width: 320, height: 220),
            letterboxTop: 0,
            letterboxBottom: 0,
            userBottomOffset: 34,
            respectUserBottomOffset: true,
            hudVisible: true,
            topBarOccupiedHeight: 60,
            bottomBarOccupiedHeight: 68,
            scrubberPreviewExtraHeight: 120
        )
        #expect(tinyStage.topInset + tinyStage.bottomInset < 220)

        // 6) Native PGS/DVB bitmap subtitle shifting
        let bottomBitmap = CGRect(x: 340, y: 780, width: 680, height: 60) // maxY = 840, behind bar (860 - 84 = 776)
        let lifted = SubtitleSafePlacement.adjustedBitmapRect(
            bottomBitmap,
            stageSize: stage,
            topInset: hudOpen.topInset,
            bottomInset: hudOpen.bottomInset
        )
        #expect(lifted.maxY <= stage.height - hudOpen.bottomInset)
        #expect(lifted.origin.y == 716)

        let midScreenBitmap = CGRect(x: 340, y: 400, width: 680, height: 60)
        let untouched = SubtitleSafePlacement.adjustedBitmapRect(
            midScreenBitmap,
            stageSize: stage,
            topInset: hudOpen.topInset,
            bottomInset: hudOpen.bottomInset
        )
        #expect(untouched == midScreenBitmap)
    }

    @Test func sleekBottomControlBarClearsHardcodedLetterboxSubtitlesOnTheatreStages() {
        let theatreStages: [CGSize] = [
            CGSize(width: 1360, height: 860),
            CGSize(width: 1024, height: 643),
            CGSize(width: 1920, height: 1080),
        ]

        for stage in theatreStages {
            let layout = CinemaStageSafeLayout(
                stageSize: stage,
                isEmbedded: false,
                isNativeFullscreen: stage.width >= 1920,
                hudVisible: true
            )
            let bottomReach = layout.bottomBarBottomInset + layout.bottomBarEstimatedHeight
            #expect(bottomReach <= 72)
            // Standard 2-line burned-in 2.39:1 letterbox captions end around y = 88.6% (11.4% from bottom).
            let bottomReachFraction = bottomReach / stage.height
            #expect(bottomReachFraction < 0.112)
        }
    }

    @Test @MainActor func nativeLegibleSubtitleBridgeSuppressesRenderingAndHandlesFlush() {
        let extracted = NativeLegibleSubtitleBridge.extractTexts(from: [
            NSAttributedString(string: "  Good. You saved me\nthe trouble of asking.  "),
            NSAttributedString(string: "   \n  "),
            NSAttributedString(string: "Second cue"),
        ])
        #expect(extracted == ["Good. You saved me\nthe trouble of asking.", "Second cue"])

        let bridge = NativeLegibleSubtitleBridge()
        #expect(bridge.legibleOutput.suppressesPlayerRendering == true)
        #expect(bridge.legibleOutput.textStylingResolution == .sourceAndRulesOnly)

        var delivered: [[String]] = []
        bridge.onCuesChanged = { delivered.append($0) }

        let item = AVPlayerItem(url: URL(string: "https://example.invalid/stream.m3u8")!)
        let player = AVPlayer(playerItem: item)
        bridge.attach(to: player, suppressNativeRendering: true)

        #expect(item.outputs.contains(bridge.legibleOutput))
        // Re-attaching same player stays idempotent (single output instance)
        bridge.attach(to: player, suppressNativeRendering: true)
        #expect(item.outputs.filter { $0 === bridge.legibleOutput }.count == 1)

        bridge.legibleOutput(
            bridge.legibleOutput,
            didOutputAttributedStrings: [NSAttributedString(string: "Line one\nLine two")],
            nativeSampleBuffers: [],
            forItemTime: .zero
        )
        #expect(bridge.currentTexts == ["Line one\nLine two"])
        #expect(delivered.last == ["Line one\nLine two"])

        // Seek / track switch flush immediately clears active captions
        bridge.outputSequenceWasFlushed(bridge.legibleOutput)
        #expect(bridge.currentTexts.isEmpty)
        #expect(delivered.last == [])

        // Entering native PiP restores AVPlayer native rendering and clears local overlay texts
        bridge.legibleOutput(
            bridge.legibleOutput,
            didOutputAttributedStrings: [NSAttributedString(string: "Active cue")],
            nativeSampleBuffers: [],
            forItemTime: .zero
        )
        #expect(bridge.currentTexts == ["Active cue"])

        bridge.setSuppressesNativeRendering(false)
        #expect(bridge.legibleOutput.suppressesPlayerRendering == false)
        #expect(bridge.currentTexts.isEmpty)

        bridge.setSuppressesNativeRendering(true)
        #expect(bridge.legibleOutput.suppressesPlayerRendering == true)

        bridge.detach()
        #expect(!item.outputs.contains(bridge.legibleOutput))
        #expect(bridge.currentTexts.isEmpty)
    }
}
