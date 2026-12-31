import AetherEngine
import AppKit
import AVFoundation
import Combine
import Foundation
import PrismTVCore
import MediaPlayer
import StalkerKit
import SwiftUI

extension PlayerController {
    // MARK: - Transport Controls

    func togglePlayPause() {
        if isPlaying || isShowingUnrequestedPauseBuffering {
            isPauseRequested = true
            cancelUnrequestedLivePauseRecovery()
            isShowingUnrequestedPauseBuffering = false
        } else {
            isPauseRequested = false
        }
        engine.togglePlayPause()
    }

    func stop() {
        commitCurrentProgress()
        autoCropTask?.cancel()
        autoCropTask = nil
        snapshotNoticeTask?.cancel()
        snapshotNoticeTask = nil
        loadAttemptGeneration &+= 1
        cancelLiveReconnectTasks(resetTracker: true)
        hadPlayedFrameForCurrentItem = false
        isPauseRequested = false
        isShowingUnrequestedPauseBuffering = false
        isWindowSeekPending = false
        retuneCount = 0
        progressTimerTask?.cancel()
        progressTimerTask = nil
        resetBufferingHelperTimer()
        resetAdaptiveBufferSessionState()
        cancelSleepTimer(showOSD: false)
        channelPreferredAudioToken = nil
        channelPreferredSubtitleToken = nil
        didApplyInitialChannelTrackPrefs = false
        if isRecording {
            Task { await engine.stopRecording() }
        }
        pip.stopNativePiP()
        pip.restoreMiniPlayerIfNeeded()
        externalDisplay.close(bringMainToFront: false)
        engine.releaseOutgoingPicture()
        isHoldingTransitionFrame = false
        engine.setFillPictureArea(nil)
        nativeLegibleTexts = []
        nativeLegibleBridge.detach()
        engine.stop()
        updateRegisteredLogSecrets(url: nil)
        trackCarry = TrackCarryOver()
        pendingCarriedTrackApplication = false
        onLiveActivityChanged?(nil)
        currentItem = nil
        currentItemStartedAt = nil
        resolvedStream = nil
        resolveClosure = nil
        resolveIndexedClosure = nil
        activeServerIndex = 0
        totalServerCount = 1
        requestedServerIndex = 0
        prewarmedEpisodeID = nil
        errorMessage = nil
        errorKind = nil
        hasFirstFrame = false
        sourceVideoWidth = 0
        sourceVideoHeight = 0
        sourceFrameRate = nil
        sourceVideoBitrate = 0
        sourceVideoCodec = ""
        sourceVideoScan = .unknown
        activeDeinterlace = nil
        activeUpscaleStatus = nil
        isUpscaleActive = false
        rebufferProgress = nil
        liveTelemetry = nil
        bitrateHistoryMbps = []
        pictureCropMode = .off
        detectedAutoCropRect = nil
        isDetectingAutoCrop = false
        snapshotNotice = nil
        lastReportedVerifiedKey = nil
        selectedSecondarySubtitleTrackID = nil
        secondarySubtitleCues = []
        subtitleDelaySeconds = 0
        engine.setSoftwareSubtitleDelay(0)
        if enteredNativeFullscreenFromPlayer {
            wasInTheatreBeforePlayerFullscreen = false
            exitVideoFullscreen()
        }
        isTheatreMode = false
        showChannelDrawer = false
        showTuningPopover = false
        showUpscalePopover = false
        showSubtitleStudio = false
        subtitleTranslator.resetForNewItem()
        upscaleCompareMode = .off
        pictureCalibration = .neutral
        isRoutePickerPresenting = false
        showStatsOverlay = false
        showShortcutsOverlay = false
        loadedExternalSubtitleName = nil
        residentRanges = []
        mediaChapters = []
        episodeSiblings = []
        activeSeriesForQueue = nil
        upNextCountdownDismissed = false
        NSCursor.setHiddenUntilMouseMoves(false)
    }

    func seek(to seconds: Double) {
        if currentItem?.isLive == true {
            isWindowSeekPending = true
        }
        let clamped = max(0, seconds)
        Task { @MainActor in
            await self.engine.seek(to: clamped)
        }
    }

    func skip(by delta: Double) {
        let target = max(0, engine.clock.currentTime + delta)
        seek(to: target)
    }

    func instantReplay(seconds: Double = 15) {
        guard let item = currentItem else { return }
        let clampedSeconds = max(5, seconds)
        if item.isLive {
            guard let range = engine.clock.seekableLiveRange,
                  range.upperBound - range.lowerBound >= 3 else {
                flashOSD(symbol: "dot.radiowaves.left.and.right", title: "Live Buffer Not Ready")
                return
            }
            isWindowSeekPending = true
            let target = max(range.lowerBound, min(range.upperBound, engine.clock.currentTime - clampedSeconds))
            Task { @MainActor in
                await self.engine.seek(to: target, exact: true)
            }
        } else {
            let target = max(0, engine.clock.currentTime - clampedSeconds)
            Task { @MainActor in
                await self.engine.seek(to: target, exact: true)
            }
        }
        let secInt = Int(clampedSeconds.rounded())
        let symbol = secInt == 30 ? "gobackward.30" : "gobackward.15"
        flashOSD(symbol: symbol, title: "Instant Replay -\(secInt)s")
    }

    func stepFrame(forward: Bool) {
        guard let item = currentItem, !item.isRadio else { return }
        if item.isLive {
            guard let range = engine.clock.seekableLiveRange,
                  range.upperBound - range.lowerBound >= 3 else {
                flashOSD(symbol: "dot.radiowaves.left.and.right", title: "Live Buffer Not Ready")
                return
            }
            if isPlaying { engine.pause() }
            let fps = max(sourceFrameRate ?? 30.0, 24.0)
            let delta = (forward ? 1.0 : -1.0) / fps
            let target = max(range.lowerBound, min(range.upperBound, engine.clock.currentTime + delta))
            Task { @MainActor in
                await self.engine.seek(to: target, exact: true)
            }
        } else {
            if isPlaying { engine.pause() }
            let fps = max(sourceFrameRate ?? 24.0, 24.0)
            let delta = (forward ? 1.0 : -1.0) / fps
            let maxBound = duration > 0 ? duration : (engine.clock.currentTime + 1)
            let target = max(0, min(maxBound, engine.clock.currentTime + delta))
            Task { @MainActor in
                await self.engine.seek(to: target, exact: true)
            }
        }
        flashOSD(
            symbol: forward ? "forward.frame.fill" : "backward.frame.fill",
            title: forward ? "+1 Frame" : "-1 Frame"
        )
    }

    func setPictureCalibration(_ calibration: PictureCalibration, persist: Bool = true, showOSD: Bool = false) {
        let clamped = calibration.clamped()
        pictureCalibration = clamped
        if upscaleCompareMode == .originalFull {
            upscaleCompareMode = .off
        }
        if persist, case .channel(let ch) = currentItem {
            onRememberChannelCalibration?(ch.id, clamped)
        }
        if showOSD {
            flashOSD(
                symbol: "slider.horizontal.below.square.and.square.filled",
                title: clamped.isNeutral ? "Picture Reset" : "Picture Calibrated"
            )
        }
    }

    func applyPicturePreset(_ preset: PictureCalibration.Preset) {
        setPictureCalibration(preset.calibration, persist: true, showOSD: false)
        flashOSD(symbol: "paintpalette.fill", title: "Picture: \(preset.title)")
    }

    func resetPictureCalibration() {
        setPictureCalibration(.neutral, persist: true, showOSD: true)
    }

    func jumpToLiveEdge() {
        if currentItem?.isLive == true {
            isWindowSeekPending = true
        }
        Task { @MainActor in
            await self.engine.seekToLiveEdge()
        }
    }

