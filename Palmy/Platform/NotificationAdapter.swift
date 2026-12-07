import Foundation
import UserNotifications
import PalmyCore

/// Abstraction over UNUserNotificationCenter so tests can fake it.
public protocol NotificationCenterProtocol: Sendable {
    func pendingRequests() async -> [String]           // identifiers
    func schedule(id: String, payload: NotificationPayload,
                  date: Date, timeZoneId: String) async throws
    func cancel(ids: [String]) async
}

public struct SystemNotificationCenter: NotificationCenterProtocol {
    let center: UNUserNotificationCenter
    public init(center: UNUserNotificationCenter = .current()) { self.center = center }

    public func pendingRequests() async -> [String] {
        await center.pendingNotificationRequests().map(\.identifier)
    }

    public func schedule(id: String, payload: NotificationPayload,
                         date: Date, timeZoneId: String) async throws {
        let content = UNMutableNotificationContent()
        content.title = payload.title
        content.subtitle = payload.subtitle
        content.body = payload.body
        content.sound = .default
        content.threadIdentifier = payload.threadId
        content.categoryIdentifier = payload.categoryId
        content.interruptionLevel = payload.timeSensitive ? .timeSensitive : .active
        content.relevanceScore = payload.relevanceScore
        if let thumb = payload.thumbPath,
           let att = try? UNNotificationAttachment(
               identifier: payload.reminderId.uuidString, url: thumb) {
            content.attachments = [att]
        }
        var info: [String: Any] = ["reminderId": payload.reminderId.uuidString]
        if let itemId = payload.itemId { info["itemId"] = itemId.uuidString }
        if let subId = payload.subscriptionId { info["subId"] = subId.uuidString }
        content.userInfo = info
        var cal = Calendar.current
        if let tz = TimeZone(identifier: timeZoneId) { cal.timeZone = tz }
        let trigger = UNCalendarNotificationTrigger(
            dateMatching: cal.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date),
            repeats: false)
        try await center.add(UNNotificationRequest(identifier: id, content: content, trigger: trigger))
    }

    public func cancel(ids: [String]) async {
        center.removePendingNotificationRequests(withIdentifiers: ids)
    }
}

/// Applies ReminderPlanner.plan to the notification center. `context` lazily
/// resolves the linked item / subscription / fields for copy building.
public struct NotificationAdapter: Sendable {
    let center: NotificationCenterProtocol
    let now: @Sendable () -> Date
    let context: @Sendable (Reminder) -> ReminderContext
    let locale: @Sendable () -> Locale

    public init(center: NotificationCenterProtocol,
                now: @escaping @Sendable () -> Date = Date.init,
                context: @escaping @Sendable (Reminder) -> ReminderContext = { _ in ReminderContext() },
                locale: @escaping @Sendable () -> Locale = { .current }) {
        self.center = center
        self.now = now
        self.context = context
        self.locale = locale
    }

    public func apply(reminders: [Reminder]) async {
        let scheduled = Set(await center.pendingRequests())
        let plan = ReminderPlanner.plan(reminders: reminders, scheduledIds: scheduled, now: now())
        for reminder in plan.toSchedule {
            guard let fireAt = reminder.fireAt else { continue }
            let id = reminder.notificationId ?? reminder.id.uuidString
            let payload = NotificationCopy.payload(
                for: reminder, context: context(reminder),
                now: now(), locale: locale())
            try? await center.schedule(id: id, payload: payload,
                                       date: fireAt, timeZoneId: reminder.timeZoneId)
        }
        await center.cancel(ids: plan.toCancel)
    }

    /// Cancels every pending notification (used by Settings → Delete all).
    public func cancelAllPending() async {
        await center.cancel(ids: await center.pendingRequests())
    }
}
