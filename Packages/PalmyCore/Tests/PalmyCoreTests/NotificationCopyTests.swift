import XCTest
@testable import PalmyCore

final class NotificationCopyTests: XCTestCase {
    private let en = Locale(identifier: "en")
    private let vi = Locale(identifier: "vi")
    private let now = Date(timeIntervalSince1970: 1_796_400_000) // arbitrary

    private func reminder(title: String = "Pay rent", fireAt: Date? = nil,
                          itemId: UUID? = nil, anchor: String? = nil) -> Reminder {
        Reminder(id: UUID(), createdAt: now, updatedAt: now, deletedAt: nil,
                 deviceId: "d", itemId: itemId, title: title,
                 anchorFieldKey: anchor, offsetSeconds: nil,
                 fireAt: fireAt ?? now.addingTimeInterval(3600),
                 timeZoneId: "Asia/Ho_Chi_Minh", origin: .user,
                 state: .scheduled, notificationId: nil)
    }

    private func sub(name: String = "Netflix", days: Int = 3,
                     trial: Date? = nil) -> Subscription {
        Subscription(id: UUID(), createdAt: now, updatedAt: now, deletedAt: nil,
                     deviceId: "d", name: name, amount: "260000", currency: "VND",
                     cycle: .month, anchorDay: 5,
                     nextRenewal: now.addingTimeInterval(Double(days) * 86400),
                     trialEndsAt: trial, status: .active, itemId: nil)
    }

    private func billItem(title: String = "Water bill") -> Item {
        Item(id: UUID(), createdAt: now, updatedAt: now, deletedAt: nil,
             deviceId: "d", source: .camera, kind: .bill, title: title,
             summary: "", rawText: "", language: "en",
             status: .ready, contentHash: nil, duplicateOf: nil)
    }

    private func field(_ itemId: UUID, _ key: String, _ value: String) -> ExtractedField {
        ExtractedField(id: UUID(), createdAt: now, updatedAt: now, deletedAt: nil,
                       deviceId: "d", itemId: itemId, key: key, value: value,
                       valueType: .text, confidence: 1, origin: .ai)
    }

    // MARK: - renewals

    func testRenewalIn3DaysEn() {
        let s = sub()
        let r = reminder(anchor: "sub:" + s.id.uuidString)
        let p = NotificationCopy.payload(for: r, context: .init(subscription: s),
                                       now: now, locale: en)
        XCTAssertEqual(p.title, "Netflix renews in 3 days")
        XCTAssertTrue(p.body.contains("monthly"))
        XCTAssertEqual(p.threadId, "renewals")
        XCTAssertEqual(p.categoryId, "renewal")
        XCTAssertFalse(p.timeSensitive)
    }

    func testRenewalTomorrowVi() {
        let s = sub(days: 1)
        let r = reminder(anchor: "sub:" + s.id.uuidString)
        let p = NotificationCopy.payload(for: r, context: .init(subscription: s),
                                       now: now, locale: vi)
        XCTAssertEqual(p.title, "Netflix gia hạn ngày mai")
        XCTAssertTrue(p.body.contains("hàng tháng"))
    }

    func testTrialEndsTomorrowEn() {
        let s = sub(days: 30, trial: now.addingTimeInterval(86400))
        let r = reminder(anchor: "sub:" + s.id.uuidString)
        let p = NotificationCopy.payload(for: r, context: .init(subscription: s),
                                       now: now, locale: en)
        XCTAssertEqual(p.title, "Netflix trial ends tomorrow")
        XCTAssertEqual(p.body, "Cancel today if you don't need it")
    }

    func testRenewalTodayTimeSensitive() {
        let s = sub(days: 0)
        let r = reminder(anchor: "sub:" + s.id.uuidString)
        let p = NotificationCopy.payload(for: r, context: .init(subscription: s),
                                       now: now, locale: en)
        XCTAssertEqual(p.title, "Netflix renews today")
        XCTAssertTrue(p.timeSensitive)
    }

    // MARK: - bills

    func testBillDueTomorrowWithFacts() {
        let item = billItem()
        let due = Calendar.current.date(byAdding: .day, value: 1, to: now)!
        let fmt = DateFormatter()
        fmt.dateFormat = "yyyy-MM-dd"
        let fields = [field(item.id, "dueDate", fmt.string(from: due)),
                      field(item.id, "amount", "186000"),
                      field(item.id, "currency", "VND"),
                      field(item.id, "vendor", "EVN")]
        let r = reminder(itemId: item.id, anchor: "dueDate")
        let p = NotificationCopy.payload(for: r,
                                       context: .init(item: item, fields: fields),
                                       now: now, locale: en)
        XCTAssertEqual(p.title, "Water bill due tomorrow")
        XCTAssertEqual(p.subtitle, "EVN")
        XCTAssertTrue(p.body.contains("₫") || p.body.contains("VND"))
        XCTAssertTrue(!p.body.isEmpty) // amount + due date
        XCTAssertEqual(p.threadId, "bills")
        XCTAssertEqual(p.categoryId, "bill")
    }

