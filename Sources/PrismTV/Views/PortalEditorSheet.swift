import AppKit
import StalkerKit
import SwiftUI
import UniformTypeIdentifiers

struct PortalEditorSheet: View {
    let app: AppModel
    let existingPortal: StalkerPortal?

    @Environment(\.dismiss) private var dismiss

    @State private var providerKind: IPTVProviderKind
    @State private var name: String
    @State private var portalURL: String
    @State private var localFileBookmark: Data?
    @State private var macAddress: String
    @State private var xtreamUsername: String
    @State private var xtreamPassword: String
    @State private var xtreamPreferHLS: Bool
    @State private var epgXMLTVURL: String
    @State private var epgTimeOffsetMinutes: Int
    @State private var showAdvanced: Bool
    @State private var login: String
    @State private var password: String
    @State private var serialNumber: String
    @State private var deviceID: String
    @State private var deviceID2: String
    @State private var signature: String
    @State private var stbType: String
    @State private var timezone: String
    @State private var customUserAgent: String

    @State private var isTesting: Bool
    @State private var testResult: StalkerConnectionResult?
    @State private var testError: String?

    init(app: AppModel, existingPortal: StalkerPortal? = nil) {
        self.app = app
        self.existingPortal = existingPortal

        let p = existingPortal
        self.providerKind = p?.providerKind ?? .stalker
        self.name = p?.name ?? ""
        self.portalURL = p?.portalURL ?? ""
        self.localFileBookmark = p?.localFileBookmark
        self.macAddress = p?.macAddress ?? StalkerIdentity.generateRandomMAGMAC()
        self.xtreamUsername = p?.xtreamUsername ?? ""
        self.xtreamPassword = p?.xtreamPassword ?? ""
        self.xtreamPreferHLS = p?.xtreamPreferHLS ?? false
        self.epgXMLTVURL = p?.epgXMLTVURL ?? ""
        self.epgTimeOffsetMinutes = p?.epgTimeOffsetMinutes ?? 0
        self.showAdvanced = (p?.login != nil || p?.serialNumber != nil || p?.deviceID != nil)
        self.login = p?.login ?? ""
        self.password = p?.password ?? ""
        self.serialNumber = p?.serialNumber ?? ""
        self.deviceID = p?.deviceID ?? ""
        self.deviceID2 = p?.deviceID2 ?? ""
        self.signature = p?.signature ?? ""
        self.stbType = p?.stbType ?? "MAG250"
        self.timezone = p?.timezone ?? TimeZone.current.identifier
        self.customUserAgent = p?.customUserAgent ?? ""
        self.isTesting = false
        self.testResult = nil
        self.testError = nil
    }

    private var normalizedMAC: String {
        StalkerIdentity.normalizeMAC(macAddress)
    }

    private var isMACValid: Bool {
        StalkerIdentity.isValidMAC(macAddress)
    }

