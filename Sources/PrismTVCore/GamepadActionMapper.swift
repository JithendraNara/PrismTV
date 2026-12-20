import Foundation

public enum GamepadAction: Equatable, Sendable {
    case togglePlayPause
    case backOrDismiss
    case cycleSubtitles
    case toggleSubtitleStudio
    case toggleChannelDrawer
    case toggleFavorite
    case skipBackward
    case skipForward
    case instantReplay
    case jumpToLive
    case stepFrame(forward: Bool)
    case adjustVolume(Float)
    case zapChannel(Int)
    case toggleTheatre
    case toggleStats
    case wakeHUD
}

public enum GamepadButton: Equatable, Sendable {
    case buttonA
    case buttonB
    case buttonX
    case buttonY
    case leftShoulder
    case rightShoulder
    case leftTrigger
    case rightTrigger
    case dpadUp
    case dpadDown
    case dpadLeft
    case dpadRight
    case menu
    case options
}

public struct GamepadPlaybackContext: Equatable, Sendable {
    public let isLive: Bool
    public let isPaused: Bool
    public let hasOpenOverlay: Bool

    public init(isLive: Bool, isPaused: Bool, hasOpenOverlay: Bool = false) {
        self.isLive = isLive
        self.isPaused = isPaused
        self.hasOpenOverlay = hasOpenOverlay
    }
}

/// Pure, testable mapper + analog deadzone/repeat throttle for Xbox / DualSense / MFi controllers.
public struct GamepadAnalogFilter: Sendable {
    public let deadzone: Float
    public let repeatIntervalSeconds: TimeInterval
    private var lastHorizontalEventTime: TimeInterval = -100
    private var lastVerticalEventTime: TimeInterval = -100

    public init(deadzone: Float = 0.22, repeatIntervalSeconds: TimeInterval = 0.26) {
        self.deadzone = min(max(deadzone, 0.05), 0.75)
        self.repeatIntervalSeconds = max(0.05, repeatIntervalSeconds)
    }

    /// Maps discrete gamepad buttons to playback/navigation actions based on live vs VOD/paused state.
    public static func action(for button: GamepadButton, context: GamepadPlaybackContext) -> GamepadAction {
        switch button {
        case .buttonA:
            return .togglePlayPause
        case .buttonB:
            return .backOrDismiss
        case .buttonX:
            return .cycleSubtitles
        case .buttonY:
            return context.isLive ? .toggleChannelDrawer : .toggleFavorite
        case .leftShoulder:
            return context.isLive ? .instantReplay : .skipBackward
        case .rightShoulder:
            return context.isLive ? .jumpToLive : .skipForward
        case .leftTrigger:
            return .skipBackward
        case .rightTrigger:
            return .skipForward
        case .dpadUp:
            return context.isLive ? .zapChannel(-1) : .adjustVolume(0.08)
        case .dpadDown:
            return context.isLive ? .zapChannel(1) : .adjustVolume(-0.08)
        case .dpadLeft:
            return context.isPaused ? .stepFrame(forward: false) : .skipBackward
        case .dpadRight:
            return context.isPaused ? .stepFrame(forward: true) : .skipForward
        case .menu:
            return .toggleTheatre
        case .options:
            return .toggleStats
        }
    }

    /// Filters left thumbstick horizontal deflection for throttled seek/scrub.
    public mutating func processLeftStick(x: Float, now: TimeInterval) -> GamepadAction? {
        let magnitude = abs(x)
        guard magnitude >= deadzone else { return nil }
        guard now - lastHorizontalEventTime >= repeatIntervalSeconds else { return nil }
        lastHorizontalEventTime = now
        return x < 0 ? .skipBackward : .skipForward
    }

    /// Filters right thumbstick vertical deflection for throttled volume control.
    public mutating func processRightStick(y: Float, now: TimeInterval) -> GamepadAction? {
        let magnitude = abs(y)
        guard magnitude >= deadzone else { return nil }
        guard now - lastVerticalEventTime >= repeatIntervalSeconds else { return nil }
        lastVerticalEventTime = now
        let normalized = (magnitude - deadzone) / max(0.01, 1.0 - deadzone)
        let step = min(max(normalized * 0.10, 0.04), 0.12)
        return .adjustVolume(y > 0 ? step : -step)
    }

    public mutating func resetTimers() {
        lastHorizontalEventTime = -100
        lastVerticalEventTime = -100
    }
}
