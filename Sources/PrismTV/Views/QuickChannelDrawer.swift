import StalkerKit
import SwiftUI

struct QuickChannelDrawer: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let app: AppModel
    let onSelect: (StalkerChannel) -> Void
    let onClose: () -> Void
    var drawerWidth: CGFloat = 316

    private enum DrawerScope: String, CaseIterable, Identifiable {
        case currentGroup = "Group"
        case favorites = "Favorites"
        case all = "All"

        var id: String { rawValue }
    }

    @State private var scope: DrawerScope = .currentGroup
    @State private var filterText: String = ""
    @State private var highlightedChannelID: String? = nil

    private var activeChannelID: String? {
        if case .channel(let ch) = app.player.currentItem { return ch.id }
        return nil
    }

    /// The playing channel's own group (TiviMate opens its overlay on the current group),
    /// independent of whatever the browse list is filtered to.
    private var playingGroup: (title: String, channels: [StalkerChannel])? {
        guard case .channel(let ch) = app.player.currentItem else { return nil }
        return app.zapperGroup(for: ch)
    }

    private var scopedChannels: [StalkerChannel] {
        switch scope {
        case .currentGroup:
            if let group = playingGroup, !group.channels.isEmpty { return group.channels }
            let base = app.filteredLiveChannels
            return base.isEmpty ? app.visibleLiveChannels.filter { !$0.isRadio } : base
        case .favorites:
            let favIDs = Set(
                app.favorites
                    .filter { $0.portalID == app.activePortalID && $0.kind == .liveTV }
                    .compactMap { $0.channel?.id }
            )
            return app.visibleLiveChannels.filter { favIDs.contains($0.id) }
        case .all:
            return app.visibleLiveChannels.filter { !$0.isRadio }
        }
    }

    private var visibleChannels: [StalkerChannel] {
        let q = filterText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return scopedChannels }
        return scopedChannels.filter { ch in
            app.displayName(for: ch).localizedCaseInsensitiveContains(q)
                || ch.name.localizedCaseInsensitiveContains(q)
                || String(ch.number).contains(q)
                || (app.currentProgram(for: ch.id)?.title.localizedCaseInsensitiveContains(q) ?? false)
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Text("Quick Zapper")
                    .font(.headline)
                    .foregroundStyle(.white)
                Spacer()
                Text("\(visibleChannels.count)")
                    .font(.caption.monospacedDigit().weight(.semibold))
                    .foregroundStyle(.white.opacity(0.65))
                    .padding(.horizontal, 6.5)
                    .padding(.vertical, 2)
                    .background(Color.white.opacity(0.10), in: .capsule)
                Button("Close Channel Drawer", systemImage: "xmark.circle.fill", action: onClose)
                    .labelStyle(.iconOnly)
                    .buttonStyle(.plain)
                    .foregroundStyle(.white.opacity(0.8))
            }
            .padding(.horizontal, 14)
            .padding(.top, 12)
            .padding(.bottom, 9)

            // Scope Tabs: Group | Favorites | All
            HStack(spacing: 4) {
                ForEach(DrawerScope.allCases) { tab in
                    let active = scope == tab
                    Button {
                        scope = tab
                    } label: {
                        Text(tab.rawValue)
                            .font(.caption.weight(active ? .semibold : .medium))
                            .foregroundStyle(active ? .white : .white.opacity(0.66))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 5)
                            .background(
                                active ? Color.accentColor : Color.white.opacity(0.08),
                                in: .rect(cornerRadius: 7, style: .continuous)
                            )
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 12)
            .padding(.bottom, scope == .currentGroup && playingGroup != nil ? 5 : 8)

            if scope == .currentGroup, let group = playingGroup {
                HStack(spacing: 5) {
                    Image(systemName: "folder.fill")
                        .font(.system(size: 9, weight: .semibold))
                    Text(group.title)
                        .font(.caption2.weight(.semibold))
                        .lineLimit(1)
                        .truncationMode(.tail)
                    Spacer(minLength: 0)
                }
                .foregroundStyle(.white.opacity(0.58))
                .padding(.horizontal, 16)
                .padding(.bottom, 7)
            }

            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass")
                    .font(.caption)
                    .foregroundStyle(.white.opacity(0.55))
                TextField(
                    "",
                    text: $filterText,
                    prompt: Text("Filter channels or shows...").foregroundStyle(.white.opacity(0.48))
                )
                    .textFieldStyle(.plain)
                    .foregroundStyle(.white)
                    .onSubmit {
                        if let target = highlightedChannelID.flatMap({ id in visibleChannels.first(where: { $0.id == id }) })
                            ?? visibleChannels.first {
                            onSelect(target)
                        }
                    }
                if !filterText.isEmpty {
                    Button("Clear", systemImage: "xmark.circle.fill") {
                        filterText = ""
                    }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.plain)
                    .foregroundStyle(.white.opacity(0.6))
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(Color.white.opacity(0.10), in: .rect(cornerRadius: 9, style: .continuous))
            .padding(.horizontal, 12)
            .padding(.bottom, 10)

            Rectangle()
                .fill(Color.white.opacity(0.10))
                .frame(height: 1)

            if visibleChannels.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: scope == .favorites ? "star.slash" : "tv.slash")
                        .font(.title3)
                        .foregroundStyle(.white.opacity(0.35))
                    Text(scope == .favorites ? "No favorite channels yet" : "No matching channels")
                        .font(.caption)
                        .foregroundStyle(.white.opacity(0.58))
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(spacing: 4) {
                            ForEach(visibleChannels) { ch in
                                drawerRow(ch)
                                    .id(ch.id)
                            }
                        }
                        .padding(8)
                    }
                    .scrollEdgeEffectStyle(.soft, for: .top)
                    .onAppear {
                        highlightedChannelID = activeChannelID
                        if let activeID = activeChannelID {
                            Task { @MainActor in
                                await Task.yield()
                                proxy.scrollTo(activeID, anchor: .center)
                            }
                        }
                    }
                    .onChange(of: scope) { _, _ in
                        if let activeID = activeChannelID,
                           visibleChannels.contains(where: { $0.id == activeID }) {
                            Task { @MainActor in
                                await Task.yield()
                                proxy.scrollTo(activeID, anchor: .center)
                            }
                        }
                    }
                    .onChange(of: activeChannelID) { _, newID in
                        if let newID {
                            highlightedChannelID = newID
                            prismAnimate(reduceMotion, .easeInOut(duration: 0.2)) {
                                proxy.scrollTo(newID, anchor: .center)
                            }
                        }
                    }
                    .onKeyPress(.downArrow) {
                        stepHighlight(by: 1, proxy: proxy)
                        return .handled
                    }
                    .onKeyPress(.upArrow) {
                        stepHighlight(by: -1, proxy: proxy)
                        return .handled
                    }
                    .onKeyPress(.return) {
                        if let id = highlightedChannelID,
                           let ch = visibleChannels.first(where: { $0.id == id }) {
                            onSelect(ch)
                            return .handled
                        }
                        return .ignored
                    }
                }
            }
        }
        .frame(width: drawerWidth)
        .prismGlassHUD(cornerRadius: 18)
        .padding(12)
    }

    private func drawerRow(_ ch: StalkerChannel) -> some View {
        let isSelected = ch.id == activeChannelID
        let isHighlighted = ch.id == highlightedChannelID && !isSelected
        let prog = app.currentProgram(for: ch.id)
        let health = app.healthRecord(for: ch.id)
        let badge = app.qualityBadge(for: ch)
        let displayTitle = app.displayName(for: ch)

        return Button {
            highlightedChannelID = ch.id
            onSelect(ch)
        } label: {
            HStack(spacing: 10) {
                CachedArtworkView(
                    urlString: ch.logo,
                    fallbackText: displayTitle,
                    fallbackSymbol: "tv"
                )
                .frame(width: 36, height: 24)
                .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
                .background(Color.white.opacity(0.06), in: .rect(cornerRadius: 5, style: .continuous))

                VStack(alignment: .leading, spacing: 2.5) {
                    HStack(spacing: 5) {
                        if let health {
                            Circle()
                                .fill(health.status.indicatorColor)
                                .frame(width: 5.5, height: 5.5)
                        }
                        Text("\(ch.number)")
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(.white.opacity(0.55))
                        Text(displayTitle)
                            .font(.subheadline.weight(isSelected ? .bold : .medium))
                            .foregroundStyle(.white)
                            .lineLimit(1)
                        if let badge {
                            QualityBadgePill(badge: badge)
                        }
                    }

                    if let prog {
                        Text(prog.title)
                            .font(.caption2)
                            .foregroundStyle(.white.opacity(0.65))
                            .lineLimit(1)
                        ProgressView(value: prog.progress())
                            .controlSize(.mini)
                            .tint(isSelected ? .cyan : Color.white.opacity(0.45))
                    }
                }

                Spacer(minLength: 4)

                if isSelected {
                    Image(systemName: "waveform")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(.cyan)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(
                isSelected ? Color.accentColor.opacity(0.32)
                    : (isHighlighted ? Color.white.opacity(0.12) : Color.clear),
                in: .rect(cornerRadius: 10, style: .continuous)
            )
            .overlay {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(isSelected ? Color.cyan.opacity(0.50) : Color.clear, lineWidth: 1)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func stepHighlight(by delta: Int, proxy: ScrollViewProxy) {
        let list = visibleChannels
        guard !list.isEmpty else { return }
        let currentIdx = highlightedChannelID.flatMap { id in list.firstIndex(where: { $0.id == id }) } ?? 0
        let nextIdx = min(max(0, currentIdx + delta), list.count - 1)
        let targetID = list[nextIdx].id
        highlightedChannelID = targetID
        prismAnimate(reduceMotion, .easeInOut(duration: 0.14)) {
            proxy.scrollTo(targetID, anchor: .center)
        }
    }
}
