import AVFoundation
import Foundation

/// Intercepts native `AVPlayer` legible tracks (WebVTT, CEA-608/708, Tx3g) on remote HLS streams via
/// `AVPlayerItemLegibleOutput` with `suppressesPlayerRendering = true`, so PrismTV renders those
/// captions in its own SwiftUI `SubtitleOverlayView` (full styling, AI translation, smooth lift above
/// the control bar) without ever moving or resizing the underlying video frame.
///
/// When AirPlay external playback or native system PiP is active, `suppressesPlayerRendering` is
/// automatically set to `false` so the external receiver or system PiP window renders captions natively.
@MainActor
public final class NativeLegibleSubtitleBridge: NSObject, AVPlayerItemLegibleOutputPushDelegate {
    public let legibleOutput: AVPlayerItemLegibleOutput
    public var onCuesChanged: (([String]) -> Void)?
    public private(set) var currentTexts: [String] = []

    private weak var observedPlayer: AVPlayer?
    private weak var attachedItem: AVPlayerItem?
    private var currentItemObservation: NSKeyValueObservation?
    private var externalPlaybackObservation: NSKeyValueObservation?
    private var wantsLocalSuppression: Bool = true

    public override init() {
        let output = AVPlayerItemLegibleOutput()
        output.textStylingResolution = .sourceAndRulesOnly
        output.advanceIntervalForDelegateInvocation = 0
        output.suppressesPlayerRendering = true
        self.legibleOutput = output
        super.init()
        output.setDelegate(self, queue: .main)
    }

    /// Binds this bridge to an `AVPlayer`, automatically tracking `currentItem` swaps (e.g.
    /// `replaceCurrentItem(with:)` under `keepNativeHost`) and AirPlay `isExternalPlaybackActive`.
    public func attach(to player: AVPlayer?, suppressNativeRendering: Bool = true) {
        wantsLocalSuppression = suppressNativeRendering

        if observedPlayer === player {
            if let player {
                attach(toItem: player.currentItem)
            }
            updateSuppressionState()
            return
        }

        detach()
        guard let player else { return }
        observedPlayer = player

        currentItemObservation = player.observe(\.currentItem, options: [.initial, .new]) { [weak self] avPlayer, _ in
            let item = avPlayer.currentItem
            if Thread.isMainThread {
                MainActor.assumeIsolated {
                    self?.attach(toItem: item)
                }
            } else {
                Task { @MainActor [weak self] in
                    self?.attach(toItem: item)
                }
            }
        }

        externalPlaybackObservation = player.observe(\.isExternalPlaybackActive, options: [.initial, .new]) { [weak self] _, _ in
            if Thread.isMainThread {
                MainActor.assumeIsolated {
                    self?.updateSuppressionState()
                }
            } else {
                Task { @MainActor [weak self] in
                    self?.updateSuppressionState()
                }
            }
        }
    }

    /// Controls whether local `AVPlayerLayer` caption drawing is suppressed (set `false` during native system PiP).
    public func setSuppressesNativeRendering(_ suppress: Bool) {
        wantsLocalSuppression = suppress
        updateSuppressionState()
    }

    /// Clears any active intercepted caption lines immediately (e.g. on track switch or playback start).
    public func clearCurrentTexts() {
        publishTexts([])
    }

    /// Removes the output from the current `AVPlayerItem`, invalidates observations, and clears cues.
    public func detach() {
        currentItemObservation?.invalidate()
        currentItemObservation = nil
        externalPlaybackObservation?.invalidate()
        externalPlaybackObservation = nil
        if let oldItem = attachedItem {
            oldItem.remove(legibleOutput)
            attachedItem = nil
        }
        observedPlayer = nil
        publishTexts([])
    }

    private func attach(toItem item: AVPlayerItem?) {
        if attachedItem === item {
            updateSuppressionState()
            return
        }
        if let oldItem = attachedItem {
            oldItem.remove(legibleOutput)
            attachedItem = nil
        }
        publishTexts([])
        if let item {
            if !item.outputs.contains(legibleOutput) {
                item.add(legibleOutput)
            }
            attachedItem = item
            updateSuppressionState()
        }
    }

    private func updateSuppressionState() {
        let externalActive = observedPlayer?.isExternalPlaybackActive ?? false
        let shouldSuppress = wantsLocalSuppression && !externalActive
        legibleOutput.suppressesPlayerRendering = shouldSuppress
        if !shouldSuppress {
            publishTexts([])
        }
    }

    private func publishTexts(_ texts: [String]) {
        guard currentTexts != texts else { return }
        currentTexts = texts
        onCuesChanged?(texts)
    }

    /// Extracts trimmed, non-empty caption strings from `AVPlayerItemLegibleOutput` attributed strings.
    public nonisolated static func extractTexts(from strings: [NSAttributedString]) -> [String] {
        strings.compactMap { attr in
            let trimmed = attr.string.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : trimmed
        }
    }

    // MARK: - AVPlayerItemLegibleOutputPushDelegate

    public nonisolated func legibleOutput(
        _ output: AVPlayerItemLegibleOutput,
        didOutputAttributedStrings strings: [NSAttributedString],
        nativeSampleBuffers nativeSamples: [Any],
        forItemTime itemTime: CMTime
    ) {
        let extracted = Self.extractTexts(from: strings)
        if Thread.isMainThread {
            MainActor.assumeIsolated {
                self.publishTexts(self.legibleOutput.suppressesPlayerRendering ? extracted : [])
            }
        } else {
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.publishTexts(self.legibleOutput.suppressesPlayerRendering ? extracted : [])
            }
        }
    }

    public nonisolated func outputSequenceWasFlushed(_ output: AVPlayerItemOutput) {
        if Thread.isMainThread {
            MainActor.assumeIsolated {
                self.publishTexts([])
            }
        } else {
            Task { @MainActor [weak self] in
                self?.publishTexts([])
            }
        }
    }
}
