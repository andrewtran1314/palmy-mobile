import XCTest
import Foundation
@testable import PalmyCore

final class ReminderTests: XCTestCase {
    let clock = TestClock()
    private var now: Date { clock.now }
    private let tz = TimeZone(identifier: "Asia/Ho_Chi_Minh")!

    private func field(_ key: String, _ value: String, _ type: FieldValueType = .text) -> ExtractedField {
        ExtractedField(id: UUID(), createdAt: now, updatedAt: now, deletedAt: nil,
                       deviceId: "dev", itemId: UUID(), key: key, value: value,
                       valueType: type, confidence: 0.9, origin: .ai)
    }

    private func makeItem() -> Item {
        Item(id: UUID(), createdAt: now, updatedAt: now, deletedAt: nil,
             deviceId: "dev", source: .camera, kind: .bill, title: "EVN bill",
             summary: "", rawText: "", language: "vi", status: .ready,
             contentHash: nil, duplicateOf: nil)
    }

    private func reminder(state: ReminderState, fireAt: Date?,
                          title: String = "r", notificationId: String? = nil) -> Reminder {
        Reminder(id: UUID(), createdAt: now, updatedAt: now, deletedAt: nil,
                 deviceId: "dev", itemId: nil, title: title, anchorFieldKey: nil,
                 offsetSeconds: nil, fireAt: fireAt, timeZoneId: tz.identifier,
                 origin: .suggested, state: state, notificationId: notificationId)
    }

    func testDueDateSuggestsTwoDaysBeforeAt0900Local() {
        clock.now = Date(timeIntervalSince1970: 1_780_000_000) // mid 2026
        let item = makeItem()
        let fields = [field("dueDate", "2026-12-20", .date)]
        let suggestions = ReminderPlanner.suggestions(item: item, fields: fields,
                                                    now: now, timeZone: tz)
        XCTAssertEqual(suggestions.count, 1)
        let r = suggestions[0]
        XCTAssertEqual(r.state, .suggested)
        XCTAssertEqual(r.timeZoneId, tz.identifier)
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = tz
        let c = cal.dateComponents([.year, .month, .day, .hour], from: r.fireAt!)
        XCTAssertEqual([c.year, c.month, c.day, c.hour], [2026, 12, 18, 9])
    }