    func restoreSavedVolume(_ savedVolume: Float, muted: Bool) {
        let clamped = savedVolume.isFinite ? min(max(savedVolume, 0), 1) : 1.0
        volume = clamped
        if clamped > 0 {
            lastNonZeroVolume = clamped
        }
        isMuted = muted || clamped == 0
        engine.volume = isMuted ? 0 : PlayerVolumeCurve.sliderToGain(volume)
    }

    func setVolume(_ value: Float) {
        let clamped = min(max(value, 0), 1)
        volume = clamped
        if clamped > 0 {
            lastNonZeroVolume = clamped
            isMuted = false
        } else {
            isMuted = true
        }
        engine.volume = isMuted ? 0 : PlayerVolumeCurve.sliderToGain(clamped)
        onVolumeChanged?(volume, isMuted)
    }

    func adjustVolume(by delta: Float) {
        setVolume((isMuted ? 0 : volume) + delta)
    }

    func toggleMute() {
        if isMuted {
            isMuted = false
            volume = max(lastNonZeroVolume, 0.25)
            engine.volume = PlayerVolumeCurve.sliderToGain(volume)
        } else {
            if volume > 0 { lastNonZeroVolume = volume }
            isMuted = true
            engine.volume = 0
        }
        onVolumeChanged?(volume, isMuted)
    }

    func setRate(_ rate: Float) {
        playbackRate = rate
        engine.setRate(rate)
    }

    func stepPlaybackRate(delta: Float) {
        let steps: [Float] = [0.5, 0.75, 1.0, 1.25, 1.5, 1.75, 2.0]
        let nearestIdx = steps.enumerated().min(by: { abs($0.element - playbackRate) < abs($1.element - playbackRate) })?.offset ?? 2
        let nextIdx = min(max(nearestIdx + (delta > 0 ? 1 : -1), 0), steps.count - 1)
        let nextRate = steps[nextIdx]
        setRate(nextRate)
        flashOSD(symbol: "speedometer", title: "Speed \(TelemetryFormatting.speed(Double(nextRate)))")
    }

    func resetPlaybackRate() {
        setRate(1.0)
        flashOSD(symbol: "speedometer", title: "Speed 1x")
    }

    func setAspectMode(_ mode: VideoAspectMode, showOSD: Bool = true) {
        aspectMode = mode
        engine.videoGravity = mode.videoGravity
        if showOSD {
            if case .channel(let ch) = currentItem {
                onRememberChannelAspect?(ch.id, mode)
            }
            flashOSD(symbol: "aspectratio", title: mode.title)
        }
    }

    func cycleAspectMode() {
        let all = VideoAspectMode.allCases
        let idx = all.firstIndex(of: aspectMode) ?? 0
        let next = all[(idx + 1) % all.count]
        setAspectMode(next, showOSD: true)
    }

    func seekToPercentage(_ pct: Double) {
        guard currentItem?.isLive == false, duration > 10 else { return }
        let clamped = min(max(pct, 0), 0.95)
        let target = duration * clamped
        seek(to: target)
        flashOSD(
            symbol: "clock.arrow.2.circlepath",
            title: "\(Int((clamped * 100).rounded()))%",
            subtitle: TimeFormatting.playbackTime(target),
            progress: clamped
        )
    }

    func jumpChapter(forward: Bool) {
        guard currentItem?.isLive == false else { return }
        if !mediaChapters.isEmpty {
            let now = engine.clock.currentTime
            if forward {
                if let next = mediaChapters.first(where: { $0.startSeconds > now + 2 }) {
                    seek(to: next.startSeconds)
                    flashOSD(symbol: "forward.frame.fill", title: next.name, subtitle: TimeFormatting.playbackTime(next.startSeconds))
                    return
                }
            } else {
                if let prev = mediaChapters.last(where: { $0.startSeconds < now - 3 }) {
                    seek(to: prev.startSeconds)
                    flashOSD(symbol: "backward.frame.fill", title: prev.name, subtitle: TimeFormatting.playbackTime(prev.startSeconds))
                    return
                }
            }
        }
        let delta: Double = forward ? 5 : -5
        skip(by: delta)
        flashOSD(symbol: forward ? "goforward.5" : "gobackward.5", title: forward ? "+5s" : "-5s")
    }

