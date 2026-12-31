import AppKit
import CoreSpotlight
import Foundation
import PrismTVCore
import StalkerKit
import SwiftUI

extension AppModel {
    // MARK: - Playback Activity Hold & CoreSpotlight / prismtv:// Deep Links

    /// Defers background CoreSpotlight reindexing while any live/VOD/Multi-View surface is active
    /// so indexing work never hitches video frames.
    func setPlaybackHold(_ active: Bool, owner: String) {
        PlaybackDisplaySleepGuard.shared.setPlaying(active, owner: owner)
        if active {
            playbackHoldOwners.insert(owner)
        } else {
            playbackHoldOwners.remove(owner)
            if playbackHoldOwners.isEmpty && deferredSpotlightReindex {
                deferredSpotlightReindex = false
                triggerSpotlightReindex()
            }
        }
    }

    func triggerSpotlightReindex() {
        guard playbackHoldOwners.isEmpty else {
            deferredSpotlightReindex = true
            return
        }
        var epgNow: [String: String] = [:]
        for channel in allLiveChannels {
            if let prog = currentProgram(for: channel.id) {
                epgNow[channel.id] = prog.title
            }
        }
        spotlight.scheduleReindex(
            portal: activePortal,
            favorites: favorites,
            channels: allLiveChannels,
            epgNowByChannelID: epgNow,
            watchlist: watchlist,
            presets: activeMultiViewPresets
        )
    }

    func copyDeepLink(_ link: PrismDeepLink) {
        let urlString = PrismDeepLink.url(for: link).absoluteString
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(urlString, forType: .string)
        player.flashOSD(symbol: "link", title: "Copied Deep Link", subtitle: urlString)
    }

    func handleSpotlightActivity(_ activity: NSUserActivity) {
        if let identifier = activity.userInfo?[CSSearchableItemActivityIdentifier] as? String,
           let url = URL(string: identifier) {
            handleDeepLink(url)
            return
        }
        if let targetID = activity.targetContentIdentifier,
           let url = URL(string: targetID) {
            handleDeepLink(url)
        }
    }

    func handleDeepLink(_ url: URL) {
        guard let link = PrismDeepLink.parse(url) else { return }
        let now = Date()
        if let prev = lastHandledDeepLink,
           prev.url == url.absoluteString,
           now.timeIntervalSince(prev.at) < 0.3 {
            return
        }
        lastHandledDeepLink = (url.absoluteString, now)
        NSApp?.activate()
        Task { @MainActor in
            await executeDeepLink(link)
        }
    }

    func replayPendingDeepLinkIfNeeded() {
        guard let pending = pendingDeepLink else { return }
        pendingDeepLink = nil
        Task { @MainActor in
            await executeDeepLink(pending)
        }
    }

