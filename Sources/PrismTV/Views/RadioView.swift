import StalkerKit
import SwiftUI

struct RadioView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let app: AppModel

    @State private var stationListWidth: CGFloat = 340
    @State private var onlyFavorites: Bool = false

    private var activeID: String? {
        if case .channel(let ch) = app.player.currentItem, ch.isRadio { return ch.id }
        return nil
    }

    private var filteredStations: [StalkerChannel] {
        var list = app.radioChannels
        if onlyFavorites {
            list = list.filter { app.isFavorite(kind: .radio, itemID: $0.id) }
        }
        let q = app.debouncedRemoteSearchText
        guard !q.isEmpty else { return list }
        return list.filter { $0.name.localizedCaseInsensitiveContains(q) }
    }

    var body: some View {
        Group {
            if app.isLoadingRadio && app.radioChannels.isEmpty {
                VStack(spacing: 10) {
                    ProgressView().tint(.white)
                    Text("Loading radio stations...")
                        .font(.callout)
                        .foregroundStyle(.white.opacity(0.65))
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if filteredStations.isEmpty && !onlyFavorites {
                ContentUnavailableView(
                    "No Radio Stations",
                    systemImage: "radio",
                    description: Text(app.debouncedRemoteSearchText.isEmpty ? "This source did not return any radio stations." : "No stations matched \"\(app.debouncedRemoteSearchText)\".")
                )
            } else {
                GeometryReader { geo in
                    let usableW = max(geo.size.width - 1, 1)
                    let minStageW = min(380, usableW * 0.45)
                    let resolvedListW = min(max(stationListWidth, 260), max(260, min(460, usableW - minStageW)))
                    let resolvedStageW = max(1, usableW - resolvedListW)

                    HStack(spacing: 0) {
                        VStack(spacing: 0) {
                            HStack(spacing: 8) {
                                Text("Radio Stations")
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(.white)
                                Spacer()
                                Button {
                                    onlyFavorites.toggle()
                                } label: {
                                    Label("Fav", systemImage: onlyFavorites ? "star.fill" : "star")
                                        .font(.caption2.weight(.semibold))
                                        .foregroundStyle(onlyFavorites ? .yellow : .white.opacity(0.72))
                                        .padding(.horizontal, 8)
                                        .padding(.vertical, 3.5)
                                        .background(onlyFavorites ? Color.yellow.opacity(0.20) : Color.white.opacity(0.08), in: .capsule)
                                }
                                .buttonStyle(.plain)

                                Text(app.radioTotalItems > app.radioChannels.count
                                     ? "\(app.radioChannels.count)/\(app.radioTotalItems)"
                                     : "\(filteredStations.count)")
                                    .font(.caption.monospacedDigit())
                                    .foregroundStyle(.white.opacity(0.55))
                            }
                            .padding(.horizontal, 12)
                            .padding(.vertical, 10)
                            .background(Color(red: 0.06, green: 0.07, blue: 0.11))

                            Rectangle()
                                .fill(Color.white.opacity(0.08))
                                .frame(height: 1)

                            if filteredStations.isEmpty {
                                VStack(spacing: 8) {
                                    Image(systemName: "star.slash")
                                        .font(.title3)
                                        .foregroundStyle(.white.opacity(0.35))
                                    Text("No favorite radio stations yet")
                                        .font(.caption)
                                        .foregroundStyle(.white.opacity(0.55))
                                }
                                .frame(maxWidth: .infinity, maxHeight: .infinity)
                            } else {
                                ScrollView {
                                    LazyVStack(spacing: 6) {
                                        ForEach(filteredStations) { station in
                                            let playing = activeID == station.id
                                            let isFav = app.isFavorite(kind: .radio, itemID: station.id)
                                            Button {
                                                app.playChannel(station)
                                            } label: {
                                                HStack(spacing: 11) {
                                                    CachedArtworkView(
                                                        urlString: station.logo,
                                                        fallbackText: station.name,
                                                        fallbackSymbol: "radio"
                                                    )
                                                    .frame(width: 40, height: 40)
                                                    .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))

                                                    VStack(alignment: .leading, spacing: 2) {
                                                        Text(station.name)
                                                            .font(.callout.weight(playing ? .semibold : .medium))
                                                            .foregroundStyle(playing ? .cyan : .white)
                                                            .lineLimit(1)
                                                        Text("Station #\(station.number)")
                                                            .font(.caption2.monospacedDigit())
                                                            .foregroundStyle(.white.opacity(0.5))
                                                    }
                                                    Spacer()
                                                    if playing {
                                                        Image(systemName: "waveform")
                                                            .foregroundStyle(.cyan)
                                                    }
                                                    Button(isFav ? "Unfavorite" : "Favorite", systemImage: isFav ? "star.fill" : "star") {
                                                        app.toggleFavorite(channel: station)
                                                    }
                                                    .labelStyle(.iconOnly)
                                                    .buttonStyle(.plain)
                                                    .foregroundStyle(isFav ? .yellow : .white.opacity(0.38))
                                                }
                                                .padding(.horizontal, 10)
                                                .padding(.vertical, 8)
                                                .background(
                                                    playing ? Color.accentColor.opacity(0.22) : Color.white.opacity(0.04),
                                                    in: .rect(cornerRadius: 10, style: .continuous)
                                                )
                                                .overlay {
                                                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                                                        .strokeBorder(playing ? Color.cyan.opacity(0.45) : Color.white.opacity(0.06), lineWidth: 1)
                                                }
                                                .contentShape(Rectangle())
                                            }
                                            .buttonStyle(.plain)
                                            .onAppear {
                                                if app.radioHasMore && station.id == filteredStations.last?.id {
                                                    Task { await app.loadRadio(reset: false) }
                                                }
                                            }
                                        }

                                        if app.isLoadingRadio {
                                            ProgressView()
                                                .controlSize(.small)
                                                .tint(.white)
                                                .padding(.vertical, 10)
                                        }
                                    }
                                    .padding(9)
                                }
                                .scrollEdgeEffectStyle(.soft, for: .top)
                            }
                        }
                        .frame(width: resolvedListW, height: geo.size.height)
                        .background(Color(red: 0.05, green: 0.06, blue: 0.09))
                        .clipped()

                        PrecisionVerticalSplitDivider(
                            onDragDelta: { delta in
                                let maxW = max(260, min(460, usableW - minStageW))
                                stationListWidth = min(max(stationListWidth + delta, 260), maxW)
                            },
                            onDoubleClick: {
                                prismAnimate(reduceMotion, .easeInOut(duration: 0.16)) {
                                    stationListWidth = 340
                                }
                            }
                        )

                        if activeID != nil {
                            CinemaPlayerView(
                                app: app,
                                isEmbedded: true,
                                ownsVideoSurface: app.activeVideoSurfacePlacement == .radioStage
                            )
                            .frame(width: resolvedStageW, height: geo.size.height)
                            .clipped()
                        } else {
                            radioIdleStage
                                .frame(width: resolvedStageW, height: geo.size.height)
                                .clipped()
                        }
                    }
                }
            }
        }
        .background(Color(red: 0.04, green: 0.05, blue: 0.08))
        .environment(\.colorScheme, .dark)
        .task(id: app.debouncedRemoteSearchText) {
            await app.loadRadio(reset: true)
        }
    }

    private var radioIdleStage: some View {
        let quickPicks = Array(
            (filteredStations.filter { app.isFavorite(kind: .radio, itemID: $0.id) } + filteredStations)
                .prefix(4)
        )
        var seenIDs = Set<String>()
        let uniqueQuickPicks = quickPicks.filter { seenIDs.insert($0.id).inserted }.prefix(3)

        return ZStack {
            RadialGradient(
                colors: [Color.cyan.opacity(0.10), Color(red: 0.04, green: 0.05, blue: 0.08)],
                center: .center,
                startRadius: 20,
                endRadius: 340
            )

            VStack(spacing: 14) {
                ZStack {
                    Circle()
                        .fill(Color.white.opacity(0.07))
                        .frame(width: 62, height: 62)
                    Image(systemName: "radio.fill")
                        .font(.system(size: 26, weight: .semibold))
                        .foregroundStyle(.cyan)
                }

                Text("Live Radio")
                    .font(.title3.weight(.bold))
                    .foregroundStyle(.white)

                Text("Pick any station on the left to start listening.")
                    .font(.callout)
                    .foregroundStyle(.white.opacity(0.6))

                if !uniqueQuickPicks.isEmpty {
                    HStack(spacing: 8) {
                        ForEach(Array(uniqueQuickPicks)) { station in
                            Button {
                                app.playChannel(station)
                            } label: {
                                HStack(spacing: 6) {
                                    Image(systemName: "play.fill")
                                        .font(.system(size: 10, weight: .bold))
                                        .foregroundStyle(.cyan)
                                    Text(station.name)
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(.white.opacity(0.9))
                                        .lineLimit(1)
                                }
                                .padding(.horizontal, 11)
                                .padding(.vertical, 6)
                                .background(Color.white.opacity(0.08), in: .capsule)
                                .overlay {
                                    Capsule()
                                        .strokeBorder(Color.white.opacity(0.12), lineWidth: 1)
                                }
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.top, 4)
                }

                if case .channel(let tv) = app.player.currentItem, !tv.isRadio {
                    Button {
                        app.selectedSection = .liveTV
                    } label: {
                        HStack(spacing: 6) {
                            Circle().fill(Color.red).frame(width: 6, height: 6)
                            Text("Return to \(app.displayName(for: tv))")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.white.opacity(0.82))
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background(Color.white.opacity(0.06), in: .capsule)
                    }
                    .buttonStyle(.plain)
                    .padding(.top, 6)
                }
            }
            .padding(28)
        }
    }
}
