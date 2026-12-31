import Foundation

/// Language + human-readable label descriptor for carrying explicit track picks
/// across mid-stream live retunes, server hops, and series episode transitions.
public struct CarriedTrackDescriptor: Equatable, Sendable {
    public let language: String?
    public let label: String?

    public init(language: String?, label: String?) {
        let normLang = language?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let normLabel = label?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        self.language = (normLang?.isEmpty == false) ? normLang : nil
        self.label = (normLabel?.isEmpty == false) ? normLabel : nil
    }
}

public enum CarriedSubtitlePick: Equatable, Sendable {
    case off
    case track(CarriedTrackDescriptor, isForced: Bool)
}

public enum TrackCarryResolution: Equatable, Sendable {
    case keep
    case off
    case select(Int)
}

/// Remembers a viewer's explicit audio/subtitle selection within a channel session
/// or series so retunes and next-episode switches re-select the matching track
/// (including explicit Off and forced-subtitle flags) rather than resetting.
public struct TrackCarryOver: Equatable, Sendable {
    public var audio: CarriedTrackDescriptor?
    public var subtitle: CarriedSubtitlePick?

    public init(audio: CarriedTrackDescriptor? = nil, subtitle: CarriedSubtitlePick? = nil) {
        self.audio = audio
        self.subtitle = subtitle
    }

    /// Returns the matching track index: exact language+label, then same normalized language,
    /// then exact label.
    public func resolveAudio(in tracks: [CarriedTrackDescriptor]) -> Int? {
        guard let target = audio, !tracks.isEmpty else { return nil }
        if let lang = target.language, let label = target.label,
           let idx = tracks.firstIndex(where: { $0.language == lang && $0.label == label }) {
            return idx
        }
        if let lang = target.language,
           let idx = tracks.firstIndex(where: { $0.language == lang }) {
            return idx
        }
        if let label = target.label,
           let idx = tracks.firstIndex(where: { $0.label == label }) {
            return idx
        }
        return nil
    }

    /// Resolves a carried subtitle selection against the next stream's built-in subtitle tracks.
    public func resolveSubtitle(
        in tracks: [(descriptor: CarriedTrackDescriptor, isForced: Bool)]
    ) -> TrackCarryResolution {
        guard let target = subtitle else { return .keep }
        switch target {
        case .off:
            return .off
        case let .track(desc, isForced):
            guard !tracks.isEmpty else { return .keep }
            if let lang = desc.language, let label = desc.label,
               let idx = tracks.firstIndex(where: {
                   $0.descriptor.language == lang && $0.isForced == isForced && $0.descriptor.label == label
               }) {
                return .select(idx)
            }
            if let lang = desc.language,
               let idx = tracks.firstIndex(where: {
                   $0.descriptor.language == lang && $0.isForced == isForced
               }) {
                return .select(idx)
            }
            if let lang = desc.language,
               let idx = tracks.firstIndex(where: { $0.descriptor.language == lang }) {
                return .select(idx)
            }
            if let label = desc.label,
               let idx = tracks.firstIndex(where: {
                   $0.descriptor.label == label && $0.isForced == isForced
               }) {
                return .select(idx)
            }
            return .keep
        }
    }
}
