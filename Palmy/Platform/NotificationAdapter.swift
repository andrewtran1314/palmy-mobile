import Foundation
import CryptoKit
import UserNotifications
import PalmyCore

/// Abstraction over UNUserNotificationCenter so tests can fake it.
public struct PendingReminderNotification: Sendable {
    public let id: String
    public let revision: String?
    public let isReminder: Bool

    public init(id: String, revision: String?, isReminder: Bool) {
        self.id = id
        self.revision = revision
        self.isReminder = isReminder
    }
}

public protocol NotificationCenterProtocol: Sendable {
    func pendingRequests() async -> [PendingReminderNotification]
    func deliveredReminderIds() async -> [String]
    func removeDelivered(ids: [String]) async
    func schedule(id: String, payload: NotificationPayload,
                  date: Date, timeZoneId: String) async throws
    func cancel(ids: [String]) async
}

public struct SystemNotificationCenter: NotificationCenterProtocol {
    let center: UNUserNotificationCenter
    public init(center: UNUserNotificationCenter = .current()) { self.center = center }

    public func pendingRequests() async -> [PendingReminderNotification] {
        await center.pendingNotificationRequests().map { request in
            PendingReminderNotification(id: request.identifier, revision: request.content.userInfo["revision"] as? String,
                                        isReminder: request.content.userInfo["reminderId"] != nil)
        }
    }

    public func deliveredReminderIds() async -> [String] {
        await center.deliveredNotifications().compactMap {
            $0.request.content.userInfo["reminderId"] == nil ? nil : $0.request.identifier
        }
    }

    public func removeDelivered(ids: [String]) async {
        center.removeDeliveredNotifications(withIdentifiers: ids)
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
        let staging = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: staging) }
        if let thumb = payload.thumbPath {
            let copy = staging.appendingPathComponent(thumb.lastPathComponent)
            if (try? FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)) != nil,
               (try? FileManager.default.copyItem(at: thumb, to: copy)) != nil,
               let attachment = try? UNNotificationAttachment(identifier: payload.reminderId.uuidString, url: copy) {
                content.attachments = [attachment]
            }
        }
        var info: [String: Any] = ["reminderId": payload.reminderId.uuidString,
                                   "fireAt": date.timeIntervalSince1970,
                                   "revision": NotificationAdapter.revision(payload, date: date)]
        if let itemId = payload.itemId { info["itemId"] = itemId.uuidString }
        if let subId = payload.subscriptionId { info["subId"] = subId.uuidString }
        content.userInfo = info
        let trigger = UNCalendarNotificationTrigger(dateMatching: Self.triggerComponents(for: date), repeats: false)
        try await center.add(UNNotificationRequest(identifier: id, content: content, trigger: trigger))
    }

    static func triggerComponents(for date: Date) -> DateComponents {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        var components = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
        components.calendar = calendar
        components.timeZone = .gmt
        return components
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
        let pending = await center.pendingRequests()
        let scheduled = Dictionary(pending.filter(\.isReminder).map { ($0.id, $0.revision) },
                                   uniquingKeysWith: { _, last in last })
        let active = reminders.filter { $0.deletedAt == nil && ($0.state == .scheduled || $0.state == .fired) }
        let limit = max(0, 64 - max(1, pending.filter { !$0.isReminder }.count))
        let plan = ReminderPlanner.plan(reminders: active, scheduledIds: [], now: now(), limit: limit)
        let target = Set(plan.toSchedule.map { $0.notificationId ?? $0.id.uuidString })
        await center.cancel(ids: Array(Set(scheduled.keys).subtracting(target)))
        var removeDelivered = Set(await center.deliveredReminderIds()).subtracting(active.map { $0.notificationId ?? $0.id.uuidString })
        for reminder in plan.toSchedule {
            guard let fireAt = reminder.fireAt else { continue }
            let id = reminder.notificationId ?? reminder.id.uuidString
            let payload = NotificationCopy.payload(
                for: reminder, context: context(reminder),
                now: fireAt, locale: locale())
            if let previous = scheduled[id], previous == Self.revision(payload, date: fireAt) { continue }
            removeDelivered.insert(id)
            try? await center.schedule(id: id, payload: payload,
                                       date: fireAt, timeZoneId: reminder.timeZoneId)
        }
        await center.removeDelivered(ids: Array(removeDelivered))
    }

    static func revision(_ payload: NotificationPayload, date: Date) -> String {
        let parts = [payload.title, payload.subtitle, payload.body, payload.categoryId, payload.threadId,
                     String(payload.timeSensitive), String(payload.relevanceScore), payload.thumbPath?.path ?? "",
                     payload.itemId?.uuidString ?? "", payload.subscriptionId?.uuidString ?? "", String(date.timeIntervalSince1970)]
        let encoded = (try? JSONEncoder().encode(parts)) ?? Data()
        return SHA256.hash(data: encoded).map { String(format: "%02x", $0) }.joined()
    }

    public func cancelAllPending() async {
        await center.cancel(ids: await center.pendingRequests().filter(\.isReminder).map(\.id))
        await center.removeDelivered(ids: await center.deliveredReminderIds())
    }
}
