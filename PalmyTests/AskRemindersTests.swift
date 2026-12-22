import XCTest
import Foundation
import GRDB
import PalmyCore
@testable import Palmy

private final class Clock: @unchecked Sendable {
    var now: Date
    init(_ d: Date) { now = d }
}

fileprivate struct ThrowingProvider: ExtractionProvider {
    func extract(text: String, locale: Locale, source: ItemSource?, knownTags: [String] = [], purpose: String? = nil, meetingDate: Date? = nil) async throws -> ExtractionResult {
        throw ProviderError.offline
    }
    func parseQuery(_ text: String, now: Date, timeZone: TimeZone) async throws -> SearchQuery {
        throw ProviderError.offline
    }
    func parseReminder(_ text: String, now: Date, timeZone: TimeZone) async throws -> ReminderDraft {
        throw ProviderError.offline
    }
}

/// "remind me 3 hours before the flight" → anchored to flightAt, −10800s.
fileprivate struct AnchorProvider: ExtractionProvider {
    func extract(text: String, locale: Locale, source: ItemSource?, knownTags: [String] = [], purpose: String? = nil, meetingDate: Date? = nil) async throws -> ExtractionResult {
        throw ProviderError.offline
    }
    func parseQuery(_ text: String, now: Date, timeZone: TimeZone) async throws -> SearchQuery {
        SearchQuery(keywords: text)
    }
    func parseReminder(_ text: String, now: Date, timeZone: TimeZone) async throws -> ReminderDraft {
        ReminderDraft(title: "Leave for the airport", anchorFieldKey: "flightAt",
                      offsetSeconds: -10800, fireAt: nil)
    }
}

final class AskRemindersTests: XCTestCase {
    fileprivate let clock = Clock(ISO8601DateFormatter().date(from: "2026-12-03T08:40:00+07:00")!)
    private var now: Date { clock.now }
    private let cal = Calendar.current

    private func makeStack() throws -> (PalmyDatabase, ItemRepository) {
        let db = try PalmyDatabase(path: nil)
        return (db, ItemRepository(db: db))
    }

    private func mkItem(_ title: String = "t", kind: ItemKind = .receipt,
                        created: Date? = nil) -> Item {
        Item(id: UUID(), createdAt: created ?? now, updatedAt: now, deletedAt: nil,
             deviceId: "dev", source: .camera, kind: kind, title: title,
             summary: "", rawText: "", language: "vi", status: .ready,
             contentHash: UUID().uuidString, duplicateOf: nil)
    }

    private func mkField(_ itemId: UUID, _ key: String, _ value: String,
                         type: FieldValueType = .text) -> ExtractedField {
        ExtractedField(id: UUID(), createdAt: now, updatedAt: now, deletedAt: nil,
                       deviceId: "dev", itemId: itemId, key: key, value: value,
                       valueType: type, confidence: 0.95, origin: .ai)
    }

    private func mkReminder(_ title: String, state: ReminderState,
                            fireAt: Date?, itemId: UUID? = nil) -> Reminder {
        Reminder(id: UUID(), createdAt: now, updatedAt: now, deletedAt: nil,
                 deviceId: "dev", itemId: itemId, title: title,
                 anchorFieldKey: nil, offsetSeconds: nil, fireAt: fireAt,
                 timeZoneId: cal.timeZone.identifier, origin: .user,
                 state: state, notificationId: nil)
    }

