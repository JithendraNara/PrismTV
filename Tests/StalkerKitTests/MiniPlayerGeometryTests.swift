import CoreGraphics
import Foundation
import StalkerKit
import Testing

@Suite("MiniPlayerGeometry & Physics")
struct MiniPlayerGeometryTests {
    @Test
    func snapsToAllFourCornersInSwiftUIAndAppKitCoordinates() {
        let bounds = CGRect(x: 0, y: 0, width: 1200, height: 800)
        let size = CGSize(width: 360, height: 202)
        let margin: CGFloat = 16

        // SwiftUI flippedY = true (y=0 at top)
        let topLeftSwiftUI = MiniPlayerGeometry.cornerOrigin(
            for: .topLeading,
            itemSize: size,
            in: bounds,
            margin: margin,
            flippedY: true
        )
        #expect(topLeftSwiftUI == CGPoint(x: 16, y: 16))

        let bottomRightSwiftUI = MiniPlayerGeometry.cornerOrigin(
            for: .bottomTrailing,
            itemSize: size,
            in: bounds,
            margin: margin,
            flippedY: true
        )
        #expect(bottomRightSwiftUI == CGPoint(x: 1200 - 360 - 16, y: 800 - 202 - 16))

        // AppKit flippedY = false (y=0 at bottom)
        let topLeftAppKit = MiniPlayerGeometry.cornerOrigin(
            for: .topLeading,
            itemSize: size,
            in: bounds,
            margin: margin,
            flippedY: false
        )
        #expect(topLeftAppKit == CGPoint(x: 16, y: 800 - 202 - 16))

        let bottomRightAppKit = MiniPlayerGeometry.cornerOrigin(
            for: .bottomTrailing,
            itemSize: size,
            in: bounds,
            margin: margin,
            flippedY: false
        )
        #expect(bottomRightAppKit == CGPoint(x: 1200 - 360 - 16, y: 16))

        // Nearest corner snapping
        let snappedTopLeft = MiniPlayerGeometry.placementAfterDrag(
            droppedOrigin: CGPoint(x: 120, y: 90),
            itemSize: size,
            in: bounds,
            margin: margin,
            flippedY: true,
            freePlacementHeld: false
        )
        #expect(snappedTopLeft == .corner(.topLeading))

        let snappedBottomLeftAppKit = MiniPlayerGeometry.placementAfterDrag(
            droppedOrigin: CGPoint(x: 90, y: 70),
            itemSize: size,
            in: bounds,
            margin: margin,
            flippedY: false,
            freePlacementHeld: false
        )
        #expect(snappedBottomLeftAppKit == .corner(.bottomLeading))
    }

    @Test
    func velocityFlickProjectsTowardTargetCorner() {
        let bounds = CGRect(x: 0, y: 0, width: 1000, height: 700)
        let size = CGSize(width: 320, height: 180)
        // Slightly left of center, flicked briskly rightward toward bottomTrailing
        let dropped = CGPoint(x: 310, y: 450)
        let snapped = MiniPlayerGeometry.placementAfterDrag(
            droppedOrigin: dropped,
            velocity: CGSize(width: 1400, height: 0),
            itemSize: size,
            in: bounds,
            margin: 16,
            flippedY: true,
            freePlacementHeld: false
        )
        #expect(snapped == .corner(.bottomTrailing))
    }

    @Test
    func commandFreePlacementPersistsNormalizedAndSurvivesWindowResize() throws {
        let largeBounds = CGRect(x: 0, y: 0, width: 1200, height: 800)
        let size = CGSize(width: 360, height: 202)
        let dropped = CGPoint(x: 420, y: 260)

        let free = MiniPlayerGeometry.placementAfterDrag(
            droppedOrigin: dropped,
            itemSize: size,
            in: largeBounds,
            margin: 16,
            flippedY: true,
            freePlacementHeld: true
        )

        guard case .free(let nx, let ny) = free else {
            Issue.record("Expected .free placement when Command is held")
            return
        }
        #expect(nx > 0.3 && nx < 0.7)
        #expect(ny > 0.3 && ny < 0.7)

        // Codable round-trip
        let encoded = try JSONEncoder().encode(free)
        let decoded = try JSONDecoder().decode(MiniPlayerPlacement.self, from: encoded)
        #expect(decoded == free)

        // Shrunk window keeps card strictly inside bounds
        let smallBounds = CGRect(x: 0, y: 0, width: 640, height: 420)
        let reflowed = MiniPlayerGeometry.origin(
            for: decoded,
            itemSize: size,
            in: smallBounds,
            margin: 16,
            flippedY: true
        )
        #expect(reflowed.x >= 16)
        #expect(reflowed.x + size.width <= smallBounds.width - 16)
        #expect(reflowed.y >= 16)
        #expect(reflowed.y + size.height <= smallBounds.height - 16)
    }