    func testFlightSuggestsThreeHoursBeforeInFlightTimeZone() {
        clock.now = Date(timeIntervalSince1970: 1_780_000_000)
        let item = makeItem()
        // flight at 2026-12-20 14:00 in Ho Chi Minh time
        let fields = [
            field("flightAt", "2026-12-20T14:00", .dateTime),
            field("flightTimezone", "Asia/Ho_Chi_Minh"),
        ]
        // device moved to LA
        let suggestions = ReminderPlanner.suggestions(
            item: item, fields: fields, now: now,
            timeZone: TimeZone(identifier: "America/Los_Angeles")!)
        XCTAssertEqual(suggestions.count, 1)
        let r = suggestions[0]
        XCTAssertEqual(r.timeZoneId, "Asia/Ho_Chi_Minh")
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "Asia/Ho_Chi_Minh")!
        let c = cal.dateComponents([.year, .month, .day, .hour, .minute], from: r.fireAt!)
        XCTAssertEqual([c.year, c.month, c.day, c.hour, c.minute], [2026, 12, 20, 11, 0])
    }

    func testPastFireDateIsNotScheduled() {
        clock.now = Date(timeIntervalSince1970: 1_900_000_000) // 2030
        let item = makeItem()
        let fields = [field("dueDate", "2026-12-20", .date)]
        XCTAssertTrue(ReminderPlanner.suggestions(item: item, fields: fields,
                                                  now: now, timeZone: tz).isEmpty)
    }

    func testPlanKeepsNearest64AndCancelsRest() {
        // 100 scheduled reminders, all future
        var reminders: [Reminder] = []
        var scheduledIds = Set<String>()
        for i in 0..<100 {
            let r = reminder(state: .scheduled, fireAt: now.addingTimeInterval(Double(i + 1) * 3600))
            reminders.append(r)
            scheduledIds.insert(r.notificationId ?? r.id.uuidString)
        }
        let plan = ReminderPlanner.plan(reminders: reminders, scheduledIds: scheduledIds,
                                       now: now, limit: 64)
        XCTAssertTrue(plan.toSchedule.isEmpty, "all 64 already scheduled")
        XCTAssertEqual(plan.toCancel.count, 36)
        // canceled ones must be the farthest
        let canceledSet = Set(plan.toCancel)
        let sorted = reminders.sorted { $0.fireAt! < $1.fireAt! }
        for r in sorted[64...] {
            XCTAssertTrue(canceledSet.contains(r.id.uuidString))
        }
        for r in sorted[..<64] {
            XCTAssertFalse(canceledSet.contains(r.id.uuidString))
        }
    }

    func testPlanFillsFreedSlotsWhenOneFires() {
        // 65 scheduled reminders; one (nearest) is marked fired and removed
        // from scheduledIds -> the 65th now enters the schedule window
        var reminders: [Reminder] = []
        for i in 0..<65 {
            reminders.append(reminder(state: .scheduled,
                                      fireAt: now.addingTimeInterval(Double(i + 1) * 3600)))
        }
        var scheduledIds = Set(reminders.dropFirst().prefix(64).map { $0.id.uuidString })
        scheduledIds.remove(reminders[64].id.uuidString) // 65th was never scheduled
        // notifications currently registered = first 63 (slots 1...63), 64th missing
        scheduledIds = Set(reminders[0..<63].map { $0.id.uuidString })

        let plan = ReminderPlanner.plan(reminders: reminders, scheduledIds: scheduledIds,
                                       now: now, limit: 64)
        XCTAssertEqual(plan.toSchedule.count, 1)
        XCTAssertEqual(plan.toSchedule.first?.id, reminders[63].id)
    }

    func testOverdueListsUnhandledPastReminders() {
        let past = reminder(state: .scheduled, fireAt: now.addingTimeInterval(-100))
        let fired = reminder(state: .fired, fireAt: now.addingTimeInterval(-50))
        let future = reminder(state: .scheduled, fireAt: now.addingTimeInterval(100))
        let done = reminder(state: .done, fireAt: now.addingTimeInterval(-10))
        let overdue = ReminderPlanner.overdue([past, fired, future, done], now: now)
        XCTAssertEqual(Set(overdue.map(\.id)), [past.id, fired.id])
    }

    func testSuccessfulExtractionCreatesSuggestedReminder() async throws {
        let provider = StubExtractionProvider()
        provider.results = [.success(ExtractionResult(
            schemaVersion: 1, kind: .bill, title: "EVN", summary: "s", language: "vi",
            fields: [FieldDraft(key: "dueDate", value: "2026-12-20",
                                valueType: .date, confidence: 0.9)]))]
        let db = try PalmyDatabase(path: nil)
        let repo = ItemRepository(db: db)
        let clock = self.clock
        let queue = AIJobQueue(repo: repo, provider: provider,
                               validator: ExtractionValidator(),
                               now: { clock.now }, dailyCap: 50)
        var item = makeItem()
        item.rawText = "Hóa đơn tiền điện\nHạn thanh toán: 20/12/2026"
        try await repo.insert(item, attachments: [])
        try await queue.enqueueExtract(itemId: item.id)
        await queue.drain()

        let reminders = try await db.queue.read { db in
            try Reminder.fetchAll(db)
        }
        XCTAssertEqual(reminders.count, 1)
        XCTAssertEqual(reminders[0].state, .suggested)
        XCTAssertEqual(reminders[0].origin, .suggested)
        XCTAssertEqual(reminders[0].itemId, item.id)
    }
}
