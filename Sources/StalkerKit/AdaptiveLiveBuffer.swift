import Foundation

public struct LiveBufferProfile: Codable, Equatable, Sendable {
    public var targetCushionSeconds: Double
    public var stallCount: Int
    public var reconnectCount: Int
    public var avgBitrateMbps: Double?
    public var lastHost: String?
    public var lastStallAt: Date?
    public var updatedAt: Date

    public init(
        targetCushionSeconds: Double,
        stallCount: Int = 0,
        reconnectCount: Int = 0,
        avgBitrateMbps: Double? = nil,
        lastHost: String? = nil,
        lastStallAt: Date? = nil,
        updatedAt: Date = Date()
    ) {
        self.targetCushionSeconds = targetCushionSeconds
        self.stallCount = stallCount
        self.reconnectCount = reconnectCount
        self.avgBitrateMbps = avgBitrateMbps
        self.lastHost = lastHost
        self.lastStallAt = lastStallAt
        self.updatedAt = updatedAt
    }
}

public struct LiveBufferServerProfile: Codable, Equatable, Sendable {
    public var host: String
    public var recommendedFloorSeconds: Double
    public var avgLatencyMs: Int?
    public var recentStallCount: Int
    public var updatedAt: Date

    public init(
        host: String,
        recommendedFloorSeconds: Double,
        avgLatencyMs: Int? = nil,
        recentStallCount: Int = 0,
        updatedAt: Date = Date()
    ) {
        self.host = host
        self.recommendedFloorSeconds = recommendedFloorSeconds
        self.avgLatencyMs = avgLatencyMs
        self.recentStallCount = recentStallCount
        self.updatedAt = updatedAt
    }
}

public struct LiveBufferProfileBook: Codable, Equatable, Sendable {
    /// Keyed by `"\(portalID.uuidString)|\(channelID)|\(serverIndex)"`.
    public var channelProfiles: [String: LiveBufferProfile]
    /// Keyed by lowercase server hostname.
    public var serverProfiles: [String: LiveBufferServerProfile]

    public init(
        channelProfiles: [String: LiveBufferProfile] = [:],
        serverProfiles: [String: LiveBufferServerProfile] = [:]
    ) {
        self.channelProfiles = channelProfiles
        self.serverProfiles = serverProfiles
    }

    public static func channelKey(portalID: UUID, channelID: String, serverIndex: Int) -> String {
        "\(portalID.uuidString)|\(channelID)|\(serverIndex)"
    }

    public static func normalizedHost(_ rawHost: String?) -> String? {
        guard let trimmed = rawHost?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
              !trimmed.isEmpty else {
            return nil
        }
        // Keep IPv4 and IPv6 literals intact.
        if trimmed.contains(":") { return trimmed }
        let labels = trimmed.split(separator: ".")
        let isIPv4 = labels.count == 4 && labels.allSatisfy { !$0.isEmpty && $0.allSatisfy(\.isNumber) }
        if isIPv4 { return trimmed }
        // Collapse ephemeral CDN edge subdomains (e.g. fgv4a667d35.zed349.space -> zed349.space)
        // so load-balanced edge clusters share one baseline profile.
        if labels.count >= 3,
           let first = labels.first,
           first.count >= 8,
           first.contains(where: \.isNumber) {
            return labels.dropFirst().joined(separator: ".")
        }
        return trimmed
    }

    public mutating func prune(
        maxChannels: Int = 500,
        maxServers: Int = 200,
        maxAge: TimeInterval = 30 * 86400,
        now: Date = Date()
    ) {
        let cutoff = now.addingTimeInterval(-maxAge)
        channelProfiles = channelProfiles.filter { $0.value.updatedAt >= cutoff }
        if channelProfiles.count > maxChannels {
            let kept = channelProfiles
                .sorted { $0.value.updatedAt > $1.value.updatedAt }
                .prefix(maxChannels)
            channelProfiles = Dictionary(uniqueKeysWithValues: kept.map { ($0.key, $0.value) })
        }

        serverProfiles = serverProfiles.filter { $0.value.updatedAt >= cutoff }
        if serverProfiles.count > maxServers {
            let kept = serverProfiles
                .sorted { $0.value.updatedAt > $1.value.updatedAt }
                .prefix(maxServers)
            serverProfiles = Dictionary(uniqueKeysWithValues: kept.map { ($0.key, $0.value) })
        }
    }
}

