import AVFoundation
import AVKit
import AppKit
import Foundation
import QuartzCore
import StalkerKit
import SwiftUI

/// Dedicated borderless, aspect-locked, always-on-top floating PiP panel that joins all Spaces
/// and stays visible over fullscreen apps on every AetherEngine playback route (native, loopback, software Crystal 5K).
@MainActor
final class BorderlessFloatingPiPPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    init(contentRect: NSRect) {
        super.init(
            contentRect: contentRect,
            styleMask: [.borderless, .nonactivatingPanel, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        level = .floating
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        isMovableByWindowBackground = false
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        hidesOnDeactivate = false
        minSize = NSSize(width: 260, height: 146)
        maxSize = NSSize(width: 960, height: 540)
        aspectRatio = NSSize(width: 16, height: 9)
    }
}

/// Coordinates native macOS `AVPictureInPictureController` (when an `AVPlayerLayer` is active)
/// and owns the dedicated borderless Floating PiP `NSPanel` that works across every playback route.
@MainActor
@Observable
final class PiPController: NSObject, AVPictureInPictureControllerDelegate, NSWindowDelegate {
    private static let placementStorageKey = "prismtv.pip.placement"
    private static let widthStorageKey = "prismtv.pip.width"
    private static let margin: CGFloat = 20
    private static let minWidth: CGFloat = 260
    private static let maxWidth: CGFloat = 960
    private static let defaultWidth: CGFloat = 440

    var isPiPActive: Bool = false
    var isFloatingPanelActive: Bool = false
    var isMiniPlayerActive: Bool { isFloatingPanelActive }
    var activeCorner: MiniPlayerCorner = .bottomTrailing
    var isActivelyResizing: Bool = false
    var liveSizeBadgeText: String? = nil
    @ObservationIgnored var onPiPStateChange: (@MainActor (Bool) -> Void)?

    @ObservationIgnored private var pipController: AVPictureInPictureController?
    @ObservationIgnored private weak var boundLayer: AVPlayerLayer?
    @ObservationIgnored private var floatingPanel: BorderlessFloatingPiPPanel?
    @ObservationIgnored private var currentAspectRatio: CGFloat = 16.0 / 9.0
    @ObservationIgnored private var lastPanelWidth: CGFloat
    @ObservationIgnored private var lastPlacement: MiniPlayerPlacement
    @ObservationIgnored private var lastPanelOrigin: NSPoint?
    @ObservationIgnored private var dragStartOrigin: NSPoint?
    @ObservationIgnored private var cornerResizeStartFrame: NSRect?
    @ObservationIgnored private var pinchStartFrame: NSRect?

    override init() {
        let loadedPlacement = Self.loadPlacement()
        self.lastPlacement = loadedPlacement
        self.lastPanelWidth = Self.loadWidth()
        if case .corner(let corner) = loadedPlacement {
            self.activeCorner = corner
        }
        super.init()
    }

    func canStartNativePiP(for layer: AVPlayerLayer?) -> Bool {
        guard AVPictureInPictureController.isPictureInPictureSupported(),
              layer != nil else {
            return false
        }
        return true
    }

    func toggleNativePiP(for layer: AVPlayerLayer?) -> Bool {
        guard AVPictureInPictureController.isPictureInPictureSupported(),
              let layer else {
            return false
        }
        if boundLayer !== layer || pipController == nil {
            boundLayer = layer
            let ctrl = AVPictureInPictureController(playerLayer: layer)
            ctrl?.delegate = self
            pipController = ctrl
        }
        guard let ctrl = pipController else { return false }
        if ctrl.isPictureInPictureActive {
            ctrl.stopPictureInPicture()
            return true
        }
        if ctrl.isPictureInPicturePossible {
            ctrl.startPictureInPicture()
            return true
        }
        return false
    }

    func stopNativePiP() {
        if let ctrl = pipController, ctrl.isPictureInPictureActive {
            ctrl.stopPictureInPicture()
        }
        isPiPActive = false
    }

