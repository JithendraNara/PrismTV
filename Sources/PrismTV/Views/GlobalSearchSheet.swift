import PrismTVCore
import StalkerKit
import SwiftUI

struct GlobalSearchSheet: View {
    let app: AppModel

    @Environment(\.dismiss) private var dismiss
    @FocusState private var searchFocused: Bool

    @State private var query: String = ""
    @State private var selectedIndex: Int = 0
    @State private var searchAllSources: Bool = true
    @State private var channelHits: [(portal: StalkerPortal, channel: StalkerChannel, programTitle: String?)] = []
    @State private var epgHits: [(portal: StalkerPortal, channel: StalkerChannel, program: StalkerEPGProgram)] = []
    @State private var vodResults: [StalkerVODItem] = []
    @State private var seriesResults: [StalkerVODItem] = []
    @State private var radioHits: [StalkerChannel] = []
    @State private var isSearchingRemote: Bool = false

    private enum SearchHit: Identifiable {
        case channel(portal: StalkerPortal, channel: StalkerChannel, programTitle: String?, isActivePortal: Bool)
        case epg(portal: StalkerPortal, program: StalkerEPGProgram, channel: StalkerChannel, isActivePortal: Bool)
        case movie(StalkerVODItem, portalName: String?)
        case series(StalkerVODItem, portalName: String?)
        case radio(StalkerChannel, portalName: String?)

        var id: String {
            switch self {
            case .channel(let p, let ch, _, _): return "ch:\(p.id.uuidString):\(ch.id)"
            case .epg(let p, let prog, let ch, _): return "epg:\(p.id.uuidString):\(ch.id):\(prog.id)"
            case .movie(let v, _): return "mov:\(v.id)"
            case .series(let s, _): return "ser:\(s.id)"
            case .radio(let r, _): return "rad:\(r.id)"
            }
        }

        var title: String {
            switch self {
            case .channel(_, let ch, _, _): return ch.name
            case .epg(_, let p, _, _): return p.title
            case .movie(let v, _): return v.name
            case .series(let s, _): return s.name
            case .radio(let r, _): return r.name
            }
        }

        var subtitle: String {
            switch self {
            case .channel(_, let ch, let prog, let isActive):
                let prefix = isActive ? "" : "Switch source · "
                return prog.map { "\(prefix)Live Ch \(ch.number) · \($0)" } ?? "\(prefix)Live TV · Channel \(ch.number)"
            case .epg(_, let p, let ch, let isActive):
                let tag = p.isLive() ? "Live Now" : (p.endTime <= Date() && ch.supportsCatchup ? "Catch-Up Replay" : "Upcoming")
                let prefix = isActive ? "" : "Switch source · "
                return "\(prefix)\(tag) · \(ch.name) · \(TimeFormatting.timeRange(p.startTime, p.endTime))"
            case .movie(let v, _):
                return ["Movie", v.year, v.effectiveRating.map { "★ \($0)" }].compactMap { $0 }.joined(separator: " · ")
            case .series(let s, _):
                return ["Series", s.year, s.effectiveRating.map { "★ \($0)" }].compactMap { $0 }.joined(separator: " · ")
            case .radio(let r, _):
                return "Radio · Station #\(r.number)"
            }
        }

        var portalBadge: String? {
            switch self {
            case .channel(let p, _, _, _): return p.displayName
            case .epg(let p, _, _, _): return p.displayName
            case .movie(_, let name): return name
            case .series(_, let name): return name
            case .radio(_, let name): return name
            }
        }

        var isOtherPortal: Bool {
            switch self {
            case .channel(_, _, _, let isActive): return !isActive
            case .epg(_, _, _, let isActive): return !isActive
            case .movie, .series, .radio: return false
            }
        }

        var badge: String {
            switch self {
            case .channel: return "LIVE"
            case .epg(_, let p, let ch, _): return (p.endTime <= Date() && ch.supportsCatchup) ? "CATCH-UP" : "EPG"
            case .movie: return "MOVIE"
            case .series: return "SERIES"
            case .radio: return "RADIO"
            }
        }

        var symbol: String {
            switch self {
            case .channel: return "tv"
            case .epg: return "calendar.day.timeline.left"
            case .movie: return "film"
            case .series: return "play.square.stack"
            case .radio: return "radio"
            }
        }

        var artworkURL: String? {
            switch self {
            case .channel(_, let ch, _, _): return ch.logo
            case .epg(_, _, let ch, _): return ch.logo
            case .movie(let v, _): return v.posterURL
            case .series(let s, _): return s.posterURL
            case .radio(let r, _): return r.logo
            }
        }
    }

    private var allHits: [SearchHit] {
        guard !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return [] }

        var hits: [SearchHit] = []
        let activePortalName = app.activePortal?.displayName

