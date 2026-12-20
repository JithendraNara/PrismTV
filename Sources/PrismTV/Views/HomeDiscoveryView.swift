import PrismTVCore
import StalkerKit
import SwiftUI

/// "On Now" live sports spotlight, kickoff alerts, airing highlights, bouquets, and saved Multi-View hub (Cmd+0).
struct HomeDiscoveryView: View {
    let app: AppModel

    @State private var showCreateBouquetAlert: Bool = false
    @State private var newBouquetName: String = ""

    private var filteredSports: [StalkerChannel] {
        let base = app.liveSportsOnNow
        let q = app.debouncedSearchText
        guard !q.isEmpty else { return base }
        return base.filter { ch in
            app.displayName(for: ch).localizedCaseInsensitiveContains(q)
                || ch.name.localizedCaseInsensitiveContains(q)
                || (app.currentProgram(for: ch.id)?.title.localizedCaseInsensitiveContains(q) ?? false)
        }
    }

    private var filteredAiring: [(channel: StalkerChannel, program: StalkerEPGProgram)] {
        let base = app.airingNowHighlights
        let q = app.debouncedSearchText
        guard !q.isEmpty else { return base }
        return base.filter { item in
            app.displayName(for: item.channel).localizedCaseInsensitiveContains(q)
                || item.program.title.localizedCaseInsensitiveContains(q)
        }
    }

    private var heroChannel: StalkerChannel? {
        filteredSports.first ?? filteredAiring.first?.channel
    }

    private func upcomingReminders(at now: Date) -> [ProgramReminder] {
        app.reminders
            .filter { $0.endTime > now }
            .sorted { $0.startTime < $1.startTime }
    }

    /// Netflix/Plex-style row: only unfinished movies, episodes and catch-up programs.
    /// Live channels live in "Recent Channels" on the Continue Watching page.
    private var recentHistory: [WatchProgress] {
        Array(app.history.filter {
            $0.portalID == app.activePortalID
                && !WatchHistoryPolicy.isLiveChannelEntry($0)
                && !$0.isCompleted
        }.prefix(12))
    }

    private var recentWatchlist: [WatchlistItem] {
        Array(
            app.watchlist.filter { entry in
                app.activePortalID == nil || entry.portalID == app.activePortalID
            }.prefix(10)
        )
    }

    var body: some View {
        ScrollView {
            TimelineView(.periodic(from: .now, by: 30)) { context in
                let now = context.date
                let activeReminders = upcomingReminders(at: now)
                VStack(alignment: .leading, spacing: 26) {
                    if let featured = heroChannel {
                        featuredMatchHero(channel: featured)
                    } else {
                        compactStatusHeader
                    }

                    if !activeReminders.isEmpty {
                        kickoffRemindersSection(reminders: activeReminders, now: now)
                    }

                    if !filteredSports.isEmpty {
                        sportsRailSection(now: now)
                    }

                    bouquetsAndLayoutsSection

                    if !recentHistory.isEmpty {
                        continueWatchingSection
                    }

                    if !recentWatchlist.isEmpty {
                        myListSection
                    }

                    if !filteredAiring.isEmpty {
                        airingNowSection(now: now)
                    } else if filteredSports.isEmpty && recentHistory.isEmpty && recentWatchlist.isEmpty {
                        ContentUnavailableView {
                            Label("Nothing Tuned Yet", systemImage: "sparkles.tv")
                        } description: {
                            Text("Connect to your IPTV source or browse Live TV to populate On Now highlights.")
                        } actions: {
                            Button("Browse Live TV") {
                                app.selectedSection = .liveTV
                            }
                            .buttonStyle(.borderedProminent)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 48)
                    }
                }
                .padding(.horizontal, 24)
                .padding(.vertical, 20)
            }
        }
        .scrollEdgeEffectStyle(.soft, for: .top)
        .background(Color(red: 0.04, green: 0.05, blue: 0.08))
        .environment(\.colorScheme, .dark)
        .alert("New Channel Bouquet", isPresented: $showCreateBouquetAlert) {
            TextField("Bouquet Name (e.g. Match Day 4K)", text: $newBouquetName)
            Button("Create") {
                if let created = app.createBouquet(name: newBouquetName) {
                    app.selectedLiveCategoryID = AppModel.bouquetCategoryID(created.id)
                    app.selectedSection = .liveTV
                }
                newBouquetName = ""
            }
            Button("Cancel", role: .cancel) {
                newBouquetName = ""
            }
        } message: {
            Text("Group your favorite channels into a custom ordered list.")
        }
    }