    func openFloatingPanel<Content: View>(
        aspectRatio ratio: CGFloat = 16.0 / 9.0,
        @ViewBuilder content: () -> Content
    ) {
        stopNativePiP()
        let clampedRatio = MiniPlayerGeometry.clampedAspectRatio(ratio)
        currentAspectRatio = clampedRatio

        let visible = (NSScreen.main ?? NSScreen.screens.first)?.visibleFrame
            ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let width = MiniPlayerGeometry.clampedWidth(
            lastPanelWidth,
            in: visible.size,
            aspectRatio: clampedRatio,
            minWidth: Self.minWidth,
            maxWidth: Self.maxWidth,
            maxWidthFraction: 0.72,
            maxHeightFraction: 0.72,
            margin: Self.margin
        )
        let size = MiniPlayerGeometry.size(forWidth: width, aspectRatio: clampedRatio)
        let origin = MiniPlayerGeometry.origin(
            for: lastPlacement,
            itemSize: size,
            in: visible,
            margin: Self.margin,
            flippedY: false
        )
        lastPanelOrigin = origin
        updateActiveCorner(for: origin, itemSize: size, in: visible)

        // Flip state BEFORE mounting the panel's AetherPlayerSurface so CinemaPlayerView unmounts its surface first.
        isFloatingPanelActive = true
        onPiPStateChange?(true)

        let panel = floatingPanel ?? BorderlessFloatingPiPPanel(
            contentRect: NSRect(origin: origin, size: size)
        )
        panel.delegate = self
        panel.aspectRatio = NSSize(width: clampedRatio, height: 1.0)
        panel.minSize = NSSize(width: Self.minWidth, height: max(120, (Self.minWidth / clampedRatio).rounded()))
        panel.maxSize = NSSize(width: Self.maxWidth, height: max(200, (Self.maxWidth / clampedRatio).rounded()))
        panel.setFrame(NSRect(origin: origin, size: size), display: true)

        let hosting = NSHostingView(rootView: content())
        hosting.wantsLayer = true
        hosting.layer?.backgroundColor = CGColor.clear
        panel.contentView = hosting

        floatingPanel = panel
        panel.orderFrontRegardless()
    }

    func closeFloatingPanel(bringMainToFront: Bool = false) {
        dragStartOrigin = nil
        cornerResizeStartFrame = nil
        pinchStartFrame = nil
        isActivelyResizing = false
        liveSizeBadgeText = nil

        if let panel = floatingPanel {
            lastPanelOrigin = panel.frame.origin
            lastPanelWidth = panel.frame.width
            Self.saveWidth(lastPanelWidth)
            Self.savePlacement(lastPlacement)
            panel.delegate = nil
            panel.contentView = nil
            panel.orderOut(nil)
        }
        if isFloatingPanelActive {
            isFloatingPanelActive = false
            onPiPStateChange?(false)
        }
        if bringMainToFront {
            NSApp.activate()
            for window in NSApp.windows where !(window is BorderlessFloatingPiPPanel) && window.canBecomeMain {
                window.makeKeyAndOrderFront(nil)
                break
            }
        }
    }

    func restoreMiniPlayerIfNeeded() {
        if isFloatingPanelActive {
            closeFloatingPanel(bringMainToFront: false)
        }
    }

    func updatePanelDrag(translation: CGSize) {
        guard let panel = floatingPanel else { return }
        if dragStartOrigin == nil {
            dragStartOrigin = panel.frame.origin
        }
        guard let start = dragStartOrigin else { return }
        let nextOrigin = NSPoint(
            x: start.x + translation.width,
            y: start.y - translation.height
        )
        panel.setFrameOrigin(nextOrigin)
        lastPanelOrigin = nextOrigin
    }

