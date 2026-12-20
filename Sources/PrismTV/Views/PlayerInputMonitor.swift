import AppKit
import StalkerKit
import SwiftUI

/// Transparent AppKit interaction layer placed directly over `AetherPlayerSurface`.
/// Separates single-click from double-click cleanly (no accidental Play/Pause when entering Fullscreen)
/// and adds smooth two-finger vertical trackpad scrolling for volume + horizontal scrolling for seeking.
struct VideoStageInteractionSurface: NSViewRepresentable {
    let onSingleClick: @MainActor () -> Void
    let onDoubleClick: @MainActor (_ optionHeld: Bool, _ window: NSWindow?) -> Void
    let onVolumeScroll: @MainActor (_ delta: Float) -> Void
    let onSeekScroll: @MainActor (_ deltaSeconds: Double) -> Void
    var onDragChanged: (@MainActor (_ translation: CGSize) -> Void)? = nil
    var onDragEnded: (@MainActor (_ translation: CGSize, _ velocity: CGSize, _ commandHeld: Bool) -> Void)? = nil
    var onMagnifyChanged: (@MainActor (_ cumulativeMagnification: CGFloat) -> Void)? = nil
    var onMagnifyEnded: (@MainActor () -> Void)? = nil

    func makeNSView(context: Context) -> VideoInteractionNSView {
        let view = VideoInteractionNSView()
        updateCallbacks(view)
        return view
    }

    func updateNSView(_ nsView: VideoInteractionNSView, context: Context) {
        updateCallbacks(nsView)
    }

    private func updateCallbacks(_ view: VideoInteractionNSView) {
        view.onSingleClick = onSingleClick
        view.onDoubleClick = onDoubleClick
        view.onVolumeScroll = onVolumeScroll
        view.onSeekScroll = onSeekScroll
        view.onDragChanged = onDragChanged
        view.onDragEnded = onDragEnded
        view.onMagnifyChanged = onMagnifyChanged
        view.onMagnifyEnded = onMagnifyEnded
    }
}

final class VideoInteractionNSView: NSView {
    var onSingleClick: (@MainActor () -> Void)?
    var onDoubleClick: (@MainActor (_ optionHeld: Bool, _ window: NSWindow?) -> Void)?
    var onVolumeScroll: (@MainActor (_ delta: Float) -> Void)?
    var onSeekScroll: (@MainActor (_ deltaSeconds: Double) -> Void)?
    var onDragChanged: (@MainActor (_ translation: CGSize) -> Void)?
    var onDragEnded: (@MainActor (_ translation: CGSize, _ velocity: CGSize, _ commandHeld: Bool) -> Void)?
    var onMagnifyChanged: (@MainActor (_ cumulativeMagnification: CGFloat) -> Void)?
    var onMagnifyEnded: (@MainActor () -> Void)?

    private var pendingSingleClickTask: Task<Void, Never>?
    private var horizontalScrollAccumulator: CGFloat = 0
    private var dragStartScreenPoint: NSPoint?
    private var lastDragScreenPoint: NSPoint?
    private var lastDragTimestamp: TimeInterval = 0
    private var dragVelocity: CGSize = .zero
    private var didStartDrag: Bool = false
    private var magnifyAccumulator: CGFloat = 0

