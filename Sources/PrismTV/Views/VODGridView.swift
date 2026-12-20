import StalkerKit
import SwiftUI

struct VODGridView: View {
    @Bindable var app: AppModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let kind: StalkerContentKind

    @State private var showCategories: Bool = true
    @State private var categoryPaneWidth: CGFloat = 226
    @State private var categoryFilter: String = ""
    @State private var showHiddenGroups: Bool = false
    @State private var quickFilter: VODQuickFilterKind = .all
    @State private var clientSort: VODClientSort = .portalDefault

    private var categories: [StalkerCategory] {
        let raw = kind == .series ? app.seriesCategories : app.vodCategories
        return app.curatedCategories(from: raw, includeHidden: showHiddenGroups)
    }

    private var filteredCategories: [StalkerCategory] {
        let query = categoryFilter.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return categories }
        return categories.filter { $0.title.localizedCaseInsensitiveContains(query) }
    }

    private var selectedCategoryID: String {
        kind == .series ? app.selectedSeriesCategoryID : app.selectedVODCategoryID
    }

    private var selectedCategoryTitle: String {
        categories.first(where: { $0.id == selectedCategoryID })?.title ?? kind.displayName
    }

    private var items: [StalkerVODItem] {
        kind == .series ? app.seriesItems : app.vodItems
    }

    private var displayedItems: [StalkerVODItem] {
        var inProgressIDs: Set<String> = []
        var completedIDs: Set<String> = []
        var watchlistIDs: Set<String> = []
        var favoriteIDs: Set<String> = []

        for item in items {
            let itemKind = item.sourceKind
            if let prog = app.savedProgress(kind: itemKind, itemID: item.id) {
                if prog.isCompleted {
                    completedIDs.insert(item.id)
                } else if prog.progressFraction > 0.02 {
                    inProgressIDs.insert(item.id)
                }
            }
            if app.isInWatchlist(kind: itemKind, itemID: item.id) {
                watchlistIDs.insert(item.id)
            }
            if app.isFavorite(kind: itemKind, itemID: item.id) {
                favoriteIDs.insert(item.id)
            }
        }

        return VODFilterPolicy.apply(
            items: items,
            filter: quickFilter,
            sort: clientSort,
            inProgressIDs: inProgressIDs,
            completedIDs: completedIDs,
            watchlistIDs: watchlistIDs,
            favoriteIDs: favoriteIDs
        )
    }

    private var featuredSpotlightItem: StalkerVODItem? {
        guard quickFilter == .all,
              clientSort == .portalDefault,
              app.debouncedRemoteSearchText.isEmpty,
              !items.isEmpty else { return nil }
        let withArtwork = items.filter { !($0.backdropURL ?? $0.posterURL ?? "").isEmpty }
        if let highRated = withArtwork.first(where: {
            VODFilterPolicy.parsedRating(for: $0) >= 7.2
        }) {
            return highRated
        }
        return withArtwork.first ?? items.first
    }

    private var isLoading: Bool {
        kind == .series ? app.isLoadingSeries : app.isLoadingVOD
    }

    private var isLoadingMore: Bool {
        kind == .series ? app.isLoadingMoreSeries : app.isLoadingMoreVOD
    }

    private var hasMore: Bool {
        kind == .series ? app.seriesHasMore : app.vodHasMore
    }

    static func inferredQualityBadge(for item: StalkerVODItem) -> String? {
        VODFilterPolicy.primaryQualityBadge(for: item)
    }

    var body: some View {
        GeometryReader { geo in
            let hasCats = showCategories && categories.count > 1
            let dividerW: CGFloat = hasCats ? 1 : 0
            let usableW = max(geo.size.width - dividerW, 1)
            let minStageW = min(500, usableW * 0.65)
            let maxCatW = max(190, min(285, usableW - minStageW))
            let resolvedCatW: CGFloat = hasCats ? min(max(categoryPaneWidth, 190), maxCatW) : 0
            let resolvedStageW = max(1, usableW - resolvedCatW)

            HStack(spacing: 0) {
                if hasCats {
                    categoriesPane
                        .frame(width: resolvedCatW, height: geo.size.height)
                        .clipped()

                    PrecisionVerticalSplitDivider(
                        onDragDelta: { delta in
                            categoryPaneWidth = min(max(categoryPaneWidth + delta, 190), maxCatW)
                        },
                        onDoubleClick: {
                            prismAnimate(reduceMotion, .easeInOut(duration: 0.16)) {
                                categoryPaneWidth = 226
                            }
                        }
                    )
                }

                VStack(spacing: 0) {
                    controlsBar

                    Rectangle()
                        .fill(Color.white.opacity(0.08))
                        .frame(height: 1)

                    let itemsSnapshot = displayedItems
                    if isLoading && items.isEmpty {
                        VStack(spacing: 10) {
                            ProgressView()
                                .tint(.white)
                            Text("Loading \(kind.displayName.lowercased())...")
                                .font(.callout)
                                .foregroundStyle(.white.opacity(0.65))
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    } else if itemsSnapshot.isEmpty {
                        ContentUnavailableView {
                            Label(
                                quickFilter == .all ? "No \(kind.displayName) Found" : "No \(quickFilter.title) Matches",
                                systemImage: kind == .series ? "play.square.stack" : "film"
                            )
                        } description: {
                            if quickFilter != .all {
                                Text("No loaded titles in \"\(selectedCategoryTitle)\" matched the \(quickFilter.title) filter.")
                            } else {
                                Text(app.debouncedRemoteSearchText.isEmpty ? "Select another category or refresh your portal." : "No titles matched \"\(app.debouncedRemoteSearchText)\".")
                            }
                        } actions: {
                            if quickFilter != .all {
                                Button("Show All Titles") {
                                    quickFilter = .all
                                }
                                .buttonStyle(.borderedProminent)
                            }
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    } else {
                        let colCount = max(2, Int((resolvedStageW - 40 + 18) / (172 + 18)))
                        let gridColumns = Array(repeating: GridItem(.flexible(), spacing: 18), count: colCount)
                        let prefetchTriggerIDs: Set<String> = hasMore
                            ? Set(itemsSnapshot.suffix(12).map(\.id))
                            : []

                        ScrollView {
                            VStack(alignment: .leading, spacing: 22) {
                                if let spotlight = featuredSpotlightItem {
                                    spotlightBanner(for: spotlight)
                                }

                                LazyVGrid(columns: gridColumns, spacing: 22) {
                                    ForEach(itemsSnapshot) { item in
                                        let isFav = app.isFavorite(kind: item.sourceKind, itemID: item.id)
                                        let inWatchlist = app.isInWatchlist(kind: item.sourceKind, itemID: item.id)
                                        let watched = app.isWatched(kind: item.sourceKind, itemID: item.id)
                                        VODPosterCard(
                                            title: item.name,
                                            year: item.year,
                                            rating: item.effectiveRating,
                                            qualityBadge: Self.inferredQualityBadge(for: item),
                                            posterURL: item.posterURL,
                                            isSeries: item.actsAsSeries,
                                            isFavorite: isFav,
                                            isInWatchlist: inWatchlist,
                                            isWatched: watched,
                                            progress: app.savedProgress(kind: item.sourceKind, itemID: item.id)?.progressFraction
                                        ) {
                                            app.selectedVODForDetail = item
                                        } onToggleFavorite: {
                                            app.toggleFavorite(vod: item)
                                        } onToggleWatchlist: {
                                            app.toggleWatchlist(vod: item)
                                        } onToggleWatched: {
                                            app.setWatched(vod: item, watched: !watched)
                                        } onCopyDeepLink: {
                                            let link: PrismDeepLink = item.actsAsSeries
                                                ? .series(id: item.id, title: item.name, portalHint: app.activePortalID?.uuidString)
                                                : .movie(id: item.id, title: item.name, portalHint: app.activePortalID?.uuidString)
                                            app.copyDeepLink(link)
                                        }
                                        .onAppear {
                                            if hasMore && !isLoadingMore && prefetchTriggerIDs.contains(item.id) {
                                                Task {
                                                    if kind == .series {
                                                        await app.loadSeries(reset: false)
                                                    } else {
                                                        await app.loadVOD(reset: false)
                                                    }
                                                }
                                            }
                                        }
                                    }
                                }
                            }
                            .padding(20)

                            if isLoadingMore {
                                ProgressView()
                                    .tint(.white)
                                    .padding(.bottom, 22)
                            }
                        }
                        .scrollEdgeEffectStyle(.soft, for: .top)
                    }
                }
                .frame(width: resolvedStageW, height: geo.size.height)
                .background(Color(red: 0.04, green: 0.05, blue: 0.08))
                .clipped()
            }
        }
        .background(Color(red: 0.04, green: 0.05, blue: 0.08))
        .environment(\.colorScheme, .dark)
        .task(id: "\(kind.rawValue)-\(selectedCategoryID)-\(app.debouncedRemoteSearchText)-\(kind == .series ? app.seriesSortOrder.rawValue : app.vodSortOrder.rawValue)-\(app.usesVODBackedSeries)") {
            if kind == .series {
                await app.loadSeries(reset: true)
            } else {
                await app.loadVOD(reset: true)
            }
        }
    }

    private func spotlightBanner(for item: StalkerVODItem) -> some View {
        let isFav = app.isFavorite(kind: item.sourceKind, itemID: item.id)
        let saved = app.savedProgress(kind: item.sourceKind, itemID: item.id)
        let badge = Self.inferredQualityBadge(for: item)

        return ZStack(alignment: .leading) {
            CachedArtworkView(
                urlString: item.backdropURL ?? item.posterURL,
                fallbackText: item.name,
                fallbackSymbol: item.actsAsSeries ? "play.square.stack" : "film",
                contentMode: .fill,
                maxPixelSize: 320
            )
            .frame(height: 248)
            .frame(maxWidth: .infinity)
            .clipped()
            .overlay {
                LinearGradient(
                    stops: [
                        .init(color: Color(red: 0.05, green: 0.06, blue: 0.10).opacity(0.96), location: 0.0),
                        .init(color: Color(red: 0.05, green: 0.06, blue: 0.10).opacity(0.86), location: 0.56),
                        .init(color: Color(red: 0.05, green: 0.06, blue: 0.10).opacity(0.48), location: 1.0),
                    ],
                    startPoint: .leading,
                    endPoint: .trailing
                )
            }

            HStack(spacing: 20) {
                CachedArtworkView(
                    urlString: item.posterURL,
                    fallbackText: item.name,
                    fallbackSymbol: item.actsAsSeries ? "play.square.stack" : "film",
                    contentMode: .fill,
                    maxPixelSize: 300
                )
                .frame(width: 132, height: 196)
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(Color.white.opacity(0.18), lineWidth: 1)
                }

                VStack(alignment: .leading, spacing: 9) {
                    HStack(spacing: 7) {
                        Text(item.actsAsSeries ? "SPOTLIGHT SERIES" : "SPOTLIGHT MOVIE")
                            .font(.system(size: 9.5, weight: .heavy, design: .rounded))
                            .tracking(0.8)
                            .foregroundStyle(.cyan)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(Color.cyan.opacity(0.18), in: .capsule)

                        if let badge {
                            Text(badge)
                                .font(.system(size: 9.5, weight: .bold))
                                .foregroundStyle(.white)
                                .padding(.horizontal, 7)
                                .padding(.vertical, 3)
                                .background(Color.white.opacity(0.16), in: .capsule)
                        }

                        if let year = item.year?.nilIfBlank {
                            Text(year)
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.white.opacity(0.75))
                        }

                        if let rating = item.effectiveRating?.nilIfBlank {
                            Label(rating, systemImage: "star.fill")
                                .font(.caption.monospacedDigit().weight(.bold))
                                .foregroundStyle(.yellow)
                        }
                    }

                    Text(item.name)
                        .font(.system(size: 24, weight: .bold, design: .rounded))
                        .foregroundStyle(.white)
                        .lineLimit(2)

                    if let desc = item.description.nilIfBlank {
                        Text(desc)
                            .font(.callout)
                            .foregroundStyle(.white.opacity(0.72))
                            .lineLimit(2)
                            .frame(maxWidth: 560, alignment: .leading)
                    } else if let genres = item.genres?.nilIfBlank {
                        Text(genres)
                            .font(.callout)
                            .foregroundStyle(.white.opacity(0.68))
                            .lineLimit(1)
                    }

                    HStack(spacing: 10) {
                        if !item.actsAsSeries {
                            Button {
                                if let saved, !saved.isCompleted, saved.positionSeconds > 10 {
                                    app.playMovie(item, resumeFrom: saved.positionSeconds)
                                } else {
                                    app.playMovie(item)
                                }
                            } label: {
                                Label(
                                    (saved != nil && !(saved?.isCompleted ?? true) && (saved?.positionSeconds ?? 0) > 10)
                                        ? "Resume"
                                        : "Play Now",
                                    systemImage: "play.fill"
                                )
                                .font(.callout.weight(.semibold))
                            }
                            .prismGlassButton(prominent: true)
                        }

                        Button {
                            app.selectedVODForDetail = item
                        } label: {
                            Label(item.actsAsSeries ? "Browse Episodes" : "Details", systemImage: item.actsAsSeries ? "play.square.stack" : "info.circle")
                                .font(.callout.weight(.medium))
                        }
                        .prismGlassButton(prominent: item.actsAsSeries)

                        Button {
                            app.toggleWatchlist(vod: item)
                        } label: {
                            let inList = app.isInWatchlist(kind: item.sourceKind, itemID: item.id)
                            Image(systemName: inList ? "bookmark.fill" : "bookmark")
                                .foregroundStyle(inList ? .cyan : .white)
                        }
                        .prismGlassButton()
                        .accessibilityLabel("My List")
                        .help(app.isInWatchlist(kind: item.sourceKind, itemID: item.id) ? "Remove from My List" : "Add to My List")

                        Button {
                            app.toggleFavorite(vod: item)
                        } label: {
                            Image(systemName: isFav ? "heart.fill" : "heart")
                                .foregroundStyle(isFav ? .pink : .white)
                        }
                        .prismGlassButton()
                        .accessibilityLabel(isFav ? "Remove from Favorites" : "Add to Favorites")
                        .help(isFav ? "Remove from Favorites" : "Add to Favorites")
                    }
                    .padding(.top, 4)
                }

                Spacer(minLength: 10)
            }
            .padding(.horizontal, 22)
            .padding(.vertical, 22)
        }
        .frame(height: 248)
        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .strokeBorder(Color.white.opacity(0.12), lineWidth: 1)
        }
    }

    private var categoriesPane: some View {
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .font(.caption)
                    .foregroundStyle(.white.opacity(0.48))
                TextField("Filter categories...", text: $categoryFilter)
                    .textFieldStyle(.plain)
                    .font(.callout)
                    .foregroundStyle(.white)
                if !categoryFilter.isEmpty {
                    Button("Clear", systemImage: "xmark.circle.fill") {
                        categoryFilter = ""
                    }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.plain)
                    .foregroundStyle(.white.opacity(0.55))
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(Color.white.opacity(0.07))
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)

            Rectangle()
                .fill(Color.white.opacity(0.08))
                .frame(height: 1)

            List {
                ForEach(filteredCategories) { cat in
                    let selected = selectedCategoryID == cat.id
                    let pinned = app.isCategoryPinned(cat.id)
                    let hidden = app.isCategoryHidden(cat.id)
                    Button {
                        if kind == .series {
                            app.selectedSeriesCategoryID = cat.id
                        } else {
                            app.selectedVODCategoryID = cat.id
                        }
                    } label: {
                        HStack(spacing: 7) {
                            if pinned {
                                Image(systemName: "pin.fill")
                                    .font(.caption2)
                                    .foregroundStyle(Color.accentColor)
                            } else if hidden {
                                Image(systemName: "eye.slash")
                                    .font(.caption2)
                                    .foregroundStyle(.white.opacity(0.4))
                            }
                            Text(cat.title)
                                .font(.callout.weight(selected ? .semibold : .regular))
                                .foregroundStyle(selected ? .white : (hidden ? .white.opacity(0.45) : .white.opacity(0.82)))
                                .lineLimit(1)
                            Spacer(minLength: 4)
                        }
                        .padding(.vertical, 6)
                        .padding(.horizontal, 8)
                        .background {
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .fill(selected ? Color.accentColor.opacity(0.28) : Color.clear)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .listRowInsets(EdgeInsets(top: 1, leading: 7, bottom: 1, trailing: 7))
                    .listRowSeparator(.hidden)
                    .listRowBackground(Color.clear)
                    .contextMenu {
                        if !cat.isAllCategory {
                            Button(pinned ? "Unpin Group" : "Pin Group to Top", systemImage: pinned ? "pin.slash" : "pin") {
                                app.togglePinCategory(cat.id)
                            }
                            Button(hidden ? "Unhide Group" : "Hide Group", systemImage: hidden ? "eye" : "eye.slash") {
                                app.toggleHideCategory(cat.id)
                            }
                        }
                    }
                }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .scrollEdgeEffectStyle(.soft, for: .top)
            .environment(\.defaultMinListRowHeight, 1)

            if !app.activeCuration.hiddenCategoryIDs.isEmpty {
                Rectangle()
                    .fill(Color.white.opacity(0.08))
                    .frame(height: 1)
                HStack(spacing: 6) {
                    Toggle("Show Hidden", isOn: $showHiddenGroups)
                        .toggleStyle(.checkbox)
                        .font(.caption)
                    Spacer()
                    Button("Reset") {
                        app.unhideAllForActivePortal()
                        showHiddenGroups = false
                    }
                    .buttonStyle(.link)
                    .font(.caption)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
            }
        }
        .background(Color(red: 0.055, green: 0.065, blue: 0.10))
    }

    private var controlsBar: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                if categories.count > 1 {
                    Button {
                        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.16)) {
                            showCategories.toggle()
                        }
                    } label: {
                        Image(systemName: "sidebar.left")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(showCategories ? Color.accentColor : .white.opacity(0.72))
                            .frame(width: 28, height: 26)
                            .background(
                                Color.white.opacity(showCategories ? 0.14 : 0.06),
                                in: .rect(cornerRadius: 7, style: .continuous)
                            )
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(showCategories ? "Hide Categories" : "Show Categories")
                    .help(showCategories ? "Hide Categories" : "Show Categories")
                }

                Text(selectedCategoryTitle)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                    .truncationMode(.tail)

                if kind == .series && app.usesVODBackedSeries {
                    Text("VOD Shows")
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(.white.opacity(0.72))
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(Color.white.opacity(0.10), in: .capsule)
                        .fixedSize(horizontal: true, vertical: false)
                }

                ViewThatFits(in: .horizontal) {
                    // Candidate 1 (wide): full filter pills
                    HStack(spacing: 5) {
                        ForEach(VODQuickFilterKind.allCases) { chip in
                            vodFilterChip(chip, compact: false)
                        }
                    }

                    // Candidate 2 (medium): compact filter pills
                    HStack(spacing: 4) {
                        ForEach(VODQuickFilterKind.allCases) { chip in
                            vodFilterChip(chip, compact: true)
                        }
                    }

                    // Candidate 3 (narrow): single dropdown Menu pill
                    Menu {
                        ForEach(VODQuickFilterKind.allCases) { chip in
                            Button {
                                quickFilter = chip
                            } label: {
                                if quickFilter == chip {
                                    Label(chip.title, systemImage: "checkmark")
                                } else if let icon = chip.icon {
                                    Label(chip.title, systemImage: icon)
                                } else {
                                    Text(chip.title)
                                }
                            }
                        }
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: quickFilter.icon ?? "line.3.horizontal.decrease.circle")
                                .font(.system(size: 10, weight: .bold))
                            Text(quickFilter == .all ? "Filter" : quickFilter.title)
                                .font(.system(size: 11, weight: .semibold))
                                .lineLimit(1)
                            Image(systemName: "chevron.down")
                                .font(.system(size: 8.5, weight: .bold))
                                .foregroundStyle(.white.opacity(0.6))
                        }
                        .foregroundStyle(quickFilter == .all ? .white.opacity(0.82) : .white)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 4.5)
                        .background(
                            quickFilter == .all ? Color.white.opacity(0.08) : Color.accentColor,
                            in: .capsule
                        )
                    }
                    .menuStyle(.button)
                    .buttonStyle(.borderless)
                    .fixedSize()
                }

                Spacer(minLength: 4)

                if !displayedItems.isEmpty {
                    Text("\(displayedItems.count)\(hasMore && quickFilter == .all ? "+" : "") titles")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.white.opacity(0.55))
                        .fixedSize(horizontal: true, vertical: false)
                }

                Menu {
                    ForEach(VODClientSort.allCases) { order in
                        Button {
                            clientSort = order
                        } label: {
                            if clientSort == order {
                                Label(order.title, systemImage: "checkmark")
                            } else {
                                Text(order.title)
                            }
                        }
                    }
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "arrow.up.arrow.down")
                            .font(.system(size: 10, weight: .bold))
                        if clientSort != .portalDefault {
                            Text(clientSort.title)
                                .font(.system(size: 11, weight: .semibold))
                                .lineLimit(1)
                        }
                    }
                    .foregroundStyle(clientSort == .portalDefault ? .white.opacity(0.76) : .white)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4.5)
                    .background(
                        clientSort == .portalDefault ? Color.white.opacity(0.08) : Color.cyan.opacity(0.38),
                        in: .capsule
                    )
                }
                .menuStyle(.button)
                .buttonStyle(.borderless)
                .menuIndicator(.hidden)
                .fixedSize()
                .accessibilityLabel("Client Sort Order")
                .help("Sort loaded titles (\(clientSort.title))")

                Picker("Sort", selection: $app[sortOrderFor: kind]) {
                    ForEach(StalkerSortOrder.allCases, id: \.self) { order in
                        Text(order.displayName).tag(order)
                    }
                }
                .labelsHidden()
                .frame(width: 138)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 9)
            .background(Color(red: 0.06, green: 0.07, blue: 0.11))
        }
    }

    private func vodFilterChip(_ chip: VODQuickFilterKind, compact: Bool) -> some View {
        let active = quickFilter == chip
        return Button {
            quickFilter = chip
        } label: {
            HStack(spacing: 4) {
                if let icon = chip.icon {
                    Image(systemName: icon)
                        .font(.system(size: 9.5, weight: .bold))
                }
                Text(compact ? chip.compactTitle : chip.title)
                    .font(.system(size: 11, weight: active ? .semibold : .medium))
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
            }
            .foregroundStyle(active ? .white : .white.opacity(0.72))
            .padding(.horizontal, compact ? 7.5 : 9)
            .padding(.vertical, 4.5)
            .background(
                active ? Color.accentColor : Color.white.opacity(0.08),
                in: .capsule
            )
        }
        .buttonStyle(.plain)
        .fixedSize(horizontal: true, vertical: false)
    }
}

