import CoreGraphics
import CoreImage
import Foundation
import StalkerKit

/// Live A/B visual verification mode for PrismTV's real-time GPU clarity & upscaling pipeline.
public enum LiveUpscaleCompareMode: String, CaseIterable, Sendable {
    case off
    case splitWipe
    case originalFull

    public var shortLabel: String {
        switch self {
        case .off: return "Enhanced"
        case .splitWipe: return "Split A/B"
        case .originalFull: return "Original"
        }
    }

    public var engineCode: Int {
        switch self {
        case .off: return 0
        case .splitWipe: return 1
        case .originalFull: return 2
        }
    }
}

/// Pure, value-typed configuration for optional WindowServer Metal post-processing over `AetherPlayerView`.
/// When `engineHandlesUpscaleAndRCAS` is true, RCAS sharpening, anti-banding deband, and Split A/B compare
/// run natively inside `AetherEngine`'s `FrameUpscaler` Metal pass, keeping `CALayer.filters` completely off
/// unless vibrancy lift or per-channel picture calibration is requested.
public struct EnhancedVideoFilterSpec: Equatable, Sendable {
    public struct FilterChainKey: Equatable, Sendable {
        public let isEnabled: Bool
        public let engineHandlesUpscaleAndRCAS: Bool
        public let sharpnessPermille: Int
        public let microContrastPermille: Int
        public let denoiseAndPopPermille: Int
        public let compareMode: LiveUpscaleCompareMode
        public let brightnessPermille: Int
        public let contrastPermille: Int
        public let saturationPermille: Int
        public let gammaPermille: Int
        public let warmthPermille: Int
    }

    public var isEnabled: Bool
    /// RCAS clarity strength (`0.0 ... 1.0`). Applied via `PrismRCASFilter` only when `engineHandlesUpscaleAndRCAS` is false.
    public var sharpness: Double
    /// Anti-banding deband strength (`0.0 ... 1.0`). Applied directly inside `FrameUpscaler`.
    public var microContrast: Double
    /// Clean subtle broadcast vibrancy lift (`0.0 ... 1.0`).
    public var denoiseAndPop: Double
    public var compareMode: LiveUpscaleCompareMode = .off
    public var splitFraction: CGFloat = 0.5
    public var calibration: PictureCalibration = .neutral
    public var engineHandlesUpscaleAndRCAS: Bool = false

    public static let bypass = EnhancedVideoFilterSpec(
        isEnabled: false,
        sharpness: 0,
        microContrast: 0,
        denoiseAndPop: 0,
        compareMode: .off,
        splitFraction: 0.5,
        calibration: .neutral,
        engineHandlesUpscaleAndRCAS: false
    )

    public init(
        isEnabled: Bool,
        sharpness: Double,
        microContrast: Double,
        denoiseAndPop: Double,
        compareMode: LiveUpscaleCompareMode = .off,
        splitFraction: CGFloat = 0.5,
        calibration: PictureCalibration = .neutral,
        engineHandlesUpscaleAndRCAS: Bool = false
    ) {
        self.isEnabled = isEnabled
        self.sharpness = sharpness
        self.microContrast = microContrast
        self.denoiseAndPop = denoiseAndPop
        self.compareMode = compareMode
        self.splitFraction = splitFraction
        self.calibration = calibration
        self.engineHandlesUpscaleAndRCAS = engineHandlesUpscaleAndRCAS
    }

    public var hasNonZeroFilter: Bool {
        guard isEnabled else { return false }
        let needsRCAS = !engineHandlesUpscaleAndRCAS && sharpness > 0.01
        let needsVibrancy = denoiseAndPop > 0.01
        return needsRCAS || needsVibrancy || !calibration.isNeutral
    }

    public var chainKey: FilterChainKey {
        let cal = calibration.clamped()
        return FilterChainKey(
            isEnabled: isEnabled,
            engineHandlesUpscaleAndRCAS: engineHandlesUpscaleAndRCAS,
            sharpnessPermille: Int((min(max(sharpness, 0), 1) * 1000).rounded()),
            microContrastPermille: Int((min(max(microContrast, 0), 1) * 1000).rounded()),
            denoiseAndPopPermille: Int((min(max(denoiseAndPop, 0), 1) * 1000).rounded()),
            compareMode: compareMode,
            brightnessPermille: Int((cal.brightness * 1000).rounded()),
            contrastPermille: Int((cal.contrast * 1000).rounded()),
            saturationPermille: Int((cal.saturation * 1000).rounded()),
            gammaPermille: Int((cal.gamma * 1000).rounded()),
            warmthPermille: Int((cal.warmth * 1000).rounded())
        )
    }

    /// Builds a clean CoreImage Metal filter chain with zero destructive blur/unsharp-mask halos.
    /// Contains only `PrismRCASFilter` (when `FrameUpscaler` is inactive), optional `CIColorControls`
    /// vibrancy/calibration, and optional gamma/white-balance adjustments.
    public func makeCIFilters() -> [CIFilter] {
        guard hasNonZeroFilter else { return [] }
        let s = min(max(sharpness, 0.0), 1.0)
        let d = min(max(denoiseAndPop, 0.0), 1.0)
        let cal = calibration.clamped()

        var chain: [CIFilter] = []
        chain.reserveCapacity(4)

        // 1. Halo-free AMD FidelityFX RCAS only when FrameUpscaler is inactive (native 4K / HLS fallback).
        if !engineHandlesUpscaleAndRCAS, s > 0.01, PrismRCASFilter.isAvailable {
            chain.append(PrismRCASFilter(sharpness: s))
        }

        // 2. Unified subtle vibrancy + per-channel calibration in a single pass.
        let combinedBrightness = cal.brightness
        let combinedContrast = (1.0 + d * 0.035) * cal.contrast
        let combinedSaturation = (1.0 + d * 0.05) * cal.saturation
        let needsColorControls = d > 0.01
            || abs(cal.brightness) > 0.005
            || abs(cal.contrast - 1.0) > 0.005
            || abs(cal.saturation - 1.0) > 0.005
        if needsColorControls, let color = CIFilter(name: "CIColorControls") {
            color.setDefaults()
            color.setValue(combinedBrightness, forKey: kCIInputBrightnessKey)
            color.setValue(combinedContrast, forKey: kCIInputContrastKey)
            color.setValue(combinedSaturation, forKey: kCIInputSaturationKey)
            chain.append(color)
        }

        // 3. Optional per-channel gamma adjustment.
        if abs(cal.gamma - 1.0) > 0.005, let gamma = CIFilter(name: "CIGammaAdjust") {
            gamma.setDefaults()
            gamma.setValue(cal.gamma, forKey: "inputPower")
            chain.append(gamma)
        }

        // 4. Optional color temperature warmth shift (D65 neutral = 6500K).
        if abs(cal.warmth) > 0.005, let temp = CIFilter(name: "CITemperatureAndTint") {
            temp.setDefaults()
            temp.setValue(CIVector(x: 6500, y: 0), forKey: "inputNeutral")
            temp.setValue(CIVector(x: 6500 - cal.warmth * 1200, y: 0), forKey: "inputTargetNeutral")
            chain.append(temp)
        }

        return chain
    }
}
