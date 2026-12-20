import PrismTVCore
import StalkerKit
import SwiftUI

struct HistoryView: View {
    let app: AppModel

    private enum HistoryFilter: String, CaseIterable, Identifiable {
        case all = "All"
        case onDemand = "Movies & Series"
        case live = "Live TV & Radio"

        var id: String { rawValue }
    }

    @State private var filter: HistoryFilter = .all

    private var visibleHistory: [WatchProgress] {
        app.history.filter { entry in
            guard entry.portalID == app.activePortalID else { return false }
            switch filter {
            case .all: break
            case .onDemand:
                guard entry.kind == .movies || entry.kind == .series else { return false }
            case .live:
                guard entry.kind == .liveTV || entry.kind == .radio else { return false }
            }
            let q = app.debouncedSearchText
            if !q.isEmpty && !entry.title.localizedCaseInsensitiveContains(q) { return false }
            return true
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                HStack(spacing: 5) {
                    ForEach(HistoryFilter.allCases) { mode in
                        let active = filter == mode
                        Button(mode.rawValue) {
                            filter = mode
                        }
                        .font(.caption.weight(active ? .semibold : .medium))
                        .foregroundStyle(active ? .white : .white.opacity(0.7))
                        .padding(.horizontal, 11)
                        .padding(.vertical, 5)
                        .background(active ? Color.accentColor : Color.white.opacity(0.08), in: .capsule)
                        .buttonStyle(.plain)
                    }
                }

                Spacer()

                if !visibleHistory.isEmpty {
                    Text("\(visibleHistory.count) items")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.white.opacity(0.5))

                    Button("Clear History", role: .destructive) {
                        app.clearHistory()
                    }
                    .prismGlassButton()
                    .controlSize(.small)
                }
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 11)
            .background(Color(red: 0.06, green: 0.07, blue: 0.11))

            Rectangle()
                .fill(Color.white.opacity(0.08))
                .frame(height: 1)

