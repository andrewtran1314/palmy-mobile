import Foundation
import UserNotifications
import PalmyCore

/// UN categories, actions and the center delegate. Actions run without
/// opening the app; tapping a notification deep-links via `onOpen*`.
final class NotificationDelegate: NSObject, UNUserNotificationCenterDelegate {
    static let shared = NotificationDelegate()

    weak var env: AppEnvironment?
    var onOpenItem: (UUID) -> Void = { _ in }
    var onOpenSubscription: () -> Void = {}
    var onMeetingInactivity: (UUID, Bool) -> Void = { _, _ in }

    private override init() { super.init() }

    /// Category ids match NotificationCopy.categoryId.
    func register() {
        let c = UNUserNotificationCenter.current()
        c.delegate = self
        let bills = UNNotificationCategory(
            identifier: "bill",
            actions: [
                UNNotificationAction(identifier: "PALMY_MARK_DONE",
                                     title: String(localized: "Mark paid")),
                UNNotificationAction(identifier: "PALMY_SNOOZE_HOUR",
                                     title: String(localized: "Snooze 1 hour")),
                UNNotificationAction(identifier: "PALMY_REMIND_TOMORROW",
                                     title: String(localized: "Remind me tomorrow")),
            ], intentIdentifiers: [])
        let reminders = UNNotificationCategory(
            identifier: "reminder",
            actions: [
                UNNotificationAction(identifier: "PALMY_MARK_DONE",
                                     title: String(localized: "Done")),
                UNNotificationAction(identifier: "PALMY_SNOOZE_HOUR",
                                     title: String(localized: "Snooze 1 hour")),
                UNNotificationAction(identifier: "PALMY_REMIND_TOMORROW",
                                     title: String(localized: "Remind me tomorrow")),
            ], intentIdentifiers: [])
        let renewals = UNNotificationCategory(
            identifier: "renewal",
            actions: [
                UNNotificationAction(identifier: "PALMY_MARK_CANCELLED",
                                     title: String(localized: "Mark cancelled")),
                UNNotificationAction(identifier: "PALMY_REMIND_TOMORROW",
                                     title: String(localized: "Remind me tomorrow")),
            ], intentIdentifiers: [])
        let inactivity = UNNotificationCategory(identifier: "meeting-inactivity", actions: [
            UNNotificationAction(identifier: "PALMY_KEEP_MEETING_RECORDING",
                                 title: String(localized: "Keep recording")),
        ], intentIdentifiers: [])
        c.setNotificationCategories([bills, reminders, renewals, inactivity])
    }

    /// Foreground delivery: banner + list, not silent.
    func userNotificationCenter(_ center: UNUserNotificationCenter,
                                willPresent notification: UNNotification) async
        -> UNNotificationPresentationOptions {
        [.banner, .list, .sound]
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter,
                                didReceive response: UNNotificationResponse) async {
        let info = response.notification.request.content.userInfo
        if let id = (info["meetingRecordingId"] as? String).flatMap(UUID.init(uuidString:)) {
            if response.actionIdentifier == "PALMY_KEEP_MEETING_RECORDING" {
                await MainActor.run { onMeetingInactivity(id, true) }
            } else if response.actionIdentifier == UNNotificationDefaultActionIdentifier {
                await MainActor.run { onMeetingInactivity(id, false) }
            }
            return
        }
        let reminderId = (info["reminderId"] as? String).flatMap(UUID.init(uuidString:))
        switch response.actionIdentifier {
        case "PALMY_MARK_DONE":
            await mutateReminder(reminderId) { $0.state = .done }
        case "PALMY_SNOOZE_HOUR":
            await mutateReminder(reminderId) {
                $0.state = .scheduled
                $0.fireAt = Date().addingTimeInterval(3600)
            }
        case "PALMY_REMIND_TOMORROW":
            await mutateReminder(reminderId) {
                $0.state = .scheduled
                let tomorrow = Calendar.current
                    .date(byAdding: .day, value: 1, to: Date()) ?? Date()
                $0.fireAt = Calendar.current
                    .date(bySettingHour: 9, minute: 0, second: 0, of: tomorrow) ?? tomorrow
            }
        case "PALMY_MARK_CANCELLED":
            await markSubscriptionCancelled(info)
        case UNNotificationDefaultActionIdentifier:
            if let s = info["itemId"] as? String, let id = UUID(uuidString: s) {
                await MainActor.run { onOpenItem(id) }
            } else if info["subId"] != nil {
                await MainActor.run { onOpenSubscription() }
            }
        default:
            break
        }
    }

    private func mutateReminder(_ id: UUID?,
                                _ mutate: (inout Reminder) -> Void) async {
        guard let env, let id,
              var r = try? env.repo.reminder(id: id) else { return }
        mutate(&r)
        try? env.repo.saveReminder(r)
        await env.rescheduleNotifications()
    }

    private func markSubscriptionCancelled(_ info: [AnyHashable: Any]) async {
        guard let env,
              let s = info["subId"] as? String, let id = UUID(uuidString: s),
              var sub = (try? env.repo.subscriptions())?
                  .first(where: { $0.id == id }) else { return }
        sub.status = .cancelled
        sub.updatedAt = Date()
        try? env.repo.save(sub)
        try? env.repo.syncSubscriptionReminders(now: Date(), deviceId: env.deviceId)
        await env.rescheduleNotifications()
    }
}
