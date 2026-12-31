@testable import AetherEngine
import CoreGraphics
import CoreVideo
import Foundation
import Metal
import PrismTVCore
import Testing

@Suite("Neural Upscaler (FSRCNNX + RCAS + EWA 4K Cap)", .serialized)
struct NeuralUpscalerTests {
    private static func makeTestPixelBuffer(
        width: Int,
        height: Int,
        format: OSType,
        fillLuma: (Int, Int) -> UInt8,
        fillChroma: (Int, Int) -> (UInt8, UInt8) = { _, _ in (128, 128) }
    ) throws -> CVPixelBuffer {
        var buffer: CVPixelBuffer?
        let attrs: [String: Any] = [
            kCVPixelBufferMetalCompatibilityKey as String: true,
            kCVPixelBufferIOSurfacePropertiesKey as String: [String: Any](),
        ]
        let status = CVPixelBufferCreate(
            kCFAllocatorDefault,
            width,
            height,
            format,
            attrs as CFDictionary,
            &buffer
        )
        guard status == kCVReturnSuccess, let pb = buffer else {
            throw NSError(domain: "NeuralUpscalerTests", code: Int(status))
        }
        CVPixelBufferLockBaseAddress(pb, [])
        defer { CVPixelBufferUnlockBaseAddress(pb, []) }

        let yBase = CVPixelBufferGetBaseAddressOfPlane(pb, 0)!.assumingMemoryBound(to: UInt8.self)
        let yStride = CVPixelBufferGetBytesPerRowOfPlane(pb, 0)
        for y in 0..<height {
            let row = yBase.advanced(by: y * yStride)
            for x in 0..<width {
                row[x] = fillLuma(x, y)
            }
        }
        let cBase = CVPixelBufferGetBaseAddressOfPlane(pb, 1)!.assumingMemoryBound(to: UInt8.self)
        let cStride = CVPixelBufferGetBytesPerRowOfPlane(pb, 1)
        let cH = CVPixelBufferGetHeightOfPlane(pb, 1)
        let cW = CVPixelBufferGetWidthOfPlane(pb, 1)
        for y in 0..<cH {
            let row = cBase.advanced(by: y * cStride)
            for x in 0..<cW {
                let (cb, cr) = fillChroma(x, y)
                row[x * 2] = cb
                row[x * 2 + 1] = cr
            }
        }
        return pb
    }

    private static func readLumaSample(_ pb: CVPixelBuffer, x: Int, y: Int) -> UInt8 {
        CVPixelBufferLockBaseAddress(pb, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(pb, .readOnly) }
        let base = CVPixelBufferGetBaseAddressOfPlane(pb, 0)!.assumingMemoryBound(to: UInt8.self)
        let stride = CVPixelBufferGetBytesPerRowOfPlane(pb, 0)
        return base[y * stride + x]
    }

    private static func readChromaSample(_ pb: CVPixelBuffer, x: Int, y: Int) -> (UInt8, UInt8) {
        CVPixelBufferLockBaseAddress(pb, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(pb, .readOnly) }
        let base = CVPixelBufferGetBaseAddressOfPlane(pb, 1)!.assumingMemoryBound(to: UInt8.self)
        let stride = CVPixelBufferGetBytesPerRowOfPlane(pb, 1)
        return (base[y * stride + x * 2], base[y * stride + x * 2 + 1])
    }

    @Test func perFrameBenchmarkMedianKeepsEmptyUpperMiddleAndMicrosecondSemantics() {
        #expect(PerFrameBenchmark.medianMicroseconds([]) == 0)
        #expect(PerFrameBenchmark.medianMicroseconds([2.5]) == 2500)
        // Upper-middle for even counts: sorted [1, 2, 3, 4] -> index 2 -> 3 ms
        #expect(PerFrameBenchmark.medianMicroseconds([4, 1, 3, 2]) == 3000)
        #expect(PerFrameBenchmark.medianMicroseconds([9, 0.5, 7]) == 7000)
    }

