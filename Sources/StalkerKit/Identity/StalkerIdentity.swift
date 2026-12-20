import CryptoKit
import Foundation

public struct DerivedSTBIdentity: Sendable, Hashable {
    public let serialNumber: String
    public let deviceID: String
    public let deviceID2: String
    public let signature: String

    public init(serialNumber: String, deviceID: String, deviceID2: String, signature: String) {
        self.serialNumber = serialNumber
        self.deviceID = deviceID
        self.deviceID2 = deviceID2
        self.signature = signature
    }
}

public struct STBHardwareProfile: Sendable, Hashable {
    public let model: String
    public let imageVersion: String
    public let hardwareVersion: String
    public let stbVersion: String
    public let userAgent: String

    public init(model: String, imageVersion: String, hardwareVersion: String, stbVersion: String, userAgent: String) {
        self.model = model
        self.imageVersion = imageVersion
        self.hardwareVersion = hardwareVersion
        self.stbVersion = stbVersion
        self.userAgent = userAgent
    }
}

public enum StalkerIdentity {
    public static let defaultMAGUserAgent =
        "Mozilla/5.0 (QtEmbedded; U; Linux; C) AppleWebKit/533.3 (KHTML, like Gecko) MAG200 stbapp ver: 2 rev: 250 Safari/533.3"

    public static let defaultStreamUserAgent = "Lavf/61.7.100"
    public static let vlcStreamUserAgent = "VLC/3.0.21 LibVLC/3.0.21"

    public static let defaultImageVersion = "218"
    public static let defaultHardwareVersion = "1.7-BD-00"
    public static let defaultSTBVersion =
        "ImageDescription: 0.2.18-r14-pub-250; ImageDate: Fri Jan 15 15:20:44 EET 2016; PORTAL version: 5.6.1; API Version: JS API version: 328; STB API version: 134; Player Engine version: 0x566"

    public static let supportedSTBModels: [String] = [
        "MAG250", "MAG254", "MAG256", "MAG322", "MAG420", "MAG424", "MAG524", "MAG540",
    ]

    public static func hardwareProfile(for stbType: String) -> STBHardwareProfile {
        let model = stbType.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        switch model {
        case "MAG254":
            return STBHardwareProfile(
                model: "MAG254",
                imageVersion: "218",
                hardwareVersion: "1.11-BD-00",
                stbVersion: "ImageDescription: 0.2.18-r23-254; ImageDate: Wed Aug 29 10:49:53 EEST 2018; PORTAL version: 5.6.1; API Version: JS API version: 343; STB API version: 146; Player Engine version: 0x58c",
                userAgent: "Mozilla/5.0 (QtEmbedded; U; Linux; C) AppleWebKit/533.3 (KHTML, like Gecko) MAG200 stbapp ver: 2 rev: 254 Safari/533.3"
            )
        case "MAG256":
            return STBHardwareProfile(
                model: "MAG256",
                imageVersion: "218",
                hardwareVersion: "1.11-BD-00",
                stbVersion: "ImageDescription: 0.2.18-r23-256; ImageDate: Wed Aug 29 10:49:53 EEST 2018; PORTAL version: 5.6.1; API Version: JS API version: 343; STB API version: 146; Player Engine version: 0x58c",
                userAgent: "Mozilla/5.0 (QtEmbedded; U; Linux; C) AppleWebKit/533.3 (KHTML, like Gecko) MAG200 stbapp ver: 2 rev: 256 Safari/533.3"
            )
        case "MAG322":
            return STBHardwareProfile(
                model: "MAG322",
                imageVersion: "220",
                hardwareVersion: "2.6-IB-00",
                stbVersion: "ImageDescription: 2.20.08-322; ImageDate: Tue Apr 14 14:21:00 EEST 2020; PORTAL version: 5.6.6; API Version: JS API version: 343; STB API version: 146; Player Engine version: 0x58c",
                userAgent: "Mozilla/5.0 (QtEmbedded; U; Linux; C) AppleWebKit/533.3 (KHTML, like Gecko) MAG322 stbapp ver: 4 rev: 2116 Mobile Safari/533.3"
            )
        case "MAG420", "MAG424":
            return STBHardwareProfile(
                model: model,
                imageVersion: "220",
                hardwareVersion: "3.1-IB-00",
                stbVersion: "ImageDescription: 2.20.09-\(model.dropFirst(3)); ImageDate: Mon Feb 15 11:10:00 EET 2021; PORTAL version: 5.6.9; API Version: JS API version: 343; STB API version: 146; Player Engine version: 0x58c",
                userAgent: "Mozilla/5.0 (QtEmbedded; U; Linux; C) AppleWebKit/533.3 (KHTML, like Gecko) \(model) stbapp ver: 4 rev: 2116 Safari/533.3"
            )
        case "MAG524", "MAG540":
            return STBHardwareProfile(
                model: model,
                imageVersion: "220",
                hardwareVersion: "4.1-IB-00",
                stbVersion: "ImageDescription: 2.20.11-\(model.dropFirst(3)); ImageDate: Thu Nov 10 09:30:00 EET 2022; PORTAL version: 5.6.10; API Version: JS API version: 343; STB API version: 146; Player Engine version: 0x58c",
                userAgent: "Mozilla/5.0 (Linux; Android 9; \(model)) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/89.0.4389.105 Safari/537.36"
            )
        default:
            return STBHardwareProfile(
                model: model.isEmpty ? "MAG250" : model,
                imageVersion: defaultImageVersion,
                hardwareVersion: defaultHardwareVersion,
                stbVersion: defaultSTBVersion,
                userAgent: defaultMAGUserAgent
            )
        }
    }

