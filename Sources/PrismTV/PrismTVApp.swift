import AppKit
import CoreSpotlight
import StalkerKit
import SwiftUI

final class PrismAppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        NSApp.activate()
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        Task { @MainActor in
            for url in urls {
                PrismIntentBridge.shared.routeDeepLink(url)
            }
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        true
    }

    func applicationWillTerminate(_ notification: Notification) {
        MainActor.assumeIsolated {
            PlaybackDisplaySleepGuard.shared.releaseAll()
        }
    }
}

@main
struct PrismTVApp: App {
    @NSApplicationDelegateAdaptor(PrismAppDelegate.self) private var appDelegate
    @State private var appModel: AppModel

    init() {
        // Stage and schedule removal of abandoned AetherEngine temp caches before any engine exists.
        AetherAbandonedCaches.stageAndScheduleRemoval()
        let model = AppModel(store: PrismTVApp.makeStore())
        _appModel = State(initialValue: model)
        PrismIntentBridge.shared.attach(model)
    }

    /// `PRISMTV_DATA_DIR` points the app at an isolated data folder (QA / provider testing)
    /// so real sources, favorites and history in Application Support are never touched.
    private static func makeStore() -> PrismStore {
        if let raw = ProcessInfo.processInfo.environment["PRISMTV_DATA_DIR"]?
            .trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty {
            let url = URL(filePath: (raw as NSString).expandingTildeInPath, directoryHint: .isDirectory)
            return PrismStore(baseDirectory: url)
        }
        return PrismStore()
    }

    var body: some Scene {
        Window("PrismTV", id: "main") {
            MainSplitView(app: appModel)
                .frame(minWidth: 980, minHeight: 620)
                .handlesExternalEvents(preferring: Set(["*"]), allowing: Set(["*"]))
                .onOpenURL { url in
                    appModel.handleDeepLink(url)
                }
                .onContinueUserActivity(CSSearchableItemActionType) { activity in
                    appModel.handleSpotlightActivity(activity)
                }
                .onContinueUserActivity(SpotlightCoordinator.watchingActivityType) { activity in
                    appModel.handleSpotlightActivity(activity)
                }
                .task {
                    PrismIntentBridge.shared.attach(appModel)
                    await appModel.bootstrap()
                }
        }
        .handlesExternalEvents(matching: Set(["*"]))
        .defaultSize(width: 1360, height: 860)
        .windowToolbarStyle(.unified)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("Add IPTV Source...") {
                    appModel.showingAddPortalSheet = true
                }
                .keyboardShortcut("n", modifiers: .command)

                Button("Global Search...") {
                    appModel.showingGlobalSearch = true
                }
                .keyboardShortcut("k", modifiers: .command)
                .disabled(appModel.activePortalID == nil)
            }

            CommandMenu("Navigate") {
                Button("On Now") {
                    appModel.player.isTheatreMode = false
                    appModel.selectedSection = .home
                }
                .keyboardShortcut("0", modifiers: .command)

                Button("Live TV") {
                    appModel.player.isTheatreMode = false
                    appModel.selectedSection = .liveTV
                }
                .keyboardShortcut("1", modifiers: .command)

                Button("TV Guide") {
                    appModel.player.isTheatreMode = false
                    appModel.selectedSection = .guide
                }
                .keyboardShortcut("2", modifiers: .command)

                Button("Multi-View") {
                    appModel.player.isTheatreMode = false
                    appModel.selectedSection = .multiView
                }
                .keyboardShortcut("3", modifiers: .command)

                Button("Movies") {
                    appModel.player.isTheatreMode = false
                    appModel.selectedSection = .movies
                }
                .keyboardShortcut("4", modifiers: .command)

                Button("Series") {
                    appModel.player.isTheatreMode = false
                    appModel.selectedSection = .series
                }
                .keyboardShortcut("5", modifiers: .command)

                Button("Radio") {
                    appModel.player.isTheatreMode = false
                    appModel.selectedSection = .radio
                }
                .keyboardShortcut("6", modifiers: .command)

                Button("Favorites") {
                    appModel.player.isTheatreMode = false
                    appModel.selectedSection = .favorites
                }
                .keyboardShortcut("7", modifiers: .command)

                Button("My List") {
                    appModel.player.isTheatreMode = false
                    appModel.selectedSection = .watchlist
                }
                .keyboardShortcut("9", modifiers: .command)

                Button("Continue Watching") {
                    appModel.player.isTheatreMode = false
                    appModel.selectedSection = .history
                }
                .keyboardShortcut("8", modifiers: .command)

                Divider()

                Button("Global Search...") {
                    appModel.showingGlobalSearch = true
                }
                .keyboardShortcut("k", modifiers: .command)
                .disabled(appModel.activePortalID == nil)
            }