private struct VODPosterCard: View {
    let title: String
    let year: String?
    let rating: String?
    let qualityBadge: String?
    let posterURL: String?
    let isSeries: Bool
    let isFavorite: Bool
    let isInWatchlist: Bool
    let isWatched: Bool
    let progress: Double?
    let onOpen: () -> Void
    let onToggleFavorite: () -> Void
    let onToggleWatchlist: () -> Void
    let onToggleWatched: () -> Void
    let onCopyDeepLink: () -> Void

    @State private var isHovered: Bool = false

    var body: some View {
        Button(action: onOpen) {
            VStack(alignment: .leading, spacing: 8) {
                ZStack {
                    CachedArtworkView(
                        urlString: posterURL,
                        fallbackText: title,
                        fallbackSymbol: isSeries ? "play.square.stack" : "film",
                        contentMode: .fill,
                        maxPixelSize: 360
                    )
                    .frame(height: 242)
                    .frame(maxWidth: .infinity)
                    .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .overlay {
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .strokeBorder(
                                isHovered ? Color.accentColor.opacity(0.85) : Color.white.opacity(0.11),
                                lineWidth: isHovered ? 1.6 : 0.9
                            )
                    }

                    VStack {
                        HStack(alignment: .top, spacing: 5) {
                            if let qualityBadge {
                                Text(qualityBadge)
                                    .font(.system(size: 8.5, weight: .heavy))
                                    .foregroundStyle(.cyan)
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2.5)
                                    .background(Color.black.opacity(0.76), in: .capsule)
                            }
                            Spacer(minLength: 4)
                            HStack(spacing: 4) {
                                if let rating {
                                    Label(rating, systemImage: "star.fill")
                                        .font(.caption2.monospacedDigit().weight(.bold))
                                        .foregroundStyle(.yellow)
                                        .padding(.horizontal, 6.5)
                                        .padding(.vertical, 3)
                                        .background(Color.black.opacity(0.74), in: .capsule)
                                }
                                if isWatched {
                                    Image(systemName: "checkmark.circle.fill")
                                        .font(.caption2)
                                        .foregroundStyle(.green)
                                        .padding(5)
                                        .background(Color.black.opacity(0.74), in: .circle)
                                }
                                if isInWatchlist {
                                    Image(systemName: "bookmark.fill")
                                        .font(.caption2)
                                        .foregroundStyle(.cyan)
                                        .padding(5)
                                        .background(Color.black.opacity(0.74), in: .circle)
                                }
                                if isFavorite {
                                    Image(systemName: "heart.fill")
                                        .font(.caption2)
                                        .foregroundStyle(.pink)
                                        .padding(5)
                                        .background(Color.black.opacity(0.74), in: .circle)
                                }
                            }
                        }
                        .padding(8)

                        Spacer()

                        if let progress, progress > 0.02 && progress < 0.94 {
                            let frac = max(0.02, min(1, progress))
                            ZStack(alignment: .leading) {
                                Capsule()
                                    .fill(Color.black.opacity(0.55))
                                Capsule()
                                    .fill(Color.accentColor)
                                    .scaleEffect(x: frac, y: 1, anchor: .leading)
                            }
                            .frame(height: 3)
                            .clipShape(Capsule())
                            .padding(.horizontal, 8)
                            .padding(.bottom, 7)
                        }
                    }
                }

                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                    HStack(spacing: 6) {
                        if let year {
                            Text(year)
                                .font(.caption)
                                .foregroundStyle(.white.opacity(0.58))
                        }
                        if isSeries {
                            Text("Series")
                                .font(.caption2.weight(.medium))
                                .foregroundStyle(.white.opacity(0.72))
                                .padding(.horizontal, 6)
                                .padding(.vertical, 1)
                                .background(Color.white.opacity(0.10), in: .capsule)
                        }
                    }
                }
            }
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .contextMenu {
            Button("Open Details", systemImage: "info.circle", action: onOpen)
            Button(
                isInWatchlist ? "Remove from My List" : "Add to My List",
                systemImage: isInWatchlist ? "bookmark.slash" : "bookmark",
                action: onToggleWatchlist
            )
            Button(
                isWatched ? "Mark Unwatched" : "Mark Watched",
                systemImage: isWatched ? "eye.slash" : "checkmark.circle",
                action: onToggleWatched
            )
            Button(
                isFavorite ? "Remove from Favorites" : "Add to Favorites",
                systemImage: isFavorite ? "star.slash" : "star",
                action: onToggleFavorite
            )
            Divider()
            Button("Copy Deep Link", systemImage: "link", action: onCopyDeepLink)
        }
    }
}