public struct AdaptiveLiveBufferSettings: Equatable, Sendable {
    public let cushionSeconds: Double
    public let rebufferResumeSeconds: Double
    public let useFastZapJoin: Bool
    public let startImmediatelyAtJoin: Bool
    public let reason: String
    public let isElevatedAboveBaseline: Bool

    public init(
        cushionSeconds: Double,
        rebufferResumeSeconds: Double? = nil,
        useFastZapJoin: Bool? = nil,
        startImmediatelyAtJoin: Bool? = nil,
        reason: String,
        isElevatedAboveBaseline: Bool = false
    ) {
        self.cushionSeconds = cushionSeconds
        let computedResume = min(4.0, max(2.0, (cushionSeconds * 0.32 * 2.0).rounded() / 2.0))
        self.rebufferResumeSeconds = rebufferResumeSeconds ?? computedResume
        self.useFastZapJoin = useFastZapJoin ?? (cushionSeconds <= 5.0)
        self.startImmediatelyAtJoin = startImmediatelyAtJoin ?? (cushionSeconds <= 5.0)
        self.reason = reason
        self.isElevatedAboveBaseline = isElevatedAboveBaseline
    }
}

public enum AdaptiveLiveBufferPolicy {
    public static let ladderSeconds: [Double] = [4.0, 6.0, 8.0, 11.0, 14.0]
    public static let maxHostFloorSeconds: Double = 8.0
    public static let stallStepUpWindowSeconds: TimeInterval = 90.0
    public static let reloadCooldownSeconds: TimeInterval = 60.0
    public static let reconnectStepUpCooldownSeconds: TimeInterval = 60.0
    public static let healthyDecayIntervalSeconds: TimeInterval = 600.0
    public static let staleProfileDecayIntervalSeconds: TimeInterval = 24 * 3600

    public static let defaultSettings = AdaptiveLiveBufferSettings(
        cushionSeconds: 4.0,
        reason: "Fast",
        isElevatedAboveBaseline: false
    )

    public static func snapToLadder(_ seconds: Double) -> Double {
        guard seconds.isFinite else { return ladderSeconds[0] }
        for rung in ladderSeconds where rung >= seconds - 0.001 {
            return rung
        }
        return ladderSeconds[ladderSeconds.count - 1]
    }

    public static func stepUp(_ seconds: Double, steps: Int = 1) -> Double {
        let clampedSteps = max(0, steps)
        let currentIdx = ladderIndex(for: seconds)
        let targetIdx = min(ladderSeconds.count - 1, currentIdx + clampedSteps)
        return ladderSeconds[targetIdx]
    }

    public static func stepDown(_ seconds: Double, floor: Double = ladderSeconds[0]) -> Double {
        let currentIdx = ladderIndex(for: seconds)
        let next = ladderSeconds[max(0, currentIdx - 1)]
        return max(floor, next)
    }

    private static func ladderIndex(for seconds: Double) -> Int {
        let snapped = snapToLadder(seconds)
        return ladderSeconds.firstIndex(of: snapped) ?? 0
    }

    private static func makeSettings(
        cushion: Double,
        reason: String,
        elevated: Bool
    ) -> AdaptiveLiveBufferSettings {
        AdaptiveLiveBufferSettings(
            cushionSeconds: cushion,
            reason: reason,
            isElevatedAboveBaseline: elevated
        )
    }

    private static func stabilizedReason(for cushion: Double) -> String {
        cushion >= 11.0 ? "Max" : "Adaptive"
    }

