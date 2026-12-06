import Foundation

/// Pre-rendered local-notification content. Rendered at schedule time in the
/// app language, so templates live here in en + vi (no xcstrings round-trip).
public struct NotificationPayload: Sendable, Equatable {
    public var title: String
    public var body: String
    /// UN threadIdentifier groups bills / renewals / reminders.
    public var threadId: String
    /// UN category identifier → action set ("bill" | "renewal" | "reminder").
    public var categoryId: String
    /// Due today or overdue → .timeSensitive; otherwise .active.
    public var timeSensitive: Bool
    public var reminderId: UUID
    public var itemId: UUID?
    public var subscriptionId: UUID?

    public init(title: String, body: String, threadId: String, categoryId: String,
                timeSensitive: Bool, reminderId: UUID,
                itemId: UUID?, subscriptionId: UUID?) {
        self.title = title; self.body = body
        self.threadId = threadId; self.categoryId = categoryId
        self.timeSensitive = timeSensitive
        self.reminderId = reminderId
        self.itemId = itemId; self.subscriptionId = subscriptionId
    }
}

/// Everything the copy builder needs that isn't on the reminder row.
public struct ReminderContext: Sendable {
    public var item: Item?
    public var fields: [ExtractedField]
    public var subscription: Subscription?

    public init(item: Item? = nil, fields: [ExtractedField] = [],
                subscription: Subscription? = nil) {
        self.item = item; self.fields = fields; self.subscription = subscription
    }
}

public enum NotificationCopy {

    /// Builds title/body/thread/category for a reminder about to be scheduled.
    /// `locale` follows the app language (en/vi).
    public static func payload(for r: Reminder, context: ReminderContext,
                               now: Date, locale: Locale,
                               calendar: Calendar = .current) -> NotificationPayload {
        let vi = locale.identifier.hasPrefix("vi")
        let cal = calendar
        if let sub = context.subscription {
            return renewal(r, sub: sub, now: now, vi: vi, cal: cal)
        }
        if let item = context.item, item.kind == .bill {
            return bill(r, item: item, fields: context.fields, now: now, vi: vi, cal: cal)
        }
        // Plain reminder: its own title; body = the linked note's first line.
        let body = context.item?.rawText.split(separator: "\n").first.map(String.init) ?? ""
        return NotificationPayload(
            title: r.title, body: body,
            threadId: "reminders", categoryId: "reminder",
            timeSensitive: false, reminderId: r.id,
            itemId: r.itemId, subscriptionId: nil)
    }

    // MARK: - bills

    private static func bill(_ r: Reminder, item: Item, fields: [ExtractedField],
                             now: Date, vi: Bool, cal: Calendar) -> NotificationPayload {
        let due = fields.first { $0.key == "dueDate" }
            .flatMap { dateFromField($0.value, cal: cal) }
            ?? r.fireAt ?? now
        let days = daysUntil(due, now: now, cal: cal)
        let thing = item.title
        let title: String
        switch days {
        case ..<0:
            title = vi ? "\(thing) đã quá hạn" : "\(thing) is overdue"
        case 0:
            title = vi ? "\(thing) đến hạn hôm nay" : "\(thing) due today"
        case 1:
            title = vi ? "\(thing) đến hạn ngày mai" : "\(thing) due tomorrow"
        default:
            title = vi ? "\(thing) đến hạn trong \(days) ngày" : "\(thing) due in \(days) days"
        }
        var facts: [String] = []
        if let amount = fields.first(where: { $0.key == "amount" })?.value,
           let d = Decimal(string: amount.replacingOccurrences(of: " ", with: "")),
           let cur = fields.first(where: { $0.key == "currency" })?.value {
            facts.append(d.formatted(.currency(code: cur)
                .precision(.fractionLength(0...2)).locale(Locale.current)))
        }
        if let vendor = fields.first(where: { $0.key == "vendor" })?.value,
           !vendor.isEmpty {
            facts.append(vendor)
        }
        return NotificationPayload(
            title: title, body: facts.joined(separator: " · "),
            threadId: "bills", categoryId: "bill",
            timeSensitive: days <= 0, reminderId: r.id,
            itemId: r.itemId, subscriptionId: nil)
    }

    // MARK: - renewals

    private static func renewal(_ r: Reminder, sub: Subscription,
                                now: Date, vi: Bool, cal: Calendar) -> NotificationPayload {
        // The event the notification warns about: trial end when that is what
        // fires next, otherwise the renewal date.
        let isTrial: Bool
        let event: Date
        if let trial = sub.trialEndsAt, trial > now && trial <= sub.nextRenewal {
            isTrial = true; event = trial
        } else {
            isTrial = false; event = sub.nextRenewal
        }
        let days = daysUntil(event, now: now, cal: cal)
        let title: String
        if isTrial {
            switch days {
            case ..<0:
                title = vi ? "\(sub.name) đã hết dùng thử" : "\(sub.name) trial ended"
            case 0:
                title = vi ? "\(sub.name) hết dùng thử hôm nay" : "\(sub.name) trial ends today"
            case 1:
                title = vi ? "\(sub.name) hết dùng thử ngày mai" : "\(sub.name) trial ends tomorrow"
            default:
                title = vi ? "\(sub.name) hết dùng thử trong \(days) ngày"
                           : "\(sub.name) trial ends in \(days) days"
            }
        } else {
            switch days {
            case ..<0:
                title = vi ? "\(sub.name) đã gia hạn" : "\(sub.name) renewed"
            case 0:
                title = vi ? "\(sub.name) gia hạn hôm nay" : "\(sub.name) renews today"
            case 1:
                title = vi ? "\(sub.name) gia hạn ngày mai" : "\(sub.name) renews tomorrow"
            default:
                title = vi ? "\(sub.name) gia hạn trong \(days) ngày"
                           : "\(sub.name) renews in \(days) days"
            }
        }
        let body: String
        if isTrial {
            body = vi ? "Hủy hôm nay nếu bạn không cần nữa"
                      : "Cancel today if you don't need it"
        } else {
            let amount = Decimal(string: sub.amount) ?? 0
            let cycle: String = switch sub.cycle {
            case .week: vi ? "hàng tuần" : "weekly"
            case .month, .custom: vi ? "hàng tháng" : "monthly"
            case .year: vi ? "hàng năm" : "yearly"
            }
            body = "\(amount.formatted(.currency(code: sub.currency).precision(.fractionLength(0...2)).locale(Locale.current))) · \(cycle)"
        }
        return NotificationPayload(
            title: title, body: body,
            threadId: "renewals", categoryId: "renewal",
            timeSensitive: days <= 0, reminderId: r.id,
            itemId: r.itemId, subscriptionId: sub.id)
    }

    // MARK: - helpers

    private static func daysUntil(_ event: Date, now: Date, cal: Calendar) -> Int {
        let e = cal.startOfDay(for: event)
        let n = cal.startOfDay(for: now)
        return cal.dateComponents([.day], from: n, to: e).day ?? 0
    }

    private static func dateFromField(_ value: String, cal: Calendar) -> Date? {
        let f = DateFormatter()
        f.calendar = cal; f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd"
        return f.date(from: String(value.prefix(10)))
    }
}