    // MARK: - Featured Live Match-Day Hero

    private func featuredMatchHero(channel: StalkerChannel) -> some View {
        let program = app.currentProgram(for: channel.id)
        let health = app.healthRecord(for: channel.id)
        let isFav = app.isFavorite(kind: .liveTV, itemID: channel.id)
        let healthyCount = app.activeHealthMap.values.filter { $0.status == .healthy }.count

        return ZStack(alignment: .leading) {
            LinearGradient(
                stops: [
                    .init(color: Color(red: 0.08, green: 0.11, blue: 0.20), location: 0.0),
                    .init(color: Color(red: 0.05, green: 0.07, blue: 0.13), location: 0.58),
                    .init(color: Color(red: 0.04, green: 0.05, blue: 0.09), location: 1.0),
                ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            .overlay(alignment: .trailing) {
                RadialGradient(
                    colors: [Color.accentColor.opacity(0.24), Color.clear],
                    center: .trailing,
                    startRadius: 20,
                    endRadius: 340
                )
            }

            VStack(alignment: .leading, spacing: 16) {
                // Top telemetry & quick studio actions row
                HStack(spacing: 10) {
                    HStack(spacing: 6) {
                        Circle()
                            .fill(Color.red)
                            .frame(width: 7, height: 7)
                        Text("ON NOW · MATCH DAY")
                            .font(.system(size: 10, weight: .heavy, design: .rounded))
                            .tracking(0.8)
                            .foregroundStyle(.white)
                    }
                    .padding(.horizontal, 9)
                    .padding(.vertical, 4)
                    .background(Color.red.opacity(0.24), in: .capsule)

                    if let portal = app.activePortal {
                        Text(portal.displayName)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.white.opacity(0.8))
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3.5)
                            .background(Color.white.opacity(0.10), in: .capsule)
                    }

                    Text("\(app.visibleLiveChannels.count) channels · \(app.epgByChannel.count) EPG\(healthyCount > 0 ? " · \(healthyCount) healthy" : "")")
                        .font(.caption)
                        .foregroundStyle(.white.opacity(0.55))
                        .lineLimit(1)

                    Spacer(minLength: 8)

                    GlassEffectContainer(spacing: 8) {
                        HStack(spacing: 8) {
                            if app.isScanningHealth {
                                HStack(spacing: 6) {
                                    ProgressView()
                                        .controlSize(.small)
                                        .tint(.white)
                                    Text("Scanning \(app.healthScanCompletedCount)/\(app.healthScanTotalCount)")
                                        .font(.caption.monospacedDigit().weight(.medium))
                                    Button("Stop") {
                                        app.stopHealthScan()
                                    }
                                    .controlSize(.small)
                                }
                                .padding(.horizontal, 10)
                                .padding(.vertical, 5)
                                .prismGlassCapsule(interactive: false)
                            } else if !filteredSports.isEmpty {
                                Button {
                                    app.startHealthScan(channels: filteredSports)
                                } label: {
                                    Label("Scan Sports Quality", systemImage: "waveform.path.ecg")
                                        .font(.caption.weight(.semibold))
                                }
                                .prismGlassButton()
                                .help("Probe sports channels sequentially for real latency and resolution")
                            }

                            Button {
                                app.selectedSection = .multiView
                            } label: {
                                Label("Multi-View Studio", systemImage: "rectangle.split.2x2")
                                    .font(.caption.weight(.semibold))
                            }
                            .prismGlassButton()
                        }
                    }
                }

                // Spotlight Content
                HStack(alignment: .center, spacing: 18) {
                    CachedArtworkView(
                        urlString: channel.logo,
                        fallbackText: app.displayName(for: channel),
                        fallbackSymbol: "sportscourt.fill"
                    )
                    .frame(width: 96, height: 68)
                    .padding(10)
                    .background(Color.white.opacity(0.08), in: .rect(cornerRadius: 14, style: .continuous))
                    .overlay {
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .strokeBorder(Color.white.opacity(0.14), lineWidth: 1)
                    }

                    VStack(alignment: .leading, spacing: 6) {
                        HStack(spacing: 8) {
                            Text(app.displayName(for: channel))
                                .font(.system(size: 24, weight: .bold, design: .rounded))
                                .foregroundStyle(.white)
                                .lineLimit(1)

                            if let badge = app.qualityBadge(for: channel) {
                                QualityBadgePill(badge: badge, fontSize: 11)
                            }

                            if let ms = health?.latencyMs {
                                Text("\(ms)ms")
                                    .font(.caption2.monospacedDigit().weight(.semibold))
                                    .foregroundStyle(.green)
                                    .padding(.horizontal, 7)
                                    .padding(.vertical, 2.5)
                                    .background(Color.green.opacity(0.18), in: .capsule)
                            }
                        }

                        if let program {
                            Text(program.title)
                                .font(.headline.weight(.medium))
                                .foregroundStyle(.white.opacity(0.88))
                                .lineLimit(1)

                            HStack(spacing: 10) {
                                ProgressView(value: program.progress())
                                    .tint(.cyan)
                                    .frame(maxWidth: 260)
                                Text(TimeFormatting.timeRange(program.startTime, program.endTime))
                                    .font(.caption.monospacedDigit())
                                    .foregroundStyle(.white.opacity(0.58))
                            }
                        } else {
                            Text("Featured Live Sports Broadcast · Ch \(channel.number)")
                                .font(.callout)
                                .foregroundStyle(.white.opacity(0.65))
                        }

                        GlassEffectContainer(spacing: 10) {
                            HStack(spacing: 10) {
                                Button {
                                    app.selectedSection = .liveTV
                                    app.playChannel(channel)
                                } label: {
                                    Label("Watch Live", systemImage: "play.fill")
                                        .font(.callout.weight(.semibold))
                                }
                                .prismGlassButton(prominent: true)

                                Button {
                                    app.assignToMultiView(channel: channel, slotIndex: nil, switchToSection: true)
                                } label: {
                                    Label("Add to Multi-View", systemImage: "rectangle.split.2x2")
                                        .font(.callout.weight(.medium))
                                }
                                .prismGlassButton()

                                Button {
                                    app.toggleFavorite(channel: channel)
                                } label: {
                                    Label(isFav ? "Favorited" : "Favorite", systemImage: isFav ? "star.fill" : "star")
                                        .font(.callout.weight(.medium))
                                }
                                .prismGlassButton()
                            }
                        }
                        .padding(.top, 4)
                    }

                    Spacer(minLength: 0)
                }
            }
            .padding(20)
        }
        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .strokeBorder(Color.white.opacity(0.12), lineWidth: 1)
        }
    }

    private var compactStatusHeader: some View {
        HStack(alignment: .center, spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 8) {
                    Text("On Now")
                        .font(.system(size: 26, weight: .bold, design: .rounded))
                        .foregroundStyle(.white)
                    if let portal = app.activePortal {
                        Text(portal.displayName)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.white.opacity(0.75))
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(Color.white.opacity(0.10), in: .capsule)
                    }
                }
                Text("\(app.visibleLiveChannels.count) live channels · \(app.epgByChannel.count) EPG feeds")
                    .font(.callout)
                    .foregroundStyle(.white.opacity(0.6))
            }
            Spacer()
            Button {
                app.selectedSection = .multiView
            } label: {
                Label("Open Multi-View", systemImage: "rectangle.split.2x2")
            }
            .prismGlassButton(prominent: true)
        }
        .padding(18)
        .background(Color.white.opacity(0.05), in: .rect(cornerRadius: 16, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(Color.white.opacity(0.10), lineWidth: 1)
        }
    }

    // MARK: - Upcoming Kickoff Reminders Strip

    private func kickoffRemindersSection(reminders: [ProgramReminder], now: Date) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label("Upcoming Kickoff Alerts (\(reminders.count))", systemImage: "bell.badge.fill")
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(.amberAccent)
                Spacer()
                Button("Open TV Guide") {
                    app.selectedSection = .guide
                }
                .buttonStyle(.link)
                .font(.callout)
            }

            ScrollView(.horizontal) {
                LazyHStack(spacing: 12) {
                    ForEach(reminders) { rem in
                        kickoffReminderCard(rem, now: now)
                    }
                }
                .padding(.vertical, 2)
            }
            .scrollIndicators(.hidden)
        }
    }

    private func kickoffReminderCard(_ rem: ProgramReminder, now: Date) -> some View {
        let minsUntil = Int(ceil(rem.startTime.timeIntervalSince(now) / 60))
        let isUrgent = minsUntil <= 2
        let timingLabel = minsUntil <= 0
            ? "LIVE NOW"
            : (minsUntil < 60 ? "In \(minsUntil)m" : TimeFormatting.shortClock(rem.startTime))
        let badgeForeground: Color = isUrgent ? .black : .orange
        let badgeBackground: Color = isUrgent ? .orange : .orange.opacity(0.18)

        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Text(timingLabel)
                    .font(.caption2.monospacedDigit().weight(.bold))
                    .foregroundStyle(badgeForeground)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2.5)
                    .background(badgeBackground, in: .capsule)
                Text(rem.channelName)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.white.opacity(0.75))
                    .lineLimit(1)
                Spacer()
                Button {
                    app.removeReminder(id: rem.id)
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 9.5, weight: .bold))
                        .foregroundStyle(.white.opacity(0.45))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Remove reminder")
                .help("Remove reminder")
            }

            Text(rem.programTitle)
                .font(.callout.weight(.semibold))
                .foregroundStyle(.white)
                .lineLimit(1)

            HStack(spacing: 8) {
                Button {
                    app.tuneReminder(rem, inMultiView: false)
                } label: {
                    Label("Tune Live", systemImage: "play.fill")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)

                Button {
                    app.tuneReminder(rem, inMultiView: true)
                } label: {
                    Image(systemName: "rectangle.split.2x2")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .accessibilityLabel("Open in Multi-View")
                .help("Open in Multi-View")
            }
        }
        .padding(12)
        .frame(width: 248)
        .background(Color.orange.opacity(0.08), in: .rect(cornerRadius: 14, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(Color.orange.opacity(0.28), lineWidth: 1)
        }
    }

    // MARK: - Sports & Events Rail

    private func sportsRailSection(now: Date) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label("Sports & Live Events", systemImage: "sportscourt.fill")
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(.white)
                Spacer()
                Button("All Live Channels") {
                    app.selectedSection = .liveTV
                }
                .buttonStyle(.link)
                .font(.callout)
            }

            ScrollView(.horizontal) {
                LazyHStack(spacing: 14) {
                    ForEach(filteredSports) { channel in
                        OnNowChannelCard(
                            channel: channel,
                            displayTitle: app.displayName(for: channel),
                            program: app.currentProgram(for: channel.id),
                            health: app.healthRecord(for: channel.id),
                            isFavorite: app.isFavorite(kind: .liveTV, itemID: channel.id),
                            now: now,
                            onWatch: {
                                app.selectedSection = .liveTV
                                app.playChannel(channel)
                            },
                            onAddMultiView: {
                                app.assignToMultiView(channel: channel, slotIndex: nil, switchToSection: true)
                            },
                            onToggleFavorite: {
                                app.toggleFavorite(channel: channel)
                            }
                        )
                    }
                }
                .padding(.vertical, 2)
            }
            .scrollIndicators(.hidden)
        }
    }

    // MARK: - Bouquets & Saved Multi-View Layouts

    private var bouquetsAndLayoutsSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label("My Bouquets & Multi-View Layouts", systemImage: "square.stack.3d.up.fill")
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(.white)
                Spacer()
                Button {
                    newBouquetName = ""
                    showCreateBouquetAlert = true
                } label: {
                    Label("New Bouquet", systemImage: "plus")
                }
                .controlSize(.small)
                .buttonStyle(.bordered)
            }

            if app.activeBouquets.isEmpty && app.activeMultiViewPresets.isEmpty {
                HStack(spacing: 12) {
                    Image(systemName: "folder.badge.plus")
                        .font(.title3)
                        .foregroundStyle(.white.opacity(0.5))
                    Text("Create custom channel bouquets in Live TV or save a Multi-View preset to launch your match-day wall in one click.")
                        .font(.callout)
                        .foregroundStyle(.white.opacity(0.6))
                    Spacer()
                }
                .padding(14)
                .background(Color.white.opacity(0.045), in: .rect(cornerRadius: 12, style: .continuous))
            } else {
                ScrollView(.horizontal) {
                    HStack(spacing: 10) {
                        ForEach(app.activeBouquets) { bouquet in
                            Button {
                                app.selectedLiveCategoryID = AppModel.bouquetCategoryID(bouquet.id)
                                app.selectedSection = .liveTV
                            } label: {
                                HStack(spacing: 8) {
                                    Image(systemName: bouquet.icon)
                                        .foregroundStyle(Color.accentColor)
                                    VStack(alignment: .leading, spacing: 1) {
                                        Text(bouquet.name)
                                            .font(.callout.weight(.semibold))
                                            .foregroundStyle(.white)
                                        Text("\(bouquet.channelIDs.count) channels")
                                            .font(.caption2)
                                            .foregroundStyle(.white.opacity(0.58))
                                    }
                                }
                                .padding(.horizontal, 14)
                                .padding(.vertical, 10)
                                .background(Color.white.opacity(0.06), in: .rect(cornerRadius: 12, style: .continuous))
                                .overlay {
                                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                                        .strokeBorder(Color.white.opacity(0.09), lineWidth: 1)
                                }
                            }
                            .buttonStyle(.plain)
                        }

                        ForEach(app.activeMultiViewPresets) { preset in
                            Button {
                                app.launchMultiViewPreset(preset)
                            } label: {
                                HStack(spacing: 8) {
                                    Image(systemName: "rectangle.split.2x2.fill")
                                        .foregroundStyle(.purple)
                                    VStack(alignment: .leading, spacing: 1) {
                                        Text(preset.name)
                                            .font(.callout.weight(.semibold))
                                            .foregroundStyle(.white)
                                        let activeSlots = preset.slotChannelIDs.compactMap { $0 }.count
                                        Text("Multi-View · \(activeSlots) tiles")
                                            .font(.caption2)
                                            .foregroundStyle(.white.opacity(0.58))
                                    }
                                }
                                .padding(.horizontal, 14)
                                .padding(.vertical, 10)
                                .background(Color.purple.opacity(0.14), in: .rect(cornerRadius: 12, style: .continuous))
                                .overlay {
                                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                                        .strokeBorder(Color.purple.opacity(0.32), lineWidth: 1)
                                }
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                .scrollIndicators(.hidden)
            }
        }
    }

    // MARK: - Continue Watching

    private var continueWatchingSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label("Continue Watching", systemImage: "clock.arrow.circlepath")
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(.white)
                Spacer()
                Button("See All") {
                    app.selectedSection = .history
                }
                .buttonStyle(.link)
                .font(.callout)
            }

            ScrollView(.horizontal) {
                LazyHStack(spacing: 12) {
                    ForEach(recentHistory) { item in
                        Button {
                            resumeHistoryItem(item)
                        } label: {
                            VStack(alignment: .leading, spacing: 8) {
                                ZStack(alignment: .bottomLeading) {
                                    CachedArtworkView(
                                        urlString: item.artworkURL,
                                        fallbackText: item.title,
                                        fallbackSymbol: item.kind == .liveTV ? "tv" : "film",
                                        contentMode: .fill,
                                        maxPixelSize: 120
                                    )
                                    .frame(width: 210, height: 112)
                                    .blur(radius: 18)
                                    .scaleEffect(1.15)
                                    .opacity(0.45)
                                    .overlay { Color.black.opacity(0.32) }

                                    CachedArtworkView(
                                        urlString: item.artworkURL,
                                        fallbackText: item.title,
                                        fallbackSymbol: item.kind == .liveTV ? "tv" : "film",
                                        contentMode: .fit,
                                        maxPixelSize: 320
                                    )
                                    .frame(width: 210, height: 112)

                                    if item.durationSeconds > 10 && item.progressFraction > 0.01 {
                                        ProgressView(value: item.progressFraction)
                                            .tint(Color.accentColor)
                                            .padding(.horizontal, 8)
                                            .padding(.bottom, 6)
                                    }
                                }
                                .frame(width: 210, height: 112)
                                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                                Text(item.title)
                                    .font(.callout.weight(.semibold))
                                    .foregroundStyle(.white)
                                    .lineLimit(1)
                                if let sub = item.subtitle?.nilIfBlank {
                                    Text(sub)
                                        .font(.caption)
                                        .foregroundStyle(.white.opacity(0.56))
                                        .lineLimit(1)
                                }
                            }
                            .frame(width: 210, alignment: .leading)
                            .padding(10)
                            .background(Color.white.opacity(0.055), in: .rect(cornerRadius: 14, style: .continuous))
                            .overlay {
                                RoundedRectangle(cornerRadius: 14, style: .continuous)
                                    .strokeBorder(Color.white.opacity(0.08), lineWidth: 1)
                            }
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .scrollIndicators(.hidden)
        }
    }

    // MARK: - My List Shelf

    private var myListSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label("My List", systemImage: "bookmark.fill")
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(.white)
                Spacer()
                Button("See All") {
                    app.selectedSection = .watchlist
                }
                .buttonStyle(.link)
                .font(.callout)
            }

            ScrollView(.horizontal) {
                LazyHStack(spacing: 12) {
                    ForEach(recentWatchlist) { entry in
                        let vod = entry.vodItem ?? StalkerVODItem(
                            id: entry.itemID,
                            name: entry.title,
                            posterURL: entry.posterURL,
                            backdropURL: entry.backdropURL,
                            year: entry.year,
                            genres: entry.genres,
                            ratingIMDB: entry.rating,
                            isSeries: entry.kind == .series,
                            sourceKind: entry.kind
                        )
                        Button {
                            app.selectedVODForDetail = vod
                        } label: {
                            VStack(alignment: .leading, spacing: 7) {
                                CachedArtworkView(
                                    urlString: entry.posterURL ?? entry.backdropURL,
                                    fallbackText: entry.title,
                                    fallbackSymbol: entry.kind == .series ? "play.square.stack" : "film",
                                    contentMode: .fill,
                                    maxPixelSize: 280
                                )
                                .frame(width: 126, height: 182)
                                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                                .overlay {
                                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                                        .strokeBorder(Color.white.opacity(0.12), lineWidth: 1)
                                }
                                Text(entry.title)
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.white)
                                    .lineLimit(1)
                                if let year = entry.year?.nilIfBlank {
                                    Text(year)
                                        .font(.caption2)
                                        .foregroundStyle(.white.opacity(0.55))
                                }
                            }
                            .frame(width: 126, alignment: .leading)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .scrollIndicators(.hidden)
        }
    }

    // MARK: - Airing Right Now (EPG Highlights)

    private func airingNowSection(now: Date) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label("Airing Right Now", systemImage: "dot.radiowaves.left.and.right")
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(.white)
                Spacer()
                Button("Open TV Guide") {
                    app.selectedSection = .guide
                }
                .buttonStyle(.link)
                .font(.callout)
            }

            LazyVGrid(columns: [GridItem(.adaptive(minimum: 380, maximum: 520), spacing: 12)], spacing: 12) {
                ForEach(filteredAiring, id: \.channel.id) { entry in
                    OnNowEPGCard(
                        channel: entry.channel,
                        displayTitle: app.displayName(for: entry.channel),
                        program: entry.program,
                        health: app.healthRecord(for: entry.channel.id),
                        now: now,
                        onWatch: {
                            app.selectedSection = .liveTV
                            app.playChannel(entry.channel)
                        },
                        onAddMultiView: {
                            app.assignToMultiView(channel: entry.channel, slotIndex: nil, switchToSection: true)
                        }
                    )
                }
            }
        }
    }

    private func resumeHistoryItem(_ entry: WatchProgress) {
        if let ch = entry.channel, !WatchHistoryPolicy.isLiveChannelEntry(entry) {
            app.catchupBrowserChannel = ch
        } else if let ch = entry.channel {
            app.selectedSection = .liveTV
            app.playChannel(ch)
        } else if let ep = entry.episode, let series = entry.vodItem {
            app.playEpisode(ep, series: series, resumeFrom: entry.isCompleted ? 0 : entry.positionSeconds)
        } else if let vod = entry.vodItem {
            app.playMovie(vod, resumeFrom: entry.isCompleted ? 0 : entry.positionSeconds)
        }
    }
}