    /// Normalizes a raw MAC input (`00-1a-79-aa-bb-cc`, `001a79aabbcc`, lowercase, etc.)
    /// into uppercase colon-separated `XX:XX:XX:XX:XX:XX` if 12 hex digits are present.
    public static func normalizeMAC(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let hexOnly = trimmed.filter { $0.isHexDigit }.uppercased()
        guard hexOnly.count == 12 else {
            return trimmed.uppercased()
        }
        var pairs: [String] = []
        pairs.reserveCapacity(6)
        var idx = hexOnly.startIndex
        for _ in 0..<6 {
            let next = hexOnly.index(idx, offsetBy: 2)
            pairs.append(String(hexOnly[idx..<next]))
            idx = next
        }
        return pairs.joined(separator: ":")
    }

    public static func isValidMAC(_ mac: String) -> Bool {
        let normalized = normalizeMAC(mac)
        let parts = normalized.split(separator: ":")
        guard parts.count == 6 else { return false }
        return parts.allSatisfy { part in
            part.count == 2 && part.allSatisfy(\.isHexDigit)
        }
    }

    public static func isInfomirOUI(_ mac: String) -> Bool {
        normalizeMAC(mac).hasPrefix("00:1A:79:")
    }

    public static func generateRandomMAGMAC() -> String {
        let b4 = UInt8.random(in: 0...255)
        let b5 = UInt8.random(in: 0...255)
        let b6 = UInt8.random(in: 0...255)
        return String(format: "00:1A:79:%02X:%02X:%02X", b4, b5, b6)
    }