    public static func initialSettings(
        channelProfile: LiveBufferProfile?,
        serverProfile: LiveBufferServerProfile?,
        healthLatencyMs: Int?,
        knownBitrateMbps: Double?,
        knownFPS: Double?,
        now: Date = Date()
    ) -> AdaptiveLiveBufferSettings {
        var baseline = ladderSeconds[0]
        var baselineReason = "Fast"

        let effectiveBitrate = knownBitrateMbps ?? channelProfile?.avgBitrateMbps ?? 0
        let effectiveFPS = knownFPS ?? 0
        if effectiveBitrate >= 7.0 || effectiveFPS >= 50.0 {
            baseline = max(baseline, 6.0)
            baselineReason = "HD/60p"
        }

        let effectiveLatency = healthLatencyMs ?? serverProfile?.avgLatencyMs ?? 0
        if effectiveLatency >= 450 {
            baseline = stepUp(baseline, steps: 1)
            baselineReason = "Latency"
        }

        if let serverProfile {
            var serverFloor = min(serverProfile.recommendedFloorSeconds, maxHostFloorSeconds)
            if now.timeIntervalSince(serverProfile.updatedAt) >= staleProfileDecayIntervalSeconds {
                serverFloor = stepDown(serverFloor, floor: ladderSeconds[0])
            }
            serverFloor = min(maxHostFloorSeconds, serverFloor)
            if serverFloor > baseline {
                baseline = serverFloor
                baselineReason = "Server"
            }
        }

        if let channelProfile {
            var channelCushion = snapToLadder(channelProfile.targetCushionSeconds)
            if now.timeIntervalSince(channelProfile.updatedAt) >= staleProfileDecayIntervalSeconds {
                channelCushion = stepDown(channelCushion, floor: baseline)
            }
            if channelCushion > baseline {
                return makeSettings(
                    cushion: channelCushion,
                    reason: stabilizedReason(for: channelCushion),
                    elevated: true
                )
            }
        }

        return makeSettings(
            cushion: baseline,
            reason: baselineReason,
            elevated: false
        )
    }

    public static func recordStall(
        profile: LiveBufferProfile?,
        serverProfile: LiveBufferServerProfile?,
        host: String?,
        recentStallTimestamps: [Date],
        stallDurationSeconds: Double,
        now: Date = Date(),
        lastAutoReloadAt: Date? = nil,
        currentCushionSeconds: Double? = nil
    ) -> (
        profile: LiveBufferProfile,
        serverProfile: LiveBufferServerProfile?,
        updatedTimestamps: [Date],
        settings: AdaptiveLiveBufferSettings,
        shouldReloadNow: Bool
    ) {
        let cutoff = now.addingTimeInterval(-stallStepUpWindowSeconds)
        var updatedTimestamps = recentStallTimestamps.filter { $0 >= cutoff }
        updatedTimestamps.append(now)

        let normalizedHost = LiveBufferProfileBook.normalizedHost(host)
        let oldCushion = snapToLadder(
            profile?.targetCushionSeconds
                ?? currentCushionSeconds
                ?? serverProfile.map { min($0.recommendedFloorSeconds, maxHostFloorSeconds) }
                ?? ladderSeconds[0]
        )
        let steps = (stallDurationSeconds >= 6.0 || updatedTimestamps.count >= 3) ? 2 : 1
        let newCushion = stepUp(oldCushion, steps: steps)

        var updatedProfile = profile ?? LiveBufferProfile(targetCushionSeconds: oldCushion, updatedAt: now)
        updatedProfile.targetCushionSeconds = newCushion
        updatedProfile.stallCount += 1
        updatedProfile.lastStallAt = now
        updatedProfile.updatedAt = now
        if let normalizedHost {
            updatedProfile.lastHost = normalizedHost
        }

        var updatedServer = serverProfile
        if let normalizedHost, updatedTimestamps.count >= 2 {
            var server = serverProfile ?? LiveBufferServerProfile(
                host: normalizedHost,
                recommendedFloorSeconds: ladderSeconds[0],
                updatedAt: now
            )
            server.host = normalizedHost
            server.recommendedFloorSeconds = min(maxHostFloorSeconds, stepUp(server.recommendedFloorSeconds, steps: 1))
            server.recentStallCount += 1
            server.updatedAt = now
            updatedServer = server
        }

        let cooldownClear = lastAutoReloadAt.map { now.timeIntervalSince($0) >= reloadCooldownSeconds } ?? true
        let warrantsReload = updatedTimestamps.count >= 2 || stallDurationSeconds >= 6.0
        let shouldReloadNow = newCushion > oldCushion && warrantsReload && cooldownClear

        let settings = makeSettings(
            cushion: newCushion,
            reason: stabilizedReason(for: newCushion),
            elevated: newCushion > ladderSeconds[0]
        )
        return (updatedProfile, updatedServer, updatedTimestamps, settings, shouldReloadNow)
    }