    private var canSave: Bool {
        let trimmedURL = portalURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedURL.isEmpty else { return false }
        switch providerKind {
        case .stalker:
            return isMACValid
        case .xtream:
            return !xtreamUsername.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                && !xtreamPassword.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        case .m3u:
            return true
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(existingPortal == nil ? "Add IPTV Source" : "Edit IPTV Source")
                        .font(.title2.weight(.bold))
                    Text("Connect Stalker / Ministra MAC portals, Xtream Codes servers, or M3U / XMLTV playlists.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
            }
            .padding(.horizontal, 20)
            .padding(.top, 18)
            .padding(.bottom, 10)

            Picker("Provider", selection: $providerKind) {
                ForEach(IPTVProviderKind.allCases, id: \.self) { kind in
                    Label(kind.displayName, systemImage: kind.systemImage).tag(kind)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .padding(.horizontal, 20)
            .padding(.bottom, 10)
            .disabled(existingPortal != nil)

            Form {
                Section("Source Details") {
                    TextField("Name (Optional)", text: $name, prompt: Text("Living Room TV"))

                    switch providerKind {
                    case .stalker:
                        TextField("Portal URL", text: $portalURL, prompt: Text("http://portal.example.com:8080/c/"))
                            .textContentType(.URL)
                            .font(.body.monospaced())

                        HStack {
                            TextField("MAC Address", text: $macAddress, prompt: Text("00:1A:79:XX:XX:XX"))
                                .font(.body.monospaced())
                                .onSubmit {
                                    macAddress = normalizedMAC
                                }

                            Button("Generate") {
                                macAddress = StalkerIdentity.generateRandomMAGMAC()
                            }
                            .controlSize(.small)
                        }

                        if !macAddress.isEmpty && !isMACValid {
                            Label("Enter 12 hex characters (e.g. 00:1A:79:AA:BB:CC).", systemImage: "exclamationmark.triangle.fill")
                                .font(.caption)
                                .foregroundStyle(.orange)
                        } else if isMACValid && !StalkerIdentity.isInfomirOUI(macAddress) {
                            Label("Tip: Most Stalker portals expect Infomir MAG OUI prefix 00:1A:79.", systemImage: "info.circle")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }

                    case .xtream:
                        TextField("Server URL", text: $portalURL, prompt: Text("http://provider.example.com:8080"))
                            .textContentType(.URL)
                            .font(.body.monospaced())
                        TextField("Username", text: $xtreamUsername)
                            .font(.body.monospaced())
                        SecureField("Password", text: $xtreamPassword)
                        Toggle("Prefer HLS (.m3u8) over MPEG-TS (.ts) for Live TV", isOn: $xtreamPreferHLS)

                    case .m3u:
                        HStack {
                            TextField("Playlist URL or Local File", text: $portalURL, prompt: Text("https://example.com/playlist.m3u8"))
                                .textContentType(.URL)
                                .font(.body.monospaced())

                            Button("Browse File...") {
                                pickLocalM3UFile()
                            }
                            .controlSize(.small)
                        }
                        Text("Supports #EXTM3U x-tvg-url, #EXTVLCOPT/#KODIPROP headers, Catch-Up attributes, and automatic S01E01 Series grouping.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }

                Section("TV Guide (XMLTV Override & Time Shift)") {
                    TextField(
                        "External XMLTV EPG URL (Optional .xml or .xml.gz)",
                        text: $epgXMLTVURL,
                        prompt: Text("https://epg.example.com/guide.xml.gz")
                    )
                    .font(.caption.monospaced())

                    Stepper(
                        "EPG Time Offset: \(formattedOffset(epgTimeOffsetMinutes))",
                        value: $epgTimeOffsetMinutes,
                        in: -720...720,
                        step: 30
                    )
                }

                if providerKind == .stalker {
                    Section {
                        DisclosureGroup("Advanced STB Identity & Credentials", isExpanded: $showAdvanced) {
                            TextField("Login (Optional, Status 2 portals)", text: $login)
                            SecureField("Password (Optional)", text: $password)

                            Picker("STB Model", selection: $stbType) {
                                ForEach(StalkerIdentity.supportedSTBModels, id: \.self) { model in
                                    Text(model).tag(model)
                                }
                            }

                            TextField("Timezone (IANA)", text: $timezone, prompt: Text("America/New_York"))
                                .font(.body.monospaced())

                            TextField("Serial Number (Optional)", text: $serialNumber)
                                .font(.body.monospaced())
                            TextField("Device ID (Optional)", text: $deviceID)
                                .font(.body.monospaced())
                            TextField("Device ID 2 (Optional)", text: $deviceID2)
                                .font(.body.monospaced())
                            TextField("Signature (Optional)", text: $signature)
                                .font(.body.monospaced())

                            HStack {
                                Button("Derive from MAC (StbEmu)") {
                                    let derived = StalkerIdentity.deriveStbEmuIdentity(forMAC: normalizedMAC)
                                    serialNumber = derived.serialNumber
                                    deviceID = derived.deviceID
                                    deviceID2 = derived.deviceID2
                                    signature = derived.signature
                                }
                                .disabled(!isMACValid)

                                Button("Clear IDs") {
                                    serialNumber = ""
                                    deviceID = ""
                                    deviceID2 = ""
                                    signature = ""
                                }
                            }

                            Text("Warning: Stalker servers permanently pin the first non-empty Device ID submitted for a MAC. Leave blank unless your provider requires StbEmu IDs.")
                                .font(.caption)
                                .foregroundStyle(.secondary)

                            TextField("Custom User-Agent (Optional)", text: $customUserAgent)
                                .font(.caption.monospaced())
                        }
                    }
                } else {
                    Section("Network") {
                        TextField("Custom User-Agent (Optional)", text: $customUserAgent)
                            .font(.caption.monospaced())
                    }
                }

                Section("Connection Test") {
                    HStack {
                        Button {
                            Task { await runConnectionTest() }
                        } label: {
                            HStack(spacing: 6) {
                                if isTesting {
                                    ProgressView()
                                        .controlSize(.small)
                                }
                                Text(isTesting ? "Testing Source..." : "Test Connection")
                            }
                        }
                        .disabled(!canSave || isTesting)

                        Spacer()
                    }

                    if let testResult {
                        VStack(alignment: .leading, spacing: 5) {
                            Label("Connected (\(providerKind.displayName))", systemImage: "checkmark.circle.fill")
                                .foregroundStyle(.green)
                                .font(.callout.weight(.semibold))
                            Text("Endpoint: \(testResult.resolvedEndpointURL)")
                                .font(.caption.monospaced())
                                .foregroundStyle(.secondary)
                            if let exp = testResult.accountInfo?.expirationDate {
                                Text("Account Expiry: \(exp)")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            if let active = testResult.accountInfo?.activeConnections,
                               let maxC = testResult.accountInfo?.maxConnections {
                                Text("Connections: \(active) / \(maxC)")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            if let tariff = testResult.accountInfo?.tariffPlan {
                                Text("Plan: \(tariff)")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }

                    if let testError {
                        Label(testError, systemImage: "xmark.octagon.fill")
                            .font(.caption)
                            .foregroundStyle(.red)
                    }
                }
            }
            .formStyle(.grouped)

            Divider()

            HStack {
                Button("Cancel") {
                    dismiss()
                }
                .keyboardShortcut(.cancelAction)

                Spacer()

                Button(existingPortal == nil ? "Add & Connect" : "Save & Reconnect") {
                    let portal = buildDraftPortal(preservingDiscovery: true)
                    dismiss()
                    Task {
                        await app.savePortal(portal, connectImmediately: true)
                    }
                }
                .prismGlassButton(prominent: true)
                .keyboardShortcut(.defaultAction)
                .disabled(!canSave)
            }
            .padding(16)
        }
        .frame(width: 600, height: 670)
        .preferredColorScheme(app.effectiveColorScheme)
    }

    private func pickLocalM3UFile() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [
            UTType(filenameExtension: "m3u") ?? .plainText,
            UTType(filenameExtension: "m3u8") ?? .plainText,
            .plainText,
        ]
        if panel.runModal() == .OK, let url = panel.url {
            portalURL = url.absoluteString
            localFileBookmark = SecurityScopedBookmarkHelper.createBookmark(for: url)
            if name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                name = url.deletingPathExtension().lastPathComponent
            }
        }
    }

    private func formattedOffset(_ minutes: Int) -> String {
        if minutes == 0 { return "0h 00m" }
        let sign = minutes > 0 ? "+" : "-"
        let absMin = abs(minutes)
        let hours = absMin / 60
        let mins = (absMin % 60).formatted(.number.precision(.integerLength(2)).grouping(.never))
        return "\(sign)\(hours)h \(mins)m"
    }

    private func buildDraftPortal(preservingDiscovery: Bool) -> StalkerPortal {
        let trimmedPortalURL = portalURL.trimmingCharacters(in: .whitespacesAndNewlines)
        let isLocalFile = trimmedPortalURL.lowercased().hasPrefix("file://") || trimmedPortalURL.hasPrefix("/")
        var portal = StalkerPortal(
            id: existingPortal?.id ?? UUID(),
            name: name.trimmingCharacters(in: .whitespacesAndNewlines),
            providerKind: providerKind,
            portalURL: trimmedPortalURL,
            localFileBookmark: isLocalFile ? localFileBookmark : nil,
            resolvedEndpointURL: preservingDiscovery ? (testResult?.resolvedEndpointURL ?? existingPortal?.resolvedEndpointURL) : nil,
            portalMode: preservingDiscovery ? (testResult?.mode ?? existingPortal?.portalMode ?? .unknown) : .unknown,
            macAddress: providerKind == .stalker ? normalizedMAC : "00:1A:79:00:00:00",
            serialNumber: serialNumber.nilIfBlank,
            deviceID: deviceID.nilIfBlank,
            deviceID2: deviceID2.nilIfBlank,
            signature: signature.nilIfBlank,
            login: login.nilIfBlank,
            password: password.nilIfBlank,
            xtreamUsername: xtreamUsername.nilIfBlank,
            xtreamPassword: xtreamPassword.nilIfBlank,
            xtreamPreferHLS: xtreamPreferHLS,
            epgXMLTVURL: epgXMLTVURL.nilIfBlank,
            epgTimeOffsetMinutes: epgTimeOffsetMinutes,
            timezone: timezone.nilIfBlank ?? TimeZone.current.identifier,
            stbType: stbType,
            customUserAgent: customUserAgent.nilIfBlank,
            persistedToken: preservingDiscovery ? (testResult?.token ?? existingPortal?.persistedToken) : nil,
            accountInfo: preservingDiscovery ? (testResult?.accountInfo ?? existingPortal?.accountInfo) : nil,
            createdAt: existingPortal?.createdAt ?? Date(),
            lastConnectedAt: existingPortal?.lastConnectedAt
        )

        if let existing = existingPortal,
           (existing.portalURL != portal.portalURL || existing.macAddress != portal.macAddress || existing.xtreamUsername != portal.xtreamUsername) && testResult == nil {
            portal.resolvedEndpointURL = nil
            portal.portalMode = .unknown
            portal.persistedToken = nil
        }
        return portal
    }

    private func runConnectionTest() async {
        if providerKind == .stalker {
            macAddress = normalizedMAC
        }
        isTesting = true
        testResult = nil
        testError = nil
        defer { isTesting = false }

        let draft = buildDraftPortal(preservingDiscovery: false)
        do {
            testResult = try await app.testPortalConnection(draft)
        } catch {
            testError = error.localizedDescription
        }
    }
}
