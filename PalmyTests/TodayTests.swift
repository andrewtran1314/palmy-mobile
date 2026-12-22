import XCTest
import Foundation
import GRDB
import PalmyCore
@testable import Palmy

private final class Clock: @unchecked Sendable {
    var now: Date
    init(_ d: Date) { now = d }
}

fileprivate struct FailingProvider: ExtractionProvider {
    func extract(text: String, locale: Locale, source: ItemSource?, knownTags: [String] = [], purpose: String? = nil, meetingDate: Date? = nil) async throws -> ExtractionResult {
        throw ProviderError.server(status: 503)
    }
    func parseQuery(_ text: String, now: Date, timeZone: TimeZone) async throws -> SearchQuery {
        SearchQuery(keywords: text)
    }
    func parseReminder(_ text: String, now: Date, timeZone: TimeZone) async throws -> ReminderDraft {
        ReminderDraft(title: "", anchorFieldKey: nil, offsetSeconds: nil, fireAt: nil)
    }
}

fileprivate struct OfflineProvider: ExtractionProvider {
    func extract(text: String, locale: Locale, source: ItemSource?, knownTags: [String] = [], purpose: String? = nil, meetingDate: Date? = nil) async throws -> ExtractionResult {
        throw ProviderError.offline
    }
    func parseQuery(_ text: String, now: Date, timeZone: TimeZone) async throws -> SearchQuery {
        SearchQuery(keywords: text)
    }
    func parseReminder(_ text: String, now: Date, timeZone: TimeZone) async throws -> ReminderDraft {
        ReminderDraft(title: "", anchorFieldKey: nil, offsetSeconds: nil, fireAt: nil)
    }
}

fileprivate struct EmptyOCR: OCRProvider {
    func recognize(_ image: Data) async throws -> OCRResult {
        OCRResult(text: "", confidence: 0)
    }
}

final class TodayTests: XCTestCase {
    fileprivate let clock = Clock(ISO8601DateFormatter().date(from: "2026-12-03T08:40:00+07:00")!)

    private var now: Date { clock.now }
    private let cal = Calendar.current

    private func makeStack() throws -> (PalmyDatabase, ItemRepository, AIJobQueue, CaptureService) {
        let db = try PalmyDatabase(path: nil)
        let repo = ItemRepository(db: db)
        let queue = AIJobQueue(repo: repo, provider: FailingProvider(),
                               validator: ExtractionValidator(),
                               now: { [clock] in clock.now }, dailyCap: 50)
        let files = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let capture = CaptureService(repo: repo, ocr: EmptyOCR(), queue: queue,
                                     deviceId: "dev", filesDir: files,
                                     now: { [clock] in clock.now })
        return (db, repo, queue, capture)
    }

    private func day(_ offset: Int) -> Date {
        cal.startOfDay(for: now).addingTimeInterval(TimeInterval(offset * 86400))
    }

    private func iso(_ d: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd"
        return f.string(from: d)
    }

    private func mkItem(_ title: String = "t", kind: ItemKind = .bill,
                        status: ItemStatus = .ready, created: Date? = nil) -> Item {
        Item(id: UUID(), createdAt: created ?? now, updatedAt: now, deletedAt: nil,
             deviceId: "dev", source: .camera, kind: kind, title: title,
             summary: "", rawText: "", language: "vi", status: status,
             contentHash: UUID().uuidString, duplicateOf: nil)
    }

    private func mkField(_ itemId: UUID, _ key: String, _ value: String,
                         type: FieldValueType = .text, conf: Double = 0.95) -> ExtractedField {
        ExtractedField(id: UUID(), createdAt: now, updatedAt: now, deletedAt: nil,
                       deviceId: "dev", itemId: itemId, key: key, value: value,
                       valueType: type, confidence: conf, origin: .ai)
    }

    private func makeVM(_ db: PalmyDatabase, _ repo: ItemRepository, _ queue: AIJobQueue) -> TodayViewModel {
        let vm = TodayViewModel(db: db, repo: repo, queue: queue,
                                now: { [clock] in clock.now }, calendar: cal)
        vm.start()
        return vm
    }

