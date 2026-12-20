import Foundation

/// Value-typed snapshot of a physical macOS display for External Display Cinema routing.
public struct DisplayScreenInfo: Identifiable, Hashable, Sendable {
    public let id: UInt32
    public let name: String
    public let pixelWidth: Int
    public let pixelHeight: Int
    public let isMainWindowDisplay: Bool

    public init(
        id: UInt32,
        name: String,
        pixelWidth: Int,
        pixelHeight: Int,
        isMainWindowDisplay: Bool
    ) {
        self.id = id
        self.name = name
        self.pixelWidth = pixelWidth
        self.pixelHeight = pixelHeight
        self.isMainWindowDisplay = isMainWindowDisplay
    }

    public var resolutionLabel: String {
        guard pixelWidth > 0, pixelHeight > 0 else { return "" }
        return "\(pixelWidth)×\(pixelHeight)"
    }

    public static func externalDisplays(from screens: [DisplayScreenInfo]) -> [DisplayScreenInfo] {
        screens.filter { !$0.isMainWindowDisplay }
    }
}
