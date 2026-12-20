import AppKit
import Foundation
import PrismTVCore
import SwiftUI

@MainActor
final class ExternalCinemaWindow: NSWindow {
    private let allowKeyMain: Bool

    init(
        contentRect: NSRect,
        styleMask: NSWindow.StyleMask,
        allowKeyMain: Bool
    ) {
        self.allowKeyMain = allowKeyMain
        super.init(
            contentRect: contentRect,
            styleMask: styleMask,
            backing: .buffered,
            defer: false
        )
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { allowKeyMain }
}

/// Manages dedicated secondary-display fullscreen cinema and detached single-window cinema output.
@MainActor
@Observable
final class ExternalDisplayController: NSObject, NSWindowDelegate {
    var availableScreens: [DisplayScreenInfo] = []
    var isActive: Bool = false
    var activeScreenID: UInt32?
    var activeScreenName: String?
    var isDetachedWindowMode: Bool = false

    @ObservationIgnored private var externalWindow: NSWindow?
    @ObservationIgnored private var screenObserver: NSObjectProtocol?

    override init() {
        super.init()
        screenObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.handleScreenParametersChanged()
            }
        }
    }

    isolated deinit {
        if let screenObserver {
            NotificationCenter.default.removeObserver(screenObserver)
        }
    }

    var externalScreens: [DisplayScreenInfo] {
        DisplayScreenInfo.externalDisplays(from: availableScreens)
    }

    func refreshScreens(mainWindow: NSWindow? = nil) {
        guard let app = NSApp else { return }
        let hostScreen = mainWindow?.screen
            ?? app.windows.first(where: { !($0 is NSPanel) && !($0 is ExternalCinemaWindow) && $0.isVisible })?.screen
            ?? NSScreen.main
            ?? NSScreen.screens.first
        let hostNumber = hostScreen.flatMap(Self.screenNumber(for:))

        availableScreens = NSScreen.screens.compactMap { screen in
            guard let num = Self.screenNumber(for: screen) else { return nil }
            let scale = max(screen.backingScaleFactor, 1)
            let pxW = Int((screen.frame.width * scale).rounded())
            let pxH = Int((screen.frame.height * scale).rounded())
            return DisplayScreenInfo(
                id: num,
                name: screen.localizedName,
                pixelWidth: pxW,
                pixelHeight: pxH,
                isMainWindowDisplay: (num == hostNumber)
            )
        }
    }

    func openOnScreen<Content: View>(
        _ screenID: UInt32,
        detachedWindow: Bool = false,
        title: String = "PrismTV Cinema",
        @ViewBuilder content: () -> Content
    ) {
        refreshScreens(mainWindow: nil)
        guard let targetScreen = NSScreen.screens.first(where: { Self.screenNumber(for: $0) == screenID })
            ?? NSScreen.main
            ?? NSScreen.screens.first else {
            return
        }

        close(bringMainToFront: false)

        let window: ExternalCinemaWindow
        if detachedWindow {
            let visible = targetScreen.visibleFrame
            let w = min(1180, max(760, visible.width * 0.72))
            let h = (w * 9.0 / 16.0).rounded()
            let rect = NSRect(
                x: visible.midX - w / 2,
                y: visible.midY - h / 2,
                width: w,
                height: min(h, visible.height * 0.85)
            )
            window = ExternalCinemaWindow(
                contentRect: rect,
                styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                allowKeyMain: false
            )
            window.title = title
            window.titleVisibility = .hidden
            window.titlebarAppearsTransparent = true
            window.isMovableByWindowBackground = true
            window.minSize = NSSize(width: 640, height: 360)
            window.aspectRatio = NSSize(width: 16, height: 9)
        } else {
            window = ExternalCinemaWindow(
                contentRect: targetScreen.frame,
                styleMask: [.borderless, .fullSizeContentView],
                allowKeyMain: false
            )
            window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
            window.level = .mainMenu + 1
            window.isMovable = false
        }

        window.isReleasedWhenClosed = false
        window.isOpaque = true
        window.backgroundColor = .black
        window.delegate = self

        let hosting = NSHostingView(rootView: content())
        hosting.frame = NSRect(origin: .zero, size: window.frame.size)
        hosting.autoresizingMask = [.width, .height]
        window.contentView = hosting

        if detachedWindow {
            window.makeKeyAndOrderFront(nil)
        } else {
            window.setFrame(targetScreen.frame, display: true)
            window.orderFrontRegardless()
        }

        externalWindow = window
        activeScreenID = Self.screenNumber(for: targetScreen)
        activeScreenName = detachedWindow ? "Detached Window" : targetScreen.localizedName
        isDetachedWindowMode = detachedWindow
        isActive = true
    }

    func close(bringMainToFront: Bool = false) {
        if let win = externalWindow {
            win.delegate = nil
            win.orderOut(nil)
            win.close()
            externalWindow = nil
        }
        isActive = false
        activeScreenID = nil
        activeScreenName = nil
        isDetachedWindowMode = false
        if bringMainToFront, let app = NSApp {
            app.windows.first(where: { !($0 is NSPanel) && !($0 is ExternalCinemaWindow) })?.makeKeyAndOrderFront(nil)
        }
    }

    nonisolated func windowWillClose(_ notification: Notification) {
        MainActor.assumeIsolated {
            externalWindow = nil
            isActive = false
            activeScreenID = nil
            activeScreenName = nil
            isDetachedWindowMode = false
        }
    }

    private func handleScreenParametersChanged() {
        refreshScreens(mainWindow: nil)
        guard isActive, !isDetachedWindowMode, let activeID = activeScreenID else { return }
        if !availableScreens.contains(where: { $0.id == activeID }) {
            close(bringMainToFront: true)
        }
    }

    private static func screenNumber(for screen: NSScreen) -> UInt32? {
        (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value
    }
}
