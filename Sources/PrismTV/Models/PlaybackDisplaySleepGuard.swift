import Foundation
import IOKit.pwr_mgt

/// Holds a macOS `kIOPMAssertPreventUserIdleDisplaySleep` assertion whenever any
/// PrismTV playback surface (primary player or Multi-View) is actively playing,
/// and releases it as soon as all surfaces pause, stop, or fail.
@MainActor
final class PlaybackDisplaySleepGuard {
    static let shared = PlaybackDisplaySleepGuard()

    private var activeOwners: Set<String> = []
    private var assertionID: IOPMAssertionID?

    private init() {}

    var isHeld: Bool {
        assertionID != nil
    }

    func setPlaying(_ playing: Bool, owner: String) {
        if playing {
            activeOwners.insert(owner)
            acquireIfNeeded()
        } else {
            activeOwners.remove(owner)
            if activeOwners.isEmpty {
                releaseAssertion()
            }
        }
    }

    func releaseAll() {
        activeOwners.removeAll()
        releaseAssertion()
    }

    private func acquireIfNeeded() {
        guard assertionID == nil else { return }
        var id = IOPMAssertionID(0)
        let result = IOPMAssertionCreateWithName(
            kIOPMAssertPreventUserIdleDisplaySleep as CFString,
            IOPMAssertionLevel(kIOPMAssertionLevelOn),
            "PrismTV video playback" as CFString,
            &id
        )
        if result == kIOReturnSuccess {
            assertionID = id
        }
    }

    private func releaseAssertion() {
        guard let id = assertionID else { return }
        IOPMAssertionRelease(id)
        assertionID = nil
    }
}
