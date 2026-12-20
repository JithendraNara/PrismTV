import CoreImage
import Foundation

/// CoreImage filter backed by compiled Metal AMD FidelityFX RCAS (`PrismRCAS.metallib`).
/// Used only when `FrameUpscaler` is inactive (native 4K streams or native remote HLS fallback).
public final class PrismRCASFilter: CIFilter {
    @objc public dynamic var inputImage: CIImage?
    @objc public dynamic var inputSharpness: NSNumber = 0.0

    private static let cachedKernel: CIKernel? = {
        guard let url = Bundle.module.url(forResource: "PrismRCAS", withExtension: "metallib"),
              let data = try? Data(contentsOf: url)
        else {
            return nil
        }
        return try? CIKernel(functionName: "prismRCAS", fromMetalLibraryData: data)
    }()

    public static var isAvailable: Bool { cachedKernel != nil }

    public override init() {
        super.init()
    }

    public required init?(coder: NSCoder) {
        super.init(coder: coder)
    }

    public convenience init(sharpness: Double) {
        self.init()
        self.inputSharpness = NSNumber(value: min(max(sharpness, 0.0), 1.0))
    }

    public override var outputImage: CIImage? {
        guard let input = inputImage else { return nil }
        let strength = Float(min(max(inputSharpness.doubleValue, 0.0), 1.0))
        guard strength > 0.005, let kernel = Self.cachedKernel else { return input }
        return kernel.apply(
            extent: input.extent,
            roiCallback: { _, rect in rect.insetBy(dx: -1, dy: -1) },
            arguments: [input, strength]
        )
    }
}