    @Test
    func aspectLockedCornerResizePinsOppositeCornerAcrossAllFourHandles() {
        let bounds = CGRect(x: 0, y: 0, width: 1200, height: 800)
        let aspect: CGFloat = 16.0 / 9.0
        let margin: CGFloat = 16
        let start = CGRect(x: 400, y: 300, width: 360, height: 203)

        // 1. Top-leading handle dragged up-left -> bottom-right pinned
        let tl = MiniPlayerGeometry.resizedFrame(
            from: start,
            handle: .topLeading,
            translation: CGSize(width: -120, height: -68),
            aspectRatio: aspect,
            minWidth: 240,
            maxWidth: 680,
            in: bounds,
            margin: margin,
            flippedY: true
        )
        #expect(abs(tl.maxX - start.maxX) <= 1.0)
        #expect(abs(tl.maxY - start.maxY) <= 1.0)
        #expect(tl.width > start.width)
        #expect(abs((tl.width / tl.height) - aspect) < 0.03)

        // 2. Top-trailing handle dragged up-right -> bottom-left pinned
        let tr = MiniPlayerGeometry.resizedFrame(
            from: start,
            handle: .topTrailing,
            translation: CGSize(width: 100, height: -56),
            aspectRatio: aspect,
            minWidth: 240,
            maxWidth: 680,
            in: bounds,
            margin: margin,
            flippedY: true
        )
        #expect(abs(tr.minX - start.minX) <= 1.0)
        #expect(abs(tr.maxY - start.maxY) <= 1.0)
        #expect(tr.width > start.width)
        #expect(abs((tr.width / tr.height) - aspect) < 0.03)

        // 3. Bottom-leading handle dragged down-left -> top-right pinned
        let bl = MiniPlayerGeometry.resizedFrame(
            from: start,
            handle: .bottomLeading,
            translation: CGSize(width: -100, height: 56),
            aspectRatio: aspect,
            minWidth: 240,
            maxWidth: 680,
            in: bounds,
            margin: margin,
            flippedY: true
        )
        #expect(abs(bl.maxX - start.maxX) <= 1.0)
        #expect(abs(bl.minY - start.minY) <= 1.0)
        #expect(bl.width > start.width)
        #expect(abs((bl.width / bl.height) - aspect) < 0.03)

        // 4. Bottom-trailing handle dragged inward (up-left) -> shrinks toward minWidth, top-left pinned
        let br = MiniPlayerGeometry.resizedFrame(
            from: start,
            handle: .bottomTrailing,
            translation: CGSize(width: -300, height: -200),
            aspectRatio: aspect,
            minWidth: 240,
            maxWidth: 680,
            in: bounds,
            margin: margin,
            flippedY: true
        )
        #expect(abs(br.minX - start.minX) <= 1.0)
        #expect(abs(br.minY - start.minY) <= 1.0)
        #expect(br.width == 240)
        #expect(abs((br.width / br.height) - aspect) < 0.03)
    }

    @Test
    func pinchScalingAnchorsToActiveCornerAndClampsToSafeBounds() {
        let bounds = CGRect(x: 0, y: 0, width: 1200, height: 800)
        let aspect: CGFloat = 16.0 / 9.0
        let margin: CGFloat = 16
        let startSize = MiniPlayerGeometry.size(forWidth: 360, aspectRatio: aspect)
        let startOrigin = MiniPlayerGeometry.cornerOrigin(
            for: .bottomTrailing,
            itemSize: startSize,
            in: bounds,
            margin: margin,
            flippedY: true
        )
        let startFrame = CGRect(origin: startOrigin, size: startSize)

        let grown = MiniPlayerGeometry.pinchScaledFrame(
            from: startFrame,
            magnification: 0.4,
            anchorCorner: .bottomTrailing,
            aspectRatio: aspect,
            minWidth: 240,
            maxWidth: 640,
            in: bounds,
            margin: margin,
            flippedY: true
        )
        #expect(grown.width > startFrame.width)
        #expect(grown.width <= 640)
        #expect(abs(grown.maxX - startFrame.maxX) <= 1.0)
        #expect(abs(grown.maxY - startFrame.maxY) <= 1.0)
        #expect(abs((grown.width / grown.height) - aspect) < 0.03)

        // Huge zoom clamps safely within bounds
        let clamped = MiniPlayerGeometry.pinchScaledFrame(
            from: startFrame,
            magnification: 5.0,
            anchorCorner: .bottomTrailing,
            aspectRatio: aspect,
            minWidth: 240,
            maxWidth: 640,
            in: bounds,
            margin: margin,
            flippedY: true
        )
        #expect(clamped.width == 640)
        #expect(clamped.minX >= margin)
        #expect(clamped.minY >= margin)
    }
}
