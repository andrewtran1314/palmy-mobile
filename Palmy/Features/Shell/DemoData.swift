import Foundation
import PalmyCore
import GRDB

#if DEBUG
/// Seeds the v3 mockup content when `-PalmyDemoData` is passed.
/// Dates are anchored to `env.now` so `-PalmyNow` produces the mockup's
/// exact relative story (Today = Thu 3 Dec).
enum DemoData {

    static func seedIfRequested(env: AppEnvironment) {
        let args = ProcessInfo.processInfo.arguments
        guard args.contains("-PalmyDemoData") else { return }
        guard let seeded = try? env.db.queue.read({ d in
            try Bool.fetchOne(d, sql: "SELECT EXISTS(SELECT 1 FROM item)")
        }), !seeded else { return }

        let now = env.now()
        let cal = Calendar.current
        let dev = env.deviceId
        func day(_ offset: Int, hour: Int = 9, minute: Int = 0) -> Date {
            let start = cal.startOfDay(for: now)
            return cal.date(byAdding: .day, value: offset, to: start)!
                .addingTimeInterval(TimeInterval(hour * 3600 + minute * 60))
        }
        func iso(_ d: Date) -> String {
            let f = DateFormatter()
            f.locale = Locale(identifier: "en_US_POSIX")
            f.dateFormat = "yyyy-MM-dd"
            return f.string(from: d)
        }
        func field(_ itemId: UUID, _ key: String, _ value: String,
                   type: FieldValueType = .text, conf: Double = 0.95,
                   origin: FieldOrigin = .ai) -> ExtractedField {
            ExtractedField(id: UUID(), createdAt: now, updatedAt: now, deletedAt: nil,
                           deviceId: dev, itemId: itemId, key: key, value: value,
                           valueType: type, confidence: conf, origin: origin)
        }
        func item(_ title: String, _ kind: ItemKind, _ status: ItemStatus,
                  created: Date, summary: String = "") -> Item {
            Item(id: UUID(), createdAt: created, updatedAt: now, deletedAt: nil,
                 deviceId: dev, source: .camera, kind: kind, title: title,
                 summary: summary, rawText: "", language: "vi", status: status,
                 contentHash: UUID().uuidString, duplicateOf: nil)
        }

        // 1. Water bill — overdue 2 days
        let water = item("Water bill", .bill, .ready, created: day(-4))
        let waterFields = [
            field(water.id, "vendor", "Hawacom"),
            field(water.id, "amount", "186,000 ₫"),
            field(water.id, "dueDate", iso(day(-2)), type: .date),
            field(water.id, "billingPeriod", "Nov 2026"),
        ]
        // 2. Electricity — due in 4 days, suggested reminder
        let elec = item("Electricity bill", .bill, .ready, created: day(-2), summary: "EVN Hà Nội")
        let elecFields = [
            field(elec.id, "vendor", "EVN Hà Nội"),
            field(elec.id, "amount", "1,284,500 ₫"),
            field(elec.id, "dueDate", iso(day(4)), type: .date),
            field(elec.id, "billingPeriod", "Nov 2026"),
        ]
        // 3. Flight — Tue 8 Dec 07:30
        let flight = item("VN 255", .travel, .ready, created: day(-1))
        let flightFields = [
            field(flight.id, "from", "HAN"),
            field(flight.id, "to", "SGN"),
            field(flight.id, "flightAt", iso(day(5)), type: .date),
            field(flight.id, "bookingCode", "ABC123"),
        ]
        // 4. Internet — due in 9 days
        let net = item("Internet bill", .bill, .ready, created: day(-3))
        let netFields = [
            field(net.id, "vendor", "FPT"),
            field(net.id, "amount", "265,000 ₫"),
            field(net.id, "dueDate", iso(day(9)), type: .date),
        ]
        // 5. Coffee receipt — today 08:12
        let coffee = item("Highlands Coffee", .receipt, .ready,
                          created: now.addingTimeInterval(-28 * 60))
        let coffeeFields = [field(coffee.id, "amount", "89,000 ₫")]
        // 6. VAT invoice — needsReview (low-confidence amount)
        let vat = item("VAT invoice", .receipt, .needsReview, created: day(-1))
        let vatFields = [
            field(vat.id, "vendor", "Điện Máy Xanh", conf: 0.9),
            field(vat.id, "amount", "4,320,000 ₫", conf: 0.5),
        ]
        // 7. Passport — yesterday
        let passport = item("Passport", .document, .ready, created: day(-1, hour: 18))
        // 8. Processing item
        let proc = item("Scan · just now", .other, .processing, created: now)

        do {
            try env.repo.insert(water, attachments: []); try env.repo.setFields(itemId: water.id, waterFields)
            try env.repo.insert(elec, attachments: []); try env.repo.setFields(itemId: elec.id, elecFields)
            try env.repo.insert(flight, attachments: []); try env.repo.setFields(itemId: flight.id, flightFields)
            try env.repo.insert(net, attachments: []); try env.repo.setFields(itemId: net.id, netFields)
            try env.repo.insert(coffee, attachments: []); try env.repo.setFields(itemId: coffee.id, coffeeFields)
            try env.repo.insert(vat, attachments: []); try env.repo.setFields(itemId: vat.id, vatFields)
            try env.repo.insert(passport, attachments: [])
            try env.repo.insert(proc, attachments: [])
            // Suggested reminder on the electricity bill — Sat 5 Dec 09:00
            let reminder = Reminder(
                id: UUID(), createdAt: now, updatedAt: now, deletedAt: nil,
                deviceId: dev, itemId: elec.id, title: "Electricity bill",
                anchorFieldKey: "dueDate", offsetSeconds: nil,
                fireAt: day(2, hour: 9), timeZoneId: TimeZone.current.identifier,
                origin: .suggested, state: .suggested, notificationId: nil)
            try env.db.queue.write { d in try reminder.insert(d) }
        } catch {
            NSLog("DemoData seed failed: \(error)")
        }
    }
}
#endif