    private func waitFor<T>(_ vm: T, _ pred: @escaping (T) -> Bool,
                            timeout: TimeInterval = 5) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if pred(vm) { return true }
            RunLoop.current.run(until: Date().addingTimeInterval(0.05))
        }
        return pred(vm)
    }

    // MARK: Ask

    func testAskUsesSavedPhotoLocationContextAndAnswersFromStoredMetadata() async throws {
        let (db, repo) = try makeStack()
        let item = mkItem("Cafe receipt")
        try repo.insert(item, attachments: [])
        let address = "Hải Châu, Đà Nẵng, Việt Nam"
        let location = ExtractedField(id: UUID(), createdAt: now, updatedAt: now, deletedAt: nil,
                                      deviceId: "dev", itemId: item.id, key: PhotoLocation.fieldPrefix + "0",
                                      value: "16.0678,108.2208\n\(address)", valueType: .text,
                                      confidence: 1, origin: .user)
        try await db.queue.write { try location.insert($0) }
        try await repo.reindex(itemId: item.id)
        let other = mkItem("Other receipt")
        try repo.insert(other, attachments: [])
        var unrelated = location
        unrelated.id = UUID()
        unrelated.itemId = other.id
        unrelated.value = "21.03,105.85\nHà Nội, Việt Nam"
        let unrelatedLocation = unrelated
        try await db.queue.write { try unrelatedLocation.insert($0) }
        try await repo.reindex(itemId: other.id)
        let index = SearchIndex(db: db)
        let vm = AskViewModel(parseQuery: { _, _, _, photoContext in
            XCTAssertEqual(photoContext, [address], "The model receives only saved, matched addresses")
            return SearchQuery(kind: .receipt, photoLocation: "Da Nang")
        }, isOnline: { true }, index: index, repo: repo)
        await vm.send("Receipts taken in Da Nang")
        XCTAssertEqual(vm.messages.last?.sources.map(\.id), [item.id])
        XCTAssertTrue(vm.messages.last?.text.contains(address) == true)
        XCTAssertFalse(vm.messages.last?.text.contains("108.2208") == true)

        let offlineVM = AskViewModel(parseQuery: { _, _, _, _ in XCTFail("offline should not contact AI"); return SearchQuery() },
                                     isOnline: { false }, index: index, repo: repo)
        await offlineVM.send("Ảnh chụp ở Đà Nẵng")
        XCTAssertEqual(offlineVM.messages.last?.sources.map(\.id), [item.id])
    }

    func testOfflineSearchFallsBackToKeywords() async throws {
        let (db, repo) = try makeStack()
        let item = mkItem("Highlands Coffee")
        try repo.insert(item, attachments: [])
        var online = true
        let vm = AskViewModel(parseQuery: { text, now, timeZone, _ in
            online = false
            return try await ThrowingProvider().parseQuery(text, now: now, timeZone: timeZone)
        }, isOnline: { online }, index: SearchIndex(db: db),
                              repo: repo, now: { [clock] in clock.now }, calendar: cal)
        await vm.send("coffee")
        XCTAssertEqual(vm.messages.count, 2)
        let answer = vm.messages[1]
        XCTAssertTrue(answer.offline)
        XCTAssertTrue(answer.text.hasPrefix("Offline — searched by keyword."))
        XCTAssertEqual(answer.totalResults, 1, "keyword fallback still searches the index")
    }

    func testAnswerSummarySumsSameCurrencyAmounts() {
        var items: [Item] = []
        var fields: [UUID: [ExtractedField]] = [:]
        for (title, amount) in [("a", "89,000 ₫"), ("b", "75,000 ₫"), ("c", "64,000 ₫"),
                                ("d", "95,000 ₫"), ("e", "89,000 ₫")] {
            let item = mkItem(title)
            items.append(item)
            fields[item.id] = [mkField(item.id, "amount", amount, type: .money)]
        }
        let text = AnswerSummary.text(count: 5, kind: .receipt, dateRange: nil,
                                      items: items, fieldsByItem: fields, calendar: cal)
        XCTAssertEqual(text, "I found 5 receipts — 412,000 ₫ in total.")
    }

    func testAnswerSummaryOmitsTotalWhenCurrenciesDiffer() {
        var items: [Item] = []
        var fields: [UUID: [ExtractedField]] = [:]
        for (title, amount) in [("a", "89,000 ₫"), ("b", "$12")] {
            let item = mkItem(title)
            items.append(item)
            fields[item.id] = [mkField(item.id, "amount", amount, type: .money)]
        }
        let text = AnswerSummary.text(count: 2, kind: .receipt, dateRange: nil,
                                      items: items, fieldsByItem: fields, calendar: cal)
        XCTAssertFalse(text.contains("in total"))
    }

    func testAnswerPeriodPhraseForSingleMonth() {
        let comps = DateComponents(year: 2026, month: 11, day: 1)
        let start = cal.date(from: comps)!
        let end = cal.date(byAdding: .month, value: 1, to: start)!
        XCTAssertEqual(AnswerSummary.period(start...end, calendar: cal), " from November")
        // Arbitrary range → "between …".
        let a = cal.date(from: DateComponents(year: 2026, month: 11, day: 18))!
        let b = cal.date(from: DateComponents(year: 2026, month: 11, day: 25))!
        let phrase = AnswerSummary.period(a...b, calendar: cal)
        XCTAssertTrue(phrase.hasPrefix(" between "), phrase)
    }

    func testZeroResultsAnswer() {
        let text = AnswerSummary.text(count: 0, kind: .receipt, dateRange: nil,
                                      items: [], fieldsByItem: [:], calendar: cal)
        XCTAssertTrue(text.hasPrefix("I couldn't find anything"))
    }

    func testReminderComposerParsesRelativeOffset() async throws {
        let vm = ReminderComposerViewModel(provider: AnchorProvider(),
                                           now: { [clock] in clock.now })
        await vm.parse("remind me 3 hours before the flight")
        XCTAssertEqual(vm.draft?.anchorFieldKey, "flightAt")
        XCTAssertEqual(vm.draft?.offsetSeconds, -10800)
        XCTAssertFalse(vm.offline)
    }

    // MARK: Reminders

    func testConfirmingSuggestionSchedulesNotification() async throws {
        let (db, _) = try makeStack()
        let fire = now.addingTimeInterval(86400)
        let r = mkReminder("Pay electricity", state: .suggested, fireAt: fire)
        try await db.queue.write { d in try r.insert(d) }
        let vm = RemindersViewModel(db: db, now: { [clock] in clock.now }, calendar: cal)
        vm.start()
        XCTAssertTrue(waitFor(vm) { $0.suggested.count == 1 })
        try await vm.acceptSuggested(r)
        XCTAssertTrue(waitFor(vm) { $0.suggested.isEmpty && $0.upcomingGroups.count == 1 })
        // The adapter plan now includes it as a scheduled notification.
        let plan = ReminderPlanner.plan(reminders: vm.reminders, scheduledIds: [], now: now)
        XCTAssertEqual(plan.toSchedule.count, 1)
        XCTAssertEqual(plan.toSchedule.first?.id, r.id)
    }

    func testRemindersGroupsOverdueSuggestedUpcoming() async throws {
        let (db, _) = try makeStack()
        let overdue = mkReminder("Water bill", state: .scheduled, fireAt: now.addingTimeInterval(-3600))
        let suggested = mkReminder("Electricity bill", state: .suggested, fireAt: now.addingTimeInterval(3600))
        let expiredSuggestion = mkReminder("Expired", state: .suggested, fireAt: now.addingTimeInterval(-60))
        let upcoming = mkReminder("Flight", state: .scheduled, fireAt: now.addingTimeInterval(2 * 86400))
        let done = mkReminder("Old", state: .done, fireAt: now.addingTimeInterval(-86400))
        try await db.queue.write { d in
            for r in [overdue, suggested, expiredSuggestion, upcoming, done] { try r.insert(d) }
        }
        let vm = RemindersViewModel(db: db, now: { [clock] in clock.now }, calendar: cal)
        vm.start()
        XCTAssertTrue(waitFor(vm) { $0.reminders.count == 5 })
        XCTAssertEqual(vm.overdue.map { $0.id }, [overdue.id])
        XCTAssertEqual(vm.suggested.map { $0.id }, [suggested.id])
        XCTAssertEqual(vm.upcomingGroups.count, 1)
        XCTAssertEqual(vm.upcomingGroups.first?.reminders.map { $0.id }, [upcoming.id])
        XCTAssertEqual(vm.doneReminders.map { $0.id }, [done.id])
    }
}