    func executeDeepLink(_ link: PrismDeepLink) async {
        player.isTheatreMode = false

        switch link {
        case .section(let raw):
            switch raw.lowercased() {
            case "onnow", "home": selectedSection = .home
            case "live", "livetv": selectedSection = .liveTV
            case "guide", "epg": selectedSection = .guide
            case "multiview", "multi": selectedSection = .multiView
            case "movies", "vod": selectedSection = .movies
            case "series", "shows": selectedSection = .series
            case "radio": selectedSection = .radio
            case "favorites", "fav": selectedSection = .favorites
            case "watchlist", "mylist": selectedSection = .watchlist
            case "history", "continuewatching": selectedSection = .history
            default: break
            }

        case .search(let query):
            searchText = query
            showingGlobalSearch = true

        case .channel(let query, let portalHint):
            if let switched = await switchPortalIfHinted(portalHint), !switched { return }
            if allLiveChannels.isEmpty {
                pendingDeepLink = link
                return
            }
            let normalized = query.trimmingCharacters(in: .whitespacesAndNewlines)
            if let exactID = allLiveChannels.first(where: { $0.id == normalized }) {
                selectedSection = exactID.isRadio ? .radio : .liveTV
                playChannel(exactID)
                return
            }
            if let number = Int(normalized),
               let byNumber = allLiveChannels.first(where: { $0.number == number }) {
                selectedSection = byNumber.isRadio ? .radio : .liveTV
                playChannel(byNumber)
                return
            }
            if let byName = allLiveChannels.first(where: {
                displayName(for: $0).localizedCaseInsensitiveContains(normalized)
                    || $0.name.localizedCaseInsensitiveContains(normalized)
            }) {
                selectedSection = byName.isRadio ? .radio : .liveTV
                playChannel(byName)
            } else {
                selectedSection = .liveTV
                searchText = normalized
            }

        case .multiViewPreset(let query, let portalHint):
            if let switched = await switchPortalIfHinted(portalHint), !switched { return }
            selectedSection = .multiView
            let normalized = query.trimmingCharacters(in: .whitespacesAndNewlines)
            if let preset = activeMultiViewPresets.first(where: {
                $0.id.uuidString.caseInsensitiveCompare(normalized) == .orderedSame
                    || $0.name.localizedCaseInsensitiveCompare(normalized) == .orderedSame
                    || $0.name.localizedCaseInsensitiveContains(normalized)
            }) {
                launchMultiViewPreset(preset)
            }

        case .movie(let id, let title, let portalHint):
            if let switched = await switchPortalIfHinted(portalHint), !switched { return }
            selectedSection = .movies
            if let vod = findVODItem(id: id, title: title, kind: .movies) {
                selectedVODForDetail = vod
            } else if let title = title?.nilIfBlank {
                searchText = title
                showingGlobalSearch = true
            }

        case .series(let id, let title, let portalHint):
            if let switched = await switchPortalIfHinted(portalHint), !switched { return }
            selectedSection = .series
            if let vod = findVODItem(id: id, title: title, kind: .series) {
                selectedVODForDetail = vod
            } else if let title = title?.nilIfBlank {
                searchText = title
                showingGlobalSearch = true
            }
        }
    }

    /// Returns `nil` when no switch is needed, `true` after connecting, or `false` if portal UUID does not exist.
    private func switchPortalIfHinted(_ portalHint: String?) async -> Bool? {
        guard let hint = portalHint?.nilIfBlank,
              let targetID = UUID(uuidString: hint) else {
            return nil
        }
        guard portals.contains(where: { $0.id == targetID }) else { return false }
        if activePortalID != targetID {
            await connectToPortal(id: targetID)
        }
        return true
    }

    private func findVODItem(id: String, title: String?, kind: StalkerContentKind) -> StalkerVODItem? {
        let primaryList = kind == .series ? seriesItems : vodItems
        if let match = primaryList.first(where: { $0.id == id }) {
            return match
        }
        if let wl = watchlist.first(where: { $0.itemID == id && $0.kind == kind }) {
            return wl.vodItem ?? StalkerVODItem(
                id: wl.itemID,
                name: wl.title,
                posterURL: wl.posterURL,
                backdropURL: wl.backdropURL,
                year: wl.year,
                genres: wl.genres,
                ratingIMDB: wl.rating,
                isSeries: kind == .series,
                sourceKind: kind
            )
        }
        if let fav = favorites.first(where: { $0.vodItem?.id == id })?.vodItem {
            return fav
        }
        if let hist = history.first(where: { $0.vodItem?.id == id })?.vodItem {
            return hist
        }
        if let title = title?.nilIfBlank,
           let byTitle = primaryList.first(where: { $0.name.localizedCaseInsensitiveCompare(title) == .orderedSame }) {
            return byTitle
        }
        return nil
    }

    // MARK: - Game Controller / Couch Mode

    func configureGameController() {
        gameController.isEnabled = preferences.enableGameController
        gameController.contextProvider = { [weak self] in
            guard let self else {
                return GamepadPlaybackContext(isLive: true, isPaused: false)
            }
            return GamepadPlaybackContext(
                isLive: self.player.currentItem?.isLive ?? true,
                isPaused: !self.player.isPlaying,
                hasOpenOverlay: self.player.showSubtitleStudio
                    || self.player.showUpscalePopover
                    || self.player.showTuningPopover
                    || self.player.showChannelDrawer
                    || self.player.showShortcutsOverlay
            )
        }
        gameController.onAction = { [weak self] action in
            self?.handleGamepadAction(action)
        }
        gameController.onConnectionChanged = { [weak self] name, connected in
            guard let self else { return }
            self.player.flashOSD(
                symbol: connected ? "gamecontroller.fill" : "gamecontroller",
                title: connected ? "Controller Connected" : "Controller Disconnected",
                subtitle: name
            )
        }
        gameController.start()
    }

