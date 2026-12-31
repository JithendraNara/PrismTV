import AppKit
import PrismTVCore
import StalkerKit
import SwiftUI
import Translation
import UniformTypeIdentifiers

struct SettingsView: View {
    @Bindable var app: AppModel
    @State private var showDecryptBackupAlert: Bool = false

    @State private var backupPassphrase: String = ""
    @State private var importMergeMode: Bool = true
    @State private var backupStatusMessage: String? = nil
    @State private var backupStatusIsError: Bool = false
    @State private var pendingEncryptedImportData: Data? = nil
    @State private var decryptPassphrase: String = ""
    @State private var newProfileName: String = ""
    @State private var newProfileKidsSafe: Bool = false
    @State private var autoSyncStatusMessage: String? = nil
    @State private var autoSyncStatusIsError: Bool = false
    @State private var subtitlePreviewHDR: Bool = false

    var body: some View {
        TabView {
            Tab("General", systemImage: "gearshape") {
                generalTab
            }
            Tab("Playback", systemImage: "play.rectangle") {
                playbackTab
            }
            Tab("Subtitles", systemImage: "captions.bubble") {
                subtitlesTab
            }
            Tab("Portals", systemImage: "server.rack") {
                portalsTab
            }
            Tab("Diagnostics", systemImage: "waveform.path.ecg") {
                diagnosticsTab
            }
        }
        .frame(width: 680, height: 590)
        .preferredColorScheme(app.effectiveColorScheme)
        .translationTask(
            app.player.subtitleTranslator.downloadConfiguration,
            action: SubtitleTranslationEngine.makeDownloadAction(for: app.player.subtitleTranslator)
        )
        .alert(
            "Unlock Encrypted Backup",
            isPresented: $showDecryptBackupAlert
        ) {
            SecureField("Backup Passphrase", text: $decryptPassphrase)
            Button("Restore") {
                guard let data = pendingEncryptedImportData else { return }
                let pass = decryptPassphrase
                pendingEncryptedImportData = nil
                decryptPassphrase = ""
                showDecryptBackupAlert = false
                performBackupImport(data: data, passphrase: pass)
            }
            Button("Cancel", role: .cancel) {
                pendingEncryptedImportData = nil
                decryptPassphrase = ""
                showDecryptBackupAlert = false
            }
        } message: {
            Text("This .prismtv backup is AES-256-GCM encrypted. Enter the passphrase used during export.")
        }
    }