    @Test func displayCapTo4KFixes5KEWARepeatingRatioAndFSRCNNXTargets() {
        let capped5K = UpscaleRouteDecision.cappedTo4KDisplay(CGSize(width: 5120, height: 2880))
        #expect(capped5K == CGSize(width: 3840, height: 2160))

        let capped1440 = UpscaleRouteDecision.cappedTo4KDisplay(CGSize(width: 2560, height: 1440))
        #expect(capped1440 == CGSize(width: 2560, height: 1440))

        // FSRCNNX exact 2x targets for square-pixel HD / cropped HD streams
        let p720 = UpscaleRouteDecision.decide(
            preference: true, osSupportsStage: true,
            source: SourceGeometry(width: 1280, height: 720, sarNum: 1, sarDen: 1),
            isSDR: true, isDolbyVision: false, isEightBit420: true,
            display: capped5K, wirelessAirPlayRoute: false, demuxedAudioLive: false,
            mlScaleFactors: { _, _ in [] }, scaler: .fsrcnnx, fullHD: true
        )
        #expect(p720.plan?.scaler == .fsrcnnx)
        #expect(p720.plan?.targetWidth == 2560)
        #expect(p720.plan?.targetHeight == 1440)

        let p1080 = UpscaleRouteDecision.decide(
            preference: true, osSupportsStage: true,
            source: SourceGeometry(width: 1920, height: 1080, sarNum: 1, sarDen: 1),
            isSDR: true, isDolbyVision: false, isEightBit420: true,
            display: capped5K, wirelessAirPlayRoute: false, demuxedAudioLive: false,
            mlScaleFactors: { _, _ in [] }, scaler: .fsrcnnx, fullHD: true
        )
        #expect(p1080.plan?.scaler == .fsrcnnx)
        #expect(p1080.plan?.targetWidth == 3840)
        #expect(p1080.plan?.targetHeight == 2160)

        let pCrop = UpscaleRouteDecision.decide(
            preference: true, osSupportsStage: true,
            source: SourceGeometry(width: 1920, height: 800, sarNum: 1, sarDen: 1),
            isSDR: true, isDolbyVision: false, isEightBit420: true,
            display: capped5K, wirelessAirPlayRoute: false, demuxedAudioLive: false,
            mlScaleFactors: { _, _ in [] }, scaler: .fsrcnnx, fullHD: true
        )
        #expect(pCrop.plan?.scaler == .fsrcnnx)
        #expect(pCrop.plan?.targetWidth == 3840)
        #expect(pCrop.plan?.targetHeight == 1600)

        // Anamorphic SD chains FSRCNNX 2x -> Lanczos to 4K aspect-fit
        let pSD = UpscaleRouteDecision.decide(
            preference: true, osSupportsStage: true,
            source: SourceGeometry(width: 720, height: 480, sarNum: 32, sarDen: 27),
            isSDR: true, isDolbyVision: false, isEightBit420: true,
            display: capped5K, wirelessAirPlayRoute: false, demuxedAudioLive: false,
            mlScaleFactors: { _, _ in [] }, scaler: .fsrcnnx, fullHD: true
        )
        #expect(pSD.plan?.scaler == .fsrcnnx)
        #expect(pSD.plan?.mlOutputWidth == 1440)
        #expect(pSD.plan?.mlOutputHeight == 960)
        #expect(pSD.plan?.targetHeight == 2160)

        // EWA Lanczos Sharp on 1080p under capped 5K->4K now satisfies EWATaps repeating ratio (2x)
        let ewaSettings = EWALanczosSettings(filter: .ewaLanczosSharp, antiringing: 0.75, sigmoid: true)
        let pEWA = UpscaleRouteDecision.decide(
            preference: true, osSupportsStage: true,
            source: SourceGeometry(width: 1920, height: 1080, sarNum: 1, sarDen: 1),
            isSDR: true, isDolbyVision: false, isEightBit420: true,
            display: capped5K, wirelessAirPlayRoute: false, demuxedAudioLive: false,
            mlScaleFactors: { _, _ in [] }, scaler: .automatic, fullHD: true, ewa: ewaSettings
        )
        #expect(pEWA.plan?.scaler == .lanczos)
        #expect(pEWA.plan?.targetWidth == 3840)
        #expect(pEWA.plan?.targetHeight == 2160)
        #expect(pEWA.plan?.ewa?.filter == .ewaLanczosSharp)
    }

