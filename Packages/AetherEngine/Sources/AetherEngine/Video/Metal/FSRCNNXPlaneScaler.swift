#if !targetEnvironment(simulator)
import CoreVideo
import Foundation
import Metal

/// Native Y-plane neural 2x super-resolution (`FSRCNNX_x2_8-0-4-1`, LGPL-3.0-or-later) with fused
/// dual-output convolution pairs (7 dispatches vs 13), fused AMD FidelityFX RCAS + anti-banding deband,
/// neural-guided local 3x3 linear-regression Chroma-from-Luma (`CfL`) with 2x2 anti-ringing clamp,
/// and pixel-accurate Split A/B compare against hardware bilinear original. Zero RGB round-trip.
@available(tvOS 26, iOS 26, macOS 26, visionOS 26, *)
final class FSRCNNXPlaneScaler {
    struct Failure: GPUStageFailure, CustomStringConvertible {
        let description: String
        let underlying: Error?
        init(_ description: String, underlying: Error? = nil) {
            self.description = description
            self.underlying = underlying
        }
    }

    let sourceWidth: Int
    let sourceHeight: Int
    let targetWidth: Int
    let targetHeight: Int
    var isExact2x: Bool { targetWidth == sourceWidth * 2 && targetHeight == sourceHeight * 2 }

    private let device: MTLDevice
    private let queue: MTLCommandQueue
    private let io: MetalFrameIO
    private let kernels: FSRCNNXKernels
    private let lanczosKernels: LanczosKernels?
    private let luma2xRows: MTLBuffer?
    private let luma2xColumns: MTLBuffer?
    private let postProcessor: UpscaleLumaPostProcessor?
    private let tuningStore: UpscaleLiveTuningStore?

    // Six reusable private rgba16Float textures at source resolution (ping-ponged across all 7 fused conv passes).
    private let feature1: MTLTexture
    private let feature2: MTLTexture
    private let ping1: MTLTexture
    private let ping2: MTLTexture
    private let pong1: MTLTexture
    private let pong2: MTLTexture
    private let cflCoeff: MTLTexture
    private var luma2xTexture: MTLTexture?
    private var luma2xFormat: MTLPixelFormat?
    private var outputPools: [OSType: CVPixelBufferPool] = [:]

    static let supportedFormats = FrameChain.supportedFormats

    init(
        device: MTLDevice,
        queue: MTLCommandQueue,
        sourceWidth: Int,
        sourceHeight: Int,
        targetWidth: Int,
        targetHeight: Int,
        io: MetalFrameIO? = nil,
        tuningStore: UpscaleLiveTuningStore? = nil
    ) throws {
        guard targetWidth % 2 == 0, targetHeight % 2 == 0 else {
            throw Failure("odd target size \(targetWidth)x\(targetHeight)")
        }
        guard sourceWidth > 0, sourceHeight > 0, targetWidth >= sourceWidth, targetHeight >= sourceHeight else {
            throw Failure("FSRCNNX \(sourceWidth)x\(sourceHeight) -> \(targetWidth)x\(targetHeight) is not an upscale")
        }
        guard let io = io ?? MetalFrameIO(device: device) else {
            throw Failure("no Metal texture cache")
        }
        self.device = device
        self.queue = queue
        self.io = io
        self.tuningStore = tuningStore
        self.sourceWidth = sourceWidth
        self.sourceHeight = sourceHeight
        self.targetWidth = targetWidth
        self.targetHeight = targetHeight

        do {
            kernels = try FSRCNNXKernels.shared(for: device)
        } catch {
            throw Failure("FSRCNNX kernels not built", underlying: error)
        }

        func makeFeature() throws -> MTLTexture {
            let desc = MTLTextureDescriptor.texture2DDescriptor(
                pixelFormat: .rgba16Float,
                width: sourceWidth,
                height: sourceHeight,
                mipmapped: false
            )
            desc.usage = [.shaderRead, .shaderWrite]
            desc.storageMode = .private
            guard let tex = device.makeTexture(descriptor: desc) else {
                throw Failure("feature texture \(sourceWidth)x\(sourceHeight) not allocated")
            }
            return tex
        }

        feature1 = try makeFeature()
        feature2 = try makeFeature()
        ping1 = try makeFeature()
        ping2 = try makeFeature()
        pong1 = try makeFeature()
        pong2 = try makeFeature()

        let coeffDesc = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .rg16Float,
            width: (sourceWidth + 1) / 2,
            height: (sourceHeight + 1) / 2,
            mipmapped: false
        )
        coeffDesc.usage = [.shaderRead, .shaderWrite]
        coeffDesc.storageMode = .private
        guard let coeffTex = device.makeTexture(descriptor: coeffDesc) else {
            throw Failure("CfL coeff texture \((sourceWidth + 1) / 2)x\((sourceHeight + 1) / 2) not allocated")
        }
        cflCoeff = coeffTex

