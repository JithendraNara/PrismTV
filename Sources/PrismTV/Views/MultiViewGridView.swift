import AetherEngine
import PrismTVCore
import StalkerKit
import SwiftUI

struct MultiViewGridView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let app: AppModel

    @State private var showChannelPicker: Bool = true
    @State private var pickerWidth: CGFloat = 276
    @State private var pickerFilter: String = ""
    @State private var pickerCategoryID: String = "*"
    @State private var pickerOnlyHD4K: Bool = false
    @State private var pickerOnlyFavorites: Bool = false
    @State private var showSavePresetAlert: Bool = false
    @State private var newPresetName: String = ""

    private var mv: MultiViewController { app.multiView }

    private var activeFavoriteChannelIDs: Set<String> {
        Set(
            app.favorites
                .filter { $0.portalID == app.activePortalID && $0.kind == .liveTV }
                .compactMap { $0.channel?.id }
        )
    }

    private var pickerCategories: [StalkerCategory] {
        app.curatedCategories(from: app.liveCategories, includeHidden: false)
    }

    private var pickerCategoryTitle: String {
        if pickerCategoryID == "*" { return "All Categories" }
        return pickerCategories.first(where: { $0.id == pickerCategoryID })?.title ?? "Category"
    }

    private var pickerChannels: [StalkerChannel] {
        var list = app.visibleLiveChannels.filter { !$0.isRadio }
        if pickerCategoryID != "*" {
            list = list.filter { $0.categoryID == pickerCategoryID }
        }
        if pickerOnlyFavorites {
            let favs = activeFavoriteChannelIDs
            list = list.filter { favs.contains($0.id) }
        }
        if pickerOnlyHD4K {
            list = list.filter { ch in
                ChannelFamilyGrouper.detectTier(for: ch, health: app.healthRecord(for: ch.id)) >= .hd720
            }
        }
        let q = pickerFilter.trimmingCharacters(in: .whitespacesAndNewlines)
        if !q.isEmpty {
            list = list.filter { ch in
                app.displayName(for: ch).localizedCaseInsensitiveContains(q)
                    || ch.name.localizedCaseInsensitiveContains(q)
                    || String(ch.number) == q
                    || (app.currentProgram(for: ch.id)?.title.localizedCaseInsensitiveContains(q) ?? false)
            }
        }
        return Array(list.prefix(300))
    }

    private var focusedTileFilterSpec: EnhancedVideoFilterSpec {
        let allowsPostFilter = MultiViewTilePolicy.allowsTilePostFilter(
            visibleSlotCount: mv.layout.visibleSlotCount,
            activeSlotCount: mv.activeSlotCount,
            hasExplicitCalibration: !app.player.pictureCalibration.isNeutral
        )
        guard allowsPostFilter else { return .bypass }
        var spec = app.player.activeVideoFilterSpec
        spec.compareMode = .off
        if mv.layout.visibleSlotCount >= 2 || mv.activeSlotCount >= 2 {
            // Preserve only explicit per-channel calibration when running multiple live tiles.
            spec.sharpness = 0
            spec.microContrast = 0
            spec.denoiseAndPop = 0
        }
        return spec
    }

    var body: some View {
        GeometryReader { geo in
            let dividerW: CGFloat = showChannelPicker ? 1 : 0
            let usableW = max(geo.size.width - dividerW, 1)
            let minGridW = min(500, usableW * 0.62)
            let maxPickerW = max(230, min(350, usableW - minGridW))
            let resolvedPickerW: CGFloat = showChannelPicker
                ? min(max(pickerWidth, 230), maxPickerW)
                : 0
            let resolvedGridW = max(1, usableW - resolvedPickerW)

            HStack(spacing: 0) {
                if showChannelPicker {
                    channelPickerSidebar
                        .frame(width: resolvedPickerW, height: geo.size.height)
                        .clipped()

                    PrecisionVerticalSplitDivider(
                        onDragDelta: { delta in
                            pickerWidth = min(max(pickerWidth + delta, 230), maxPickerW)
                        },
                        onDoubleClick: {
                            prismAnimate(reduceMotion, .easeInOut(duration: 0.16)) {
                                pickerWidth = 276
                            }
                        }
                    )
                }

                VStack(spacing: 0) {
                    controlBar(availableWidth: resolvedGridW)

                    Rectangle()
                        .fill(Color.white.opacity(0.08))
                        .frame(height: 1)

                    if let maxC = app.activePortal?.accountInfo?.maxConnections,
                       mv.exceedsConnectionLimit(maxConnections: maxC) {
                        HStack(spacing: 8) {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .foregroundStyle(.orange)
                            Text("Provider limit: \(maxC) simultaneous connection\(maxC == 1 ? "" : "s"). Running \(mv.activeSlotCount) tiles may cause drops.")
                                .font(.caption)
                                .foregroundStyle(.white.opacity(0.88))
                            Spacer()
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 7)
                        .background(Color.orange.opacity(0.16))

                        Rectangle()
                            .fill(Color.white.opacity(0.08))
                            .frame(height: 1)
                    }

                    gridStage
                        .padding(10)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background(Color(red: 0.03, green: 0.04, blue: 0.06))
                }
                .frame(width: resolvedGridW, height: geo.size.height)
                .clipped()
            }
        }
        .background(Color(red: 0.04, green: 0.05, blue: 0.08))
        .environment(\.colorScheme, .dark)
        .onKeyPress(characters: CharacterSet(charactersIn: "1234")) { press in
            if let num = Int(press.characters), num >= 1, num <= mv.layout.visibleSlotCount {
                mv.focusSlot(num - 1)
                return .handled
            }
            return .ignored
        }
        .alert("Save Multi-View Layout", isPresented: $showSavePresetAlert) {
            TextField("Preset Name (e.g. Match Day 1+3)", text: $newPresetName)
            Button("Save") {
                app.saveCurrentMultiViewPreset(name: newPresetName)
                newPresetName = ""
            }
            Button("Cancel", role: .cancel) {
                newPresetName = ""
            }
        } message: {
            Text("Saves the current layout and active channels for 1-click launch later.")
        }
    }

    private func controlBar(availableWidth: CGFloat) -> some View {
        let isWide = availableWidth >= 1040
        let isCompact = availableWidth < 720
        let visibleEmptySlots = mv.orderedSlots.prefix(mv.layout.visibleSlotCount).filter { $0.channel == nil }.count
        let canFillSports = visibleEmptySlots > 0 && !app.liveSportsOnNow.isEmpty

        return HStack(spacing: isCompact ? 7 : 8) {
            Button {
                prismAnimate(reduceMotion, .easeInOut(duration: 0.16)) {
                    showChannelPicker.toggle()
                }
            } label: {
                Image(systemName: "sidebar.left")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(showChannelPicker ? Color.accentColor : .white.opacity(0.72))
                    .frame(width: 28, height: 26)
                    .background(
                        Color.white.opacity(showChannelPicker ? 0.14 : 0.06),
                        in: .rect(cornerRadius: 7, style: .continuous)
                    )
            }
            .buttonStyle(.plain)
            .fixedSize()
            .accessibilityLabel(showChannelPicker ? "Hide Channel Picker" : "Show Channel Picker")
            .help(showChannelPicker ? "Hide Channel Picker" : "Show Channel Picker")

            // Adaptive 5-Layout Selector: full labels (wide), segmented icons (standard), dropdown menu (compact)
            if isCompact {
                Menu {
                    ForEach(MultiViewLayout.allCases) { mode in
                        Button {
                            withAnimation(reduceMotion ? nil : .spring(duration: 0.28, bounce: 0.14)) {
                                mv.setLayout(mode)
                            }
                        } label: {
                            if mv.layout == mode {
                                Label("\(mode.title) (\(mode.visibleSlotCount) tiles)", systemImage: "checkmark")
                            } else {
                                Label("\(mode.title) (\(mode.visibleSlotCount) tiles)", systemImage: mode.systemImage)
                            }
                        }
                    }
                } label: {
                    Text("\(Image(systemName: mv.layout.systemImage)) \(mv.layout.title) \(Image(systemName: "chevron.down"))")
                        .font(.system(size: 11, weight: .semibold))
                        .lineLimit(1)
                        .foregroundStyle(.white)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 5.5)
                        .background(
                            Color.accentColor.opacity(0.85),
                            in: .rect(cornerRadius: 7, style: .continuous)
                        )
                }
                .menuStyle(.button)
                .buttonStyle(.borderless)
                .menuIndicator(.hidden)
                .fixedSize()
                .help("Multi-View Layout (\(mv.layout.title))")
            } else {
                HStack(spacing: 3) {
                    ForEach(MultiViewLayout.allCases) { mode in
                        let selected = mv.layout == mode
                        Button {
                            withAnimation(reduceMotion ? nil : .spring(duration: 0.28, bounce: 0.14)) {
                                mv.setLayout(mode)
                            }
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: mode.systemImage)
                                    .font(.system(size: isWide ? 10.5 : 11.5, weight: .semibold))
                                if isWide {
                                    Text(mode.title)
                                        .font(.system(size: 11, weight: selected ? .semibold : .medium))
                                        .lineLimit(1)
                                        .fixedSize(horizontal: true, vertical: false)
                                }
                            }
                            .foregroundStyle(selected ? .white : .white.opacity(0.68))
                            .frame(minWidth: isWide ? nil : 28, minHeight: 22)
                            .padding(.horizontal, isWide ? 8 : 4)
                            .padding(.vertical, isWide ? 5 : 2)
                            .background(
                                selected ? Color.accentColor : Color.clear,
                                in: .rect(cornerRadius: 7, style: .continuous)
                            )
                        }
                        .buttonStyle(.plain)
                        .fixedSize()
                        .help("Switch to \(mode.title) layout (\(mode.visibleSlotCount) tiles)")
                    }
                }
                .padding(3)
                .background(
                    Color.white.opacity(0.06),
                    in: .rect(cornerRadius: 9, style: .continuous)
                )
                .overlay {
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .strokeBorder(Color.white.opacity(0.08), lineWidth: 1)
                }
                .fixedSize()
            }

            if isCompact {
                compactActionsMenu(canFillSports: canFillSports)
            } else {
                presetsMenuButton

                Button {
                    mv.audioFollowsHover.toggle()
                } label: {
                    HStack(spacing: 4.5) {
                        Image(systemName: "cursorarrow.motionlines")
                            .font(.system(size: 10.5, weight: .semibold))
                        Text("Hover Audio")
                            .font(.system(size: 11, weight: .semibold))
                            .lineLimit(1)
                    }
                    .foregroundStyle(mv.audioFollowsHover ? .white : .white.opacity(0.75))
                    .padding(.horizontal, 8.5)
                    .padding(.vertical, 5.5)
                    .background(
                        mv.audioFollowsHover ? Color.accentColor.opacity(0.85) : Color.white.opacity(0.07),
                        in: .rect(cornerRadius: 7, style: .continuous)
                    )
                }
                .buttonStyle(.plain)
                .fixedSize(horizontal: true, vertical: false)
                .help("Automatically switch active audio to the tile under your pointer")

                if let secID = mv.secondaryAudioSlotID {
                    let secPos = mv.visualPosition(ofSlotID: secID)
                    Button {
                        mv.toggleSecondaryAudio(slotID: secID)
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "waveform")
                                .font(.system(size: 10, weight: .bold))
                            Text(isWide ? "Mix Tile \(secPos + 1) · 35%" : "Mix \(secPos + 1)")
                                .font(.system(size: 10.5, weight: .semibold))
                                .lineLimit(1)
                            Image(systemName: "xmark")
                                .font(.system(size: 8.5, weight: .bold))
                        }
                        .foregroundStyle(.cyan)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 5)
                        .background(Color.cyan.opacity(0.16), in: .capsule)
                        .overlay {
                            Capsule().strokeBorder(Color.cyan.opacity(0.45), lineWidth: 1)
                        }
                    }
                    .buttonStyle(.plain)
                    .fixedSize(horizontal: true, vertical: false)
                    .help("Click to turn off dual-audio mix (Tile \(secPos + 1) at 35%)")
                }

                if canFillSports {
                    Button {
                        fillTopSportsTiles()
                    } label: {
                        HStack(spacing: 4.5) {
                            Image(systemName: "sportscourt.fill")
                                .font(.system(size: 10.5, weight: .semibold))
                            Text(isWide && !mv.hasActiveStreams ? "Fill Top Sports" : "Fill Sports")
                                .font(.system(size: 11, weight: .semibold))
                                .lineLimit(1)
                        }
                        .foregroundStyle(.cyan)
                        .padding(.horizontal, 8.5)
                        .padding(.vertical, 5.5)
                        .background(
                            Color.cyan.opacity(0.16),
                            in: .rect(cornerRadius: 7, style: .continuous)
                        )
                        .overlay {
                            RoundedRectangle(cornerRadius: 7, style: .continuous)
                                .strokeBorder(Color.cyan.opacity(0.40), lineWidth: 1)
                        }
                    }
                    .buttonStyle(.plain)
                    .fixedSize(horizontal: true, vertical: false)
                    .help("Fill empty visible tiles with top live sports channels")
                }
            }

            Spacer(minLength: 4)

            if mv.activeSlotCount > 0 {
                Text("HW · \(mv.activeSlotCount)/\(mv.layout.visibleSlotCount)")
                    .font(.system(size: 10, weight: .semibold, design: .monospaced))
                    .foregroundStyle(.white.opacity(0.66))
                    .padding(.horizontal, 7)
                    .padding(.vertical, 4)
                    .background(Color.white.opacity(0.06), in: .capsule)
                    .fixedSize(horizontal: true, vertical: false)
                    .help("Multi-View hardware decode mode: per-tile upscaling & DVR spool disabled to keep \(mv.activeSlotCount) live tiles smooth.")
            }

            HStack(spacing: 6) {
                Button {
                    mv.toggleMuteAll()
                } label: {
                    Image(systemName: mv.isAllMuted ? "speaker.slash.fill" : "speaker.wave.2.fill")
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(mv.isAllMuted ? .orange : .white.opacity(0.85))
                }
                .buttonStyle(.plain)
                .accessibilityLabel(mv.isAllMuted ? "Unmute All" : "Mute All")
                .help(mv.isAllMuted ? "Unmute" : "Mute All")

                Slider(value: Bindable(mv).effectiveMasterVolumeBinding, in: 0...1)
                .frame(width: isWide ? 78 : (isCompact ? 54 : 66))
                .tint(Color.accentColor)
            }
            .fixedSize()

            Button {
                mv.stopAll()
            } label: {
                HStack(spacing: 4.5) {
                    Image(systemName: "stop.circle.fill")
                        .font(.system(size: 12, weight: .semibold))
                    if !isCompact {
                        Text("Stop All")
                            .font(.system(size: 11.5, weight: .semibold))
                            .lineLimit(1)
                    }
                }
                .foregroundStyle(mv.hasActiveStreams ? .white : .white.opacity(0.35))
                .padding(.horizontal, isCompact ? 7 : 9)
                .padding(.vertical, 5.5)
                .background(
                    mv.hasActiveStreams ? Color.red.opacity(0.28) : Color.white.opacity(0.05),
                    in: .rect(cornerRadius: 7, style: .continuous)
                )
                .overlay {
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .strokeBorder(mv.hasActiveStreams ? Color.red.opacity(0.45) : Color.white.opacity(0.06), lineWidth: 1)
                }
            }
            .buttonStyle(.plain)
            .fixedSize(horizontal: true, vertical: false)
            .disabled(!mv.hasActiveStreams)
            .help("Stop All Streams")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(Color(red: 0.06, green: 0.07, blue: 0.11))
    }

    private var presetsMenuButton: some View {
        Menu {
            presetsMenuContent
        } label: {
            Text("Presets \(Image(systemName: "chevron.down"))")
                .font(.system(size: 11.5, weight: .medium))
                .lineLimit(1)
                .foregroundStyle(.white.opacity(0.88))
                .padding(.horizontal, 9)
                .padding(.vertical, 5.5)
                .background(
                    Color.white.opacity(0.08),
                    in: .rect(cornerRadius: 7, style: .continuous)
                )
        }
        .menuStyle(.button)
        .buttonStyle(.borderless)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("Load or save Multi-View channel presets")
    }

    @ViewBuilder
    private var presetsMenuContent: some View {
        if app.activeMultiViewPresets.isEmpty {
            Text("No saved layouts yet")
        } else {
            ForEach(app.activeMultiViewPresets) { preset in
                Button(preset.name, systemImage: "square.grid.2x2") {
                    app.launchMultiViewPreset(preset)
                }
            }
            Divider()
            Menu("Copy Deep Link", systemImage: "link") {
                ForEach(app.activeMultiViewPresets) { preset in
                    Button(preset.name) {
                        app.copyDeepLink(
                            .multiViewPreset(query: preset.name, portalHint: app.activePortalID?.uuidString)
                        )
                    }
                }
            }
            Menu("Delete Layout", systemImage: "trash") {
                ForEach(app.activeMultiViewPresets) { preset in
                    Button(preset.name, role: .destructive) {
                        app.deleteMultiViewPreset(id: preset.id)
                    }
                }
            }
        }
        Divider()
        Button("Save Current Layout...", systemImage: "plus.square.on.square") {
            let activeNames = mv.orderedSlots
                .prefix(mv.layout.visibleSlotCount)
                .compactMap { $0.channel.map { app.displayName(for: $0) } }
            newPresetName = activeNames.first.map { "\($0) Multi-View" } ?? "Match Day \(mv.layout.title)"
            showSavePresetAlert = true
        }
        .disabled(!mv.hasActiveStreams)
    }

    private func compactActionsMenu(canFillSports: Bool) -> some View {
        let hasActiveToggle = mv.audioFollowsHover || mv.secondaryAudioSlotID != nil
        return Menu {
            Toggle(
                "Hover Audio",
                systemImage: "cursorarrow.motionlines",
                isOn: Bindable(mv).audioFollowsHover
            )

            if let secID = mv.secondaryAudioSlotID {
                let secPos = mv.visualPosition(ofSlotID: secID)
                Button("Turn Off Dual-Audio Mix (Tile \(secPos + 1))", systemImage: "waveform") {
                    mv.toggleSecondaryAudio(slotID: secID)
                }
            }

            if canFillSports {
                Button("Fill Empty Tiles with Live Sports", systemImage: "sportscourt.fill") {
                    fillTopSportsTiles()
                }
            }

            Divider()

            Menu("Saved Presets", systemImage: "square.grid.2x2") {
                presetsMenuContent
            }
        } label: {
            HStack(spacing: 4) {
                Image(systemName: "ellipsis.circle")
                    .font(.system(size: 12, weight: .semibold))
                Text("Controls")
                    .font(.system(size: 11, weight: .medium))
                    .lineLimit(1)
                if hasActiveToggle {
                    Circle()
                        .fill(Color.cyan)
                        .frame(width: 5.5, height: 5.5)
                }
            }
            .foregroundStyle(.white.opacity(0.88))
            .padding(.horizontal, 8.5)
            .padding(.vertical, 5.5)
            .background(
                Color.white.opacity(0.08),
                in: .rect(cornerRadius: 7, style: .continuous)
            )
        }
        .menuStyle(.button)
        .buttonStyle(.borderless)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("Hover Audio, Fill Sports, and Saved Presets")
    }

    private var channelPickerSidebar: some View {
        VStack(spacing: 0) {
            VStack(spacing: 8) {
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass")
                        .font(.caption)
                        .foregroundStyle(.white.opacity(0.5))
                    TextField(
                        "",
                        text: $pickerFilter,
                        prompt: Text("Search channels for Tile \(mv.focusedSlotIndex + 1)...").foregroundStyle(.white.opacity(0.48))
                    )
                        .textFieldStyle(.plain)
                        .font(.callout)
                        .foregroundStyle(.white)
                    if !pickerFilter.isEmpty {
                        Button("Clear", systemImage: "xmark.circle.fill") {
                            pickerFilter = ""
                        }
                        .labelStyle(.iconOnly)
                        .buttonStyle(.plain)
                        .foregroundStyle(.white.opacity(0.55))
                    }
                }
                .padding(.horizontal, 9)
                .padding(.vertical, 7)
                .background(
                    Color.white.opacity(0.07),
                    in: .rect(cornerRadius: 8, style: .continuous)
                )
                .overlay {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(Color.white.opacity(0.08), lineWidth: 1)
                }

                HStack(spacing: 6) {
                    Menu {
                        Button("All Categories") {
                            pickerCategoryID = "*"
                        }
                        Divider()
                        ForEach(pickerCategories.filter { $0.id != "*" }) { cat in
                            Button(cat.title) {
                                pickerCategoryID = cat.id
                            }
                        }
                    } label: {
                        Text("\(pickerCategoryTitle) \(Image(systemName: "chevron.down"))")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(.white.opacity(0.88))
                            .lineLimit(1)
                            .truncationMode(.tail)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4.5)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(
                                Color.white.opacity(0.08),
                                in: .rect(cornerRadius: 7, style: .continuous)
                            )
                    }
                    .menuStyle(.button)
                    .buttonStyle(.borderless)
                    .menuIndicator(.hidden)

                    pickerChip(title: "4K/HD", active: pickerOnlyHD4K) {
                        pickerOnlyHD4K.toggle()
                    }
                    pickerChip(title: "Fav", systemImage: "star.fill", active: pickerOnlyFavorites) {
                        pickerOnlyFavorites.toggle()
                    }
                }
            }
            .padding(10)
            .background(Color(red: 0.06, green: 0.07, blue: 0.11))

            Rectangle()
                .fill(Color.white.opacity(0.08))
                .frame(height: 1)

            ScrollView {
                LazyVStack(spacing: 6) {
                    if pickerChannels.isEmpty {
                        VStack(spacing: 8) {
                            Image(systemName: "tv.slash")
                                .font(.title3)
                                .foregroundStyle(.white.opacity(0.35))
                            Text("No matching live channels")
                                .font(.caption)
                                .foregroundStyle(.white.opacity(0.55))
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.top, 40)
                    } else {
                        ForEach(pickerChannels) { ch in
                            pickerChannelCard(ch)
                        }
                    }
                }
                .padding(.horizontal, 9)
                .padding(.vertical, 8)
            }
        }
        .background(Color(red: 0.05, green: 0.06, blue: 0.09))
    }

    private func pickerChip(
        title: String,
        systemImage: String? = nil,
        active: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 3) {
                if let systemImage {
                    Image(systemName: systemImage)
                        .font(.system(size: 9, weight: .bold))
                }
                Text(title)
                    .font(.system(size: 10.5, weight: .semibold))
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
            }
            .foregroundStyle(active ? .white : .white.opacity(0.7))
            .padding(.horizontal, 7)
            .padding(.vertical, 4.5)
            .background(
                active ? Color.accentColor : Color.white.opacity(0.07),
                in: .rect(cornerRadius: 7, style: .continuous)
            )
        }
        .buttonStyle(.plain)
    }

    private func pickerChannelCard(_ ch: StalkerChannel) -> some View {
        let badge = app.qualityBadge(for: ch)
        let assignedSlot = mv.slots.first(where: { $0.channel?.id == ch.id })
        let assignedVisualPos = assignedSlot.map { mv.visualPosition(ofSlotID: $0.id) }
        let isOnStage = assignedVisualPos.map { $0 < mv.layout.visibleSlotCount } ?? false

        return Button {
            app.assignToMultiView(channel: ch, slotIndex: nil)
        } label: {
            HStack(spacing: 9) {
                CachedArtworkView(urlString: ch.logo, fallbackText: ch.name, fallbackSymbol: "tv")
                    .frame(width: 36, height: 24)
                    .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
                    .overlay {
                        RoundedRectangle(cornerRadius: 5, style: .continuous)
                            .strokeBorder(Color.white.opacity(0.10), lineWidth: 0.75)
                    }

                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 5) {
                        Text(app.displayName(for: ch))
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(.white)
                            .lineLimit(1)
                        if let badge {
                            QualityBadgePill(badge: badge)
                        }
                    }

                    if let now = app.currentProgram(for: ch.id)?.title {
                        Text(now)
                            .font(.system(size: 10.5))
                            .foregroundStyle(.white.opacity(0.55))
                            .lineLimit(1)
                    } else {
                        Text("Ch \(ch.number)")
                            .font(.system(size: 10, design: .monospaced))
                            .foregroundStyle(.white.opacity(0.42))
                    }
                }

                Spacer(minLength: 4)

                if isOnStage, let pos = assignedVisualPos {
                    Text("T\(pos + 1)")
                        .font(.system(size: 10, weight: .bold, design: .monospaced))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2.5)
                        .background(Color.accentColor, in: .capsule)
                } else {
                    Image(systemName: "plus.circle.fill")
                        .font(.system(size: 14))
                        .foregroundStyle(.white.opacity(0.42))
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 7)
            .background(
                isOnStage ? Color.accentColor.opacity(0.16) : Color.white.opacity(0.045),
                in: .rect(cornerRadius: 9, style: .continuous)
            )
            .overlay {
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .strokeBorder(isOnStage ? Color.accentColor.opacity(0.45) : Color.white.opacity(0.06), lineWidth: 1)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .draggable(ch.id)
        .contextMenu {
            ForEach(0..<mv.layout.visibleSlotCount, id: \.self) { idx in
                Button("Send to Tile \(idx + 1)", systemImage: "\(idx + 1).square") {
                    app.assignToMultiView(channel: ch, slotIndex: idx)
                }
            }
        }
    }

    private var gridStage: some View {
        GeometryReader { geo in
            let frames = mv.layout.tileFrames(in: geo.size, spacing: 10)
            ZStack(alignment: .topLeading) {
                ForEach(mv.slots) { slot in
                    let pos = mv.visualPosition(ofSlotID: slot.id)
                    let isVisible = pos < frames.count
                    let rect = isVisible ? frames[pos] : CGRect(x: 0, y: 0, width: 16, height: 9)
                    let isFocused = mv.focusedSlotID == slot.id
                    let isSecondaryAudio = mv.secondaryAudioSlotID == slot.id
                    let isHero = mv.layout.hasHeroPosition && pos == 0
                    let isPiPOverlay = mv.layout == .heroPiP && pos == 1
                    let displayTitle = slot.channel.map { app.displayName(for: $0) }
                    let liveProgram = slot.channel.flatMap { app.currentProgram(for: $0.id) }

                    MultiViewTileCard(
                        slot: slot,
                        position: pos,
                        displayTitle: displayTitle,
                        program: liveProgram,
                        isFocused: isFocused,
                        isSecondaryAudio: isSecondaryAudio,
                        isAllMuted: mv.isAllMuted,
                        isHero: isHero,
                        isPiPOverlay: isPiPOverlay,
                        audioFollowsHover: mv.audioFollowsHover,
                        canPromoteToHero: mv.layout.hasHeroPosition && pos > 0,
                        filterSpec: isFocused ? focusedTileFilterSpec : .bypass,
                        onFocus: { mv.focusSlotByID(slot.id) },
                        onToggleSecondaryAudio: { mv.toggleSecondaryAudio(slotID: slot.id) },
                        onPromoteToHero: {
                            withAnimation(reduceMotion ? nil : .spring(duration: 0.28, bounce: 0.14)) {
                                mv.promotePositionToHero(pos)
                            }
                        },
                        onHopServer: { slot.hopServer() },
                        onSolo: {
                            if let ch = slot.channel {
                                mv.stopAll()
                                app.selectedSection = .liveTV
                                app.playChannel(ch)
                                app.player.enterVideoFullscreen()
                            }
                        },
                        onVolumeScroll: { delta in
                            mv.setMasterVolume(mv.masterVolume + delta)
                        },
                        onClear: { mv.clearSlotByID(slot.id) },
                        onDropPayload: { payload in
                            if payload.hasPrefix("slot:"),
                               let sourcePos = Int(payload.dropFirst(5)) {
                                withAnimation(reduceMotion ? nil : .spring(duration: 0.28, bounce: 0.14)) {
                                    mv.swapVisualPositions(sourcePos, pos)
                                }
                            } else if let ch = app.allLiveChannels.first(where: { $0.id == payload }) {
                                app.assignToMultiView(channel: ch, slotIndex: pos)
                            }
                        }
                    )
                    .id(slot.id)
                    .frame(width: max(1, rect.width), height: max(1, rect.height))
                    .offset(x: rect.minX, y: rect.minY)
                    .opacity(isVisible ? 1 : 0)
                    .allowsHitTesting(isVisible)
                    .zIndex(isPiPOverlay ? 10 : (isHero ? 2 : 1))
                }
            }
            .frame(width: geo.size.width, height: geo.size.height, alignment: .topLeading)
            .animation(reduceMotion ? nil : .spring(duration: 0.28, bounce: 0.14), value: mv.slotOrder)
            .animation(reduceMotion ? nil : .spring(duration: 0.28, bounce: 0.14), value: mv.layout)
        }
    }

    private func fillTopSportsTiles() {
        let count = mv.layout.visibleSlotCount
        let visibleSlots = Array(mv.orderedSlots.prefix(count))
        var usedChannelIDs = Set(visibleSlots.compactMap { $0.channel?.id })
        var usedFamilies = Set(
            visibleSlots.compactMap { $0.channel }.map { ChannelFamilyGrouper.canonicalIdentity(for: $0.name).familyKey }
        )

        var candidates: [StalkerChannel] = []
        for ch in app.liveSportsOnNow {
            let fam = ChannelFamilyGrouper.canonicalIdentity(for: ch.name).familyKey
            guard !usedChannelIDs.contains(ch.id), !usedFamilies.contains(fam) else { continue }
            usedChannelIDs.insert(ch.id)
            usedFamilies.insert(fam)
            candidates.append(ch)
        }

        var pickIdx = 0
        for (visualPos, slot) in visibleSlots.enumerated() where slot.channel == nil {
            guard pickIdx < candidates.count else { break }
            app.assignToMultiView(channel: candidates[pickIdx], slotIndex: visualPos)
            pickIdx += 1
        }
        if !mv.hasActiveStreams {
            mv.focusSlot(0)
        }
    }
}

