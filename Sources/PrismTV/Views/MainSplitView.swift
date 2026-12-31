import StalkerKit
import SwiftUI

struct MainSplitView: View {
    @Bindable var app: AppModel

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var columnVisibility: NavigationSplitViewVisibility = .automatic
    @State private var showAccountPopover: Bool = false
    @State private var showProfilePopover: Bool = false
    @State private var showCreateProfileAlert: Bool = false
    @State private var newProfileName: String = ""

    private var inTheatreMode: Bool {
        app.player.isTheatreMode && app.player.currentItem != nil
    }

    var body: some View {
        ZStack {
            NavigationSplitView(columnVisibility: $columnVisibility) {
                sidebar
                    .navigationSplitViewColumnWidth(min: 205, ideal: 235, max: 290)
            } detail: {
                detailContent
                    .overlay {
                        if app.activeVideoSurfacePlacement == .cornerDock {
                            InWindowMiniPlayerDock(app: app)
                        }
                    }
            }
            .searchable(
                text: $app.searchText,
                placement: .toolbar,
                prompt: searchPrompt
            )
            .toolbar {
                toolbarItems
            }
            .toolbarVisibility(inTheatreMode ? .hidden : .visible, for: .windowToolbar)
            .opacity(inTheatreMode ? 0 : 1)
            .allowsHitTesting(!inTheatreMode)
            .accessibilityHidden(inTheatreMode)
            .overlay {
                // True edge-to-edge Cinema Theatre overlay when expanded or playing Movie/Series/Catch-Up.
                if inTheatreMode {
                    CinemaPlayerView(
                        app: app,
                        isEmbedded: false,
                        ownsVideoSurface: app.activeVideoSurfacePlacement == .theatre
                    )
                    .ignoresSafeArea()
                    .transition(.opacity)
                }
            }

            // Floating Live Kickoff Reminder Alert Banner (ad-hoc-safe guaranteed delivery)
            if let rem = app.activeReminderBanner {
                VStack {
                    HStack(spacing: 12) {
                        Image(systemName: "bell.badge.fill")
                            .font(.title3)
                            .foregroundStyle(.orange)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("STARTING SOON · \(rem.channelName)")
                                .font(.system(size: 10, weight: .bold, design: .rounded))
                                .tracking(0.6)
                                .foregroundStyle(.orange)
                            Text(rem.programTitle)
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(.white)
                                .lineLimit(1)
                        }
                        Spacer(minLength: 8)
                        GlassEffectContainer(spacing: 8) {
                            HStack(spacing: 8) {
                                Button("Tune Live", systemImage: "play.fill") {
                                    app.tuneReminder(rem)
                                }
                                .prismGlassButton(prominent: true)
                                .controlSize(.small)

                                Button("Multi-View", systemImage: "rectangle.split.2x2") {
                                    app.tuneReminder(rem, inMultiView: true)
                                }
                                .prismGlassButton()
                                .controlSize(.small)
                            }
                        }

                        Button("Dismiss", systemImage: "xmark") {
                            app.activeReminderBanner = nil
                        }
                        .labelStyle(.iconOnly)
                        .buttonStyle(.plain)
                        .foregroundStyle(.white.opacity(0.72))
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 11)
                    .frame(maxWidth: 640)
                    .prismGlassHUD(cornerRadius: 16)
                    .padding(.top, 16)
                    Spacer()
                }
                .transition(.move(edge: .top).combined(with: .opacity))
                .zIndex(70)
            }

            // Direct numeric channel tuner OSD when typing digits from idle Live TV view.
            if !app.numericChannelBuffer.isEmpty && app.player.currentItem == nil {
                VStack {
                    HStack {
                        Spacer()
                        HStack(spacing: 12) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("CH \(app.numericChannelBuffer)")
                                    .font(.system(size: 24, weight: .bold, design: .rounded).monospacedDigit())
                                    .foregroundStyle(.white)
                                Text(app.numericMatchedChannel?.name ?? "No matching channel")
                                    .font(.caption.weight(.medium))
                                    .foregroundStyle(.white.opacity(0.8))
                                    .lineLimit(1)
                            }
                            if let match = app.numericMatchedChannel {
                                CachedArtworkView(urlString: match.logo, fallbackText: match.name, fallbackSymbol: "tv")
                                    .frame(width: 42, height: 30)
                                    .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                            }
                        }
                        .padding(.horizontal, 16)
                        .padding(.vertical, 12)
                        .prismGlassHUD(cornerRadius: 16)
                    }
                    .padding(.top, 20)
                    .padding(.trailing, 20)
                    Spacer()
                }
                .allowsHitTesting(false)
                .zIndex(60)
            }
        }
        .modifier(PlayerKeyboardMonitor(app: app))
        .sheet(isPresented: $app.showingAddPortalSheet) {
            PortalEditorSheet(app: app, existingPortal: nil)
        }
        .sheet(item: $app.editingPortal) { portal in
            PortalEditorSheet(app: app, existingPortal: portal)
        }
        .sheet(item: $app.selectedVODForDetail) { vod in
            VODDetailSheet(app: app, item: vod)
        }
        .sheet(item: $app.catchupBrowserChannel) { channel in
            CatchupArchiveSheet(app: app, channel: channel)
        }
        .sheet(isPresented: $app.showingGlobalSearch) {
            GlobalSearchSheet(app: app)
        }
        .sheet(isPresented: $app.showingParentalPinSheet) {
            ParentalPinSheet(app: app)
        }
        .sheet(isPresented: $app.showingOnlineSubtitlesSheet) {
            OnlineSubtitleSearchSheet(app: app)
        }
        .sheet(item: $app.epgLinkTargetChannel) { channel in
            EPGLinkSheet(app: app, channel: channel)
        }
        .alert("New Viewer Profile", isPresented: $showCreateProfileAlert) {
            TextField("Profile Name (e.g. Kids, Cricket)", text: $newProfileName)
            Button("Create Standard") {
                let name = newProfileName
                newProfileName = ""
                Task { await app.createProfile(name: name, icon: "person.crop.circle.fill", enforceKidsSafe: false) }
            }
            Button("Create Family-Safe") {
                let name = newProfileName
                newProfileName = ""
                Task { await app.createProfile(name: name, icon: "figure.2.and.child.holdinghands", enforceKidsSafe: true) }
            }
            Button("Cancel", role: .cancel) {
                newProfileName = ""
            }
        } message: {
            Text("Profiles keep Favorites, Bouquets, Watch History, and Hidden Groups separate. Family-Safe profiles automatically filter adult channels.")
        }
        .onChange(of: inTheatreMode) { _, active in
            if active {
                app.player.resolveMainAppWindow()?.makeFirstResponder(nil)
                Task { @MainActor in
                    await Task.yield()
                    if app.player.isTheatreMode && !app.player.showChannelDrawer {
                        app.player.resolveMainAppWindow()?.makeFirstResponder(nil)
                    }
                }
            }
        }
        .onChange(of: app.selectedSection) { oldSection, newSection in
            if newSection == .multiView,
               !app.multiView.hasActiveStreams,
               case .channel(let ch) = app.player.currentItem,
               !ch.isRadio {
                app.assignToMultiView(channel: ch, slotIndex: 0)
            } else if oldSection == .multiView,
                      newSection == .liveTV,
                      app.player.currentItem == nil,
                      app.multiView.hasActiveStreams,
                      let focusedChannel = app.multiView.orderedSlots.first(where: { $0.id == app.multiView.focusedSlotID })?.channel
                          ?? app.multiView.orderedSlots.first(where: { $0.channel != nil })?.channel {
                app.playChannel(focusedChannel)
            }
        }
        .preferredColorScheme(app.effectiveColorScheme)
    }

    // MARK: - Sidebar

    private var sidebar: some View {
        List(selection: $app.selectedSectionSelection) {
            Section("Browse") {
                ForEach([SidebarSection.home, .liveTV, .guide, .multiView, .movies, .series, .radio]) { section in
                    Label(section.title, systemImage: section.systemImage)
                        .badge(sidebarBadgeCount(for: section))
                        .tag(section)
                }
            }

            Section("Library") {
                ForEach([SidebarSection.favorites, .watchlist, .history]) { section in
                    Label(section.title, systemImage: section.systemImage)
                        .badge(sidebarBadgeCount(for: section))
                        .tag(section)
                }
            }

            Section("Profile") {
                Button {
                    showProfilePopover = true
                } label: {
                    HStack(spacing: 9) {
                        ZStack {
                            Circle()
                                .fill((app.activeProfile.enforceKidsSafeFilter ? Color.green : Color.cyan).opacity(0.18))
                                .frame(width: 26, height: 26)
                            Image(systemName: app.activeProfile.icon)
                                .font(.system(size: 12.5, weight: .semibold))
                                .foregroundStyle(app.activeProfile.enforceKidsSafeFilter ? .green : .cyan)
                        }
                        VStack(alignment: .leading, spacing: 1) {
                            Text(app.activeProfile.name)
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(.primary)
                                .lineLimit(1)
                            Text(app.activeProfile.enforceKidsSafeFilter ? "Family-Safe Active" : "Viewer Profile")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                        Spacer(minLength: 4)
                        Image(systemName: "chevron.up.chevron.down")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(.secondary)
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 6)
                    .background {
                        RoundedRectangle(cornerRadius: 9, style: .continuous)
                            .fill(Color.primary.opacity(0.06))
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .popover(isPresented: $showProfilePopover, arrowEdge: .trailing) {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Viewer Profiles")
                            .font(.caption.weight(.bold))
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 6)
                            .padding(.top, 2)

                        ForEach(app.profiles) { profile in
                            let selected = profile.id == app.activeProfile.id
                            Button {
                                showProfilePopover = false
                                Task { await app.selectProfile(profile.id) }
                            } label: {
                                HStack(spacing: 9) {
                                    Image(systemName: profile.icon)
                                        .font(.callout)
                                        .foregroundStyle(profile.enforceKidsSafeFilter ? .green : .cyan)
                                        .frame(width: 20)
                                    VStack(alignment: .leading, spacing: 1) {
                                        Text(profile.name)
                                            .font(.callout.weight(selected ? .semibold : .regular))
                                            .foregroundStyle(.primary)
                                        if profile.enforceKidsSafeFilter {
                                            Text("Family-Safe Filter")
                                                .font(.caption2)
                                                .foregroundStyle(.green)
                                        }
                                    }
                                    Spacer(minLength: 10)
                                    if selected {
                                        Image(systemName: "checkmark")
                                            .font(.caption.weight(.bold))
                                            .foregroundStyle(Color.accentColor)
                                    }
                                }
                                .padding(.horizontal, 8)
                                .padding(.vertical, 6)
                                .background {
                                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                                        .fill(selected ? Color.accentColor.opacity(0.16) : Color.clear)
                                }
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }

                        Divider()

                        Button {
                            showProfilePopover = false
                            newProfileName = ""
                            showCreateProfileAlert = true
                        } label: {
                            Label("New Profile...", systemImage: "person.badge.plus")
                                .font(.callout.weight(.medium))
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 5)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                    .padding(10)
                    .frame(width: 230)
                }
            }

            Section("Sources") {
                ForEach(app.portals) { portal in
                    let isActive = portal.id == app.activePortalID
                    Button {
                        Task { await app.connectToPortal(id: portal.id) }
                    } label: {
                        HStack(spacing: 8) {
                            Circle()
                                .fill(statusDotColor(for: portal.id))
                                .frame(width: 8, height: 8)
                            VStack(alignment: .leading, spacing: 1) {
                                HStack(spacing: 5) {
                                    Text(portal.displayName)
                                        .font(.subheadline.weight(isActive ? .semibold : .regular))
                                        .lineLimit(1)
                                    Text(portal.providerKind.shortBadge)
                                        .font(.system(size: 8.5, weight: .bold, design: .rounded))
                                        .foregroundStyle(.secondary)
                                        .padding(.horizontal, 4)
                                        .padding(.vertical, 1)
                                        .background {
                                            Capsule().fill(Color.primary.opacity(0.08))
                                        }
                                }
                                Text(portal.identitySubtitle)
                                    .font(.caption2.monospaced())
                                    .foregroundStyle(.tertiary)
                                    .lineLimit(1)
                            }
                            Spacer()
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .contextMenu {
                        Button("Connect", systemImage: "bolt.horizontal.fill") {
                            Task { await app.connectToPortal(id: portal.id) }
                        }
                        Button("Edit Source...", systemImage: "pencil") {
                            app.editingPortal = portal
                        }
                        Divider()
                        Button("Delete Source", systemImage: "trash", role: .destructive) {
                            Task { await app.deletePortal(id: portal.id) }
                        }
                    }
                }

                Button("Add IPTV Source", systemImage: "plus.circle") {
                    app.showingAddPortalSheet = true
                }
                .buttonStyle(.plain)
                .foregroundStyle(Color.accentColor)
            }
        }
        .listStyle(.sidebar)
        .navigationTitle("PrismTV")
    }

    // MARK: - Detail Routing

    @ViewBuilder
    private var detailContent: some View {
        VStack(spacing: 0) {
            if let banner = app.statusBannerError {
                HStack(spacing: 10) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                    Text(banner)
                        .font(.callout)
                        .lineLimit(2)
                    Spacer()
                    if let activeID = app.activePortalID {
                        Button("Reconnect") {
                            Task { await app.connectToPortal(id: activeID) }
                        }
                        .controlSize(.small)
                    }
                    Button("Dismiss", systemImage: "xmark") {
                        app.statusBannerError = nil
                    }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.plain)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
                .background { Color.orange.opacity(0.14) }
                Divider()
            }

            if app.portals.isEmpty {
                WelcomeEmptyView {
                    app.showingAddPortalSheet = true
                }
            } else {
                switch app.selectedSection {
                case .home:
                    HomeDiscoveryView(app: app)
                case .liveTV:
                    LiveTVView(app: app)
                case .guide:
                    EPGGuideView(app: app)
                case .multiView:
                    MultiViewGridView(app: app)
                case .movies:
                    VODGridView(app: app, kind: .movies)
                case .series:
                    VODGridView(app: app, kind: .series)
                case .radio:
                    RadioView(app: app)
                case .favorites:
                    FavoritesView(app: app)
                case .watchlist:
                    WatchlistView(app: app)
                case .history:
                    HistoryView(app: app)
                }
            }
        }
        .navigationTitle(app.selectedSection.title)
        .navigationSubtitle(activePortalSubtitle)
    }

    // MARK: - Toolbar

    @ToolbarContentBuilder
    private var toolbarItems: some ToolbarContent {
        if let portal = app.activePortal {
            ToolbarItem(placement: .automatic) {
                Button {
                    showAccountPopover.toggle()
                } label: {
                    HStack(spacing: 6) {
                        Circle()
                            .fill(statusDotColor(for: portal.id))
                            .frame(width: 7, height: 7)
                        Text(app.connectionStatus.label)
                            .font(.caption.weight(.medium))
                            .foregroundStyle(.secondary)
                        if let exp = portal.accountInfo?.expirationDate?.nilIfBlank {
                            Text("· Exp \(exp)")
                                .font(.caption)
                                .foregroundStyle(.tertiary)
                                .lineLimit(1)
                        }
                    }
                    .padding(.horizontal, 6)
                }
                .help("Portal & Account Info")
                .popover(isPresented: $showAccountPopover) {
                    portalAccountPopover(portal: portal)
                }
            }

            ToolbarSpacer(.fixed)
        }

        ToolbarItemGroup(placement: .automatic) {
            Button("Global Search", systemImage: "sparkle.magnifyingglass") {
                app.showingGlobalSearch = true
            }
            .disabled(app.activePortalID == nil)
            .help("Global Search Across All Content (Cmd+K)")

            if app.preferences.parentalLockEnabled {
                Button(
                    app.isParentalUnlockedForSession ? "Lock Restricted Categories" : "Unlock Restricted Categories",
                    systemImage: app.isParentalUnlockedForSession ? "lock.open.fill" : "lock.fill"
                ) {
                    app.showingParentalPinSheet = true
                }
                .help(app.isParentalUnlockedForSession ? "Parental Controls Unlocked" : "Parental Controls Locked")
            }

            if app.player.currentItem != nil {
                Button(
                    app.player.isTheatreMode ? "Exit Theatre" : "Theatre Player",
                    systemImage: "rectangle.inset.filled"
                ) {
                    withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.2)) {
                        app.player.isTheatreMode.toggle()
                    }
                }
                .help("Toggle Full-Window Theatre Player")
            }
        }

        ToolbarSpacer(.fixed)

        ToolbarItemGroup(placement: .automatic) {
            Button("Refresh Catalog", systemImage: "arrow.clockwise") {
                Task { await app.refreshAllCatalogs() }
            }
            .disabled(app.activePortalID == nil || app.isLoadingLive)
            .help("Refresh Catalog (Cmd+R)")

            Button("Add IPTV Source", systemImage: "plus") {
                app.showingAddPortalSheet = true
            }
            .help("Add IPTV Source (Cmd+N)")
        }
    }

    // MARK: - Helpers

    private func sidebarBadgeCount(for section: SidebarSection) -> Int {
        switch section {
        case .liveTV: return app.allLiveChannels.count
        case .multiView: return app.multiView.activeSlotCount
        case .watchlist: return app.watchlist.count(where: { app.activePortalID == nil || $0.portalID == app.activePortalID })
        default: return 0
        }
    }

    private var activePortalSubtitle: String {
        guard let portal = app.activePortal else { return "" }
        return "\(portal.displayName) · \(portal.modeDisplaySummary)"
    }

    private var searchPrompt: String {
        switch app.selectedSection {
        case .home: return "Filter sports & airing now..."
        case .liveTV, .guide, .multiView: return "Search channels or programs..."
        case .movies: return "Search movies..."
        case .series: return "Search series..."
        case .radio: return "Search radio stations..."
        case .favorites: return "Filter favorites..."
        case .watchlist: return "Filter My List..."
        case .history: return "Filter history..."
        }
    }

    private func statusDotColor(for portalID: UUID) -> Color {
        guard portalID == app.activePortalID else { return .secondary.opacity(0.4) }
        switch app.connectionStatus {
        case .connected: return .green
        case .connecting: return .orange
        case .failed: return .red
        case .idle: return .secondary
        }
    }

    private func portalAccountPopover(portal: StalkerPortal) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Circle()
                    .fill(statusDotColor(for: portal.id))
                    .frame(width: 9, height: 9)
                Text(portal.displayName)
                    .font(.headline)
                Spacer()
                Text(app.connectionStatus.label)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
            }

            Divider()

            Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 6) {
                accountRow("Provider", portal.providerKind.displayName)
                if let holder = portal.accountInfo?.holderName?.nilIfBlank {
                    accountRow("Account", holder)
                }
                if let exp = portal.accountInfo?.expirationDate?.nilIfBlank {
                    accountRow("Expires", exp)
                }
                if let activeC = portal.accountInfo?.activeConnections,
                   let maxC = portal.accountInfo?.maxConnections {
                    accountRow("Connections", "\(activeC) / \(maxC)")
                }
                if let tariff = portal.accountInfo?.tariffPlan?.nilIfBlank {
                    accountRow("Plan", tariff)
                }
                if let status = portal.accountInfo?.status?.nilIfBlank {
                    accountRow("Status", status)
                }
                if portal.providerKind == .stalker {
                    accountRow("MAC", portal.macAddress)
                }
                accountRow("Mode", portal.modeDisplaySummary)
                accountRow("Endpoint", portal.resolvedEndpointURL ?? portal.portalURL)
                accountRow(
                    "Catalog",
                    "\(app.allLiveChannels.count) live · \(max(0, app.liveCategories.count - 1)) groups · \(app.vodCategories.count) VOD"
                )
            }

            Divider()

            HStack {
                Button("Edit Portal...") {
                    showAccountPopover = false
                    app.editingPortal = portal
                }
                Spacer()
                Button("Reconnect") {
                    showAccountPopover = false
                    Task { await app.connectToPortal(id: portal.id) }
                }
                .buttonStyle(.borderedProminent)
            }
        }
        .padding(16)
        .frame(width: 390)
    }

    private func accountRow(_ key: String, _ value: String) -> some View {
        GridRow {
            Text(key)
                .font(.caption)
                .foregroundStyle(.secondary)
            Text(value)
                .font(.caption.monospaced())
                .lineLimit(2)
                .truncationMode(.middle)
                .textSelection(.enabled)
        }
    }
}
