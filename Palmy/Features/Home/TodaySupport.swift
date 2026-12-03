import Foundation
import PalmyCore

// Shared models for the Today screen (v3 Today frame).

struct WeekEntry: Identifiable {
    let item: Item
    let date: Date
    let overdueDays: Int      // >0 when overdue
    let countdownDays: Int    // 0 today, 1 tomorrow, N in N days
    let amount: String?
    var id: UUID { item.id }
    var isOverdue: Bool { overdueDays > 0 }
}

enum PalmySay: Identifiable {
    case overdue(item: Item, dueDate: Date)
    case suggested(reminder: Reminder, itemTitle: String, dueWeekday: String, remindWeekday: String)

    var id: String {
        switch self {
        case .overdue(let item, _): return "od-\(item.id.uuidString)"
        case .suggested(let r, _, _, _): return "sg-\(r.id.uuidString)"
        }
    }

    var text: String {
        switch self {
        case .overdue(let item, let due):
            let wd = Self.weekday(due)
            return "Your \(item.title.lowercased()) was due \(wd). Paid it already?"
        case .suggested(_, let title, let dueWd, let remindWd):
            return "\(title) is due \(dueWd). I'll remind you \(remindWd) at 9."
        }
    }

    static func weekday(_ d: Date, calendar: Calendar = .current) -> String {
        d.formatted(.dateTime.weekday(.wide))
    }
}

enum DropInState {
    case processing, failed, ready, needsReview
}

struct FieldLabel {
    static let map: [String: String] = [
        "dueDate": "Due date",
        "billingPeriod": "Billing period",
        "issued": "Issued",
        "vendor": "Vendor",
        "amount": "Amount",
        "flightAt": "Flight",
        "bookingCode": "Booking code",
        "location": "Location",
        "from": "From",
        "to": "To",
        "paidAt": "Paid",
    ]

    static func label(_ key: String) -> String { map[key] ?? key }
}

extension ExtractedField {
    /// "Mon, 7 Dec 2026" for dates; "Tue, 8 Dec 2026, 07:30 (HAN)" for datetimes.
    var displayValue: String {
        switch valueType {
        case .date:
            guard let d = parsedDate else { return value }
            return d.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated).year())
        case .dateTime:
            guard let d = parsedDate else { return value }
            let base = d.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated).year()
                .hour().minute())
            if let tz = TimeZone(identifier: value), tz != TimeZone.current { return base }
            return base
        default:
            return value
        }
    }

    var parsedDate: Date? {
        // Date-only values are local calendar dates; datetimes carry their own offset.
        if value.count <= 10 {
            let f = DateFormatter()
            f.locale = Locale(identifier: "en_US_POSIX")
            f.dateFormat = "yyyy-MM-dd"
            return f.date(from: String(value.prefix(10)))
        }
        let iso = ISO8601DateFormatter()
        if let d = iso.date(from: value) { return d }
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd"
        return f.date(from: String(value.prefix(10)))
    }
}

extension Array where Element == ExtractedField {
    func value(_ key: String) -> ExtractedField? { first { $0.key == key } }
    func has(_ key: String) -> Bool { value(key) != nil }
}
