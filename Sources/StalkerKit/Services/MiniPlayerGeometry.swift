import CoreGraphics
import Foundation

public enum MiniPlayerCorner: String, CaseIterable, Codable, Sendable {
    case topLeading
    case topTrailing
    case bottomLeading
    case bottomTrailing

    public var isLeading: Bool {
        self == .topLeading || self == .bottomLeading
    }

    public var isTop: Bool {
        self == .topLeading || self == .topTrailing
    }

    /// Corner pointing inward toward the center of the window/screen — the most natural resize grip.
    public var inwardResizeCorner: MiniPlayerCorner {
        switch self {
        case .topLeading: .bottomTrailing
        case .topTrailing: .bottomLeading
        case .bottomLeading: .topTrailing
        case .bottomTrailing: .topLeading
        }
    }

    public var resizeHandle: MiniPlayerResizeHandle {
        switch self {
        case .topLeading: .topLeading
        case .topTrailing: .topTrailing
        case .bottomLeading: .bottomLeading
        case .bottomTrailing: .bottomTrailing
        }
    }
}

public enum MiniPlayerPlacement: Equatable, Codable, Sendable {
    case corner(MiniPlayerCorner)
    /// Normalized position (0...1) across the movable span inside bounds,
    /// where `normalizedX = 0` is leading edge and `normalizedY = 0` is top edge.
    case free(normalizedX: CGFloat, normalizedY: CGFloat)
}

public enum MiniPlayerResizeHandle: String, CaseIterable, Sendable {
    case topLeading
    case topTrailing
    case bottomLeading
    case bottomTrailing

    public var isLeading: Bool {
        self == .topLeading || self == .bottomLeading
    }

    public var isTop: Bool {
        self == .topLeading || self == .topTrailing
    }

    public var corner: MiniPlayerCorner {
        switch self {
        case .topLeading: .topLeading
        case .topTrailing: .topTrailing
        case .bottomLeading: .bottomLeading
        case .bottomTrailing: .bottomTrailing
        }
    }

    /// The opposite corner that remains pinned while dragging this handle.
    public var oppositeCorner: MiniPlayerCorner {
        corner.inwardResizeCorner
    }
}

/// Pure, coordinate-space-aware layout and physics math shared by the in-window Mini-Player Dock
/// (`flippedY: true`, SwiftUI top-left origin) and Borderless Floating PiP (`flippedY: false`, AppKit bottom-left origin).
public struct MiniPlayerGeometry: Sendable {
    public static func clampedAspectRatio(_ ratio: CGFloat) -> CGFloat {
        guard ratio.isFinite, ratio > 0 else { return 16.0 / 9.0 }
        return min(max(ratio, 1.15), 2.45)
    }

    public static func size(forWidth width: CGFloat, aspectRatio: CGFloat) -> CGSize {
        let ratio = clampedAspectRatio(aspectRatio)
        let w = max(1, width.rounded())
        let h = max(1, (w / ratio).rounded())
        return CGSize(width: w, height: h)
    }

    public static func maxAllowedWidth(
        in containerSize: CGSize,
        aspectRatio: CGFloat,
        minWidth: CGFloat,
        maxWidth: CGFloat,
        maxWidthFraction: CGFloat = 0.56,
        maxHeightFraction: CGFloat = 0.54,
        margin: CGFloat = 16
    ) -> CGFloat {
        let ratio = clampedAspectRatio(aspectRatio)
        let usableW = max(120, containerSize.width - 2 * margin)
        let usableH = max(80, containerSize.height - 2 * margin)
        let widthCap = min(maxWidth, usableW, containerSize.width * maxWidthFraction)
        let heightCapWidth = min(usableH, containerSize.height * maxHeightFraction) * ratio
        let cap = min(widthCap, heightCapWidth)
        let floorWidth = min(minWidth, usableW, usableH * ratio)
        return max(floorWidth, cap).rounded(.down)
    }

    public static func clampedWidth(
        _ width: CGFloat,
        in containerSize: CGSize,
        aspectRatio: CGFloat,
        minWidth: CGFloat,
        maxWidth: CGFloat,
        maxWidthFraction: CGFloat = 0.56,
        maxHeightFraction: CGFloat = 0.54,
        margin: CGFloat = 16
    ) -> CGFloat {
        let maxW = maxAllowedWidth(
            in: containerSize,
            aspectRatio: aspectRatio,
            minWidth: minWidth,
            maxWidth: maxWidth,
            maxWidthFraction: maxWidthFraction,
            maxHeightFraction: maxHeightFraction,
            margin: margin
        )
        let floorW = min(minWidth, maxW)
        let safeW = width.isFinite ? width : floorW
        return min(max(safeW, floorW), maxW).rounded()
    }

