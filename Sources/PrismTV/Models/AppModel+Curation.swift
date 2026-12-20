import AetherEngine
import AppKit
import Foundation
import PrismTVCore
import StalkerKit

extension AppModel {
    // MARK: - Live Kickoff Reminders (Hybrid System Notification + In-App Alert Banner)

    func startReminderMonitor() {
        reminderMonitorTask?.cancel()
        reminderMonitorTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(15))
                guard !Task.isCancelled, let self else { break }
                self.evaluateDueReminders()
            }
        }
    }

    func evaluateDueReminders(now: Date = Date()) {
        var changed = false
        for idx in reminders.indices {
            if reminders[idx].isDue(at: now) {
                reminders[idx].firedAt = now
                activeReminderBanner = reminders[idx]
                NSSound(named: NSSound.Name("Glass"))?.play()
                changed = true
                break
            }
        }
        let cutoff = now.addingTimeInterval(-3600)
        let beforeCount = reminders.count
        reminders.removeAll { $0.endTime < cutoff }
        if changed || reminders.count != beforeCount {
            let snapshot = reminders
            Task { try? await store.saveReminders(snapshot) }
        }
    }

    func hasReminder(channelID: String, programID: String) -> Bool {
        guard let portalID = activePortalID else { return false }
        let id = ProgramReminder.makeID(portalID: portalID, channelID: channelID, programID: programID)
        return reminders.contains(where: { $0.id == id && $0.firedAt == nil })
    }

    func toggleReminder(program: StalkerEPGProgram, channel: StalkerChannel) {
        guard let portalID = activePortalID else { return }
        let id = ProgramReminder.makeID(portalID: portalID, channelID: channel.id, programID: program.id)
        if let idx = reminders.firstIndex(where: { $0.id == id }) {
            reminders.remove(at: idx)
            reminderNotifications.cancel(reminderID: id)
            player.flashOSD(symbol: "bell.slash", title: "Reminder Removed", subtitle: program.title)
        } else {
            let reminder = ProgramReminder(
                portalID: portalID,
                channelID: channel.id,
                channelName: displayName(for: channel),
                programID: program.id,
                programTitle: program.title,
                startTime: program.startTime,
                endTime: program.endTime,
                leadSeconds: 120
            )
            reminders.append(reminder)
            reminders.sort { $0.startTime < $1.startTime }
            reminderNotifications.schedule(reminder)
            player.flashOSD(
                symbol: "bell.badge.fill",
                title: "Kickoff Reminder Set",
                subtitle: "\(reminder.channelName) · \(TimeFormatting.shortClock(program.startTime))"
            )
        }
        let snapshot = reminders
        Task { try? await store.saveReminders(snapshot) }
    }

    func removeReminder(id: String) {
        reminders.removeAll { $0.id == id }
        reminderNotifications.cancel(reminderID: id)
        if activeReminderBanner?.id == id {
            activeReminderBanner = nil
        }
        let snapshot = reminders
        Task { try? await store.saveReminders(snapshot) }
    }

    func tuneReminder(_ reminder: ProgramReminder, inMultiView: Bool = false) {
        activeReminderBanner = nil
        Task { @MainActor in
            await tuneChannelByID(reminder.channelID, portalID: reminder.portalID, inMultiView: inMultiView)
        }
    }

    func tuneChannelByID(_ channelID: String, portalID: UUID, inMultiView: Bool = false) async {
        if activePortalID != portalID {
            await connectToPortal(id: portalID)
        }
        guard let ch = allLiveChannels.first(where: { $0.id == channelID }) else { return }
        if inMultiView {
            assignToMultiView(channel: ch, slotIndex: nil, switchToSection: true)
        } else {
            selectedSection = .liveTV
            playChannel(ch)
        }
    }

    // MARK: - Curation (Pin / Hide Categories & Channels)

    var activeCuration: PortalCuration {
        guard let id = activePortalID else { return PortalCuration() }
        return curationByPortal[id] ?? PortalCuration()
    }

    func isCategoryHidden(_ categoryID: String) -> Bool {
        activeCuration.hiddenCategoryIDs.contains(categoryID)
    }

    func isCategoryPinned(_ categoryID: String) -> Bool {
        activeCuration.pinnedCategoryIDs.contains(categoryID)
    }

    func isChannelHidden(_ channelID: String) -> Bool {
        activeCuration.hiddenChannelIDs.contains(channelID)
    }

    func toggleHideCategory(_ categoryID: String) {
        guard let portalID = activePortalID, categoryID != "*" else { return }
        var cur = curationByPortal[portalID] ?? PortalCuration()
        if cur.hiddenCategoryIDs.contains(categoryID) {
            cur.hiddenCategoryIDs.remove(categoryID)
        } else {
            cur.hiddenCategoryIDs.insert(categoryID)
            cur.pinnedCategoryIDs.removeAll { $0 == categoryID }
        }
        curationByPortal[portalID] = cur
        persistCuration()
    }

    func togglePinCategory(_ categoryID: String) {
        guard let portalID = activePortalID, categoryID != "*" else { return }
        var cur = curationByPortal[portalID] ?? PortalCuration()
        if let idx = cur.pinnedCategoryIDs.firstIndex(of: categoryID) {
            cur.pinnedCategoryIDs.remove(at: idx)
        } else {
            cur.pinnedCategoryIDs.insert(categoryID, at: 0)
            cur.hiddenCategoryIDs.remove(categoryID)
        }
        curationByPortal[portalID] = cur
        persistCuration()
    }

    func toggleHideChannel(_ channelID: String) {
        guard let portalID = activePortalID else { return }
        var cur = curationByPortal[portalID] ?? PortalCuration()
        if cur.hiddenChannelIDs.contains(channelID) {
            cur.hiddenChannelIDs.remove(channelID)
        } else {
            cur.hiddenChannelIDs.insert(channelID)
        }
        curationByPortal[portalID] = cur
        persistCuration()
    }

    func unhideAllForActivePortal() {
        guard let portalID = activePortalID else { return }
        var cur = curationByPortal[portalID] ?? PortalCuration()
        cur.hiddenCategoryIDs.removeAll()
        cur.hiddenChannelIDs.removeAll()
        curationByPortal[portalID] = cur
        persistCuration()
    }

    // MARK: - Custom Channel Rename & Bouquets

    func displayName(for channel: StalkerChannel) -> String {
        if let custom = activeCuration.customChannelNames[channel.id]?.nilIfBlank {
            return custom
        }
        return channel.name
    }

    func setCustomChannelName(channelID: String, name: String?) {
        guard let portalID = activePortalID else { return }
        var cur = curationByPortal[portalID] ?? PortalCuration()
        let cleaned = name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let originalName = allLiveChannels.first(where: { $0.id == channelID })?.name
        if cleaned.isEmpty || cleaned == originalName {
            cur.customChannelNames.removeValue(forKey: channelID)
        } else {
            cur.customChannelNames[channelID] = cleaned
        }
        curationByPortal[portalID] = cur
        persistCuration()
    }

    var activeBouquets: [CustomBouquet] {
        guard let id = activePortalID else { return [] }
        return bouquetsByPortal[id] ?? []
    }

    static func bouquetCategoryID(_ id: UUID) -> String {
        "bouquet:\(id.uuidString)"
    }

    func selectedBouquetID() -> UUID? {
        guard selectedLiveCategoryID.hasPrefix("bouquet:") else { return nil }
        let raw = String(selectedLiveCategoryID.dropFirst("bouquet:".count))
        return UUID(uuidString: raw)
    }

    @discardableResult
    func createBouquet(name: String, icon: String = "folder.fill", initialChannelID: String? = nil) -> CustomBouquet? {
        guard let portalID = activePortalID else { return nil }
        let cleaned = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return nil }
        var list = bouquetsByPortal[portalID] ?? []
        let bouquet = CustomBouquet(
            name: cleaned,
            icon: icon,
            channelIDs: initialChannelID.map { [$0] } ?? []
        )
        list.append(bouquet)
        bouquetsByPortal[portalID] = list
        persistBouquets()
        return bouquet
    }

    func renameBouquet(id: UUID, newName: String) {
        guard let portalID = activePortalID else { return }
        let cleaned = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return }
        var list = bouquetsByPortal[portalID] ?? []
        guard let idx = list.firstIndex(where: { $0.id == id }) else { return }
        list[idx].name = cleaned
        bouquetsByPortal[portalID] = list
        persistBouquets()
    }

    func deleteBouquet(id: UUID) {
        guard let portalID = activePortalID else { return }
        var list = bouquetsByPortal[portalID] ?? []
        list.removeAll { $0.id == id }
        bouquetsByPortal[portalID] = list
        if selectedLiveCategoryID == Self.bouquetCategoryID(id) {
            selectedLiveCategoryID = "*"
        }
        persistBouquets()
    }

    func isChannel(_ channelID: String, inBouquet bouquetID: UUID) -> Bool {
        activeBouquets.first(where: { $0.id == bouquetID })?.channelIDs.contains(channelID) ?? false
    }

    func toggleChannel(_ channelID: String, inBouquet bouquetID: UUID) {
        guard let portalID = activePortalID else { return }
        var list = bouquetsByPortal[portalID] ?? []
        guard let idx = list.firstIndex(where: { $0.id == bouquetID }) else { return }
        if let existing = list[idx].channelIDs.firstIndex(of: channelID) {
            list[idx].channelIDs.remove(at: existing)
        } else {
            list[idx].channelIDs.append(channelID)
        }
        bouquetsByPortal[portalID] = list
        persistBouquets()
    }

    func moveBouquetChannels(bouquetID: UUID, fromOffsets: IndexSet, toOffset: Int) {
        guard let portalID = activePortalID else { return }
        var list = bouquetsByPortal[portalID] ?? []
        guard let idx = list.firstIndex(where: { $0.id == bouquetID }) else { return }
        list[idx].channelIDs.move(fromOffsets: fromOffsets, toOffset: toOffset)
        bouquetsByPortal[portalID] = list
        persistBouquets()
    }

    // MARK: - Stream Health & Real Quality Scanner

    func healthRecord(for channelID: String, at date: Date = Date()) -> ChannelHealthRecord? {
        guard let portalID = activePortalID else { return nil }
        return channelHealthByPortal[portalID]?[channelID]?.freshened(at: date)
    }

    /// Freshened health map for the active portal (expired verdicts become `.unverified`).
    var activeHealthMap: [String: ChannelHealthRecord] {
        guard let portalID = activePortalID, let raw = channelHealthByPortal[portalID] else { return [:] }
        let now = Date()
        return raw.mapValues { $0.freshened(at: now) }
    }

    /// Truthful quality badge: live decoder height for the playing channel, then probe data,
    /// then the name claim (marked unverified).
    func qualityBadge(for channel: StalkerChannel) -> ChannelQualityBadge? {
        var activeID: String?
        var liveHeight: Int?
        if case .channel(let playing) = player.currentItem {
            activeID = playing.id
            let h = player.effectiveVideoSize.height
            liveHeight = h > 0 ? h : nil
        }
        return qualityBadge(
            for: channel,
            health: healthRecord(for: channel.id),
            activeChannelID: activeID,
            activeVideoHeight: liveHeight
        )
    }

    /// Fast-path quality badge for list rows using pre-snapshotted health and active video state.
    func qualityBadge(
        for channel: StalkerChannel,
        health: ChannelHealthRecord?,
        activeChannelID: String?,
        activeVideoHeight: Int?
    ) -> ChannelQualityBadge? {
        let liveHeight: Int? = (activeChannelID == channel.id) ? activeVideoHeight : nil
        return ChannelQualityBadge.resolve(
            channel: channel,
            health: health,
            liveDecodedHeight: liveHeight
        )
    }

    /// Re-probes channels in view whose last verdict expired (TiviMate-style lists never show
    /// a day-old "Offline"). Throttled per scope, capped, and never interrupts a manual scan.
    func refreshStaleHealthIfNeeded(for channels: [StalkerChannel], scopeKey: String) {
        guard let portalID = activePortalID, !isScanningHealth else { return }
        let now = Date()
        let throttleKey = "\(portalID.uuidString)|\(scopeKey)"
        if let last = lastStaleHealthRefreshAt[throttleKey], now.timeIntervalSince(last) < 300 { return }
        let raw = channelHealthByPortal[portalID] ?? [:]
        let stale = channels.filter { ch in
            guard !ch.isRadio, let rec = raw[ch.id] else { return false }
            return rec.isStatusStale(at: now)
        }
        guard !stale.isEmpty else { return }
        lastStaleHealthRefreshAt[throttleKey] = now
        startHealthScan(channels: Array(stale.prefix(24)))
    }

    func probeSingleChannel(_ channel: StalkerChannel) {
        startHealthScan(channels: [channel])
    }

    func startHealthScan(channels: [StalkerChannel]) {
        guard let coordinator = activeCoordinator, let portalID = activePortalID else { return }
        let targets = Array(channels.filter { !$0.isRadio }.prefix(80))
        guard !targets.isEmpty else { return }

        healthScanTask?.cancel()
        isScanningHealth = true
        healthScanCompletedCount = 0
        healthScanTotalCount = targets.count

        let client = httpClient
        healthScanTask = Task { @MainActor [weak self] in
            guard let self else { return }
            defer {
                self.isScanningHealth = false
            }

            var updatedSinceSave = 0
            for ch in targets {
                if Task.isCancelled { break }
                var record = await StreamHealthScanner.probeChannel(
                    ch,
                    coordinator: coordinator,
                    httpClient: client
                )
                if Task.isCancelled { break }

                // Preserve previously decoded video dimensions when an HLS variant omitted RESOLUTION.
                if let existing = self.channelHealthByPortal[portalID]?[ch.id],
                   record.status != .offline {
                    if record.width == nil { record.width = existing.width }
                    if record.height == nil { record.height = existing.height }
                    if record.fps == nil { record.fps = existing.fps }
                    if record.bitrateBps == nil { record.bitrateBps = existing.bitrateBps }
                }

                var portalMap = self.channelHealthByPortal[portalID] ?? [:]
                portalMap[ch.id] = record
                self.channelHealthByPortal[portalID] = portalMap
                self.healthScanCompletedCount += 1
                updatedSinceSave += 1

                if updatedSinceSave >= 8 {
                    updatedSinceSave = 0
                    let snapshot = self.channelHealthByPortal
                    Task { try? await self.store.saveChannelHealth(snapshot) }
                }

                if self.healthScanCompletedCount < targets.count {
                    try? await Task.sleep(for: .milliseconds(200))
                }
            }

            let finalSnapshot = self.channelHealthByPortal
            Task { try? await self.store.saveChannelHealth(finalSnapshot) }
        }
    }

    func stopHealthScan() {
        healthScanTask?.cancel()
        healthScanTask = nil
        isScanningHealth = false
    }

    func recordVerifiedChannelMetrics(
        channelID: String,
        width: Int,
        height: Int,
        fps: Double?,
        bitrateBps: Int64?
    ) {
        guard let portalID = activePortalID, width > 0, height > 0 else { return }
        var portalMap = channelHealthByPortal[portalID] ?? [:]
        let existing = portalMap[channelID]
        let totalSrv = allLiveChannels.first(where: { $0.id == channelID })?.streamServerCount ?? existing?.totalServers ?? 1
        let updated = ChannelHealthRecord(
            channelID: channelID,
            status: .healthy,
            latencyMs: existing?.latencyMs,
            width: width,
            height: height,
            fps: fps ?? existing?.fps,
            bitrateBps: bitrateBps ?? existing?.bitrateBps,
            workingServers: max(1, existing?.workingServers ?? totalSrv),
            totalServers: max(totalSrv, existing?.totalServers ?? 1),
            checkedAt: Date()
        )
        portalMap[channelID] = updated
        channelHealthByPortal[portalID] = portalMap
        let snapshot = channelHealthByPortal
        Task { try? await store.saveChannelHealth(snapshot) }
    }

    // MARK: - Multi-View Presets

    var activeMultiViewPresets: [MultiViewPreset] {
        guard let id = activePortalID else { return [] }
        return multiViewPresetsByPortal[id] ?? []
    }

    func saveCurrentMultiViewPreset(name: String) {
        guard let portalID = activePortalID else { return }
        let cleaned = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return }
        let slotIDs = multiView.orderedSlots.map { $0.channel?.id }
        guard slotIDs.contains(where: { $0 != nil }) else { return }

        var list = multiViewPresetsByPortal[portalID] ?? []
        let preset = MultiViewPreset(
            name: cleaned,
            layoutRawValue: multiView.layout.rawValue,
            slotChannelIDs: slotIDs
        )
        list.insert(preset, at: 0)
        multiViewPresetsByPortal[portalID] = list
        persistMultiViewPresets()
    }

    func launchMultiViewPreset(_ preset: MultiViewPreset) {
        guard let coordinator = activeCoordinator else { return }
        if player.currentItem != nil {
            player.stop()
        }
        selectedSection = .multiView
        multiView.stopAll()
        if let layout = MultiViewLayout(rawValue: preset.layoutRawValue) {
            multiView.layout = layout
        }
        let lookup = Dictionary(uniqueKeysWithValues: allLiveChannels.map { ($0.id, $0) })
        for (idx, maybeID) in preset.slotChannelIDs.prefix(4).enumerated() {
            guard let id = maybeID, let ch = lookup[id] else { continue }
            multiView.assignChannel(ch, toSlot: idx, coordinator: coordinator)
        }
        multiView.focusSlot(0)
    }

    func deleteMultiViewPreset(id: UUID) {
        guard let portalID = activePortalID else { return }
        var list = multiViewPresetsByPortal[portalID] ?? []
        list.removeAll { $0.id == id }
        multiViewPresetsByPortal[portalID] = list
        persistMultiViewPresets()
    }

    // MARK: - On Now Discovery (Sports & Airing Highlights)

    var liveSportsOnNow: [StalkerChannel] {
        let sportsCatIDs = Set(
            liveCategories.filter { cat in
                let t = cat.title.uppercased()
                return t.contains("SPORT") || t.contains("CRICKET") || t.contains("PPV") || t.contains("UFC") || t.contains("NBA") || t.contains("NFL")
            }.map(\.id)
        )
        let sportsTokens = [
            "STAR SPORTS", "SKY SPORTS", "TNT SPORT", "BEIN", "ESPN", "SONY TEN",
            "WILLOW", "EUROSPORT", "DAZN", "SUPERSPORT", "CRICKET", "F1", "UFC",
            "NBA", "NFL", "PREMIER", "SPORT", "ASTRO", "FOX SPORTS", "CBS SPORTS",
        ]
        let favIDs = Set(favorites.filter { $0.portalID == activePortalID && $0.kind == .liveTV }.compactMap { $0.channel?.id })
        let now = Date()

        var scored: [(StalkerChannel, Int)] = []
        for ch in visibleLiveChannels where !ch.isRadio {
            let health = healthRecord(for: ch.id)
            if health?.status == .offline { continue }

            let up = displayName(for: ch).uppercased()
            let prog = currentProgram(for: ch.id, at: now)
            let progUp = prog?.title.uppercased() ?? ""
            let inSportsCat = sportsCatIDs.contains(ch.categoryID)
            let tokenMatch = sportsTokens.contains(where: { up.contains($0) || progUp.contains($0) })
            guard inSportsCat || tokenMatch else { continue }

            var score = 0
            if tokenMatch { score += 20 }
            if inSportsCat { score += 10 }
            if favIDs.contains(ch.id) { score += 45 }
            if prog != nil { score += 18 }
            if let h = health {
                if h.status == .healthy { score += 22 }
                if let height = h.height {
                    if height >= 2000 { score += 30 }
                    else if height >= 1000 { score += 20 }
                    else if height >= 700 { score += 10 }
                }
            }
            // Name-based quality claims only count when nothing was measured (providers mislabel 1080p as 4K).
            if health?.height == nil {
                if up.contains("4K") || up.contains("UHD") { score += 14 }
                else if up.contains("FHD") || up.contains("HD") { score += 8 }
            }
            if ch.streamServerCount > 1 { score += min(ch.streamServerCount * 4, 16) }
            scored.append((ch, score))
        }

        scored.sort { lhs, rhs in
            if lhs.1 != rhs.1 { return lhs.1 > rhs.1 }
            return lhs.0.number < rhs.0.number
        }
        return Array(scored.prefix(24).map(\.0))
    }

    var airingNowHighlights: [(channel: StalkerChannel, program: StalkerEPGProgram)] {
        let now = Date()
        let favIDs = Set(favorites.filter { $0.portalID == activePortalID && $0.kind == .liveTV }.compactMap { $0.channel?.id })
        let sportsSet = Set(liveSportsOnNow.prefix(12).map(\.id))

        var rows: [(channel: StalkerChannel, program: StalkerEPGProgram, score: Int)] = []
        for ch in visibleLiveChannels where !ch.isRadio {
            guard let prog = currentProgram(for: ch.id, at: now) else { continue }
            let health = healthRecord(for: ch.id)
            if health?.status == .offline { continue }

            var score = 0
            if favIDs.contains(ch.id) { score += 50 }
            if !sportsSet.contains(ch.id) { score += 10 }
            if health?.status == .healthy { score += 15 }
            if ch.streamServerCount > 1 { score += 6 }
            rows.append((ch, prog, score))
        }

        rows.sort { lhs, rhs in
            if lhs.score != rhs.score { return lhs.score > rhs.score }
            return lhs.channel.number < rhs.channel.number
        }
        return rows.prefix(16).map { ($0.channel, $0.program) }
    }

}