            CommandMenu("Source") {
                Button("Add IPTV Source...") {
                    appModel.showingAddPortalSheet = true
                }
                .keyboardShortcut("n", modifiers: [.command, .shift])

                Button("Refresh Catalog") {
                    Task { await appModel.refreshAllCatalogs() }
                }
                .keyboardShortcut("r", modifiers: .command)
                .disabled(appModel.activePortalID == nil)

                Button("Refresh TV Guide (EPG)") {
                    Task { await appModel.loadBulkEPG() }
                }
                .keyboardShortcut("e", modifiers: [.command, .shift])
                .disabled(appModel.activePortalID == nil)

                if let active = appModel.activePortal {
                    Divider()
                    Button("Edit \"\(active.displayName)\"...") {
                        appModel.editingPortal = active
                    }
                }
            }

            CommandMenu("Playback") {
                Button(appModel.player.isPlaying ? "Pause" : "Play") {
                    appModel.player.togglePlayPause()
                }
                .disabled(appModel.player.currentItem == nil)

                Button("Stop") {
                    appModel.player.stop()
                }
                .keyboardShortcut(".", modifiers: .command)
                .disabled(appModel.player.currentItem == nil)

                Divider()

                Button("Previous Channel") {
                    appModel.zapChannel(offset: -1)
                }
                .keyboardShortcut(.upArrow, modifiers: [.command, .option])
                .disabled(appModel.player.currentItem?.isLive != true)

                Button("Next Channel") {
                    appModel.zapChannel(offset: 1)
                }
                .keyboardShortcut(.downArrow, modifiers: [.command, .option])
                .disabled(appModel.player.currentItem?.isLive != true)

                Button("Last Channel Recall") {
                    appModel.recallPreviousChannel()
                }
                .keyboardShortcut("b", modifiers: .command)
                .disabled(appModel.previousLiveChannel == nil)

                Button("Jump to Live Edge") {
                    appModel.player.jumpToLiveEdge()
                }
                .keyboardShortcut("l", modifiers: .command)
                .disabled(appModel.player.currentItem?.isLive != true)

                Button("Next Stream Server") {
                    appModel.player.hopToNextStreamServer()
                }
                .keyboardShortcut("h", modifiers: [.command, .control])
                .disabled(appModel.player.currentItem?.isLive != true || appModel.player.totalServerCount <= 1)

                Button("Cycle Live Upscale Preset") {
                    appModel.player.cycleLiveClarityMode()
                    appModel.preferences.liveClarityMode = appModel.player.liveClarityMode
                    appModel.preferences.videoEnhancer = appModel.player.videoEnhancer
                    appModel.preferences.customVideoEnhancerOverride = false
                    appModel.savePreferences()
                }
                .keyboardShortcut("u", modifiers: [.command, .control])
                .disabled(appModel.player.currentItem == nil || appModel.player.currentItem?.isRadio == true)

                Button("Toggle Live Upscale Split Compare") {
                    appModel.player.toggleUpscaleSplitCompare()
                }
                .keyboardShortcut("u", modifiers: [.command, .shift])
                .disabled(appModel.player.currentItem == nil || appModel.player.currentItem?.isRadio == true)

                Divider()

                let skipSec = appModel.preferences.skipIntervalSeconds
                Button("Skip Back \(skipSec) Seconds") {
                    appModel.player.skip(by: -Double(skipSec))
                }
                .keyboardShortcut(.leftArrow, modifiers: .command)
                .disabled(appModel.player.currentItem == nil)

                Button("Skip Forward \(skipSec) Seconds") {
                    appModel.player.skip(by: Double(skipSec))
                }
                .keyboardShortcut(.rightArrow, modifiers: .command)
                .disabled(appModel.player.currentItem == nil)

                Divider()

                // Uses Opt+Cmd+M so standard macOS Cmd+M Minimize Window is preserved.
                Button(appModel.player.isMuted ? "Unmute" : "Mute") {
                    appModel.player.toggleMute()
                }
                .keyboardShortcut("m", modifiers: [.command, .option])

                Button("Volume Up") {
                    appModel.player.adjustVolume(by: 0.05)
                }
                .keyboardShortcut(.upArrow, modifiers: .command)

                Button("Volume Down") {
                    appModel.player.adjustVolume(by: -0.05)
                }
                .keyboardShortcut(.downArrow, modifiers: .command)

                Divider()

                Button("Cycle Audio Track") {
                    appModel.player.cycleAudioTrack()
                }
                .keyboardShortcut("a", modifiers: [.command, .control])
                .disabled(appModel.player.currentItem == nil)

                Button("Cycle Subtitles") {
                    appModel.player.cycleSubtitleTrack()
                }
                .keyboardShortcut("s", modifiers: [.command, .control])
                .disabled(appModel.player.currentItem == nil)

                Button("Subtitle Studio & AI Translate") {
                    withAnimation(.easeInOut(duration: 0.16)) {
                        appModel.player.toggleSubtitleStudio()
                    }
                }
                .keyboardShortcut("s", modifiers: [.command, .option])
                .disabled(appModel.player.currentItem == nil || appModel.player.currentItem?.isRadio == true)

                Button("Copy Current Subtitle Text") {
                    appModel.player.copyActiveSubtitleText()
                }
                .keyboardShortcut("c", modifiers: [.command, .option])
                .disabled(appModel.player.currentItem == nil)

                Button("Cycle Aspect Ratio") {
                    appModel.player.cycleAspectMode()
                }
                .keyboardShortcut("v", modifiers: [.command, .shift])
                .disabled(appModel.player.currentItem == nil || appModel.player.currentItem?.isRadio == true)

                Button("Cycle Cinema Black-Bar Crop") {
                    appModel.player.cyclePictureCropMode()
                }
                .keyboardShortcut("c", modifiers: [.command, .control])
                .disabled(appModel.player.currentItem == nil || appModel.player.currentItem?.isRadio == true)

                Button("Save Video Snapshot (PNG)") {
                    appModel.player.captureVideoSnapshot()
                }
                .keyboardShortcut("p", modifiers: [.command, .shift])
                .disabled(appModel.player.currentItem == nil || appModel.player.currentItem?.isRadio == true)

                Divider()

                Button("Toggle Theatre Mode") {
                    withAnimation(.easeInOut(duration: 0.2)) {
                        appModel.player.isTheatreMode.toggle()
                    }
                }
                .keyboardShortcut("t", modifiers: .command)
                .disabled(appModel.player.currentItem == nil)

                Button(appModel.player.pip.isFloatingPanelActive ? "Dock Floating PiP" : "Floating PiP") {
                    appModel.player.togglePiP()
                }
                .keyboardShortcut("p", modifiers: [.command, .control])
                .disabled(appModel.player.currentItem == nil)

                Button(appModel.player.externalDisplay.isActive ? "Return Video to Main Window" : "Detach Cinema Window") {
                    if appModel.player.externalDisplay.isActive {
                        appModel.returnFromExternalDisplay()
                    } else {
                        let target = appModel.player.externalDisplay.externalScreens.first
                        appModel.sendToExternalDisplay(
                            screenID: target?.id,
                            detachedWindow: target == nil
                        )
                    }
                }
                .keyboardShortcut("d", modifiers: [.command, .control])
                .disabled(appModel.player.currentItem == nil)

                Button("Toggle Channel Zapper") {
                    withAnimation(.spring(duration: 0.25)) {
                        appModel.player.toggleChannelDrawer()
                    }
                }
                .keyboardShortcut("g", modifiers: .command)
                .disabled(appModel.player.currentItem?.isLive != true)

                Button(appModel.player.isVideoFullscreen ? "Exit Full Screen Video" : "Full Screen Video") {
                    appModel.player.toggleVideoFullscreen()
                }
                .keyboardShortcut(.return, modifiers: .command)
                .disabled(appModel.player.currentItem == nil)

                Divider()

                Button("Stats for Nerds") {
                    withAnimation(.easeInOut(duration: 0.16)) {
                        appModel.player.toggleStatsOverlay()
                    }
                }
                .keyboardShortcut("i", modifiers: .command)
                .disabled(appModel.player.currentItem == nil)

                Button("Keyboard Shortcuts") {
                    appModel.player.showShortcutsOverlay.toggle()
                }
                .keyboardShortcut("/", modifiers: .command)
            }
        }

        Settings {
            SettingsView(app: appModel)
        }

        MenuBarExtra(
            "PrismTV",
            systemImage: appModel.player.isPlaying ? "play.tv.fill" : "tv"
        ) {
            MenuBarQuickTunerView(app: appModel)
        }
        .menuBarExtraStyle(.window)
    }
}