private extension ShapeStyle where Self == Color {
    static var amberAccent: Color { Color(red: 1.0, green: 0.76, blue: 0.25) }
}

private struct OnNowChannelCard: View {
    let channel: StalkerChannel
    let displayTitle: String
    let program: StalkerEPGProgram?
    let health: ChannelHealthRecord?
    let isFavorite: Bool
    let now: Date
    let onWatch: () -> Void
    let onAddMultiView: () -> Void
    let onToggleFavorite: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                CachedArtworkView(urlString: channel.logo, fallbackText: displayTitle, fallbackSymbol: "sportscourt")
                    .frame(width: 48, height: 34)
                    .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))

                VStack(alignment: .leading, spacing: 2) {
                    Text(displayTitle)
                        .font(.callout.weight(.semibold))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                    HStack(spacing: 5) {
                        Text("#\(channel.number)")
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(.white.opacity(0.55))
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                        if let health {
                            healthPill(health)
                        }
                        if channel.streamServerCount > 1 {
                            Text("\(channel.streamServerCount) srv")
                                .font(.system(size: 9.5, weight: .semibold, design: .monospaced))
                                .foregroundStyle(.cyan)
                                .lineLimit(1)
                                .fixedSize(horizontal: true, vertical: false)
                                .padding(.horizontal, 5)
                                .padding(.vertical, 1)
                                .background(Color.cyan.opacity(0.16), in: .capsule)
                        }
                    }
                }

                Spacer(minLength: 4)

                Button(action: onToggleFavorite) {
                    Image(systemName: isFavorite ? "star.fill" : "star")
                        .font(.caption)
                        .foregroundStyle(isFavorite ? .yellow : .white.opacity(0.45))
                }
                .buttonStyle(.plain)
                .accessibilityLabel(isFavorite ? "Remove from Favorites" : "Add to Favorites")
                .help(isFavorite ? "Remove from Favorites" : "Add to Favorites")
            }

            if let program {
                VStack(alignment: .leading, spacing: 4) {
                    Text(program.title)
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.white.opacity(0.86))
                        .lineLimit(1)
                    HStack(spacing: 6) {
                        ProgressView(value: program.progress(at: now))
                            .tint(Color.accentColor)
                        Text(TimeFormatting.shortClock(program.endTime))
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(.white.opacity(0.52))
                    }
                }
            } else {
                Text("Live Sports Broadcast")
                    .font(.caption)
                    .foregroundStyle(.white.opacity(0.52))
            }

            HStack(spacing: 8) {
                Button(action: onWatch) {
                    Label("Watch", systemImage: "play.fill")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)

                Button(action: onAddMultiView) {
                    Label("Multi", systemImage: "rectangle.split.2x2")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .help("Send to Multi-View")
            }
        }
        .padding(13)
        .frame(width: 268)
        .background(Color.white.opacity(0.055), in: .rect(cornerRadius: 14, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(Color.white.opacity(0.09), lineWidth: 1)
        }
    }

    @ViewBuilder
    private func healthPill(_ rec: ChannelHealthRecord) -> some View {
        let color: Color = rec.status.indicatorColor
        HStack(spacing: 3) {
            Circle()
                .fill(color)
                .frame(width: 6, height: 6)
            if let res = rec.resolutionLabel {
                Text(res)
                    .font(.system(size: 9.5, weight: .bold))
            } else if let ms = rec.latencyMs {
                Text("\(ms)ms")
                    .font(.system(size: 9.5, weight: .medium, design: .monospaced))
            }
        }
        .foregroundStyle(color)
        .lineLimit(1)
        .fixedSize(horizontal: true, vertical: false)
        .padding(.horizontal, 5)
        .padding(.vertical, 1)
        .background(color.opacity(0.16), in: .capsule)
    }
}

