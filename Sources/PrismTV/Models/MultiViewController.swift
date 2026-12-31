import AetherEngine
import Combine
import CoreGraphics
import Foundation
import PrismTVCore
import StalkerKit

enum MultiViewLayout: String, CaseIterable, Identifiable, Sendable {
    case twoUp
    case focus1Plus2
    case focus1Plus3
    case quad2x2
    case heroPiP

    var id: String { rawValue }

    var title: String {
        switch self {
        case .twoUp: return "2-Up"
        case .focus1Plus2: return "1 + 2"
        case .focus1Plus3: return "1 + 3"
        case .quad2x2: return "2×2"
        case .heroPiP: return "Hero + PiP"
        }
    }

    var systemImage: String {
        switch self {
        case .twoUp: return "rectangle.split.2x1"
        case .focus1Plus2: return "rectangle.leftthird.inset.filled"
        case .focus1Plus3: return "rectangle.split.3x1"
        case .quad2x2: return "rectangle.split.2x2"
        case .heroPiP: return "pip.fill"
        }
    }

    var visibleSlotCount: Int {
        switch self {
        case .twoUp, .heroPiP: return 2
        case .focus1Plus2: return 3
        case .focus1Plus3, .quad2x2: return 4
        }
    }

    var hasHeroPosition: Bool {
        switch self {
        case .focus1Plus2, .focus1Plus3, .heroPiP: return true
        case .twoUp, .quad2x2: return false
        }
    }

    /// Computes exact tile rects in stage coordinates for smooth, zero-rebuffer layout and slot transitions.
    func tileFrames(in size: CGSize, spacing: CGFloat = 10) -> [CGRect] {
        guard size.width > 2, size.height > 2 else {
            return Array(repeating: .zero, count: visibleSlotCount)
        }
        switch self {
        case .twoUp:
            let w = max(1, (size.width - spacing) / 2)
            let h = size.height
            return [
                CGRect(x: 0, y: 0, width: w, height: h),
                CGRect(x: w + spacing, y: 0, width: max(1, size.width - w - spacing), height: h),
            ]

        case .focus1Plus2:
            let sideW = min(max(size.width * 0.305, 240), size.width * 0.36)
            let heroW = max(1, size.width - sideW - spacing)
            let sideH = max(1, (size.height - spacing) / 2)
            let sideX = heroW + spacing
            return [
                CGRect(x: 0, y: 0, width: heroW, height: size.height),
                CGRect(x: sideX, y: 0, width: sideW, height: sideH),
                CGRect(x: sideX, y: sideH + spacing, width: sideW, height: max(1, size.height - sideH - spacing)),
            ]

        case .focus1Plus3:
            let sideW = min(max(size.width * 0.275, 230), size.width * 0.33)
            let heroW = max(1, size.width - sideW - spacing)
            let sideH = max(1, (size.height - spacing * 2) / 3)
            let sideX = heroW + spacing
            return [
                CGRect(x: 0, y: 0, width: heroW, height: size.height),
                CGRect(x: sideX, y: 0, width: sideW, height: sideH),
                CGRect(x: sideX, y: sideH + spacing, width: sideW, height: sideH),
                CGRect(x: sideX, y: (sideH + spacing) * 2, width: sideW, height: max(1, size.height - (sideH + spacing) * 2)),
            ]

        case .quad2x2:
            let w = max(1, (size.width - spacing) / 2)
            let h = max(1, (size.height - spacing) / 2)
            let rightW = max(1, size.width - w - spacing)
            let bottomH = max(1, size.height - h - spacing)
            return [
                CGRect(x: 0, y: 0, width: w, height: h),
                CGRect(x: w + spacing, y: 0, width: rightW, height: h),
                CGRect(x: 0, y: h + spacing, width: w, height: bottomH),
                CGRect(x: w + spacing, y: h + spacing, width: rightW, height: bottomH),
            ]

        case .heroPiP:
            let inset: CGFloat = 16
            let pipW = min(max(size.width * 0.31, 220), max(220, size.width * 0.42))
            let pipH = min(pipW * 9.0 / 16.0, max(124, size.height * 0.40))
            let clampedW = min(pipW, max(1, size.width - inset * 2))
            let clampedH = min(pipH, max(1, size.height - inset * 2))
            return [
                CGRect(x: 0, y: 0, width: size.width, height: size.height),
                CGRect(
                    x: max(inset, size.width - clampedW - inset),
                    y: max(inset, size.height - clampedH - inset),
                    width: clampedW,
                    height: clampedH
                ),
            ]
        }
    }
}