    func testBillNoAmountStillHasDate() {
        let item = billItem()
        let due = Calendar.current.date(byAdding: .day, value: 2, to: now)!
        let fmt = DateFormatter()
        fmt.dateFormat = "yyyy-MM-dd"
        let fields = [field(item.id, "dueDate", fmt.string(from: due))]
        let r = reminder(itemId: item.id, anchor: "dueDate")
        let p = NotificationCopy.payload(for: r,
                                       context: .init(item: item, fields: fields),
                                       now: now, locale: en)
        XCTAssertFalse(p.body.isEmpty, "date carries the body when no amount")
        XCTAssertFalse(p.timeSensitive)
        XCTAssertEqual(p.relevanceScore, 0.5)
    }

    func testBillOverdueRelevanceTop() {
        let item = billItem()
        let due = Calendar.current.date(byAdding: .day, value: -1, to: now)!
        let fmt = DateFormatter()
        fmt.dateFormat = "yyyy-MM-dd"
        let r = reminder(itemId: item.id, anchor: "dueDate")
        let p = NotificationCopy.payload(
            for: r,
            context: .init(item: item,
                           fields: [field(item.id, "dueDate", fmt.string(from: due))]),
            now: now, locale: en)
        XCTAssertEqual(p.relevanceScore, 1.0)
    }

    func testBillOverdueVi() {
        let item = billItem(title: "Hóa đơn nước")
        let due = Calendar.current.date(byAdding: .day, value: -2, to: now)!
        let fmt = DateFormatter()
        fmt.dateFormat = "yyyy-MM-dd"
        let fields = [field(item.id, "dueDate", fmt.string(from: due))]
        let r = reminder(itemId: item.id, anchor: "dueDate")
        let p = NotificationCopy.payload(for: r,
                                       context: .init(item: item, fields: fields),
                                       now: now, locale: vi)
        XCTAssertEqual(p.title, "Hóa đơn nước đã quá hạn")
        XCTAssertTrue(p.timeSensitive)
    }

    // MARK: - plain reminders

    func testPlainReminderBodyIsFirstLine() {
        var item = billItem()
        item.kind = .note
        item.rawText = "Bring the spare keys\nSecond line"
        let r = reminder(title: "Mang chìa khóa", itemId: item.id)
        let p = NotificationCopy.payload(for: r, context: .init(item: item),
                                       now: now, locale: en)
        XCTAssertEqual(p.title, "Mang chìa khóa")
        XCTAssertEqual(p.body, "Bring the spare keys")
        XCTAssertEqual(p.categoryId, "reminder")
        XCTAssertEqual(p.threadId, "reminders")
    }

    func testPlainReminderNoItemFallsBackToFireTime() {
        let r = reminder(title: "Call mom")
        let p = NotificationCopy.payload(for: r, context: .init(),
                                       now: now, locale: en)
        XCTAssertFalse(p.body.isEmpty, "no item → the due time is the body")
        XCTAssertTrue(p.body.hasPrefix("At "))
    }

    func testPlainReminderNoItemVi() {
        let r = reminder(title: "Gọi mẹ")
        let p = NotificationCopy.payload(for: r, context: .init(),
                                       now: now, locale: vi)
        XCTAssertTrue(p.body.hasPrefix("Đến giờ "))
    }

    func testPlainReminderEmptyRawTextFallsBackToItemTitle() {
        var item = billItem(title: "Spare keys note")
        item.kind = .note
        let r = reminder(title: "Bring keys", itemId: item.id)
        let p = NotificationCopy.payload(for: r, context: .init(item: item),
                                       now: now, locale: en)
        XCTAssertEqual(p.body, "Spare keys note")
    }

    func testLongTitleClamped() {
        let long = String(repeating: "x", count: 120)
        let r = reminder(title: long)
        let p = NotificationCopy.payload(for: r, context: .init(),
                                       now: now, locale: en)
        XCTAssertEqual(p.title.count, 80)
        XCTAssertTrue(p.title.hasSuffix("…"))
    }

    func testThumbPathPassesThrough() {
        let item = billItem()
        let r = reminder(itemId: item.id)
        let url = URL(fileURLWithPath: "/tmp/x.jpg")
        let p = NotificationCopy.payload(for: r,
                                       context: .init(item: item, thumbURL: url),
                                       now: now, locale: en)
        XCTAssertEqual(p.thumbPath, url)
    }
}
