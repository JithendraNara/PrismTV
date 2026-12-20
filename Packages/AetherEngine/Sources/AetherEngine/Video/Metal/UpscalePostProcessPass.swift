#if !targetEnvironment(simulator)
import CoreVideo
import Foundation
import Metal
import os

/// Thread-safe live tuning store shared between `AetherEngine` (writer, main actor) and `FrameUpscaler`
/// (reader, decoder/GPU encoding thread). Zero locks on the main thread beyond an unfair lock copy.
final class UpscaleLiveTuningStore: Sendable {
    private let state: OSAllocatedUnfairLock<UpscaleLiveTuning>

    init(_ initial: UpscaleLiveTuning = .neutral) {
        self.state = OSAllocatedUnfairLock(initialState: initial)
    }

    func get() -> UpscaleLiveTuning {
        state.withLock { $0 }
    }

    func set(_ value: UpscaleLiveTuning) {
        state.withLock { $0 = value }
    }
}

/// Layout matches `FSRCNNXColorParams` in `FSRCNNXShaderSource.swift`.
struct FSRCNNXColorParams {
    var originX: UInt32
    var originY: UInt32
    var srcWidth: UInt32
    var srcHeight: UInt32
    var outWidth: UInt32
    var outHeight: UInt32
    var codeScale: Float
    var maxCode: Float
    var yOffset: Float
    var yRange: Float

    init(
        origin: (Int, Int),
        source: (Int, Int),
        output: (Int, Int),
        tenBit: Bool,
        videoRange: Bool
    ) {
        originX = UInt32(origin.0)
        originY = UInt32(origin.1)
        srcWidth = UInt32(source.0)
        srcHeight = UInt32(source.1)
        outWidth = UInt32(output.0)
        outHeight = UInt32(output.1)
        codeScale = tenBit ? 65535.0 / 64.0 : 255.0
        maxCode = tenBit ? 1023.0 : 255.0
        let s: Float = tenBit ? 4.0 : 1.0
        yOffset = videoRange ? 16.0 * s : 0.0
        yRange = videoRange ? 219.0 * s : maxCode
    }
}

/// Layout matches `FSRCNNXChromaParams` in `FSRCNNXShaderSource.swift`.
struct FSRCNNXChromaParams {
    var originX: UInt32
    var originY: UInt32
    var srcLumaW: UInt32
    var srcLumaH: UInt32
    var outLumaW: UInt32
    var outLumaH: UInt32
    var codeScale: Float
    var maxCode: Float
    var yOffset: Float
    var yRange: Float
    var cOffset: Float
    var cRange: Float
    var cMinCode: Float
    var cMaxCode: Float
    var sitingX: Float
    var sitingY: Float

    init(
        origin: (Int, Int),
        srcLuma: (Int, Int),
        outLuma: (Int, Int),
        tenBit: Bool,
        videoRange: Bool,
        siting: ChromaSiting
    ) {
        originX = UInt32(origin.0)
        originY = UInt32(origin.1)
        srcLumaW = UInt32(srcLuma.0)
        srcLumaH = UInt32(srcLuma.1)
        outLumaW = UInt32(outLuma.0)
        outLumaH = UInt32(outLuma.1)
        codeScale = tenBit ? 65535.0 / 64.0 : 255.0
        maxCode = tenBit ? 1023.0 : 255.0
        let s: Float = tenBit ? 4.0 : 1.0
        yOffset = videoRange ? 16.0 * s : 0.0
        yRange = videoRange ? 219.0 * s : maxCode
        cOffset = 128.0 * s
        cRange = videoRange ? 224.0 * s : maxCode
        cMinCode = videoRange ? 16.0 * s : 0.0
        cMaxCode = videoRange ? 240.0 * s : maxCode
        let offset = siting.chromaOffset
        sitingX = Float(offset.x)
        sitingY = Float(offset.y)
    }
}

/// Layout matches `UpscalePostProcessUniforms` in `FSRCNNXShaderSource.swift`.
struct UpscalePostProcessUniforms {
    var rcasStrength: Float
    var debandStrength: Float
    var compareMode: UInt32
    var splitFraction: Float

    init(_ tuning: UpscaleLiveTuning) {
        rcasStrength = min(max(tuning.rcasStrength, 0), 1)
        debandStrength = min(max(tuning.debandStrength, 0), 1)
        compareMode = UInt32(min(max(tuning.compareMode, 0), 2))
        splitFraction = min(max(tuning.splitFraction, 0.06), 0.94)
    }
}

/// Compiled fused dual-output `FSRCNNX_x2_8-0-4-1`, `aggregate`, `finalize`, `upscaleLumaPostProcess`,
/// and `chromaCfL` Metal pipelines, cached once per process and device.
@available(tvOS 26, iOS 26, macOS 26, visionOS 26, *)
final class FSRCNNXKernels: @unchecked Sendable {
    let feature12: MTLComputePipelineState
    let map1_12: MTLComputePipelineState
    let map2_12: MTLComputePipelineState
    let map3_12: MTLComputePipelineState
    let map4_12: MTLComputePipelineState
    let res12: MTLComputePipelineState
    let subConv1: MTLComputePipelineState
    let aggregate: MTLComputePipelineState
    let finalize: MTLComputePipelineState
    let postProcess: MTLComputePipelineState
    let chromaCfLCoeff: MTLComputePipelineState
    let chromaCfL: MTLComputePipelineState

    private static let cache = MetalPipelineCache<FSRCNNXKernels>()