@MainActor
@Observable
final class MultiViewSlot: Identifiable {
    let id: Int
    let engine: AetherEngine

    var channel: StalkerChannel?
    var isLoading: Bool = false
    var hasFirstFrame: Bool = false
    var errorMessage: String?
    var activeServerIndex: Int = 0
    var totalServerCount: Int = 1
    var videoWidth: Int = 0
    var videoHeight: Int = 0

    @ObservationIgnored private var cancellables: Set<AnyCancellable> = []
    @ObservationIgnored private var loadTask: Task<Void, Never>?
    @ObservationIgnored private var reconnectTask: Task<Void, Never>?
    @ObservationIgnored private var healthyResetTask: Task<Void, Never>?
    @ObservationIgnored private var resolveIndexed: (@Sendable (Int) async throws -> ResolvedStream)?
    @ObservationIgnored private var lastAudioActive: Bool = false
    @ObservationIgnored private var lastMasterVolume: Float = 1.0
    @ObservationIgnored private var lastActiveSlotCount: Int = 1
    @ObservationIgnored private var reconnectTracker = LiveReconnectTracker(maxConsecutiveAttempts: 3)
    @ObservationIgnored private var hadPlayedFrame: Bool = false
    @ObservationIgnored private var isReconnecting: Bool = false
    @ObservationIgnored private var loadGeneration: UInt64 = 0
    @ObservationIgnored private var registeredLogSecrets: Set<String> = []

    private func updateRegisteredLogSecrets(url: URL?, headers: [String: String] = [:]) {
        for secret in registeredLogSecrets {
            EngineLog.unregisterSecret(secret)
        }
        registeredLogSecrets.removeAll(keepingCapacity: true)
        guard let url else { return }
        for secret in EngineLogSecretExtractor.secrets(for: url, headers: headers) where EngineLog.registerSecret(secret) {
            registeredLogSecrets.insert(secret)
        }
    }

    var resolutionBadge: String? {
        let h: Int
        if videoHeight > 0 {
            h = videoHeight
        } else if let size = engine.currentAVPlayerItem?.presentationSize, size.height > 0 {
            h = Int(size.height.rounded())
        } else {
            h = 0
        }
        if h >= 2000 { return "4K" }
        if h >= 1000 { return "1080p" }
        if h >= 700 { return "720p" }
        if h > 0 { return "SD" }
        return nil
    }

    init(slotIndex: Int) {
        self.id = slotIndex
        AetherAbandonedCaches.markSessionCreated()
        do {
            let eng = try AetherEngine()
            eng.nativeAudioSessionActivationEnabled = (slotIndex == 0)
            self.engine = eng
        } catch {
            fatalError("Failed to initialize MultiView AetherEngine: \(error)")
        }
        bind()
    }