    public static func clampOrigin(
        _ origin: CGPoint,
        itemSize: CGSize,
        in bounds: CGRect,
        margin: CGFloat
    ) -> CGPoint {
        let minX = bounds.minX + margin
        let maxX = max(minX, bounds.maxX - itemSize.width - margin)
        let minY = bounds.minY + margin
        let maxY = max(minY, bounds.maxY - itemSize.height - margin)
        return CGPoint(
            x: min(max(origin.x, minX), maxX),
            y: min(max(origin.y, minY), maxY)
        )
    }

    public static func cornerOrigin(
        for corner: MiniPlayerCorner,
        itemSize: CGSize,
        in bounds: CGRect,
        margin: CGFloat,
        flippedY: Bool
    ) -> CGPoint {
        let x = corner.isLeading
            ? bounds.minX + margin
            : bounds.maxX - itemSize.width - margin
        let y: CGFloat
        if flippedY {
            y = corner.isTop
                ? bounds.minY + margin
                : bounds.maxY - itemSize.height - margin
        } else {
            y = corner.isTop
                ? bounds.maxY - itemSize.height - margin
                : bounds.minY + margin
        }
        return clampOrigin(CGPoint(x: x, y: y), itemSize: itemSize, in: bounds, margin: margin)
    }

    public static func origin(
        for placement: MiniPlayerPlacement,
        itemSize: CGSize,
        in bounds: CGRect,
        margin: CGFloat,
        flippedY: Bool
    ) -> CGPoint {
        switch placement {
        case .corner(let corner):
            return cornerOrigin(for: corner, itemSize: itemSize, in: bounds, margin: margin, flippedY: flippedY)
        case .free(let normalizedX, let normalizedY):
            let minX = bounds.minX + margin
            let maxX = max(minX, bounds.maxX - itemSize.width - margin)
            let minY = bounds.minY + margin
            let maxY = max(minY, bounds.maxY - itemSize.height - margin)
            let nx = min(max(normalizedX.isFinite ? normalizedX : 1, 0), 1)
            let ny = min(max(normalizedY.isFinite ? normalizedY : 1, 0), 1)
            let x = minX + nx * (maxX - minX)
            let y = flippedY
                ? (minY + ny * (maxY - minY))
                : (maxY - ny * (maxY - minY))
            return CGPoint(x: x, y: y)
        }
    }

    public static func normalizedFreePlacement(
        for origin: CGPoint,
        itemSize: CGSize,
        in bounds: CGRect,
        margin: CGFloat,
        flippedY: Bool
    ) -> MiniPlayerPlacement {
        let clamped = clampOrigin(origin, itemSize: itemSize, in: bounds, margin: margin)
        let minX = bounds.minX + margin
        let maxX = max(minX, bounds.maxX - itemSize.width - margin)
        let minY = bounds.minY + margin
        let maxY = max(minY, bounds.maxY - itemSize.height - margin)
        let spanX = maxX - minX
        let spanY = maxY - minY
        let nx: CGFloat = spanX > 0.5 ? (clamped.x - minX) / spanX : 1
        let ny: CGFloat
        if spanY > 0.5 {
            ny = flippedY
                ? (clamped.y - minY) / spanY
                : (maxY - clamped.y) / spanY
        } else {
            ny = 1
        }
        return .free(
            normalizedX: min(max(nx, 0), 1),
            normalizedY: min(max(ny, 0), 1)
        )
    }

    public static func nearestCorner(
        for origin: CGPoint,
        itemSize: CGSize,
        in bounds: CGRect,
        margin: CGFloat,
        flippedY: Bool
    ) -> MiniPlayerCorner {
        MiniPlayerCorner.allCases.min { lhs, rhs in
            let lo = cornerOrigin(for: lhs, itemSize: itemSize, in: bounds, margin: margin, flippedY: flippedY)
            let ro = cornerOrigin(for: rhs, itemSize: itemSize, in: bounds, margin: margin, flippedY: flippedY)
            return hypot(lo.x - origin.x, lo.y - origin.y) < hypot(ro.x - origin.x, ro.y - origin.y)
        } ?? .bottomTrailing
    }

    public static func placementAfterDrag(
        droppedOrigin: CGPoint,
        velocity: CGSize = .zero,
        itemSize: CGSize,
        in bounds: CGRect,
        margin: CGFloat,
        flippedY: Bool,
        freePlacementHeld: Bool
    ) -> MiniPlayerPlacement {
        if freePlacementHeld {
            return normalizedFreePlacement(
                for: droppedOrigin,
                itemSize: itemSize,
                in: bounds,
                margin: margin,
                flippedY: flippedY
            )
        }
        let projectedDX = min(max(velocity.width * 0.12, -140), 140)
        let projectedDY = min(max(velocity.height * 0.12, -140), 140)
        let projected = CGPoint(
            x: droppedOrigin.x + projectedDX,
            y: droppedOrigin.y + projectedDY
        )
        let corner = nearestCorner(
            for: projected,
            itemSize: itemSize,
            in: bounds,
            margin: margin,
            flippedY: flippedY
        )
        return .corner(corner)
    }

