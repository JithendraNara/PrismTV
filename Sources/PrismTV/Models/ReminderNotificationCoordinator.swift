import Foundation
import StalkerKit
import UserNotifications

/// Ad-hoc-safe macOS `UNUserNotificationCenter` bridge for live program kickoff reminders.
/// Guards all center calls behind `Bundle.main.bundleIdentifier != nil` so CLI/unit test runs
/// never throw an `NSException`, while AppModel also runs a guaranteed in-app fallback alert banner.
@MainActor
final class ReminderNotificationCoordinator: NSObject, UNUserNotificationCenterDelegate {
    nonisolated static let categoryID = "PRISMTV_KICKOFF"
    nonisolated static let tuneNowActionID = "TUNE_NOW"

    var onTuneReminder: ((String, UUID) -> Void)?

    private var isConfigured = false

    private var supportsSystemNotifications: Bool {
        Bundle.main.bundleIdentifier != nil
    }

    func configureIfAvailable() {
        guard supportsSystemNotifications, !isConfigured else { return }
        isConfigured = true
        let center = UNUserNotificationCenter.current()
        center.delegate = self

        let tuneAction = UNNotificationAction(
            identifier: Self.tuneNowActionID,
            title: "Tune Channel Now",
            options: [.foreground]
        )
        let category = UNNotificationCategory(
            identifier: Self.categoryID,
            actions: [tuneAction],
            intentIdentifiers: [],
            options: []
        )
        center.setNotificationCategories([category])
    }

    func schedule(_ reminder: ProgramReminder) {
        guard supportsSystemNotifications else { return }
        configureIfAvailable()

        Task { @MainActor in
            let center = UNUserNotificationCenter.current()
            let granted = (try? await center.requestAuthorization(options: [.alert, .sound])) ?? false
            guard granted else { return }
            let fireDate = reminder.startTime.addingTimeInterval(-TimeInterval(reminder.leadSeconds))
            let interval = max(5, fireDate.timeIntervalSinceNow)

            let content = UNMutableNotificationContent()
            content.title = "Starting Soon: \(reminder.channelName)"
            content.body = reminder.programTitle
            content.sound = .default
            content.categoryIdentifier = Self.categoryID
            content.userInfo = [
                "channelID": reminder.channelID,
                "portalID": reminder.portalID.uuidString,
                "reminderID": reminder.id,
            ]

            let trigger = UNTimeIntervalNotificationTrigger(timeInterval: interval, repeats: false)
            let req = UNNotificationRequest(identifier: reminder.id, content: content, trigger: trigger)
            try? await center.add(req)
        }
    }

    func cancel(reminderID: String) {
        guard supportsSystemNotifications else { return }
        UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: [reminderID])
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        completionHandler([.banner, .sound])
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping () -> Void
    ) {
        let info = response.notification.request.content.userInfo
        let channelID = info["channelID"] as? String
        let portalIDStr = info["portalID"] as? String
        let action = response.actionIdentifier

        if action == Self.tuneNowActionID || action == UNNotificationDefaultActionIdentifier,
           let channelID,
           let portalIDStr,
           let portalID = UUID(uuidString: portalIDStr) {
            Task { @MainActor [weak self] in
                self?.onTuneReminder?(channelID, portalID)
            }
        }
        completionHandler()
    }
}
