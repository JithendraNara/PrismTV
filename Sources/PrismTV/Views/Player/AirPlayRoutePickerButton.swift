import AetherEngine
import AVKit
import AppKit
import SwiftUI

/// Native macOS AirPlay & CoreAudio output route switcher integrated into the Cinema HUD.
struct AirPlayRoutePickerButton: NSViewRepresentable {
    let engine: AetherEngine
    var onPresentationChanged: ((Bool) -> Void)?

    func makeCoordinator() -> Coordinator {
        Coordinator(onPresentationChanged: onPresentationChanged)
    }

    func makeNSView(context: Context) -> AVRoutePickerView {
        let picker = AVRoutePickerView()
        picker.isRoutePickerButtonBordered = false
        picker.delegate = context.coordinator
        configureColors(on: picker)
        picker.player = engine.nativePlayerLayer?.player
        return picker
    }

    func updateNSView(_ nsView: AVRoutePickerView, context: Context) {
        context.coordinator.onPresentationChanged = onPresentationChanged
        configureColors(on: nsView)
        let targetPlayer = engine.nativePlayerLayer?.player
        if nsView.player !== targetPlayer {
            nsView.player = targetPlayer
        }
    }

    private func configureColors(on picker: AVRoutePickerView) {
        picker.setRoutePickerButtonColor(.white.withAlphaComponent(0.9), for: .normal)
        picker.setRoutePickerButtonColor(.white, for: .normalHighlighted)
        picker.setRoutePickerButtonColor(.systemCyan, for: .active)
        picker.setRoutePickerButtonColor(.systemCyan, for: .activeHighlighted)
    }

    @MainActor
    final class Coordinator: NSObject, AVRoutePickerViewDelegate {
        var onPresentationChanged: ((Bool) -> Void)?

        init(onPresentationChanged: ((Bool) -> Void)?) {
            self.onPresentationChanged = onPresentationChanged
        }

        nonisolated func routePickerViewWillBeginPresentingRoutes(_ routePickerView: AVRoutePickerView) {
            Task { @MainActor in
                self.onPresentationChanged?(true)
            }
        }

        nonisolated func routePickerViewDidEndPresentingRoutes(_ routePickerView: AVRoutePickerView) {
            Task { @MainActor in
                self.onPresentationChanged?(false)
            }
        }
    }
}