    func endPanelDrag(translation: CGSize, velocity: CGSize, commandHeld: Bool) {
        guard let panel = floatingPanel else {
            dragStartOrigin = nil
            return
        }
        let start = dragStartOrigin ?? panel.frame.origin
        dragStartOrigin = nil

        let droppedOrigin = NSPoint(
            x: start.x + translation.width,
            y: start.y - translation.height
        )
        let size = panel.frame.size
        let midPoint = NSPoint(
            x: droppedOrigin.x + size.width * 0.5,
            y: droppedOrigin.y + size.height * 0.5
        )
        let targetScreen = NSScreen.screens.first(where: { $0.frame.contains(midPoint) })
            ?? panel.screen
            ?? NSScreen.main
        guard let visible = targetScreen?.visibleFrame else { return }

        let appKitVelocity = CGSize(width: velocity.width, height: -velocity.height)
        let nextPlacement = MiniPlayerGeometry.placementAfterDrag(
            droppedOrigin: droppedOrigin,
            velocity: appKitVelocity,
            itemSize: size,
            in: visible,
            margin: Self.margin,
            flippedY: false,
            freePlacementHeld: commandHeld
        )
        let targetOrigin = MiniPlayerGeometry.origin(
            for: nextPlacement,
            itemSize: size,
            in: visible,
            margin: Self.margin,
            flippedY: false
        )

        lastPlacement = nextPlacement
        lastPanelOrigin = targetOrigin
        updateActiveCorner(for: targetOrigin, itemSize: size, in: visible)
        Self.savePlacement(nextPlacement)

        if hypot(targetOrigin.x - panel.frame.origin.x, targetOrigin.y - panel.frame.origin.y) > 1.0 {
            let targetFrame = NSRect(origin: targetOrigin, size: size)
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.22
                context.timingFunction = CAMediaTimingFunction(name: .easeOut)
                panel.animator().setFrame(targetFrame, display: true)
            }
        }
    }

    func beginCornerResize() {
        guard let panel = floatingPanel else { return }
        cornerResizeStartFrame = panel.frame
        isActivelyResizing = true
        liveSizeBadgeText = "\(Int(panel.frame.width.rounded())) × \(Int(panel.frame.height.rounded()))"
    }

    func updateCornerResize(handle: MiniPlayerResizeHandle, translation: CGSize) {
        guard let panel = floatingPanel,
              let screen = panel.screen ?? NSScreen.main else { return }
        if cornerResizeStartFrame == nil {
            cornerResizeStartFrame = panel.frame
            isActivelyResizing = true
        }
        guard let start = cornerResizeStartFrame else { return }
        let visible = screen.visibleFrame
        let maxW = MiniPlayerGeometry.maxAllowedWidth(
            in: visible.size,
            aspectRatio: currentAspectRatio,
            minWidth: Self.minWidth,
            maxWidth: Self.maxWidth,
            maxWidthFraction: 0.78,
            maxHeightFraction: 0.78,
            margin: Self.margin
        )
        let appKitTranslation = CGSize(width: translation.width, height: -translation.height)
        let resized = MiniPlayerGeometry.resizedFrame(
            from: start,
            handle: handle,
            translation: appKitTranslation,
            aspectRatio: currentAspectRatio,
            minWidth: Self.minWidth,
            maxWidth: maxW,
            in: visible,
            margin: Self.margin,
            flippedY: false
        )
        panel.setFrame(resized, display: true, animate: false)
        lastPanelWidth = resized.width
        lastPanelOrigin = resized.origin
        liveSizeBadgeText = "\(Int(resized.width.rounded())) × \(Int(resized.height.rounded()))"
    }

    func endCornerResize(handle: MiniPlayerResizeHandle) {
        cornerResizeStartFrame = nil
        isActivelyResizing = false
        liveSizeBadgeText = nil

        guard let panel = floatingPanel,
              let screen = panel.screen ?? NSScreen.main else { return }
        let visible = screen.visibleFrame
        let frame = panel.frame
        lastPanelWidth = frame.width
        lastPanelOrigin = frame.origin

        switch lastPlacement {
        case .corner(let corner):
            if handle.corner != corner.inwardResizeCorner {
                let nearest = MiniPlayerGeometry.nearestCorner(
                    for: frame.origin,
                    itemSize: frame.size,
                    in: visible,
                    margin: Self.margin,
                    flippedY: false
                )
                let nearestOrigin = MiniPlayerGeometry.cornerOrigin(
                    for: nearest,
                    itemSize: frame.size,
                    in: visible,
                    margin: Self.margin,
                    flippedY: false
                )
                if hypot(frame.origin.x - nearestOrigin.x, frame.origin.y - nearestOrigin.y) <= 28 {
                    lastPlacement = .corner(nearest)
                } else {
                    lastPlacement = MiniPlayerGeometry.normalizedFreePlacement(
                        for: frame.origin,
                        itemSize: frame.size,
                        in: visible,
                        margin: Self.margin,
                        flippedY: false
                    )
                }
            }
        case .free:
            lastPlacement = MiniPlayerGeometry.normalizedFreePlacement(
                for: frame.origin,
                itemSize: frame.size,
                in: visible,
                margin: Self.margin,
                flippedY: false
            )
        }
        updateActiveCorner(for: frame.origin, itemSize: frame.size, in: visible)
        Self.saveWidth(lastPanelWidth)
        Self.savePlacement(lastPlacement)
    }