            if visibleHistory.isEmpty {
                ContentUnavailableView(
                    "Nothing Watched Yet",
                    systemImage: "clock.arrow.circlepath",
                    description: Text("Recently watched channels, movies, and episodes appear here with automatic resume points.")
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 22) {
                        historySection(
                            title: "Resume Watching",
                            systemImage: "play.circle.fill",
                            entries: resumeItems
                        )
                        historySection(
                            title: "Recent Channels",
                            systemImage: "dot.radiowaves.left.and.right",
                            entries: recentChannels
                        )
                        historySection(
                            title: "Finished",
                            systemImage: "checkmark.circle.fill",
                            entries: finishedItems
                        )
                    }
                    .padding(20)
                }
                .scrollEdgeEffectStyle(.soft, for: .top)
            }
        }
        .background(Color(red: 0.04, green: 0.05, blue: 0.08))
        .environment(\.colorScheme, .dark)
    }

    private var resumeItems: [WatchProgress] {
        visibleHistory.filter { !WatchHistoryPolicy.isLiveChannelEntry($0) && !$0.isCompleted }
    }

    /// Live/radio channels actually watched (30s+), capped like TiviMate's recent-channels list.
    private var recentChannels: [WatchProgress] {
        Array(visibleHistory.filter { WatchHistoryPolicy.isLiveChannelEntry($0) }.prefix(24))
    }

    private var finishedItems: [WatchProgress] {
        visibleHistory.filter { !WatchHistoryPolicy.isLiveChannelEntry($0) && $0.isCompleted }
    }

    @ViewBuilder
    private func historySection(title: String, systemImage: String, entries: [WatchProgress]) -> some View {
        if !entries.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 7) {
                    Image(systemName: systemImage)
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.cyan)
                    Text(title)
                        .font(.headline)
                        .foregroundStyle(.white)
                    Text("\(entries.count)")
                        .font(.caption.monospacedDigit().weight(.semibold))
                        .foregroundStyle(.white.opacity(0.5))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1.5)
                        .background(Color.white.opacity(0.08), in: .capsule)
                }
                LazyVGrid(
                    columns: [GridItem(.adaptive(minimum: 300, maximum: 420), spacing: 14, alignment: .top)],
                    spacing: 14
                ) {
                    ForEach(entries) { entry in
                        historyCard(entry)
                    }
                }
            }
        }
    }

    private func historyCard(_ entry: WatchProgress) -> some View {
        let isLiveEntry = entry.kind == .liveTV || entry.kind == .radio
        let liveProgram = entry.channel.flatMap { app.currentProgram(for: $0.id)?.title }
        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 12) {
                CachedArtworkView(
                    urlString: entry.artworkURL,
                    fallbackText: entry.title,
                    fallbackSymbol: isLiveEntry ? (entry.kind == .radio ? "radio" : "tv") : "film",
                    contentMode: isLiveEntry ? .fit : .fill
                )
                .frame(width: isLiveEntry ? 58 : 54, height: isLiveEntry ? 40 : 76)
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                .background(Color.white.opacity(0.06), in: .rect(cornerRadius: 8, style: .continuous))

                VStack(alignment: .leading, spacing: 3) {
                    // Catch-up entries lead with the program; plain channel entries with the channel name.
                    Text(isLiveEntry && WatchHistoryPolicy.isLiveChannelEntry(entry)
                         ? (entry.channel.map { app.displayName(for: $0) } ?? entry.title)
                         : entry.title)
                        .font(.callout.weight(.semibold))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                    if let sub = (WatchHistoryPolicy.isLiveChannelEntry(entry) ? liveProgram : nil) ?? entry.subtitle?.nilIfBlank {
                        Text(sub)
                            .font(.caption)
                            .foregroundStyle(.white.opacity(0.65))
                            .lineLimit(1)
                    }
                    Text(entry.updatedAt.formatted(.relative(presentation: .named)))
                        .font(.caption2)
                        .foregroundStyle(.white.opacity(0.42))
                }

                Spacer(minLength: 4)

                Button("Remove", systemImage: "xmark.circle.fill") {
                    app.removeHistoryItem(key: entry.itemKey)
                }
                .labelStyle(.iconOnly)
                .buttonStyle(.plain)
                .foregroundStyle(.white.opacity(0.45))
                .help("Remove from History")
            }

            if entry.durationSeconds > 10 {
                VStack(alignment: .leading, spacing: 4) {
                    ProgressView(value: entry.progressFraction)
                        .tint(Color.accentColor)
                    HStack {
                        Text(entry.isCompleted ? "Completed" : "\(TimeFormatting.playbackTime(entry.positionSeconds)) / \(TimeFormatting.playbackTime(entry.durationSeconds))")
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(.white.opacity(0.55))
                        Spacer()
                        Text(entry.isCompleted ? "Watch Again" : "Resume")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.cyan)
                    }
                }
            }
            Spacer(minLength: 0)
        }
        .padding(14)
        .frame(maxWidth: .infinity, minHeight: 108, maxHeight: .infinity, alignment: .top)
        .background(Color.white.opacity(0.05), in: .rect(cornerRadius: 14, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(Color.white.opacity(0.09), lineWidth: 1)
        }
        .contentShape(Rectangle())
        .onTapGesture {
            resume(entry)
        }
    }

    private func resume(_ entry: WatchProgress) {
        if let ch = entry.channel, !WatchHistoryPolicy.isLiveChannelEntry(entry) {
            // Catch-up entries don't store the program, so reopen that channel's archive
            // instead of silently tuning the live feed.
            app.catchupBrowserChannel = ch
        } else if let ch = entry.channel {
            app.selectedSection = ch.isRadio ? .radio : .liveTV
            app.playChannel(ch)
        } else if let ep = entry.episode, let series = entry.vodItem {
            app.playEpisode(ep, series: series, resumeFrom: entry.isCompleted ? 0 : entry.positionSeconds)
        } else if let vod = entry.vodItem {
            app.playMovie(vod, resumeFrom: entry.isCompleted ? 0 : entry.positionSeconds)
        }
    }
}
