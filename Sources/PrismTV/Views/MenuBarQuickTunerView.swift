import AppKit
import StalkerKit
import SwiftUI

/// Native macOS MenuBarExtra Quick-Tuner popover for 1-click Now Playing controls,
/// Floating PiP, favorites, live sports, custom bouquets, and background live radio.
struct MenuBarQuickTunerView: View {
    @Bindable var app: AppModel

    private enum QuickTab: String, CaseIterable, Identifiable {
        case favorites = "Favorites"
        case sports = "Sports"
        case bouquets = "Bouquets"
        case radio = "Radio"

        var id: String { rawValue }
    }

    @State private var selectedTab: QuickTab = .favorites

    private var player: PlayerController { app.player }

    private var favoriteChannels: [StalkerChannel] {
        app.favorites
            .filter { $0.portalID == app.activePortalID && ($0.kind == .liveTV || $0.kind == .radio) }
            .compactMap(\.channel)
    }

    var body: some View {
        VStack(spacing: 0) {
            // Header
            HStack(spacing: 8) {
                Circle()
                    .fill(statusColor)
                    .frame(width: 8, height: 8)
                Text(app.activePortal?.displayName ?? "PrismTV")
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(1)
                Spacer()
                Button {
                    bringMainWindowToFront()
                } label: {
                    Label("Open App", systemImage: "macwindow")
                        .font(.caption.weight(.medium))
                }
                .buttonStyle(.bordered)
                .controlSize(.mini)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)

            Divider()

            // Now Playing card
            if let item = player.currentItem {
                nowPlayingSection(item: item)
                Divider()
            }

            // Quick Tune switcher
            Picker("Quick Tune", selection: $selectedTab) {
                ForEach(QuickTab.allCases) { tab in
                    Text(tab.rawValue).tag(tab)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .padding(.horizontal, 12)
            .padding(.top, 9)
            .padding(.bottom, 6)

            ScrollView {
                LazyVStack(spacing: 4) {
                    switch selectedTab {
                    case .favorites:
                        if favoriteChannels.isEmpty {
                            emptyHint("Star any channel in Live TV for 1-click menu bar access.")
                        } else {
                            ForEach(favoriteChannels.prefix(12)) { ch in
                                channelQuickRow(ch)
                            }
                        }

                    case .sports:
                        let sports = Array(app.liveSportsOnNow.prefix(10))
                        if sports.isEmpty {
                            emptyHint("No sports channels loaded yet.")
                        } else {
                            ForEach(sports) { ch in
                                channelQuickRow(ch)
                            }
                        }

                    case .bouquets:
                        if app.activeBouquets.isEmpty {
                            emptyHint("Create a custom bouquet in Live TV to see it here.")
                        } else {
                            ForEach(app.activeBouquets) { bq in
                                Button {
                                    app.selectedLiveCategoryID = AppModel.bouquetCategoryID(bq.id)
                                    app.selectedSection = .liveTV
                                    bringMainWindowToFront()
                                } label: {
                                    HStack(spacing: 8) {
                                        Image(systemName: bq.icon)
                                            .foregroundStyle(Color.accentColor)
                                            .frame(width: 18)
                                        Text(bq.name)
                                            .font(.callout.weight(.medium))
                                            .lineLimit(1)
                                        Spacer()
                                        Text("\(bq.channelIDs.count)")
                                            .font(.caption2.monospacedDigit())
                                            .foregroundStyle(.secondary)
                                    }
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 6)
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                            }
                        }

                    case .radio:
                        if app.radioChannels.isEmpty {
                            VStack(spacing: 8) {
                                emptyHint("Load Radio stations from your active source.")
                                Button("Load Radio Stations") {
                                    Task { await app.loadRadio(reset: true) }
                                }
                                .controlSize(.small)
                                .buttonStyle(.bordered)
                            }
                        } else {
                            ForEach(app.radioChannels.prefix(12)) { station in
                                channelQuickRow(station)
                            }
                        }
                    }
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
            }
            .frame(height: 220)

            Divider()

            // Footer
            HStack {
                Button("On Now") {
                    app.selectedSection = .home
                    bringMainWindowToFront()
                }
                .buttonStyle(.link)
                .font(.caption)

                Button("Multi-View") {
                    app.selectedSection = .multiView
                    bringMainWindowToFront()
                }
                .buttonStyle(.link)
                .font(.caption)

                Spacer()

                Button("Quit") {
                    NSApp.terminate(nil)
                }
                .buttonStyle(.plain)
                .font(.caption)
                .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
        }
        .frame(width: 320)
        .preferredColorScheme(app.effectiveColorScheme)
    }

    private func nowPlayingSection(item: NowPlayingItem) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                CachedArtworkView(
                    urlString: item.artworkURL,
                    fallbackText: item.title,
                    fallbackSymbol: item.isRadio ? "radio" : "tv"
                )
                .frame(width: 40, height: 28)
                .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))

                VStack(alignment: .leading, spacing: 1) {
                    HStack(spacing: 5) {
                        if item.isLive {
                            Circle().fill(.red).frame(width: 6, height: 6)
                        }
                        Text(item.title)
                            .font(.callout.weight(.semibold))
                            .lineLimit(1)
                    }
                    if case .channel(let ch) = item, let now = app.currentProgram(for: ch.id)?.title {
                        Text(now)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    } else if let sub = item.subtitle {
                        Text(sub)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }

                Spacer(minLength: 4)

                Button {
                    app.toggleFloatingPiP()
                } label: {
                    Image(systemName: player.pip.isFloatingPanelActive ? "pip.exit" : "pip.enter")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .accessibilityLabel(player.pip.isFloatingPanelActive ? "Dock Floating Picture in Picture" : "Pop Out Borderless Floating Picture in Picture")
                .help(player.pip.isFloatingPanelActive ? "Dock Floating PiP" : "Pop Out Borderless Floating PiP")
            }

            HStack(spacing: 8) {
                if item.isLive {
                    Button {
                        app.zapChannel(offset: -1)
                    } label: {
                        Image(systemName: "backward.end.fill")
                    }
                    .buttonStyle(.borderless)
                    .accessibilityLabel("Previous Channel")
                    .help("Previous Channel")
                }

                Button {
                    player.togglePlayPause()
                } label: {
                    Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .accessibilityLabel(player.isPlaying ? "Pause" : "Play")
                .help(player.isPlaying ? "Pause" : "Play")

                if item.isLive {
                    Button {
                        app.zapChannel(offset: 1)
                    } label: {
                        Image(systemName: "forward.end.fill")
                    }
                    .buttonStyle(.borderless)
                    .accessibilityLabel("Next Channel")
                    .help("Next Channel")
                }

                Button {
                    player.toggleMute()
                } label: {
                    Image(systemName: player.isMuted ? "speaker.slash.fill" : "speaker.wave.2.fill")
                }
                .buttonStyle(.borderless)
                .accessibilityLabel(player.isMuted ? "Unmute" : "Mute")
                .help(player.isMuted ? "Unmute" : "Mute")

                Slider(value: Bindable(player).effectiveVolumeBinding, in: 0...1)
                .controlSize(.mini)

                if item.isLive && player.totalServerCount > 1 {
                    Button("SRV \(player.activeServerIndex + 1)/\(player.totalServerCount)") {
                        player.hopToNextStreamServer()
                    }
                    .font(.system(size: 9.5, weight: .semibold, design: .monospaced))
                    .buttonStyle(.bordered)
                    .controlSize(.mini)
                }

                Button {
                    player.stop()
                } label: {
                    Image(systemName: "stop.fill")
                }
                .buttonStyle(.borderless)
                .foregroundStyle(.red)
                .accessibilityLabel("Stop Playback")
                .help("Stop Playback")
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(Color.primary.opacity(0.035))
    }

    private func channelQuickRow(_ channel: StalkerChannel) -> some View {
        let health = app.healthRecord(for: channel.id)
        let isPlaying: Bool = {
            if case .channel(let ch) = player.currentItem { return ch.id == channel.id }
            return false
        }()

        return Button {
            app.playChannel(channel)
            if !channel.isRadio && !NSApp.isActive && !player.pip.isFloatingPanelActive {
                app.openFloatingPiP()
            }
        } label: {
            HStack(spacing: 8) {
                CachedArtworkView(
                    urlString: channel.logo,
                    fallbackText: app.displayName(for: channel),
                    fallbackSymbol: channel.isRadio ? "radio" : "tv"
                )
                .frame(width: 28, height: 20)
                .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))

                VStack(alignment: .leading, spacing: 1) {
                    HStack(spacing: 4) {
                        if let health {
                            Circle()
                                .fill(health.status.indicatorColor)
                                .frame(width: 5.5, height: 5.5)
                        }
                        Text(app.displayName(for: channel))
                            .font(.callout.weight(isPlaying ? .semibold : .regular))
                            .foregroundStyle(isPlaying ? Color.accentColor : Color.primary)
                            .lineLimit(1)
                    }
                    if let prog = app.currentProgram(for: channel.id)?.title {
                        Text(prog)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }

                Spacer(minLength: 4)

                if let res = app.qualityBadge(for: channel)?.label {
                    Text(res)
                        .font(.system(size: 8.5, weight: .bold))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 4.5)
                        .padding(.vertical, 1)
                        .background { Capsule().fill(Color.primary.opacity(0.08)) }
                }

                Image(systemName: isPlaying ? "waveform" : "play.fill")
                    .font(.caption2)
                    .foregroundStyle(isPlaying ? Color.accentColor : .secondary)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .background {
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(isPlaying ? Color.accentColor.opacity(0.12) : Color.clear)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func emptyHint(_ text: String) -> some View {
        Text(text)
            .font(.caption)
            .foregroundStyle(.secondary)
            .multilineTextAlignment(.center)
            .padding(.vertical, 18)
            .padding(.horizontal, 12)
            .frame(maxWidth: .infinity)
    }

    private var statusColor: Color {
        switch app.connectionStatus {
        case .connected: return .green
        case .connecting: return .orange
        case .failed: return .red
        case .idle: return .secondary
        }
    }

    private func bringMainWindowToFront() {
        NSApp.activate()
        for win in NSApp.windows where !(win is BorderlessFloatingPiPPanel) && win.canBecomeMain {
            win.makeKeyAndOrderFront(nil)
            break
        }
    }
}
