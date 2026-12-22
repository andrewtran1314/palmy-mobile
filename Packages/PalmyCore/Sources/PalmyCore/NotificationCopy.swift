import Foundation

/// Pre-rendered local-notification content. Rendered at schedule time in the
/// app language, so templates live here in en + vi (no xcstrings round-trip).
public struct NotificationPayload: Sendable, Equatable {
    public var title: String
    public var subtitle: String
    public var body: String
    /// UN threadIdentifier groups bills / renewals / reminders.
    public var threadId: String
    /// UN category identifier → action set ("bill" | "renewal" | "reminder").
    public var categoryId: String
    /// Due today or overdue → .timeSensitive; otherwise .active.
    public var timeSensitive: Bool
    /// UN relevanceScore: 1.0 overdue, 0.8 due today, 0.5 otherwise.
    public var relevanceScore: Double
    /// Local file URL for a UNNotificationAttachment thumbnail.
    public var thumbPath: URL?
    public var reminderId: UUID
    public var itemId: UUID?
    public var subscriptionId: UUID?

    public init(title: String, subtitle: String = "", body: String,
                threadId: String, categoryId: String,
                timeSensitive: Bool, relevanceScore: Double = 0.5,
                thumbPath: URL? = nil, reminderId: UUID,
                itemId: UUID?, subscriptionId: UUID?) {
        self.title = title; self.subtitle = subtitle; self.body = body
        self.threadId = threadId; self.categoryId = categoryId
        self.timeSensitive = timeSensitive
        self.relevanceScore = relevanceScore
        self.thumbPath = thumbPath
        self.reminderId = reminderId
        self.itemId = itemId; self.subscriptionId = subscriptionId
    }
}

/// Everything the copy builder needs that isn't on the reminder row.
public struct ReminderContext: Sendable {
    public var item: Item?
    public var fields: [ExtractedField]
    public var subscription: Subscription?
    /// First image attachment's local file — becomes the notification thumb.
    public var thumbURL: URL?

    public init(item: Item? = nil, fields: [ExtractedField] = [],
                subscription: Subscription? = nil, thumbURL: URL? = nil) {
        self.item = item; self.fields = fields; self.subscription = subscription
        self.thumbURL = thumbURL
    }
}

public enum NotificationCopy {

    /// Builds title/body/thread/category for a reminder about to be scheduled.
    /// `locale` follows the app language (en/vi).
    public static func payload(for r: Reminder, context: ReminderContext,
                               now: Date, locale: Locale,
                               calendar: Calendar = .current) -> NotificationPayload {
        let vi = locale.identifier.hasPrefix("vi")
        var cal = calendar
        if let zone = TimeZone(identifier: r.timeZoneId) { cal.timeZone = zone }
        if let sub = context.subscription {
            return renewal(r, sub: sub, now: now, vi: vi, cal: cal,
                           loc: locale, thumb: context.thumbURL)
        }
        if let item = context.item, item.kind == .bill, r.anchorFieldKey == "dueDate",
           let due = context.fields.first(where: { $0.key == "dueDate" }).flatMap({ dateFromField($0.value, cal: cal) }) {
            return bill(r, item: item, fields: context.fields, now: now, vi: vi,
                        cal: cal, loc: locale, due: due, thumb: context.thumbURL)
        }
        // Plain reminder: title is the thing; body gives context — the linked
        // note's first line, else its title, else when it fires.
        var body = context.item?.rawText.split(separator: "\n")
            .first.map(String.init) ?? ""
        if body.isEmpty, let item = context.item, item.title != r.title {
            body = item.title
        }
        if body.isEmpty, let t = r.fireAt {
            let time = t.formatted(.dateTime.hour().minute().locale(locale))
            body = vi ? "Đến giờ \(time)" : "At \(time)"
        }
        return NotificationPayload(
            title: clamp(r.title, 80), body: clamp(body, 200),
            threadId: "reminders", categoryId: "reminder",
            timeSensitive: false, relevanceScore: 0.5,
            thumbPath: context.thumbURL, reminderId: r.id,
            itemId: r.itemId, subscriptionId: nil)
    }

    // MARK: - bills

    private static func bill(_ r: Reminder, item: Item, fields: [ExtractedField],
                             now: Date, vi: Bool, cal: Calendar,
                             loc: Locale, due: Date, thumb: URL?) -> NotificationPayload {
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
           let d = ValueParsers.money(amount),
           let cur = fields.first(where: { $0.key == "currency" })?.value {
            facts.append(d.formatted(.currency(code: cur)
                .precision(.fractionLength(0...2)).locale(loc)))
        }
        // Bill due dates are calendar days — never show a midnight time.
        let dueDay = dayLabel(due, cal: cal, locale: loc)
        facts.append(vi ? "Hạn \(dueDay)" : "Due \(dueDay)")
        let vendor = fields.first(where: { $0.key == "vendor" })?.value ?? ""
        return NotificationPayload(
            title: clamp(title, 80), subtitle: clamp(vendor, 80),
            body: clamp(facts.joined(separator: " · "), 200),
            threadId: "bills", categoryId: "bill",
            timeSensitive: days <= 0,
            relevanceScore: days < 0 ? 1.0 : (days == 0 ? 0.8 : 0.5),
            thumbPath: thumb, reminderId: r.id,
            itemId: r.itemId, subscriptionId: nil)
    }

    // MARK: - renewals

    private static func renewal(_ r: Reminder, sub: Subscription,
                                now: Date, vi: Bool, cal: Calendar,
                                loc: Locale, thumb: URL?) -> NotificationPayload {
        // The event the notification warns about: trial end when that is what
        // fires next, otherwise the renewal date.
        let isTrial: Bool
        let event: Date
        if let trial = sub.trialEndsAt,
           r.notificationId?.hasSuffix(":trial") == true
                || (r.notificationId == nil && trial > now && trial <= sub.nextRenewal) {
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
            let date = dayLabel(event, cal: cal, locale: loc)
            body = "\(amount.formatted(.currency(code: sub.currency).precision(.fractionLength(0...2)).locale(loc))) · \(cycle) · \(date)"
        }
        return NotificationPayload(
            title: clamp(title, 80), body: clamp(body, 200),
            threadId: "renewals", categoryId: "renewal",
            timeSensitive: days <= 0,
            relevanceScore: days < 0 ? 1.0 : (days == 0 ? 0.8 : 0.5),
            thumbPath: thumb, reminderId: r.id,
            itemId: r.itemId, subscriptionId: sub.id)
    }

    // MARK: - helpers

    /// Lock-screen-safe truncation with an ellipsis.
    private static func clamp(_ s: String, _ n: Int) -> String {
        s.count <= n ? s : String(s.prefix(n - 1)) + "…"
    }

    private static func daysUntil(_ event: Date, now: Date, cal: Calendar) -> Int {
        let e = cal.startOfDay(for: event)
        let n = cal.startOfDay(for: now)
        return cal.dateComponents([.day], from: n, to: e).day ?? 0
    }

    private static func dateFromField(_ value: String, cal: Calendar) -> Date? {
        let f = DateFormatter()
        f.calendar = cal; f.locale = Locale(identifier: "en_US_POSIX"); f.timeZone = cal.timeZone
        f.dateFormat = "yyyy-MM-dd"
        return f.date(from: String(value.prefix(10)))
    }

    private static func dayLabel(_ date: Date, cal: Calendar, locale: Locale) -> String {
        date.formatted(Date.FormatStyle(locale: locale, calendar: cal, timeZone: cal.timeZone).day().month(.abbreviated))
    }
}