        for entry in channelHits {
            hits.append(
                .channel(
                    portal: entry.portal,
                    channel: entry.channel,
                    programTitle: entry.programTitle,
                    isActivePortal: entry.portal.id == app.activePortalID
                )
            )
        }
        for entry in epgHits {
            hits.append(
                .epg(
                    portal: entry.portal,
                    program: entry.program,
                    channel: entry.channel,
                    isActivePortal: entry.portal.id == app.activePortalID
                )
            )
        }

        for mov in vodResults.prefix(12) {
            hits.append(.movie(mov, portalName: activePortalName))
        }

        for ser in seriesResults.prefix(12) {
            hits.append(.series(ser, portalName: activePortalName))
        }

        for rad in radioHits.prefix(8) {
            hits.append(.radio(rad, portalName: activePortalName))
        }

        return hits
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Image(systemName: "magnifyingglass")
                    .font(.title3)
                    .foregroundStyle(.white.opacity(0.6))

                TextField("Search channels, EPG, movies, series across sources...", text: $query)
                    .textFieldStyle(.plain)
                    .font(.title3)
                    .foregroundStyle(.white)
                    .focused($searchFocused)
                    .onSubmit {
                        activateSelected()
                    }

                if isSearchingRemote {
                    ProgressView()
                        .controlSize(.small)
                        .tint(.cyan)
                }