        let exact2x = (targetWidth == sourceWidth * 2 && targetHeight == sourceHeight * 2)
        if !exact2x {
            let lk: LanczosKernels
            do {
                lk = try LanczosKernels.shared(for: device)
            } catch {
                throw Failure("Lanczos luma kernels not built", underlying: error)
            }
            guard targetWidth >= sourceWidth * 2, targetHeight >= sourceHeight * 2,
                  let lx = LanczosTaps(inputCount: sourceWidth * 2, outputCount: targetWidth),
                  let ly = LanczosTaps(inputCount: sourceHeight * 2, outputCount: targetHeight),
                  LanczosPlaneScaler.fitsTile(ly, height: lk.luma.layout.tileHeight),
                  LanczosPlaneScaler.neighboursStepByOne(lx)
            else {
                throw Failure("non-2x FSRCNNX target \(targetWidth)x\(targetHeight) cannot chain Lanczos from \(sourceWidth * 2)x\(sourceHeight * 2)")
            }
            lanczosKernels = lk
            luma2xRows = try Self.makeTapBuffer(device, lx)
            luma2xColumns = try Self.makeTapBuffer(device, ly)
            postProcessor = UpscaleLumaPostProcessor(device: device, io: io)
        } else {
            lanczosKernels = nil
            luma2xRows = nil
            luma2xColumns = nil
            postProcessor = nil
        }
    }

    func encode(_ input: CVPixelBuffer, picture: FrameUpscaler.PictureRegion) throws
        -> (output: CVPixelBuffer, work: EncodedGPUWork)
    {
        io.flush()
        let format = CVPixelBufferGetPixelFormatType(input)
        guard Self.supportedFormats.contains(format) else {
            throw Failure("pixel format \(format) not supported")
        }
        guard picture.width == sourceWidth, picture.height == sourceHeight else {
            throw Failure("picture \(picture.width)x\(picture.height) is not the scaler's \(sourceWidth)x\(sourceHeight)")
        }
        let tenBit = format == kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange
            || format == kCVPixelFormatType_420YpCbCr10BiPlanarFullRange
        let videoRange = format == kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
            || format == kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange
        let siting = ChromaSiting.of(input)

        let output = try makeOutput(format: format)
        let lease = io.lease()
        let iy = try io.requireTexture(input, plane: 0, format: tenBit ? .r16Unorm : .r8Unorm, in: lease) { Failure($0) }
        let ic = try io.requireTexture(input, plane: 1, format: tenBit ? .rg16Unorm : .rg8Unorm, in: lease) { Failure($0) }
        let oy = try io.requireTexture(output, plane: 0, format: tenBit ? .r16Unorm : .r8Unorm, in: lease) { Failure($0) }
        let oc = try io.requireTexture(output, plane: 1, format: tenBit ? .rg16Unorm : .rg8Unorm, in: lease) { Failure($0) }

        let tuning = tuningStore?.get() ?? .neutral
        var color = FSRCNNXColorParams(
            origin: (picture.x, picture.y),
            source: (picture.width, picture.height),
            output: (targetWidth, targetHeight),
            tenBit: tenBit,
            videoRange: videoRange
        )
        var chromaParams = FSRCNNXChromaParams(
            origin: (picture.x, picture.y),
            srcLuma: (picture.width, picture.height),
            outLuma: (targetWidth, targetHeight),
            tenBit: tenBit,
            videoRange: videoRange,
            siting: siting
        )
        var postUniforms = UpscalePostProcessUniforms(tuning)
        let codeScale: Float = tenBit ? 65535.0 / 64.0 : 255.0
        let maxCode: Float = tenBit ? 1023.0 : 255.0

        guard let cb = queue.makeCommandBuffer(), let enc = cb.makeComputeCommandEncoder() else {
            throw Failure("no command buffer")
        }

        let srcGrid = (width: sourceWidth, height: sourceHeight)
        enc.setBytes(&color, length: MemoryLayout<FSRCNNXColorParams>.size, index: 0)
        // Skip all 7 fused neural convolution passes when viewing full original baseline (Compare = Original).
        if tuning.compareMode != 2 {
            FSRCNNXKernels.dispatch(enc, kernels.feature12, textures: [iy, feature1, feature2], grid: srcGrid, io: io)
            FSRCNNXKernels.dispatch(enc, kernels.map1_12, textures: [feature1, feature2, ping1, ping2], grid: srcGrid, io: io)
            FSRCNNXKernels.dispatch(enc, kernels.map2_12, textures: [ping1, ping2, pong1, pong2], grid: srcGrid, io: io)
            FSRCNNXKernels.dispatch(enc, kernels.map3_12, textures: [pong1, pong2, ping1, ping2], grid: srcGrid, io: io)
            FSRCNNXKernels.dispatch(enc, kernels.map4_12, textures: [ping1, ping2, pong1, pong2], grid: srcGrid, io: io)
            FSRCNNXKernels.dispatch(enc, kernels.res12, textures: [pong1, pong2, feature1, feature2, ping1, ping2], grid: srcGrid, io: io)
            FSRCNNXKernels.dispatch(enc, kernels.subConv1, textures: [ping1, ping2, pong1], grid: srcGrid, io: io)
        }

        let chromaGrid = (width: targetWidth / 2, height: targetHeight / 2)
        let cflCoeffGrid = (width: (sourceWidth + 1) / 2, height: (sourceHeight + 1) / 2)
        if isExact2x {
            enc.setBytes(&color, length: MemoryLayout<FSRCNNXColorParams>.size, index: 0)
            enc.setBytes(&postUniforms, length: MemoryLayout<UpscalePostProcessUniforms>.size, index: 1)
            FSRCNNXKernels.dispatch(
                enc,
                kernels.finalize,
                textures: [pong1, iy, oy],
                grid: srcGrid,
                io: io
            )
            // 2-pass hardware-bilinear CfL reads completed reconstructed high-res luma (oy) in the same encoder.
            enc.setBytes(&chromaParams, length: MemoryLayout<FSRCNNXChromaParams>.size, index: 0)
            enc.setBytes(&postUniforms, length: MemoryLayout<UpscalePostProcessUniforms>.size, index: 1)
            if tuning.compareMode != 2 {
                FSRCNNXKernels.dispatch(
                    enc,
                    kernels.chromaCfLCoeff,
                    textures: [iy, ic, cflCoeff],
                    grid: cflCoeffGrid,
                    io: io
                )
            }
            FSRCNNXKernels.dispatch(
                enc,
                kernels.chromaCfL,
                textures: [iy, ic, oy, cflCoeff, oc],
                grid: chromaGrid,
                io: io
            )
            enc.endEncoding()
        } else {
            let lumaFormat: MTLPixelFormat = tenBit ? .r16Unorm : .r8Unorm
            let luma2x = try ensureLuma2xTexture(format: lumaFormat)
            var color2x = FSRCNNXColorParams(
                origin: (picture.x, picture.y),
                source: (picture.width, picture.height),
                output: (sourceWidth * 2, sourceHeight * 2),
                tenBit: tenBit,
                videoRange: videoRange
            )
            enc.setBytes(&color2x, length: MemoryLayout<FSRCNNXColorParams>.size, index: 0)
            FSRCNNXKernels.dispatch(
                enc,
                kernels.aggregate,
                textures: [pong1, luma2x],
                grid: (width: sourceWidth * 2, height: sourceHeight * 2),
                io: io
            )
            let oyPaired = try io.requireTexture(
                output,
                plane: 0,
                format: tenBit ? .rg16Unorm : .rg8Unorm,
                width: targetWidth / 2,
                in: lease
            ) { Failure($0) }
            if let lanczosKernels, let luma2xRows, let luma2xColumns {
                var lumaRegion = LanczosRegion(
                    originX: 0,
                    originY: 0,
                    width: UInt32(sourceWidth * 2),
                    height: UInt32(sourceHeight * 2),
                    codeScale: codeScale,
                    maxCode: maxCode,
                    rowsHeight: UInt32(sourceHeight * 2),
                    outWidth: UInt32(targetWidth),
                    outHeight: UInt32(targetHeight)
                )
                encodeLanczosPlane(
                    enc,
                    lanczosKernels.luma,
                    rows: luma2xRows,
                    columns: luma2xColumns,
                    region: &lumaRegion,
                    from: luma2x,
                    to: oyPaired
                )
            }
            enc.endEncoding()
            postProcessor?.encodeIfNeeded(
                commandBuffer: cb,
                tuning: tuning,
                origLuma: iy,
                outLuma: oy,
                picture: picture,
                targetSize: (targetWidth, targetHeight),
                tenBit: tenBit,
                videoRange: videoRange
            )
            // Dispatch 2-pass CfL chroma after the final luma post-pass completes so chroma snaps to final luma edges.
            if let chromaEnc = cb.makeComputeCommandEncoder() {
                chromaEnc.setBytes(&chromaParams, length: MemoryLayout<FSRCNNXChromaParams>.size, index: 0)
                chromaEnc.setBytes(&postUniforms, length: MemoryLayout<UpscalePostProcessUniforms>.size, index: 1)
                if tuning.compareMode != 2 {
                    FSRCNNXKernels.dispatch(
                        chromaEnc,
                        kernels.chromaCfLCoeff,
                        textures: [iy, ic, cflCoeff],
                        grid: cflCoeffGrid,
                        io: io
                    )
                }
                FSRCNNXKernels.dispatch(
                    chromaEnc,
                    kernels.chromaCfL,
                    textures: [iy, ic, oy, cflCoeff, oc],
                    grid: chromaGrid,
                    io: io
                )
                chromaEnc.endEncoding()
            }
        }

        return (output, EncodedGPUWork(commandBuffer: cb, textures: lease) { status, error in
            Failure("command buffer \(status.rawValue): \(error.map { "\($0)" } ?? "no error")", underlying: error)
        })
    }

    private func encodeLanczosPlane(
        _ encoder: MTLComputeCommandEncoder,
        _ kernel: LanczosKernels.Kernel,
        rows: MTLBuffer,
        columns: MTLBuffer,
        region: inout LanczosRegion,
        from source: MTLTexture,
        to destination: MTLTexture
    ) {
        encoder.setComputePipelineState(kernel.pipeline)
        encoder.setTexture(source, index: 0)
        encoder.setTexture(destination, index: 1)
        encoder.setBuffer(rows, offset: 0, index: 0)
        encoder.setBuffer(columns, offset: 0, index: 1)
        encoder.setBytes(&region, length: MemoryLayout<LanczosRegion>.size, index: 2)
        let tileWidth = kernel.layout.columns
        let tileHeight = kernel.layout.tileHeight
        encoder.dispatchThreadgroups(
            MTLSize(
                width: (Int(region.outWidth) + tileWidth - 1) / tileWidth,
                height: (Int(region.outHeight) + tileHeight - 1) / tileHeight,
                depth: 1
            ),
            threadsPerThreadgroup: kernel.layout.threads
        )
    }

    private func ensureLuma2xTexture(format: MTLPixelFormat) throws -> MTLTexture {
        if let existing = luma2xTexture, luma2xFormat == format { return existing }
        let desc = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: format,
            width: sourceWidth * 2,
            height: sourceHeight * 2,
            mipmapped: false
        )
        desc.usage = [.shaderRead, .shaderWrite]
        desc.storageMode = .private
        guard let tex = device.makeTexture(descriptor: desc) else {
            throw Failure("luma2x texture \(sourceWidth * 2)x\(sourceHeight * 2) not allocated")
        }
        luma2xTexture = tex
        luma2xFormat = format
        return tex
    }

    private func makeOutput(format: OSType) throws -> CVPixelBuffer {
        try MetalFrameIO.makePooledOutput(
            pools: &outputPools,
            width: targetWidth,
            height: targetHeight,
            format: format
        ) { Failure($0) }
    }

    private static func makeTapBuffer(_ device: MTLDevice, _ taps: LanczosTaps) throws -> MTLBuffer {
        guard let buffer = taps.table.withUnsafeBytes({
            device.makeBuffer(bytes: $0.baseAddress!, length: $0.count, options: .storageModeShared)
        }) else {
            throw Failure("tap buffer not allocated")
        }
        return buffer
    }
}
#endif