    public static func resizedFrame(
        from startFrame: CGRect,
        handle: MiniPlayerResizeHandle,
        translation: CGSize,
        aspectRatio: CGFloat,
        minWidth: CGFloat,
        maxWidth: CGFloat,
        in bounds: CGRect,
        margin: CGFloat,
        flippedY: Bool
    ) -> CGRect {
        let ratio = clampedAspectRatio(aspectRatio)
        let signedDx = handle.isLeading ? -translation.width : translation.width
        let signedDy: CGFloat
        if flippedY {
            signedDy = handle.isTop ? -translation.height : translation.height
        } else {
            signedDy = handle.isTop ? translation.height : -translation.height
        }

        let deltaW = (signedDx + signedDy * ratio) * 0.5
        let candidateW = startFrame.width + deltaW

        let safeMinX = bounds.minX + margin
        let safeMaxX = bounds.maxX - margin
        let safeMinY = bounds.minY + margin
        let safeMaxY = bounds.maxY - margin

        let pinnedX = handle.isLeading ? startFrame.maxX : startFrame.minX
        let pinnedY: CGFloat
        if flippedY {
            pinnedY = handle.isTop ? startFrame.maxY : startFrame.minY
        } else {
            pinnedY = handle.isTop ? startFrame.minY : startFrame.maxY
        }

        let availW = max(1, handle.isLeading ? (pinnedX - safeMinX) : (safeMaxX - pinnedX))
        let availH: CGFloat
        if flippedY {
            availH = max(1, handle.isTop ? (pinnedY - safeMinY) : (safeMaxY - pinnedY))
        } else {
            availH = max(1, handle.isTop ? (safeMaxY - pinnedY) : (pinnedY - safeMinY))
        }

        let hardMaxW = max(1, min(maxWidth, availW, availH * ratio).rounded(.down))
        let effectiveMinW = min(minWidth, hardMaxW)
        let newW = min(max(candidateW.rounded(), effectiveMinW), hardMaxW)
        let rawH = (newW / ratio).rounded()
        let newH = max(1, rawH <= availH ? rawH : (newW / ratio).rounded(.down))

        let newX = handle.isLeading ? (pinnedX - newW) : pinnedX
        let newY: CGFloat
        if flippedY {
            newY = handle.isTop ? (pinnedY - newH) : pinnedY
        } else {
            newY = handle.isTop ? pinnedY : (pinnedY - newH)
        }

        return CGRect(x: newX, y: newY, width: newW, height: newH)
    }

    public static func pinchScaledFrame(
        from startFrame: CGRect,
        magnification: CGFloat,
        anchorCorner: MiniPlayerCorner,
        aspectRatio: CGFloat,
        minWidth: CGFloat,
        maxWidth: CGFloat,
        in bounds: CGRect,
        margin: CGFloat,
        flippedY: Bool
    ) -> CGRect {
        let ratio = clampedAspectRatio(aspectRatio)
        let scale = max(0.35, 1.0 + (magnification.isFinite ? magnification : 0))
        let candidateW = startFrame.width * scale

        let safeMinX = bounds.minX + margin
        let safeMaxX = bounds.maxX - margin
        let safeMinY = bounds.minY + margin
        let safeMaxY = bounds.maxY - margin

        let pinnedX = anchorCorner.isLeading ? startFrame.minX : startFrame.maxX
        let pinnedY: CGFloat
        if flippedY {
            pinnedY = anchorCorner.isTop ? startFrame.minY : startFrame.maxY
        } else {
            pinnedY = anchorCorner.isTop ? startFrame.maxY : startFrame.minY
        }

        let availW = max(1, anchorCorner.isLeading ? (safeMaxX - pinnedX) : (pinnedX - safeMinX))
        let availH: CGFloat
        if flippedY {
            availH = max(1, anchorCorner.isTop ? (safeMaxY - pinnedY) : (pinnedY - safeMinY))
        } else {
            availH = max(1, anchorCorner.isTop ? (pinnedY - safeMinY) : (safeMaxY - pinnedY))
        }

        let hardMaxW = max(1, min(maxWidth, availW, availH * ratio).rounded(.down))
        let effectiveMinW = min(minWidth, hardMaxW)
        let newW = min(max(candidateW.rounded(), effectiveMinW), hardMaxW)
        let rawH = (newW / ratio).rounded()
        let newH = max(1, rawH <= availH ? rawH : (newW / ratio).rounded(.down))

        let newX = anchorCorner.isLeading ? pinnedX : (pinnedX - newW)
        let newY: CGFloat
        if flippedY {
            newY = anchorCorner.isTop ? pinnedY : (pinnedY - newH)
        } else {
            newY = anchorCorner.isTop ? (pinnedY - newH) : pinnedY
        }

        return CGRect(x: newX, y: newY, width: newW, height: newH)
    }
}