    func pinchResizeFloatingPanel(magnification: CGFloat, ended: Bool) {
        guard let panel = floatingPanel,
              let screen = panel.screen ?? NSScreen.main else { return }
        let visible = screen.visibleFrame

        if ended {
            if pinchStartFrame != nil {
                lastPanelWidth = panel.frame.width
                lastPanelOrigin = panel.frame.origin
                if case .free = lastPlacement {
                    lastPlacement = MiniPlayerGeometry.normalizedFreePlacement(
                        for: panel.frame.origin,
                        itemSize: panel.frame.size,
                        in: visible,
                        margin: Self.margin,
                        flippedY: false
                    )
                }
                updateActiveCorner(for: panel.frame.origin, itemSize: panel.frame.size, in: visible)
                Self.saveWidth(lastPanelWidth)
                Self.savePlacement(lastPlacement)
            }
            pinchStartFrame = nil
            isActivelyResizing = false
            liveSizeBadgeText = nil
            return
        }

        if pinchStartFrame == nil {
            pinchStartFrame = panel.frame
            isActivelyResizing = true
        }
        guard let start = pinchStartFrame else { return }
        let maxW = MiniPlayerGeometry.maxAllowedWidth(
            in: visible.size,
            aspectRatio: currentAspectRatio,
            minWidth: Self.minWidth,
            maxWidth: Self.maxWidth,
            maxWidthFraction: 0.78,
            maxHeightFraction: 0.78,
            margin: Self.margin
        )
        let target = MiniPlayerGeometry.pinchScaledFrame(
            from: start,
            magnification: magnification,
            anchorCorner: activeCorner,
            aspectRatio: currentAspectRatio,
            minWidth: Self.minWidth,
            maxWidth: maxW,
            in: visible,
            margin: Self.margin,
            flippedY: false
        )
        panel.setFrame(target, display: true, animate: false)
        lastPanelWidth = target.width
        lastPanelOrigin = target.origin
        liveSizeBadgeText = "\(Int(target.width.rounded())) × \(Int(target.height.rounded()))"
    }

    private func updateActiveCorner(for origin: NSPoint, itemSize: NSSize, in visible: NSRect) {
        switch lastPlacement {
        case .corner(let corner):
            activeCorner = corner
        case .free:
            activeCorner = MiniPlayerGeometry.nearestCorner(
                for: origin,
                itemSize: itemSize,
                in: visible,
                margin: Self.margin,
                flippedY: false
            )
        }
    }

    // MARK: - NSWindowDelegate (Aspect-Locked Live Resize & Persistence)

    nonisolated func windowWillResize(_ sender: NSWindow, to frameSize: NSSize) -> NSSize {
        MainActor.assumeIsolated {
            let ratio = self.currentAspectRatio
            let visible = (sender.screen ?? NSScreen.main)?.visibleFrame
                ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
            let maxW = MiniPlayerGeometry.maxAllowedWidth(
                in: visible.size,
                aspectRatio: ratio,
                minWidth: Self.minWidth,
                maxWidth: Self.maxWidth,
                maxWidthFraction: 0.78,
                maxHeightFraction: 0.78,
                margin: Self.margin
            )
            let widthDelta = abs(frameSize.width - sender.frame.width)
            let heightDeltaAsWidth = abs(frameSize.height - sender.frame.height) * ratio
            let rawWidth = widthDelta >= heightDeltaAsWidth ? frameSize.width : (frameSize.height * ratio)
            let clampedW = min(max(rawWidth.rounded(), min(Self.minWidth, maxW)), maxW)
            let clampedH = max(120, (clampedW / ratio).rounded())
            return NSSize(width: clampedW, height: clampedH)
        }
    }

