import PrismTVCore
import StalkerKit
import SwiftUI

/// Broadcast-grade 2D Electronic Program Guide with pinned sticky Channel Column,
/// pinned sticky Time Ruler (`onScrollGeometryChange` + `ScrollPosition`),
/// viewport-virtualized rows (handles all 8,000+ channels at 120fps),
/// smart variant grouping, and 1-click Live Kickoff Reminders.
struct EPGGuideView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Bindable var app: AppModel

    @State private var selectedProgram: StalkerEPGProgram?
    @State private var selectedChannelForProgram: StalkerChannel?
    @State private var windowStart: Date = Self.roundDownToHalfHour(Date().addingTimeInterval(-1800))
    @State private var guideSearchQuery: String = ""
    @State private var onlyChannelsWithEPG: Bool = false
    @State private var scrollOffset: CGPoint = .zero
    @State private var scrollPosition = ScrollPosition()
    @State private var didInitialAutoJump: Bool = false
    @State private var previewController = GuidePreviewController()

    private let pixelsPerMinute: CGFloat = 4.4
    private let totalHours: Int = 12
    private let channelColumnWidth: CGFloat = 232
    private let headerHeight: CGFloat = 36
    private let rowHeight: CGFloat = 60

    private static let railSurface = Color(red: 0.043, green: 0.050, blue: 0.072)
    private static let gridSurface = Color(red: 0.055, green: 0.063, blue: 0.086)
    private static let headerBarSurface = Color(red: 0.049, green: 0.057, blue: 0.080)

    private var timelineWidth: CGFloat {
        CGFloat(totalHours * 60) * pixelsPerMinute
    }

    private var windowEnd: Date {
        windowStart.addingTimeInterval(TimeInterval(totalHours * 3600))
    }

    private var halfHourSlots: [Date] {
        (0..<(totalHours * 2)).map { windowStart.addingTimeInterval(TimeInterval($0 * 1800)) }
    }

    private var activeChannelID: String? {
        if case .channel(let ch) = app.player.currentItem { return ch.id }
        return nil
    }

    private var channelsToShow: [StalkerChannel] {
        let base: [StalkerChannel] = app.preferences.groupChannelVariants
            ? app.groupedFilteredLiveChannels.map(\.primary)
            : app.filteredLiveChannels
        guard onlyChannelsWithEPG else { return base }
        return base.filter { !app.resolvedEPGPrograms(for: $0.id).isEmpty }
    }

    private func playingRowIndex(in channels: [StalkerChannel]) -> Int? {
        guard let activeID = activeChannelID else { return nil }
        if let exact = channels.firstIndex(where: { $0.id == activeID }) {
            return exact
        }
        if app.preferences.groupChannelVariants {
            if let activeGroup = app.groupedFilteredLiveChannels.first(where: { grp in
                grp.variants.contains(where: { $0.channel.id == activeID })
            }) {
                return channels.firstIndex(where: { $0.id == activeGroup.primary.id })
            }
        }
        return nil
    }

    private var upcomingReminders: [ProgramReminder] {
        let now = Date()
        return app.reminders.filter { $0.endTime > now }
    }

    private var activeCategoryTitle: String {
        if app.selectedLiveCategoryID == "*" { return "All Channels" }
        if app.selectedLiveCategoryID == "__favorites__" { return "Favorites" }
        if let bqID = app.selectedBouquetID(),
           let bq = app.activeBouquets.first(where: { $0.id == bqID }) {
            return bq.name
        }
        return app.liveCategories.first(where: { $0.id == app.selectedLiveCategoryID })?.title ?? "Channels"
    }

    var body: some View {
        VStack(spacing: 0) {
            headerBar
            Divider().overlay { Color.white.opacity(0.08) }

            if previewController.isPreviewEnabled {
                epgLivePreviewBanner
                Divider().overlay { Color.white.opacity(0.08) }
            }

            let trimmedGuideQuery = guideSearchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmedGuideQuery.isEmpty {
                guideSearchResultsView(query: trimmedGuideQuery)
            } else if channelsToShow.isEmpty {
                VStack(spacing: 12) {
                    Image(systemName: "calendar.badge.exclamationmark")
                        .font(.system(size: 32))
                        .foregroundStyle(.white.opacity(0.4))
                    Text(onlyChannelsWithEPG ? "No Channels With Loaded EPG" : "No Channels for Guide")
                        .font(.headline)
                        .foregroundStyle(.white.opacity(0.9))
                    Text(
                        onlyChannelsWithEPG
                            ? "Turn off 'Has Guide' or click Refresh to fetch schedules."
                            : "Connect to a portal with Live TV channels to browse the TV Guide."
                    )
                    .font(.callout)
                    .foregroundStyle(.white.opacity(0.56))
                    if onlyChannelsWithEPG {
                        Button("Show All Channels") {
                            onlyChannelsWithEPG = false
                        }
                        .prismGlassButton(prominent: true)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Self.gridSurface)
            } else {
                stickyMatrixView
            }
        }
        .background(Self.gridSurface)
        .environment(\.colorScheme, .dark)
        .popover(item: $selectedProgram) { prog in
            programDetailPopover(program: prog, channel: selectedChannelForProgram)
        }
        .task {
            if app.epgByChannel.isEmpty {
                await app.loadBulkEPG()
            }
            previewController.setSuspended(app.player.currentItem != nil || app.multiView.hasActiveStreams)
        }
        .onChange(of: app.player.currentItem != nil || app.multiView.hasActiveStreams) { _, suspended in
            previewController.setSuspended(suspended)
        }
        .onChange(of: selectedChannelForProgram?.id) { _, _ in
            guard previewController.isPreviewEnabled,
                  !previewController.isSuspended,
                  let ch = selectedChannelForProgram,
                  let coordinator = app.activeCoordinator else { return }
            previewController.preview(channel: ch, coordinator: coordinator)
        }
        .onDisappear {
            previewController.stopPreview()
        }
    }

    private var epgLivePreviewBanner: some View {
        let previewChannel = selectedChannelForProgram ?? channelsToShow.first
        let nowProg = previewChannel.flatMap { app.currentProgram(for: $0.id) }
        let nextProg = previewChannel.flatMap { ch in
            let now = Date()
            return app.resolvedEPGPrograms(for: ch.id).first(where: { $0.startTime > now })
        }

        return HStack(spacing: 16) {
            ZStack {
                Color.black
                if let eng = previewController.engine, previewController.hasFirstFrame {
                    EnhancedAetherPlayerSurface(engine: eng, filterSpec: .bypass)
                } else if previewController.isSuspended {
                    Label("Paused while player is active", systemImage: "pause.circle")
                        .font(.caption)
                        .foregroundStyle(.white.opacity(0.7))
                } else if previewController.isLoading {
                    ProgressView().controlSize(.small).tint(.white)
                } else {
                    Label(previewController.errorMessage ?? "Muted Live Preview", systemImage: "tv")
                        .font(.caption)
                        .foregroundStyle(.white.opacity(0.65))
                }
            }
            .aspectRatio(16.0 / 9.0, contentMode: .fit)
            .frame(height: 112)
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(Color.white.opacity(0.12), lineWidth: 0.75)
            }

            if let ch = previewChannel {
                VStack(alignment: .leading, spacing: 5) {
                    HStack(spacing: 6) {
                        Text(ch.name)
                            .font(.headline)
                            .foregroundStyle(.white)
                            .lineLimit(1)
                        Text("MUTED PREVIEW")
                            .font(.system(size: 9, weight: .bold))
                            .foregroundStyle(.white.opacity(0.75))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background { Capsule().fill(Color.white.opacity(0.12)) }
                    }
                    if let nowProg {
                        Text("NOW: \(nowProg.title)")
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(.white.opacity(0.92))
                            .lineLimit(1)
                    }
                    if let nextProg {
                        Text("NEXT · \(TimeFormatting.shortClock(nextProg.startTime)): \(nextProg.title)")
                            .font(.caption)
                            .foregroundStyle(.white.opacity(0.6))
                            .lineLimit(1)
                    }
                    HStack(spacing: 8) {
                        Button("Watch Fullscreen", systemImage: "play.fill") {
                            previewController.stopPreview()
                            app.playChannel(ch)
                        }
                        .prismGlassButton(prominent: true)

                        if let coordinator = app.activeCoordinator, !previewController.isSuspended {
                            Button("Load Preview", systemImage: "arrow.clockwise") {
                                previewController.preview(channel: ch, coordinator: coordinator)
                            }
                            .prismGlassButton(prominent: false)
                        }
                    }
                    .padding(.top, 2)
                }
            }

            Spacer(minLength: 8)

            Button {
                previewController.isPreviewEnabled = false
                previewController.stopPreview()
            } label: {
                Image(systemName: "xmark")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(.white.opacity(0.65))
                    .frame(width: 24, height: 24)
            }
            .buttonStyle(.plain)
            .help("Hide Guide Preview")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(Self.headerBarSurface)
    }

    // MARK: - Studio Controls Bar

    private var headerBar: some View {
        HStack(spacing: 8) {
            Menu {
                Button {
                    app.selectedLiveCategoryID = "*"
                } label: {
                    if app.selectedLiveCategoryID == "*" {
                        Label("All Channels", systemImage: "checkmark")
                    } else {
                        Text("All Channels")
                    }
                }
                Button {
                    app.selectedLiveCategoryID = "__favorites__"
                } label: {
                    if app.selectedLiveCategoryID == "__favorites__" {
                        Label("Favorites", systemImage: "checkmark")
                    } else {
                        Text("Favorites")
                    }
                }
                if !app.activeBouquets.isEmpty {
                    Divider()
                    ForEach(app.activeBouquets) { bq in
                        let id = AppModel.bouquetCategoryID(bq.id)
                        Button {
                            app.selectedLiveCategoryID = id
                        } label: {
                            if app.selectedLiveCategoryID == id {
                                Label(bq.name, systemImage: "checkmark")
                            } else {
                                Text(bq.name)
                            }
                        }
                    }
                }
                Divider()
                ForEach(app.curatedCategories(from: app.liveCategories.filter { !$0.isAllCategory }, includeHidden: false)) { cat in
                    Button {
                        app.selectedLiveCategoryID = cat.id
                    } label: {
                        if app.selectedLiveCategoryID == cat.id {
                            Label(cat.title, systemImage: "checkmark")
                        } else {
                            Text(cat.title)
                        }
                    }
                }
            } label: {
                Text("\(activeCategoryTitle) \(Image(systemName: "chevron.down"))")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5.5)
                    .background {
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(Color.white.opacity(0.08))
                    }
            }
            .menuStyle(.button)
            .buttonStyle(.borderless)
            .menuIndicator(.hidden)
            .frame(maxWidth: 185, alignment: .leading)

            // Inline Show / Match Search
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .font(.caption)
                    .foregroundStyle(.white.opacity(0.48))
                TextField("Find matches or shows...", text: $guideSearchQuery)
                    .textFieldStyle(.plain)
                    .font(.callout)
                    .foregroundStyle(.white)
                if !guideSearchQuery.isEmpty {
                    Button("Clear", systemImage: "xmark.circle.fill") {
                        guideSearchQuery = ""
                    }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.plain)
                    .foregroundStyle(.white.opacity(0.55))
                }
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 5.5)
            .frame(minWidth: 110, idealWidth: 175, maxWidth: 210)
            .background {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(Color.white.opacity(0.07))
            }
            .overlay {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(Color.white.opacity(0.09), lineWidth: 0.75)
            }

            ViewThatFits(in: .horizontal) {
                // Full controls when width allows
                HStack(spacing: 8) {
                    guideChip(
                        title: "Group",
                        icon: app.preferences.groupChannelVariants ? "square.stack.fill" : "square.stack",
                        active: app.preferences.groupChannelVariants,
                        tint: .accentColor
                    ) {
                        app.preferences.groupChannelVariants.toggle()
                        app.savePreferences()
                    }
                    .help("Group duplicate SD / HD / 4K variants")

                    guideChip(
                        title: "Has Guide",
                        icon: "text.badge.checkmark",
                        active: onlyChannelsWithEPG,
                        tint: .cyan
                    ) {
                        onlyChannelsWithEPG.toggle()
                    }
                    .help("Show only channels with loaded program schedules")

                    HStack(spacing: 3) {
                        timeNavPill("-24h") {
                            windowStart = windowStart.addingTimeInterval(-86_400)
                        }
                        timeNavPill("-3h") {
                            windowStart = windowStart.addingTimeInterval(-10_800)
                        }
                        nowNavButton
                        timeNavPill("+3h") {
                            windowStart = windowStart.addingTimeInterval(10_800)
                        }
                        timeNavPill("+24h") {
                            windowStart = windowStart.addingTimeInterval(86_400)
                        }
                        if let rowIdx = playingRowIndex(in: channelsToShow) {
                            playingNavButton(rowIdx: rowIdx)
                        }
                    }
                }
                .fixedSize(horizontal: true, vertical: false)

                // Compact controls on narrow windows: fold filters & 24h jumps into a clean menu
                HStack(spacing: 6) {
                    guideCompactFilterMenu

                    HStack(spacing: 3) {
                        timeNavPill("-3h") {
                            windowStart = windowStart.addingTimeInterval(-10_800)
                        }
                        nowNavButton
                        timeNavPill("+3h") {
                            windowStart = windowStart.addingTimeInterval(10_800)
                        }
                        if let rowIdx = playingRowIndex(in: channelsToShow) {
                            playingNavButton(rowIdx: rowIdx)
                        }
                    }
                }
                .fixedSize(horizontal: true, vertical: false)
            }

            Spacer(minLength: 4)

            guideChip(
                title: "Preview",
                icon: previewController.isPreviewEnabled ? "play.rectangle.fill" : "play.rectangle",
                active: previewController.isPreviewEnabled,
                tint: .accentColor
            ) {
                previewController.isPreviewEnabled.toggle()
                if previewController.isPreviewEnabled {
                    previewController.setSuspended(app.player.currentItem != nil || app.multiView.hasActiveStreams)
                    if let ch = selectedChannelForProgram ?? channelsToShow.first,
                       let coordinator = app.activeCoordinator,
                       !previewController.isSuspended {
                        previewController.preview(channel: ch, coordinator: coordinator)
                    }
                } else {
                    previewController.stopPreview()
                }
            }
            .help("Toggle muted live preview pane (pauses automatically while main player is active)")

            // Upcoming Kickoff Reminders Menu
            Menu {
                if upcomingReminders.isEmpty {
                    Text("No active kickoff reminders")
                    Text("Click any upcoming show to set a 2-minute kickoff alert")
                } else {
                    ForEach(upcomingReminders) { rem in
                        Menu("\(TimeFormatting.shortClock(rem.startTime)) · \(rem.programTitle) (\(rem.channelName))") {
                            Button("Tune Channel Now", systemImage: "play.fill") {
                                app.tuneReminder(rem)
                            }
                            Button("Open in Multi-View", systemImage: "rectangle.split.2x2") {
                                app.tuneReminder(rem, inMultiView: true)
                            }
                            Divider()
                            Button("Cancel Reminder", systemImage: "bell.slash", role: .destructive) {
                                app.removeReminder(id: rem.id)
                            }
                        }
                    }
                }
            } label: {
                HStack(spacing: 4.5) {
                    Image(systemName: upcomingReminders.isEmpty ? "bell" : "bell.badge.fill")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(upcomingReminders.isEmpty ? .white.opacity(0.68) : .orange)
                    Text(upcomingReminders.isEmpty ? "Alerts" : "Alerts (\(upcomingReminders.count))")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.white.opacity(0.88))
                        .lineLimit(1)
                }
                .padding(.horizontal, 8.5)
                .padding(.vertical, 5)
                .background {
                    Capsule().fill(upcomingReminders.isEmpty ? Color.white.opacity(0.07) : Color.orange.opacity(0.22))
                }
                .overlay {
                    Capsule().strokeBorder(
                        upcomingReminders.isEmpty ? Color.white.opacity(0.10) : Color.orange.opacity(0.55),
                        lineWidth: 0.75
                    )
                }
            }
            .menuStyle(.button)
            .buttonStyle(.borderless)
            .menuIndicator(.hidden)
            .fixedSize()
            .help("Manage Live Kickoff Reminders")

            if app.isLoadingEPG {
                ProgressView()
                    .controlSize(.small)
                    .tint(.cyan)
            } else {
                Button {
                    Task { await app.loadBulkEPG() }
                } label: {
                    Image(systemName: "arrow.clockwise")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.white.opacity(0.78))
                        .frame(width: 26, height: 26)
                        .background {
                            RoundedRectangle(cornerRadius: 7, style: .continuous)
                                .fill(Color.white.opacity(0.07))
                        }
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Refresh EPG Schedules")
                .help("Refresh EPG Schedules")
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(Self.headerBarSurface)
    }

    private func guideChip(title: String, icon: String, active: Bool, tint: Color, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Image(systemName: icon)
                    .font(.system(size: 9.5, weight: .semibold))
                Text(title)
                    .font(.caption2.weight(active ? .semibold : .medium))
                    .lineLimit(1)
            }
            .foregroundStyle(active ? .white : .white.opacity(0.74))
            .padding(.horizontal, 8.5)
            .padding(.vertical, 5)
            .background {
                Capsule().fill(active ? tint.opacity(0.32) : Color.white.opacity(0.065))
            }
            .overlay {
                Capsule().strokeBorder(active ? tint.opacity(0.65) : Color.white.opacity(0.10), lineWidth: 0.75)
            }
        }
        .buttonStyle(.plain)
        .fixedSize(horizontal: true, vertical: false)
    }

    private var nowNavButton: some View {
        Button {
            jumpToNow()
        } label: {
            HStack(spacing: 4) {
                Circle().fill(Color.red).frame(width: 5.5, height: 5.5)
                Text("Now")
                    .font(.caption2.weight(.bold))
                    .lineLimit(1)
            }
            .foregroundStyle(.white)
            .padding(.horizontal, 9)
            .padding(.vertical, 5)
            .background { Capsule().fill(Color.red.opacity(0.32)) }
            .overlay { Capsule().strokeBorder(Color.red.opacity(0.65), lineWidth: 0.75) }
        }
        .buttonStyle(.plain)
        .fixedSize(horizontal: true, vertical: false)
        .help("Jump to Current Live Time")
    }

    private func playingNavButton(rowIdx: Int) -> some View {
        Button {
            jumpToPlayingRow(rowIdx, animated: true)
        } label: {
            HStack(spacing: 4) {
                Image(systemName: "play.tv.fill")
                    .font(.system(size: 9.5, weight: .bold))
                Text("Playing")
                    .font(.caption2.weight(.bold))
                    .lineLimit(1)
            }
            .foregroundStyle(.cyan)
            .padding(.horizontal, 9)
            .padding(.vertical, 5)
            .background { Capsule().fill(Color.cyan.opacity(0.18)) }
            .overlay { Capsule().strokeBorder(Color.cyan.opacity(0.55), lineWidth: 0.75) }
        }
        .buttonStyle(.plain)
        .fixedSize(horizontal: true, vertical: false)
        .help("Jump to Currently Playing Channel & Live Time")
    }

    private var guideCompactFilterMenu: some View {
        let hasActiveFilter = app.preferences.groupChannelVariants || onlyChannelsWithEPG
        return Menu {
            Toggle(
                "Group Duplicate Variants",
                systemImage: "square.stack",
                isOn: $app[preference: \.groupChannelVariants]
            )
            Toggle(
                "Has Guide Only",
                systemImage: "text.badge.checkmark",
                isOn: $onlyChannelsWithEPG
            )
            Divider()
            Button("Jump Back 24 Hours (-24h)", systemImage: "gobackward") {
                windowStart = windowStart.addingTimeInterval(-86_400)
            }
            Button("Jump Ahead 24 Hours (+24h)", systemImage: "goforward") {
                windowStart = windowStart.addingTimeInterval(86_400)
            }
        } label: {
            HStack(spacing: 4) {
                Image(systemName: "line.3.horizontal.decrease.circle")
                    .font(.system(size: 10, weight: .semibold))
                Text("Filter")
                    .font(.caption2.weight(.semibold))
                    .lineLimit(1)
                if hasActiveFilter {
                    Circle().fill(Color.cyan).frame(width: 5, height: 5)
                }
            }
            .foregroundStyle(hasActiveFilter ? .white : .white.opacity(0.78))
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .background {
                Capsule().fill(hasActiveFilter ? Color.accentColor.opacity(0.28) : Color.white.opacity(0.07))
            }
            .overlay {
                Capsule().strokeBorder(
                    hasActiveFilter ? Color.accentColor.opacity(0.55) : Color.white.opacity(0.10),
                    lineWidth: 0.75
                )
            }
        }
        .menuStyle(.button)
        .buttonStyle(.borderless)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("Guide Filters & 24-Hour Jumps")
    }

    private func timeNavPill(_ title: String, action: @escaping () -> Void) -> some View {
        Button(title, action: action)
            .font(.caption2.monospacedDigit().weight(.semibold))
            .lineLimit(1)
            .foregroundStyle(.white.opacity(0.78))
            .padding(.horizontal, 7.5)
            .padding(.vertical, 5)
            .background { Capsule().fill(Color.white.opacity(0.07)) }
            .buttonStyle(.plain)
            .fixedSize(horizontal: true, vertical: false)
    }

    private func jumpToNow() {
        let now = Date()
        windowStart = Self.roundDownToHalfHour(now.addingTimeInterval(-1800))
        let targetX = max(0, xOffset(for: now) - 110)
        prismAnimate(reduceMotion, .easeOut(duration: 0.2)) {
            scrollPosition.scrollTo(x: targetX)
        }
    }

    private func jumpToPlayingRow(_ rowIdx: Int, animated: Bool) {
        let now = Date()
        windowStart = Self.roundDownToHalfHour(now.addingTimeInterval(-1800))
        let targetX = max(0, xOffset(for: now) - 140)
        let targetY = max(0, CGFloat(rowIdx) * rowHeight - rowHeight * 2.5)
        if animated {
            prismAnimate(reduceMotion, .easeOut(duration: 0.24)) {
                scrollPosition.scrollTo(point: CGPoint(x: targetX, y: targetY))
            }
        } else {
            scrollPosition.scrollTo(point: CGPoint(x: targetX, y: targetY))
        }
    }

    // MARK: - True 2D Sticky Matrix (Pinned Left Channels + Sticky Top Time Ruler + Virtualized Rows)

    private var stickyMatrixView: some View {
        let channels = channelsToShow
        let totalGridHeight = max(CGFloat(channels.count) * rowHeight, 1)
        let activeRowIdx = playingRowIndex(in: channels)

        return GeometryReader { geo in
            let viewportH = max(geo.size.height - headerHeight - 1, 1)
            let viewportW = max(geo.size.width - channelColumnWidth - 1, 1)

            // Virtualized visible row range (O(1) mounted rows across all 8,426 channels!)
            let rawFirst = Int(floor(scrollOffset.y / rowHeight)) - 3
            let rawLast = Int(ceil((scrollOffset.y + viewportH) / rowHeight)) + 3
            let firstRow = max(0, min(channels.count - 1, rawFirst))
            let lastRow = max(firstRow, min(channels.count - 1, rawLast))
            let visibleRange = firstRow...lastRow

            TimelineView(.periodic(from: .now, by: 30)) { context in
                let now = context.date
                VStack(spacing: 0) {
                    // Top Sticky Row: Static Corner + Synchronized Horizontal Time Ruler
                    HStack(spacing: 0) {
                        HStack(spacing: 6) {
                            Text("CHANNELS")
                                .font(.system(size: 9.5, weight: .bold, design: .rounded))
                                .tracking(0.8)
                                .foregroundStyle(.white.opacity(0.48))
                            Spacer()
                            Text("\(channels.count)")
                                .font(.caption2.monospacedDigit().weight(.semibold))
                                .foregroundStyle(.cyan.opacity(0.9))
                                .padding(.horizontal, 6)
                                .padding(.vertical, 1.5)
                                .background { Capsule().fill(Color.cyan.opacity(0.14)) }
                        }
                        .padding(.horizontal, 12)
                        .frame(width: channelColumnWidth, height: headerHeight)
                        .background(Self.railSurface)

                        Rectangle()
                            .fill(Color.white.opacity(0.08))
                            .frame(width: 1, height: headerHeight)

                        // Sticky Horizontal Time Ruler synchronized to -scrollOffset.x
                        ZStack(alignment: .leading) {
                            timeRulerTrack(now: now)
                                .offset(x: -scrollOffset.x)
                        }
                        .frame(width: viewportW, height: headerHeight, alignment: .leading)
                        .clipped()
                        .background(Self.railSurface)
                    }

                    Rectangle()
                        .fill(Color.white.opacity(0.08))
                        .frame(height: 1)

                    // Main Body: Pinned Left Channel Column + Free 2D Program Grid
                    HStack(alignment: .top, spacing: 0) {
                        // Pinned Left Column synchronized to -scrollOffset.y
                        ZStack(alignment: .topLeading) {
                            ForEach(visibleRange, id: \.self) { rowIdx in
                                pinnedChannelCell(channel: channels[rowIdx], isPlaying: rowIdx == activeRowIdx)
                                    .frame(width: channelColumnWidth, height: rowHeight)
                                    .offset(y: CGFloat(rowIdx) * rowHeight - scrollOffset.y)
                            }
                        }
                        .frame(width: channelColumnWidth, height: viewportH, alignment: .topLeading)
                        .clipped()
                        .background(Self.railSurface)

                        Rectangle()
                            .fill(Color.white.opacity(0.08))
                            .frame(width: 1, height: viewportH)

                        // Free 2D Scrollable Program Timeline Canvas
                        ScrollView([.horizontal, .vertical]) {
                            ZStack(alignment: .topLeading) {
                                // Subtle vertical half-hour gridlines
                                ForEach(halfHourSlots, id: \.self) { slot in
                                    Rectangle()
                                        .fill(Color.white.opacity(0.04))
                                        .frame(width: 1, height: totalGridHeight)
                                        .offset(x: xOffset(for: slot))
                                }

                                // Virtualized program rows
                                ForEach(visibleRange, id: \.self) { rowIdx in
                                    programTimelineRow(channel: channels[rowIdx], isPlaying: rowIdx == activeRowIdx, now: now)
                                        .frame(width: timelineWidth, height: rowHeight, alignment: .leading)
                                        .offset(y: CGFloat(rowIdx) * rowHeight)
                                }

                                // Full-height red NOW indicator needle
                                nowIndicatorNeedle(height: totalGridHeight, now: now)
                            }
                            .frame(width: timelineWidth, height: totalGridHeight, alignment: .topLeading)
                        }
                        .scrollPosition($scrollPosition)
                        .onScrollGeometryChange(for: CGPoint.self) { geometry in
                            geometry.contentOffset
                        } action: { _, newOffset in
                            scrollOffset = newOffset
                        }
                        .task {
                            guard !didInitialAutoJump else { return }
                            didInitialAutoJump = true
                            try? await Task.sleep(for: .milliseconds(80))
                            guard !Task.isCancelled else { return }
                            if let rowIdx = playingRowIndex(in: channelsToShow) {
                                jumpToPlayingRow(rowIdx, animated: false)
                            } else {
                                jumpToNow()
                            }
                        }
                        .frame(width: viewportW, height: viewportH)
                        .background(Self.gridSurface)
                    }
                }
            }
        }
    }

    private func timeRulerTrack(now: Date) -> some View {
        let nowX = xOffset(for: now)
        let nowVisible = nowX >= 0 && nowX <= timelineWidth
        return ZStack(alignment: .leading) {
            ForEach(halfHourSlots, id: \.self) { slot in
                let x = xOffset(for: slot)
                let collidesWithNow = nowVisible && (x >= nowX - 74 && x <= nowX + 24)
                let clippedLeft = x < scrollOffset.x - 3
                HStack(spacing: 4) {
                    Rectangle()
                        .fill(Color.white.opacity(0.12))
                        .frame(width: 1, height: 12)
                    if !collidesWithNow && !clippedLeft {
                        Text(TimeFormatting.shortClock(slot))
                            .font(.caption2.monospacedDigit().weight(.semibold))
                            .foregroundStyle(.white.opacity(0.62))
                    }
                }
                .offset(x: x)
            }

            if nowX >= 0 && nowX <= timelineWidth {
                Text("NOW")
                    .font(.system(size: 8.5, weight: .bold, design: .rounded))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 5.5)
                    .padding(.vertical, 2)
                    .background { Capsule().fill(Color.red) }
                    .offset(x: max(2, nowX - 16))
            }
        }
        .frame(width: timelineWidth, height: headerHeight, alignment: .leading)
    }

    private func pinnedChannelCell(channel: StalkerChannel, isPlaying: Bool) -> some View {
        let badge = app.qualityBadge(for: channel)

        return Button {
            app.playChannel(channel)
            app.selectedSection = .liveTV
        } label: {
            HStack(spacing: 9) {
                CachedArtworkView(
                    urlString: channel.logo,
                    fallbackText: channel.name,
                    fallbackSymbol: "tv"
                )
                .frame(width: 38, height: 26)
                .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                .background {
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(Color.white.opacity(0.065))
                }

                VStack(alignment: .leading, spacing: 2.5) {
                    HStack(spacing: 5) {
                        if isPlaying {
                            Circle().fill(Color.cyan).frame(width: 5.5, height: 5.5)
                        }
                        Text(app.displayName(for: channel))
                            .font(.system(size: 12.5, weight: isPlaying ? .bold : .semibold))
                            .foregroundStyle(isPlaying ? .white : .white.opacity(0.9))
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }

                    HStack(spacing: 5) {
                        Text("#\(channel.number)")
                            .font(.system(size: 10, weight: .medium, design: .monospaced))
                            .foregroundStyle(.white.opacity(0.44))

                        if let badge {
                            QualityBadgePill(badge: badge)
                        }

                        if channel.supportsCatchup {
                            Image(systemName: "clock.arrow.trianglehead.counterclockwise.rotate.90")
                                .font(.system(size: 9))
                                .foregroundStyle(.white.opacity(0.5))
                        }
                    }
                }
                Spacer(minLength: 2)
            }
            .padding(.horizontal, 10)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            .background(isPlaying ? Color.accentColor.opacity(0.18) : Color.clear)
            .overlay(alignment: .bottom) {
                Rectangle().fill(Color.white.opacity(0.06)).frame(height: 0.75)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .contextMenu {
            Button("Watch Live", systemImage: "play.fill") {
                app.selectedSection = .liveTV
                app.playChannel(channel)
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
            Divider()
            Button("Link Guide...", systemImage: "calendar.badge.plus") {
                app.epgLinkTargetChannel = channel
            }
        }
    }

    private func programTimelineRow(channel: StalkerChannel, isPlaying: Bool, now: Date) -> some View {
        let programs = app.resolvedEPGPrograms(for: channel.id).filter { prog in
            prog.endTime > windowStart && prog.startTime < windowEnd
        }

        return ZStack(alignment: .leading) {
            if isPlaying {
                Rectangle()
                    .fill(Color.cyan.opacity(0.065))
            }
            if programs.isEmpty {
                // Pinned to the visible left edge of the timeline so the action is always reachable.
                Button {
                    app.epgLinkTargetChannel = channel
                } label: {
                    HStack(spacing: 5) {
                        Text("No guide data")
                            .foregroundStyle(.white.opacity(0.28))
                        Text("Link Guide...")
                            .foregroundStyle(.cyan.opacity(0.75))
                    }
                    .font(.caption2.weight(.medium))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Show this channel's schedule using another channel's guide data")
                .offset(x: max(0, scrollOffset.x) + 14)
            } else {
                ForEach(programs) { prog in
                    let clampedStart = max(prog.startTime, windowStart)
                    let clampedEnd = min(prog.endTime, windowEnd)
                    let startX = xOffset(for: clampedStart)
                    let width = max(40, CGFloat(clampedEnd.timeIntervalSince(clampedStart) / 60.0) * pixelsPerMinute - 4)
                    let stickyInset = CGFloat(
                        EPGProgramIndex.stickyLeadingInset(
                            blockStartX: Double(startX),
                            blockWidth: Double(width),
                            scrollOffsetX: Double(scrollOffset.x)
                        )
                    )
                    let isLive = prog.isLive(at: now)
                    let isPastArchive = prog.endTime <= now && channel.supportsCatchup && prog.isArchivable
                    let hasAlert = app.hasReminder(channelID: channel.id, programID: prog.id)

                    Button {
                        selectedChannelForProgram = channel
                        selectedProgram = prog
                    } label: {
                        VStack(alignment: .leading, spacing: 2.5) {
                            HStack(spacing: 4) {
                                if isLive {
                                    Circle().fill(Color.cyan).frame(width: 5, height: 5)
                                }
                                Text(prog.title)
                                    .font(.system(size: 12, weight: isLive ? .semibold : .medium))
                                    .foregroundStyle(isLive ? .white : .white.opacity(0.82))
                                    .lineLimit(1)
                                Spacer(minLength: 2)
                                if hasAlert {
                                    Image(systemName: "bell.fill")
                                        .font(.system(size: 9.5))
                                        .foregroundStyle(.orange)
                                } else if isPastArchive && width > 84 {
                                    Image(systemName: "clock.arrow.trianglehead.counterclockwise.rotate.90")
                                        .font(.system(size: 9))
                                        .foregroundStyle(.blue.opacity(0.85))
                                }
                            }

                            Text(TimeFormatting.timeRange(prog.startTime, prog.endTime))
                                .font(.system(size: 10, weight: .regular, design: .monospaced))
                                .foregroundStyle(isLive ? .white.opacity(0.68) : .white.opacity(0.42))
                                .lineLimit(1)

                            if isLive {
                                let frac = min(max(prog.progress(at: now), 0), 1)
                                ZStack(alignment: .leading) {
                                    Capsule().fill(Color.white.opacity(0.14))
                                    Rectangle()
                                        .fill(Color.cyan)
                                        .scaleEffect(x: max(0.02, frac), y: 1, anchor: .leading)
                                }
                                .frame(height: 2.5)
                                .clipShape(.capsule)
                            }
                        }
                        .padding(.leading, 9 + stickyInset)
                        .padding(.trailing, 9)
                        .padding(.vertical, 6)
                        .frame(width: width, height: rowHeight - 10, alignment: .leading)
                        .clipped()
                        .background {
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .fill(
                                    isLive
                                        ? AnyShapeStyle(LinearGradient(
                                            colors: [Color.accentColor.opacity(0.32), Color.cyan.opacity(0.16)],
                                            startPoint: .leading,
                                            endPoint: .trailing
                                        ))
                                        : AnyShapeStyle(hasAlert ? Color.orange.opacity(0.14) : Color.white.opacity(0.045))
                                )
                        }
                        .overlay {
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .strokeBorder(
                                    hasAlert
                                        ? Color.orange.opacity(0.75)
                                        : (isLive ? Color.cyan.opacity(0.60) : Color.white.opacity(0.07)),
                                    lineWidth: (isLive || hasAlert) ? 0.9 : 0.65
                                )
                        }
                    }
                    .buttonStyle(.plain)
                    .offset(x: startX + 2)
                }
            }
        }
        .overlay(alignment: .bottom) {
            Rectangle().fill(Color.white.opacity(0.06)).frame(height: 0.75)
        }
    }

    private func nowIndicatorNeedle(height: CGFloat, now: Date) -> some View {
        let nowX = xOffset(for: now)
        return Group {
            if nowX >= 0 && nowX <= timelineWidth {
                Rectangle()
                    .fill(Color.red.opacity(0.88))
                    .frame(width: 1.5, height: height)
                    .shadow(color: Color.red.opacity(0.6), radius: 4)
                    .offset(x: nowX)
                    .allowsHitTesting(false)
            }
        }
    }

    // MARK: - Search Results View

    private func guideSearchResultsView(query: String) -> some View {
        let hits = app.searchEPGPrograms(query: query, limit: 60)
        let now = Date()
        return Group {
            if hits.isEmpty {
                ContentUnavailableView(
                    "No Matching Programs",
                    systemImage: "calendar.badge.exclamationmark",
                    description: Text("No airing or upcoming programs matched \"\(query)\" across your loaded EPG.")
                )
            } else {
                ScrollView {
                    LazyVStack(spacing: 6) {
                        ForEach(hits, id: \.program.id) { entry in
                            let isLive = entry.program.isLive(at: now)
                            let isPastArchive = entry.program.endTime <= now && entry.channel.supportsCatchup
                            let isFuture = entry.program.startTime > now
                            let hasAlert = app.hasReminder(channelID: entry.channel.id, programID: entry.program.id)

                            HStack(spacing: 12) {
                                CachedArtworkView(
                                    urlString: entry.channel.logo,
                                    fallbackText: app.displayName(for: entry.channel),
                                    fallbackSymbol: "tv"
                                )
                                .frame(width: 44, height: 30)
                                .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                                .background { RoundedRectangle(cornerRadius: 6).fill(Color.white.opacity(0.06)) }

                                VStack(alignment: .leading, spacing: 3) {
                                    HStack(spacing: 6) {
                                        if isLive {
                                            Text("LIVE NOW")
                                                .font(.system(size: 8.5, weight: .bold, design: .rounded))
                                                .foregroundStyle(.white)
                                                .padding(.horizontal, 6)
                                                .padding(.vertical, 2)
                                                .background { Capsule().fill(Color.red) }
                                        } else if isPastArchive {
                                            Text("CATCH-UP")
                                                .font(.system(size: 8.5, weight: .bold, design: .rounded))
                                                .foregroundStyle(.white)
                                                .padding(.horizontal, 6)
                                                .padding(.vertical, 2)
                                                .background { Capsule().fill(Color.blue) }
                                        } else {
                                            Text("UPCOMING")
                                                .font(.system(size: 8.5, weight: .bold, design: .rounded))
                                                .foregroundStyle(.cyan)
                                                .padding(.horizontal, 6)
                                                .padding(.vertical, 2)
                                                .background { Capsule().fill(Color.cyan.opacity(0.18)) }
                                        }

                                        Text(entry.program.title)
                                            .font(.subheadline.weight(.semibold))
                                            .foregroundStyle(.white)
                                            .lineLimit(1)
                                    }

                                    HStack(spacing: 6) {
                                        Text("\(app.displayName(for: entry.channel)) (#\(entry.channel.number))")
                                            .font(.caption.weight(.medium))
                                            .foregroundStyle(.white.opacity(0.7))
                                        Text("·")
                                            .foregroundStyle(.white.opacity(0.35))
                                        Text("\(entry.program.startTime.formatted(.dateTime.weekday(.abbreviated).hour().minute())) - \(TimeFormatting.shortClock(entry.program.endTime))")
                                            .font(.caption.monospacedDigit())
                                            .foregroundStyle(.white.opacity(0.55))
                                    }

                                    if !entry.program.description.isEmpty {
                                        Text(entry.program.description)
                                            .font(.caption)
                                            .foregroundStyle(.white.opacity(0.45))
                                            .lineLimit(2)
                                    }
                                }

                                Spacer(minLength: 8)

                                HStack(spacing: 6) {
                                    if isFuture {
                                        Button {
                                            app.toggleReminder(program: entry.program, channel: entry.channel)
                                        } label: {
                                            Label(hasAlert ? "Alert Set" : "Notify", systemImage: hasAlert ? "bell.fill" : "bell")
                                                .font(.caption.weight(.semibold))
                                                .foregroundStyle(hasAlert ? .black : .white)
                                                .padding(.horizontal, 9)
                                                .padding(.vertical, 5)
                                                .background { Capsule().fill(hasAlert ? Color.orange : Color.white.opacity(0.10)) }
                                        }
                                        .buttonStyle(.plain)
                                    }

                                    if isLive {
                                        Button("Watch Live", systemImage: "play.fill") {
                                            app.playChannel(entry.channel)
                                            app.player.isTheatreMode = true
                                        }
                                        .prismGlassButton(prominent: true)
                                        .controlSize(.small)
                                    } else if isPastArchive {
                                        Button("Replay", systemImage: "clock.arrow.trianglehead.counterclockwise.rotate.90") {
                                            app.playCatchup(program: entry.program, channel: entry.channel)
                                        }
                                        .prismGlassButton(prominent: true)
                                        .controlSize(.small)
                                    } else {
                                        Button("Timeline") {
                                            windowStart = Self.roundDownToHalfHour(entry.program.startTime.addingTimeInterval(-1800))
                                            guideSearchQuery = ""
                                        }
                                        .prismGlassButton()
                                        .controlSize(.small)
                                    }
                                }
                            }
                            .padding(12)
                            .background {
                                RoundedRectangle(cornerRadius: 11, style: .continuous)
                                    .fill(Color.white.opacity(0.04))
                            }
                            .overlay {
                                RoundedRectangle(cornerRadius: 11, style: .continuous)
                                    .strokeBorder(Color.white.opacity(0.07), lineWidth: 0.75)
                            }
                        }
                    }
                    .padding(14)
                }
                .scrollEdgeEffectStyle(.soft, for: .top)
            }
        }
    }

    // MARK: - Program Detail Popover (with Kickoff Reminder + Multi-View)

    private func programDetailPopover(program: StalkerEPGProgram, channel: StalkerChannel?) -> some View {
        let now = Date()
        let isPast = program.endTime <= now
        let isLiveNow = program.isLive(at: now)
        let isFuture = program.startTime > now
        let hasAlert = channel.map { app.hasReminder(channelID: $0.id, programID: program.id) } ?? false

        return VStack(alignment: .leading, spacing: 11) {
            if let channel {
                HStack(spacing: 8) {
                    CachedArtworkView(urlString: channel.logo, fallbackText: channel.name, fallbackSymbol: "tv")
                        .frame(width: 30, height: 22)
                        .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
                    Text("\(app.displayName(for: channel)) · #\(channel.number)")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.white.opacity(0.7))
                        .lineLimit(1)
                }
            }

            Text(program.title)
                .font(.headline)
                .foregroundStyle(.white)

            Text(TimeFormatting.timeRange(program.startTime, program.endTime))
                .font(.caption.monospacedDigit())
                .foregroundStyle(.cyan.opacity(0.88))

            if !program.description.isEmpty {
                Text(program.description)
                    .font(.callout)
                    .foregroundStyle(.white.opacity(0.78))
                    .fixedSize(horizontal: false, vertical: true)
            }

            if let channel {
                Divider().overlay { Color.white.opacity(0.12) }

                GlassEffectContainer(spacing: 8) {
                    HStack(spacing: 8) {
                        if isPast && channel.supportsCatchup && program.isArchivable {
                            Button("Play Catch-Up", systemImage: "clock.arrow.trianglehead.counterclockwise.rotate.90") {
                                selectedProgram = nil
                                app.playCatchup(program: program, channel: channel)
                            }
                            .prismGlassButton(prominent: true)
                        } else if isFuture {
                            Button {
                                app.toggleReminder(program: program, channel: channel)
                            } label: {
                                Label(hasAlert ? "Cancel Alert" : "Notify at Start", systemImage: hasAlert ? "bell.slash.fill" : "bell.badge.fill")
                            }
                            .prismGlassButton(prominent: !hasAlert)

                            Button("Tune Live", systemImage: "play.fill") {
                                selectedProgram = nil
                                app.selectedSection = .liveTV
                                app.playChannel(channel)
                            }
                            .prismGlassButton()
                        } else {
                            Button("Watch Live", systemImage: "play.fill") {
                                selectedProgram = nil
                                app.playChannel(channel)
                                app.player.isTheatreMode = true
                            }
                            .prismGlassButton(prominent: true)

                            if isLiveNow && channel.supportsCatchup && program.isArchivable {
                                Button("Restart", systemImage: "arrow.counterclockwise") {
                                    selectedProgram = nil
                                    app.playCatchup(program: program, channel: channel)
                                }
                                .prismGlassButton()
                            }
                        }

                        Spacer()

                        Button {
                            selectedProgram = nil
                            app.assignToMultiView(channel: channel, slotIndex: nil, switchToSection: true)
                        } label: {
                            Image(systemName: "rectangle.split.2x2")
                        }
                        .prismGlassButton()
                        .accessibilityLabel("Open in Multi-View")
                        .help("Open in Multi-View")
                    }
                }
            }
        }
        .padding(16)
        .frame(width: 360)
        .background(Self.railSurface)
        .environment(\.colorScheme, .dark)
    }

    private func xOffset(for date: Date) -> CGFloat {
        CGFloat(date.timeIntervalSince(windowStart) / 60.0) * pixelsPerMinute
    }

    private static func roundDownToHalfHour(_ date: Date) -> Date {
        let seconds = floor(date.timeIntervalSince1970 / 1800.0) * 1800.0
        return Date(timeIntervalSince1970: seconds)
    }
}
