import Foundation

public enum ReminderPlanner {
    public static func canOffer(_ reminder: Reminder, item: Item?, fields: [ExtractedField], now: Date) -> Bool {
        guard reminder.deletedAt == nil, reminder.state == .suggested,
              let date = resolveFireDate(reminder, fields: fields), date > now else { return false }
        if reminder.itemId != nil {
            guard let item, item.deletedAt == nil else { return false }
            if let anchor = reminder.anchorFieldKey {
                return fields.contains {
                    $0.key == anchor && ($0.origin == .user
                        || DocumentFieldPolicy.allowsAutomaticField($0.key, type: $0.valueType, kind: item.kind))
                } && !(anchor == "dueDate" && fields.contains { $0.key == "paidAt" })
            }
        }
        return true
    }

    public static func suggestions(item: Item, fields: [ExtractedField], now: Date,
                                   timeZone: TimeZone = .current) -> [Reminder] {
        var out: [Reminder] = []

        if let due = fields.first(where: { $0.key == "dueDate" }),
           let (y, m, d) = ymd(due.value),
           let dueAt9 = localDate(year: y, month: m, day: d, hour: 9, timeZone: timeZone) {
            let fireAt = dueAt9.addingTimeInterval(-2 * 24 * 3600)
            if fireAt > now {
                out.append(reminder(item: item, title: "Due: \(item.title)",
                                    anchorFieldKey: "dueDate",
                                    offsetSeconds: -2 * 24 * 3600,
                                    fireAt: fireAt, timeZoneId: timeZone.identifier,
                                    now: now))
            }
        }

        if let flight = fields.first(where: { $0.key == "flightAt" }),
           let (y, mo, d, h, mi) = ymdhm(flight.value) {
            let flightTz = fields.first(where: { $0.key == "flightTimezone" })
                .flatMap { TimeZone(identifier: $0.value) } ?? timeZone
            if let depart = localDateTime(year: y, month: mo, day: d, hour: h,
                                          minute: mi, timeZone: flightTz) {
                let fireAt = depart.addingTimeInterval(-3 * 3600)
                if fireAt > now {
                    out.append(reminder(item: item, title: "Flight: \(item.title)",
                                        anchorFieldKey: "flightAt",
                                        offsetSeconds: -3 * 3600,
                                        fireAt: fireAt, timeZoneId: flightTz.identifier,
                                        now: now))
                }
            }
        }
        return out
    }

    public static func resolveFireDate(_ r: Reminder, fields: [ExtractedField]) -> Date? {
        if let fireAt = r.fireAt { return fireAt }
        guard let key = r.anchorFieldKey,
              let field = fields.first(where: { $0.key == key }) else { return nil }
        var anchor: Date?
        if let (y, mo, d, h, mi) = ymdhm(field.value) {
            anchor = localDateTime(year: y, month: mo, day: d, hour: h, minute: mi,
                                   timeZone: TimeZone(identifier: r.timeZoneId) ?? .current)
        } else if key == "dueDate", let (y, m, d) = ymd(field.value) {
            anchor = localDate(year: y, month: m, day: d, hour: 9,
                               timeZone: TimeZone(identifier: r.timeZoneId) ?? .current)
        } else if let parsed = ValueParsers.date(field.value, locale: Locale(identifier: "vi_VN"),
                                               now: Date()) {
            anchor = parsed.date
        }
        guard let anchor else { return nil }
        return anchor.addingTimeInterval(TimeInterval(r.offsetSeconds ?? 0))
    }

    public struct SchedulePlan: Sendable {
        public var toSchedule: [Reminder]
        public var toCancel: [String]
        public init(toSchedule: [Reminder], toCancel: [String]) {
            self.toSchedule = toSchedule
            self.toCancel = toCancel
        }
    }

    public static func plan(reminders: [Reminder], scheduledIds: Set<String>, now: Date,
                            limit: Int = 64) -> SchedulePlan {
        let candidates = reminders
            .filter { $0.deletedAt == nil && $0.state == .scheduled && $0.fireAt != nil && $0.fireAt! > now }
            .sorted { ($0.fireAt!, $0.id.uuidString) < ($1.fireAt!, $1.id.uuidString) }
        let top = Array(candidates.prefix(limit))
        let topIds = Set(top.map { $0.notificationId ?? $0.id.uuidString })
        let toSchedule = top.filter { !scheduledIds.contains($0.notificationId ?? $0.id.uuidString) }
        let toCancel = scheduledIds.subtracting(topIds).sorted()
        return SchedulePlan(toSchedule: toSchedule, toCancel: toCancel)
    }

    public static func overdue(_ reminders: [Reminder], now: Date) -> [Reminder] {
        reminders.filter {
            ($0.state == .scheduled || $0.state == .fired)
                && $0.fireAt != nil && $0.fireAt! < now
        }
    }

    // MARK: - helpers

    private static func reminder(item: Item, title: String, anchorFieldKey: String,
                                 offsetSeconds: Int, fireAt: Date, timeZoneId: String,
                                 now: Date) -> Reminder {
        Reminder(id: UUID(), createdAt: now, updatedAt: now, deletedAt: nil,
                 deviceId: item.deviceId, itemId: item.id, title: title,
                 anchorFieldKey: anchorFieldKey, offsetSeconds: offsetSeconds,
                 fireAt: fireAt, timeZoneId: timeZoneId,
                 origin: .suggested, state: .suggested, notificationId: nil)
    }

    private static func ymd(_ s: String) -> (Int, Int, Int)? {
        guard let m = s.wholeMatch(of: /(\d{4})-(\d{1,2})-(\d{1,2})/) else { return nil }
        return (Int(m.1)!, Int(m.2)!, Int(m.3)!)
    }

    private static func ymdhm(_ s: String) -> (Int, Int, Int, Int, Int)? {
        guard let m = s.wholeMatch(of: /(\d{4})-(\d{1,2})-(\d{1,2})[T ](\d{1,2}):(\d{1,2})/) else {
            return nil
        }
        return (Int(m.1)!, Int(m.2)!, Int(m.3)!, Int(m.4)!, Int(m.5)!)
    }

    private static func calendar(in tz: TimeZone) -> Calendar {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = tz
        return cal
    }

    private static func localDate(year: Int, month: Int, day: Int, hour: Int,
                                  timeZone: TimeZone) -> Date? {
        calendar(in: timeZone).date(from: DateComponents(
            year: year, month: month, day: day, hour: hour))
    }

    private static func localDateTime(year: Int, month: Int, day: Int, hour: Int,
                                      minute: Int, timeZone: TimeZone) -> Date? {
        calendar(in: timeZone).date(from: DateComponents(
            year: year, month: month, day: day, hour: hour, minute: minute))
    }
}