    override var acceptsFirstResponder: Bool { false }
    override var mouseDownCanMoveWindow: Bool { false }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        true
    }

    private func resetDragTracking() {
        dragStartScreenPoint = nil
        lastDragScreenPoint = nil
        lastDragTimestamp = 0
        dragVelocity = .zero
        didStartDrag = false
    }

    override func mouseDown(with event: NSEvent) {
        if self.window?.firstResponder is NSTextView {
            self.window?.makeFirstResponder(nil)
        }
        if event.clickCount >= 2 {
            resetDragTracking()
            pendingSingleClickTask?.cancel()
            pendingSingleClickTask = nil
            guard event.clickCount == 2 else { return }
            let optionHeld = event.modifierFlags.contains(.option)
            let win = self.window
            MainActor.assumeIsolated {
                self.onDoubleClick?(optionHeld, win)
            }
            return
        }

        if event.clickCount == 1 {
            let screenPt = NSEvent.mouseLocation
            dragStartScreenPoint = screenPt
            lastDragScreenPoint = screenPt
            lastDragTimestamp = event.timestamp
            dragVelocity = .zero
            didStartDrag = false

            pendingSingleClickTask?.cancel()
            pendingSingleClickTask = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(250))
                guard !Task.isCancelled, let self, !self.didStartDrag else { return }
                self.onSingleClick?()
            }
        }
    }

    override func mouseDragged(with event: NSEvent) {
        guard let start = dragStartScreenPoint, onDragChanged != nil else {
            super.mouseDragged(with: event)
            return
        }

        let current = NSEvent.mouseLocation
        let dx = current.x - start.x
        let dySwiftUI = start.y - current.y

        if !didStartDrag {
            guard hypot(dx, dySwiftUI) >= 4.0 else { return }
            pendingSingleClickTask?.cancel()
            pendingSingleClickTask = nil
            didStartDrag = true
        }

        if let last = lastDragScreenPoint {
            let dt = max(event.timestamp - lastDragTimestamp, 1.0 / 240.0)
            let vx = (current.x - last.x) / dt
            let vy = (last.y - current.y) / dt
            dragVelocity = CGSize(
                width: dragVelocity.width * 0.65 + vx * 0.35,
                height: dragVelocity.height * 0.65 + vy * 0.35
            )
        }
        lastDragScreenPoint = current
        lastDragTimestamp = event.timestamp

        let translation = CGSize(width: dx, height: dySwiftUI)
        MainActor.assumeIsolated {
            self.onDragChanged?(translation)
        }
    }

    override func mouseUp(with event: NSEvent) {
        if didStartDrag, let start = dragStartScreenPoint {
            pendingSingleClickTask?.cancel()
            pendingSingleClickTask = nil
            let current = NSEvent.mouseLocation
            let translation = CGSize(width: current.x - start.x, height: start.y - current.y)
            let velocity = dragVelocity
            let cmdHeld = event.modifierFlags.contains(.command)
            resetDragTracking()
            MainActor.assumeIsolated {
                self.onDragEnded?(translation, velocity, cmdHeld)
            }
            return
        }
        resetDragTracking()
        super.mouseUp(with: event)
    }

    override func magnify(with event: NSEvent) {
        guard onMagnifyChanged != nil || onMagnifyEnded != nil else {
            super.magnify(with: event)
            return
        }
        if event.phase == .began {
            magnifyAccumulator = 0
        }
        magnifyAccumulator += event.magnification
        let total = magnifyAccumulator
        MainActor.assumeIsolated {
            self.onMagnifyChanged?(total)
        }
        if event.phase == .ended || event.phase == .cancelled {
            magnifyAccumulator = 0
            MainActor.assumeIsolated {
                self.onMagnifyEnded?()
            }
        }
    }

    /// Captures macOS two-finger trackpad double-tap (Smart Zoom) over the video stage and routes it
    /// to edge-to-edge video fullscreen instead of letting AppKit zoom the window/tab.
    override func smartMagnify(with event: NSEvent) {
        if self.window?.firstResponder is NSTextView {
            self.window?.makeFirstResponder(nil)
        }
        pendingSingleClickTask?.cancel()
        pendingSingleClickTask = nil
        let optionHeld = event.modifierFlags.contains(.option)
        let win = self.window
        MainActor.assumeIsolated {
            self.onDoubleClick?(optionHeld, win)
        }
    }

    override func scrollWheel(with event: NSEvent) {
        let dy = event.scrollingDeltaY
        let dx = event.scrollingDeltaX

        if abs(dy) > abs(dx), abs(dy) > 0.2 {
            let scale: Float = event.hasPreciseScrollingDeltas ? 0.004 : 0.035
            let delta = Float(dy) * scale
            MainActor.assumeIsolated {
                self.onVolumeScroll?(delta)
            }
            return
        }

        if abs(dx) > abs(dy), abs(dx) > 0.5 {
            horizontalScrollAccumulator += dx
            let threshold: CGFloat = event.hasPreciseScrollingDeltas ? 24 : 2
            if abs(horizontalScrollAccumulator) >= threshold {
                let step: Double = horizontalScrollAccumulator > 0 ? 5 : -5
                horizontalScrollAccumulator = 0
                MainActor.assumeIsolated {
                    self.onSeekScroll?(step)
                }
            }
            return
        }

        super.scrollWheel(with: event)
    }
}

