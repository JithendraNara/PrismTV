import CoreImage
import Foundation

/// CoreImage filter backed by compiled Metal AMD FidelityFX RCAS (`PrismRCAS.metallib`).
/// Used only when `FrameUpscaler` is inactive (native 4K streams or native remote HLS fallback).
public final class PrismRCASFilter: CIFilter {
    @objc public dynamic var inputImage: CIImage?
    @objc public dynamic var inputSharpness: NSNumber = 0.0

    private static let cachedKernel: CIKernel? = {
        guard let url = resolveMetallibURL(),
              let data = try? Data(contentsOf: url)
        else {
            return nil
        }
        return try? CIKernel(functionName: "prismRCAS", fromMetalLibraryData: data)
    }()

    /// Resolves `PrismRCAS.metallib` safely across `.app` bundles (where `Contents/Resources/`
    /// holds SwiftPM resource bundles even when classic `llbuild`'s `Bundle.module` only probes
    /// the `.app` root and build runner path) as well as `swift test` and CLI invocations.
    public static func resolveMetallibURL(
        mainBundle: Bundle = .main,
        resourceBundleName: String = "PrismTV_PrismTVCore"
    ) -> URL? {
        func findInBundleDir(_ bundleURL: URL) -> URL? {
            if let url = Bundle(url: bundleURL)?.url(forResource: "PrismRCAS", withExtension: "metallib") {
                return url
            }
            let direct = bundleURL.appendingPathComponent("PrismRCAS.metallib")
            return FileManager.default.fileExists(atPath: direct.path) ? direct : nil
        }

        if let resourcesURL = mainBundle.resourceURL {
            let nested = resourcesURL.appendingPathComponent("\(resourceBundleName).bundle", isDirectory: true)
            if let url = findInBundleDir(nested) {
                return url
            }
        }

        if let direct = mainBundle.url(forResource: "PrismRCAS", withExtension: "metallib") {
            return direct
        }

        let rootNested = mainBundle.bundleURL.appendingPathComponent("\(resourceBundleName).bundle", isDirectory: true)
        if let url = findInBundleDir(rootNested) {
            return url
        }

        if mainBundle.bundleURL.pathExtension.lowercased() != "app" {
            return Bundle.module.url(forResource: "PrismRCAS", withExtension: "metallib")
        }

        return nil
    }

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
