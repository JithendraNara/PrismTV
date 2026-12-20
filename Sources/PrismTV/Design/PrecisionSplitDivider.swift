import AppKit
import SwiftUI

/// Precision vertical split divider replacing AppKit's overflow-prone `HSplitView`.
/// Occupies exactly 1pt in layout flow while exposing a comfortable 9pt drag hit-region,
/// uses `.global` translation deltas so resizing never jitters, manages `NSCursor.resizeLeftRight`,
/// and supports double-click to reset column width.
struct PrecisionVerticalSplitDivider: View {
    let onDragDelta: (CGFloat) -> Void
    var onDragEnd: (() -> Void)? = nil
    var onDoubleClick: (() -> Void)? = nil

    @State private var isHovered: Bool = false
    @State private var isDragging: Bool = false
    @State private var lastTranslationX: CGFloat = 0
    @State private var cursorPushed: Bool = false

    private var isActive: Bool {
        isHovered || isDragging
    }

    var body: some View {
        Rectangle()
            .fill(isActive ? Color.accentColor.opacity(0.88) : Color.primary.opacity(0.09))
            .frame(width: 1)
            .frame(maxHeight: .infinity)
            .overlay {
                ZStack {
                    Color.clear
                        .frame(width: 9)
                        .contentShape(Rectangle())

                    if isActive {
                        Rectangle()
                            .fill(Color.accentColor.opacity(0.88))
                            .frame(width: 2.5)
                    }
                }
                .frame(width: 9)
                .frame(maxHeight: .infinity)
                .onHover { hovering in
                    isHovered = hovering
                    syncCursor()
                }
                .gesture(
                    DragGesture(minimumDistance: 1, coordinateSpace: .global)
                        .onChanged { value in
                            if !isDragging {
                                isDragging = true
                                lastTranslationX = 0
                                syncCursor()
                            }
                            let delta = value.translation.width - lastTranslationX
                            lastTranslationX = value.translation.width
                            if delta != 0 {
                                onDragDelta(delta)
                            }
                        }
                        .onEnded { _ in
                            isDragging = false
                            lastTranslationX = 0
                            syncCursor()
                            onDragEnd?()
                        }
                )
                .onTapGesture(count: 2) {
                    onDoubleClick?()
                }
            }
            .zIndex(12)
            .onDisappear {
                if cursorPushed {
                    NSCursor.pop()
                    cursorPushed = false
                }
            }
    }

    private func syncCursor() {
        let shouldPush = isHovered || isDragging
        if shouldPush && !cursorPushed {
            NSCursor.resizeLeftRight.push()
            cursorPushed = true
        } else if !shouldPush && cursorPushed {
            NSCursor.pop()
            cursorPushed = false
        }
    }
}