    private init(device: MTLDevice) throws {
        let library = try device.makeLibrary(source: FSRCNNXShaderSource.source, options: nil)
        func make(_ name: String) throws -> MTLComputePipelineState {
            guard let fn = library.makeFunction(name: name) else {
                throw NSError(
                    domain: "AetherEngine.FSRCNNX",
                    code: 1,
                    userInfo: [NSLocalizedDescriptionKey: "Missing Metal kernel \(name)"]
                )
            }
            return try device.makeComputePipelineState(function: fn)
        }
        feature12 = try make("fsrcnnxFeature12")
        map1_12 = try make("fsrcnnxMap1_12")
        map2_12 = try make("fsrcnnxMap2_12")
        map3_12 = try make("fsrcnnxMap3_12")
        map4_12 = try make("fsrcnnxMap4_12")
        res12 = try make("fsrcnnxRes12")
        subConv1 = try make("fsrcnnxSubConv1")
        aggregate = try make("fsrcnnxAggregate")
        finalize = try make("fsrcnnxFinalize")
        postProcess = try make("upscaleLumaPostProcess")
        chromaCfLCoeff = try make("fsrcnnxChromaCfLCoeff")
        chromaCfL = try make("fsrcnnxChromaCfL")
    }

    static func shared(for device: MTLDevice) throws -> FSRCNNXKernels {
        try cache.resolve(device: device) { try FSRCNNXKernels(device: device) }
    }

    static func dispatch(
        _ encoder: MTLComputeCommandEncoder,
        _ pipeline: MTLComputePipelineState,
        textures: [MTLTexture],
        grid: (width: Int, height: Int),
        io: MetalFrameIO
    ) {
        encoder.setComputePipelineState(pipeline)
        for (i, tex) in textures.enumerated() {
            encoder.setTexture(tex, index: i)
        }
        let w = max(1, min(pipeline.threadExecutionWidth, grid.width))
        let h = max(1, min(16, pipeline.maxTotalThreadsPerThreadgroup / w))
        io.dispatch(encoder, grid: grid, threadgroup: MTLSize(width: w, height: h, depth: 1))
    }
}

/// Optional fused Metal luma post-processor (RCAS + Deband + Split A/B) usable by `EWAPlaneScaler`,
/// `LanczosPlaneScaler`, and non-2x `FSRCNNXPlaneScaler` outputs. Zero allocation and zero pass cost
/// when `tuning.needsPostPass == false`.
@available(tvOS 26, iOS 26, macOS 26, visionOS 26, *)
final class UpscaleLumaPostProcessor {
    private let device: MTLDevice
    private let io: MetalFrameIO
    private var kernels: FSRCNNXKernels?
    private var scratchLuma: MTLTexture?
    private var scratchFormat: MTLPixelFormat?
    private var scratchSize: (Int, Int) = (0, 0)

    init(device: MTLDevice, io: MetalFrameIO) {
        self.device = device
        self.io = io
    }

    func encodeIfNeeded(
        commandBuffer: MTLCommandBuffer,
        tuning: UpscaleLiveTuning,
        origLuma: MTLTexture,
        outLuma: MTLTexture,
        picture: FrameUpscaler.PictureRegion,
        targetSize: (Int, Int),
        tenBit: Bool,
        videoRange: Bool
    ) {
        guard tuning.needsPostPass else { return }
        if kernels == nil {
            kernels = try? FSRCNNXKernels.shared(for: device)
        }
        guard let kernels else { return }
        let pixelFormat: MTLPixelFormat = tenBit ? .r16Unorm : .r8Unorm
        guard let scratch = ensureScratch(format: pixelFormat, width: targetSize.0, height: targetSize.1) else {
            return
        }
        guard let blit = commandBuffer.makeBlitCommandEncoder() else { return }
        blit.copy(
            from: outLuma,
            sourceSlice: 0,
            sourceLevel: 0,
            sourceOrigin: MTLOrigin(x: 0, y: 0, z: 0),
            sourceSize: MTLSize(width: targetSize.0, height: targetSize.1, depth: 1),
            to: scratch,
            destinationSlice: 0,
            destinationLevel: 0,
            destinationOrigin: MTLOrigin(x: 0, y: 0, z: 0)
        )
        blit.endEncoding()

        guard let enc = commandBuffer.makeComputeCommandEncoder() else { return }
        var color = FSRCNNXColorParams(
            origin: (picture.x, picture.y),
            source: (picture.width, picture.height),
            output: targetSize,
            tenBit: tenBit,
            videoRange: videoRange
        )
        var uniforms = UpscalePostProcessUniforms(tuning)
        enc.setBytes(&color, length: MemoryLayout<FSRCNNXColorParams>.size, index: 0)
        enc.setBytes(&uniforms, length: MemoryLayout<UpscalePostProcessUniforms>.size, index: 1)
        FSRCNNXKernels.dispatch(
            enc,
            kernels.postProcess,
            textures: [scratch, origLuma, outLuma],
            grid: (width: targetSize.0, height: targetSize.1),
            io: io
        )
        enc.endEncoding()
    }

    private func ensureScratch(format: MTLPixelFormat, width: Int, height: Int) -> MTLTexture? {
        if let existing = scratchLuma, scratchFormat == format, scratchSize == (width, height) {
            return existing
        }
        let desc = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: format,
            width: width,
            height: height,
            mipmapped: false
        )
        desc.usage = [.shaderRead, .shaderWrite]
        desc.storageMode = .private
        guard let tex = device.makeTexture(descriptor: desc) else { return nil }
        scratchLuma = tex
        scratchFormat = format
        scratchSize = (width, height)
        return tex
    }
}
#endif