    @Test func fsrcnnxFlatFieldVideoAndFullRangePreserveLevelsWithoutMatrixTransposeBug() throws {
        guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue() else {
            return
        }
        let store = UpscaleLiveTuningStore(UpscaleLiveTuning(rcasStrength: 0.30, debandStrength: 0.20, compareMode: 0))
        let scaler = try FSRCNNXPlaneScaler(
            device: device, queue: queue,
            sourceWidth: 160, sourceHeight: 120,
            targetWidth: 320, targetHeight: 240,
            tuningStore: store
        )

        // Flat gray, black, and white in video range (420v)
        for level: UInt8 in [16, 126, 235] {
            let input = try Self.makeTestPixelBuffer(
                width: 160, height: 120,
                format: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
            ) { _, _ in level }
            let encoded = try scaler.encode(input, picture: FrameUpscaler.PictureRegion(x: 0, y: 0, width: 160, height: 120))
            _ = try encoded.work.commitAndWait()
            let sample = Self.readLumaSample(encoded.output, x: 160, y: 120)
            let (cb, cr) = Self.readChromaSample(encoded.output, x: 80, y: 60)
            #expect(abs(Int(sample) - Int(level)) <= 4, "420v level \(level) drifted to \(sample)")
            #expect(abs(Int(cb) - 128) <= 1, "420v level \(level) Cb drifted to \(cb)")
            #expect(abs(Int(cr) - 128) <= 1, "420v level \(level) Cr drifted to \(cr)")
        }

        // Flat gray in full range (420f)
        let inputFull = try Self.makeTestPixelBuffer(
            width: 160, height: 120,
            format: kCVPixelFormatType_420YpCbCr8BiPlanarFullRange
        ) { _, _ in 128 }
        let encodedFull = try scaler.encode(inputFull, picture: FrameUpscaler.PictureRegion(x: 0, y: 0, width: 160, height: 120))
        _ = try encodedFull.work.commitAndWait()
        let fullSample = Self.readLumaSample(encodedFull.output, x: 160, y: 120)
        let (fullCb, fullCr) = Self.readChromaSample(encodedFull.output, x: 80, y: 60)
        #expect(abs(Int(fullSample) - 128) <= 4, "420f level 128 drifted to \(fullSample)")
        #expect(abs(Int(fullCb) - 128) <= 1, "420f Cb drifted to \(fullCb)")
        #expect(abs(Int(fullCr) - 128) <= 1, "420f Cr drifted to \(fullCr)")
    }

    @Test func fsrcnnxChromaCfLClampsToBoundsAndDiffersFromBilinearOnColoredStepEdge() throws {
        guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue() else {
            return
        }
        let pic = FrameUpscaler.PictureRegion(x: 0, y: 0, width: 160, height: 120)
        // Sharp colored step edge: dark blue left (x < 80) -> bright yellow right (x >= 80)
        let input = try Self.makeTestPixelBuffer(
            width: 160, height: 120,
            format: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
            fillLuma: { x, _ in x < 80 ? 41 : 210 },
            fillChroma: { x, _ in x < 40 ? (240, 110) : (16, 146) }
        )

        let cflStore = UpscaleLiveTuningStore(UpscaleLiveTuning(rcasStrength: 0.30, debandStrength: 0.0, compareMode: 0))
        let cflScaler = try FSRCNNXPlaneScaler(
            device: device, queue: queue,
            sourceWidth: 160, sourceHeight: 120,
            targetWidth: 320, targetHeight: 240,
            tuningStore: cflStore
        )
        let cflEncoded = try cflScaler.encode(input, picture: pic)
        _ = try cflEncoded.work.commitAndWait()

        // compareMode 2 = full original bilinear bypass
        let bypassStore = UpscaleLiveTuningStore(UpscaleLiveTuning(rcasStrength: 0.0, debandStrength: 0.0, compareMode: 2))
        let bypassScaler = try FSRCNNXPlaneScaler(
            device: device, queue: queue,
            sourceWidth: 160, sourceHeight: 120,
            targetWidth: 320, targetHeight: 240,
            tuningStore: bypassStore
        )
        let bypassEncoded = try bypassScaler.encode(input, picture: pic)
        _ = try bypassEncoded.work.commitAndWait()

        // Zero overshoot/false-color outside 2x2 neighborhood bounds across interior chroma plane
        for y in 4..<116 {
            for x in 4..<156 {
                let (cb, cr) = Self.readChromaSample(cflEncoded.output, x: x, y: y)
                #expect(cb >= 16 && cb <= 240, "CfL Cb overshoot \(cb) at (\(x),\(y))")
                #expect(cr >= 110 && cr <= 146, "CfL Cr overshoot \(cr) at (\(x),\(y))")
            }
        }

        // Verify CfL adapts chroma along the step edge relative to pure bilinear bypass
        var edgeDiffs = 0
        for y in 20..<100 {
            for x in 76..<84 {
                let cfl = Self.readChromaSample(cflEncoded.output, x: x, y: y)
                let bil = Self.readChromaSample(bypassEncoded.output, x: x, y: y)
                if cfl.0 != bil.0 || cfl.1 != bil.1 { edgeDiffs += 1 }
            }
        }
        #expect(edgeDiffs > 0, "CfL should differ from pure bilinear along a sharp colored luma step edge")
    }