private struct MultiViewTileCard: View {
    let slot: MultiViewSlot
    let position: Int
    let displayTitle: String?
    let program: StalkerEPGProgram?
    let isFocused: Bool
    let isSecondaryAudio: Bool
    let isAllMuted: Bool
    let isHero: Bool
    let isPiPOverlay: Bool
    let audioFollowsHover: Bool
    let canPromoteToHero: Bool
    let filterSpec: EnhancedVideoFilterSpec
    let onFocus: @MainActor () -> Void
    let onToggleSecondaryAudio: @MainActor () -> Void
    let onPromoteToHero: @MainActor () -> Void
    let onHopServer: @MainActor () -> Void
    let onSolo: @MainActor () -> Void
    let onVolumeScroll: @MainActor (Float) -> Void
    let onClear: @MainActor () -> Void
    let onDropPayload: @MainActor (String) -> Void

    @State private var isHovered: Bool = false

    private var borderColor: Color {
        if isFocused { return Color.accentColor }
        if isSecondaryAudio { return Color.cyan.opacity(0.85) }
        return Color.white.opacity(isPiPOverlay ? 0.30 : 0.14)
    }

    var body: some View {
        GeometryReader { geo in
            ZStack {
                Color.black

                if slot.channel != nil {
                    EnhancedAetherPlayerSurface(engine: slot.engine, filterSpec: filterSpec)
                        .frame(width: geo.size.width, height: geo.size.height)
                        .clipped()

                    VideoStageInteractionSurface(
                        onSingleClick: onFocus,
                        onDoubleClick: { optionHeld, _ in
                            if optionHeld && canPromoteToHero {
                                onPromoteToHero()
                            } else {
                                onSolo()
                            }
                        },
                        onVolumeScroll: onVolumeScroll,
                        onSeekScroll: { _ in }
                    )
                    .frame(width: geo.size.width, height: geo.size.height)
                } else {
                    VStack(spacing: 8) {
                        Image(systemName: isHero ? "tv.inset.filled" : "plus.rectangle.on.rectangle")
                            .font(isHero ? .title : .title2)
                            .foregroundStyle(isHero ? Color.accentColor.opacity(0.75) : .white.opacity(0.36))
                        Text(isHero ? "Main Hero Tile (1)" : "Tile \(position + 1)")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.white.opacity(0.72))
                        Text("Click or drag a live channel here")
                            .font(.caption)
                            .foregroundStyle(.white.opacity(0.42))
                    }
                    .frame(width: geo.size.width, height: geo.size.height)
                    .background(
                        RadialGradient(
                            colors: [Color.white.opacity(0.05), Color.black],
                            center: .center,
                            startRadius: 10,
                            endRadius: max(geo.size.width, geo.size.height) * 0.7
                        )
                    )
                    .contentShape(Rectangle())
                    .onTapGesture(perform: onFocus)
                }
            }
            .overlay {
                if let ch = slot.channel {
                    let channelLabel = displayTitle ?? ch.name
                    GlassEffectContainer(spacing: 8) {
                        ZStack {
                            if slot.isLoading && !slot.hasFirstFrame {
                                VStack(spacing: 8) {
                                    ProgressView()
                                        .tint(.white)
                                    Text("Tuning \(channelLabel)...")
                                        .font(.caption)
                                        .foregroundStyle(.white.opacity(0.85))
                                        .lineLimit(1)
                                }
                                .padding(12)
                                .prismGlassHUD(cornerRadius: 12)
                            }

                            if let err = slot.errorMessage {
                                VStack(spacing: 6) {
                                    Image(systemName: "exclamationmark.triangle.fill")
                                        .foregroundStyle(.yellow)
                                    Text(err)
                                        .font(.caption)
                                        .foregroundStyle(.white)
                                        .multilineTextAlignment(.center)
                                        .lineLimit(3)
                                }
                                .padding(10)
                                .frame(maxWidth: max(160, geo.size.width - 24))
                                .prismGlassHUD(cornerRadius: 12)
                            }

                            VStack {
                                HStack(spacing: 6) {
                                    HStack(spacing: 5) {
                                        Text("\(position + 1)")
                                            .font(.caption2.monospacedDigit().weight(.bold))
                                            .padding(.horizontal, 5)
                                            .padding(.vertical, 2)
                                            .background {
                                                Circle().fill(
                                                    isFocused ? Color.accentColor
                                                        : (isSecondaryAudio ? Color.cyan : Color.white.opacity(0.22))
                                                )
                                            }

                                        Text(channelLabel)
                                            .font(.caption.weight(.semibold))
                                            .lineLimit(1)

                                        if geo.size.width >= 260, let badge = slot.resolutionBadge {
                                            Text(badge)
                                                .font(.system(size: 9, weight: .bold))
                                                .lineLimit(1)
                                                .fixedSize(horizontal: true, vertical: false)
                                                .padding(.horizontal, 5)
                                                .padding(.vertical, 1.5)
                                                .background(Color.white.opacity(0.18), in: .capsule)
                                        }

                                        if isFocused && !isAllMuted {
                                            Image(systemName: "speaker.wave.2.fill")
                                                .font(.caption2)
                                                .foregroundStyle(.green)
                                        } else if isSecondaryAudio && !isAllMuted {
                                            HStack(spacing: 2) {
                                                Image(systemName: "waveform")
                                                    .font(.system(size: 9.5, weight: .bold))
                                                Text("MIX")
                                                    .font(.system(size: 8.5, weight: .heavy))
                                            }
                                            .foregroundStyle(.cyan)
                                        } else {
                                            Image(systemName: "speaker.slash.fill")
                                                .font(.caption2)
                                                .foregroundStyle(.white.opacity(0.5))
                                        }
                                    }
                                    .foregroundStyle(.white)
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 4.5)
                                    .prismGlassHUD(cornerRadius: 10)
                                    .layoutPriority(0)

                                    Spacer(minLength: 4)

                                    if isHovered || isFocused || isSecondaryAudio {
                                        HStack(spacing: 4) {
                                            if geo.size.width >= 300 && slot.totalServerCount > 1 {
                                                Button(action: onHopServer) {
                                                    Text("SRV \(slot.activeServerIndex + 1)/\(slot.totalServerCount)")
                                                        .font(.system(size: 9.5, weight: .semibold, design: .monospaced))
                                                        .lineLimit(1)
                                                        .fixedSize(horizontal: true, vertical: false)
                                                        .padding(.horizontal, 5)
                                                        .padding(.vertical, 2.5)
                                                }
                                                .prismGlassButton()
                                                .controlSize(.small)
                                                .help("Switch stream server mirror")
                                            }

                                            if !isFocused {
                                                Button(action: onToggleSecondaryAudio) {
                                                    Image(systemName: isSecondaryAudio ? "waveform.circle.fill" : "waveform.badge.plus")
                                                        .foregroundStyle(isSecondaryAudio ? .cyan : .white)
                                                }
                                                .prismGlassButton()
                                                .controlSize(.small)
                                                .accessibilityLabel(isSecondaryAudio ? "Turn Off Secondary Audio Mix" : "Mix Tile Audio at 35 Percent")
                                                .help(isSecondaryAudio ? "Turn off 35% secondary audio mix" : "Mix this tile's audio at 35% underneath primary audio")
                                            }

                                            if canPromoteToHero {
                                                Button("Promote to Hero", systemImage: "arrow.up.left.square.fill", action: onPromoteToHero)
                                                    .labelStyle(.iconOnly)
                                                    .prismGlassButton()
                                                    .controlSize(.small)
                                                    .help("Promote to Hero tile (instant, zero rebuffer)")
                                            }

                                            Button("Expand to Theatre", systemImage: "arrow.up.left.and.arrow.down.right", action: onSolo)
                                                .labelStyle(.iconOnly)
                                                .prismGlassButton()
                                                .controlSize(.small)
                                                .help("Open in Full Player")

                                            Button("Close Tile", systemImage: "xmark", action: onClear)
                                                .labelStyle(.iconOnly)
                                                .prismGlassButton()
                                                .controlSize(.small)
                                                .help("Remove Channel")
                                        }
                                        .fixedSize(horizontal: true, vertical: false)
                                        .layoutPriority(1)
                                    }
                                }
                                .padding(8)
                                Spacer()

                                if (isHovered || isFocused), geo.size.height >= 165, let program {
                                    TimelineView(.periodic(from: .now, by: 30)) { context in
                                        HStack(spacing: 8) {
                                            VStack(alignment: .leading, spacing: 3) {
                                                Text(program.title)
                                                    .font(.caption2.weight(.semibold))
                                                    .foregroundStyle(.white)
                                                    .lineLimit(1)
                                                ProgressView(value: program.progress(at: context.date))
                                                    .controlSize(.mini)
                                                    .tint(.cyan)
                                            }
                                            Text(TimeFormatting.shortClock(program.endTime))
                                                .font(.system(size: 9.5, weight: .medium, design: .monospaced))
                                                .foregroundStyle(.white.opacity(0.65))
                                                .fixedSize(horizontal: true, vertical: false)
                                        }
                                        .padding(.horizontal, 9)
                                        .padding(.vertical, 5.5)
                                        .frame(maxWidth: min(geo.size.width - 16, 360), alignment: .leading)
                                        .prismGlassHUD(cornerRadius: 10)
                                        .padding(.horizontal, 8)
                                        .padding(.bottom, 8)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                    }
                                }
                            }
                        }
                    }
                    .frame(width: geo.size.width, height: geo.size.height)
                    .clipped()
                }
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: isPiPOverlay ? 14 : 12, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: isPiPOverlay ? 14 : 12, style: .continuous)
                .strokeBorder(borderColor, lineWidth: isFocused ? 2.5 : (isSecondaryAudio ? 2 : 1))
        }
        .shadow(color: isPiPOverlay ? .black.opacity(0.65) : .clear, radius: isPiPOverlay ? 18 : 0, y: 8)
        .draggable(slot.channel != nil ? "slot:\(position)" : "")
        .onHover { hovering in
            isHovered = hovering
            if hovering && audioFollowsHover && slot.channel != nil {
                onFocus()
            }
        }
        .dropDestination(for: String.self) { items, _ in
            guard let payload = items.first, !payload.isEmpty else { return false }
            onDropPayload(payload)
            return true
        }
    }
}
