import AetherEngine
import Foundation

/// Pure GPU and memory optimization policy for simultaneous Multi-View live tiles.
/// Keeps 2–4 concurrent streams cool, low-RAM, and hardware-decoded with zero per-tile upscaling or DVR spool.
public enum MultiViewTilePolicy {
    public static func makeLoadOptions(
        headers: [String: String],
        isAudioOnly: Bool,
        activeSlotCount: Int,
        preferNativeHLS: Bool = false,
        useFastZapFallback: Bool = false,
        isHLSSource: Bool = false
    ) -> LoadOptions {
        var options = LoadOptions()
        options.httpHeaders = headers
        options.isLive = true
        options.audioOnly = isAudioOnly
        options.nativeRemoteHLS = preferNativeHLS && !isAudioOnly
        options.liveEdgeCushionSeconds = activeSlotCount >= 3 ? 4.0 : 5.0
        options.liveRebufferResumeSeconds = 1.5
        options.liveJoinProfile = .fastZap
        if isHLSSource {
            options.maxConcurrentSourceRequests = 1
            options.liveStartupGraceSeconds = 1.0
        }
        options.dvrWindowSeconds = 0
        options.deinterlaceMode = .auto
        options.deinterlaceFieldRate = .frame
        options.deinterlaceDecomb = false
        options.softwarePathHardwareDecode = true
        options.upscalesLowResolutionVideo = false
        options.upscalesFullHDVideo = false
        options.ewaLanczos = nil
        options.sharedOutputRole = .secondary
        return options
    }

    public static func allowsTilePostFilter(
        visibleSlotCount: Int,
        activeSlotCount: Int,
        hasExplicitCalibration: Bool
    ) -> Bool {
        if hasExplicitCalibration { return true }
        return visibleSlotCount < 2 && activeSlotCount < 2
    }
}
