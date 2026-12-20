import Foundation

public struct StalkerConnectionResult: Sendable, Hashable {
    public let resolvedEndpointURL: String
    public let mode: PortalMode
    public let token: String?
    public let watchdogTimeoutSeconds: Int
    public let accountInfo: StalkerAccountInfo?

    public init(
        resolvedEndpointURL: String,
        mode: PortalMode,
        token: String?,
        watchdogTimeoutSeconds: Int,
        accountInfo: StalkerAccountInfo?
    ) {
        self.resolvedEndpointURL = resolvedEndpointURL
        self.mode = mode
        self.token = token
        self.watchdogTimeoutSeconds = watchdogTimeoutSeconds
        self.accountInfo = accountInfo
    }
}

public actor StalkerSession {
    public private(set) var portal: StalkerPortal
    public let httpClient: StalkerHTTPClient

    private var endpointURL: String?
    private var mode: PortalMode
    private var token: String?
    private var handshakeRandom: String?
    private var watchdogInterval: Int = 120
    private var watchdogTask: Task<Void, Never>?
    private var activePlayType: Int = 0
    private var activeChannelID: String = "0"
    private var accountInfo: StalkerAccountInfo?
    private var profileHolderName: String?
    private var profileParentalPassword: String?

    public init(portal: StalkerPortal, httpClient: StalkerHTTPClient = StalkerHTTPClient()) {
        self.portal = portal
        self.httpClient = httpClient
        self.endpointURL = portal.resolvedEndpointURL
        self.mode = portal.portalMode
        self.token = portal.persistedToken
        self.accountInfo = portal.accountInfo
    }

    public var currentToken: String? { token }
    public var currentEndpointURL: String? { endpointURL }
    public var currentMode: PortalMode { mode }
    public var currentAccountInfo: StalkerAccountInfo? { accountInfo }

    public func updatePortal(_ updated: StalkerPortal) {
        portal = updated
        if let resolved = updated.resolvedEndpointURL {
            endpointURL = resolved
        }
        if updated.portalMode != .unknown {
            mode = updated.portalMode
        }
        if let persisted = updated.persistedToken {
            token = persisted
        }
    }

    public func disconnect() {
        watchdogTask?.cancel()
        watchdogTask = nil
        activePlayType = 0
        activeChannelID = "0"
    }

    /// Updates the active playback context for periodic Stalker `watchdog/get_events` keep-alive
    /// pings (`cur_play_type`: 0 idle, 1 liveTV, 2 VOD/series, 3 radio) and triggers an immediate ping
    /// when starting playback so strict Stalker/Ministra portals keep the stream token authorized.
    public func updatePlaybackActivity(playType: Int, itemID: String?) async {
        activePlayType = max(0, playType)
        activeChannelID = itemID?.nilIfBlank ?? "0"
        guard mode == .full, let endpoint = endpointURL?.nilIfBlank, playType > 0 else { return }
        await sendWatchdogPing(endpoint: endpoint, isInitial: false)
    }

    /// Forces a fresh Stalker handshake + profile authentication + initial watchdog ping
    /// when the portal rejects or expires the current STB session token mid-stream.
    public func forceReauthenticate() async throws {
        guard mode == .full else { return }
        let resolvedEndpoint: String
        if let existing = endpointURL?.nilIfBlank {
            resolvedEndpoint = existing
        } else {
            let discovered = try await StalkerEndpointDiscovery.discover(
                portal: portal,
                httpClient: httpClient
            )
            resolvedEndpoint = discovered.endpointURL
            endpointURL = discovered.endpointURL
            mode = discovered.mode
        }
        guard mode == .full else { return }
        token = nil
        let hs = try await performHandshake(endpoint: resolvedEndpoint, existingToken: nil)
        token = hs.token
        handshakeRandom = hs.random
        try await authenticateProfile(endpoint: resolvedEndpoint, notValidToken: hs.notValid)
        portal.persistedToken = token
        portal.lastConnectedAt = Date()
        await sendWatchdogPing(endpoint: resolvedEndpoint, isInitial: true)
    }

    /// Discovers endpoint (if needed), executes handshake -> get_profile (+ optional do_auth) -> account_info,
    /// and starts the periodic watchdog (`get_events`).
    public func connect(startWatchdog: Bool = true) async throws -> StalkerConnectionResult {
        guard StalkerIdentity.isValidMAC(portal.macAddress) else {
            throw StalkerError.invalidMACAddress(portal.macAddress)
        }

        let resolvedEndpoint: String
        var notValidToken = false

        if let existing = endpointURL?.nilIfBlank, mode != .unknown {
            resolvedEndpoint = existing
            // Apply resolved endpoint immediately so get_profile / account_info use the redirected origin for Referer.
        portal.resolvedEndpointURL = resolvedEndpoint
        portal.portalMode = mode

        if mode == .full {
                let hs = try await performHandshake(endpoint: existing, existingToken: token)
                token = hs.token
                handshakeRandom = hs.random
                notValidToken = hs.notValid
            }
        } else {
            let discovered = try await StalkerEndpointDiscovery.discover(
                portal: portal,
                httpClient: httpClient
            )
            resolvedEndpoint = discovered.endpointURL
            endpointURL = discovered.endpointURL
            mode = discovered.mode
            token = discovered.token
            handshakeRandom = discovered.random
            notValidToken = discovered.notValidToken
        }

        // Apply resolved endpoint immediately so get_profile / account_info use the redirected origin for Referer.
        portal.resolvedEndpointURL = resolvedEndpoint
        portal.portalMode = mode

        if mode == .full {
            try await authenticateProfile(
                endpoint: resolvedEndpoint,
                notValidToken: notValidToken
            )
            accountInfo = await fetchAccountInfoBestEffort(endpoint: resolvedEndpoint)
            if startWatchdog {
                startWatchdogLoop(endpoint: resolvedEndpoint)
            }
        } else {
            accountInfo = StalkerAccountInfo(
                mac: portal.macAddress,
                status: "Connected (Token-Free)"
            )
        }

        portal.resolvedEndpointURL = resolvedEndpoint
        portal.portalMode = mode
        portal.persistedToken = token
        portal.accountInfo = accountInfo
        portal.lastConnectedAt = Date()

        return StalkerConnectionResult(
            resolvedEndpointURL: resolvedEndpoint,
            mode: mode,
            token: token,
            watchdogTimeoutSeconds: watchdogInterval,
            accountInfo: accountInfo
        )
    }

    /// Sends an authenticated Stalker API request, automatically re-handshaking and retrying once
    /// if the portal replies with an HTTP 200 plain-text auth failure or HTTP 401/403.
    public func requestData(
        params: [String: String],
        timeout: TimeInterval? = nil
    ) async throws -> Data {
        if endpointURL == nil || (mode == .full && token == nil) {
            _ = try await connect(startWatchdog: true)
        }

        guard let endpoint = endpointURL else {
            throw StalkerError.endpointNotFound(portal.portalURL)
        }

        let includeSerial = params["action"] == "get_profile"
        let headers = StalkerIdentity.buildRequestHeaders(
            portal: portal,
            token: mode == .full ? token : nil,
            includeSerialHeader: includeSerial
        )

        let firstResponse = try await httpClient.send(
            endpoint: endpoint,
            params: params,
            headers: headers,
            timeout: timeout
        )

        if let authFailure = firstResponse.authFailureReason {
            guard mode == .full else {
                throw StalkerError.authenticationFailed(authFailure)
            }
            // Re-handshake from scratch (clear stale token) and replay once.
            token = nil
            let hs = try await performHandshake(endpoint: endpoint, existingToken: nil)
            token = hs.token
            handshakeRandom = hs.random
            try await authenticateProfile(endpoint: endpoint, notValidToken: hs.notValid)

            let retryHeaders = StalkerIdentity.buildRequestHeaders(
                portal: portal,
                token: token,
                includeSerialHeader: includeSerial
            )
            let retryResponse = try await httpClient.send(
                endpoint: endpoint,
                params: params,
                headers: retryHeaders,
                timeout: timeout
            )
            if let retryFailure = retryResponse.authFailureReason {
                throw StalkerError.authenticationFailed(retryFailure)
            }
            if retryResponse.statusCode >= 400 {
                throw StalkerError.httpError(
                    statusCode: retryResponse.statusCode,
                    message: HTTPURLResponse.localizedString(forStatusCode: retryResponse.statusCode)
                )
            }
            return retryResponse.data
        }

        if firstResponse.statusCode >= 400 {
            throw StalkerError.httpError(
                statusCode: firstResponse.statusCode,
                message: HTTPURLResponse.localizedString(forStatusCode: firstResponse.statusCode)
            )
        }

        return firstResponse.data
    }

    /// Parses raw JSON object from `Data` in the caller's isolation domain (Swift 6 Sendable-safe).
    public nonisolated static func parseJSONObject(from data: Data) throws -> [String: Any] {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            let preview = String(data: data.prefix(160), encoding: .utf8) ?? "<binary>"
            throw StalkerError.decodingError("Expected JSON object, received: \(preview)")
        }
        return object
    }

    // MARK: - Internal Auth Flow

    private struct HandshakeResult {
        let token: String
        let random: String?
        let notValid: Bool
    }

    private func performHandshake(endpoint: String, existingToken: String?) async throws -> HandshakeResult {
        let headers = StalkerIdentity.buildRequestHeaders(portal: portal, token: existingToken)
        let params: [String: String] = [
            "type": "stb",
            "action": "handshake",
            "token": existingToken ?? "",
            "prehash": StalkerIdentity.prehash(forMAC: portal.macAddress),
            "JsHttpRequest": "1-xml",
        ]

        let response = try await httpClient.send(endpoint: endpoint, params: params, headers: headers)
        if let authFailure = response.authFailureReason {
            throw StalkerError.authenticationFailed(authFailure)
        }
        if response.statusCode >= 400 {
            throw StalkerError.httpError(
                statusCode: response.statusCode,
                message: HTTPURLResponse.localizedString(forStatusCode: response.statusCode)
            )
        }

        guard let root = try? JSONSerialization.jsonObject(with: response.data) as? [String: Any],
              let js = root["js"] as? [String: Any],
              let issuedToken = (js["token"] as? String)?.nilIfBlank else {
            throw StalkerError.authenticationFailed("Handshake did not return a session token.")
        }

        let random = js["random"] as? String
        let notValid = Self.parseBool(js["not_valid"])
        return HandshakeResult(token: issuedToken, random: random, notValid: notValid)
    }

    private func authenticateProfile(endpoint: String, notValidToken: Bool) async throws {
        let profile = try await fetchProfile(
            endpoint: endpoint,
            authSecondStep: false,
            notValidToken: notValidToken
        )

        let status = Self.parseInt(profile["status"])
        let msg = (profile["msg"] as? String)?.nilIfBlank
        let blockMsg = (profile["block_msg"] as? String)?.nilIfBlank

        if status == 1 {
            let combined = [blockMsg, msg].compactMap { $0 }.joined(separator: " — ")
            let text = combined.isEmpty ? "Account is inactive or blocked." : combined
            let lowered = text.lowercased()
            let isDeviceConflict = lowered.contains("device conflict")
                || lowered.contains("stb is damaged")
                || lowered.contains("device_id")
            throw StalkerError.accountBlocked(message: text, isDeviceConflict: isDeviceConflict)
        }

        if status == 2 {
            guard let login = portal.login?.nilIfBlank,
                  let password = portal.password?.nilIfBlank else {
                throw StalkerError.credentialsRequired
            }
            let ok = try await performDoAuth(endpoint: endpoint, login: login, password: password)
            guard ok else {
                throw StalkerError.authenticationFailed("Portal rejected the supplied login/password.")
            }
            let secondProfile = try await fetchProfile(
                endpoint: endpoint,
                authSecondStep: true,
                notValidToken: false
            )
            let secondStatus = Self.parseInt(secondProfile["status"])
            if secondStatus == 1 {
                let text = (secondProfile["block_msg"] as? String)?.nilIfBlank
                    ?? (secondProfile["msg"] as? String)?.nilIfBlank
                    ?? "Account blocked after login."
                throw StalkerError.accountBlocked(message: text, isDeviceConflict: false)
            }
            applyProfileMetadata(secondProfile)
            return
        }

        applyProfileMetadata(profile)
    }

    private func fetchProfile(
        endpoint: String,
        authSecondStep: Bool,
        notValidToken: Bool
    ) async throws -> [String: Any] {
        let params = StalkerIdentity.buildProfileParameters(
            portal: portal,
            handshakeRandom: handshakeRandom,
            authSecondStep: authSecondStep,
            notValidToken: notValidToken
        )
        let headers = StalkerIdentity.buildRequestHeaders(
            portal: portal,
            token: token,
            includeSerialHeader: true
        )
        let response = try await httpClient.send(endpoint: endpoint, params: params, headers: headers)
        if let authFailure = response.authFailureReason {
            throw StalkerError.authenticationFailed(authFailure)
        }
        if response.statusCode >= 400 {
            throw StalkerError.httpError(
                statusCode: response.statusCode,
                message: HTTPURLResponse.localizedString(forStatusCode: response.statusCode)
            )
        }
        guard let root = try? JSONSerialization.jsonObject(with: response.data) as? [String: Any],
              let js = root["js"] as? [String: Any] else {
            // Some reseller portals return an empty array or bare true for get_profile.
            return [:]
        }
        return js
    }

    private func performDoAuth(endpoint: String, login: String, password: String) async throws -> Bool {
        let params: [String: String] = [
            "type": "stb",
            "action": "do_auth",
            "login": login,
            "password": password,
            "device_id": portal.deviceID ?? "",
            "device_id2": portal.deviceID2 ?? "",
            "JsHttpRequest": "1-xml",
        ]
        let headers = StalkerIdentity.buildRequestHeaders(portal: portal, token: token)
        let response = try await httpClient.send(endpoint: endpoint, params: params, headers: headers)
        if let authFailure = response.authFailureReason {
            throw StalkerError.authenticationFailed(authFailure)
        }
        guard let root = try? JSONSerialization.jsonObject(with: response.data) as? [String: Any] else {
            return false
        }
        return Self.parseBool(root["js"])
    }

    private func applyProfileMetadata(_ profile: [String: Any]) {
        if let timeout = Self.parseOptionalInt(profile["watchdog_timeout"]), timeout > 0 {
            watchdogInterval = min(max(timeout, 30), 600)
        } else {
            watchdogInterval = 120
        }
        if let fname = (profile["fname"] as? String)?.nilIfBlank ?? (profile["name"] as? String)?.nilIfBlank {
            profileHolderName = fname
        }
        if let pin = (profile["parent_password"] as? String)?.nilIfBlank {
            profileParentalPassword = pin
        } else if let numPin = profile["parent_password"] as? NSNumber {
            profileParentalPassword = numPin.stringValue
        }
    }

    private func fetchAccountInfoBestEffort(endpoint: String) async -> StalkerAccountInfo? {
        let headers = StalkerIdentity.buildRequestHeaders(portal: portal, token: token)
        let params: [String: String] = [
            "type": "account_info",
            "action": "get_main_info",
            "JsHttpRequest": "1-xml",
        ]
        guard let response = try? await httpClient.send(endpoint: endpoint, params: params, headers: headers, timeout: 10),
              response.statusCode >= 200 && response.statusCode < 300,
              let root = try? JSONSerialization.jsonObject(with: response.data) as? [String: Any],
              let js = root["js"] as? [String: Any] else {
            return StalkerAccountInfo(mac: portal.macAddress, status: "Active")
        }

        var rawFields: [String: String] = [:]
        for (k, v) in js {
            if let str = v as? String, !str.isEmpty {
                rawFields[k] = str
            } else if let num = v as? NSNumber {
                rawFields[k] = num.stringValue
            }
        }

        let expiration = rawFields["phone"]?.nilIfBlank
            ?? rawFields["expire_billing_date"]?.nilIfBlank
            ?? rawFields["end_date"]?.nilIfBlank
            ?? rawFields["expiration"]?.nilIfBlank
        let tariff = rawFields["tariff_plan"]?.nilIfBlank ?? rawFields["tariff_plan_name"]?.nilIfBlank
        let status = rawFields["status"]?.nilIfBlank ?? "Active"
        let balance = rawFields["account_balance"]?.nilIfBlank
        let holderName = rawFields["fname"]?.nilIfBlank ?? profileHolderName

        return StalkerAccountInfo(
            mac: rawFields["mac"]?.nilIfBlank ?? portal.macAddress,
            holderName: holderName,
            expirationDate: expiration,
            tariffPlan: tariff,
            status: status,
            accountBalance: balance,
            parentalPassword: profileParentalPassword,
            rawFields: rawFields
        )
    }

    private func startWatchdogLoop(endpoint: String) {
        watchdogTask?.cancel()
        let baseInterval = watchdogInterval
        watchdogTask = Task { [weak self] in
            // Strict MAG / Ministra portals expect an immediate `init=1` watchdog heartbeat
            // right after authentication before authorizing live stream URLs on the media edge.
            if let self {
                await self.sendWatchdogPing(endpoint: endpoint, isInitial: true)
            }
            while !Task.isCancelled {
                guard let self else { break }
                let sleepSeconds = await self.currentWatchdogCadence(baseInterval: baseInterval)
                try? await Task.sleep(for: .seconds(sleepSeconds))
                guard !Task.isCancelled else { break }
                await self.sendWatchdogPing(endpoint: endpoint, isInitial: false)
            }
        }
    }

    private func currentWatchdogCadence(baseInterval: Int) -> Int {
        // Keep active live playback tokens warm even if the portal configured a long idle timeout.
        if activePlayType > 0 {
            return min(max(baseInterval, 30), 45)
        }
        return baseInterval
    }

    private func sendWatchdogPing(endpoint: String, isInitial: Bool) async {
        let headers = StalkerIdentity.buildRequestHeaders(portal: portal, token: token)
        let params: [String: String] = [
            "type": "watchdog",
            "action": "get_events",
            "cur_play_type": String(isInitial ? 0 : activePlayType),
            "event_active_id": isInitial ? "0" : activeChannelID,
            "init": isInitial ? "1" : "0",
            "JsHttpRequest": "1-xml",
        ]
        guard let response = try? await httpClient.send(endpoint: endpoint, params: params, headers: headers, timeout: 10) else {
            return
        }
        if response.authFailureReason != nil {
            try? await forceReauthenticate()
            return
        }
        guard response.statusCode >= 200 && response.statusCode < 300,
              let root = try? JSONSerialization.jsonObject(with: response.data) as? [String: Any],
              let js = root["js"] as? [String: Any],
              let data = js["data"] as? [String: Any] else {
            return
        }

        // Acknowledge confirmable Ministra watchdog events so strict portals do not soft-drop long sessions.
        let eventID = (data["id"] as? String)?.nilIfBlank
            ?? (data["id"] as? NSNumber)?.stringValue
        let needConfirm = Self.parseBool(data["need_confirm"])
        if let eventID, eventID != "0", needConfirm {
            let confirmParams: [String: String] = [
                "type": "watchdog",
                "action": "confirm_event",
                "event_active_id": eventID,
                "JsHttpRequest": "1-xml",
            ]
            _ = try? await httpClient.send(endpoint: endpoint, params: confirmParams, headers: headers, timeout: 10)
        }
    }

    // MARK: - Primitive Parsers

    private static func parseInt(_ raw: Any?) -> Int {
        parseOptionalInt(raw) ?? 0
    }

    private static func parseOptionalInt(_ raw: Any?) -> Int? {
        if let val = raw as? Int { return val }
        if let val = raw as? Double { return Int(val) }
        if let val = raw as? String { return Int(val.trimmingCharacters(in: .whitespacesAndNewlines)) }
        if let val = raw as? Bool { return val ? 1 : 0 }
        return nil
    }

    private static func parseBool(_ raw: Any?) -> Bool {
        if let val = raw as? Bool { return val }
        if let val = raw as? Int { return val == 1 }
        if let val = raw as? String {
            let norm = val.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            return norm == "1" || norm == "true" || norm == "yes"
        }
        return false
    }
}
