import Foundation
import UserNotifications
import PalmyCore

/// Abstraction over UNUserNotificationCenter so tests can fake it.
public protocol NotificationCenterProtocol: Sendable {
    func pendingRequests() async -> [String]           // identifiers
    func schedule(id: String, title: String, date: Date, timeZoneId: String) async throws
    func cancel(ids: [String]) async
}

public struct SystemNotificationCenter: NotificationCenterProtocol {
    let center: UNUserNotificationCenter
    public init(center: UNUserNotificationCenter = .current()) { self.center = center }

    public func pendingRequests() async -> [String] {
        await center.pendingNotificationRequests().map(\.identifier)
    }

    public func schedule(id: String, title: String, date: Date, timeZoneId: String) async throws {
        let content = UNMutableNotificationContent()
        content.title = "Palmy"
        content.body = title
        content.sound = .default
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

/// Applies ReminderPlanner.plan to the notification center.
public struct NotificationAdapter: Sendable {
    let center: NotificationCenterProtocol
    let now: @Sendable () -> Date

    public init(center: NotificationCenterProtocol, now: @escaping @Sendable () -> Date = Date.init) {
        self.center = center
        self.now = now
    }

    public func apply(reminders: [Reminder]) async {
        let scheduled = Set(await center.pendingRequests())
        let plan = ReminderPlanner.plan(reminders: reminders, scheduledIds: scheduled, now: now())
        for reminder in plan.toSchedule {
            guard let fireAt = reminder.fireAt else { continue }
            let id = reminder.notificationId ?? reminder.id.uuidString
            try? await center.schedule(id: id, title: reminder.title,
                                       date: fireAt, timeZoneId: reminder.timeZoneId)
        }
        await center.cancel(ids: plan.toCancel)
    }

    /// Cancels every pending notification (used by Settings → Delete all).
    public func cancelAllPending() async {
        await center.cancel(ids: await center.pendingRequests())
    }
}