/// Global window-scoped keyboard router modeled after IINA, Infuse 8, YouTube, and TiviMate.
/// Strictly respects active text editors (`NSTextView`) and open modal sheets so typing search queries
/// or credentials is never hijacked.
struct PlayerKeyboardMonitor: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let app: AppModel

    @State private var monitorToken: Any?

    func body(content: Content) -> some View {
        content
            .onAppear {
                installMonitor()
            }
            .onDisappear {
                removeMonitor()
            }
    }

    private func installMonitor() {
        guard monitorToken == nil else { return }
        monitorToken = NSEvent.addLocalMonitorForEvents(matching: [.keyDown]) { event in
            let keyCode = event.keyCode
            let chars = event.charactersIgnoringModifiers ?? ""
            let modRaw = event.modifierFlags.rawValue
            let consumed = MainActor.assumeIsolated {
                self.handleKeyDown(
                    keyCode: keyCode,
                    chars: chars,
                    modifiers: NSEvent.ModifierFlags(rawValue: modRaw)
                )
            }
            return consumed ? nil : event
        }
    }

    private func removeMonitor() {
        if let token = monitorToken {
            NSEvent.removeMonitor(token)
            monitorToken = nil
        }
    }

    @MainActor
    private func handleKeyDown(keyCode: UInt16, chars: String, modifiers: NSEvent.ModifierFlags) -> Bool {
        // 1. Never intercept keys while a modal sheet is open or a text field is being edited.
        if app.hasModalSheetPresented {
            return false
        }
        if let keyWin = NSApp.keyWindow, let responder = keyWin.firstResponder, responder is NSTextView {
            let hiddenBehindTheatre = app.player.isTheatreMode
                && app.player.currentItem != nil
                && !app.player.showChannelDrawer
                && keyWin.attachedSheet == nil
            if hiddenBehindTheatre {
                keyWin.makeFirstResponder(nil)
            } else {
                return false
            }
        }

        let mods = modifiers.intersection(.deviceIndependentFlagsMask)
        // Let Command/Control combos flow through the macOS Menu Bar.
        if mods.contains(.command) || mods.contains(.control) {
            return false
        }

        let lower = chars.lowercased()
        let player = app.player

        // 2. Multi-View active keyboard controls when main single-stream player is idle.
        if app.selectedSection == .multiView && player.currentItem == nil {
            return handleMultiViewKey(lower: lower, keyCode: keyCode)
        }

        // 3. Direct numeric channel entry even while browsing Live TV with no stream playing yet.
        if player.currentItem == nil {
            if app.selectedSection == .liveTV, mods.isEmpty {
                if let digit = lower.first, digit.isNumber {
                    app.pushNumericChannelDigit(digit)
                    return true
                }
                if keyCode == 36 || keyCode == 76, !app.numericChannelBuffer.isEmpty {
                    app.commitNumericChannelEntry()
                    return true
                }
                if keyCode == 51, !app.numericChannelBuffer.isEmpty {
                    app.dropLastNumericChannelDigit()
                    return true
                }
                if keyCode == 53, !app.numericChannelBuffer.isEmpty {
                    app.cancelNumericChannelEntry()
                    return true
                }
            }
            if chars == "?" || (lower == "/" && mods.contains(.shift)) {
                player.showShortcutsOverlay.toggle()
                return true
            }
            if keyCode == 53, player.showShortcutsOverlay {
                player.showShortcutsOverlay = false
                return true
            }
            return false
        }

        // 4. Active Cinema Player shortcuts (works in both Embedded stage and Theatre / Fullscreen).
        guard let item = player.currentItem else { return false }

        // Escape: smart hierarchical dismiss ladder
        if keyCode == 53 {
            if !app.numericChannelBuffer.isEmpty {
                app.cancelNumericChannelEntry()
                return true
            }
            if player.showShortcutsOverlay {
                player.showShortcutsOverlay = false
                return true
            }
            if player.showTuningPopover {
                player.showTuningPopover = false
                return true
            }
            if player.showStatsOverlay {
                player.showStatsOverlay = false
                return true
            }
            if player.showChannelDrawer {
                prismAnimate(reduceMotion, .spring(duration: 0.25)) {
                    player.showChannelDrawer = false
                }
                return true
            }
            if player.pip.isFloatingPanelActive {
                app.closeFloatingPiP(bringMainToFront: true)
                return true
            }
            if player.externalDisplay.isActive {
                app.returnFromExternalDisplay()
                return true
            }
            if player.isVideoFullscreen || player.isTheatreMode {
                player.exitVideoFullscreen()
                return true
            }
            if let win = player.resolveMainAppWindow(), win.styleMask.contains(.fullScreen) {
                win.toggleFullScreen(nil)
                return true
            }
            return false
        }

        // Return / Enter commits numeric channel entry
        if (keyCode == 36 || keyCode == 76) && !app.numericChannelBuffer.isEmpty {
            app.commitNumericChannelEntry()
            return true
        }

        // Shortcuts Cheat Sheet (?)
        if chars == "?" || (lower == "/" && mods.contains(.shift)) {
            prismAnimate(reduceMotion, .easeInOut(duration: 0.18)) {
                player.toggleShortcutsOverlay()
            }
            return true
        }

        // Digits 0-9: Live TV numeric tuner OR VOD/Catch-Up percentage jump
        if mods.isEmpty, let digitChar = lower.first, digitChar.isNumber, let digit = Int(String(digitChar)) {
            if item.isLive {
                app.pushNumericChannelDigit(digitChar)
            } else {
                player.seekToPercentage(Double(digit) * 0.1)
            }
            return true
        }

        // Frame Step Backward / Forward (, / .)
        if lower == "," && mods.isEmpty && !item.isRadio {
            player.stepFrame(forward: false)
            player.requestHUDWake()
            return true
        }
        if lower == "." && mods.isEmpty && !item.isRadio {
            player.stepFrame(forward: true)
            player.requestHUDWake()
            return true
        }

        // Instant Replay -15s / -30s (R / Shift+R)
        if lower == "r" && (mods.isEmpty || mods == .shift) && !item.isRadio {
            player.instantReplay(seconds: mods.contains(.shift) ? 30 : 15)
            player.requestHUDWake()
            return true
        }

        // Space or K: Play / Pause
        if (keyCode == 49 || lower == "k") && mods.isEmpty {
            let willPlay = !player.isPlaying
            player.togglePlayPause()
            player.flashOSD(
                symbol: willPlay ? "play.fill" : "pause.fill",
                title: willPlay ? "Playing" : "Paused"
            )
            player.requestHUDWake()
            return true
        }

        // Left / Right Arrows (and J / L): Seek
        if keyCode == 123 || (lower == "j" && mods.isEmpty) {
            if mods.contains(.option) {
                player.jumpChapter(forward: false)
                return true
            }
            if item.isLive && player.engine.clock.seekableLiveRange == nil {
                player.flashOSD(symbol: "dot.radiowaves.left.and.right", title: "Live Broadcast")
                return true
            }
            let delta = mods.contains(.shift) ? -60.0 : -Double(app.preferences.skipIntervalSeconds)
            player.skip(by: delta)
            player.flashOSD(
                symbol: mods.contains(.shift) ? "gobackward.60" : skipSymbol(seconds: app.preferences.skipIntervalSeconds, forward: false),
                title: mods.contains(.shift) ? "-1:00" : "-\(app.preferences.skipIntervalSeconds)s"
            )
            return true
        }

        if keyCode == 124 || (lower == "l" && mods.isEmpty) {
            if mods.contains(.option) {
                player.jumpChapter(forward: true)
                return true
            }
            if item.isLive && player.engine.clock.seekableLiveRange == nil {
                player.flashOSD(symbol: "dot.radiowaves.left.and.right", title: "Live Broadcast")
                return true
            }
            let delta = mods.contains(.shift) ? 60.0 : Double(app.preferences.skipIntervalSeconds)
            player.skip(by: delta)
            player.flashOSD(
                symbol: mods.contains(.shift) ? "goforward.60" : skipSymbol(seconds: app.preferences.skipIntervalSeconds, forward: true),
                title: mods.contains(.shift) ? "+1:00" : "+\(app.preferences.skipIntervalSeconds)s"
            )
            return true
        }

        // Up / Down Arrows: Volume (or Option+Up/Down for Live Channel Zap)
        if keyCode == 126 {
            if mods.contains(.option) && item.isLive {
                app.zapChannel(offset: -1)
                return true
            }
            if mods.isEmpty {
                player.adjustVolume(by: 0.05)
                let pct = Int((player.volume * 100).rounded())
                player.flashOSD(symbol: volumeSymbol(for: player), title: "Volume \(pct)%", progress: Double(player.volume))
                return true
            }
        }

        if keyCode == 125 {
            if mods.contains(.option) && item.isLive {
                app.zapChannel(offset: 1)
                return true
            }
            if mods.isEmpty {
                player.adjustVolume(by: -0.05)
                let pct = Int((player.isMuted ? 0 : player.volume * 100).rounded())
                player.flashOSD(symbol: volumeSymbol(for: player), title: "Volume \(pct)%", progress: Double(player.isMuted ? 0 : player.volume))
                return true
            }
        }

        // PageUp / PageDown: Channel Zap
        if keyCode == 116 && item.isLive {
            app.zapChannel(offset: -1)
            return true
        }
        if keyCode == 121 && item.isLive {
            app.zapChannel(offset: 1)
            return true
        }

        // Backspace / Delete: numeric backspace -> Live Last Channel Recall -> VOD Reset Speed
        if keyCode == 51 {
            if !app.numericChannelBuffer.isEmpty {
                app.dropLastNumericChannelDigit()
                return true
            }
            if item.isLive {
                app.recallPreviousChannel()
                return true
            }
            player.resetPlaybackRate()
            return true
        }

        // Single-letter & bracket shortcuts
        switch lower {
        case "m" where mods.isEmpty:
            player.toggleMute()
            let pct = Int((player.isMuted ? 0 : player.volume * 100).rounded())
            player.flashOSD(
                symbol: player.isMuted ? "speaker.slash.fill" : volumeSymbol(for: player),
                title: player.isMuted ? "Muted" : "Volume \(pct)%",
                progress: Double(player.isMuted ? 0 : player.volume)
            )
            return true

        case "f" where mods.isEmpty:
            player.toggleVideoFullscreen()
            player.requestHUDWake()
            return true

        case "t" where mods.isEmpty:
            prismAnimate(reduceMotion, .easeInOut(duration: 0.2)) {
                player.isTheatreMode.toggle()
            }
            player.requestHUDWake()
            return true

        case "p":
            if mods.contains(.shift) && !item.isRadio {
                player.captureVideoSnapshot()
                player.requestHUDWake()
                return true
            }
            if mods.isEmpty {
                player.togglePiP()
                return true
            }
            return false

        case "i" where mods.isEmpty:
            prismAnimate(reduceMotion, .easeInOut(duration: 0.16)) {
                player.toggleStatsOverlay()
            }
            return true

        case "g", "e":
            if mods.contains(.shift) {
                if case .channel(let ch) = item, ch.supportsCatchup {
                    app.catchupBrowserChannel = ch
                    return true
                }
            } else if item.isLive {
                prismAnimate(reduceMotion, .spring(duration: 0.24)) {
                    player.toggleChannelDrawer()
                }
                player.requestHUDWake()
                return true
            }
            return false

        case "s":
            if mods.contains(.option) && !item.isRadio {
                prismAnimate(reduceMotion, .easeInOut(duration: 0.16)) {
                    player.toggleSubtitleStudio()
                }
                player.requestHUDWake()
            } else if mods.contains(.shift) {
                player.toggleSubtitlesOnOff()
            } else if mods.isEmpty {
                player.cycleSubtitleTrack()
            } else {
                return false
            }
            return true

        case "c":
            if mods.contains(.shift) {
                player.copyActiveSubtitleText()
            } else if mods.isEmpty {
                player.cycleSubtitleTrack()
            } else {
                return false
            }
            return true

        case "a" where mods.isEmpty:
            player.cycleAudioTrack()
            return true

        case "v", "z":
            if lower == "v" && mods.contains(.shift) && !item.isRadio {
                player.cyclePictureCropMode()
                player.requestHUDWake()
                return true
            }
            if mods.isEmpty && !item.isRadio {
                player.cycleAspectMode()
                return true
            }
            return false

        case "d" where mods.isEmpty:
            app.toggleFavoriteCurrentPlaying()
            return true

        case "b" where mods.isEmpty && item.isLive:
            app.recallPreviousChannel()
            return true

        case "h" where mods.isEmpty && item.isLive:
            player.hopToNextStreamServer()
            player.requestHUDWake()
            return true

        case "u" where !item.isRadio:
            if mods.contains(.shift) {
                player.toggleUpscaleSplitCompare()
                player.requestHUDWake()
                return true
            }
            if mods.isEmpty {
                player.cycleLiveClarityMode()
                app.preferences.liveClarityMode = player.liveClarityMode
                app.preferences.videoEnhancer = player.videoEnhancer
                app.preferences.customVideoEnhancerOverride = false
                app.savePreferences()
                player.requestHUDWake()
                return true
            }
            return false

        case "[":
            if mods.contains(.shift) {
                player.stepSubtitleDelay(delta: -0.05)
                return true
            }
            if mods.isEmpty {
                if item.isLive {
                    app.zapChannel(offset: -1)
                } else {
                    player.stepPlaybackRate(delta: -0.25)
                }
                return true
            }
            return false

        case "]":
            if mods.contains(.shift) {
                player.stepSubtitleDelay(delta: 0.05)
                return true
            }
            if mods.isEmpty {
                if item.isLive {
                    app.zapChannel(offset: 1)
                } else {
                    player.stepPlaybackRate(delta: 0.25)
                }
                return true
            }
            return false

        case "\\":
            if mods.contains(.shift) {
                player.resetSubtitleDelay()
                return true
            }
            if mods.isEmpty && !item.isLive {
                player.resetPlaybackRate()
                return true
            }
            return false

        default:
            return false
        }
    }

    @MainActor
    private func handleMultiViewKey(lower: String, keyCode: UInt16) -> Bool {
        let mv = app.multiView
        if let digit = Int(lower), digit >= 1, digit <= mv.layout.visibleSlotCount {
            mv.focusSlot(digit - 1)
            return true
        }
        switch lower {
        case "m":
            mv.toggleMuteAll()
            return true
        case "f":
            if let ch = mv.slot(atVisualPosition: mv.focusedSlotIndex).channel {
                mv.stopAll()
                app.selectedSection = .liveTV
                app.playChannel(ch)
                app.player.enterVideoFullscreen()
                return true
            }
        default:
            break
        }
        if keyCode == 126 {
            mv.setMasterVolume(mv.masterVolume + 0.05)
            return true
        }
        if keyCode == 125 {
            mv.setMasterVolume(mv.masterVolume - 0.05)
            return true
        }
        if keyCode == 36 || keyCode == 76 {
            if let ch = mv.slot(atVisualPosition: mv.focusedSlotIndex).channel {
                mv.stopAll()
                app.selectedSection = .liveTV
                app.playChannel(ch)
                app.player.enterVideoFullscreen()
                return true
            }
        }
        return false
    }

    private func volumeSymbol(for player: PlayerController) -> String {
        if player.isMuted || player.volume <= 0.01 { return "speaker.slash.fill" }
        if player.volume < 0.35 { return "speaker.wave.1.fill" }
        if player.volume < 0.7 { return "speaker.wave.2.fill" }
        return "speaker.wave.3.fill"
    }

    private func skipSymbol(seconds: Int, forward: Bool) -> String {
        let dir = forward ? "goforward" : "gobackward"
        switch seconds {
        case 5, 10, 15, 30, 45, 60:
            return "\(dir).\(seconds)"
        default:
            return "\(dir).10"
        }
    }
}
