import XCTest
import GRDB
@testable import PalmyCore

final class SubscriptionTests: XCTestCase {
    private var cal: Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "UTC")!
        return c
    }
    private func d(_ y: Int, _ m: Int, _ day: Int) -> Date {
        cal.date(from: DateComponents(year: y, month: m, day: day))!
    }
    private func sub(cycle: SubscriptionCycle = .month, interval: Int = 1,
                     next: Date, anchorDay: Int = 15, amount: String = "10",
                     status: SubscriptionStatus = .active) -> Subscription {
        Subscription(id: UUID(), createdAt: Date(), updatedAt: Date(), deletedAt: nil,
                     deviceId: "d", name: "S", amount: amount, currency: "USD",
                     cycle: cycle, intervalCount: interval, anchorDay: anchorDay,
                     nextRenewal: next, status: status)
    }

    func testMonthlyAnchorMonthEnd() {
        // anchored 31: Jan 31 -> Feb 28 -> Mar 31
        var next = d(2026, 1, 31)
        next = SubscriptionLogic.advance(from: next, cycle: .month, interval: 1,
                                         anchorDay: 31, calendar: cal)
        XCTAssertEqual(cal.dateComponents([.year,.month,.day], from: next),
                       DateComponents(year: 2026, month: 2, day: 28))
        next = SubscriptionLogic.advance(from: next, cycle: .month, interval: 1,
                                         anchorDay: 31, calendar: cal)
        XCTAssertEqual(cal.component(.day, from: next), 31)
        XCTAssertEqual(cal.component(.month, from: next), 3)
    }

    func testLeapYear() {
        // Feb 29 2028 (leap) yearly -> Feb 28 2029
        let next = SubscriptionLogic.advance(from: d(2028, 2, 29), cycle: .year,
                                             interval: 1, anchorDay: 29, calendar: cal)
        XCTAssertEqual(cal.component(.day, from: next), 28)
        XCTAssertEqual(cal.component(.month, from: next), 2)
        XCTAssertEqual(cal.component(.year, from: next), 2029)
        // monthly anchor 29: Jan 29 -> Feb 29 on leap year
        let m = SubscriptionLogic.advance(from: d(2028, 1, 29), cycle: .month,
                                          interval: 1, anchorDay: 29, calendar: cal)
        XCTAssertEqual(cal.component(.day, from: m), 29)
    }

    func testWeeklyAndInterval() {
        let w = SubscriptionLogic.advance(from: d(2026, 1, 5), cycle: .week,
                                          interval: 2, anchorDay: 1, calendar: cal)
        XCTAssertEqual(cal.dateComponents([.month,.day], from: w),
                       DateComponents(month: 1, day: 19))
        let q = SubscriptionLogic.advance(from: d(2026, 1, 31), cycle: .month,
                                          interval: 3, anchorDay: 31, calendar: cal)
        XCTAssertEqual(cal.dateComponents([.month,.day], from: q),
                       DateComponents(month: 4, day: 30))
    }

    func testAdvancePast() {
        let now = d(2026, 3, 10)
        var s = sub(next: d(2026, 1, 15), anchorDay: 15)
        let advanced = SubscriptionLogic.advancePast(s, now: now, calendar: cal)
        XCTAssertNotNil(advanced)
        XCTAssertEqual(cal.dateComponents([.month,.day], from: advanced!.nextRenewal),
                       DateComponents(month: 3, day: 15))
        // already future → no change
        s.nextRenewal = d(2026, 4, 15)
        XCTAssertNil(SubscriptionLogic.advancePast(s, now: now, calendar: cal))
        // cancelled never advances
        var c = sub(next: d(2026, 1, 15)); c.status = .cancelled
        XCTAssertNil(SubscriptionLogic.advancePast(c, now: now, calendar: cal))
        XCTAssertNil(SubscriptionLogic.advancePast(sub(next: now), now: now.addingTimeInterval(8 * 3600), calendar: cal))
    }

    func testTotalsPerCurrency() {
        let subs = [
            sub(next: d(2026, 5, 1), amount: "120"),                    // 120/mo
            Subscription(id: UUID(), createdAt: Date(), updatedAt: Date(), deletedAt: nil,
                         deviceId: "d", name: "Y", amount: "1200", currency: "USD",
                         cycle: .year, intervalCount: 1, anchorDay: 1,
                         nextRenewal: d(2026, 6, 1), status: .active), // 100/mo
            Subscription(id: UUID(), createdAt: Date(), updatedAt: Date(), deletedAt: nil,
                         deviceId: "d", name: "W", amount: "10", currency: "EUR",
                         cycle: .week, intervalCount: 1, anchorDay: 1,
                         nextRenewal: d(2026, 5, 8), status: .active), // ~43.33/mo
            Subscription(id: UUID(), createdAt: Date(), updatedAt: Date(), deletedAt: nil,
                         deviceId: "d", name: "C", amount: "99", currency: "USD",
                         cycle: .month, intervalCount: 1, anchorDay: 1,
                         nextRenewal: d(2026, 5, 2), status: .cancelled), // excluded
        ]
        let totals = SubscriptionLogic.totals(subs)
        XCTAssertEqual(totals.count, 2)
        let usd = totals.first { $0.currency == "USD" }!
        XCTAssertEqual(usd.monthly, 220)
        XCTAssertEqual(usd.yearly, 2640)
        let eur = totals.first { $0.currency == "EUR" }!
        XCTAssertEqual(eur.monthly, Decimal(10) * 52 / 12)
    }

    func testReminderDates() {
        var s = sub(next: d(2026, 5, 10), anchorDay: 10)
        s.remindDaysBefore = 3; s.remindHour = 9
        let now = d(2026, 5, 1)
        let dates = SubscriptionLogic.reminderDates(s, now: now, calendar: cal)
        XCTAssertEqual(dates.count, 2)
        XCTAssertEqual(cal.component(.day, from: dates[0].fireAt), 7)   // warn
        XCTAssertEqual(cal.component(.day, from: dates[1].fireAt), 10)  // day
        // trial: 1 day before
        s.trialEndsAt = d(2026, 5, 20)
        let dates2 = SubscriptionLogic.reminderDates(s, now: now, calendar: cal)
        XCTAssertTrue(dates2.contains { $0.kind == "trial" &&
            cal.component(.day, from: $0.fireAt) == 19 })
    }

    func testParseAmount() {
        XCTAssertEqual(SubscriptionLogic.parseAmount("1.250.000"), 1250000)
        XCTAssertEqual(SubscriptionLogic.parseAmount("1,250.50"), Decimal(string: "1250.5")!)
        XCTAssertEqual(SubscriptionLogic.parseAmount("9.99"), Decimal(string: "9.99")!)
    }

    func testRenewalRemindersKeepSnoozedTimeAcrossRefreshAndClearOnCancellation() throws {
        let db = try PalmyDatabase(path: nil)
        let repo = ItemRepository(db: db)
        var subscription = sub(next: d(2026, 5, 10))
        let now = d(2026, 5, 1)
        try repo.save(subscription)
        try repo.syncSubscriptionReminders(now: now, deviceId: "d", calendar: cal)
        var reminders = try db.queue.read { try Reminder.filter(Column("deletedAt") == nil).fetchAll($0) }
        let original = try XCTUnwrap(reminders.first)
        var reminder = original
        reminder.fireAt = d(2026, 5, 11)
        try repo.saveReminder(reminder)
        try repo.syncSubscriptionReminders(now: now, deviceId: "d", calendar: cal)
        XCTAssertEqual(try repo.reminder(id: original.id)?.fireAt, reminder.fireAt)
        XCTAssertEqual(try repo.reminder(id: original.id)?.notificationId, original.notificationId)
        subscription.status = .cancelled
        try repo.save(subscription)
        try repo.syncSubscriptionReminders(now: now, deviceId: "d", calendar: cal)
        reminders = try db.queue.read { try Reminder.filter(Column("deletedAt") == nil).fetchAll($0) }
        XCTAssertTrue(reminders.isEmpty)
    }

    func testRenewalReminderIdsConvergeAcrossDevices() throws {
        // Two independent stores materializing the same subscription land on
        // the same reminder ids — sync merges them instead of duplicating.
        let now = d(2026, 5, 1)
        let subscription = sub(next: d(2026, 5, 10))
        func materialize() throws -> Set<UUID> {
            let db = try PalmyDatabase(path: nil)
            let repo = ItemRepository(db: db)
            try repo.save(subscription)
            try repo.syncSubscriptionReminders(now: now, deviceId: "d", calendar: cal)
            return Set(try db.queue.read { try Reminder.fetchAll($0).map(\.id) })
        }
        let first = try materialize()
        let second = try materialize()
        XCTAssertFalse(first.isEmpty)
        XCTAssertEqual(first, second, "each device must materialize identical ids")
    }
}