    private func waitFor(_ vm: TodayViewModel, _ pred: @escaping (TodayViewModel) -> Bool,
                         timeout: TimeInterval = 5) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if pred(vm) { return true }
            RunLoop.current.run(until: Date().addingTimeInterval(0.05))
        }
        return pred(vm)
    }

    func testScanSaveShowsItemInHomeWithoutNetwork() async throws {
        let (db, repo, queue, capture) = try makeStack()
        let vm = makeVM(db, repo, queue)
        // Provider fails → item still lands in Just dropped in.
        _ = try await capture.capture(text: "coffee 50k", source: .camera)
        XCTAssertTrue(waitFor(vm) { $0.recent.count == 1 })
        XCTAssertEqual(vm.recent.first?.kind, .document)
    }

    func testThisWeekOrdersOverdueFirst() async throws {
        let (db, repo, queue, _) = try makeStack()
        let overdue = mkItem("Water bill", created: day(-4))
        let upcoming = mkItem("Internet bill", created: day(-3))
        try repo.insert(overdue, attachments: [])
        try repo.setFields(itemId: overdue.id, [
            mkField(overdue.id, "amount", "186,000 ₫"),
            mkField(overdue.id, "dueDate", iso(day(-2)), type: .date)])
        try repo.insert(upcoming, attachments: [])
        try repo.setFields(itemId: upcoming.id, [
            mkField(upcoming.id, "amount", "265,000 ₫"),
            mkField(upcoming.id, "dueDate", iso(day(5)), type: .date)])
        let vm = makeVM(db, repo, queue)
        XCTAssertTrue(waitFor(vm) { $0.thisWeek.count == 2 })
        XCTAssertTrue(vm.thisWeek[0].isOverdue)
        XCTAssertEqual(vm.thisWeek[0].item.title, "Water bill")
        XCTAssertEqual(vm.thisWeek[0].overdueDays, 2)
        // Day 9 is outside the 7-day window but still listed? verify boundary:
        XCTAssertEqual(vm.thisWeek[1].item.title, "Internet bill")
    }

    func testMarkPaidRemovesOverdueBubble() async throws {
        let (db, repo, queue, _) = try makeStack()
        let bill = mkItem("Water bill", created: day(-4))
        try repo.insert(bill, attachments: [])
        try repo.setFields(itemId: bill.id, [
            mkField(bill.id, "dueDate", iso(day(-2)), type: .date)])
        let vm = makeVM(db, repo, queue)
        XCTAssertTrue(waitFor(vm) { !$0.palmySays.isEmpty })
        guard case .overdue = vm.palmySays[0] else { return XCTFail("expected overdue bubble") }
        try await vm.markPaid(bill)
        XCTAssertTrue(waitFor(vm) { $0.palmySays.isEmpty }, "paidAt should clear the bubble")
    }

    func testRemindTonightSnoozesTheBubbleWithoutMarkingTheBillPaid() async throws {
        let (db, repo, queue, _) = try makeStack()
        let bill = mkItem("Internet bill", created: day(-4))
        try repo.insert(bill, attachments: [])
        try repo.setFields(itemId: bill.id, [mkField(bill.id, "dueDate", iso(day(-2)), type: .date)])
        let vm = makeVM(db, repo, queue)
        XCTAssertTrue(waitFor(vm) { $0.palmySays.count == 1 })
        XCTAssertTrue(vm.canRemindTonight)

        let evening = try XCTUnwrap(cal.date(bySettingHour: 20, minute: 0, second: 0, of: now))
        let fireAt = try await vm.remindAboutOverdueBill(bill)
        XCTAssertEqual(fireAt, evening)
        XCTAssertTrue(waitFor(vm) { $0.palmySays.isEmpty })
        XCTAssertEqual(vm.thisWeek.first?.isOverdue, true)
        XCTAssertFalse(try repo.fields(itemId: bill.id).contains { $0.key == "paidAt" })

        let reloaded = makeVM(db, repo, queue)
        XCTAssertTrue(waitFor(reloaded) { $0.reminders.count == 1 })
        XCTAssertTrue(reloaded.palmySays.isEmpty)
        clock.now = evening
        XCTAssertEqual(reloaded.palmySays.count, 1, "the bill can nudge again when the snooze expires")
    }

    func testLateNightReminderUsesTomorrowAndIsEligibleForNotification() async throws {
        let (db, repo, queue, _) = try makeStack()
        clock.now = try XCTUnwrap(cal.date(bySettingHour: 20, minute: 0, second: 0, of: now))
        let bill = mkItem("Internet bill", created: day(-4))
        let otherBill = mkItem("Water bill", created: day(-2))
        for item in [bill, otherBill] {
            try repo.insert(item, attachments: [])
            try repo.setFields(itemId: item.id, [mkField(item.id, "dueDate", iso(day(-1)), type: .date)])
        }
        let vm = makeVM(db, repo, queue)
        XCTAssertTrue(waitFor(vm) { $0.palmySays.count == 2 })
        XCTAssertFalse(vm.canRemindTonight, "20:00 is already too late to schedule for tonight")
        clock.now = try XCTUnwrap(cal.date(bySettingHour: 23, minute: 26, second: 0, of: now))
        XCTAssertFalse(vm.canRemindTonight)

        let fireAt = try await vm.remindAboutOverdueBill(bill, defaultMinutes: 8 * 60 + 15)
        let tomorrow = try XCTUnwrap(cal.date(byAdding: .day, value: 1, to: now))
        let expected = try XCTUnwrap(cal.date(bySettingHour: 8, minute: 15, second: 0, of: tomorrow))
        XCTAssertEqual(fireAt, expected)
        XCTAssertTrue(waitFor(vm) { $0.palmySays.count == 1 })
        guard case .overdue(let unsnoozed, _) = try XCTUnwrap(vm.palmySays.first) else {
            return XCTFail("expected the other bill to remain overdue")
        }
        XCTAssertEqual(unsnoozed.id, otherBill.id)
        let pending = ReminderPlanner.plan(reminders: vm.reminders, scheduledIds: [], now: now)
        XCTAssertEqual(pending.toSchedule.map(\.fireAt), [expected])
        XCTAssertEqual(pending.toSchedule.map(\.itemId), [bill.id])
    }

    func testJustDroppedInExcludesThisWeekItems() async throws {
        let (db, repo, queue, _) = try makeStack()
        let bill = mkItem("Water bill", created: day(-1))
        let receipt = mkItem("Highlands Coffee", kind: .receipt,
                             created: now.addingTimeInterval(-1800))
        let old = mkItem("Old doc", kind: .document, created: day(-4))
        try repo.insert(bill, attachments: [])
        try repo.setFields(itemId: bill.id, [mkField(bill.id, "dueDate", iso(day(-1)), type: .date)])
        try repo.insert(receipt, attachments: [])
        try repo.insert(old, attachments: [])
        let vm = makeVM(db, repo, queue)
        XCTAssertTrue(waitFor(vm) { !$0.dropIns.isEmpty })
        let ids = vm.dropIns.map { $0.id }
        XCTAssertFalse(ids.contains(bill.id), "shelf item must not repeat in the grid")
        XCTAssertTrue(ids.contains(receipt.id))
        XCTAssertFalse(ids.contains(old.id), "older than 48h is excluded")
    }

    func testRelativeTimeUsesInjectedClock() async throws {
        let (db, repo, queue, _) = try makeStack()
        let todayItem = mkItem("Coffee", kind: .receipt,
                               created: now.addingTimeInterval(-28 * 60))
        let yesterdayItem = mkItem("Doc", kind: .document,
                                   created: cal.startOfDay(for: now).addingTimeInterval(-3600))
        try repo.insert(todayItem, attachments: [])
        try repo.insert(yesterdayItem, attachments: [])
        let vm = makeVM(db, repo, queue)
        XCTAssertEqual(vm.recencyLine(todayItem), "Today, 08:12")
        XCTAssertEqual(vm.recencyLine(yesterdayItem), "Yesterday")
    }

    func testSuggestedReminderShowsBubble() async throws {
        let (db, repo, queue, _) = try makeStack()
        let bill = mkItem("Electricity bill", created: day(-2))
        try repo.insert(bill, attachments: [])
        try repo.setFields(itemId: bill.id, [mkField(bill.id, "dueDate", iso(day(4)), type: .date)])
        let reminder = Reminder(id: UUID(), createdAt: now, updatedAt: now, deletedAt: nil,
                                deviceId: "dev", itemId: bill.id, title: "Electricity bill",
                                anchorFieldKey: "dueDate", offsetSeconds: nil,
                                fireAt: day(2), timeZoneId: "Asia/Ho_Chi_Minh",
                                origin: .suggested, state: .suggested, notificationId: nil)
        try await db.queue.write { d in try reminder.insert(d) }
        let vm = makeVM(db, repo, queue)
        XCTAssertTrue(waitFor(vm) { !$0.palmySays.isEmpty })
        guard case .suggested(let r, let title, _, _) = vm.palmySays[0] else {
            return XCTFail("expected suggested bubble")
        }
        XCTAssertEqual(r.id, reminder.id)
        XCTAssertEqual(title, "Electricity bill")
        try await vm.acceptSuggested(reminder)
        XCTAssertTrue(waitFor(vm) { $0.palmySays.isEmpty })
    }

    func testEditingFieldSetsOriginUser() async throws {
        let (db, repo, _, _) = try makeStack()
        let vat = mkItem("VAT invoice", kind: .receipt, status: .needsReview)
        try repo.insert(vat, attachments: [])
        let weak = mkField(vat.id, "amount", "4,320,000 ₫", type: .money, conf: 0.5)
        try repo.setFields(itemId: vat.id, [weak])
        let vm = ItemDetailViewModel(item: vat, db: db, repo: repo, now: { [clock] in clock.now })
        vm.start()
        let deadline = Date().addingTimeInterval(5)
        while vm.fieldRows.isEmpty && Date() < deadline {
            RunLoop.current.run(until: Date().addingTimeInterval(0.05))
        }
        XCTAssertFalse(vm.fieldRows.isEmpty)
        try await vm.saveField(weak, newValue: "4,230,000 ₫")
        let saved = try await db.queue.read { d in
            try ExtractedField.fetchAll(d, sql: "SELECT * FROM extractedField WHERE itemId = ?",
                                        arguments: [vat.id])
        }
        XCTAssertEqual(saved.first?.origin, .user)
        XCTAssertEqual(saved.first?.confidence, 1)
        XCTAssertEqual(saved.first?.value, "4,230,000 ₫")
        XCTAssertEqual(vm.item.status, .ready)
    }

    func testNeedsReviewShowsForLowConfidence() async throws {
        let (db, repo, queue, _) = try makeStack()
        let vat = mkItem("VAT invoice", kind: .receipt, status: .needsReview)
        try repo.insert(vat, attachments: [])
        try repo.setFields(itemId: vat.id, [mkField(vat.id, "amount", "4,320,000 ₫", type: .money, conf: 0.5)])
        let vm = makeVM(db, repo, queue)
        XCTAssertTrue(waitFor(vm) { $0.recent.count == 1 })
        XCTAssertEqual(vm.dropState(vat), .needsReview)
        let dvm = ItemDetailViewModel(item: vat, db: db, repo: repo, now: { [clock] in clock.now })
        dvm.start()
        let deadline = Date().addingTimeInterval(5)
        while dvm.fieldRows.isEmpty && Date() < deadline {
            RunLoop.current.run(until: Date().addingTimeInterval(0.05))
        }
        XCTAssertTrue(dvm.fieldRows.first?.needsCheck == true)
    }

    private func makeCoordinator(_ db: PalmyDatabase, _ repo: ItemRepository,
                                 _ queue: AIJobQueue, _ capture: CaptureService) -> CaptureCoordinator {
        CaptureCoordinator(db: db, repo: repo, capture: capture, queue: queue,
                           deviceId: "dev", now: { [clock] in clock.now })
    }

    private func waitForItems(_ repo: ItemRepository, _ n: Int) async throws -> [Item] {
        let deadline = Date().addingTimeInterval(5)
        while Date() < deadline {
            let items = try repo.recent(limit: 50)
            if items.count >= n { return items }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        return try repo.recent(limit: 50)
    }

    func testVoiceNoteWithoutReminderSavesNote() async throws {
        let (db, repo, queue, capture) = try makeStack()
        let coord = makeCoordinator(db, repo, queue, capture)
        coord.saveVoice(draft: ReminderDraft(title: "Buy milk", anchorFieldKey: nil,
                                             offsetSeconds: nil, fireAt: nil),
                        transcript: "buy milk tomorrow")
        let items = try await waitForItems(repo, 1)
        XCTAssertEqual(items.first?.kind, .note)
        XCTAssertEqual(items.first?.title, "Buy milk")
    }

    func testVoiceAnchoredReminderWithoutItemFallsBackToNote() async throws {
        let (db, repo, queue, capture) = try makeStack()
        let coord = makeCoordinator(db, repo, queue, capture)
        coord.saveVoice(draft: ReminderDraft(title: "", anchorFieldKey: "dueDate",
                                             offsetSeconds: 86400, fireAt: nil),
                        transcript: "nhắc tôi đóng tiền internet")
        let items = try await waitForItems(repo, 1)
        XCTAssertEqual(items.first?.kind, .note)
    }

    func testVoiceReminderWithFireAtSchedules() async throws {
        let (db, repo, queue, capture) = try makeStack()
        let coord = makeCoordinator(db, repo, queue, capture)
        var rescheduled = false
        coord.reschedule = { rescheduled = true }
        let fire = now.addingTimeInterval(86400)
        coord.saveVoice(draft: ReminderDraft(title: "Pay internet", anchorFieldKey: nil,
                                             offsetSeconds: nil, fireAt: fire),
                        transcript: "remind me to pay internet tomorrow at 9")
        let deadline = Date().addingTimeInterval(5)
        var count = 0
        while Date() < deadline {
            count = try await db.queue.read { d in
                try Int.fetchOne(d, sql: "SELECT COUNT(*) FROM reminder")!
            }
            if count == 1 && rescheduled { break }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        XCTAssertEqual(count, 1)
        XCTAssertTrue(rescheduled)
        XCTAssertEqual(try repo.recent(limit: 50).count, 0, "reminder path should not create an item")
    }

    /// Date-only fields are local calendar dates: "2026-12-01" is a Tuesday
    /// regardless of the device's time zone or locale. Regression for the vi
    /// screenshot showing a shifted weekday (Wed instead of Tue).
    func testDateOnlyWeekdayIsCorrectAcrossTimeZonesAndLocales() throws {
        let f = mkField(UUID(), "dueDate", "2026-12-01", type: .date)
        for tzID in ["Asia/Ho_Chi_Minh", "America/Los_Angeles"] {
            let tz = TimeZone(identifier: tzID)!
            let parsed = try XCTUnwrap(f.parsedDate(in: tz),
                                       "date-only value must parse in \(tzID)")
            var cal = Calendar(identifier: .gregorian)
            cal.timeZone = tz
            XCTAssertEqual(cal.component(.weekday, from: parsed), 3,
                           "2026-12-01 is a Tuesday in \(tzID)")
            XCTAssertEqual(cal.component(.day, from: parsed), 1, tzID)
            let df = DateFormatter()
            df.dateFormat = "EEEE"
            df.timeZone = tz
            df.locale = Locale(identifier: "vi_VN")
            XCTAssertEqual(df.string(from: parsed), "Thứ Ba", tzID)
        }
    }

    /// A job re-queued after an offline failure is waiting, not reading —
    /// the row must say "saved" and show the idle mascot, not the progress line.
    func testOfflineQueuedItemShowsWaitingState() async throws {
        let db = try PalmyDatabase(path: nil)
        let repo = ItemRepository(db: db)
        let queue = AIJobQueue(repo: repo, provider: OfflineProvider(),
                               validator: ExtractionValidator(),
                               now: { [clock] in clock.now }, dailyCap: 50)
        let files = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let capture = CaptureService(repo: repo, ocr: EmptyOCR(), queue: queue,
                                     deviceId: "dev", filesDir: files,
                                     now: { [clock] in clock.now })
        let vm = makeVM(db, repo, queue)
        let item = try await capture.capture(text: "milk 50k", source: .camera)
        await queue.drain()
        XCTAssertTrue(waitFor(vm) { vm in
            vm.processingItems.contains { $0.id == item.id }
                && vm.pendingKind(item) == .waitingConnection
        }, "offline-queued item should show the waiting state, not Reading")
        XCTAssertEqual(vm.pendingTitle(item), "Waiting for a connection · saved")
    }

    /// Several pending items collapse into one full-width summary row.
    func testMultiplePendingItemsCollapse() async throws {
        let db = try PalmyDatabase(path: nil)
        let repo = ItemRepository(db: db)
        let queue = AIJobQueue(repo: repo, provider: OfflineProvider(),
                               validator: ExtractionValidator(),
                               now: { [clock] in clock.now }, dailyCap: 50)
        let files = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let capture = CaptureService(repo: repo, ocr: EmptyOCR(), queue: queue,
                                     deviceId: "dev", filesDir: files,
                                     now: { [clock] in clock.now })
        let vm = makeVM(db, repo, queue)
        for i in 0..<3 { _ = try await capture.capture(text: "scan \(i)", source: .camera) }
        await queue.drain()
        XCTAssertTrue(waitFor(vm) { vm in
            vm.processingItems.count == 3 && vm.pendingSummary == .waiting(3)
        })
        XCTAssertEqual(vm.pendingSummaryTitle, "3 items waiting for a connection")
    }

    /// Demo seeding is a no-op on a non-empty store — relaunches must not
    /// duplicate the demo set.
    func testDemoSeedIsIdempotent() throws {
        #if DEBUG
        let base = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        let env = AppEnvironment(testBaseDirectory: base)
        DemoData.seed(env: env)
        let first = try env.db.queue.read { d in
            try Int.fetchOne(d, sql: "SELECT COUNT(*) FROM item") }
        DemoData.seed(env: env)
        let second = try env.db.queue.read { d in
            try Int.fetchOne(d, sql: "SELECT COUNT(*) FROM item") }
        XCTAssertGreaterThan(first ?? 0, 0)
        XCTAssertEqual(first, second)
        #endif
    }
}
