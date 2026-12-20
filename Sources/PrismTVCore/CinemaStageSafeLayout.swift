import CoreGraphics
import Foundation

/// Responsive chrome density tiers for `CinemaPlayerView`.
public enum CinemaChromeTier: Int, Comparable, Sendable {
    case compact = 0
    case regular = 1
    case cinema = 2

    public init(width: CGFloat) {
        if width < 580 {
            self = .compact
        } else if width < 860 {
            self = .regular
        } else {
            self = .cinema
        }
    }

    public static func < (lhs: CinemaChromeTier, rhs: CinemaChromeTier) -> Bool {
        lhs.rawValue < rhs.rawValue
    }
}

/// Single source of truth for player chrome insets, popover safe zones, and non-overlapping HUD bounds
/// across embedded Live TV, windowed Theatre Mode, and native macOS Fullscreen.
public struct CinemaStageSafeLayout: Equatable, Sendable {
    public let stageSize: CGSize
    public let isEmbedded: Bool
    public let isNativeFullscreen: Bool
    public let hudVisible: Bool
    public let tier: CinemaChromeTier

    public let horizontalPadding: CGFloat
    public let topBarTopInset: CGFloat
    public let topBarEstimatedHeight: CGFloat
    public let bottomBarBottomInset: CGFloat
    public let bottomBarEstimatedHeight: CGFloat
    public let popoverTopInset: CGFloat
    public let popoverBottomInset: CGFloat
    public let maxPopoverHeight: CGFloat
    public let bottomControllerMaxWidth: CGFloat
    public let notificationMaxWidth: CGFloat

    public init(
        stageSize: CGSize,
        isEmbedded: Bool,
        isNativeFullscreen: Bool,
        hudVisible: Bool
    ) {
        let clampedW = max(stageSize.width, 1)
        let clampedH = max(stageSize.height, 1)
        let tier = CinemaChromeTier(width: clampedW)

        self.stageSize = CGSize(width: clampedW, height: clampedH)
        self.isEmbedded = isEmbedded
        self.isNativeFullscreen = isNativeFullscreen
        self.hudVisible = hudVisible
        self.tier = tier

        let hPad: CGFloat = switch tier {
        case .compact: 10
        case .regular: isEmbedded ? 14 : 20
        case .cinema: isEmbedded ? 16 : 24
        }
        self.horizontalPadding = hPad

        let topInset: CGFloat = isEmbedded
            ? (tier == .compact ? 8 : 10)
            : (isNativeFullscreen ? 18 : 36)
        self.topBarTopInset = topInset

        let topBarHeight: CGFloat = tier == .compact ? 42 : 46
        self.topBarEstimatedHeight = topBarHeight

        let bottomInset: CGFloat = isEmbedded ? (tier == .compact ? 5 : 6) : 8
        self.bottomBarBottomInset = bottomInset

        let bottomBarHeight: CGFloat = tier == .compact ? 54 : 62
        self.bottomBarEstimatedHeight = bottomBarHeight

        let popTop: CGFloat = hudVisible ? (topInset + topBarHeight + 10) : 14
        let popBottom: CGFloat = hudVisible ? (bottomInset + bottomBarHeight + 10) : 14
        self.popoverTopInset = popTop
        self.popoverBottomInset = popBottom

        self.maxPopoverHeight = max(150, clampedH - popTop - popBottom)
        self.bottomControllerMaxWidth = max(240, min(clampedW - hPad * 2, isEmbedded ? 640 : 780))
        self.notificationMaxWidth = max(180, min(420, clampedW - hPad * 2))
    }

    public func popoverWidth(preferred: CGFloat) -> CGFloat {
        min(preferred, max(252, stageSize.width - horizontalPadding * 2))
    }
}

/// Pure subtitle placement calculator guaranteeing subtitles glide smoothly above the floating
/// control bar and scrubber hover previews (and below the top HUD bar) without ever overlapping.
public struct SubtitleSafePlacement: Equatable, Sendable {
    public let topInset: CGFloat
    public let bottomInset: CGFloat

    public init(
        stageSize: CGSize,
        letterboxTop: CGFloat,
        letterboxBottom: CGFloat,
        userBottomOffset: CGFloat,
        respectUserBottomOffset: Bool,
        hudVisible: Bool,
        topBarOccupiedHeight: CGFloat,
        bottomBarOccupiedHeight: CGFloat,
        highlightedExtraClearance: CGFloat = 0,
        scrubberPreviewExtraHeight: CGFloat = 0,
        clearanceGap: CGFloat = 14
    ) {
        let h = max(stageSize.height, 1)
        let safeLetterboxTop = max(0, letterboxTop)
        let safeLetterboxBottom = max(0, letterboxBottom)

        let baseBottom: CGFloat = respectUserBottomOffset
            ? max(safeLetterboxBottom + 16, userBottomOffset)
            : max(safeLetterboxBottom + 12, 12)
        let baseTop: CGFloat = max(safeLetterboxTop + 14, 14)

        let desiredTop: CGFloat
        let desiredBottom: CGFloat
        if hudVisible {
            desiredTop = max(baseTop, max(0, topBarOccupiedHeight) + 12)
            let hudClearance = max(0, bottomBarOccupiedHeight)
                + max(0, clearanceGap)
                + max(0, highlightedExtraClearance)
                + max(0, scrubberPreviewExtraHeight)
            desiredBottom = max(baseBottom, hudClearance)
        } else {
            desiredTop = baseTop
            desiredBottom = baseBottom
        }

        let clampedTop = min(desiredTop, max(12, h * 0.35))
        let maxAllowedBottom = max(baseBottom, h - clampedTop - 48)
        let clampedBottom = min(desiredBottom, maxAllowedBottom)

        self.topInset = clampedTop
        self.bottomInset = clampedBottom
    }

    /// Shifts native bitmap subtitles (DVB-SUB / PGS) out of the top/bottom HUD safe zones
    /// while leaving safely positioned mid-screen graphics untouched.
    public static func adjustedBitmapRect(
        _ rawRect: CGRect,
        stageSize: CGSize,
        topInset: CGFloat,
        bottomInset: CGFloat
    ) -> CGRect {
        guard stageSize.height > 0, rawRect.height > 0 else { return rawRect }
        var rect = rawRect
        let maxBottomY = stageSize.height - max(0, bottomInset)
        let minTopY = max(0, topInset)

        if rect.maxY > maxBottomY {
            let overflow = rect.maxY - maxBottomY
            rect.origin.y = max(minTopY, rect.origin.y - overflow)
        } else if rect.minY < minTopY {
            let maxTopY = max(minTopY, maxBottomY - rect.height)
            rect.origin.y = min(minTopY, maxTopY)
        }
        return rect
    }
}