                if !query.isEmpty {
                    Button("Clear", systemImage: "xmark.circle.fill") {
                        query = ""
                        channelHits = []
                        epgHits = []
                        vodResults = []
                        seriesResults = []
                        radioHits = []
                    }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.plain)
                    .foregroundStyle(.white.opacity(0.55))
                }

                Text("ESC")
                    .font(.caption2.monospaced().weight(.semibold))
                    .foregroundStyle(.white.opacity(0.5))
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .overlay {
                        RoundedRectangle(cornerRadius: 5, style: .continuous)
                            .strokeBorder(Color.white.opacity(0.18), lineWidth: 0.75)
                    }
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 14)

            // Cross-Portal Scope Selector Bar
            HStack(spacing: 8) {
                scopePill(
                    title: "All Sources (\(app.portals.count))",
                    icon: "square.stack.3d.up.fill",
                    active: searchAllSources
                ) {
                    searchAllSources = true
                    selectedIndex = 0
                }
                scopePill(
                    title: app.activePortal?.displayName ?? "Active Source",
                    icon: "dot.radiowaves.left.and.right",
                    active: !searchAllSources
                ) {
                    searchAllSources = false
                    selectedIndex = 0
                }
                Spacer()
                Text("↑↓ Navigate · ↩ Play")
                    .font(.caption2)
                    .foregroundStyle(.white.opacity(0.42))
            }
            .padding(.horizontal, 18)
            .padding(.bottom, 10)

            Rectangle()
                .fill(Color.white.opacity(0.10))
                .frame(height: 1)

            let hits = allHits
            if query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                VStack(spacing: 10) {
                    Image(systemName: "sparkle.magnifyingglass")
                        .font(.system(size: 36, weight: .light))
                        .foregroundStyle(.cyan.opacity(0.75))
                    Text("Search across \(searchAllSources ? "all \(app.portals.count) saved sources" : (app.activePortal?.displayName ?? "your active source"))")
                        .font(.callout.weight(.medium))
                        .foregroundStyle(.white.opacity(0.82))
                    Text("Instant local search across cached channels & EPG, plus live Movies & Series lookup")
                        .font(.caption)
                        .foregroundStyle(.white.opacity(0.48))
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if hits.isEmpty && !isSearchingRemote {
                ContentUnavailableView(
                    "No Matches",
                    systemImage: "magnifyingglass",
                    description: Text("No live channels, programs, movies, or shows matched \"\(query)\".")
                )
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(spacing: 4) {
                            ForEach(hits.enumerated(), id: \.element.id) { idx, hit in
                                let selected = idx == selectedIndex
                                Button {
                                    activate(hit)
                                } label: {
                                    HStack(spacing: 12) {
                                        CachedArtworkView(
                                            urlString: hit.artworkURL,
                                            fallbackText: hit.title,
                                            fallbackSymbol: hit.symbol
                                        )
                                        .frame(width: 44, height: 30)
                                        .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))

                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(hit.title)
                                                .font(.body.weight(selected ? .semibold : .medium))
                                                .foregroundStyle(.white)
                                                .lineLimit(1)
                                            Text(hit.subtitle)
                                                .font(.caption)
                                                .foregroundStyle(.white.opacity(0.58))
                                                .lineLimit(1)
                                        }

                                        Spacer(minLength: 6)

                                        if let portalBadge = hit.portalBadge {
                                            Text(portalBadge)
                                                .font(.system(size: 9.5, weight: .semibold, design: .rounded))
                                                .foregroundStyle(hit.isOtherPortal ? .orange : .cyan)
                                                .padding(.horizontal, 7)
                                                .padding(.vertical, 2.5)
                                                .background(
                                                    hit.isOtherPortal ? Color.orange.opacity(0.16) : Color.cyan.opacity(0.14),
                                                    in: .capsule
                                                )
                                        }

                                        Text(hit.badge)
                                            .font(.system(size: 9.5, weight: .bold, design: .rounded))
                                            .foregroundStyle(.white.opacity(0.75))
                                            .padding(.horizontal, 7)
                                            .padding(.vertical, 2.5)
                                            .background(Color.white.opacity(0.10), in: .capsule)
                                    }
                                    .padding(.vertical, 7)
                                    .padding(.horizontal, 10)
                                    .background(
                                        selected ? Color.accentColor.opacity(0.28) : Color.white.opacity(0.03),
                                        in: .rect(cornerRadius: 10, style: .continuous)
                                    )
                                    .overlay {
                                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                                            .strokeBorder(selected ? Color.accentColor.opacity(0.55) : Color.clear, lineWidth: 1)
                                    }
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(10)
                    }
                    .scrollEdgeEffectStyle(.soft, for: .top)
                    .onChange(of: selectedIndex) { _, newIdx in
                        if hits.indices.contains(newIdx) {
                            proxy.scrollTo(hits[newIdx].id, anchor: .center)
                        }
                    }
                }
            }
        }
        .frame(width: 680, height: 500)
        .background(Color(red: 0.055, green: 0.065, blue: 0.095))
        .environment(\.colorScheme, .dark)
        .onAppear {
            searchFocused = true
        }
        .onKeyPress(.downArrow) {
            let count = allHits.count
            if count > 0 { selectedIndex = min(count - 1, selectedIndex + 1) }
            return .handled
        }
        .onKeyPress(.upArrow) {
            selectedIndex = max(0, selectedIndex - 1)
            return .handled
        }
        .onKeyPress(.escape) {
            dismiss()
            return .handled
        }
        .task(id: "\(query)|\(searchAllSources)") {
            selectedIndex = 0
            let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else {
                channelHits = []
                epgHits = []
                vodResults = []
                seriesResults = []
                radioHits = []
                return
            }

            try? await Task.sleep(for: .milliseconds(80))
            guard !Task.isCancelled else { return }

            let cross = app.searchAllPortals(query: trimmed, includeInactivePortals: searchAllSources)
            guard !Task.isCancelled else { return }
            channelHits = cross.channels
            epgHits = cross.epg
            radioHits = Array(app.radioChannels.filter { $0.name.localizedCaseInsensitiveContains(trimmed) }.prefix(8))

            guard trimmed.count >= 2 else {
                vodResults = []
                seriesResults = []
                return
            }
            try? await Task.sleep(for: .milliseconds(180))
            guard !Task.isCancelled else { return }
            isSearchingRemote = true
            defer { isSearchingRemote = false }

            async let moviesTask = app.searchCatalogVOD(query: trimmed, kind: .movies)
            async let seriesTask = app.searchCatalogVOD(query: trimmed, kind: .series)
            let (movs, sers) = await (moviesTask, seriesTask)
            guard !Task.isCancelled else { return }
            vodResults = movs
            seriesResults = sers
        }
    }

    private func scopePill(title: String, icon: String, active: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Image(systemName: icon)
                    .font(.system(size: 10, weight: .semibold))
                Text(title)
                    .font(.caption.weight(active ? .semibold : .medium))
            }
            .foregroundStyle(active ? .white : .white.opacity(0.65))
            .padding(.horizontal, 10)
            .padding(.vertical, 4.5)
            .background(active ? Color.accentColor : Color.white.opacity(0.08), in: .capsule)
        }
        .buttonStyle(.plain)
    }

    private func activateSelected() {
        let hits = allHits
        guard !hits.isEmpty else { return }
        let idx = min(max(0, selectedIndex), hits.count - 1)
        activate(hits[idx])
    }

    private func activate(_ hit: SearchHit) {
        dismiss()
        switch hit {
        case .channel(let portal, let ch, _, _):
            app.playChannelFromPortal(portalID: portal.id, channel: ch)
        case .epg(let portal, let prog, let ch, _):
            let isCatchup = prog.endTime <= Date() && ch.supportsCatchup
            app.playChannelFromPortal(
                portalID: portal.id,
                channel: ch,
                catchupProgram: isCatchup ? prog : nil
            )
        case .movie(let item, _):
            app.selectedVODForDetail = item
        case .series(let item, _):
            app.selectedVODForDetail = item
        case .radio(let station, _):
            app.selectedSection = .radio
            app.playChannel(station)
        }
    }
}
