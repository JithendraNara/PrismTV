import Foundation

public enum IPTVProviderKind: String, Codable, Sendable, Hashable, CaseIterable {
    case stalker
    case xtream
    case m3u

    public var displayName: String {
        switch self {
        case .stalker: return "Stalker / MAC"
        case .xtream: return "Xtream Codes"
        case .m3u: return "M3U / XMLTV"
        }
    }

    public var shortBadge: String {
        switch self {
        case .stalker: return "MAG"
        case .xtream: return "XC"
        case .m3u: return "M3U"
        }
    }

    public var systemImage: String {
        switch self {
        case .stalker: return "tv.and.mediabox"
        case .xtream: return "bolt.horizontal.circle"
        case .m3u: return "list.bullet.rectangle"
        }
    }
}

public enum PortalMode: String, Codable, Sendable, Hashable {
    case unknown
    case full
    case simple

    public var displayName: String {
        switch self {
        case .unknown: return "Auto"
        case .full: return "Full Stalker"
        case .simple: return "Simple / Token-Free"
        }
    }
}

public struct StalkerAccountInfo: Codable, Sendable, Hashable {
    public var mac: String?
    public var holderName: String?
    public var expirationDate: String?
    public var tariffPlan: String?
    public var status: String?
    public var accountBalance: String?
    public var activeConnections: Int?
    public var maxConnections: Int?
    public var parentalPassword: String?
    public var serverTimezone: String?
    public var rawFields: [String: String]

    public init(
        mac: String? = nil,
        holderName: String? = nil,
        expirationDate: String? = nil,
        tariffPlan: String? = nil,
        status: String? = nil,
        accountBalance: String? = nil,
        activeConnections: Int? = nil,
        maxConnections: Int? = nil,
        parentalPassword: String? = nil,
        serverTimezone: String? = nil,
        rawFields: [String: String] = [:]
    ) {
        self.mac = mac
        self.holderName = holderName
        self.expirationDate = expirationDate
        self.tariffPlan = tariffPlan
        self.status = status
        self.accountBalance = accountBalance
        self.activeConnections = activeConnections
        self.maxConnections = maxConnections
        self.parentalPassword = parentalPassword
        self.serverTimezone = serverTimezone
        self.rawFields = rawFields
    }
}

public struct StalkerPortal: Codable, Identifiable, Hashable, Sendable {
    public var id: UUID
    public var name: String
    public var providerKind: IPTVProviderKind
    public var portalURL: String
    public var localFileBookmark: Data?
    public var resolvedEndpointURL: String?
    public var portalMode: PortalMode
    public var macAddress: String
    public var serialNumber: String?
    public var deviceID: String?
    public var deviceID2: String?
    public var signature: String?
    public var login: String?
    public var password: String?
    public var xtreamUsername: String?
    public var xtreamPassword: String?
    public var xtreamPreferHLS: Bool
    public var epgXMLTVURL: String?
    public var epgTimeOffsetMinutes: Int
    public var timezone: String
    public var stbType: String
    public var customUserAgent: String?
    public var persistedToken: String?
    public var accountInfo: StalkerAccountInfo?
    public var createdAt: Date
    public var lastConnectedAt: Date?

    private enum CodingKeys: String, CodingKey {
        case id, name, providerKind, portalURL, localFileBookmark, resolvedEndpointURL, portalMode
        case macAddress, serialNumber, deviceID, deviceID2, signature
        case login, password, xtreamUsername, xtreamPassword, xtreamPreferHLS
        case epgXMLTVURL, epgTimeOffsetMinutes, timezone, stbType
        case customUserAgent, persistedToken, accountInfo, createdAt, lastConnectedAt
    }