    public static func recordReconnect(
        profile: LiveBufferProfile?,
        serverProfile: LiveBufferServerProfile?,
        host: String?,
        now: Date = Date(),
        currentCushionSeconds: Double? = nil,
        lastReconnectBumpAt: Date? = nil
    ) -> (
        profile: LiveBufferProfile,
        serverProfile: LiveBufferServerProfile?,
        settings: AdaptiveLiveBufferSettings
    ) {
        let normalizedHost = LiveBufferProfileBook.normalizedHost(host)
        let oldCushion = snapToLadder(
            profile?.targetCushionSeconds
                ?? currentCushionSeconds
                ?? serverProfile.map { min($0.recommendedFloorSeconds, maxHostFloorSeconds) }
                ?? ladderSeconds[0]
        )
        let cooldownClear = lastReconnectBumpAt.map { now.timeIntervalSince($0) >= reconnectStepUpCooldownSeconds } ?? true
        let newCushion = cooldownClear ? stepUp(oldCushion, steps: 1) : oldCushion

        var updatedProfile = profile ?? LiveBufferProfile(targetCushionSeconds: oldCushion, updatedAt: now)
        updatedProfile.targetCushionSeconds = newCushion
        updatedProfile.reconnectCount += 1
        updatedProfile.updatedAt = now
        if let normalizedHost {
            updatedProfile.lastHost = normalizedHost
        }

        var updatedServer = serverProfile
        if let normalizedHost, cooldownClear {
            var server = serverProfile ?? LiveBufferServerProfile(
                host: normalizedHost,
                recommendedFloorSeconds: ladderSeconds[0],
                updatedAt: now
            )
            server.host = normalizedHost
            server.recommendedFloorSeconds = min(maxHostFloorSeconds, stepUp(server.recommendedFloorSeconds, steps: 1))
            server.updatedAt = now
            updatedServer = server
        }

        let settings = makeSettings(
            cushion: newCushion,
            reason: stabilizedReason(for: newCushion),
            elevated: newCushion > ladderSeconds[0]
        )
        return (updatedProfile, updatedServer, settings)
    }

    public static func recordSustainedHealthy(
        profile: LiveBufferProfile?,
        serverProfile: LiveBufferServerProfile?,
        host: String?,
        healthyDurationSeconds: TimeInterval,
        observedBitrateMbps: Double?,
        observedThroughputMbps: Double?,
        baselineCushion: Double,
        now: Date = Date()
    ) -> (
        profile: LiveBufferProfile,
        serverProfile: LiveBufferServerProfile?
    ) {
        let normalizedHost = LiveBufferProfileBook.normalizedHost(host)
        let floor = snapToLadder(baselineCushion)
        var updatedProfile = profile ?? LiveBufferProfile(targetCushionSeconds: floor, updatedAt: now)
        if let normalizedHost {
            updatedProfile.lastHost = normalizedHost
        }

        if let sample = observedBitrateMbps, sample.isFinite, sample > 0 {
            if let existing = updatedProfile.avgBitrateMbps, existing.isFinite, existing > 0 {
                updatedProfile.avgBitrateMbps = (existing * 0.7) + (sample * 0.3)
            } else {
                updatedProfile.avgBitrateMbps = sample
            }
        }

        let hasTightHeadroom: Bool = {
            guard let bitrate = observedBitrateMbps, bitrate.isFinite, bitrate > 0,
                  let throughput = observedThroughputMbps, throughput.isFinite, throughput > 0 else {
                return false
            }
            return (throughput / bitrate) < 1.35
        }()

        if !hasTightHeadroom, healthyDurationSeconds >= healthyDecayIntervalSeconds {
            let current = snapToLadder(updatedProfile.targetCushionSeconds)
            if current > floor {
                updatedProfile.targetCushionSeconds = stepDown(current, floor: floor)
            }
        }
        updatedProfile.updatedAt = now

        var updatedServer = serverProfile
        if !hasTightHeadroom,
           healthyDurationSeconds >= healthyDecayIntervalSeconds,
           var server = serverProfile,
           server.recommendedFloorSeconds > ladderSeconds[0] {
            server.recommendedFloorSeconds = min(
                maxHostFloorSeconds,
                stepDown(server.recommendedFloorSeconds, floor: ladderSeconds[0])
            )
            server.updatedAt = now
            updatedServer = server
        }

        return (updatedProfile, updatedServer)
    }
}