    @Test func multiViewTilePolicyDisablesUpscalingDVRAndGatesPostFilters() {
        let twoTile = MultiViewTilePolicy.makeLoadOptions(
            headers: ["User-Agent": "PrismTest"],
            isAudioOnly: false,
            activeSlotCount: 2,
            preferNativeHLS: true
        )
        #expect(twoTile.isLive == true)
        #expect(twoTile.nativeRemoteHLS == true)
        #expect(twoTile.liveEdgeCushionSeconds == 5.0)
        #expect(twoTile.dvrWindowSeconds == 0)
        #expect(twoTile.deinterlaceFieldRate == .frame)
        #expect(twoTile.deinterlaceDecomb == false)
        #expect(twoTile.softwarePathHardwareDecode == true)
        #expect(twoTile.upscalesLowResolutionVideo == false)
        #expect(twoTile.upscalesFullHDVideo == false)
        #expect(twoTile.ewaLanczos == nil)
        #expect(twoTile.sharedOutputRole == .secondary)

        let fourTile = MultiViewTilePolicy.makeLoadOptions(
            headers: [:],
            isAudioOnly: false,
            activeSlotCount: 4,
            preferNativeHLS: false,
            useFastZapFallback: true,
            isHLSSource: true
        )
        #expect(fourTile.liveEdgeCushionSeconds == 4.0)
        #expect(fourTile.liveJoinProfile == .fastZap)
        #expect(fourTile.nativeRemoteHLS == false)
        #expect(fourTile.maxConcurrentSourceRequests == 1)
        #expect(fourTile.liveStartupGraceSeconds == 1.0)

        let defaultTile = MultiViewTilePolicy.makeLoadOptions(
            headers: [:],
            isAudioOnly: false,
            activeSlotCount: 1,
            isHLSSource: false
        )
        #expect(defaultTile.nativeRemoteHLS == false)
        #expect(defaultTile.liveJoinProfile == .fastZap)
        #expect(defaultTile.maxConcurrentSourceRequests == nil)
        #expect(defaultTile.liveStartupGraceSeconds == nil)

        #expect(MultiViewTilePolicy.allowsTilePostFilter(visibleSlotCount: 1, activeSlotCount: 1, hasExplicitCalibration: false) == true)
        #expect(MultiViewTilePolicy.allowsTilePostFilter(visibleSlotCount: 2, activeSlotCount: 1, hasExplicitCalibration: false) == false)
        #expect(MultiViewTilePolicy.allowsTilePostFilter(visibleSlotCount: 1, activeSlotCount: 2, hasExplicitCalibration: false) == false)
        #expect(MultiViewTilePolicy.allowsTilePostFilter(visibleSlotCount: 4, activeSlotCount: 4, hasExplicitCalibration: true) == true)
    }

    @Test func fsrcnnxSplitCompareAndRCASHaloGuardWorkOnStepEdge() throws {
        guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue() else {
            return
        }
        let store = UpscaleLiveTuningStore(UpscaleLiveTuning(rcasStrength: 0.45, debandStrength: 0.0, compareMode: 1, splitFraction: 0.5))
        let scaler = try FSRCNNXPlaneScaler(
            device: device, queue: queue,
            sourceWidth: 160, sourceHeight: 120,
            targetWidth: 320, targetHeight: 240,
            tuningStore: store
        )

        // Vertical diagonal + step edge pattern (16 -> 235)
        let input = try Self.makeTestPixelBuffer(
            width: 160, height: 120,
            format: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
        ) { x, y in
            ((x + y) % 8 < 4) ? 235 : 16
        }
        let picture = FrameUpscaler.PictureRegion(x: 0, y: 0, width: 160, height: 120)

        let splitEncoded = try scaler.encode(input, picture: picture)
        _ = try splitEncoded.work.commitAndWait()

        // Verify left (bilinear original) and right (FSRCNNX+RCAS) differ at symmetric stripe positions
        var diffCount = 0
        for y in 20..<100 {
            for dx in 0..<40 {
                let leftVal = Self.readLumaSample(splitEncoded.output, x: 40 + dx, y: y)
                let rightVal = Self.readLumaSample(splitEncoded.output, x: 200 + dx, y: y)
                // Keep video range bounded — no illegal clipping outside 16...235
                #expect(leftVal >= 16 && leftVal <= 235)
                #expect(rightVal >= 16 && rightVal <= 235)
                if leftVal != rightVal { diffCount += 1 }
            }
        }
        #expect(diffCount > 100, "Split A/B left bilinear and right FSRCNNX+RCAS should visibly differ")
    }