    public init(
        id: UUID = UUID(),
        name: String,
        providerKind: IPTVProviderKind = .stalker,
        portalURL: String,
        localFileBookmark: Data? = nil,
        resolvedEndpointURL: String? = nil,
        portalMode: PortalMode = .unknown,
        macAddress: String = "00:1A:79:00:00:00",
        serialNumber: String? = nil,
        deviceID: String? = nil,
        deviceID2: String? = nil,
        signature: String? = nil,
        login: String? = nil,
        password: String? = nil,
        xtreamUsername: String? = nil,
        xtreamPassword: String? = nil,
        xtreamPreferHLS: Bool = false,
        epgXMLTVURL: String? = nil,
        epgTimeOffsetMinutes: Int = 0,
        timezone: String = TimeZone.current.identifier,
        stbType: String = "MAG250",
        customUserAgent: String? = nil,
        persistedToken: String? = nil,
        accountInfo: StalkerAccountInfo? = nil,
        createdAt: Date = Date(),
        lastConnectedAt: Date? = nil
    ) {
        self.id = id
        self.name = name
        self.providerKind = providerKind
        self.portalURL = portalURL
        self.localFileBookmark = localFileBookmark
        self.resolvedEndpointURL = resolvedEndpointURL
        self.portalMode = portalMode
        self.macAddress = providerKind == .stalker ? StalkerIdentity.normalizeMAC(macAddress) : macAddress
        self.serialNumber = serialNumber?.nilIfBlank
        self.deviceID = deviceID?.nilIfBlank
        self.deviceID2 = deviceID2?.nilIfBlank
        self.signature = signature?.nilIfBlank
        self.login = login?.nilIfBlank
        self.password = password?.nilIfBlank
        self.xtreamUsername = xtreamUsername?.nilIfBlank
        self.xtreamPassword = xtreamPassword?.nilIfBlank
        self.xtreamPreferHLS = xtreamPreferHLS
        self.epgXMLTVURL = epgXMLTVURL?.nilIfBlank
        self.epgTimeOffsetMinutes = epgTimeOffsetMinutes
        self.timezone = timezone.nilIfBlank ?? TimeZone.current.identifier
        self.stbType = stbType.nilIfBlank ?? "MAG250"
        self.customUserAgent = customUserAgent?.nilIfBlank
        self.persistedToken = persistedToken?.nilIfBlank
        self.accountInfo = accountInfo
        self.createdAt = createdAt
        self.lastConnectedAt = lastConnectedAt
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try c.decode(UUID.self, forKey: .id)
        self.name = try c.decodeIfPresent(String.self, forKey: .name) ?? ""
        self.providerKind = try c.decodeIfPresent(IPTVProviderKind.self, forKey: .providerKind) ?? .stalker
        self.portalURL = try c.decode(String.self, forKey: .portalURL)
        self.localFileBookmark = try c.decodeIfPresent(Data.self, forKey: .localFileBookmark)
        self.resolvedEndpointURL = try c.decodeIfPresent(String.self, forKey: .resolvedEndpointURL)
        self.portalMode = try c.decodeIfPresent(PortalMode.self, forKey: .portalMode) ?? .unknown
        let rawMAC = try c.decodeIfPresent(String.self, forKey: .macAddress) ?? "00:1A:79:00:00:00"
        self.macAddress = self.providerKind == .stalker ? StalkerIdentity.normalizeMAC(rawMAC) : rawMAC
        self.serialNumber = try c.decodeIfPresent(String.self, forKey: .serialNumber)
        self.deviceID = try c.decodeIfPresent(String.self, forKey: .deviceID)
        self.deviceID2 = try c.decodeIfPresent(String.self, forKey: .deviceID2)
        self.signature = try c.decodeIfPresent(String.self, forKey: .signature)
        self.login = try c.decodeIfPresent(String.self, forKey: .login)
        self.password = try c.decodeIfPresent(String.self, forKey: .password)
        self.xtreamUsername = try c.decodeIfPresent(String.self, forKey: .xtreamUsername)
        self.xtreamPassword = try c.decodeIfPresent(String.self, forKey: .xtreamPassword)
        self.xtreamPreferHLS = try c.decodeIfPresent(Bool.self, forKey: .xtreamPreferHLS) ?? false
        self.epgXMLTVURL = try c.decodeIfPresent(String.self, forKey: .epgXMLTVURL)
        self.epgTimeOffsetMinutes = try c.decodeIfPresent(Int.self, forKey: .epgTimeOffsetMinutes) ?? 0
        self.timezone = try c.decodeIfPresent(String.self, forKey: .timezone) ?? TimeZone.current.identifier
        self.stbType = try c.decodeIfPresent(String.self, forKey: .stbType) ?? "MAG250"
        self.customUserAgent = try c.decodeIfPresent(String.self, forKey: .customUserAgent)
        self.persistedToken = try c.decodeIfPresent(String.self, forKey: .persistedToken)
        self.accountInfo = try c.decodeIfPresent(StalkerAccountInfo.self, forKey: .accountInfo)
        self.createdAt = try c.decodeIfPresent(Date.self, forKey: .createdAt) ?? Date()
        self.lastConnectedAt = try c.decodeIfPresent(Date.self, forKey: .lastConnectedAt)
    }

    public var displayName: String {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty { return trimmed }
        if portalURL.lowercased().hasPrefix("file://"), let fileURL = URL(string: portalURL) {
            return fileURL.deletingPathExtension().lastPathComponent
        }
        if let host = URL(string: StalkerEndpointDiscovery.normalizeInputURL(portalURL))?.host {
            return host
        }
        return portalURL
    }

    public var identitySubtitle: String {
        switch providerKind {
        case .stalker:
            return macAddress
        case .xtream:
            return xtreamUsername?.nilIfBlank ?? (URL(string: StalkerEndpointDiscovery.normalizeInputURL(portalURL))?.host ?? portalURL)
        case .m3u:
            if portalURL.lowercased().hasPrefix("file://"), let url = URL(string: portalURL) {
                return url.lastPathComponent
            }
            return URL(string: StalkerEndpointDiscovery.normalizeInputURL(portalURL))?.host ?? portalURL
        }
    }

    public var modeDisplaySummary: String {
        switch providerKind {
        case .stalker:
            return portalMode.displayName
        case .xtream:
            return "Xtream Codes"
        case .m3u:
            return portalURL.lowercased().hasPrefix("file://") ? "Local M3U" : "Remote M3U"
        }
    }

    public var effectivePortalBaseURL: String {
        resolvedEndpointURL?.nilIfBlank ?? portalURL
    }

    public static func refererURL(forEndpoint endpointOrPortalURL: String) -> String {
        let normalized = StalkerEndpointDiscovery.normalizeInputURL(endpointOrPortalURL)
        guard let url = URL(string: normalized),
              let scheme = url.scheme,
              let host = url.host else {
            return normalized
        }
        let portPart = url.port.map { ":\($0)" } ?? ""
        let lowerPath = url.path.lowercased()
        if lowerPath.contains("/stalker_portal") {
            return "\(scheme)://\(host)\(portPart)/stalker_portal/c/"
        }
        return "\(scheme)://\(host)\(portPart)/c/"
    }

    public var refererURLString: String {
        Self.refererURL(forEndpoint: effectivePortalBaseURL)
    }
}

public extension String {
    var nilIfBlank: String? {
        let trimmed = trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}