    /// Computes SHA-1 prehash of uppercase MAC for Stalker handshake.
    public static func prehash(forMAC mac: String) -> String {
        let normalized = normalizeMAC(mac)
        let digest = Insecure.SHA1.hash(data: Data(normalized.utf8))
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    /// Deterministically derives StbEmu-compatible identity values from a MAC address.
    /// Note: Stalker pins the first non-empty device_id forever — only opt in when needed.
    public static func deriveStbEmuIdentity(forMAC mac: String) -> DerivedSTBIdentity {
        let normalized = normalizeMAC(mac)
        let md5Digest = Insecure.MD5.hash(data: Data(normalized.utf8))
        let md5Hex = md5Digest.map { String(format: "%02X", $0) }.joined()
        let serial = String(md5Hex.prefix(13))

        let sha256MAC = SHA256.hash(data: Data(normalized.utf8))
            .map { String(format: "%02X", $0) }.joined()
        let sha256Sig = SHA256.hash(data: Data((normalized + serial).utf8))
            .map { String(format: "%02X", $0) }.joined()

        return DerivedSTBIdentity(
            serialNumber: serial,
            deviceID: sha256MAC,
            deviceID2: sha256MAC,
            signature: sha256Sig
        )
    }

    /// Validates IANA timezone identifier for Stalker's PHP `new DateTimeZone()` check.
    public static func validatedTimezone(_ raw: String?) -> String {
        if let raw = raw?.nilIfBlank, TimeZone(identifier: raw) != nil {
            return raw
        }
        return TimeZone.current.identifier
    }

    public static func buildCookieHeader(portal: StalkerPortal) -> String {
        let mac = normalizeMAC(portal.macAddress)
        let encodedMAC = mac.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed)?
            .replacingOccurrences(of: ":", with: "%3A") ?? mac
        let tz = validatedTimezone(portal.timezone)
        let encodedTZ = tz.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed)?
            .replacingOccurrences(of: "/", with: "%2F") ?? tz
        return "mac=\(encodedMAC); stb_lang=en; timezone=\(encodedTZ)"
    }

    public static func buildRequestHeaders(
        portal: StalkerPortal,
        token: String?,
        includeSerialHeader: Bool = false,
        endpointOverride: String? = nil
    ) -> [String: String] {
        let referer = endpointOverride.map { StalkerPortal.refererURL(forEndpoint: $0) }
            ?? portal.refererURLString
        let hw = hardwareProfile(for: portal.stbType)
        var headers: [String: String] = [
            "User-Agent": portal.customUserAgent ?? hw.userAgent,
            "X-User-Agent": "Model: \(hw.model); Link: WiFi",
            "Cookie": buildCookieHeader(portal: portal),
            "Referer": referer,
            "Accept": "*/*",
            "Accept-Language": "en-US,en;q=0.9",
            "Connection": "keep-alive",
        ]
        if let token = token?.nilIfBlank {
            headers["Authorization"] = "Bearer \(token)"
        }
        if includeSerialHeader, let sn = portal.serialNumber?.nilIfBlank {
            headers["SN"] = sn
        }
        return headers
    }

    public static func buildProfileParameters(
        portal: StalkerPortal,
        handshakeRandom: String?,
        authSecondStep: Bool,
        notValidToken: Bool
    ) -> [String: String] {
        let mac = normalizeMAC(portal.macAddress)
        let sn = portal.serialNumber ?? ""
        let devID = portal.deviceID ?? ""
        let devID2 = portal.deviceID2 ?? ""
        let sig = portal.signature ?? ""
        let random = handshakeRandom ?? ""

        let metricsDict: [String: String] = [
            "mac": mac,
            "sn": sn,
            "type": "STB",
            "model": portal.stbType,
            "uid": devID,
            "random": random,
        ]
        let metricsJSON: String
        if let data = try? JSONSerialization.data(withJSONObject: metricsDict, options: [.sortedKeys]),
           let str = String(data: data, encoding: .utf8) {
            metricsJSON = str
        } else {
            metricsJSON = "{}"
        }

        let hw = hardwareProfile(for: portal.stbType)
        var params: [String: String] = [
            "type": "stb",
            "action": "get_profile",
            "hd": "1",
            "ver": hw.stbVersion,
            "num_banks": "2",
            "sn": sn,
            "stb_type": hw.model,
            "client_type": "STB",
            "image_version": hw.imageVersion,
            "video_out": "hdmi",
            "device_id": devID,
            "device_id2": devID2,
            "signature": sig,
            "auth_second_step": authSecondStep ? "1" : "0",
            "hw_version": hw.hardwareVersion,
            "not_valid_token": notValidToken ? "1" : "0",
            "metrics": metricsJSON,
            "hw_version_2": prehash(forMAC: mac),
            "timestamp": String(Int(Date().timeIntervalSince1970)),
            "api_signature": "263",
            "prehash": prehash(forMAC: mac),
            "JsHttpRequest": "1-xml",
        ]

        if authSecondStep {
            params["auth_second_step"] = "1"
        }
        return params
    }
}