    private func bind() {
        engine.$hasFirstFrameReadyForDisplay
            .receive(on: DispatchQueue.main)
            .sink { [weak self] ready in
                guard let self else { return }
                self.hasFirstFrame = ready
                if ready {
                    self.hadPlayedFrame = true
                    self.isLoading = false
                    self.isReconnecting = false
                    self.armHealthyReconnectReset()
                }
            }
            .store(in: &cancellables)

        engine.$sourceVideoWidth
            .receive(on: DispatchQueue.main)
            .sink { [weak self] w in
                self?.videoWidth = Int(w)
            }
            .store(in: &cancellables)

        engine.$sourceVideoHeight
            .receive(on: DispatchQueue.main)
            .sink { [weak self] h in
                self?.videoHeight = Int(h)
            }
            .store(in: &cancellables)

        engine.$state
            .receive(on: DispatchQueue.main)
            .sink { [weak self] state in
                guard let self else { return }
                if case .error(let msg) = state {
                    if self.shouldRecoverLiveError(message: msg),
                       self.scheduleSameServerReconnect(isRateLimited: self.engine.errorInfo?.kind == .sourceRateLimited) {
                        return
                    }
                    self.errorMessage = self.formattedError(rawMessage: msg)
                    self.isLoading = false
                } else if state == .ended,
                          self.channel != nil,
                          !self.isLoading,
                          !self.isReconnecting {
                    if !self.scheduleSameServerReconnect(isRateLimited: false) {
                        self.errorMessage = self.formattedError(rawMessage: "Live stream ended.")
                        self.isLoading = false
                    }
                } else if state == .playing {
                    self.isLoading = false
                    self.errorMessage = nil
                }
            }
            .store(in: &cancellables)

        engine.liveSourceReset
            .receive(on: DispatchQueue.main)
            .sink { [weak self] in
                guard let self, self.channel != nil else { return }
                if !self.scheduleSameServerReconnect(isRateLimited: false) {
                    self.errorMessage = self.formattedError(rawMessage: "Live stream reset repeatedly.")
                    self.isLoading = false
                }
            }
            .store(in: &cancellables)

        engine.sourceAuthorizationRefused
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                guard let self, self.channel != nil else { return }
                _ = self.scheduleSameServerReconnect(isRateLimited: false)
            }
            .store(in: &cancellables)
    }

    private func shouldRecoverLiveError(message: String) -> Bool {
        LiveReconnectPolicy.isRecoverableLiveError(
            errorKindRawValue: engine.errorInfo?.kind.rawValue,
            ffmpegErrorCode: engine.errorInfo?.ffmpegErrorCode,
            message: message,
            isLive: channel != nil,
            hasPlayedFirstFrame: hadPlayedFrame
        )
    }

    private func formattedError(rawMessage: String) -> String {
        let exhausted = reconnectTracker.consecutiveAttempts >= reconnectTracker.maxConsecutiveAttempts
        return LiveReconnectPolicy.friendlyErrorMessage(
            errorKindRawValue: engine.errorInfo?.kind.rawValue,
            ffmpegErrorCode: engine.errorInfo?.ffmpegErrorCode,
            rawMessage: rawMessage,
            isLive: true,
            exhaustedRetries: exhausted
        )
    }

    private func armHealthyReconnectReset() {
        reconnectTracker.markHealthyPlaybackStarted()
        healthyResetTask?.cancel()
        let gen = loadGeneration
        let interval = reconnectTracker.healthyResetInterval
        healthyResetTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(interval))
            guard !Task.isCancelled,
                  let self,
                  self.loadGeneration == gen,
                  self.hasFirstFrame,
                  self.errorMessage == nil else {
                return
            }
            _ = self.reconnectTracker.resetIfSustainedHealthy()
        }
    }

    @discardableResult
    private func scheduleSameServerReconnect(isRateLimited: Bool) -> Bool {
        guard let ch = channel, let resolver = resolveIndexed else { return false }
        if isReconnecting { return true }

        let decision = reconnectTracker.nextDecision(now: Date(), isRateLimited: isRateLimited)
        switch decision {
        case .exhausted:
            return false
        case .reconnect(_, let delay):
            isReconnecting = true
            isLoading = true
            errorMessage = nil
            healthyResetTask?.cancel()
            healthyResetTask = nil

            let gen = loadGeneration
            let serverIdx = activeServerIndex
            reconnectTask?.cancel()
            reconnectTask = Task { @MainActor [weak self] in
                if delay > 0 {
                    try? await Task.sleep(for: .seconds(delay))
                }
                guard !Task.isCancelled, let self, self.loadGeneration == gen else {
                    self?.isReconnecting = false
                    return
                }
                self.reconnectTask = nil
                self.isReconnecting = false
                self.load(
                    channel: ch,
                    serverIndex: serverIdx,
                    isAudioActive: self.lastAudioActive,
                    masterVolume: self.lastMasterVolume,
                    activeSlotCount: self.lastActiveSlotCount,
                    isAutoReconnect: true,
                    resolveIndexed: resolver
                )
            }
            return true
        }
    }

    func load(
        channel: StalkerChannel,
        serverIndex: Int = 0,
        isAudioActive: Bool,
        masterVolume: Float,
        activeSlotCount: Int = 1,
        isAutoReconnect: Bool = false,
        resolveIndexed: @escaping @Sendable (Int) async throws -> ResolvedStream
    ) {
        loadTask?.cancel()
        reconnectTask?.cancel()
        reconnectTask = nil
        healthyResetTask?.cancel()
        healthyResetTask = nil
        loadGeneration &+= 1
        let gen = loadGeneration

        let wasActive = self.channel != nil
        self.channel = channel
        self.resolveIndexed = resolveIndexed
        self.activeServerIndex = max(0, serverIndex)
        self.totalServerCount = max(1, channel.streamServerCount)
        if !isAutoReconnect {
            self.reconnectTracker.reset()
            self.hadPlayedFrame = false
        }
        self.isReconnecting = false
        self.lastAudioActive = isAudioActive
        self.lastMasterVolume = masterVolume
        self.lastActiveSlotCount = max(1, activeSlotCount)
        self.isLoading = true
        self.hasFirstFrame = false
        self.errorMessage = nil
        self.videoWidth = 0
        self.videoHeight = 0

        if wasActive {
            engine.prepareForItemReplacement()
        }

        let requestedIdx = max(0, serverIndex)
        loadTask = Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                let stream = try await resolveIndexed(requestedIdx)
                guard !Task.isCancelled, gen == self.loadGeneration else { return }
                self.activeServerIndex = stream.activeSourceIndex
                self.totalServerCount = max(self.totalServerCount, stream.totalSources)

                let options = MultiViewTilePolicy.makeLoadOptions(
                    headers: stream.headers,
                    isAudioOnly: channel.isRadio,
                    activeSlotCount: self.lastActiveSlotCount,
                    preferNativeHLS: false,
                    isHLSSource: stream.url.pathExtension.lowercased() == "m3u8"
                )

                self.updateRegisteredLogSecrets(url: stream.url, headers: stream.headers)
                try await self.engine.load(url: stream.url, options: options)
                guard !Task.isCancelled, gen == self.loadGeneration else { return }
                self.engine.volume = self.lastAudioActive ? self.lastMasterVolume : 0
                self.engine.videoGravity = .resizeAspect
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled, gen == self.loadGeneration else { return }
                // Bidirectional fallback: if AetherEngine ingest fails on an HLS manifest, try native HLS
                // (or alternate headers for non-HLS streams) on the exact same server.
                if let stream = try? await resolveIndexed(requestedIdx), !Task.isCancelled, gen == self.loadGeneration {
                    self.activeServerIndex = stream.activeSourceIndex
                    self.totalServerCount = max(self.totalServerCount, stream.totalSources)
                    let isHLS = stream.url.pathExtension.lowercased() == "m3u8"
                    let fallbackOpts = MultiViewTilePolicy.makeLoadOptions(
                        headers: stream.alternateHeaders,
                        isAudioOnly: channel.isRadio,
                        activeSlotCount: self.lastActiveSlotCount,
                        preferNativeHLS: isHLS,
                        useFastZapFallback: true,
                        isHLSSource: isHLS
                    )
                    if (try? await self.engine.load(url: stream.url, options: fallbackOpts)) != nil {
                        self.engine.volume = self.lastAudioActive ? self.lastMasterVolume : 0
                        self.engine.videoGravity = .resizeAspect
                        return
                    }
                }
                if self.shouldRecoverLiveError(message: error.localizedDescription),
                   self.scheduleSameServerReconnect(isRateLimited: self.engine.errorInfo?.kind == .sourceRateLimited) {
                    return
                }
                self.isLoading = false
                self.errorMessage = self.formattedError(rawMessage: error.localizedDescription)
            }
        }
    }

    func hopServer() {
        guard let ch = channel, let resolver = resolveIndexed, totalServerCount > 1 else { return }
        let next = (activeServerIndex + 1) % totalServerCount
        load(
            channel: ch,
            serverIndex: next,
            isAudioActive: lastAudioActive,
            masterVolume: lastMasterVolume,
            resolveIndexed: resolver
        )
    }

    func setAudioActive(_ active: Bool, volume: Float) {
        lastAudioActive = active
        lastMasterVolume = volume
        engine.volume = active ? PlayerVolumeCurve.sliderToGain(volume) : 0
    }

    func stop() {
        loadTask?.cancel()
        loadTask = nil
        reconnectTask?.cancel()
        reconnectTask = nil
        healthyResetTask?.cancel()
        healthyResetTask = nil
        loadGeneration &+= 1
        reconnectTracker.reset()
        hadPlayedFrame = false
        isReconnecting = false
        engine.stop()
        updateRegisteredLogSecrets(url: nil)
        channel = nil
        resolveIndexed = nil
        isLoading = false
        hasFirstFrame = false
        errorMessage = nil
        activeServerIndex = 0
        totalServerCount = 1
        videoWidth = 0
        videoHeight = 0
    }
}

