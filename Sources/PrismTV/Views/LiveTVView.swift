import StalkerKit
import SwiftUI

struct LiveTVView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Bindable var app: AppModel

    @State private var categoriesOverride: Bool? = nil
    @State private var showChannelList: Bool = true
    @State private var deckMode: LiveBroadcastDeckMode = .compact
    @State private var categoriesWidth: CGFloat = 204
    @State private var channelListWidth: CGFloat = 336
    @State private var categoryFilter: String = ""
    @State private var showHiddenGroups: Bool = false
    @State private var showCreateBouquetAlert: Bool = false
    @State private var newBouquetName: String = ""
    @State private var pendingBouquetChannelID: String? = nil
    @State private var renamingBouquet: CustomBouquet? = nil
    @State private var showRenameBouquetAlert: Bool = false
    @State private var renameBouquetText: String = ""
    @State private var renamingChannel: StalkerChannel? = nil
    @State private var showRenameChannelAlert: Bool = false
    @State private var renameChannelText: String = ""
    @State private var lastDirectClickedChannelID: String? = nil
    @State private var jumpToPlayingTrigger: Int = 0
    @State private var scrollToPlayingTask: Task<Void, Never>? = nil

    private static let categoriesSurface = Color(red: 0.043, green: 0.050, blue: 0.072)
    private static let channelsSurface = Color(red: 0.059, green: 0.069, blue: 0.094)
    private static let headerBarSurface = Color(red: 0.049, green: 0.057, blue: 0.080)

    private var activeChannelID: String? {
        if case .channel(let ch) = app.player.currentItem { return ch.id }
        return nil
    }

    private var activeScrollTargetID: String? {
        guard let activeID = activeChannelID else { return nil }
        let activeBouquetID = app.selectedBouquetID()
        let canReorderBouquet = activeBouquetID != nil
            && app.liveChannelSort == .channelNumber
            && app.debouncedSearchText.isEmpty
        if !canReorderBouquet && app.preferences.groupChannelVariants {
            if let grp = app.groupedFilteredLiveChannels.first(where: { $0.variants.contains(where: { $0.channel.id == activeID }) }) {
                return grp.id
            }
            return nil
        }
        return app.filteredLiveChannels.contains(where: { $0.id == activeID }) ? activeID : nil
    }

    private var favoriteLiveCount: Int {
        app.favorites.filter { $0.portalID == app.activePortalID && $0.kind == .liveTV }.count
    }

    private var filteredCategories: [StalkerCategory] {
        let base = app.curatedCategories(
            from: app.liveCategories.filter { !$0.isAllCategory },
            includeHidden: showHiddenGroups
        )
        let query = categoryFilter.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return base }
        return base.filter { $0.title.localizedCaseInsensitiveContains(query) }
    }

    private var activeCategoryTitle: String {
        if app.selectedLiveCategoryID == "*" { return "All Channels" }
        if app.selectedLiveCategoryID == "__favorites__" { return "Favorites" }
        if let bouquetID = app.selectedBouquetID(),
           let bouquet = app.activeBouquets.first(where: { $0.id == bouquetID }) {
            return bouquet.name
        }
        return app.liveCategories.first(where: { $0.id == app.selectedLiveCategoryID })?.title ?? "Channels"
    }

    private var shortSortLabel: String {
        switch app.liveChannelSort {
        case .channelNumber: return "Order"
        case .bestQuality: return "Quality"
        case .lowestLatency: return "Latency"
        case .alphabetical: return "A-Z"
        }
    }

    var body: some View {
        GeometryReader { geo in
            let totalW = max(geo.size.width, 1)
            let effectiveShowCategories = showChannelList && (categoriesOverride ?? (totalW >= 1020))
            let dividerCount: CGFloat = (showChannelList ? 1 : 0) + (effectiveShowCategories ? 1 : 0)
            let usableW = max(totalW - dividerCount, 1)
            let minStageW = min(400, usableW * 0.45)

            let widths: (cat: CGFloat, chan: CGFloat, stage: CGFloat) = {
                guard showChannelList else { return (0, 0, usableW) }
                if effectiveShowCategories {
                    let maxLeftTotal = max(390, usableW - minStageW)
                    let desiredCat = min(max(categoriesWidth, 174), 255)
                    let desiredChan = min(max(channelListWidth, 268), 450)
                    if desiredCat + desiredChan <= maxLeftTotal {
                        let stage = max(1, usableW - desiredCat - desiredChan)
                        return (desiredCat, desiredChan, stage)
                    } else {
                        let scale = maxLeftTotal / max(desiredCat + desiredChan, 1)
                        let cat = max(158, (desiredCat * scale).rounded(.down))
                        let chan = max(232, (maxLeftTotal - cat).rounded(.down))
                        let stage = max(1, usableW - cat - chan)
                        return (cat, chan, stage)
                    }
                } else {
                    let maxChan = max(256, usableW - minStageW)
                    let chan = min(max(channelListWidth, 268), min(450, maxChan))
                    let stage = max(1, usableW - chan)
                    return (0, chan, stage)
                }
            }()

            HStack(spacing: 0) {
                if effectiveShowCategories {
                    categoriesPane
                        .frame(width: widths.cat, height: geo.size.height)
                        .clipped()

                    PrecisionVerticalSplitDivider(
                        onDragDelta: { delta in
                            categoriesWidth = min(max(categoriesWidth + delta, 174), 260)
                        },
                        onDoubleClick: {
                            prismAnimate(reduceMotion, .easeInOut(duration: 0.16)) {
                                categoriesWidth = 204
                            }
                        }
                    )
                }

                if showChannelList {
                    channelListPane(categoriesVisible: effectiveShowCategories)
                        .frame(width: widths.chan, height: geo.size.height)
                        .clipped()

                    PrecisionVerticalSplitDivider(
                        onDragDelta: { delta in
                            let maxChan = max(268, usableW - widths.cat - minStageW)
                            channelListWidth = min(max(channelListWidth + delta, 268), min(450, maxChan))
                        },
                        onDoubleClick: {
                            prismAnimate(reduceMotion, .easeInOut(duration: 0.16)) {
                                channelListWidth = 336
                            }
                        }
                    )
                }

                stagePane
                    .frame(width: widths.stage, height: geo.size.height)
                    .clipped()
            }
            .frame(width: totalW, height: geo.size.height, alignment: .leading)
        }
        .background(Color.black)
        .environment(\.colorScheme, .dark)
        .alert("New Channel Bouquet", isPresented: $showCreateBouquetAlert) {
            TextField("Bouquet Name (e.g. Cricket 4K)", text: $newBouquetName)
            Button("Create") {
                if let created = app.createBouquet(name: newBouquetName, initialChannelID: pendingBouquetChannelID) {
                    if pendingBouquetChannelID == nil {
                        app.selectedLiveCategoryID = AppModel.bouquetCategoryID(created.id)
                    }
                }
                newBouquetName = ""
                pendingBouquetChannelID = nil
            }
            Button("Cancel", role: .cancel) {
                newBouquetName = ""
                pendingBouquetChannelID = nil
            }
        } message: {
            Text("Create a custom channel group that you can reorder by dragging.")
        }
        .alert(
            "Rename Bouquet",
            isPresented: $showRenameBouquetAlert
        ) {
            TextField("Bouquet Name", text: $renameBouquetText)
            Button("Save") {
                if let bq = renamingBouquet {
                    app.renameBouquet(id: bq.id, newName: renameBouquetText)
                }
                renamingBouquet = nil
                showRenameBouquetAlert = false
            }
            Button("Cancel", role: .cancel) {
                renamingBouquet = nil
                showRenameBouquetAlert = false
            }
        }
        .alert(
            "Rename Channel",
            isPresented: $showRenameChannelAlert
        ) {
            TextField("Display Name (leave blank to reset)", text: $renameChannelText)
            Button("Save") {
                if let ch = renamingChannel {
                    app.setCustomChannelName(channelID: ch.id, name: renameChannelText)
                }
                renamingChannel = nil
                showRenameChannelAlert = false
            }
            if let ch = renamingChannel, app.displayName(for: ch) != ch.name {
                Button("Reset to Original") {
                    app.setCustomChannelName(channelID: ch.id, name: nil)
                    renamingChannel = nil
                    showRenameChannelAlert = false
                }
            }
            Button("Cancel", role: .cancel) {
                renamingChannel = nil
                showRenameChannelAlert = false
            }
        } message: {
            if let ch = renamingChannel {
                Text("Original provider name: \(ch.name)")
            }
        }
    }

    // MARK: - Unified Dark Slate Categories Rail

    private var categoriesPane: some View {
        VStack(spacing: 0) {
            HStack(spacing: 7) {
                Image(systemName: "magnifyingglass")
                    .font(.caption)
                    .foregroundStyle(.white.opacity(0.48))
                TextField("Filter groups...", text: $categoryFilter)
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
            .padding(.vertical, 7.5)
            .background {
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(Color.white.opacity(0.065))
            }
            .overlay {
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .strokeBorder(Color.white.opacity(0.08), lineWidth: 0.75)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 9)

            Divider().overlay { Color.white.opacity(0.07) }

            ScrollView(.vertical) {
                LazyVStack(alignment: .leading, spacing: 3) {
                    categoryRow(
                        id: "*",
                        title: "All Channels",
                        icon: "tv",
                        count: app.allLiveChannels.count
                    )
                    categoryRow(
                        id: "__favorites__",
                        title: "Favorites",
                        icon: "star.fill",
                        count: favoriteLiveCount
                    )

                    categorySectionHeader("MY BOUQUETS")
                        .padding(.top, 10)

                    ForEach(app.activeBouquets) { bouquet in
                        categoryRow(
                            id: AppModel.bouquetCategoryID(bouquet.id),
                            title: bouquet.name,
                            icon: bouquet.icon,
                            count: bouquet.channelIDs.count
                        )
                        .contextMenu {
                            Button("Rename Bouquet...", systemImage: "pencil") {
                                renameBouquetText = bouquet.name
                                renamingBouquet = bouquet
                                showRenameBouquetAlert = true
                            }
                            if !bouquet.channelIDs.isEmpty {
                                Button("Open First 4 in Multi-View", systemImage: "rectangle.split.2x2") {
                                    let lookup = Dictionary(uniqueKeysWithValues: app.allLiveChannels.map { ($0.id, $0) })
                                    let channels = bouquet.channelIDs.compactMap { lookup[$0] }.prefix(4)
                                    if !channels.isEmpty {
                                        app.multiView.stopAll()
                                        app.multiView.layout = channels.count <= 2 ? .twoUp : .quad2x2
                                        for (idx, ch) in channels.enumerated() {
                                            app.assignToMultiView(channel: ch, slotIndex: idx, switchToSection: idx == 0)
                                        }
                                    }
                                }
                            }
                            Divider()
                            Button("Delete Bouquet", systemImage: "trash", role: .destructive) {
                                app.deleteBouquet(id: bouquet.id)
                            }
                        }
                    }

                    Button {
                        pendingBouquetChannelID = nil
                        newBouquetName = ""
                        showCreateBouquetAlert = true
                    } label: {
                        Label("New Bouquet...", systemImage: "plus.circle")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(.cyan.opacity(0.92))
                            .padding(.vertical, 5)
                            .padding(.horizontal, 8)
                    }
                    .buttonStyle(.plain)

                    if !filteredCategories.isEmpty {
                        categorySectionHeader("GROUPS (\(filteredCategories.count))")
                            .padding(.top, 10)

                        ForEach(filteredCategories) { cat in
                            let pinned = app.isCategoryPinned(cat.id)
                            let hidden = app.isCategoryHidden(cat.id)
                            categoryRow(
                                id: cat.id,
                                title: cat.title,
                                icon: pinned ? "pin.fill" : (hidden ? "eye.slash" : nil),
                                count: app.channelsByCategory[cat.id]?.count ?? 0,
                                dimmed: hidden
                            )
                            .contextMenu {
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
                .padding(.horizontal, 8)
                .padding(.vertical, 8)
            }
            .scrollIndicators(.hidden)

            if !app.activeCuration.hiddenCategoryIDs.isEmpty || !app.activeCuration.hiddenChannelIDs.isEmpty {
                Divider().overlay { Color.white.opacity(0.07) }
                HStack(spacing: 6) {
                    Toggle("Show Hidden", isOn: $showHiddenGroups)
                        .toggleStyle(.checkbox)
                        .font(.caption)
                    Spacer()
                    Button("Reset") {
                        app.unhideAllForActivePortal()
                        showHiddenGroups = false
                    }
                    .buttonStyle(.plain)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.cyan)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
            }
        }
        .background(Self.categoriesSurface)
    }

    private func categorySectionHeader(_ title: String) -> some View {
        Text(title)
            .font(.system(size: 9.5, weight: .bold, design: .rounded))
            .tracking(0.8)
            .foregroundStyle(.white.opacity(0.4))
            .padding(.horizontal, 8)
            .padding(.bottom, 3)
    }

    private func categoryRow(id: String, title: String, icon: String?, count: Int, dimmed: Bool = false) -> some View {
        let selected = app.selectedLiveCategoryID == id
        return Button {
            app.selectedLiveCategoryID = id
        } label: {
            HStack(spacing: 7) {
                if let icon {
                    Image(systemName: icon)
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(selected ? .cyan : .white.opacity(0.48))
                        .frame(width: 14)
                }
                Text(title)
                    .font(.system(size: 12.5, weight: selected ? .semibold : .regular))
                    .foregroundStyle(selected ? .white : (dimmed ? .white.opacity(0.42) : .white.opacity(0.82)))
                    .lineLimit(1)
                    .truncationMode(.tail)
                Spacer(minLength: 4)
                if count > 0 {
                    Text("\(count)")
                        .font(.system(size: 10, weight: .medium, design: .monospaced))
                        .foregroundStyle(selected ? .cyan : .white.opacity(0.44))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1.5)
                        .background {
                            Capsule().fill(selected ? Color.cyan.opacity(0.18) : Color.white.opacity(0.05))
                        }
                }
            }
            .padding(.vertical, 6)
            .padding(.horizontal, 8)
            .background {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(selected ? Color.accentColor.opacity(0.24) : Color.clear)
            }
            .overlay {
                if selected {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(Color.accentColor.opacity(0.45), lineWidth: 0.75)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    // MARK: - Modern Zero-Truncation Channel Selector Pane

    private func channelListPane(categoriesVisible: Bool) -> some View {
        VStack(spacing: 0) {
            // Row A: Category Quick-Switcher, Count, Sort & Stage Focus
            HStack(spacing: 6) {
                Button(
                    categoriesVisible ? "Hide Groups" : "Show Groups",
                    systemImage: "sidebar.left"
                ) {
                    prismAnimate(reduceMotion, .easeInOut(duration: 0.16)) {
                        categoriesOverride = !categoriesVisible
                    }
                }
                .labelStyle(.iconOnly)
                .buttonStyle(.plain)
                .foregroundStyle(categoriesVisible ? .cyan : .white.opacity(0.66))
                .frame(width: 26, height: 26)
                .background {
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(categoriesVisible ? Color.cyan.opacity(0.16) : Color.white.opacity(0.06))
                }
                .help(categoriesVisible ? "Hide Groups Rail" : "Show Groups Rail")

                Menu {
                    categoryMenuItems
                } label: {
                    Text("\(activeCategoryTitle) \(Text(Image(systemName: "chevron.down")).font(.system(size: 9, weight: .bold)).foregroundStyle(.white.opacity(0.5)))")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.white)
                }
                .lineLimit(1)
                .truncationMode(.tail)
                .menuStyle(.button)
                .buttonStyle(.borderless)
                .menuIndicator(.hidden)
                .fixedSize(horizontal: false, vertical: true)
                .help("Switch Channel Group or Bouquet")

                Spacer(minLength: 4)

                if activeScrollTargetID != nil {
                    Button("Jump to Playing Channel", systemImage: "location.fill") {
                        jumpToPlayingTrigger &+= 1
                    }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.plain)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.cyan)
                    .frame(width: 24, height: 24)
                    .background {
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(Color.cyan.opacity(0.16))
                    }
                    .help("Scroll to Currently Playing Channel")
                }

                Text("\(app.filteredLiveChannels.count)")
                    .font(.caption2.monospacedDigit().weight(.semibold))
                    .foregroundStyle(.white.opacity(0.55))
                    .padding(.horizontal, 6.5)
                    .padding(.vertical, 2.5)
                    .background { Capsule().fill(Color.white.opacity(0.07)) }
                    .fixedSize(horizontal: true, vertical: false)

                sortMenuCapsule

                Button(
                    "Focus Stage",
                    systemImage: "rectangle.righthalf.inset.filled"
                ) {
                    prismAnimate(reduceMotion, .easeInOut(duration: 0.18)) {
                        showChannelList = false
                    }
                }
                .labelStyle(.iconOnly)
                .buttonStyle(.plain)
                .foregroundStyle(.white.opacity(0.62))
                .frame(width: 24, height: 24)
                .help("Collapse Channel Selector to Focus on Video Stage")
            }
            .padding(.horizontal, 10)
            .padding(.top, 9)
            .padding(.bottom, 7)
            .background(Self.headerBarSurface)

            // Row B: Built-In Instant Channel Search Field
            HStack(spacing: 7) {
                Image(systemName: "magnifyingglass")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.white.opacity(0.46))

                TextField("Search channels or shows...", text: $app.searchText)
                .textFieldStyle(.plain)
                .font(.callout)
                .foregroundStyle(.white)

                if !app.searchText.isEmpty {
                    Button("Clear Search", systemImage: "xmark.circle.fill") {
                        app.searchText = ""
                    }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.plain)
                    .foregroundStyle(.white.opacity(0.55))
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background {
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(Color.white.opacity(0.065))
            }
            .overlay {
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .strokeBorder(Color.white.opacity(0.10), lineWidth: 0.75)
            }
            .padding(.horizontal, 10)
            .padding(.bottom, 7)
            .background(Self.headerBarSurface)

            // Row C: Sleek Dark-Glass Capsule Filter Chips
            channelFilterChipsBar
                .padding(.bottom, 8)
                .background(Self.headerBarSurface)

            // Optional Row D: Quick Group Pills when Categories Rail is collapsed
            if !categoriesVisible {
                quickCategoryRibbon
                    .padding(.bottom, 7)
                    .background(Self.headerBarSurface)
            }

            Divider().overlay { Color.white.opacity(0.08) }

            channelCardsContent
        }
        .background(Self.channelsSurface)
    }

    @ViewBuilder
    private var categoryMenuItems: some View {
        Button {
            app.selectedLiveCategoryID = "*"
        } label: {
            if app.selectedLiveCategoryID == "*" {
                Label("All Channels (\(app.allLiveChannels.count))", systemImage: "checkmark")
            } else {
                Text("All Channels (\(app.allLiveChannels.count))")
            }
        }

        Button {
            app.selectedLiveCategoryID = "__favorites__"
        } label: {
            if app.selectedLiveCategoryID == "__favorites__" {
                Label("Favorites (\(favoriteLiveCount))", systemImage: "checkmark")
            } else {
                Text("Favorites (\(favoriteLiveCount))")
            }
        }

        if !app.activeBouquets.isEmpty {
            Divider()
            ForEach(app.activeBouquets) { bq in
                let bqID = AppModel.bouquetCategoryID(bq.id)
                Button {
                    app.selectedLiveCategoryID = bqID
                } label: {
                    if app.selectedLiveCategoryID == bqID {
                        Label(bq.name, systemImage: "checkmark")
                    } else {
                        Text(bq.name)
                    }
                }
            }
        }

        if !filteredCategories.isEmpty {
            Divider()
            ForEach(filteredCategories) { cat in
                Button {
                    app.selectedLiveCategoryID = cat.id
                } label: {
                    let count = app.channelsByCategory[cat.id]?.count ?? 0
                    let label = count > 0 ? "\(cat.title) (\(count))" : cat.title
                    if app.selectedLiveCategoryID == cat.id {
                        Label(label, systemImage: "checkmark")
                    } else {
                        Text(label)
                    }
                }
            }
        }
    }

    private var sortMenuCapsule: some View {
        Menu {
            ForEach(LiveChannelSort.allCases) { mode in
                Button {
                    app.liveChannelSort = mode
                } label: {
                    if app.liveChannelSort == mode {
                        Label(mode.title, systemImage: "checkmark")
                    } else {
                        Text(mode.title)
                    }
                }
            }
        } label: {
            HStack(spacing: 3.5) {
                Image(systemName: "arrow.up.arrow.down")
                    .font(.system(size: 9.5, weight: .semibold))
                Text(shortSortLabel)
                    .font(.caption2.weight(.semibold))
                    .lineLimit(1)
            }
            .foregroundStyle(.white.opacity(0.78))
            .padding(.horizontal, 7.5)
            .padding(.vertical, 4)
            .background {
                Capsule().fill(Color.white.opacity(0.08))
            }
        }
        .menuStyle(.button)
        .buttonStyle(.borderless)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("Sort: \(app.liveChannelSort.title)")
    }

    private var channelFilterChipsBar: some View {
        let favSelected = app.selectedLiveCategoryID == "__favorites__"

        return ViewThatFits(in: .horizontal) {
            // Candidate 1 (wide column): all 5 full filter & health controls with zero overflow menu
            HStack(spacing: 5) {
                smartGroupFilterChip(compact: false)
                hd4KFilterChip(compact: false)
                favoritesFilterChip(selected: favSelected, compact: false)
                if app.isScanningHealth {
                    healthScanProgressPill
                } else {
                    filterChip(
                        title: "Scan",
                        icon: "waveform.path.ecg",
                        active: false,
                        tint: .green
                    ) {
                        app.startHealthScan(channels: app.filteredLiveChannels)
                    }
                    .disabled(app.filteredLiveChannels.isEmpty || app.activePortalID == nil)
                    .help("Probe visible channels (up to 80) for live resolution, FPS, and latency")
                }
                filterChip(
                    title: "Hide Offline",
                    icon: app.hideOfflineChannels ? "eye.slash.fill" : "eye.slash",
                    active: app.hideOfflineChannels,
                    tint: .orange
                ) {
                    app.hideOfflineChannels.toggle()
                }
                Spacer(minLength: 0)
            }

            // Candidate 2 (standard ~300-430pt column): 3 full chips + trailing health & visibility menu
            HStack(spacing: 4) {
                smartGroupFilterChip(compact: false, horizontalPadding: 7.5)
                hd4KFilterChip(compact: false, horizontalPadding: 7.5)
                favoritesFilterChip(selected: favSelected, compact: false, horizontalPadding: 7.5)
                Spacer(minLength: 2)
                if app.isScanningHealth {
                    healthScanProgressPill
                } else {
                    channelToolsOverflowMenu
                }
            }

            // Candidate 3 (narrow < 295pt column): compact labels + trailing health & visibility menu
            HStack(spacing: 4) {
                smartGroupFilterChip(compact: true, horizontalPadding: 6.5)
                hd4KFilterChip(compact: true, horizontalPadding: 6.5)
                favoritesFilterChip(selected: favSelected, compact: true, horizontalPadding: 6.5)
                Spacer(minLength: 2)
                if app.isScanningHealth {
                    healthScanProgressPill
                } else {
                    channelToolsOverflowMenu
                }
            }
        }
        .padding(.horizontal, 10)
    }

    private func smartGroupFilterChip(compact: Bool, horizontalPadding: CGFloat = 8.5) -> some View {
        filterChip(
            title: compact ? "Group" : "Smart Group",
            icon: app.preferences.groupChannelVariants ? "square.stack.fill" : "square.stack",
            active: app.preferences.groupChannelVariants,
            tint: .accentColor,
            horizontalPadding: horizontalPadding
        ) {
            app.preferences.groupChannelVariants.toggle()
            app.savePreferences()
        }
        .help("Collapse duplicate SD / HD / 1080p / 4K feeds into one clean card with quality pills")
    }

    private func hd4KFilterChip(compact: Bool, horizontalPadding: CGFloat = 8.5) -> some View {
        filterChip(
            title: compact ? "4K/HD" : "4K / HD",
            icon: "sparkles.tv",
            active: app.preferences.onlyHDAnd4KChannels,
            tint: .cyan,
            horizontalPadding: horizontalPadding
        ) {
            app.preferences.onlyHDAnd4KChannels.toggle()
            app.savePreferences()
        }
        .help("Show only HD, 1080p, and 4K channels")
    }

    private func favoritesFilterChip(selected: Bool, compact: Bool, horizontalPadding: CGFloat = 8.5) -> some View {
        filterChip(
            title: compact ? "Fav" : "Favorites",
            icon: selected ? "star.fill" : "star",
            active: selected,
            tint: .yellow,
            horizontalPadding: horizontalPadding
        ) {
            app.selectedLiveCategoryID = selected ? "*" : "__favorites__"
        }
    }

    private var healthScanProgressPill: some View {
        HStack(spacing: 4.5) {
            ProgressView()
                .controlSize(.mini)
                .tint(.cyan)
            Text("\(app.healthScanCompletedCount)/\(app.healthScanTotalCount)")
                .font(.caption2.monospacedDigit().weight(.semibold))
                .foregroundStyle(.white)
                .lineLimit(1)
            Button {
                app.stopHealthScan()
            } label: {
                Image(systemName: "stop.circle.fill")
                    .font(.caption)
                    .foregroundStyle(.red)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Stop Health Scan")
            .help("Stop Health Scan")
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4.5)
        .background { Capsule().fill(Color.cyan.opacity(0.22)) }
        .overlay { Capsule().strokeBorder(Color.cyan.opacity(0.45), lineWidth: 0.75) }
        .fixedSize(horizontal: true, vertical: false)
    }

    private var channelToolsOverflowMenu: some View {
        Menu {
            Button {
                app.startHealthScan(channels: app.filteredLiveChannels)
            } label: {
                Label("Scan Visible Channels (Health & Resolution)", systemImage: "waveform.path.ecg")
            }
            .disabled(app.filteredLiveChannels.isEmpty || app.activePortalID == nil)

            Toggle(
                "Hide Offline Channels",
                systemImage: "eye.slash",
                isOn: $app.hideOfflineChannels
            )

            Divider()

            Toggle(
                "Smart Group Variants",
                systemImage: "square.stack",
                isOn: $app[preference: \.groupChannelVariants]
            )

            Toggle(
                "Only 4K / HD Channels",
                systemImage: "sparkles.tv",
                isOn: $app[preference: \.onlyHDAnd4KChannels]
            )
        } label: {
            ZStack(alignment: .topTrailing) {
                Image(systemName: "waveform.path.ecg")
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(app.hideOfflineChannels ? .orange : .white.opacity(0.78))
                    .frame(width: 28, height: 24)
                    .background {
                        Capsule().fill(app.hideOfflineChannels ? Color.orange.opacity(0.20) : Color.white.opacity(0.075))
                    }
                    .overlay {
                        Capsule().strokeBorder(
                            app.hideOfflineChannels ? Color.orange.opacity(0.55) : Color.white.opacity(0.11),
                            lineWidth: 0.75
                        )
                    }

                if app.hideOfflineChannels {
                    Circle()
                        .fill(Color.orange)
                        .frame(width: 6, height: 6)
                        .offset(x: 1, y: -1)
                }
            }
        }
        .menuStyle(.button)
        .buttonStyle(.borderless)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("Scan Channel Health & Visibility Filters")
    }

    private func filterChip(
        title: String,
        icon: String,
        active: Bool,
        tint: Color,
        horizontalPadding: CGFloat = 8.5,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Image(systemName: icon)
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(active ? (tint == .yellow ? .yellow : .white) : .white.opacity(0.65))
                Text(title)
                    .font(.system(size: 11, weight: active ? .semibold : .medium))
                    .foregroundStyle(active ? .white : .white.opacity(0.76))
                    .lineLimit(1)
            }
            .padding(.horizontal, horizontalPadding)
            .padding(.vertical, 4.5)
            .background {
                Capsule().fill(active ? tint.opacity(tint == .yellow ? 0.24 : 0.34) : Color.white.opacity(0.065))
            }
            .overlay {
                Capsule().strokeBorder(
                    active ? tint.opacity(0.68) : Color.white.opacity(0.10),
                    lineWidth: 0.75
                )
            }
        }
        .buttonStyle(.plain)
        .fixedSize(horizontal: true, vertical: false)
    }

    private var quickCategoryRibbon: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 5) {
                quickCatPill(id: "*", title: "All")
                quickCatPill(id: "__favorites__", title: "Favorites")
                ForEach(app.activeBouquets.prefix(4)) { bq in
                    quickCatPill(id: AppModel.bouquetCategoryID(bq.id), title: bq.name)
                }
                ForEach(filteredCategories.prefix(8)) { cat in
                    quickCatPill(id: cat.id, title: cat.title)
                }
            }
            .padding(.leading, 10)
            .padding(.trailing, 22)
        }
        .scrollIndicators(.hidden)
        .mask {
            HStack(spacing: 0) {
                Rectangle().fill(.black)
                LinearGradient(colors: [.black, .clear], startPoint: .leading, endPoint: .trailing)
                    .frame(width: 22)
            }
        }
    }

    private func quickCatPill(id: String, title: String) -> some View {
        let selected = app.selectedLiveCategoryID == id
        return Button {
            app.selectedLiveCategoryID = id
        } label: {
            Text(title)
                .font(.system(size: 10.5, weight: selected ? .bold : .medium))
                .foregroundStyle(selected ? .black : .white.opacity(0.72))
                .lineLimit(1)
                .padding(.horizontal, 8.5)
                .padding(.vertical, 3.5)
                .background {
                    Capsule().fill(selected ? Color.white : Color.white.opacity(0.06))
                }
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder
    private var channelCardsContent: some View {
        if app.isLoadingLive && app.allLiveChannels.isEmpty {
            VStack(spacing: 10) {
                ProgressView()
                    .tint(.cyan)
                Text("Loading live channels...")
                    .font(.callout)
                    .foregroundStyle(.white.opacity(0.65))
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if app.filteredLiveChannels.isEmpty {
            VStack(spacing: 10) {
                Image(systemName: "tv.slash")
                    .font(.system(size: 28))
                    .foregroundStyle(.white.opacity(0.4))
                Text("No Channels Found")
                    .font(.headline)
                    .foregroundStyle(.white.opacity(0.88))
                Text(
                    app.preferences.onlyHDAnd4KChannels
                        ? "No HD/4K channels match this filter."
                        : (app.debouncedSearchText.isEmpty ? "This group has no channels." : "Try adjusting your search query.")
                )
                .font(.caption)
                .foregroundStyle(.white.opacity(0.55))
                .multilineTextAlignment(.center)

                if app.preferences.onlyHDAnd4KChannels || !app.searchText.isEmpty {
                    Button("Clear Filters") {
                        app.searchText = ""
                        app.preferences.onlyHDAnd4KChannels = false
                        app.savePreferences()
                    }
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.cyan)
                    .buttonStyle(.plain)
                }
            }
            .padding(24)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            let activeBouquetID = app.selectedBouquetID()
            let canReorderBouquet = activeBouquetID != nil
                && app.liveChannelSort == .channelNumber
                && app.debouncedSearchText.isEmpty
            let now = Date()
            let currentActiveID = activeChannelID
            let activeVideoHeight: Int? = {
                let h = app.player.effectiveVideoSize.height
                return h > 0 ? h : nil
            }()

            ScrollViewReader { scrollProxy in
                Group {
                    if canReorderBouquet {
                        // Rows are identified by ForEach. Do NOT add an explicit .id(...) to rows in these Lists:
                        // it forces List to build every row eagerly (~8k rows, ~700 MB on large catalogs).
                        // Native List with drag-to-reorder for custom bouquets
                        List {
                            ForEach(app.filteredLiveChannels) { channel in
                                let isPlaying = currentActiveID == channel.id
                                let isFav = app.isFavorite(kind: .liveTV, itemID: channel.id)
                                let nowProgram = app.currentProgram(for: channel.id, at: now)
                                let health = app.healthRecord(for: channel.id, at: now)

                                ChannelSelectorCard(
                                    number: channel.number,
                                    name: app.displayName(for: channel),
                                    logoURL: channel.logo,
                                    badge: app.qualityBadge(
                                        for: channel,
                                        health: health,
                                        activeChannelID: currentActiveID,
                                        activeVideoHeight: activeVideoHeight
                                    ),
                                    health: health,
                                    serverCount: channel.streamServerCount,
                                    supportsCatchup: channel.supportsCatchup,
                                    nowTitle: nowProgram?.title,
                                    nowProgress: nowProgram?.progress(at: now),
                                    isPlaying: isPlaying,
                                    isFavorite: isFav,
                                    variants: [],
                                    activeChannelID: currentActiveID,
                                    onSelectVariant: {
                                        lastDirectClickedChannelID = $0.id
                                        app.playChannel($0)
                                    },
                                    onPlay: {
                                        lastDirectClickedChannelID = channel.id
                                        app.playChannel(channel)
                                    },
                                    onToggleFavorite: { app.toggleFavorite(channel: channel) },
                                    onPlayWorkingSibling: health?.status == .offline
                                        ? {
                                            if let sib = app.bestWorkingSibling(for: channel) {
                                                lastDirectClickedChannelID = sib.id
                                                app.playChannel(sib)
                                            } else {
                                                app.player.flashOSD(symbol: "exclamationmark.triangle", title: "No Alternate Feed Found")
                                            }
                                        }
                                        : nil
                                )
                                .listRowInsets(EdgeInsets(top: 2.5, leading: 8, bottom: 2.5, trailing: 8))
                                .listRowSeparator(.hidden)
                                .listRowBackground(Color.clear)
                                .contextMenu {
                                    channelContextMenu(channel: channel, isFav: isFav)
                                }
                            }
                            .onMove { offsets, dest in
                                if let bouquetID = activeBouquetID {
                                    app.moveBouquetChannels(bouquetID: bouquetID, fromOffsets: offsets, toOffset: dest)
                                }
                            }
                        }
                        .listStyle(.plain)
                        .scrollContentBackground(.hidden)
                        .environment(\.defaultMinListRowHeight, 1)
                    } else if app.preferences.groupChannelVariants {
                        List {
                            ForEach(app.groupedFilteredLiveChannels) { group in
                                let activeVariant = group.variants.first(where: { $0.channel.id == currentActiveID })
                                let channel = activeVariant?.channel ?? group.primary
                                let isPlaying = activeVariant != nil
                                let isFav = app.isFavorite(kind: .liveTV, itemID: channel.id)
                                let nowProgram = app.currentProgram(for: channel.id, at: now)
                                    ?? group.variants.compactMap { app.currentProgram(for: $0.channel.id, at: now) }.first
                                let health = app.healthRecord(for: channel.id, at: now)

                                ChannelSelectorCard(
                                    number: channel.number,
                                    name: group.displayName,
                                    logoURL: channel.logo,
                                    badge: app.qualityBadge(
                                        for: channel,
                                        health: health,
                                        activeChannelID: currentActiveID,
                                        activeVideoHeight: activeVideoHeight
                                    ),
                                    health: health,
                                    serverCount: channel.streamServerCount,
                                    supportsCatchup: group.variants.contains(where: { $0.channel.supportsCatchup }),
                                    nowTitle: nowProgram?.title,
                                    nowProgress: nowProgram?.progress(at: now),
                                    isPlaying: isPlaying,
                                    isFavorite: isFav,
                                    variants: group.variants.count > 1 ? group.variants : [],
                                    activeChannelID: currentActiveID,
                                    onSelectVariant: {
                                        lastDirectClickedChannelID = $0.id
                                        app.playChannel($0)
                                    },
                                    onPlay: {
                                        lastDirectClickedChannelID = channel.id
                                        app.playChannel(channel)
                                    },
                                    onToggleFavorite: { app.toggleFavorite(channel: channel) },
                                    onPlayWorkingSibling: health?.status == .offline
                                        ? {
                                            if let sib = app.bestWorkingSibling(for: channel) {
                                                lastDirectClickedChannelID = sib.id
                                                app.playChannel(sib)
                                            } else {
                                                app.player.flashOSD(symbol: "exclamationmark.triangle", title: "No Alternate Feed Found")
                                            }
                                        }
                                        : nil
                                )
                                .listRowInsets(EdgeInsets(top: 2.5, leading: 8, bottom: 2.5, trailing: 8))
                                .listRowSeparator(.hidden)
                                .listRowBackground(Color.clear)
                                .contextMenu {
                                    channelContextMenu(channel: channel, isFav: isFav)
                                }
                            }
                        }
                        .listStyle(.plain)
                        .scrollContentBackground(.hidden)
                        .environment(\.defaultMinListRowHeight, 1)
                    } else {
                        List {
                            ForEach(app.filteredLiveChannels) { channel in
                                let isPlaying = currentActiveID == channel.id
                                let isFav = app.isFavorite(kind: .liveTV, itemID: channel.id)
                                let nowProgram = app.currentProgram(for: channel.id, at: now)
                                let health = app.healthRecord(for: channel.id, at: now)

                                ChannelSelectorCard(
                                    number: channel.number,
                                    name: app.displayName(for: channel),
                                    logoURL: channel.logo,
                                    badge: app.qualityBadge(
                                        for: channel,
                                        health: health,
                                        activeChannelID: currentActiveID,
                                        activeVideoHeight: activeVideoHeight
                                    ),
                                    health: health,
                                    serverCount: channel.streamServerCount,
                                    supportsCatchup: channel.supportsCatchup,
                                    nowTitle: nowProgram?.title,
                                    nowProgress: nowProgram?.progress(at: now),
                                    isPlaying: isPlaying,
                                    isFavorite: isFav,
                                    variants: [],
                                    activeChannelID: currentActiveID,
                                    onSelectVariant: {
                                        lastDirectClickedChannelID = $0.id
                                        app.playChannel($0)
                                    },
                                    onPlay: {
                                        lastDirectClickedChannelID = channel.id
                                        app.playChannel(channel)
                                    },
                                    onToggleFavorite: { app.toggleFavorite(channel: channel) },
                                    onPlayWorkingSibling: health?.status == .offline
                                        ? {
                                            if let sib = app.bestWorkingSibling(for: channel) {
                                                lastDirectClickedChannelID = sib.id
                                                app.playChannel(sib)
                                            } else {
                                                app.player.flashOSD(symbol: "exclamationmark.triangle", title: "No Alternate Feed Found")
                                            }
                                        }
                                        : nil
                                )
                                .listRowInsets(EdgeInsets(top: 2.5, leading: 8, bottom: 2.5, trailing: 8))
                                .listRowSeparator(.hidden)
                                .listRowBackground(Color.clear)
                                .contextMenu {
                                    channelContextMenu(channel: channel, isFav: isFav)
                                }
                            }
                        }
                        .listStyle(.plain)
                        .scrollContentBackground(.hidden)
                        .environment(\.defaultMinListRowHeight, 1)
                    }
                }
                .task {
                    guard let target = activeScrollTargetID else { return }
                    scrollListToChannel(scrollProxy, target: target, animated: false)
                }
                .onChange(of: activeChannelID) { _, newID in
                    guard let newID else { return }
                    if newID == lastDirectClickedChannelID {
                        lastDirectClickedChannelID = nil
                        return
                    }
                    if let target = activeScrollTargetID {
                        scrollListToChannel(scrollProxy, target: target, animated: true)
                    }
                }
                .onChange(of: jumpToPlayingTrigger) { _, _ in
                    if let target = activeScrollTargetID {
                        scrollListToChannel(scrollProxy, target: target, animated: true)
                    }
                }
                .onDisappear {
                    scrollToPlayingTask?.cancel()
                    scrollToPlayingTask = nil
                }
                .task(id: app.selectedLiveCategoryID) {
                    // Quietly re-verify expired health verdicts for the group in view.
                    try? await Task.sleep(for: .seconds(2))
                    guard !Task.isCancelled else { return }
                    app.refreshStaleHealthIfNeeded(
                        for: Array(app.filteredLiveChannels.prefix(80)),
                        scopeKey: app.selectedLiveCategoryID
                    )
                }
            }
        }
    }

    @ViewBuilder
    private func channelContextMenu(channel: StalkerChannel, isFav: Bool) -> some View {
        Button("Watch Channel", systemImage: "play.fill") {
            app.playChannel(channel)
        }
        Button("Switch to Alternate Feed", systemImage: "arrow.triangle.branch") {
            if let sibling = app.bestWorkingSibling(for: channel) {
                lastDirectClickedChannelID = sibling.id
                app.playChannel(sibling)
            } else {
                app.player.flashOSD(symbol: "exclamationmark.triangle", title: "No Alternate Feed Found")
            }
        }
        if channel.streamServerCount > 1 {
            Menu("Watch via Server (\(channel.streamServerCount))") {
                ForEach(0..<channel.streamServerCount, id: \.self) { idx in
                    Button(idx == 0 ? "Server 1 (Primary)" : "Server \(idx + 1)") {
                        app.playChannel(channel, serverIndex: idx)
                    }
                }
            }
        }
        Button("Watch in Theatre Mode", systemImage: "rectangle.inset.filled") {
            app.playChannel(channel)
            app.player.isTheatreMode = true
        }
        Button("Open in Multi-View", systemImage: "rectangle.split.2x2") {
            app.assignToMultiView(channel: channel, slotIndex: nil, switchToSection: true)
        }
        if channel.supportsCatchup {
            Button("Browse Catch-Up Archive...", systemImage: "clock.arrow.trianglehead.counterclockwise.rotate.90") {
                app.catchupBrowserChannel = channel
            }
        }
        Button(
            isFav ? "Remove from Favorites" : "Add to Favorites",
            systemImage: isFav ? "star.slash" : "star"
        ) {
            app.toggleFavorite(channel: channel)
        }
        Menu("Add to Bouquet", systemImage: "folder.badge.plus") {
            ForEach(app.activeBouquets) { bouquet in
                let inBq = app.isChannel(channel.id, inBouquet: bouquet.id)
                Button {
                    app.toggleChannel(channel.id, inBouquet: bouquet.id)
                } label: {
                    if inBq {
                        Label(bouquet.name, systemImage: "checkmark")
                    } else {
                        Text(bouquet.name)
                    }
                }
            }
            if !app.activeBouquets.isEmpty {
                Divider()
            }
            Button("New Bouquet with Channel...", systemImage: "plus") {
                pendingBouquetChannelID = channel.id
                newBouquetName = ""
                showCreateBouquetAlert = true
            }
        }
        Button("Link Guide...", systemImage: "calendar.badge.plus") {
            app.epgLinkTargetChannel = channel
        }
        Button("Rename Channel...", systemImage: "pencil") {
            renameChannelText = app.displayName(for: channel)
            renamingChannel = channel
            showRenameChannelAlert = true
        }
        Button("Probe Channel Health", systemImage: "waveform.path.ecg") {
            app.probeSingleChannel(channel)
        }
        Button("Refresh Channel Guide", systemImage: "calendar") {
            Task { await app.ensureShortEPGIfNeeded(for: channel.id) }
        }
        Button("Copy Deep Link", systemImage: "link") {
            app.copyDeepLink(
                .channel(query: channel.id, portalHint: app.activePortalID?.uuidString)
            )
        }
        Divider()
        Button("Hide Channel", systemImage: "eye.slash") {
            app.toggleHideChannel(channel.id)
        }
    }

    // MARK: - Cinema-First Video Stage + Compact Broadcast Console

    private var stagePane: some View {
        GeometryReader { stageGeo in
            let w = max(stageGeo.size.width, 1)
            let h = max(stageGeo.size.height, 1)

            if case .channel(let ch) = app.player.currentItem, !ch.isRadio {
                let deckH: CGFloat = {
                    switch deckMode {
                    case .pureCinema:
                        return 38
                    case .compact:
                        return min(116, max(96, h * 0.22))
                    case .expandedSchedule:
                        return min(246, max(168, h * 0.38))
                    }
                }()
                let videoH = max(140, h - deckH)

                VStack(spacing: 0) {
                    CinemaPlayerView(
                        app: app,
                        isEmbedded: true,
                        ownsVideoSurface: app.activeVideoSurfacePlacement == .liveStage,
                        isDeckExpanded: deckMode != .pureCinema,
                        onToggleDeck: {
                            prismAnimate(reduceMotion, .spring(duration: 0.22)) {
                                deckMode = (deckMode == .pureCinema) ? .compact : .pureCinema
                            }
                        }
                    )
                    .frame(width: w, height: videoH)

                    LiveBroadcastDeckView(
                        app: app,
                        channel: ch,
                        deckMode: $deckMode,
                        showChannelListRestoreButton: !showChannelList,
                        onRestoreChannelList: {
                            prismAnimate(reduceMotion, .easeInOut(duration: 0.18)) {
                                showChannelList = true
                            }
                        }
                    )
                    .frame(width: w, height: max(38, h - videoH))
                }
            } else {
                CinemaPlayerView(
                    app: app,
                    isEmbedded: true,
                    ownsVideoSurface: app.activeVideoSurfacePlacement == .liveStage
                )
                .frame(width: w, height: h)
                .overlay(alignment: .topLeading) {
                    if !showChannelList {
                        Button {
                            prismAnimate(reduceMotion, .easeInOut(duration: 0.18)) {
                                showChannelList = true
                            }
                        } label: {
                            Label("Channels", systemImage: "sidebar.left")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.white)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 6)
                                .prismGlassHUD(cornerRadius: 10)
                        }
                        .buttonStyle(.plain)
                        .padding(12)
                    }
                }
            }
        }
        .background(Color.black)
    }

    private func scrollListToChannel(
        _ proxy: ScrollViewProxy,
        target: String,
        animated: Bool
    ) {
        scrollToPlayingTask?.cancel()
        scrollToPlayingTask = Task { @MainActor in
            await Task.yield()
            guard !Task.isCancelled else { return }
            // Lazy SwiftUI List (NSTableView) refines variable-height offscreen row estimates as it jumps;
            // two instant coarse jumps followed by a final settle pass center the target row in one action.
            proxy.scrollTo(target, anchor: .center)
            try? await Task.sleep(for: .milliseconds(100))
            guard !Task.isCancelled else { return }
            proxy.scrollTo(target, anchor: .center)
            try? await Task.sleep(for: .milliseconds(140))
            guard !Task.isCancelled else { return }
            if animated && !reduceMotion {
                withAnimation(.easeInOut(duration: 0.16)) {
                    proxy.scrollTo(target, anchor: .center)
                }
            } else {
                proxy.scrollTo(target, anchor: .center)
            }
        }
    }
}