private struct OnNowEPGCard: View {
    let channel: StalkerChannel
    let displayTitle: String
    let program: StalkerEPGProgram
    let health: ChannelHealthRecord?
    let now: Date
    let onWatch: () -> Void
    let onAddMultiView: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            CachedArtworkView(urlString: channel.logo, fallbackText: displayTitle, fallbackSymbol: "tv")
                .frame(width: 44, height: 32)
                .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 5) {
                    Text(displayTitle)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.white.opacity(0.65))
                        .lineLimit(1)
                        .truncationMode(.tail)
                    if let res = health?.resolutionLabel {
                        Text(res)
                            .font(.system(size: 9, weight: .bold))
                            .foregroundStyle(.green)
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                    }
                    Spacer(minLength: 4)
                    Text(TimeFormatting.timeRange(program.startTime, program.endTime))
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.white.opacity(0.48))
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                }

                Text(program.title)
                    .font(.callout.weight(.semibold))
                    .foregroundStyle(.white)
                    .lineLimit(1)

                ProgressView(value: program.progress(at: now))
                    .tint(Color.accentColor)
            }

            HStack(spacing: 4) {
                Button(action: onWatch) {
                    Image(systemName: "play.fill")
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .accessibilityLabel("Watch \(displayTitle)")
                .help("Watch \(displayTitle)")

                Button(action: onAddMultiView) {
                    Image(systemName: "rectangle.split.2x2")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .accessibilityLabel("Add \(displayTitle) to Multi-View")
                .help("Add to Multi-View")
            }
        }
        .padding(12)
        .background(Color.white.opacity(0.05), in: .rect(cornerRadius: 12, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(Color.white.opacity(0.08), lineWidth: 1)
        }
    }
}
