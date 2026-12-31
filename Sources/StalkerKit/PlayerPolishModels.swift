import Foundation

/// Perceptual quadratic volume curve for fine low-end slider control on macOS.
public enum PlayerVolumeCurve {
    public static func sliderToGain(_ slider: Float) -> Float {
        let clamped = min(max(slider, 0), 1)
        if clamped <= 0.0001 { return 0 }
        if clamped >= 0.9999 { return 1 }
        return clamped * clamped
    }

    public static func gainToSlider(_ gain: Float) -> Float {
        let clamped = min(max(gain, 0), 1)
        if clamped <= 0.0001 { return 0 }
        if clamped >= 0.9999 { return 1 }
        return sqrtf(clamped)
    }
}

public struct MediaChapterSpan: Equatable, Sendable {
    public let startSeconds: Double
    public let endSeconds: Double
    public let title: String

    public init(startSeconds: Double, endSeconds: Double, title: String) {
        self.startSeconds = startSeconds
        self.endSeconds = endSeconds
        self.title = title
    }
}

public struct IntroSkipOffer: Equatable, Sendable {
    public let targetSeconds: Double
    public let label: String

    public init(targetSeconds: Double, label: String) {
        self.targetSeconds = targetSeconds
        self.label = label
    }
}

/// Detects skippable intro/recap chapter spans on VOD movies and series episodes.
public enum IntroOutroPolicy {
    public static func introSkipOffer(
        currentTime: Double,
        chapters: [MediaChapterSpan]
    ) -> IntroSkipOffer? {
        guard currentTime.isFinite, !chapters.isEmpty else { return nil }
        for chapter in chapters {
            let duration = chapter.endSeconds - chapter.startSeconds
            guard duration >= 5.0,
                  currentTime >= chapter.startSeconds,
                  currentTime < chapter.endSeconds - 1.5 else {
                continue
            }
            let normalized = chapter.title.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard !normalized.isEmpty else { continue }
            if normalized.contains("recap") || normalized.contains("previously") {
                return IntroSkipOffer(targetSeconds: chapter.endSeconds, label: "Skip Recap")
            }
            let tokens = normalized.split { !$0.isLetter && !$0.isNumber }.map(String.init)
            if normalized.contains("intro")
                || normalized.contains("opening")
                || tokens.contains("op") {
                return IntroSkipOffer(targetSeconds: chapter.endSeconds, label: "Skip Intro")
            }
        }
        return nil
    }
}

/// Supported external macOS video players for one-click stream handoff.
public enum ExternalPlayerApp: String, CaseIterable, Identifiable, Sendable {
    case iina
    case vlc
    case infuse

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .iina: return "IINA"
        case .vlc: return "VLC"
        case .infuse: return "Infuse"
        }
    }

    public var bundleIdentifier: String {
        switch self {
        case .iina: return "com.colliderli.iina"
        case .vlc: return "org.videolan.vlc"
        case .infuse: return "com.firecore.infuse"
        }
    }

    public func deepLinkURL(for streamURL: URL) -> URL? {
        var allowed = CharacterSet.urlQueryAllowed
        allowed.remove(charactersIn: "&+=?#")
        guard let encoded = streamURL.absoluteString.addingPercentEncoding(withAllowedCharacters: allowed) else {
            return nil
        }
        switch self {
        case .iina:
            return URL(string: "iina://weblink?url=\(encoded)")
        case .vlc:
            return URL(string: "vlc-x-callback://x-callback-url/stream?url=\(encoded)")
        case .infuse:
            return URL(string: "infuse://x-callback-url/play?url=\(encoded)")
        }
    }
}