    nonisolated func windowWillStartLiveResize(_ notification: Notification) {
        MainActor.assumeIsolated {
            self.isActivelyResizing = true
            if let panel = self.floatingPanel {
                self.liveSizeBadgeText = "\(Int(panel.frame.width.rounded())) × \(Int(panel.frame.height.rounded()))"
            }
        }
    }

    nonisolated func windowDidResize(_ notification: Notification) {
        MainActor.assumeIsolated {
            guard let panel = self.floatingPanel else { return }
            self.lastPanelWidth = panel.frame.width
            self.lastPanelOrigin = panel.frame.origin
            if self.isActivelyResizing {
                self.liveSizeBadgeText = "\(Int(panel.frame.width.rounded())) × \(Int(panel.frame.height.rounded()))"
            }
        }
    }

    nonisolated func windowDidEndLiveResize(_ notification: Notification) {
        MainActor.assumeIsolated {
            self.isActivelyResizing = false
            self.liveSizeBadgeText = nil
            guard let panel = self.floatingPanel,
                  let screen = panel.screen ?? NSScreen.main else { return }
            let visible = screen.visibleFrame
            let frame = panel.frame
            self.lastPanelWidth = frame.width
            self.lastPanelOrigin = frame.origin

            switch self.lastPlacement {
            case .corner:
                let nearest = MiniPlayerGeometry.nearestCorner(
                    for: frame.origin,
                    itemSize: frame.size,
                    in: visible,
                    margin: Self.margin,
                    flippedY: false
                )
                let nearestOrigin = MiniPlayerGeometry.cornerOrigin(
                    for: nearest,
                    itemSize: frame.size,
                    in: visible,
                    margin: Self.margin,
                    flippedY: false
                )
                if hypot(frame.origin.x - nearestOrigin.x, frame.origin.y - nearestOrigin.y) <= 28 {
                    self.lastPlacement = .corner(nearest)
                } else {
                    self.lastPlacement = MiniPlayerGeometry.normalizedFreePlacement(
                        for: frame.origin,
                        itemSize: frame.size,
                        in: visible,
                        margin: Self.margin,
                        flippedY: false
                    )
                }
            case .free:
                self.lastPlacement = MiniPlayerGeometry.normalizedFreePlacement(
                    for: frame.origin,
                    itemSize: frame.size,
                    in: visible,
                    margin: Self.margin,
                    flippedY: false
                )
            }
            self.updateActiveCorner(for: frame.origin, itemSize: frame.size, in: visible)
            Self.saveWidth(self.lastPanelWidth)
            Self.savePlacement(self.lastPlacement)
        }
    }

    nonisolated func windowDidMove(_ notification: Notification) {
        MainActor.assumeIsolated {
            guard let panel = self.floatingPanel else { return }
            self.lastPanelOrigin = panel.frame.origin
        }
    }

    // MARK: - Persistence

    private static func loadPlacement() -> MiniPlayerPlacement {
        guard let data = UserDefaults.standard.data(forKey: placementStorageKey),
              let decoded = try? JSONDecoder().decode(MiniPlayerPlacement.self, from: data) else {
            return .corner(.bottomTrailing)
        }
        return decoded
    }

    private static func savePlacement(_ placement: MiniPlayerPlacement) {
        if let data = try? JSONEncoder().encode(placement) {
            UserDefaults.standard.set(data, forKey: placementStorageKey)
        }
    }

    private static func loadWidth() -> CGFloat {
        let stored = UserDefaults.standard.double(forKey: widthStorageKey)
        guard stored >= Double(minWidth) && stored <= Double(maxWidth) else {
            return defaultWidth
        }
        return CGFloat(stored)
    }

    private static func saveWidth(_ width: CGFloat) {
        UserDefaults.standard.set(Double(width), forKey: widthStorageKey)
    }

    // MARK: - AVPictureInPictureControllerDelegate

    nonisolated func pictureInPictureControllerDidStartPictureInPicture(_ pictureInPictureController: AVPictureInPictureController) {
        Task { @MainActor in
            self.isPiPActive = true
            self.onPiPStateChange?(true)
        }
    }

    nonisolated func pictureInPictureControllerDidStopPictureInPicture(_ pictureInPictureController: AVPictureInPictureController) {
        Task { @MainActor in
            self.isPiPActive = false
            self.onPiPStateChange?(false)
        }
    }
}
