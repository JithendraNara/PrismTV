import Foundation
import GameController
import Observation
import PrismTVCore

/// Native macOS GameController coordinator for Xbox, DualSense, Switch Pro, and MFi controllers.
/// Must be started from `AppModel.bootstrap()` after `NSApplication` launch (never in early `init()`).
@MainActor
@Observable
final class GameControllerCoordinator {
    private(set) var connectedControllerNames: [String] = []
    private(set) var isStarted: Bool = false
    var isEnabled: Bool = true {
        didSet {
            if !isEnabled {
                analogFilter.resetTimers()
            }
        }
    }

    var primaryControllerName: String? { connectedControllerNames.first }

    @ObservationIgnored var contextProvider: (() -> GamepadPlaybackContext)?
    @ObservationIgnored var onAction: ((GamepadAction) -> Void)?
    @ObservationIgnored var onConnectionChanged: ((_ name: String, _ connected: Bool) -> Void)?

    @ObservationIgnored private var analogFilter = GamepadAnalogFilter()
    @ObservationIgnored private var attachedControllers: Set<ObjectIdentifier> = []
    @ObservationIgnored private var connectObserver: NSObjectProtocol?
    @ObservationIgnored private var disconnectObserver: NSObjectProtocol?

    isolated deinit {
        if let connectObserver {
            NotificationCenter.default.removeObserver(connectObserver)
        }
        if let disconnectObserver {
            NotificationCenter.default.removeObserver(disconnectObserver)
        }
    }

    func start() {
        guard !isStarted else { return }
        isStarted = true

        connectObserver = NotificationCenter.default.addObserver(
            forName: .GCControllerDidConnect,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            let name = (notification.object as? GCController).map(Self.displayName(for:)) ?? "Game Controller"
            MainActor.assumeIsolated {
                self?.attachAllControllers()
                self?.refreshConnectedNames()
                self?.onConnectionChanged?(name, true)
            }
        }

        disconnectObserver = NotificationCenter.default.addObserver(
            forName: .GCControllerDidDisconnect,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            let name = (notification.object as? GCController).map(Self.displayName(for:)) ?? "Game Controller"
            MainActor.assumeIsolated {
                self?.pruneDisconnectedControllers()
                self?.refreshConnectedNames()
                self?.onConnectionChanged?(name, false)
            }
        }

        attachAllControllers()
        refreshConnectedNames()
    }

    func refreshConnectedNames() {
        connectedControllerNames = GCController.controllers().map(Self.displayName(for:))
    }

    private func attachAllControllers() {
        for controller in GCController.controllers() {
            let id = ObjectIdentifier(controller)
            guard attachedControllers.insert(id).inserted else { continue }
            attach(controller: controller)
        }
    }

    private func pruneDisconnectedControllers() {
        let activeIDs = Set(GCController.controllers().map(ObjectIdentifier.init))
        attachedControllers.formIntersection(activeIDs)
    }

    private func attach(controller: GCController) {
        controller.handlerQueue = .main

        if let gamepad = controller.extendedGamepad {
            bindButton(gamepad.buttonA, as: .buttonA)
            bindButton(gamepad.buttonB, as: .buttonB)
            bindButton(gamepad.buttonX, as: .buttonX)
            bindButton(gamepad.buttonY, as: .buttonY)
            bindButton(gamepad.leftShoulder, as: .leftShoulder)
            bindButton(gamepad.rightShoulder, as: .rightShoulder)
            bindButton(gamepad.leftTrigger, as: .leftTrigger)
            bindButton(gamepad.rightTrigger, as: .rightTrigger)
            bindButton(gamepad.buttonMenu, as: .menu)
            if let optionsButton = gamepad.buttonOptions {
                bindButton(optionsButton, as: .options)
            }

            bindButton(gamepad.dpad.up, as: .dpadUp)
            bindButton(gamepad.dpad.down, as: .dpadDown)
            bindButton(gamepad.dpad.left, as: .dpadLeft)
            bindButton(gamepad.dpad.right, as: .dpadRight)

            gamepad.leftThumbstick.valueChangedHandler = { [weak self] _, xValue, _ in
                MainActor.assumeIsolated {
                    guard let self, self.isEnabled else { return }
                    let now = ProcessInfo.processInfo.systemUptime
                    if let action = self.analogFilter.processLeftStick(x: xValue, now: now) {
                        self.onAction?(action)
                    }
                }
            }

            gamepad.rightThumbstick.valueChangedHandler = { [weak self] _, _, yValue in
                MainActor.assumeIsolated {
                    guard let self, self.isEnabled else { return }
                    let now = ProcessInfo.processInfo.systemUptime
                    if let action = self.analogFilter.processRightStick(y: yValue, now: now) {
                        self.onAction?(action)
                    }
                }
            }
        } else if let micro = controller.microGamepad {
            bindButton(micro.buttonA, as: .buttonA)
            bindButton(micro.buttonX, as: .buttonX)
            bindButton(micro.buttonMenu, as: .menu)
            bindButton(micro.dpad.up, as: .dpadUp)
            bindButton(micro.dpad.down, as: .dpadDown)
            bindButton(micro.dpad.left, as: .dpadLeft)
            bindButton(micro.dpad.right, as: .dpadRight)
        }
    }

    private func bindButton(_ button: GCControllerButtonInput, as mapped: GamepadButton) {
        button.pressedChangedHandler = { [weak self] _, _, pressed in
            guard pressed else { return }
            MainActor.assumeIsolated {
                guard let self, self.isEnabled else { return }
                let context = self.contextProvider?() ?? GamepadPlaybackContext(isLive: true, isPaused: false)
                let action = GamepadAnalogFilter.action(for: mapped, context: context)
                self.onAction?(action)
            }
        }
    }

    private nonisolated static func displayName(for controller: GCController) -> String {
        if let vendor = controller.vendorName?.trimmingCharacters(in: .whitespacesAndNewlines),
           !vendor.isEmpty {
            return vendor
        }
        let category = controller.productCategory.trimmingCharacters(in: .whitespacesAndNewlines)
        return category.isEmpty ? "Game Controller" : category
    }
}
