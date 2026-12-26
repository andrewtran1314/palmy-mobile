import Foundation
import UserNotifications
import PalmyCore

/// UN categories, actions and the center delegate. Actions run without
/// opening the app; tapping a notification deep-links via `onOpen*`.
final class NotificationDelegate: NSObject, UNUserNotificationCenterDelegate {
    static let shared = NotificationDelegate()

    weak var env: AppEnvironment?
    enum Destination: Equatable { case item(UUID), reminders(UUID), subscriptions }
    @MainActor private var pendingDestination: Destination?
    /// A tap/action that arrived before the store activated (cold launch).
    /// Replayed by `flushPendingAct` once the shell binds a store.
    @MainActor private var pendingAct: (action: String, reminderId: UUID,
                                        subId: UUID?, fireAt: Date?, category: String)?
    @MainActor var onOpen: ((Destination) -> Void)? {
        didSet {
            if let onOpen, let pendingDestination {
                self.pendingDestination = nil
                onOpen(pendingDestination)
            }
        }
    }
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
    @MainActor
    func userNotificationCenter(_ center: UNUserNotificationCenter,
                                willPresent notification: UNNotification) async
        -> UNNotificationPresentationOptions {
        [.banner, .list, .sound]
    }

    /// @MainActor: a nonisolated async `didReceive` finishes on a
    /// cooperative-pool thread, so its bridged ObjC completion handler runs
    /// off-main — and iOS performs scene snapshot/state-restoration work on
    /// that completion path, which asserts main-thread and kills the app
    /// (EXC_CRASH/SIGABRT when tapping a reminder notification). Keeping the
    /// body main-isolated puts the completion back on main.
    @MainActor
    func userNotificationCenter(_ center: UNUserNotificationCenter,
                                didReceive response: UNNotificationResponse) async {
        let info = response.notification.request.content.userInfo
        let category = response.notification.request.content.categoryIdentifier
        NotiTrace.mark("recv:\(response.actionIdentifier):\(category)")
        if let id = (info["meetingRecordingId"] as? String).flatMap(UUID.init(uuidString:)) {
            NotiTrace.mark("recv:meeting")
            if response.actionIdentifier == "PALMY_KEEP_MEETING_RECORDING" {
                await MainActor.run { onMeetingInactivity(id, true) }
            } else if response.actionIdentifier == UNNotificationDefaultActionIdentifier {
                await MainActor.run { onMeetingInactivity(id, false) }
                NotiTrace.markSettled()
            } else {
                NotiTrace.mark("settled")
            }
            NotiTrace.mark("recv:done")
            return
        }
        guard let reminderId = (info["reminderId"] as? String).flatMap(UUID.init(uuidString:)) else {
            NotiTrace.mark("recv:skip:noid")
            return
        }
        let subId = (info["subId"] as? String).flatMap(UUID.init(uuidString:))
        await act(response.actionIdentifier, reminderId: reminderId, subId: subId,
                  fireAt: (info["fireAt"] as? Double).map(Date.init(timeIntervalSince1970:)),
                  category: category)
    }

    @MainActor
    func act(_ action: String, reminderId: UUID, subId: UUID?, fireAt: Date?, category: String) async {
        // `env.repo` is an IUO: nil until the store activates — touching it
        // here (e.g. notification tap during cold launch) would trap, and
        // `try?` cannot catch an IUO crash. Queue the action for replay
        // instead of dropping the deep-link entirely.
        NotiTrace.mark("act:begin:\(action):\(category)")
        guard let env else { NotiTrace.mark("act:skip:noenv"); return }
        guard let repo = env.repo else {
            pendingAct = (action, reminderId, subId, fireAt, category)
            NotiTrace.mark("act:pending:norepo")
            return
        }
        guard let reminder = try? repo.reminder(id: reminderId),
              [.scheduled, .fired].contains(reminder.state) else {
            NotiTrace.mark("act:skip:noreminder"); return
        }
        if let fireAt, let current = reminder.fireAt, abs(current.timeIntervalSince(fireAt)) >= 0.001 {
            NotiTrace.mark("act:skip:stale"); return
        }
        let item = reminder.itemId.flatMap { id -> Item? in
            guard let i = try? repo.item(id: id), i.deletedAt == nil else { return nil }
            return i
        }
        let subscriptionId = subId.flatMap { reminder.anchorFieldKey == "sub:\($0.uuidString)" ? $0 : nil }
        if reminder.itemId != nil, item == nil, subscriptionId == nil {
            NotiTrace.mark("act:skip:noitem"); return
        }
        let now = env.now()
        switch action {
        case "PALMY_MARK_DONE":
            if category == "bill", reminder.anchorFieldKey == "dueDate", let item, item.kind == .bill {
                try? repo.markBillPaid(id: item.id, now: now)
            } else {
                mutateReminder(reminder, repo: repo) { $0.state = .done }
            }
        case "PALMY_SNOOZE_HOUR":
            mutateReminder(reminder, repo: repo) {
                $0.state = .scheduled
                $0.fireAt = now.addingTimeInterval(3600)
            }
        case "PALMY_REMIND_TOMORROW":
            mutateReminder(reminder, repo: repo) {
                $0.state = .scheduled
                $0.fireAt = RemindMePicks.tomorrowMorning(now: now, calendar: .current)
                $0.timeZoneId = TimeZone.current.identifier
            }
        case "PALMY_MARK_CANCELLED":
            guard let subscriptionId else { NotiTrace.mark("act:skip:nosub"); return }
            markSubscriptionCancelled(subscriptionId, repo: repo, env: env)
        case UNNotificationDefaultActionIdentifier:
            let destination: Destination = subscriptionId != nil ? .subscriptions
                : item.map { .item($0.id) } ?? .reminders(reminder.id)
            NotiTrace.mark("act:dest:\(destination)")
            if let onOpen { onOpen(destination) } else { pendingDestination = destination }
            NotiTrace.mark("act:done")
            return
        default:
            NotiTrace.mark("act:skip:unknown")
            return
        }
        NotiTrace.mark("act:mutated")
        await env.rescheduleNotifications()
        NotiTrace.mark("act:done")
        // Action buttons run in the background — no UI is presented, so the
        // path is complete here; "settled" is written immediately (a delayed
        // task would likely die with the app suspending).
        NotiTrace.mark("settled")
    }

    /// Replay an action stashed while the store was still activating.
    /// Called by RootView once its view models are bound to a live store.
    @MainActor
    func flushPendingAct() async {
        guard let pending = pendingAct else { return }
        NotiTrace.mark("flush:begin")
        pendingAct = nil
        await act(pending.action, reminderId: pending.reminderId,
                  subId: pending.subId, fireAt: pending.fireAt, category: pending.category)
        NotiTrace.mark("flush:done")
        NotiTrace.markSettled()
    }

    private func mutateReminder(_ reminder: Reminder, repo: ItemRepository,
                                _ mutate: (inout Reminder) -> Void) {
        var r = reminder
        mutate(&r)
        try? repo.saveReminder(r)
    }

    private func markSubscriptionCancelled(_ id: UUID, repo: ItemRepository, env: AppEnvironment) {
        guard var sub = (try? repo.subscriptions())?
                  .first(where: { $0.id == id }) else { return }
        sub.status = .cancelled
        sub.updatedAt = env.now()
        try? repo.save(sub)
        try? repo.syncSubscriptionReminders(now: env.now(), deviceId: env.deviceId)
    }
}
