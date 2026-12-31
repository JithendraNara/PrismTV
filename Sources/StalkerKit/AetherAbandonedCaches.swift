import Foundation
import Synchronization

/// Launch-time cleanup for orphaned AetherEngine temporary files left behind if a
/// prior process was killed or force-quit mid-stream.
///
/// The rename-aside step runs synchronously before returning so a session created
/// immediately afterward can never lose its fresh temporary files. Actual deletion
/// runs off the main actor at utility priority.
public enum AetherAbandonedCaches {
    public static let enginePrefix = "aether-"
    public static let holdingPrefix = "prismtv-aether-abandoned-"

    private static let sessionCreated = Mutex(false)

    /// Records that at least one `AetherEngine` session has been constructed in this
    /// process, after which `aether-*` entries in `temporaryDirectory` may be live.
    public static func markSessionCreated() {
        sessionCreated.withLock { $0 = true }
    }

    /// Whether `markSessionCreated()` has been called in this process.
    public static var hasCreatedSession: Bool {
        sessionCreated.withLock { $0 }
    }

    /// Synchronously moves abandoned `aether-*` entries in `directory` into a unique
    /// holding directory and returns every holding directory that should be deleted.
    /// Returns an empty list if a session is already active (unless `force` is true).
    public static func stageAbandonedEntries(
        in directory: URL = FileManager.default.temporaryDirectory,
        force: Bool = false,
        isSessionActive: Bool? = nil
    ) -> (movedCount: Int, holdingDirectories: [URL]) {
        let active = isSessionActive ?? hasCreatedSession
        guard force || !active else { return (0, []) }

        let manager = FileManager.default
        let names = (try? manager.contentsOfDirectory(atPath: directory.path)) ?? []

        // Any holding directory still present was left behind by an interrupted sweep.
        var doomed = names
            .filter { $0.hasPrefix(holdingPrefix) }
            .map { directory.appendingPathComponent($0, isDirectory: true) }

        let leftovers = names.filter { $0.hasPrefix(enginePrefix) }
        var moved = 0
        if !leftovers.isEmpty {
            let holding = directory.appendingPathComponent(holdingPrefix + UUID().uuidString, isDirectory: true)
            if (try? manager.createDirectory(at: holding, withIntermediateDirectories: false)) != nil {
                for name in leftovers {
                    let source = directory.appendingPathComponent(name)
                    let destination = holding.appendingPathComponent(name)
                    if (try? manager.moveItem(at: source, to: destination)) != nil {
                        moved += 1
                    }
                }
                doomed.append(holding)
            }
        }
        return (moved, doomed)
    }

    /// Stages abandoned entries synchronously on the caller's thread, then removes the
    /// holding directories in the background. Safe to call right before creating `AppModel`.
    @discardableResult
    public static func stageAndScheduleRemoval(
        in directory: URL = FileManager.default.temporaryDirectory,
        force: Bool = false,
        isSessionActive: Bool? = nil
    ) -> Int {
        let staged = stageAbandonedEntries(in: directory, force: force, isSessionActive: isSessionActive)
        guard !staged.holdingDirectories.isEmpty else { return 0 }
        let targets = staged.holdingDirectories
        Task.detached(priority: .utility) {
            let manager = FileManager.default
            for url in targets {
                try? manager.removeItem(at: url)
            }
        }
        return staged.movedCount
    }

    /// Async variant that waits until background deletion finishes (useful in tests).
    @discardableResult
    public static func remove(
        in directory: URL = FileManager.default.temporaryDirectory,
        force: Bool = false,
        isSessionActive: Bool? = nil
    ) async -> Int {
        let staged = stageAbandonedEntries(in: directory, force: force, isSessionActive: isSessionActive)
        guard !staged.holdingDirectories.isEmpty else { return 0 }
        let targets = staged.holdingDirectories
        await Task.detached(priority: .utility) {
            let manager = FileManager.default
            for url in targets {
                try? manager.removeItem(at: url)
            }
        }.value
        return staged.movedCount
    }
}
