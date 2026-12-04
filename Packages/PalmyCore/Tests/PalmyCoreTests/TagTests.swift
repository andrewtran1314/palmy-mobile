import XCTest
import Foundation
import GRDB
@testable import PalmyCore

final class TagTests: XCTestCase {
    let clock = TestClock()
    private var now: Date { clock.now }

    private func makeStack(provider: StubExtractionProvider = StubExtractionProvider())
    throws -> (CaptureService, ItemRepository, PalmyDatabase, AIJobQueue) {
        let db = try PalmyDatabase(path: nil)
        let repo = ItemRepository(db: db)
        let clock = self.clock
        let queue = AIJobQueue(repo: repo, provider: provider,
                               validator: ExtractionValidator(),
                               now: { clock.now }, dailyCap: 50)
        let filesDir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let capture = CaptureService(repo: repo, ocr: StubOCRProvider(OCRResult(text: "x", confidence: 0.9)),
                                     queue: queue, deviceId: "dev",
                                     filesDir: filesDir, now: { clock.now })
        return (capture, repo, db, queue)
    }

    private func mkItem(title: String, createdAt: Date, kind: ItemKind = .other) -> Item {
        Item(id: UUID(), createdAt: createdAt, updatedAt: createdAt, deletedAt: nil,
             deviceId: "dev", source: .text, kind: kind, title: title,
             summary: "", rawText: "", language: nil, status: .ready,
             contentHash: nil, duplicateOf: nil)
    }

    private func mkField(itemId: UUID, key: String, value: String,
                         type: FieldValueType = .date) -> ExtractedField {
        ExtractedField(id: UUID(), createdAt: now, updatedAt: now, deletedAt: nil,
                       deviceId: "dev", itemId: itemId, key: key, value: value,
                       valueType: type, confidence: 1, origin: .ai)
    }

    private func result(tags: [String]) -> ExtractionResult {
        ExtractionResult(schemaVersion: 1, kind: .bill, title: "T", summary: "s",
                         language: "vi", fields: [], tags: tags)
    }

    func testTagsFromExtractionAreStored() async throws {
        let provider = StubExtractionProvider()
        provider.results = [.success(result(tags: [" Electricity ", "HOME", "electricity"]))]
        let (capture, repo, _, queue) = try makeStack(provider: provider)
        let item = try await capture.capture(text: "EVN bill", source: .text)
        await queue.drain()
        let tags = try repo.tags(itemId: item.id).map(\.name)
        // Normalized: lowercase, trimmed, deduped.
        XCTAssertEqual(tags.sorted(), ["electricity", "home"])
    }

    func testUserTagsSurviveReExtraction() async throws {
        let provider = StubExtractionProvider()
        provider.results = [.success(result(tags: ["ai-one"])),
                            .success(result(tags: ["ai-two"]))]
        let (capture, repo, _, queue) = try makeStack(provider: provider)
        let item = try await capture.capture(text: "x", source: .text)
        await queue.drain()
        try repo.addTag(itemId: item.id, name: "mine", origin: .user, deviceId: "dev", now: now)

        try await queue.enqueueExtract(itemId: item.id)
        await queue.drain()

        let names = try repo.tags(itemId: item.id).map(\.name).sorted()
        XCTAssertEqual(names, ["ai-two", "mine"],
                       "user tags survive; ai tags are replaced")
    }

    func testSearchMatchesTagNames() throws {
        let db = try PalmyDatabase(path: nil)
        let repo = ItemRepository(db: db)
        let index = SearchIndex(db: db)
        let item = mkItem(title: "invoice", createdAt: now)
        try repo.insert(item, attachments: [])
        try repo.addTag(itemId: item.id, name: "electricity", origin: .ai,
                        deviceId: "dev", now: now)
        let results = try index.search(SearchQuery(keywords: "electricity"))
        XCTAssertEqual(results.map(\.id), [item.id])
    }

    func testSearchFiltersByTag() throws {
        let db = try PalmyDatabase(path: nil)
        let repo = ItemRepository(db: db)
        let index = SearchIndex(db: db)
        let a = mkItem(title: "a", createdAt: now)
        let b = mkItem(title: "b", createdAt: now)
        try repo.insert(a, attachments: [])
        try repo.insert(b, attachments: [])
        try repo.addTag(itemId: a.id, name: "coffee", origin: .user, deviceId: "dev", now: now)
        try repo.addTag(itemId: a.id, name: "home", origin: .user, deviceId: "dev", now: now)
        try repo.addTag(itemId: b.id, name: "coffee", origin: .user, deviceId: "dev", now: now)

        var q = SearchQuery()
        q.tags = ["Coffee"] // case-insensitive
        XCTAssertEqual(try index.search(q).count, 2)
        q.tags = ["coffee", "home"] // AND
        XCTAssertEqual(try index.search(q).map(\.id), [a.id])
    }

