import XCTest
import Foundation
import GRDB
@testable import PalmyCore

final class TestClock: @unchecked Sendable {
    var now = Date(timeIntervalSince1970: 1_780_000_000)
}

final class StubExtractionProvider: ExtractionProvider, @unchecked Sendable {
    var results: [Result<ExtractionResult, Error>] = []
    var calls = 0

    func extract(text: String, locale: Locale, source: ItemSource?, knownTags: [String] = [], purpose: String? = nil, meetingDate: Date? = nil) async throws -> ExtractionResult {
        calls += 1
        let r = results.isEmpty ? .failure(ProviderError.server(status: 500)) : results.removeFirst()
        return try r.get()
    }
    func parseQuery(_ text: String, now: Date, timeZone: TimeZone) async throws -> SearchQuery {
        SearchQuery(keywords: text)
    }
    func parseReminder(_ text: String, now: Date, timeZone: TimeZone) async throws -> ReminderDraft {
        ReminderDraft(title: text, anchorFieldKey: nil, offsetSeconds: nil, fireAt: nil)
    }
}

final class StubOCRProvider: OCRProvider {
    let result: OCRResult
    init(_ result: OCRResult) { self.result = result }
    func recognize(_ image: Data) async throws -> OCRResult { result }
}

final class QueueTests: XCTestCase {
    let clock = TestClock()

    private var now: Date { clock.now }

    private func makeQueue(provider: StubExtractionProvider) throws -> (AIJobQueue, ItemRepository, PalmyDatabase) {
        let db = try PalmyDatabase(path: nil)
        let repo = ItemRepository(db: db)
        let clock = self.clock
        let queue = AIJobQueue(repo: repo, provider: provider,
                               validator: ExtractionValidator(),
                               now: { clock.now },
                               dailyCap: 50)
        return (queue, repo, db)
    }

    private func makeItem(rawText: String = "EVN Hóa đơn 100.000đ") -> Item {
        Item(id: UUID(), createdAt: now, updatedAt: now, deletedAt: nil,
             deviceId: "dev", source: .camera, kind: .document, title: "t",
             summary: "", rawText: rawText, language: "vi", status: .captured,
             contentHash: nil, duplicateOf: nil)
    }

    func testRetriesThreeTimesWithBackoffThenFails() async throws {
        let provider = StubExtractionProvider()
        let (queue, repo, _) = try makeQueue(provider: provider)
        let item = makeItem()
        try await repo.insert(item, attachments: [])
        try await queue.enqueueExtract(itemId: item.id)

        await queue.drain() // attempt 1 -> +30s
        var job = try await jobFor(itemId: item.id, repo: repo)
        XCTAssertEqual(provider.calls, 1)
        XCTAssertEqual(job.attempts, 1)
        XCTAssertEqual(job.nextAttemptAt.timeIntervalSince(now), 30, accuracy: 0.5)

        clock.now += 31
        await queue.drain() // attempt 2 -> +120s
        job = try await jobFor(itemId: item.id, repo: repo)
        XCTAssertEqual(provider.calls, 2)
        XCTAssertEqual(job.nextAttemptAt.timeIntervalSince(now), 120, accuracy: 0.5)

        clock.now += 121
        await queue.drain() // attempt 3 -> failed
        job = try await jobFor(itemId: item.id, repo: repo)
        XCTAssertEqual(provider.calls, 3)
        XCTAssertEqual(job.state, .failed)
        let finalItem = try await repo.item(id: item.id)
        XCTAssertEqual(finalItem?.status, .failed)
    }

    func testOfflineErrorKeepsItemSearchableByRawText() async throws {
        let provider = StubExtractionProvider()
        provider.results = [.failure(ProviderError.offline)]
        let (queue, repo, db) = try makeQueue(provider: provider)
        let item = makeItem(rawText: "unique-raw-text-token")
        try await repo.insert(item, attachments: [])
        try await queue.enqueueExtract(itemId: item.id)

        await queue.drain()
        let job = try await jobFor(itemId: item.id, repo: repo)
        XCTAssertEqual(provider.calls, 1)
        XCTAssertEqual(job.attempts, 0, "offline must not consume an attempt")
        XCTAssertEqual(job.state, .queued)
        XCTAssertEqual(job.nextAttemptAt.timeIntervalSince(now), 30, accuracy: 0.5)

        let found = try SearchIndex(db: db).search(SearchQuery(keywords: "unique-raw-text-token"))
        XCTAssertEqual(found.count, 1)
    }

    func testDailyCapDefersJobToNextDay() async throws {
        let provider = StubExtractionProvider()
        let (queue, repo, db) = try makeQueue(provider: provider)
        let currentNow = now
        try await db.queue.write { db in
            for _ in 0..<50 {
                let run = ExtractionRun(id: UUID(), createdAt: currentNow, updatedAt: currentNow,
                                        deletedAt: nil, deviceId: "dev", itemId: UUID(),
                                        model: "proxy", schemaVersion: 1,
                                        tokensIn: 0, tokensOut: 0, costEstimate: 0)
                try run.insert(db)
            }
        }
        let item = makeItem()
        try await repo.insert(item, attachments: [])
        try await queue.enqueueExtract(itemId: item.id)
        await queue.drain()

        XCTAssertEqual(provider.calls, 0)
        let job = try await jobFor(itemId: item.id, repo: repo)
        XCTAssertEqual(job.state, .queued)
        let nextDay = Calendar.current.date(byAdding: .day, value: 1,
                                            to: Calendar.current.startOfDay(for: now))!
        XCTAssertEqual(job.nextAttemptAt.timeIntervalSince(nextDay), 0, accuracy: 1)
    }