@MainActor
@Observable
final class MultiViewController {
    var slots: [MultiViewSlot] = (0..<4).map { MultiViewSlot(slotIndex: $0) }
    /// Maps visual position (`0..<4`) to stable `MultiViewSlot.id` so swapping or promoting
    /// tiles animates geometry smoothly without detaching `AetherEngine` surfaces or rebuffering.
    var slotOrder: [Int] = [0, 1, 2, 3]
    var layout: MultiViewLayout = .focus1Plus3
    var focusedSlotID: Int = 0
    /// Optional second stream mixed at 35% volume (e.g., radio commentary or side-match audio).
    var secondaryAudioSlotID: Int? = nil
    var isAllMuted: Bool = false
    var masterVolume: Float = 1.0
    var audioFollowsHover: Bool = false
    @ObservationIgnored var onActiveStreamsChanged: (@MainActor (Bool) -> Void)?

    var orderedSlots: [MultiViewSlot] {
        slotOrder.map { slots[$0] }
    }

    var focusedSlotIndex: Int {
        visualPosition(ofSlotID: focusedSlotID)
    }

    func visualPosition(ofSlotID id: Int) -> Int {
        slotOrder.firstIndex(of: id) ?? 0
    }

    func slot(atVisualPosition pos: Int) -> MultiViewSlot {
        guard pos >= 0, pos < slotOrder.count else { return slots[0] }
        return slots[slotOrder[pos]]
    }