    func testDateRangeUsesEffectiveDate() throws {
        let db = try PalmyDatabase(path: nil)
        let repo = ItemRepository(db: db)
        let index = SearchIndex(db: db)
        let cal = Calendar.current
        let created = cal.date(from: DateComponents(year: 2026, month: 12, day: 3))!
        let item = mkItem(title: "bill", createdAt: created)
        try repo.insert(item, attachments: [])
        try repo.setFields(itemId: item.id,
                           [mkField(itemId: item.id, key: "dueDate", value: "2026-12-07")])
        let plain = mkItem(title: "note", createdAt: created)
        try repo.insert(plain, attachments: [])

        func range(_ from: Int, _ to: Int) -> ClosedRange<Date> {
            let lo = cal.date(from: DateComponents(year: 2026, month: 12, day: from))!
            let hi = cal.date(from: DateComponents(year: 2026, month: 12, day: to))!
            return lo...hi
        }

        // Created Dec 3 but due Dec 7 → matched by the due date, not createdAt.
        var q = SearchQuery()
        q.dateRange = range(5, 10)
        XCTAssertEqual(try index.search(q).map(\.id), [item.id])

        // Dec 1–3 covers createdAt but not the effective (due) date.
        q.dateRange = range(1, 3)
        XCTAssertEqual(try index.search(q).map(\.id), [plain.id],
                       "item without a date field falls back to createdAt")
    }

    /// createdAt is GRDB UTC text — the range must match the *local* day,
    /// not the UTC day (date() without 'localtime' gave UTC).
    func testDateRangeUsesLocalCreatedAt() throws {
        let db = try PalmyDatabase(path: nil)
        let repo = ItemRepository(db: db)
        let index = SearchIndex(db: db)
        let cal = Calendar.current
        // 01:00 local on 3 Dec — UTC is still 2 Dec (or late 2 Dec) in +07.
        let created = cal.date(from: DateComponents(
            year: 2026, month: 12, day: 3, hour: 1))!
        let item = mkItem(title: "early", createdAt: created)
        try repo.insert(item, attachments: [])

        let dayStart = cal.startOfDay(for: created)
        var q = SearchQuery()
        q.dateRange = dayStart...dayStart.addingTimeInterval(86400 - 1)
        XCTAssertEqual(try index.search(q).map(\.id), [item.id],
                       "item created 01:00 local matches its local day")

        if TimeZone.current.secondsFromGMT(for: created) != 0 {
            let prevStart = dayStart.addingTimeInterval(-86400)
            q.dateRange = prevStart...prevStart.addingTimeInterval(86400 - 1)
            XCTAssertTrue(try index.search(q).isEmpty,
                          "must not fall back to the UTC day")
        }
    }

    /// flightAt is ISO8601 with an offset — 'localtime' must land it on the
    /// right local day.
    func testDateRangeConvertsFlightAtToLocal() throws {
        let db = try PalmyDatabase(path: nil)
        let repo = ItemRepository(db: db)
        let index = SearchIndex(db: db)
        let cal = Calendar.current
        let created = cal.date(from: DateComponents(year: 2026, month: 12, day: 3))!
        let item = mkItem(title: "flight", createdAt: created)
        try repo.insert(item, attachments: [])
        try repo.setFields(itemId: item.id, [mkField(
            itemId: item.id, key: "flightAt",
            value: "2026-12-08T07:30:00+07:00", type: .dateTime)])

        var q = SearchQuery()
        let dec8 = cal.date(from: DateComponents(year: 2026, month: 12, day: 8))!
        q.dateRange = dec8...dec8.addingTimeInterval(86400 - 1)
        // Only meaningful where 07:30+07:00 stays on the 8th locally.
        if TimeZone.current.secondsFromGMT(for: dec8) >= -3600 {
            XCTAssertEqual(try index.search(q).map(\.id), [item.id],
                           "flight 07:30+07:00 matches 8 Dec local")
        }
        // A day that can't contain the instant in any timezone.
        let dec5 = cal.date(from: DateComponents(year: 2026, month: 12, day: 5))!
        q.dateRange = dec5...dec5.addingTimeInterval(86400 - 1)
        XCTAssertTrue(try index.search(q).isEmpty)
    }

    /// `kinds` applies `item.kind IN (…)` while `kind` still works alone.
    func testKindsFilterMatchesAnyListedKind() throws {
        let db = try PalmyDatabase(path: nil)
        let repo = ItemRepository(db: db)
        let index = SearchIndex(db: db)
        let created = Date()
        let bill = mkItem(title: "b", createdAt: created, kind: .bill)
        let receipt = mkItem(title: "r", createdAt: created, kind: .receipt)
        let note = mkItem(title: "n", createdAt: created, kind: .note)
        try repo.insert(bill, attachments: [])
        try repo.insert(receipt, attachments: [])
        try repo.insert(note, attachments: [])

        var q = SearchQuery()
        q.kinds = [.bill, .receipt]
        XCTAssertEqual(Set(try index.search(q).map(\.id)),
                       [bill.id, receipt.id])

        q = SearchQuery(kind: .note)
        XCTAssertEqual(try index.search(q).map(\.id), [note.id])
    }
}