    @Test(.disabled(if: ProcessInfo.processInfo.environment["CI"] != nil, "GPU timing budget is only meaningful on real Apple Silicon"))
    func fsrcnnxAndEWAGPUBenchmark1080pTo4KFits60FPSBudget() throws {
        guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue() else {
            return
        }
        let store = UpscaleLiveTuningStore(UpscaleLiveTuning(rcasStrength: 0.30, debandStrength: 0.20, compareMode: 0))
        let fsrcnnx = try FSRCNNXPlaneScaler(
            device: device, queue: queue,
            sourceWidth: 1920, sourceHeight: 1080,
            targetWidth: 3840, targetHeight: 2160,
            tuningStore: store
        )
        let input1080 = try Self.makeTestPixelBuffer(
            width: 1920, height: 1080,
            format: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
        ) { x, y in
            UInt8(16 + ((x * 3 + y * 5) % 219))
        }
        let pic = FrameUpscaler.PictureRegion(x: 0, y: 0, width: 1920, height: 1080)

        // Warmup
        for _ in 0..<3 {
            let e = try fsrcnnx.encode(input1080, picture: pic)
            _ = try e.work.commitAndWait()
        }
        var times: [Double] = []
        for _ in 0..<12 {
            let e = try fsrcnnx.encode(input1080, picture: pic)
            let ms = try e.work.commitAndWait()
            times.append(ms)
        }
        times.sort()
        let medianMs = times[times.count / 2]
        print(String(format: "[Bench] Fused FSRCNNX 1080p->4K + RCAS + Deband + CfL chroma: median %.2f ms GPU (min %.2f, max %.2f)", medianMs, times.first!, times.last!))
        #expect(medianMs < 7.0, "Fused FSRCNNX 1080p->4K exceeded 7.0 ms/frame GPU budget: \(medianMs) ms")
    }

    @Test func prismRCASFilterResolvesMetallibFromAppResourcesWithoutCrashing() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("prismtv-rcas-test-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: root) }

        let infoPlist = """
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
        <plist version="1.0">
        <dict>
          <key>CFBundleIdentifier</key>
          <string>com.example.mock</string>
          <key>CFBundlePackageType</key>
          <string>APPL</string>
        </dict>
        </plist>
        """

        // Mock app with Contents/Resources/PrismTV_PrismTVCore.bundle/PrismRCAS.metallib (no Info.plist in nested bundle).
        let mockApp = root.appendingPathComponent("Mock.app", isDirectory: true)
        let mockContents = mockApp.appendingPathComponent("Contents", isDirectory: true)
        let mockResourceBundle = mockContents
            .appendingPathComponent("Resources", isDirectory: true)
            .appendingPathComponent("PrismTV_PrismTVCore.bundle", isDirectory: true)
        try fm.createDirectory(at: mockResourceBundle, withIntermediateDirectories: true)
        try Data(infoPlist.utf8).write(to: mockContents.appendingPathComponent("Info.plist"))
        let expectedURL = mockResourceBundle.appendingPathComponent("PrismRCAS.metallib")
        try Data("metallib".utf8).write(to: expectedURL)

        let mockBundle = try #require(Bundle(url: mockApp))
        let resolved = PrismRCASFilter.resolveMetallibURL(mainBundle: mockBundle)
        #expect(resolved?.standardizedFileURL.resolvingSymlinksInPath() == expectedURL.standardizedFileURL.resolvingSymlinksInPath())

        // Empty .app must return nil cleanly without triggering Bundle.module's fatalError.
        let emptyApp = root.appendingPathComponent("Empty.app", isDirectory: true)
        let emptyContents = emptyApp.appendingPathComponent("Contents", isDirectory: true)
        try fm.createDirectory(at: emptyContents.appendingPathComponent("Resources", isDirectory: true), withIntermediateDirectories: true)
        try Data(infoPlist.utf8).write(to: emptyContents.appendingPathComponent("Info.plist"))

        let emptyBundle = try #require(Bundle(url: emptyApp))
        #expect(PrismRCASFilter.resolveMetallibURL(mainBundle: emptyBundle) == nil)
    }
}