    var activeSlotCount: Int {
        orderedSlots.prefix(layout.visibleSlotCount).filter { $0.channel != nil }.count
    }

    var hasActiveStreams: Bool {
        slots.contains { $0.channel != nil }
    }

    func setLayout(_ newLayout: MultiViewLayout) {
        layout = newLayout
        if focusedSlotIndex >= newLayout.visibleSlotCount {
            focusedSlotID = slotOrder[0]
        }
        if let sec = secondaryAudioSlotID, visualPosition(ofSlotID: sec) >= newLayout.visibleSlotCount {
            secondaryAudioSlotID = nil
        }
        applyAudioFocus()
    }

    func focusSlot(_ visualPosition: Int) {
        guard visualPosition >= 0, visualPosition < slotOrder.count else { return }
        let slotID = slotOrder[visualPosition]
        focusedSlotID = slotID
        if secondaryAudioSlotID == slotID {
            secondaryAudioSlotID = nil
        }
        applyAudioFocus()
    }

    func focusSlotByID(_ slotID: Int) {
        guard slotID >= 0, slotID < slots.count else { return }
        focusedSlotID = slotID
        if secondaryAudioSlotID == slotID {
            secondaryAudioSlotID = nil
        }
        applyAudioFocus()
    }

    func promotePositionToHero(_ visualPosition: Int) {
        guard visualPosition > 0, visualPosition < slotOrder.count else { return }
        slotOrder.swapAt(0, visualPosition)
        focusedSlotID = slotOrder[0]
        if secondaryAudioSlotID == focusedSlotID {
            secondaryAudioSlotID = nil
        }
        applyAudioFocus()
    }

    func swapWithPrimary(_ visualPosition: Int) {
        promotePositionToHero(visualPosition)
    }

    func swapVisualPositions(_ posA: Int, _ posB: Int) {
        guard posA != posB,
              posA >= 0, posA < slotOrder.count,
              posB >= 0, posB < slotOrder.count else { return }
        slotOrder.swapAt(posA, posB)
        applyAudioFocus()
    }

