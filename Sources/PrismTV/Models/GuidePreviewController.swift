import AetherEngine
import Combine
import Foundation
import PrismTVCore
import StalkerKit

/// Muted, secondary-output live preview engine for the EPG Guide.
/// Lazily initialized only when the user enables Preview, and automatically suspended
/// whenever the primary player or Multi-View is active so single-connection IPTV accounts
/// never drop their main stream.
@MainActor
@Observable
final class GuidePreviewController {
    private(set) var engine: AetherEngine?
    var previewChannel: StalkerChannel?
    var isPreviewEnabled: Bool = false
    var isLoading: Bool = false
    var hasFirstFrame: Bool = false
    var errorMessage: String?
    var isSuspended: Bool = false

    @ObservationIgnored private var cancellables: Set<AnyCancellable> = []
    @ObservationIgnored private var loadTask: Task<Void, Never>?
    @ObservationIgnored private var loadGeneration: UInt64 = 0
    @ObservationIgnored private var registeredLogSecrets: Set<String> = []

    func setSuspended(_ suspended: Bool) {
        isSuspended = suspended
        if suspended {
            stopPreview()
        }
    }

    func preview(channel: StalkerChannel, coordinator: IPTVProviderCoordinator) {
        guard isPreviewEnabled, !isSuspended else {
            stopPreview()
            return
        }
        if previewChannel?.id == channel.id, (isLoading || hasFirstFrame) {
            return
        }

        let eng = ensureEngine()
        loadTask?.cancel()
        loadGeneration &+= 1
        let gen = loadGeneration

        let wasActive = previewChannel != nil
        previewChannel = channel
        isLoading = true
        hasFirstFrame = false
        errorMessage = nil

        if wasActive {
            eng.prepareForItemReplacement()
        }

        loadTask = Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                let stream = try await coordinator.resolveLiveChannel(channel, preferredSourceIndex: 0)
                guard !Task.isCancelled, gen == self.loadGeneration, self.isPreviewEnabled, !self.isSuspended else {
                    return
                }
                let options = MultiViewTilePolicy.makeLoadOptions(
                    headers: stream.headers,
                    isAudioOnly: channel.isRadio,
                    activeSlotCount: 2,
                    preferNativeHLS: false,
                    isHLSSource: stream.url.pathExtension.lowercased() == "m3u8"
                )
                self.updateRegisteredLogSecrets(url: stream.url, headers: stream.headers)
                eng.volume = 0
                eng.videoGravity = .resizeAspectFill
                try await eng.load(url: stream.url, options: options)
                guard !Task.isCancelled, gen == self.loadGeneration else { return }
                eng.volume = 0
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled, gen == self.loadGeneration else { return }
                self.isLoading = false
                self.errorMessage = "Preview unavailable"
            }
        }
    }

    func stopPreview() {
        loadTask?.cancel()
        loadTask = nil
        loadGeneration &+= 1
        engine?.stop()
        updateRegisteredLogSecrets(url: nil)
        previewChannel = nil
        isLoading = false
        hasFirstFrame = false
        errorMessage = nil
    }

    private func ensureEngine() -> AetherEngine {
        if let existing = engine { return existing }
        AetherAbandonedCaches.markSessionCreated()
        do {
            let eng = try AetherEngine()
            eng.nativeAudioSessionActivationEnabled = false
            eng.ownsSoftwareNowPlaying = false
            eng.ownsVideoNowPlayingSession = false
            eng.ownsVideoNowPlayingCommands = false
            eng.ownsAudioNowPlaying = false
            eng.volume = 0
            bind(eng)
            self.engine = eng
            return eng
        } catch {
            fatalError("Failed to initialize GuidePreview AetherEngine: \(error)")
        }
    }

    private func bind(_ eng: AetherEngine) {
        eng.$hasFirstFrameReadyForDisplay
            .receive(on: DispatchQueue.main)
            .sink { [weak self] ready in
                guard let self else { return }
                self.hasFirstFrame = ready
                if ready {
                    self.isLoading = false
                    self.errorMessage = nil
                }
            }
            .store(in: &cancellables)

        eng.$state
            .receive(on: DispatchQueue.main)
            .sink { [weak self] state in
                guard let self else { return }
                if case .error = state {
                    self.isLoading = false
                    self.errorMessage = "Preview unavailable"
                } else if state == .playing {
                    self.isLoading = false
                }
            }
            .store(in: &cancellables)
    }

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
}
