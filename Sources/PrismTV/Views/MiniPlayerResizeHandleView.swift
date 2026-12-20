import AppKit
import StalkerKit
import SwiftUI

/// Transparent AppKit corner hit target using screen-space drag deltas (`NSEvent.mouseLocation`)
/// and native macOS 15 diagonal resize cursors so corner-anchored resizing has zero feedback jitter.
struct CornerResizeHandleHitView: NSViewRepresentable {
    let handle: MiniPlayerResizeHandle
    let onHoverChanged: @MainActor (Bool) -> Void
    let onResizeStarted: @MainActor () -> Void
    let onResizeChanged: @MainActor (CGSize) -> Void
    let onResizeEnded: @MainActor () -> Void

    func makeNSView(context: Context) -> CornerResizeHandleNSView {
        let view = CornerResizeHandleNSView(handle: handle)
        updateCallbacks(view)
        return view
    }

    func updateNSView(_ nsView: CornerResizeHandleNSView, context: Context) {
        nsView.handle = handle
        updateCallbacks(nsView)
    }

    private func updateCallbacks(_ view: CornerResizeHandleNSView) {
        view.onHoverChanged = onHoverChanged
        view.onResizeStarted = onResizeStarted
        view.onResizeChanged = onResizeChanged
        view.onResizeEnded = onResizeEnded
    }
}

final class CornerResizeHandleNSView: NSView {
    var handle: MiniPlayerResizeHandle {
        didSet {
            if oldValue != handle {
                window?.invalidateCursorRects(for: self)
            }
        }
    }

    var onHoverChanged: (@MainActor (Bool) -> Void)?
    var onResizeStarted: (@MainActor () -> Void)?
    var onResizeChanged: (@MainActor (CGSize) -> Void)?
    var onResizeEnded: (@MainActor () -> Void)?

    private var trackingAreaRef: NSTrackingArea?
    private var dragStartScreenPoint: NSPoint?

    init(handle: MiniPlayerResizeHandle) {
        self.handle = handle
        super.init(frame: .zero)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var acceptsFirstResponder: Bool { false }
    override var mouseDownCanMoveWindow: Bool { false }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        true
    }

    private var resizeCursor: NSCursor {
        let position: NSCursor.FrameResizePosition = switch handle {
        case .topLeading: .topLeft
        case .topTrailing: .topRight
        case .bottomLeading: .bottomLeft
        case .bottomTrailing: .bottomRight
        }
        return NSCursor.frameResize(position: position, directions: .all)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let existing = trackingAreaRef {
            removeTrackingArea(existing)
        }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .cursorUpdate, .activeInKeyWindow, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingAreaRef = area
    }

    override func resetCursorRects() {
        super.resetCursorRects()
        addCursorRect(bounds, cursor: resizeCursor)
    }

    override func cursorUpdate(with event: NSEvent) {
        resizeCursor.set()
    }

    override func mouseEntered(with event: NSEvent) {
        resizeCursor.set()
        MainActor.assumeIsolated {
            self.onHoverChanged?(true)
        }
    }

    override func mouseExited(with event: NSEvent) {
        if dragStartScreenPoint == nil {
            NSCursor.arrow.set()
        }
        MainActor.assumeIsolated {
            self.onHoverChanged?(false)
        }
    }

    override func mouseDown(with event: NSEvent) {
        dragStartScreenPoint = NSEvent.mouseLocation
        resizeCursor.set()
        MainActor.assumeIsolated {
            self.onResizeStarted?()
        }
    }

    override func mouseDragged(with event: NSEvent) {
        guard let start = dragStartScreenPoint else { return }
        resizeCursor.set()
        let current = NSEvent.mouseLocation
        let translation = CGSize(width: current.x - start.x, height: start.y - current.y)
        MainActor.assumeIsolated {
            self.onResizeChanged?(translation)
        }
    }

    override func mouseUp(with event: NSEvent) {
        guard dragStartScreenPoint != nil else { return }
        dragStartScreenPoint = nil
        NSCursor.arrow.set()
        MainActor.assumeIsolated {
            self.onResizeEnded?()
        }
    }
}

/// Delicate curved corner grip arc matching a rounded card's continuous corner contour.
/// Shown subtly on hover or active resizing to cue direct resize without cluttering the video.
struct CornerGripArc: View {
    let corner: MiniPlayerCorner
    let isEmphasized: Bool
    var inset: CGFloat = 5.5
    var armLength: CGFloat = 13

    var body: some View {
        CornerArcPath(corner: corner, inset: inset, armLength: armLength)
            .stroke(
                Color.white.opacity(isEmphasized ? 0.94 : 0.62),
                style: StrokeStyle(lineWidth: isEmphasized ? 2.8 : 2.2, lineCap: .round)
            )
            .shadow(color: .black.opacity(0.65), radius: 3, x: 0, y: 1)
            .frame(width: 24, height: 24)
            .allowsHitTesting(false)
    }
}

private struct CornerArcPath: Shape {
    let corner: MiniPlayerCorner
    let inset: CGFloat
    let armLength: CGFloat

    func path(in rect: CGRect) -> Path {
        var path = Path()
        let far = inset + armLength
        switch corner {
        case .topLeading:
            path.move(to: CGPoint(x: inset, y: far))
            path.addQuadCurve(
                to: CGPoint(x: far, y: inset),
                control: CGPoint(x: inset, y: inset)
            )
        case .topTrailing:
            path.move(to: CGPoint(x: rect.maxX - far, y: inset))
            path.addQuadCurve(
                to: CGPoint(x: rect.maxX - inset, y: far),
                control: CGPoint(x: rect.maxX - inset, y: inset)
            )
        case .bottomLeading:
            path.move(to: CGPoint(x: inset, y: rect.maxY - far))
            path.addQuadCurve(
                to: CGPoint(x: far, y: rect.maxY - inset),
                control: CGPoint(x: inset, y: rect.maxY - inset)
            )
        case .bottomTrailing:
            path.move(to: CGPoint(x: rect.maxX - far, y: rect.maxY - inset))
            path.addQuadCurve(
                to: CGPoint(x: rect.maxX - inset, y: rect.maxY - far),
                control: CGPoint(x: rect.maxX - inset, y: rect.maxY - inset)
            )
        }
        return path
    }
}