    private func stubResult(cleanedText: String? = nil) -> ExtractionResult {
        ExtractionResult(schemaVersion: 1, kind: .note, title: "Tiền điện",
                         summary: "ai summary", language: "vi", fields: [],
                         cleanedText: cleanedText)
    }

    func testCleanedTextAppliedToTypedNote() async throws {
        let provider = StubExtractionProvider()
        provider.results = [.success(stubResult(cleanedText: "Hôm nay trả tiền điện."))]
        let (queue, repo, _) = try makeQueue(provider: provider)
        var item = makeItem(rawText: "hom nay tra tien dien")
        item.source = .text
        try await repo.insert(item, attachments: [])
        try await queue.enqueueExtract(itemId: item.id)

        await queue.drain()
        let saved = try await repo.item(id: item.id)
        XCTAssertEqual(saved?.summary, "Hôm nay trả tiền điện.")
        let fields = try await repo.fields(itemId: item.id)
        XCTAssertEqual(fields.first { $0.key == "originalText" }?.value,
                       "hom nay tra tien dien")
    }

    func testCleanedTextIgnoredForScannedItem() async throws {
        let provider = StubExtractionProvider()
        provider.results = [.success(stubResult(cleanedText: "tidied")) ]
        let (queue, repo, _) = try makeQueue(provider: provider)
        let item = makeItem() // source: .camera
        try await repo.insert(item, attachments: [])
        try await queue.enqueueExtract(itemId: item.id)

        await queue.drain()
        let saved = try await repo.item(id: item.id)
        XCTAssertEqual(saved?.summary, "ai summary")
        let fields = try await repo.fields(itemId: item.id)
        XCTAssertNil(fields.first { $0.key == "originalText" })
    }

    func testCaptureUserFieldsSurviveExtraction() async throws {
        let provider = StubExtractionProvider()
        provider.results = [.success(stubResult())]
        let (queue, repo, _) = try makeQueue(provider: provider)
        let item = makeItem()
        try await repo.insert(item, attachments: [])
        try await repo.setFields(itemId: item.id, [
            ExtractedField(id: UUID(), createdAt: now, updatedAt: now, deletedAt: nil,
                           deviceId: "dev", itemId: item.id, key: "durationSeconds",
                           value: "12", valueType: .text, confidence: 1, origin: .user)
        ])
        try await queue.enqueueExtract(itemId: item.id)

        await queue.drain()
        let fields = try await repo.fields(itemId: item.id)
        XCTAssertEqual(fields.first { $0.key == "durationSeconds" }?.value, "12")
    }

    func testUserEditedKeepsTitleSummaryButGetsTagsAndFields() async throws {
        let provider = StubExtractionProvider()
        provider.results = [.success(ExtractionResult(
            schemaVersion: 1, kind: .note, title: "AI title",
            summary: "ai summary", language: "vi",
            fields: [FieldDraft(key: "dueDate", value: "2030-01-01",
                                valueType: .date, confidence: 0.95)],
            tags: ["bills"], cleanedText: "rewritten"))]
        let (queue, repo, _) = try makeQueue(provider: provider)
        var item = makeItem(rawText: "my edited body")
        item.source = .text
        item.title = "My title"
        item.summary = "my edited body"
        try await repo.insert(item, attachments: [])
        try await repo.setFields(itemId: item.id, [
            ExtractedField(id: UUID(), createdAt: now, updatedAt: now, deletedAt: nil,
                           deviceId: "dev", itemId: item.id, key: "userEdited",
                           value: "1", valueType: .text, confidence: 1, origin: .user)
        ])
        try await queue.enqueueExtract(itemId: item.id)

        await queue.drain()
        let saved = try await repo.item(id: item.id)
        XCTAssertEqual(saved?.title, "My title")
        XCTAssertEqual(saved?.summary, "my edited body")
        let fields = try await repo.fields(itemId: item.id)
        XCTAssertNotNil(fields.first { $0.key == "dueDate" })
        XCTAssertNotNil(fields.first { $0.key == "userEdited" })
        let tags = try await repo.tags(itemId: item.id)
        XCTAssertEqual(tags.map(\.name), ["bills"])
    }

    func testDismissedTagNotReaddedByExtraction() async throws {
        let provider = StubExtractionProvider()
        provider.results = [.success(ExtractionResult(
            schemaVersion: 1, kind: .note, title: "t", summary: "s",
            language: "vi", fields: [], tags: ["oldtag", "newtag"]))]
        let (queue, repo, _) = try makeQueue(provider: provider)
        let item = makeItem()
        try await repo.insert(item, attachments: [])
        try await repo.setFields(itemId: item.id, [
            ExtractedField(id: UUID(), createdAt: now, updatedAt: now, deletedAt: nil,
                           deviceId: "dev", itemId: item.id, key: "dismissedTags",
                           value: "oldtag", valueType: .text, confidence: 1, origin: .user)
        ])
        try await queue.enqueueExtract(itemId: item.id)

        await queue.drain()
        let tags = try await repo.tags(itemId: item.id)
        XCTAssertEqual(tags.map(\.name), ["newtag"])
    }

    private func jobFor(itemId: UUID, repo: ItemRepository) async throws -> AIJob {
        try await repo.db.queue.read { db in
            try AIJob.filter(Column("itemId") == itemId).fetchOne(db)!
        }
    }
}
