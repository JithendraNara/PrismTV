import AetherEngine
import AppKit
import CoreImage
import PrismTVCore
import QuartzCore
import SwiftUI

/// AppKit container wrapping `AetherPlayerView` with hardware-accelerated WindowServer CoreImage filters
/// and a zero-latency right-half `backgroundFilters` layer for live 60fps Split-Screen A/B Compare.
@MainActor
final class EnhancedVideoContainerView: NSView {
    let playerView: AetherPlayerView
    weak var boundEngine: AetherEngine?

    private let splitFilterLayer = CALayer()
    private var lastChainKey: EnhancedVideoFilterSpec.FilterChainKey?
    private var currentSpec: EnhancedVideoFilterSpec = .bypass

    override var mouseDownCanMoveWindow: Bool { false }

    override func hitTest(_ point: NSPoint) -> NSView? {
        nil
    }

    override init(frame frameRect: NSRect) {
        self.playerView = AetherPlayerView(frame: NSRect(origin: .zero, size: frameRect.size))
        super.init(frame: frameRect)
        commonInit()
    }

    required init?(coder: NSCoder) {
        self.playerView = AetherPlayerView(frame: .zero)
        super.init(coder: coder)
        commonInit()
    }

    private func commonInit() {
        wantsLayer = true
        layerUsesCoreImageFilters = false
        layer?.backgroundColor = CGColor.black

        playerView.autoresizingMask = [.width, .height]
        playerView.frame = bounds
        playerView.layerUsesCoreImageFilters = false
        addSubview(playerView)

        splitFilterLayer.masksToBounds = true
        splitFilterLayer.backgroundColor = nil
        splitFilterLayer.isHidden = true
        splitFilterLayer.zPosition = 100
        layer?.addSublayer(splitFilterLayer)
    }

    override func layout() {
        super.layout()
        playerView.frame = bounds
        updateSplitLayerGeometry()
    }

    func bind(to engine: AetherEngine) {
        boundEngine = engine
        engine.bind(view: playerView)
    }

    func apply(spec: EnhancedVideoFilterSpec) {
        currentSpec = spec
        let key = spec.chainKey
        if key != lastChainKey {
            lastChainKey = key
            let filters = spec.makeCIFilters()
            let needsCoreImage = !filters.isEmpty && spec.compareMode != .originalFull

            CATransaction.begin()
            CATransaction.setDisableActions(true)
            if needsCoreImage {
                if !layerUsesCoreImageFilters { layerUsesCoreImageFilters = true }
                if !playerView.layerUsesCoreImageFilters { playerView.layerUsesCoreImageFilters = true }
            }
            if !needsCoreImage {
                layer?.filters = nil
                splitFilterLayer.backgroundFilters = nil
                splitFilterLayer.isHidden = true
                if layerUsesCoreImageFilters { layerUsesCoreImageFilters = false }
                if playerView.layerUsesCoreImageFilters { playerView.layerUsesCoreImageFilters = false }
            } else if spec.compareMode == .splitWipe {
                // When FrameUpscaler owns the bilinear-vs-neural split underneath, only apply
                // optional vibrancy/calibration filters to the right half; otherwise apply full RCAS+color.
                layer?.filters = nil
                splitFilterLayer.backgroundFilters = filters
                splitFilterLayer.isHidden = false
            } else {
                splitFilterLayer.backgroundFilters = nil
                splitFilterLayer.isHidden = true
                layer?.filters = filters
            }
            CATransaction.commit()
        }

        if spec.compareMode == .splitWipe {
            updateSplitLayerGeometry()
        }
    }

    private func updateSplitLayerGeometry() {
        guard currentSpec.compareMode == .splitWipe, !splitFilterLayer.isHidden else { return }
        let clamped = min(max(currentSpec.splitFraction, 0.06), 0.94)
        let splitX = (bounds.width * clamped).rounded()
        let targetFrame = CGRect(
            x: splitX,
            y: 0,
            width: max(0, bounds.width - splitX),
            height: bounds.height
        )
        guard splitFilterLayer.frame != targetFrame else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        splitFilterLayer.frame = targetFrame
        CATransaction.commit()
    }
}

/// SwiftUI bridge hosting `EnhancedVideoContainerView` with synchronous `AE#536` surface handoff.
struct EnhancedAetherPlayerSurface: NSViewRepresentable {
    let engine: AetherEngine
    var filterSpec: EnhancedVideoFilterSpec = .bypass

    func makeNSView(context: Context) -> EnhancedVideoContainerView {
        let container = EnhancedVideoContainerView()
        container.bind(to: engine)
        container.apply(spec: filterSpec)
        return container
    }

    func updateNSView(_ nsView: EnhancedVideoContainerView, context: Context) {
        nsView.bind(to: engine)
        nsView.apply(spec: filterSpec)
    }

    static func dismantleNSView(_ nsView: EnhancedVideoContainerView, coordinator: ()) {
        MainActor.assumeIsolated {
            nsView.boundEngine?.unbind(view: nsView.playerView)
            nsView.boundEngine = nil
        }
    }
}