    private var generalTab: some View {
        Form {
            Section("Appearance") {
                Picker("Theme", selection: $app[preference: \.appearance]) {
                    ForEach(PrismPreferences.AppearanceMode.allCases, id: \.self) { mode in
                        Text(mode.displayName).tag(mode)
                    }
                }
                .pickerStyle(.segmented)
            }

            Section("Viewer Profiles") {
                ForEach(app.profiles) { profile in
                    let isActive = profile.id == app.preferences.activeProfileID
                    HStack(spacing: 10) {
                        Image(systemName: profile.icon)
                            .foregroundStyle(isActive ? Color.accentColor : .secondary)
                            .frame(width: 20)

                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 6) {
                                Text(profile.name)
                                    .font(.body.weight(isActive ? .semibold : .regular))
                                if isActive {
                                    Text("Active")
                                        .font(.caption2.weight(.semibold))
                                        .foregroundStyle(.white)
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 1.5)
                                        .background(Color.accentColor, in: .capsule)
                                }
                                if profile.enforceKidsSafeFilter {
                                    Text("Family-Safe")
                                        .font(.caption2.weight(.semibold))
                                        .foregroundStyle(.green)
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 1.5)
                                        .background(Color.green.opacity(0.16), in: .capsule)
                                }
                            }
                            Text(profile.id == ViewerProfile.defaultMainID
                                 ? "Primary profile with legacy favorites, bouquets, and history"
                                 : "Isolated favorites, watch history, bouquets, and Multi-View presets")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }

                        Spacer()

                        if !isActive {
                            Button("Switch") {
                                Task { await app.selectProfile(profile.id) }
                            }
                            .controlSize(.small)
                        }

                        if profile.id != ViewerProfile.defaultMainID {
                            Button("Delete", role: .destructive) {
                                Task { await app.deleteProfile(id: profile.id) }
                            }
                            .controlSize(.small)
                        }
                    }
                    .padding(.vertical, 2)
                }

                HStack(spacing: 8) {
                    TextField("New profile name...", text: $newProfileName)
                    Toggle("Family-Safe", isOn: $newProfileKidsSafe)
                        .toggleStyle(.checkbox)
                    Button("Add Profile") {
                        let name = newProfileName
                        let kids = newProfileKidsSafe
                        newProfileName = ""
                        newProfileKidsSafe = false
                        Task {
                            _ = await app.createProfile(
                                name: name,
                                icon: kids ? "figure.2.and.child.holdinghands" : "person.crop.circle.fill",
                                enforceKidsSafe: kids
                            )
                        }
                    }
                    .disabled(newProfileName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }

            Section("Startup") {
                Toggle("Automatically connect to last source on launch", isOn: $app[preference: \.autoConnectLastPortal])
            }

            Section("Parental Controls") {
                Toggle("Hide and lock adult / censored categories", isOn: $app.parentalLockBinding)

                if app.preferences.parentalLockEnabled {
                    HStack {
                        SecureField("Parental PIN (default 0000)", text: $app[preference: \.parentalPIN])
                        if let portalPin = app.activePortal?.accountInfo?.parentalPassword?.nilIfBlank,
                           app.preferences.parentalPIN.isEmpty {
                            Button("Use Portal PIN") {
                                app.preferences.parentalPIN = portalPin
                                app.savePreferences()
                            }
                            .controlSize(.small)
                        }
                    }
                }
            }

            Section("Metadata Enrichment (Optional)") {
                SecureField("TMDB API Key or v4 Read Token", text: $app[preference: \.tmdbAPIKey])
                Text("When blank, PrismTV automatically falls back to zero-key IMDb artwork & cast lookup. Add a TMDB token for plot overviews, ratings, and trailer links.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section("Auto-Sync Folder (iCloud Drive / Local)") {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Mirror Snapshot Folder")
                        if app.preferences.autoSyncFolderPath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                            Text("Not configured — choose an iCloud Drive or local folder to auto-mirror PrismTV-AutoSync.prismtv")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        } else {
                            Text(app.preferences.autoSyncFolderPath)
                                .font(.caption.monospaced())
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }
                    }
                    Spacer()
                    Button("Choose Folder...") {
                        chooseAutoSyncDirectory()
                    }
                    if !app.preferences.autoSyncFolderPath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        Button("Sync Now") {
                            do {
                                let url = try app.syncNowToFolder()
                                autoSyncStatusIsError = false
                                autoSyncStatusMessage = "Synced \(url.lastPathComponent) at \(TimeFormatting.shortClock(Date()))."
                            } catch {
                                autoSyncStatusIsError = true
                                autoSyncStatusMessage = error.localizedDescription
                            }
                        }
                        Button("Clear") {
                            app.preferences.autoSyncFolderPath = ""
                            app.preferences.autoSyncFolderBookmark = nil
                            app.savePreferences()
                            autoSyncStatusMessage = nil
                        }
                    }
                }
                if let msg = autoSyncStatusMessage {
                    Text(msg)
                        .font(.caption)
                        .foregroundStyle(autoSyncStatusIsError ? .red : .green)
                }
            }

            Section("Backup & Restore (.prismtv)") {
                SecureField("Optional Encryption Passphrase (AES-256-GCM)", text: $backupPassphrase)

                Picker("Import Mode", selection: $importMergeMode) {
                    Text("Merge with Current Setup").tag(true)
                    Text("Replace All Settings & Sources").tag(false)
                }
                .pickerStyle(.segmented)

                HStack {
                    Button("Export Backup (.prismtv)...", systemImage: "square.and.arrow.up") {
                        exportBackupFile()
                    }
                    Button("Import Backup...", systemImage: "square.and.arrow.down") {
                        importBackupFile()
                    }
                    Spacer()
                }

                if let status = backupStatusMessage {
                    Text(status)
                        .font(.caption)
                        .foregroundStyle(backupStatusIsError ? .red : .green)
                } else {
                    Text("Exports portals, favorites, custom bouquets, channel renames, Multi-View presets, and preferences. Leave passphrase blank for plain JSON or set one for AES-256-GCM encryption.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            Section("Cache") {
                HStack {
                    Text("Clear cached channel lists and categories")
                    Spacer()
                    Button("Clear Cache") {
                        Task { await app.clearAllCaches() }
                    }
                }
            }
        }
        .formStyle(.grouped)
    }

    private var playbackTab: some View {
        Form {
            Section("Live TV") {
                Picker("Live DVR Timeshift Window", selection: $app[preference: \.liveDVRWindowSeconds]) {
                    Text("Off").tag(0)
                    Text("5 minutes").tag(300)
                    Text("15 minutes").tag(900)
                    Text("30 minutes").tag(1800)
                }

                LabeledContent("Live Buffer") {
                    HStack(spacing: 10) {
                        Text("Automatic (Per Channel & Server)")
                            .foregroundStyle(.secondary)
                        let learnedCount = app.liveBufferProfiles.channelProfiles.count
                        if learnedCount > 0 {
                            Button("Reset Learned Buffers (\(learnedCount))") {
                                app.resetAllAdaptiveBuffers()
                            }
                        }
                    }
                }

                Toggle("Group duplicate SD / HD / FHD / 4K channel variants in Live TV", isOn: $app[preference: \.groupChannelVariants])

                Picker("Channel Surfing (Up / Down)", selection: $app[preference: \.liveSurfDirection]) {
                    ForEach(PrismPreferences.LiveSurfDirection.allCases, id: \.self) { dir in
                        Text(dir.displayName).tag(dir)
                    }
                }

                Toggle("Auto-retry with alternate User-Agent on stream refusal (HTTP 401/403)", isOn: $app[preference: \.autoRetryAlternateUserAgent])
            }

            Section("Cinema & Enhancement") {
                Picker("Skip Interval", selection: $app[preference: \.skipIntervalSeconds]) {
                    Text("5s").tag(5)
                    Text("10s").tag(10)
                    Text("15s").tag(15)
                    Text("30s").tag(30)
                }
                .pickerStyle(.segmented)

                Picker("Subtitle Size", selection: $app[preference: \.subtitleSize]) {
                    ForEach(PrismPreferences.SubtitleSize.allCases, id: \.self) { sz in
                        Text(sz.displayName).tag(sz)
                    }
                }

                Toggle("Convert bitmap broadcast subtitles to sharp text (Apple Vision OCR)", isOn: $app.bitmapSubtitleOCRBinding)

                Toggle("Auto-play next episode with countdown", isOn: $app[preference: \.autoPlayNextEpisode])

                Toggle("Night Mode & loudness normalization by default", isOn: $app[preference: \.enableLoudnessNormalization])

                Picker("Picture Clarity & Upscaling", selection: $app.liveClarityModeBinding) {
                    ForEach(PrismPreferences.LiveClarityMode.allCases, id: \.self) { mode in
                        Text(mode.displayName).tag(mode)
                    }
                }
            }

            Section("Engine & Dynamic Range") {
                Picker("Untagged Video Color", selection: $app[preference: \.untaggedVideoColor]) {
                    ForEach(PrismPreferences.UntaggedVideoColorMode.allCases, id: \.self) { mode in
                        Text(mode.displayName).tag(mode)
                    }
                }
                Text("Fixes washed-out untagged HDR10 or HLG sports feeds that omit color metadata.")
                    .font(.caption)
                    .foregroundStyle(.secondary)

                Picker("Dolby Vision", selection: $app[preference: \.dolbyVisionMode]) {
                    ForEach(PrismPreferences.DolbyVisionMode.allCases, id: \.self) { mode in
                        Text(mode.displayName).tag(mode)
                    }
                }

                Picker("Audio Output Bridge", selection: $app[preference: \.audioBridgePreference]) {
                    ForEach(PrismPreferences.AudioBridgePreference.allCases, id: \.self) { mode in
                        Text(mode.displayName).tag(mode)
                    }
                }

                Picker("Stream Probe Depth", selection: $app[preference: \.streamProbeProfile]) {
                    ForEach(PrismPreferences.StreamProbeProfile.allCases, id: \.self) { mode in
                        Text(mode.displayName).tag(mode)
                    }
                }

                Picker("VOD Forward Buffer", selection: $app[preference: \.vodForwardBufferSegments]) {
                    Text("Automatic").tag(0)
                    Text("10 segments").tag(10)
                    Text("20 segments").tag(20)
                    Text("40 segments").tag(40)
                    Text("60 segments").tag(60)
                }
            }

            Section("Track Preferences") {
                TextField("Preferred Audio Language (ISO code)", text: $app[preference: \.preferredAudioLanguage], prompt: Text("en"))

                TextField("Preferred Subtitle Language (leave blank for off)", text: $app[preference: \.preferredSubtitleLanguage], prompt: Text("en"))
            }

            Section("Game Controller / Couch Mode") {
                Toggle("Enable Game Controller Playback & Navigation", isOn: Binding(
                    get: { app.preferences.enableGameController },
                    set: { enabled in
                        app.preferences.enableGameController = enabled
                        app.gameController.isEnabled = enabled
                        app.savePreferences()
                    }
                ))

                HStack(spacing: 8) {
                    Circle()
                        .fill(app.gameController.connectedControllerNames.isEmpty ? Color.secondary.opacity(0.45) : Color.green)
                        .frame(width: 8, height: 8)
                    if app.gameController.connectedControllerNames.isEmpty {
                        Text("No Bluetooth or USB controller connected")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    } else {
                        Text("Connected: \(app.gameController.connectedControllerNames.joined(separator: ", "))")
                            .font(.caption.weight(.medium))
                    }
                    Spacer()
                }

                Text("A: Play/Pause · B: Back/Dismiss · X: Subtitles · Y: Zapper/Favorite · LB/RB: Replay/Live or Skip · D-Pad: Zap/Step · Sticks: Seek & Volume · Menu: Theatre")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }

    private var subtitlesTab: some View {
        let translator = app.player.subtitleTranslator
        return Form {
            Section {
                VStack(alignment: .leading, spacing: 10) {
                    SubtitleStylePreviewView(
                        style: app.preferences.subtitleStyle,
                        basePointSize: app.preferences.subtitleSize.pointSize,
                        translation: app.preferences.subtitleTranslation,
                        isHDRPreview: subtitlePreviewHDR,
                        height: 118
                    )

                    HStack(spacing: 8) {
                        ForEach(SubtitleStylePreferences.StylePreset.allCases, id: \.self) { preset in
                            let selected = app.preferences.subtitleStyle.matchedPreset == preset
                            Button(preset.displayName) {
                                let prevSDH = app.preferences.subtitleStyle.stripSDHAnnotations
                                let prevTop = app.preferences.subtitleStyle.honorTopAlignmentTags
                                var next = SubtitleStylePreferences.preset(preset)
                                next.stripSDHAnnotations = prevSDH
                                next.honorTopAlignmentTags = prevTop
                                app.preferences.subtitleStyle = next
                                app.savePreferences()
                            }
                            .buttonStyle(.bordered)
                            .tint(selected ? .accentColor : nil)
                            .controlSize(.small)
                        }
                        Spacer()
                        Toggle("HDR Preview", isOn: $subtitlePreviewHDR)
                            .toggleStyle(.checkbox)
                            .controlSize(.small)
                    }
                }
                .padding(.vertical, 4)
            } header: {
                HStack {
                    Text("Live Broadcast Preview")
                    Spacer()
                    Button("Reset Style") {
                        app.preferences.subtitleStyle = SubtitleStylePreferences()
                        app.savePreferences()
                    }
                    .controlSize(.mini)
                    .buttonStyle(.link)
                }
            }

            Section("On-Device AI Live Translation (macOS Translation)") {
                Toggle("Enable On-Device AI Subtitle Translation", isOn: subtitleTranslationBinding(\.isEnabled))

                Picker("Source Language", selection: subtitleTranslationBinding(\.sourceLanguageCode)) {
                    Text("Auto-Detect (Track + Apple NaturalLanguage)").tag("auto")
                    ForEach(SubtitleTranslationPreferences.commonLanguages) { lang in
                        Text(lang.name).tag(lang.code)
                    }
                }

                Picker("Target Language", selection: subtitleTranslationBinding(\.targetLanguageCode)) {
                    ForEach(SubtitleTranslationPreferences.commonLanguages) { lang in
                        Text(lang.name).tag(lang.code)
                    }
                }

                Picker("Subtitle Display Mode", selection: subtitleTranslationBinding(\.displayMode)) {
                    ForEach(SubtitleTranslationPreferences.DisplayMode.allCases, id: \.self) { mode in
                        Text(mode.displayName).tag(mode)
                    }
                }
                .pickerStyle(.segmented)

                Picker("Translation Strategy", selection: subtitleTranslationBinding(\.latencyMode)) {
                    ForEach(SubtitleTranslationPreferences.LatencyMode.allCases, id: \.self) { mode in
                        Text(mode.displayName).tag(mode)
                    }
                }
                .pickerStyle(.segmented)

                HStack(spacing: 8) {
                    Text(translator.status.label)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    if translator.status.isNeedsDownload {
                        Button("Download Language Pack…") {
                            translator.requestLanguagePackDownload(
                                preferences: app.preferences.subtitleTranslation,
                                isLive: app.player.currentItem?.isLive ?? true
                            )
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                    } else if app.preferences.subtitleTranslation.isEnabled
                        && app.preferences.subtitleTranslation.sourceLanguageCode != "auto" {
                        Button("Check / Download Pack") {
                            translator.configure(
                                preferences: app.preferences.subtitleTranslation,
                                trackLanguage: nil,
                                sampleTexts: [],
                                isLive: false,
                                forceRecheck: true
                            )
                        }
                        .controlSize(.small)
                    }
                }
            }

            Section("Appearance Studio") {
                Picker("Base Size", selection: $app[preference: \.subtitleSize]) {
                    ForEach(PrismPreferences.SubtitleSize.allCases, id: \.self) { sz in
                        Text(sz.displayName).tag(sz)
                    }
                }
                .pickerStyle(.segmented)

                Picker("Font Design", selection: subtitleStyleBinding(\.fontDesign)) {
                    ForEach(SubtitleStylePreferences.FontDesign.allCases, id: \.self) { design in
                        Text(design.displayName).tag(design)
                    }
                }

                Picker("Font Weight", selection: subtitleStyleBinding(\.fontWeight)) {
                    ForEach(SubtitleStylePreferences.FontWeightChoice.allCases, id: \.self) { weight in
                        Text(weight.displayName).tag(weight)
                    }
                }

                HStack {
                    Text("Fine Text Scale")
                    Spacer()
                    Slider(value: subtitleStyleBinding(\.fontScale), in: 0.70...1.60)
                        .frame(width: 200)
                    Text("\(Int((app.preferences.subtitleStyle.fontScale * 100).rounded()))%")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .frame(width: 42, alignment: .trailing)
                }

                Picker("Primary Text Color", selection: subtitleStyleBinding(\.textColor)) {
                    ForEach(SubtitleStylePreferences.TextColorPreset.allCases, id: \.self) { preset in
                        Text(preset.displayName).tag(preset)
                    }
                }

                Picker("Secondary / Original Color", selection: subtitleStyleBinding(\.secondaryTextColor)) {
                    ForEach(SubtitleStylePreferences.TextColorPreset.allCases, id: \.self) { preset in
                        Text(preset.displayName).tag(preset)
                    }
                }

                Picker("Text Edge Style", selection: subtitleStyleBinding(\.edgeStyle)) {
                    ForEach(SubtitleStylePreferences.EdgeStyle.allCases, id: \.self) { edge in
                        Text(edge.displayName).tag(edge)
                    }
                }

                Picker("Backdrop Style", selection: subtitleStyleBinding(\.backgroundStyle)) {
                    ForEach(SubtitleStylePreferences.BackgroundStyle.allCases, id: \.self) { bg in
                        Text(bg.displayName).tag(bg)
                    }
                }

                if app.preferences.subtitleStyle.backgroundStyle != .none {
                    HStack {
                        Text("Backdrop Opacity")
                        Spacer()
                        Slider(value: subtitleStyleBinding(\.backgroundOpacity), in: 0.0...0.95)
                            .frame(width: 200)
                        Text("\(Int((app.preferences.subtitleStyle.backgroundOpacity * 100).rounded()))%")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                            .frame(width: 42, alignment: .trailing)
                    }
                }

                HStack {
                    Text("Vertical Position Offset")
                    Spacer()
                    Slider(value: subtitleStyleBinding(\.bottomOffsetPoints), in: 12...140)
                        .frame(width: 200)
                    Text("\(Int(app.preferences.subtitleStyle.bottomOffsetPoints.rounded())) pt")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .frame(width: 42, alignment: .trailing)
                }

                HStack {
                    Text("Max Line Width")
                    Spacer()
                    Slider(value: subtitleStyleBinding(\.maxWidthFraction), in: 0.55...0.95)
                        .frame(width: 200)
                    Text("\(Int((app.preferences.subtitleStyle.maxWidthFraction * 100).rounded()))%")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .frame(width: 42, alignment: .trailing)
                }

                HStack {
                    Text("HDR Subtitle Dimming")
                    Spacer()
                    Slider(value: subtitleStyleBinding(\.hdrDimming), in: 0.50...1.0)
                        .frame(width: 200)
                    Text("\(Int((app.preferences.subtitleStyle.hdrDimming * 100).rounded()))%")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .frame(width: 42, alignment: .trailing)
                }
            }

            Section("Smart Subtitle Processing") {
                Toggle("Convert DVB / PGS bitmap subtitles to crisp text (Apple Vision OCR)", isOn: $app.bitmapSubtitleOCRBinding)

                Toggle("Strip SDH cues ([music], (sighs), SPEAKER: prefixes)", isOn: subtitleStyleBinding(\.stripSDHAnnotations))

                Toggle("Honor ASS top-aligned signs & credits (\\an8)", isOn: subtitleStyleBinding(\.honorTopAlignmentTags))
            }
        }
        .formStyle(.grouped)
        .onAppear {
            app.player.subtitleTranslator.refreshSupportedLanguages()
        }
    }

    private func subtitleStyleBinding<Value>(_ keyPath: WritableKeyPath<SubtitleStylePreferences, Value>) -> Binding<Value> {
        Binding(
            get: { app.preferences.subtitleStyle[keyPath: keyPath] },
            set: { newValue in
                app.preferences.subtitleStyle[keyPath: keyPath] = newValue
                app.preferences.subtitleStyle = app.preferences.subtitleStyle.clamped()
                app.savePreferences()
                app.player.activeSubtitleStripSDH = app.preferences.subtitleStyle.stripSDHAnnotations
            }
        )
    }

    private func subtitleTranslationBinding<Value>(_ keyPath: WritableKeyPath<SubtitleTranslationPreferences, Value>) -> Binding<Value> {
        Binding(
            get: { app.preferences.subtitleTranslation[keyPath: keyPath] },
            set: { newValue in
                app.preferences.subtitleTranslation[keyPath: keyPath] = newValue
                app.savePreferences()
                app.player.refreshSubtitleTranslation(
                    preferences: app.preferences.subtitleTranslation,
                    stripSDH: app.preferences.subtitleStyle.stripSDHAnnotations
                )
            }
        )
    }

    private var portalsTab: some View {
        VStack(spacing: 0) {
            List {
                ForEach(app.portals) { portal in
                    HStack {
                        VStack(alignment: .leading, spacing: 3) {
                            HStack(spacing: 6) {
                                Text(portal.displayName)
                                    .font(.headline)
                                if portal.id == app.activePortalID {
                                    Text("Active")
                                        .font(.caption2.weight(.semibold))
                                        .foregroundStyle(.white)
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 1.5)
                                        .background { Capsule().fill(Color.green) }
                                }
                            }
                            Text("\(portal.providerKind.displayName) · \(portal.resolvedEndpointURL ?? portal.portalURL) · \(portal.identitySubtitle)")
                                .font(.caption.monospaced())
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                            if let expiry = portal.accountInfo?.expirationDate {
                                Text("Expires: \(expiry)")
                                    .font(.caption2)
                                    .foregroundStyle(.tertiary)
                            }
                        }
                        Spacer()
                        Button("Edit") {
                            app.editingPortal = portal
                        }
                        Button("Delete", role: .destructive) {
                            Task { await app.deletePortal(id: portal.id) }
                        }
                    }
                    .padding(.vertical, 4)
                }
            }

            Divider()
            HStack {
                Button("Add Portal", systemImage: "plus") {
                    app.showingAddPortalSheet = true
                }
                Spacer()
            }
            .padding(12)
        }
    }

    private var diagnosticsTab: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Redacted Stalker API Log (\(app.debugLogs.count))")
                    .font(.headline)
                Spacer()
                Button("Refresh") {
                    Task { await app.refreshDebugLogs() }
                }
                Button("Copy Summary") {
                    copyDiagnosticsToPasteboard()
                }
                Button("Clear") {
                    Task { await app.clearDebugLogs() }
                }
            }
            .padding(12)

            Divider()

            if app.debugLogs.isEmpty {
                ContentUnavailableView(
                    "No Requests Logged",
                    systemImage: "doc.text.magnifyingglass",
                    description: Text("Portal API calls will appear here with tokens and cookies automatically redacted.")
                )
            } else {
                List(app.debugLogs) { entry in
                    HStack(spacing: 10) {
                        Text(entry.timestamp.formatted(date: .omitted, time: .standard))
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                            .frame(width: 72, alignment: .leading)

                        Text(entry.action)
                            .font(.caption.monospaced().weight(.medium))
                            .frame(width: 150, alignment: .leading)
                            .lineLimit(1)

                        Text(entry.statusCode > 0 ? "\(entry.statusCode)" : "ERR")
                            .font(.caption.monospacedDigit().weight(.semibold))
                            .foregroundStyle(entry.outcome == "ok" ? .green : .red)
                            .frame(width: 34)

                        Text("\(entry.durationMs)ms")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                            .frame(width: 52, alignment: .trailing)

                        Text(entry.detail)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
                .listStyle(.inset)
            }
        }
        .task {
            await app.refreshDebugLogs()
        }
    }

    private func copyDiagnosticsToPasteboard() {
        let lines = app.debugLogs.prefix(60).map { entry in
            "[\(entry.timestamp.ISO8601Format())] \(entry.action) host=\(entry.endpointHost) status=\(entry.statusCode) \(entry.durationMs)ms \(entry.outcome) (\(entry.detail))"
        }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(lines.joined(separator: "\n"), forType: .string)
    }

    private func chooseAutoSyncDirectory() {
        let panel = NSOpenPanel()
        panel.title = "Choose Auto-Sync Folder (iCloud Drive or Local)"
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        let iCloudDir = FileManager.default.url(forUbiquityContainerIdentifier: nil)?
            .appending(path: "Documents", directoryHint: .isDirectory)
            ?? FileManager.default.homeDirectoryForCurrentUser
            .appending(path: "Library/Mobile Documents/com~apple~CloudDocs", directoryHint: .isDirectory)
        if !app.preferences.autoSyncFolderPath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            if let resolved = app.preferences.autoSyncFolderBookmark.flatMap(SecurityScopedBookmarkHelper.resolveBookmark) {
                panel.directoryURL = resolved.url
            } else {
                panel.directoryURL = URL(
                    filePath: (app.preferences.autoSyncFolderPath as NSString).expandingTildeInPath,
                    directoryHint: .isDirectory
                )
            }
        } else if FileManager.default.fileExists(atPath: iCloudDir.path(percentEncoded: false)) {
            panel.directoryURL = iCloudDir
        }
        if panel.runModal() == .OK, let url = panel.url {
            app.preferences.autoSyncFolderPath = url.path(percentEncoded: false)
            app.preferences.autoSyncFolderBookmark = SecurityScopedBookmarkHelper.createBookmark(for: url)
            app.savePreferences()
            do {
                let dest = try app.syncNowToFolder()
                autoSyncStatusIsError = false
                autoSyncStatusMessage = "Auto-sync active: wrote \(dest.lastPathComponent)."
            } catch {
                autoSyncStatusIsError = true
                autoSyncStatusMessage = error.localizedDescription
            }
        }
    }

    private func exportBackupFile() {
        let panel = NSSavePanel()
        panel.title = "Export PrismTV Backup"
        let stamp = Date.VerbatimFormatStyle(
            format: "\(year: .padded(4))\(month: .twoDigits)\(day: .twoDigits)",
            locale: Locale(identifier: "en_US_POSIX"),
            timeZone: .autoupdatingCurrent,
            calendar: Calendar(identifier: .gregorian)
        ).format(Date())
        panel.nameFieldStringValue = "PrismTV-Backup-\(stamp).prismtv"
        let backupType = UTType("com.jithendranara.prismtv.backup") ?? UTType(filenameExtension: "prismtv") ?? .json
        panel.allowedContentTypes = [backupType]
        guard panel.runModal() == .OK, let url = panel.url else { return }

        do {
            let pass = backupPassphrase.trimmingCharacters(in: .whitespacesAndNewlines)
            let data = try app.exportBackupData(passphrase: pass.isEmpty ? nil : pass)
            try data.write(to: url, options: .atomic)
            backupStatusIsError = false
            backupStatusMessage = pass.isEmpty
                ? "Exported backup to \(url.lastPathComponent)."
                : "Exported AES-256-GCM encrypted backup to \(url.lastPathComponent)."
        } catch {
            backupStatusIsError = true
            backupStatusMessage = "Export failed: \(error.localizedDescription)"
        }
    }

    private func importBackupFile() {
        let panel = NSOpenPanel()
        panel.title = "Import PrismTV Backup"
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        let backupType = UTType("com.jithendranara.prismtv.backup") ?? UTType(filenameExtension: "prismtv") ?? .json
        panel.allowedContentTypes = [backupType, .json]
        guard panel.runModal() == .OK, let url = panel.url else { return }

        do {
            let data = try Data(contentsOf: url)
            let pass = backupPassphrase.trimmingCharacters(in: .whitespacesAndNewlines)
            if PrismBackupService.isEncrypted(data) && pass.isEmpty {
                pendingEncryptedImportData = data
                decryptPassphrase = ""
                showDecryptBackupAlert = true
                return
            }
            performBackupImport(data: data, passphrase: pass.isEmpty ? nil : pass)
        } catch {
            backupStatusIsError = true
            backupStatusMessage = "Unable to read backup file: \(error.localizedDescription)"
        }
    }

    private func performBackupImport(data: Data, passphrase: String?) {
        Task { @MainActor in
            do {
                let count = try await app.importBackupData(
                    data,
                    passphrase: passphrase,
                    merge: importMergeMode
                )
                backupStatusIsError = false
                backupStatusMessage = "Restored \(count) source\(count == 1 ? "" : "s"), bouquets, presets, and preferences."
            } catch {
                backupStatusIsError = true
                backupStatusMessage = error.localizedDescription
            }
        }
    }
}
