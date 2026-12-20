import Foundation
import StalkerKit

/// Background verification of series episode links so dead episodes (HTTP 404/410) are marked
/// before the user clicks them, and Next/Previous Episode skips them.
extension AppModel {
    /// Max episodes probed per pass; long seasons are checked in order and resume on the next visit.
    static let episodeAvailabilityBatchLimit = 60

    func episodeAvailabilityKey(for episode: StalkerEpisode) -> String? {
        guard let portalID = activePortalID else { return nil }
        return "\(portalID.uuidString)|\(episode.id)"
    }

    func episodeAvailability(for episode: StalkerEpisode, at date: Date = Date()) -> EpisodeAvailabilityRecord? {
        guard let key = episodeAvailabilityKey(for: episode),
              let record = episodeAvailabilityByKey[key],
              record.isFresh(at: date) else { return nil }
        return record
    }

    func isEpisodeKnownUnavailable(_ episode: StalkerEpisode) -> Bool {
        episodeAvailability(for: episode)?.status == .unavailable
    }

    func isCheckingEpisodeAvailability(_ episode: StalkerEpisode) -> Bool {
        guard let key = episodeAvailabilityKey(for: episode) else { return false }
        return episodesBeingChecked.contains(key)
    }

    /// Probes episodes sequentially (one provider connection at a time, 150ms spacing).
    /// Automatic passes (`userInitiated == false`) are skipped while something is playing, because
    /// single-connection IPTV accounts can drop the active stream when a second connection opens.
    func checkEpisodeAvailability(_ episodes: [StalkerEpisode], userInitiated: Bool = false) async {
        guard let coordinator = activeCoordinator, let portalID = activePortalID else { return }
        if !userInitiated && player.currentItem != nil { return }

        let now = Date()
        let targets: [(key: String, episode: StalkerEpisode)] = episodes.compactMap { ep in
            let key = "\(portalID.uuidString)|\(ep.id)"
            if !userInitiated, let existing = episodeAvailabilityByKey[key], existing.isFresh(at: now) {
                return nil
            }
            if episodesBeingChecked.contains(key) { return nil }
            return (key, ep)
        }
        let batch = Array(targets.prefix(Self.episodeAvailabilityBatchLimit))
        guard !batch.isEmpty else { return }

        episodesBeingChecked.formUnion(batch.map(\.key))
        defer { episodesBeingChecked.subtract(batch.map(\.key)) }

        let client = httpClient
        for (index, target) in batch.enumerated() {
            if Task.isCancelled { break }
            // Stop an automatic pass as soon as the user starts watching something.
            if !userInitiated && player.currentItem != nil { break }

            let record = await StreamHealthScanner.probeEpisode(
                target.episode,
                coordinator: coordinator,
                httpClient: client
            )
            if Task.isCancelled { break }
            episodesBeingChecked.remove(target.key)
            episodeAvailabilityByKey[target.key] = record

            if index + 1 < batch.count {
                try? await Task.sleep(for: .milliseconds(150))
            }
        }
    }
}