    func toggleSecondaryAudio(slotID: Int) {
        guard slotID >= 0, slotID < slots.count else { return }
        guard slotID != focusedSlotID, slots[slotID].channel != nil else { return }
        if secondaryAudioSlotID == slotID {
            secondaryAudioSlotID = nil
        } else {
            secondaryAudioSlotID = slotID
            if isAllMuted { isAllMuted = false }
        }
        applyAudioFocus()
    }

    func toggleMuteAll() {
        isAllMuted.toggle()
        applyAudioFocus()
    }

    func setMasterVolume(_ value: Float) {
        masterVolume = min(max(value, 0), 1)
        if masterVolume > 0 { isAllMuted = false }
        applyAudioFocus()
    }

    // MARK: - Bindable Projections

    var effectiveMasterVolumeBinding: Double {
        get { Double(isAllMuted ? 0 : masterVolume) }
        set { setMasterVolume(Float(newValue)) }
    }

    func assignChannel(
        _ channel: StalkerChannel,
        toSlot visualPosition: Int? = nil,
        serverIndex: Int = 0,
        coordinator: IPTVProviderCoordinator
    ) {
        let targetPos: Int
        if let explicit = visualPosition, explicit >= 0, explicit < slotOrder.count {
            targetPos = explicit
        } else if let firstEmpty = (0..<layout.visibleSlotCount).first(where: { self.slot(atVisualPosition: $0).channel == nil }) {
            targetPos = firstEmpty
        } else {
            targetPos = min(focusedSlotIndex, layout.visibleSlotCount - 1)
        }

        if targetPos >= layout.visibleSlotCount {
            layout = targetPos == 2 ? .focus1Plus2 : .quad2x2
        }

        let slotID = slotOrder[targetPos]
        focusedSlotID = slotID
        if secondaryAudioSlotID == slotID {
            secondaryAudioSlotID = nil
        }
        let slot = slots[slotID]
        let audioOn = !isAllMuted
        let vol = masterVolume
        let projectedActiveCount = activeSlotCount + (slot.channel == nil ? 1 : 0)
        slot.load(
            channel: channel,
            serverIndex: serverIndex,
            isAudioActive: audioOn,
            masterVolume: vol,
            activeSlotCount: max(1, projectedActiveCount)
        ) { idx in
            try await coordinator.resolveLiveChannel(channel, preferredSourceIndex: idx)
        }
        applyAudioFocus()
        onActiveStreamsChanged?(hasActiveStreams)
    }

    func clearSlot(_ visualPosition: Int) {
        guard visualPosition >= 0, visualPosition < slotOrder.count else { return }
        clearSlotByID(slotOrder[visualPosition])
    }

    func clearSlotByID(_ slotID: Int) {
        guard slotID >= 0, slotID < slots.count else { return }
        slots[slotID].stop()
        if secondaryAudioSlotID == slotID {
            secondaryAudioSlotID = nil
        }
        if focusedSlotID == slotID {
            if let nextPos = (0..<layout.visibleSlotCount).first(where: { slot(atVisualPosition: $0).channel != nil }) {
                focusedSlotID = slotOrder[nextPos]
            } else {
                focusedSlotID = slotOrder[0]
            }
            if secondaryAudioSlotID == focusedSlotID {
                secondaryAudioSlotID = nil
            }
        }
        applyAudioFocus()
        onActiveStreamsChanged?(hasActiveStreams)
    }

    func stopAll() {
        for slot in slots {
            slot.stop()
        }
        secondaryAudioSlotID = nil
        slotOrder = [0, 1, 2, 3]
        focusedSlotID = 0
        onActiveStreamsChanged?(false)
    }

    func exceedsConnectionLimit(maxConnections: Int?) -> Bool {
        guard let maxC = maxConnections, maxC > 0 else { return false }
        return activeSlotCount > maxC
    }

    private func applyAudioFocus() {
        let visibleCount = layout.visibleSlotCount
        for slot in slots {
            let pos = visualPosition(ofSlotID: slot.id)
            let isVisible = pos < visibleCount
            if !isAllMuted && isVisible && slot.id == focusedSlotID {
                slot.setAudioActive(true, volume: masterVolume)
            } else if !isAllMuted && isVisible && slot.id == secondaryAudioSlotID {
                slot.setAudioActive(true, volume: masterVolume * 0.35)
            } else {
                slot.setAudioActive(false, volume: 0)
            }
        }
    }
}