    func flashOSD(symbol: String, title: String, subtitle: String? = nil, progress: Double? = nil) {
        osdDismissTask?.cancel()
        osdMessage = PlayerOSDMessage(symbol: symbol, title: title, subtitle: subtitle, progress: progress)
        osdDismissTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(1350))
            guard !Task.isCancelled else { return }
            self?.osdMessage = nil
        }
    }

    func requestHUDWake() {
        hudWakeCounter &+= 1
    }

    // MARK: - Mutually Exclusive Floating Panels

    func toggleUpscalePopover() {
        let willShow = !showUpscalePopover
        showUpscalePopover = willShow
        if willShow {
            showTuningPopover = false
            showSubtitleStudio = false
            showChannelDrawer = false
            showShortcutsOverlay = false
        }
    }

    func toggleTuningPopover() {
        let willShow = !showTuningPopover
        showTuningPopover = willShow
        if willShow {
            showUpscalePopover = false
            showSubtitleStudio = false
            showChannelDrawer = false
            showShortcutsOverlay = false
        }
    }

    func toggleSubtitleStudio(tab: Int? = nil) {
        if let tab {
            subtitleStudioTab = tab
            showSubtitleStudio = true
        } else {
            showSubtitleStudio.toggle()
        }
        if showSubtitleStudio {
            showUpscalePopover = false
            showTuningPopover = false
            showChannelDrawer = false
            showShortcutsOverlay = false
        }
    }

    func toggleChannelDrawer() {
        let willShow = !showChannelDrawer
        showChannelDrawer = willShow
        if willShow {
            showUpscalePopover = false
            showTuningPopover = false
            showSubtitleStudio = false
            showShortcutsOverlay = false
        }
    }

    func toggleStatsOverlay() {
        let willShow = !showStatsOverlay
        showStatsOverlay = willShow
        if willShow {
            showShortcutsOverlay = false
        }
    }

    func toggleShortcutsOverlay() {
        let willShow = !showShortcutsOverlay
        showShortcutsOverlay = willShow
        if willShow {
            showSubtitleStudio = false
            showUpscalePopover = false
            showTuningPopover = false
            showChannelDrawer = false
        }
    }

    /// Dismisses the topmost interactive floating panel if any is open.
    /// Returns `true` when a panel was dismissed so stage backdrop clicks do not also toggle playback.
    @discardableResult
    func dismissTopFloatingPanel() -> Bool {
        if showShortcutsOverlay {
            showShortcutsOverlay = false
            return true
        }
        if showSubtitleStudio {
            showSubtitleStudio = false
            return true
        }
        if showUpscalePopover {
            showUpscalePopover = false
            return true
        }
        if showTuningPopover {
            showTuningPopover = false
            return true
        }
        if showChannelDrawer {
            showChannelDrawer = false
            return true
        }
        return false
    }

    func cycleAudioTrack() {
        refreshTrackLists()
        guard !audioTracks.isEmpty else {
            flashOSD(symbol: "waveform", title: "Single Audio Track")
            return
        }
        let currentIdx = audioTracks.firstIndex(where: { $0.id == selectedAudioTrackID }) ?? -1
        let next = audioTracks[(currentIdx + 1) % audioTracks.count]
        selectAudioTrack(id: next.id)
        let label = next.name.isEmpty ? (next.language?.uppercased() ?? "Track \(next.id)") : next.name
        flashOSD(symbol: "waveform.circle.fill", title: "Audio: \(label)")
    }

    func cycleSubtitleTrack() {
        refreshTrackLists()
        guard !subtitleTracks.isEmpty else {
            flashOSD(symbol: "captions.bubble", title: "No Embedded Subtitles")
            return
        }
        if let currentID = selectedSubtitleTrackID,
           let idx = subtitleTracks.firstIndex(where: { $0.id == currentID }) {
            if idx + 1 < subtitleTracks.count {
                let next = subtitleTracks[idx + 1]
                selectSubtitleTrack(id: next.id)
                let label = next.name.isEmpty ? (next.language?.uppercased() ?? "Track \(next.id)") : next.name
                flashOSD(symbol: "captions.bubble.fill", title: "Subtitles: \(label)")
            } else {
                selectSubtitleTrack(id: nil)
                flashOSD(symbol: "captions.bubble", title: "Subtitles Off")
            }
        } else if let first = subtitleTracks.first {
            selectSubtitleTrack(id: first.id)
            let label = first.name.isEmpty ? (first.language?.uppercased() ?? "Track \(first.id)") : first.name
            flashOSD(symbol: "captions.bubble.fill", title: "Subtitles: \(label)")
        }
    }

    func toggleSubtitlesOnOff() {
        refreshTrackLists()
        if selectedSubtitleTrackID != nil || loadedExternalSubtitleName != nil {
            lastActiveSubtitleTrackID = selectedSubtitleTrackID
            selectSubtitleTrack(id: nil)
            flashOSD(symbol: "captions.bubble", title: "Subtitles Off")
        } else if let restore = lastActiveSubtitleTrackID, subtitleTracks.contains(where: { $0.id == restore }) {
            selectSubtitleTrack(id: restore)
            flashOSD(symbol: "captions.bubble.fill", title: "Subtitles On")
        } else if let first = subtitleTracks.first {
            selectSubtitleTrack(id: first.id)
            let label = first.name.isEmpty ? (first.language?.uppercased() ?? "Track \(first.id)") : first.name
            flashOSD(symbol: "captions.bubble.fill", title: "Subtitles: \(label)")
        } else {
            flashOSD(symbol: "captions.bubble", title: "No Subtitles Available")
        }
    }

    func refreshTrackLists() {
        audioTracks = engine.audioTracks
        subtitleTracks = engine.subtitleTracks
        if selectedAudioTrackID == nil {
            selectedAudioTrackID = audioTracks.first(where: \.isDefault)?.id ?? audioTracks.first?.id
        }
        if pendingCarriedTrackApplication {
            applyCarriedTrackSelections()
        } else {
            applyInitialChannelTrackPreferencesIfNeeded()
        }
    }

    private func applyCarriedTrackSelections() {
        let builtInSubs = subtitleTracks.filter { !$0.isExternal }
        var handledAny = false

        if let _ = trackCarry.audio, !audioTracks.isEmpty {
            let descriptors = audioTracks.map { CarriedTrackDescriptor(language: $0.language, label: $0.name) }
            if let idx = trackCarry.resolveAudio(in: descriptors) {
                let targetID = audioTracks[idx].id
                if selectedAudioTrackID != targetID {
                    selectAudioTrack(id: targetID, rememberForChannel: false)
                }
            }
            handledAny = true
        }

        if let subPick = trackCarry.subtitle {
            if case .off = subPick {
                if selectedSubtitleTrackID != nil {
                    selectSubtitleTrack(id: nil, rememberForChannel: false)
                }
                handledAny = true
            } else if !builtInSubs.isEmpty {
                let items = builtInSubs.map {
                    (descriptor: CarriedTrackDescriptor(language: $0.language, label: $0.name), isForced: $0.isForced)
                }
                switch trackCarry.resolveSubtitle(in: items) {
                case .keep:
                    break
                case .off:
                    if selectedSubtitleTrackID != nil {
                        selectSubtitleTrack(id: nil, rememberForChannel: false)
                    }
                case .select(let idx):
                    let targetID = builtInSubs[idx].id
                    if selectedSubtitleTrackID != targetID {
                        selectSubtitleTrack(id: targetID, rememberForChannel: false)
                    }
                }
                handledAny = true
            }
        }

        if handledAny || (!audioTracks.isEmpty && (trackCarry.subtitle == nil || !builtInSubs.isEmpty)) {
            pendingCarriedTrackApplication = false
            didApplyInitialChannelTrackPrefs = true
        }
    }

    func selectAudioTrack(id: Int, rememberForChannel: Bool = true) {
        selectedAudioTrackID = id
        engine.selectAudioTrack(index: id)
        if let track = audioTracks.first(where: { $0.id == id }) {
            if rememberForChannel {
                trackCarry.audio = CarriedTrackDescriptor(language: track.language, label: track.name)
            }
            if rememberForChannel, case .channel(let ch) = currentItem {
                let token = Self.normalizedTrackToken(language: track.language, name: track.name)
                channelPreferredAudioToken = token
                onRememberChannelAudioLang?(ch.id, token)
            }
        }
    }

    func selectSubtitleTrack(id: Int?, rememberForChannel: Bool = true) {
        selectedSubtitleTrackID = id
        nativeLegibleTexts = []
        nativeLegibleBridge.clearCurrentTexts()
        if let id {
            engine.selectSubtitleTrack(index: id)
            if let track = subtitleTracks.first(where: { $0.id == id }) {
                if rememberForChannel && !track.isExternal {
                    trackCarry.subtitle = .track(
                        CarriedTrackDescriptor(language: track.language, label: track.name),
                        isForced: track.isForced
                    )
                }
                if rememberForChannel, case .channel(let ch) = currentItem {
                    let token = Self.normalizedTrackToken(language: track.language, name: track.name)
                    channelPreferredSubtitleToken = token
                    onRememberChannelSubtitleLang?(ch.id, token)
                }
            }
        } else {
            engine.clearSubtitle()
            loadedExternalSubtitleName = nil
            if rememberForChannel {
                trackCarry.subtitle = .off
            }
            if rememberForChannel, case .channel(let ch) = currentItem {
                channelPreferredSubtitleToken = "off"
                onRememberChannelSubtitleLang?(ch.id, "off")
            }
        }
        subtitleTranslator.resetForNewItem()
        if activeSubtitleTranslationPreferences.isEnabled {
            refreshSubtitleTranslation(preferences: activeSubtitleTranslationPreferences)
        }
    }

    func refreshSubtitleTranslation(
        preferences: SubtitleTranslationPreferences,
        stripSDH: Bool? = nil
    ) {
        activeSubtitleTranslationPreferences = preferences
        if let stripSDH {
            activeSubtitleStripSDH = stripSDH
        }
        let samples = upcomingPlainSubtitleTexts(limit: 24)
        subtitleTranslator.configure(
            preferences: preferences,
            trackLanguage: activeSubtitleTrackLanguage,
            sampleTexts: samples,
            isLive: currentItem?.isLive ?? true
        )
    }

    func translateActiveSubtitleTexts(
        _ texts: [String],
        preferences: SubtitleTranslationPreferences
    ) {
        activeSubtitleTranslationPreferences = preferences
        guard preferences.isEnabled, !texts.isEmpty else { return }
        subtitleTranslator.translateCuesIfNeeded(
            texts: texts,
            preferences: preferences,
            trackLanguage: activeSubtitleTrackLanguage,
            isLive: currentItem?.isLive ?? true
        )
    }

    func pretranslateUpcomingCues() {
        guard activeSubtitleTranslationPreferences.isEnabled else { return }
        let upcoming = upcomingPlainSubtitleTexts(limit: 40)
        guard !upcoming.isEmpty else { return }
        subtitleTranslator.translateCuesIfNeeded(
            texts: upcoming,
            preferences: activeSubtitleTranslationPreferences,
            trackLanguage: activeSubtitleTrackLanguage,
            isLive: currentItem?.isLive ?? true
        )
    }

    private func upcomingPlainSubtitleTexts(limit: Int) -> [String] {
        guard !subtitleCues.isEmpty else { return [] }
        let now = engine.clock.sourceTime - subtitleDelaySeconds
        let windowCues: ArraySlice<SubtitleCue>
        if now.isFinite, let firstUpcoming = subtitleCues.firstIndex(where: { $0.endTime >= now }) {
            let endIdx = min(subtitleCues.count, firstUpcoming + limit)
            windowCues = subtitleCues[firstUpcoming..<endIdx]
        } else {
            windowCues = subtitleCues.prefix(limit)
        }

        return windowCues.compactMap { cue in
            guard let raw = SubtitleOverlayView.extractRawText(from: cue, preferOCRText: true) else {
                return nil
            }
            let parsed = SubtitleCueFormatter.parse(
                raw,
                stripSDH: activeSubtitleStripSDH,
                honorTopAlignment: true
            )
            return parsed.isEmpty ? nil : parsed.plainText
        }
    }

    func applyInitialChannelTrackPreferencesIfNeeded() {
        guard !didApplyInitialChannelTrackPrefs,
              case .channel = currentItem,
              (!audioTracks.isEmpty || !subtitleTracks.isEmpty) else { return }
        didApplyInitialChannelTrackPrefs = true

        if let audioTok = channelPreferredAudioToken,
           let match = audioTracks.first(where: { Self.trackMatches(token: audioTok, language: $0.language, name: $0.name) }),
           selectedAudioTrackID != match.id {
            selectAudioTrack(id: match.id, rememberForChannel: false)
        }

        if let subTok = channelPreferredSubtitleToken {
            if subTok == "off" {
                if selectedSubtitleTrackID != nil {
                    selectSubtitleTrack(id: nil, rememberForChannel: false)
                }
            } else if let match = subtitleTracks.first(where: { Self.trackMatches(token: subTok, language: $0.language, name: $0.name) }),
                      selectedSubtitleTrackID != match.id {
                selectSubtitleTrack(id: match.id, rememberForChannel: false)
            }
        }
    }

    static func normalizedTrackToken(language: String?, name: String) -> String? {
        if let lang = language?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(), !lang.isEmpty {
            return lang
        }
        let cleaned = name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return cleaned.isEmpty ? nil : cleaned
    }

    static func trackMatches(token: String, language: String?, name: String) -> Bool {
        if let lang = language?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(), !lang.isEmpty {
            if lang == token || lang.hasPrefix(token) || token.hasPrefix(lang) {
                return true
            }
        }
        let cleanedName = name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return !cleanedName.isEmpty && (cleanedName == token || cleanedName.localizedCaseInsensitiveContains(token))
    }

    // MARK: - Prolonged Buffering Helper (Manual Only, Zero Auto-Switch)

    func dismissBufferingHelper() {
        isBufferingHelperDismissed = true
    }

    func updateBufferingHelperTimer(for phase: PlaybackPhase) {
        switch phase {
        case .loading, .rebuffering, .stalled:
            startBufferingHelperTimerIfNeeded()
        default:
            resetBufferingHelperTimer()
        }
    }

    func startBufferingHelperTimerIfNeeded() {
        guard currentItem != nil, bufferingTimerTask == nil else { return }
        bufferingTimerTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                guard !Task.isCancelled, let self else { return }
                guard self.currentItem != nil, self.errorMessage == nil else {
                    self.resetBufferingHelperTimer()
                    return
                }
                if self.isBuffering || (self.isBusy && !self.hasFirstFrame) {
                    self.prolongedBufferingSeconds += 1
                } else {
                    self.resetBufferingHelperTimer()
                    return
                }
            }
        }
    }

    func resetBufferingHelperTimer() {
        bufferingTimerTask?.cancel()
        bufferingTimerTask = nil
        prolongedBufferingSeconds = 0
        isBufferingHelperDismissed = false
    }

    // MARK: - Native Sleep Timer

    func setSleepTimer(minutes: Int) {
        let clamped = max(1, minutes)
        startSleepTimer(
            targetDate: Date().addingTimeInterval(Double(clamped * 60)),
            modeLabel: "\(clamped)m",
            osdSubtitle: "Playback stops in \(clamped) min"
        )
    }

    func extendSleepTimer(byMinutes minutes: Int) {
        let base = sleepTimerTargetDate ?? Date()
        let next = base.addingTimeInterval(Double(max(1, minutes) * 60))
        let totalMins = max(1, Int((next.timeIntervalSinceNow / 60.0).rounded()))
        startSleepTimer(
            targetDate: next,
            modeLabel: "\(totalMins)m",
            osdSubtitle: "Extended to \(totalMins) min"
        )
    }

    func setSleepTimerEndOfProgram(endDate: Date, programTitle: String) {
        guard endDate.timeIntervalSinceNow > 15 else { return }
        startSleepTimer(
            targetDate: endDate,
            modeLabel: "End of Show",
            osdSubtitle: programTitle
        )
    }

    func cancelSleepTimer(showOSD: Bool = true) {
        let wasActive = sleepTimerTargetDate != nil
        sleepTimerTask?.cancel()
        sleepTimerTask = nil
        sleepTimerTargetDate = nil
        sleepTimerRemainingSeconds = nil
        sleepTimerModeLabel = nil
        sleepTimerWarnedOneMinute = false
        if showOSD && wasActive {
            flashOSD(symbol: "moon.zzz", title: "Sleep Timer Cancelled")
        }
    }

    func startSleepTimer(targetDate: Date, modeLabel: String, osdSubtitle: String) {
        sleepTimerTask?.cancel()
        sleepTimerTargetDate = targetDate
        sleepTimerModeLabel = modeLabel
        sleepTimerWarnedOneMinute = false
        sleepTimerRemainingSeconds = max(1, Int(ceil(targetDate.timeIntervalSinceNow)))
        flashOSD(symbol: "moon.zzz.fill", title: "Sleep Timer: \(modeLabel)", subtitle: osdSubtitle)

        sleepTimerTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                guard !Task.isCancelled, let self, let target = self.sleepTimerTargetDate else { return }
                let remaining = Int(ceil(target.timeIntervalSinceNow))
                if remaining <= 0 {
                    self.cancelSleepTimer(showOSD: false)
                    self.stop()
                    self.flashOSD(symbol: "moon.zzz.fill", title: "Sleep Timer Ended")
                    return
                }
                self.sleepTimerRemainingSeconds = remaining
                if remaining <= 60 && remaining > 55 && !self.sleepTimerWarnedOneMinute {
                    self.sleepTimerWarnedOneMinute = true
                    self.flashOSD(symbol: "moon.zzz.fill", title: "Sleep Timer: Stopping in 1 min")
                }
            }
        }
    }

    func selectSecondarySubtitleTrack(id: Int?) {
        selectedSecondarySubtitleTrackID = id
        if let id {
            engine.selectSecondarySubtitleTrack(index: id)
            let label = subtitleTracks.first(where: { $0.id == id }).map(Self.subtitleTrackDisplayName) ?? "Track \(id)"
            flashOSD(symbol: "captions.bubble.fill", title: "2nd Subtitle: \(label)")
        } else {
            engine.clearSecondarySubtitle()
            secondarySubtitleCues = []
            flashOSD(symbol: "captions.bubble", title: "2nd Subtitle Off")
        }
    }

    func setSubtitleDelay(_ seconds: Double, showOSD: Bool = true) {
        let clamped = min(max(seconds, -10.0), 10.0)
        let rounded = (clamped * 20.0).rounded() / 20.0
        subtitleDelaySeconds = rounded
        engine.maximumSubtitleOffsetSeconds = max(15.0, abs(rounded) + 5.0)
        engine.setSoftwareSubtitleDelay(rounded)
        if showOSD {
            let ms = Int((rounded * 1000).rounded())
            let label = TelemetryFormatting.signedMilliseconds(ms)
            flashOSD(symbol: "timer", title: "Subtitle Sync: \(label)")
        }
    }

    func stepSubtitleDelay(delta: Double) {
        setSubtitleDelay(subtitleDelaySeconds + delta, showOSD: true)
    }

    func resetSubtitleDelay() {
        setSubtitleDelay(0, showOSD: true)
    }

    func copyActiveSubtitleText() {
        let activePrimary = SubtitleOverlayView.activeCues(
            from: subtitleCues,
            sourceTime: engine.clock.sourceTime,
            delaySeconds: subtitleDelaySeconds,
            followsPicture: engine.clock.sourceTimeFollowsPicture
        )
        let activeSecondary = SubtitleOverlayView.activeCues(
            from: secondarySubtitleCues,
            sourceTime: engine.clock.sourceTime,
            delaySeconds: subtitleDelaySeconds,
            followsPicture: engine.clock.sourceTimeFollowsPicture
        )
        let overlayText = SubtitleOverlayView.extractCopyableText(from: activePrimary + activeSecondary)
        let text = overlayText.isEmpty ? nativeLegibleTexts.joined(separator: "\n") : overlayText
        guard !text.isEmpty else {
            flashOSD(symbol: "captions.bubble", title: "No Subtitle on Screen")
            return
        }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        flashOSD(symbol: "doc.on.clipboard", title: "Subtitle Copied", subtitle: text)
    }

    func setBitmapSubtitleOCREnabled(_ enabled: Bool) {
        activePreferences.enableBitmapSubtitleOCR = enabled
        guard let item = currentItem, !item.isRadio else { return }
        let pos = engine.clock.currentTime
        if !item.isLive && pos > 2 {
            activeStartPosition = pos
        }
        Task { @MainActor [weak self] in
            await self?.resolveAndLoad(reuseResolvedStream: !item.isLive)
        }
    }

    func loadExternalSubtitle(url: URL) {
        engine.selectSidecarSubtitle(url: url)
        loadedExternalSubtitleName = url.lastPathComponent
        refreshTrackLists()
    }

    func clearExternalSubtitle() {
        loadedExternalSubtitleName = nil
        selectSubtitleTrack(id: nil)
    }

    // MARK: - Closed Captions, DVB Teletext, Cinema Crop & Frame Snapshot

    static func isClosedCaptionTrack(_ track: TrackInfo) -> Bool {
        if track.id == AetherEngine.a53ClosedCaptionTrackID { return true }
        let codec = track.codec.lowercased()
        return codec.contains("608") || codec.contains("708") || codec == "c608"
    }

    static func isTeletextTrack(_ track: TrackInfo) -> Bool {
        let codec = track.codec.lowercased()
        return codec.contains("teletext") || codec.contains("zvbi") || track.name.localizedCaseInsensitiveContains("teletext")
    }

    static func subtitleTrackDisplayName(_ track: TrackInfo) -> String {
        if isClosedCaptionTrack(track) {
            return "Closed Captions (CC)"
        }
        let base: String
        if !track.name.isEmpty {
            base = track.name
        } else if let lang = track.language?.nilIfBlank {
            base = lang.uppercased()
        } else {
            base = "Track \(track.id)"
        }
        if isTeletextTrack(track) && !base.localizedCaseInsensitiveContains("teletext") {
            return "\(base) (Teletext)"
        }
        return base
    }

    var hasClosedCaptionsOrTeletext: Bool {
        subtitleTracks.contains { Self.isClosedCaptionTrack($0) || Self.isTeletextTrack($0) }
    }

    var hasTeletextTrack: Bool {
        subtitleTracks.contains { Self.isTeletextTrack($0) }
    }

    func setTeletextPage(_ page: Int?, showOSD: Bool = true) {
        teletextPage = page
        engine.setTeletextPage(page)
        if showOSD {
            let label = page.map { "Page \($0)" } ?? "Auto"
            flashOSD(symbol: "text.bubble.fill", title: "Teletext: \(label)")
        }
    }

    func setPictureCropMode(_ mode: PictureCropMode, showOSD: Bool = true) {
        autoCropTask?.cancel()
        autoCropTask = nil
        pictureCropMode = mode
        if showOSD, case .channel(let ch) = currentItem {
            onRememberChannelCrop?(ch.id, mode)
        }

        switch mode {
        case .off:
            detectedAutoCropRect = nil
            isDetectingAutoCrop = false
            engine.setFillPictureArea(nil, animated: true)
            if showOSD {
                flashOSD(symbol: "crop", title: "Cinema Crop: Off")
            }
        case .autoDetect:
            if showOSD {
                flashOSD(symbol: "crop.rotate", title: "Auto Black-Bar Crop", subtitle: "Scanning active picture...")
            }
            runAutoCropDetection()
        case .scope239, .univisium200, .pillar4x3:
            detectedAutoCropRect = nil
            isDetectingAutoCrop = false
            engine.setFillPictureArea(mode.fixedRect, scaling: .cover, animated: true)
            if showOSD {
                flashOSD(symbol: "crop", title: "Cinema Crop: \(mode.shortLabel)", subtitle: mode.title)
            }
        }
    }

    func cyclePictureCropMode() {
        let all = PictureCropMode.allCases
        let idx = all.firstIndex(of: pictureCropMode) ?? 0
        let next = all[(idx + 1) % all.count]
        setPictureCropMode(next, showOSD: true)
    }

    func runAutoCropDetection() {
        autoCropTask?.cancel()
        guard let item = currentItem, !item.isRadio else { return }
        isDetectingAutoCrop = true
        let size = effectiveVideoSize
        let displayAspect: Double = (size.width > 0 && size.height > 0)
            ? Double(size.width) / Double(size.height)
            : (16.0 / 9.0)
        let currentDuration = duration
        let currentSeconds = engine.clock.currentTime
        let streamSnapshot = resolvedStream
        let streamURL = streamSnapshot.map { urlForCurrentAttempt(stream: $0) }
        let streamHeaders = streamSnapshot.map { headersForCurrentAttempt(stream: $0) } ?? [:]

        autoCropTask = Task { @MainActor [weak self] in
            guard let self else { return }
            defer { self.isDetectingAutoCrop = false }

            var detected: PictureArea? = nil

            if !item.isLive, currentDuration > 15, let extractor = self.engine.makeFrameExtractor() {
                let scanner = PictureAreaScanner(
                    source: extractor,
                    duration: currentDuration,
                    displayAspect: displayAspect
                )
                detected = await scanner.firstPass()
            }

            if detected == nil {
                var readings: [PictureAreaReading] = []
                let sampleTimes: [Double] = item.isLive
                    ? [currentSeconds, max(0, currentSeconds - 2), max(0, currentSeconds - 4)]
                    : [currentSeconds, max(0, currentSeconds - 5), min(max(currentDuration - 2, 0), currentSeconds + 5)]

                for t in sampleTimes {
                    if Task.isCancelled { return }
                    var cg: CGImage? = nil
                    if item.isLive {
                        cg = await self.engine.liveScrubThumbnail(atSessionSeconds: t, maxWidth: PictureAreaDetector.analysisWidth)
                        if cg == nil {
                            cg = await self.engine.scrubThumbnail(atSeconds: t, maxWidth: PictureAreaDetector.analysisWidth)
                        }
                    } else {
                        cg = await self.engine.scrubThumbnail(atSeconds: t, maxWidth: PictureAreaDetector.analysisWidth)
                    }
                    if let cg, let reading = PictureAreaDetector.reading(of: cg) {
                        readings.append(reading)
                    }
                }

                if readings.isEmpty, let url = streamURL {
                    let extractor = self.engine.makeFrameExtractor(url: url, httpHeaders: streamHeaders)
                    if let cg = await extractor.thumbnail(at: item.isLive ? 0 : currentSeconds, maxWidth: PictureAreaDetector.analysisWidth),
                       let reading = PictureAreaDetector.reading(of: cg) {
                        readings.append(reading)
                    }
                }

                if let first = readings.first {
                    let unionRect = readings.dropFirst().reduce(first.rect) { $0.union($1.rect) }
                    let candidate = PictureArea(rect: unionRect)
                    detected = candidate.isFullFrame ? .fullFrame : candidate
                }
            }

            guard !Task.isCancelled, self.pictureCropMode == .autoDetect else { return }

            if let area = detected, !area.isFullFrame {
                self.detectedAutoCropRect = area.rect
                self.engine.setFillPictureArea(area.rect, scaling: .cover, animated: true)
                let ratioText = area.snappedRatio.map { TelemetryFormatting.ratio($0) } ?? "Bars Cropped"
                self.flashOSD(symbol: "crop", title: "Auto Crop: \(ratioText)")
            } else {
                self.detectedAutoCropRect = nil
                self.engine.setFillPictureArea(nil, animated: true)
                self.flashOSD(symbol: "crop", title: "Auto Crop: Full Frame", subtitle: "No black bars detected")
            }
        }
    }

    func captureVideoSnapshot() {
        guard !isCapturingSnapshot, let item = currentItem, !item.isRadio else { return }
        isCapturingSnapshot = true
        let playhead = engine.clock.currentTime
        let streamSnapshot = resolvedStream
        let streamURL = streamSnapshot.map { urlForCurrentAttempt(stream: $0) }
        let streamHeaders = streamSnapshot.map { headersForCurrentAttempt(stream: $0) } ?? [:]

        Task { @MainActor [weak self] in
            guard let self else { return }
            defer { self.isCapturingSnapshot = false }

            var cgImage: CGImage? = nil
            if item.isLive {
                cgImage = await self.engine.liveScrubThumbnail(atSessionSeconds: playhead, maxWidth: 3840)
                if cgImage == nil {
                    cgImage = await self.engine.scrubThumbnail(atSeconds: playhead, maxWidth: 3840)
                }
            } else {
                cgImage = await self.engine.scrubThumbnail(atSeconds: playhead, maxWidth: 3840)
            }

            if cgImage == nil, let url = streamURL {
                let extractor = self.engine.makeFrameExtractor(url: url, httpHeaders: streamHeaders)
                cgImage = await extractor.thumbnail(at: item.isLive ? 0 : playhead, maxWidth: 3840)
            }

            guard let cg = cgImage else {
                self.flashOSD(symbol: "camera.metering.unknown", title: "Snapshot Unavailable", subtitle: "Wait for a decoded video frame")
                return
            }

            let rep = NSBitmapImageRep(cgImage: cg)
            guard let pngData = rep.representation(using: .png, properties: [:]) else {
                self.flashOSD(symbol: "exclamationmark.triangle", title: "Snapshot Encode Failed")
                return
            }

            let nsImage = NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
            let pasteboard = NSPasteboard.general
            pasteboard.clearContents()
            pasteboard.writeObjects([nsImage])
            pasteboard.setData(pngData, forType: .png)

            let picturesRoot = FileManager.default.urls(for: .picturesDirectory, in: .userDomainMask).first
                ?? FileManager.default.homeDirectoryForCurrentUser.appending(path: "Pictures", directoryHint: .isDirectory)
            let snapDir = picturesRoot.appending(path: "PrismTV", directoryHint: .isDirectory)
            do {
                try FileManager.default.createDirectory(at: snapDir, withIntermediateDirectories: true)
                let safeTitle = item.title
                    .components(separatedBy: CharacterSet.alphanumerics.union(.init(charactersIn: "-_ ")).inverted)
                    .joined()
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                    .replacingOccurrences(of: " ", with: "_")
                let stem = safeTitle.isEmpty ? "PrismTV" : String(safeTitle.prefix(48))
                let fileURL = snapDir.appending(path: "\(stem)-\(Self.filenameTimestampFormat.format(Date())).png", directoryHint: .notDirectory)
                try pngData.write(to: fileURL, options: .atomic)

                self.lastSnapshotURL = fileURL
                self.snapshotNotice = "Saved \(fileURL.lastPathComponent) & copied"
                self.flashOSD(
                    symbol: "camera.viewfinder",
                    title: "Snapshot Saved",
                    subtitle: "\(cg.width)×\(cg.height) PNG · Copied to Clipboard"
                )
            } catch {
                self.snapshotNotice = "Copied to clipboard (disk save failed)"
                self.flashOSD(symbol: "camera.viewfinder", title: "Snapshot Copied", subtitle: "\(cg.width)×\(cg.height) PNG")
            }

            self.snapshotNoticeTask?.cancel()
            self.snapshotNoticeTask = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .seconds(5))
                guard !Task.isCancelled else { return }
                self?.snapshotNotice = nil
            }
        }
    }

    func emitVerifiedMetricsIfReady() {
        guard case .channel(let ch) = currentItem else { return }
        let size = effectiveVideoSize
        guard size.width > 0, size.height > 0 else { return }
        let fps = effectiveOutputFPS ?? liveTelemetry?.observedFps
        let bps: Int64?
        if sourceVideoBitrate > 0 {
            bps = sourceVideoBitrate
        } else if let mbps = liveTelemetry?.averageBitrateMbps ?? liveTelemetry?.instantBitrateMbps,
                  mbps.isFinite, mbps > 0 {
            bps = Int64((mbps * 1_000_000).rounded())
        } else {
            bps = nil
        }
        let fpsBucket = Int((fps ?? 0).rounded())
        let bpsBucket = Int((bps ?? 0) / 500_000)
        let key = "\(ch.id):\(size.width)x\(size.height):\(fpsBucket):\(bpsBucket)"
        guard key != lastReportedVerifiedKey else { return }
        lastReportedVerifiedKey = key
        onVerifiedStreamMetrics?(ch.id, size.width, size.height, fps, bps)
    }

    // MARK: - Live DVR Recording

    var isRecording: Bool {
        if case .recording = recordingState { return true }
        return false
    }

    var activeRecordingProgress: RecordingProgress? {
        if case .recording(let progress) = recordingState { return progress }
        return nil
    }

    func toggleLiveRecording() async {
        if case .recording(let progress) = recordingState {
            await engine.stopRecording()
            lastSavedRecordingURL = progress.url
            recordingNotice = "Saved \(progress.url.lastPathComponent)"
            return
        }

        guard case .channel(let channel) = currentItem, !isPreparingRecording else { return }
        isPreparingRecording = true
        recordingNotice = nil
        defer { isPreparingRecording = false }

        do {
            let folder = activePreferences.resolvedRecordingsDirectory
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)

            let safeName = channel.name
                .components(separatedBy: CharacterSet.alphanumerics.union(.init(charactersIn: "-_ ")).inverted)
                .joined()
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .replacingOccurrences(of: " ", with: "_")
            let stem = safeName.isEmpty ? "LiveStream" : String(safeName.prefix(48))
            let filename = "\(stem)-\(Self.filenameTimestampFormat.format(Date())).ts"
            let fileURL = folder.appending(path: filename, directoryHint: .notDirectory)

            // `.remoteBypass` holds no engine byte path; reload transparently onto FFmpeg ingest (.loopback).
            if engine.videoRoute != .loopback && engine.videoRoute != .software {
                recordingNotice = "Switching stream to recorder pipeline..."
                forceFFmpegIngest = true
                await resolveAndLoad(reuseResolvedStream: false)

                for _ in 0..<80 {
                    if engine.videoRoute == .loopback || engine.videoRoute == .software {
                        break
                    }
                    if errorMessage != nil { break }
                    try? await Task.sleep(for: .milliseconds(100))
                }
            }

            try await engine.startRecording(to: fileURL)
            recordingNotice = nil
        } catch {
            recordingNotice = "Recording failed: \(error.localizedDescription)"
        }
    }

    // MARK: - Broadcast Cinema Tuning (Sync, Night Mode, Dialogue, Upscaling)

    var currentAudioShaping: AudioShaping {
        AudioShaping(
            dialogueGainDB: dialogueBoostDB,
            compressor: isNightModeEnabled ? .night : nil,
            loudnessTargetLUFS: isNightModeEnabled ? -18.0 : nil
        )
    }

    func setAudioDelay(_ seconds: Double) {
        let clamped = min(max(seconds, -0.5), 0.5)
        audioDelaySeconds = (clamped * 1000).rounded() / 1000
        engine.setAudioDelay(audioDelaySeconds)
    }

    func setNightMode(_ enabled: Bool) {
        isNightModeEnabled = enabled
        applyLiveAudioShaping()
    }

    func setDialogueBoost(_ db: Double) {
        dialogueBoostDB = min(max(db.rounded(), 0), 12)
        applyLiveAudioShaping()
    }

    func applyLiveAudioShaping() {
        let shaping = currentAudioShaping
        if currentItem?.isRadio == true {
            engine.setNormalizationGain(isNightModeEnabled ? 4.0 : nil)
            return
        }
        if engine.videoRoute == .remoteBypass && shaping.isActive && currentItem != nil {
            forceFFmpegIngest = true
            let pos = engine.clock.currentTime
            if currentItem?.isLive == false && pos > 2 {
                activeStartPosition = pos
            }
            Task { @MainActor in
                await self.resolveAndLoad(reuseResolvedStream: true)
            }
        } else {
            engine.setAudioShaping(shaping)
        }
    }

    func setLowResUpscaling(_ enabled: Bool) {
        setLiveClarityMode(enabled ? .crystalPro : .nativeBypass, showOSD: false)
    }

    // MARK: - Picture in Picture & Borderless Floating Mini-Player

    func togglePiP() {
        guard currentItem != nil else { return }
        onToggleFloatingPiP?()
    }

    func toggleMiniPlayer() {
        guard currentItem != nil else { return }
        onToggleFloatingPiP?()
    }

    // MARK: - Series Auto-Next Episode Queue

    var currentEpisodeIndex: Int? {
        guard case .episode(let ep, _) = currentItem else { return nil }
        return episodeSiblings.firstIndex(where: { $0.id == ep.id })
    }

    var nextEpisode: StalkerEpisode? {
        guard let idx = currentEpisodeIndex, idx + 1 < episodeSiblings.count else { return nil }
        return episodeSiblings[(idx + 1)...].first { !(isEpisodeKnownUnavailable?($0) ?? false) }
    }

    var previousEpisode: StalkerEpisode? {
        guard let idx = currentEpisodeIndex, idx > 0 else { return nil }
        return episodeSiblings[..<idx].last { !(isEpisodeKnownUnavailable?($0) ?? false) }
    }

    func playNextEpisode() {
        guard let next = nextEpisode, let series = activeSeriesForQueue else { return }
        onPlaySiblingEpisode?(next, series)
    }

    func playPreviousEpisode() {
        guard let prev = previousEpisode, let series = activeSeriesForQueue else { return }
        onPlaySiblingEpisode?(prev, series)
    }

    // MARK: - macOS Media Keys & Control Center Now Playing

    func updateNowPlayingMetadata() {
        guard let item = currentItem else { return }
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: item.title,
            MPNowPlayingInfoPropertyIsLiveStream: item.isLive,
        ]
        if let sub = item.subtitle {
            info[MPMediaItemPropertyArtist] = sub
        }
        engine.setNowPlayingInfo(info)

        if item.isLive {
            engine.setNowPlayingTrackCommands(
                next: { [weak self] in
                    self?.onZapChannel?(1)
                },
                previous: { [weak self] in
                    self?.onZapChannel?(-1)
                }
            )
        } else if case .episode = item {
            var nextHandler: (@MainActor () -> Void)?
            if nextEpisode != nil {
                nextHandler = { @MainActor [weak self] in
                    self?.playNextEpisode()
                }
            }
            var prevHandler: (@MainActor () -> Void)?
            if previousEpisode != nil {
                prevHandler = { @MainActor [weak self] in
                    self?.playPreviousEpisode()
                }
            }
            engine.setNowPlayingTrackCommands(next: nextHandler, previous: prevHandler)
        } else {
            engine.setNowPlayingTrackCommands(next: nil, previous: nil)
        }
    }

    // MARK: - Progress Persistence

    func startProgressTimer() {
        progressTimerTask?.cancel()
        progressTimerTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(10))
                guard !Task.isCancelled, let self else { break }
                await MainActor.run {
                    self.commitCurrentProgress()
                }
            }
        }
    }

    func commitCurrentProgress() {
        guard let item = currentItem else { return }
        let watched = currentItemStartedAt.map { Date().timeIntervalSince($0) } ?? 0
        if item.isLive {
            onSaveProgress?(item, 0, 0, watched)
        } else {
            let pos = engine.clock.currentTime
            let dur = duration
            if pos > 3, dur > 10 {
                onSaveProgress?(item, pos, dur, watched)
            }
            if case .episode = item,
               let next = nextEpisode,
               let series = activeSeriesForQueue,
               prewarmedEpisodeID != next.id,
               dur > 60,
               (dur - pos) <= 55 {
                prewarmedEpisodeID = next.id
                onPrewarmNextEpisode?(next, series)
            }
        }
    }

    var isPlaying: Bool {
        playbackState == .playing
    }

    var isBusy: Bool {
        if isResolvingStream || isShowingUnrequestedPauseBuffering { return true }
        switch playbackPhase {
        case .loading, .rebuffering, .stalled:
            return true
        default:
            return playbackState == .loading
        }
    }

    var isBuffering: Bool {
        if isShowingUnrequestedPauseBuffering { return true }
        switch playbackPhase {
        case .rebuffering, .stalled:
            return true
        default:
            return false
        }
    }

    var effectiveLoadingText: String {
        if isResolvingStream {
            return loadingStatusText
        }
        if isShowingUnrequestedPauseBuffering {
            return "Buffering..."
        }
        switch playbackPhase {
        case .rebuffering, .stalled:
            return "Buffering..."
        case .loading:
            return "Connecting to stream..."
        default:
            return loadingStatusText
        }
    }

    var videoFormatBadge: String? {
        switch videoFormat {
        case .dolbyVision: return "Dolby Vision"
        case .hdr10Plus: return "HDR10+"
        case .hdr10: return "HDR10"
        case .hlg: return "HLG"
        case .sdr: return nil
        }
    }

    var effectiveVideoSize: (width: Int, height: Int) {
        if sourceVideoWidth > 0 && sourceVideoHeight > 0 {
            return (sourceVideoWidth, sourceVideoHeight)
        }
        if let size = engine.currentAVPlayerItem?.presentationSize, size.width > 0, size.height > 0 {
            return (Int(size.width.rounded()), Int(size.height.rounded()))
        }
        return (0, 0)
    }

    var resolutionBadge: String? {
        let h = effectiveVideoSize.height
        if h >= 2000 { return "4K" }
        if h >= 1000 { return "1080p" }
        if h >= 700 { return "720p" }
        if h > 0 { return "SD" }
        return nil
    }

    var effectiveOutputFPS: Double? {
        guard let fps = sourceFrameRate, fps > 1 else { return nil }
        return fps * (activeDeinterlace?.outputFrameRateFactor ?? 1.0)
    }

    var highFrameRateBadge: String? {
        guard let fps = effectiveOutputFPS else { return nil }
        if fps >= 58 { return "60 FPS" }
        if fps >= 48 { return "50 FPS" }
        return nil
    }

    var upscaleSplitBadgeLabel: String {
        if let status = activeUpscaleStatus, status.disabledReason == nil {
            switch status.scaler {
            case .fsrcnnx:
                return videoEnhancer.sharpness > 0.01 ? "FSRCNNX + CfL + RCAS" : "FSRCNNX + CfL"
            case .lineArt:
                return "ANIME 2× CNN"
            case .lanczos:
                if status.ewaLanczos != nil {
                    return videoEnhancer.sharpness > 0.01 ? "EWA + RCAS" : "EWA LANCZOS"
                }
                return videoEnhancer.sharpness > 0.01 ? "LANCZOS + RCAS" : "LANCZOS-3"
            case .automatic:
                if status.mlScale != nil { return "VT AI SUPERRES" }
                return status.ewaLanczos != nil ? "EWA LANCZOS" : "LANCZOS-3"
            }
        }
        if videoEnhancer.sharpness > 0.01 && liveClarityMode != .nativeBypass {
            return "METAL RCAS"
        }
        return "ENHANCED"
    }

    var clarityHUDMicroBadge: String? {
        if upscaleCompareMode == .splitWipe {
            return "A/B Split"
        }
        if upscaleCompareMode == .originalFull {
            return "Original"
        }
        if let status = activeUpscaleStatus, status.disabledReason == nil {
            let targetW = Int(status.targetSize.width.rounded())
            let resTag = targetW >= 3600 ? "4K" : (targetW >= 2400 ? "1440p" : "HD+")
            switch status.scaler {
            case .fsrcnnx:
                return "\(resTag) Neural"
            case .lineArt:
                return "\(resTag) Anime"
            case .lanczos:
                return status.ewaLanczos != nil ? "\(resTag) EWA" : "\(resTag) Lanczos"
            case .automatic:
                if status.mlScale != nil { return "\(resTag) VT AI" }
                return status.ewaLanczos != nil ? "\(resTag) EWA" : "\(resTag) Lanczos"
            }
        }
        if activeVideoFilterSpec.hasNonZeroFilter && !activeVideoFilterSpec.engineHandlesUpscaleAndRCAS {
            return "RCAS"
        }
        return nil
    }

    var upscalePipelineSummary: (source: String, output: String) {
        var srcParts: [String] = []
        let dims = effectiveVideoSize
        if dims.width > 0 && dims.height > 0 {
            srcParts.append("\(dims.width)×\(dims.height)")
        } else if let res = resolutionBadge {
            srcParts.append(res)
        }
        if let fps = effectiveOutputFPS {
            srcParts.append(TelemetryFormatting.fps(fps.rounded()))
        }
        if let mbps = liveTelemetry?.instantBitrateMbps ?? liveTelemetry?.averageBitrateMbps, mbps > 0.1 {
            srcParts.append(TelemetryFormatting.mbps(mbps, decimals: 1))
        }
        let src = srcParts.isEmpty ? "Live Stream" : srcParts.joined(separator: " · ")

        if videoFormat != .sdr {
            return (src, "\(videoFormatBadge ?? "HDR") Direct Pass-Through")
        }
        if upscaleCompareMode == .originalFull || (liveClarityMode == .nativeBypass && !customVideoEnhancerOverride) {
            return (src, "Original Unprocessed Source")
        }
        if let status = activeUpscaleStatus, status.disabledReason == nil {
            let target = "\(Int(status.targetSize.width.rounded()))×\(Int(status.targetSize.height.rounded()))"
            let rcasTag = videoEnhancer.sharpness > 0.01 ? " + RCAS" : ""
            let gpuTag = status.meanGPUMs.map { String(format: " (%.1f ms GPU)", $0) } ?? ""
            switch status.scaler {
            case .fsrcnnx:
                return (src, "\(target) · FSRCNNX 2× + CfL\(rcasTag)\(gpuTag)")
            case .lineArt:
                return (src, "\(target) · Anime4K CNN 2×\(rcasTag)\(gpuTag)")
            case .lanczos:
                let base = status.ewaLanczos != nil ? "EWA Lanczos Sharp" : "Lanczos-3"
                return (src, "\(target) · \(base)\(rcasTag)\(gpuTag)")
            case .automatic:
                if let ml = status.mlScale {
                    return (src, "\(target) · VT SuperRes \(TelemetryFormatting.decimal(Double(ml)))×\(gpuTag)")
                }
                let base = status.ewaLanczos != nil ? "EWA Lanczos Sharp" : "Lanczos-3"
                return (src, "\(target) · \(base)\(rcasTag)\(gpuTag)")
            }
        }
        if activeVideoFilterSpec.hasNonZeroFilter {
            return (src, "Native Display · Metal RCAS")
        }
        return (src, "Native Display Scaling")
    }

    var scanAndMotionSummary: String {
        let outFPS = effectiveOutputFPS
        let fpsPart = outFPS.map { TelemetryFormatting.fps($0.rounded()) }
        if let deint = activeDeinterlace {
            let hwLabel = deint.isHardware ? "HW" : "SW"
            if let fpsPart {
                return "Interlaced → \(fpsPart) (\(hwLabel))"
            }
            return "Interlaced (\(hwLabel) Deint)"
        }
        switch sourceVideoScan {
        case .interlaced(let order):
            let orderTag: String = switch order {
            case .topFieldFirst: "TFF"
            case .bottomFieldFirst: "BFF"
            case .unknown: "Interlaced"
            }
            if let fpsPart {
                return "Interlaced \(orderTag) · \(fpsPart)"
            }
            return "Interlaced \(orderTag)"
        case .progressive:
            if let fpsPart {
                return "Progressive · \(fpsPart)"
            }
            return "Progressive"
        case .unknown:
            if let fpsPart {
                return "Broadcast · \(fpsPart)"
            }
            return "—"
        }
    }

    var upscaleDetailSummary: String {
        guard let status = activeUpscaleStatus else {
            if liveClarityMode == .nativeBypass {
                return "Off (Native Bypass)"
            }
            if activeVideoFilterSpec.hasNonZeroFilter && !activeVideoFilterSpec.engineHandlesUpscaleAndRCAS {
                return "Native Display + Metal RCAS"
            }
            return "Native Display Scaling"
        }
        if let disabled = status.disabledReason {
            return "Bypassed (\(disabled))"
        }
        let targetW = Int(status.targetSize.width.rounded())
        let targetH = Int(status.targetSize.height.rounded())
        let targetShort: String = if targetW >= 3600 && targetH >= 2000 {
            "4K"
        } else if targetW >= 2400 && targetH >= 1350 {
            "1440p"
        } else {
            "\(targetW)×\(targetH)"
        }
        let rcasTag = videoEnhancer.sharpness > 0.01 ? " + RCAS" : ""
        let gpuTag = status.meanGPUMs.map { String(format: " (%.1f ms)", $0) } ?? ""
        if status.scaler == .fsrcnnx {
            return "FSRCNNX 2× + CfL\(rcasTag) → \(targetShort)\(gpuTag)"
        }
        if let ewa = status.ewaLanczos {
            let filterName: String = switch ewa.filter {
            case .ewaLanczosSharp: "EWA Sharp"
            case .ewaLanczos4Sharpest: "EWA 4 Sharpest"
            case .ewaLanczos: "EWA Lanczos"
            }
            let suffix = ewa.sigmoid ? " (Sig)" : ""
            return "\(filterName)\(suffix)\(rcasTag) → \(targetShort)\(gpuTag)"
        }
        if let ml = status.mlScale {
            return "VT SuperRes \(TelemetryFormatting.decimal(Double(ml)))× → \(targetShort)\(gpuTag)"
        }
        if status.scaler == .lineArt {
            return "Anime4K 2×\(rcasTag) → \(targetShort)\(gpuTag)"
        }
        return "Lanczos-3\(rcasTag) → \(targetShort)\(gpuTag)"
    }

    static let filenameTimestampFormat = Date.VerbatimFormatStyle(
        format: "\(year: .padded(4))\(month: .twoDigits)\(day: .twoDigits)-\(hour: .twoDigits(clock: .twentyFourHour, hourCycle: .zeroBased))\(minute: .twoDigits)\(second: .twoDigits)",
        locale: Locale(identifier: "en_US_POSIX"),
        timeZone: .autoupdatingCurrent,
        calendar: Calendar(identifier: .gregorian)
    )

    // MARK: - Bindable Projections

    var effectiveVolumeBinding: Double {
        get { Double(isMuted ? 0 : volume) }
        set { setVolume(Float(newValue)) }
    }

    var audioDelayBinding: Double {
        get { audioDelaySeconds }
        set { setAudioDelay(newValue) }
    }

    var nightModeBinding: Bool {
        get { isNightModeEnabled }
        set { setNightMode(newValue) }
    }

    var dialogueBoostBinding: Double {
        get { dialogueBoostDB }
        set { setDialogueBoost(newValue) }
    }

    var subtitleDelayBinding: Double {
        get { subtitleDelaySeconds }
        set { setSubtitleDelay(newValue, showOSD: false) }
    }

    var pictureCropBinding: PictureCropMode {
        get { pictureCropMode }
        set { setPictureCropMode(newValue) }
    }
}