    func handleGamepadAction(_ action: GamepadAction) {
        guard let item = player.currentItem else {
            if case .zapChannel(let offset) = action, !allLiveChannels.isEmpty {
                selectedSection = .liveTV
                if let target = offset < 0 ? allLiveChannels.last : allLiveChannels.first {
                    playChannel(target)
                }
            }
            return
        }

        switch action {
        case .togglePlayPause:
            let willPlay = !player.isPlaying
            player.togglePlayPause()
            player.flashOSD(
                symbol: willPlay ? "play.fill" : "pause.fill",
                title: willPlay ? "Playing" : "Paused"
            )
            player.requestHUDWake()

        case .backOrDismiss:
            if player.dismissTopFloatingPanel() {
                player.requestHUDWake()
            } else if player.isVideoFullscreen {
                player.exitVideoFullscreen()
            } else if player.isTheatreMode {
                withAnimation(.easeInOut(duration: 0.2)) {
                    player.isTheatreMode = false
                }
            } else if player.pip.isFloatingPanelActive {
                closeFloatingPiP(bringMainToFront: true)
            }

        case .cycleSubtitles:
            player.cycleSubtitleTrack()
            player.requestHUDWake()

        case .toggleSubtitleStudio:
            if !item.isRadio {
                withAnimation(.easeInOut(duration: 0.16)) {
                    player.toggleSubtitleStudio()
                }
                player.requestHUDWake()
            }

        case .toggleChannelDrawer:
            if item.isLive {
                withAnimation(.spring(duration: 0.24)) {
                    player.toggleChannelDrawer()
                }
                player.requestHUDWake()
            }

        case .toggleFavorite:
            toggleFavoriteCurrentPlaying()

        case .skipBackward:
            if item.isLive && player.engine.clock.seekableLiveRange == nil {
                player.flashOSD(symbol: "dot.radiowaves.left.and.right", title: "Live Broadcast")
                return
            }
            let step = Double(preferences.skipIntervalSeconds)
            player.skip(by: -step)
            player.flashOSD(symbol: "gobackward.10", title: "-\(preferences.skipIntervalSeconds)s")
            player.requestHUDWake()

        case .skipForward:
            if item.isLive && player.engine.clock.seekableLiveRange == nil {
                player.flashOSD(symbol: "dot.radiowaves.left.and.right", title: "Live Broadcast")
                return
            }
            let step = Double(preferences.skipIntervalSeconds)
            player.skip(by: step)
            player.flashOSD(symbol: "goforward.10", title: "+\(preferences.skipIntervalSeconds)s")
            player.requestHUDWake()

        case .instantReplay:
            if !item.isRadio {
                player.instantReplay(seconds: 15)
                player.requestHUDWake()
            }

        case .jumpToLive:
            if item.isLive {
                player.jumpToLiveEdge()
                player.requestHUDWake()
            }

        case .stepFrame(let forward):
            if !item.isRadio {
                player.stepFrame(forward: forward)
                player.requestHUDWake()
            }

        case .adjustVolume(let delta):
            player.adjustVolume(by: delta)
            let pct = Int((player.volume * 100).rounded())
            player.flashOSD(
                symbol: player.isMuted || player.volume <= 0.001 ? "speaker.slash.fill" : "speaker.wave.2.fill",
                title: "Volume \(pct)%",
                progress: Double(player.volume)
            )

        case .zapChannel(let offset):
            if item.isLive {
                zapChannel(offset: offset)
            }

        case .toggleTheatre:
            withAnimation(.easeInOut(duration: 0.2)) {
                player.isTheatreMode.toggle()
            }
            player.requestHUDWake()

        case .toggleStats:
            withAnimation(.easeInOut(duration: 0.16)) {
                player.toggleStatsOverlay()
            }

        case .wakeHUD:
            player.requestHUDWake()
        }
    }
}
