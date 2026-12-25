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
    var lastSource: ItemSource?

    func extract(text: String, locale: Locale, source: ItemSource?, knownTags: [String] = [], purpose: String? = nil, meetingDate: Date? = nil) async throws -> ExtractionResult {
        calls += 1
        lastSource = source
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

    func testPlainNoteDoesNotTrustReclassificationOrRewrittenText() async throws {
        let provider = StubExtractionProvider()
        var response = ExtractionResult(
            schemaVersion: 1, kind: .bill, title: "Bill", summary: "Pay 214 today",
            language: "vi", fields: [
                FieldDraft(key: "amount", value: "214", valueType: .money, confidence: 1),
                FieldDraft(key: "dueDate", value: "2030-01-01", valueType: .date, confidence: 1),
            ], cleanedText: "Changed the pickup code")
        response.recurring = RecurringInfo(cycle: "month", vendor: "Vendor", amount: "214", currency: "VND")
        provider.results = [.success(response)]
        let (queue, repo, _) = try makeQueue(provider: provider)
        let text = "Ghe quay 214\nMa nhan `0042-A`\n2 kg gao"
        var item = makeItem(rawText: text)
        item.source = .text
        try await repo.insert(item, attachments: [])
        try await queue.enqueueExtract(itemId: item.id)

        await queue.drain()
        let saved = try await repo.item(id: item.id)
        XCTAssertEqual(saved?.kind, .note)
        XCTAssertEqual(saved?.status, .ready)
        XCTAssertEqual(saved?.title, "Bill")
        XCTAssertEqual(saved?.rawText, text)
        XCTAssertEqual(saved?.summary, "")
        let fields = try await repo.fields(itemId: item.id)
        XCTAssertTrue(fields.isEmpty)
        let reminders = try await repo.db.queue.read { db in try Reminder.fetchCount(db) }
        XCTAssertEqual(reminders, 0)
    }

    func testCleanedTextTidiesScannedItemKeepingOriginalOCR() async throws {
        let provider = StubExtractionProvider()
        var result = stubResult(cleanedText: "Hóa đơn EVN\nTổng: 100.000đ")
        result.kind = .document
        provider.results = [.success(result)]
        let (queue, repo, _) = try makeQueue(provider: provider)
        let item = makeItem(rawText: "H0ADON   EVN\nT0ng: 100.00Od")
        try await repo.insert(item, attachments: [])
        try await queue.enqueueExtract(itemId: item.id)

        await queue.drain()
        let saved = try await repo.item(id: item.id)
        XCTAssertEqual(saved?.summary, "ai summary")
        XCTAssertEqual(saved?.rawText, "Hóa đơn EVN\nTổng: 100.000đ")
        let fields = try await repo.fields(itemId: item.id)
        let original = fields.first { $0.key == "originalText" }
        XCTAssertEqual(original?.value, "H0ADON   EVN\nT0ng: 100.00Od")
        XCTAssertEqual(original?.origin, .user)
    }

    func testCleanedTextRetidiesButKeepsOriginalSnapshot() async throws {
        let provider = StubExtractionProvider()
        var result = stubResult(cleanedText: "tidied again")
        result.kind = .document
        provider.results = [.success(result)]
        let (queue, repo, _) = try makeQueue(provider: provider)
        let item = makeItem(rawText: "already cleaned text")
        try await repo.insert(item, attachments: [])
        try await repo.setFields(itemId: item.id, [
            ExtractedField(id: UUID(), createdAt: now, updatedAt: now, deletedAt: nil,
                           deviceId: "dev", itemId: item.id, key: "originalText",
                           value: "the true raw ocr", valueType: .text, confidence: 1, origin: .user),
        ])
        try await queue.enqueueExtract(itemId: item.id)

        await queue.drain()
        let saved = try await repo.item(id: item.id)
        // rawText refreshes with the better tidy; the OCR snapshot is kept.
        XCTAssertEqual(saved?.rawText, "tidied again")
        let fields = try await repo.fields(itemId: item.id)
        XCTAssertEqual(fields.first { $0.key == "originalText" }?.value, "the true raw ocr")
    }

    func testCleanedTextSkippedWhenUserEdited() async throws {
        let provider = StubExtractionProvider()
        var result = stubResult(cleanedText: "tidied")
        result.kind = .document
        provider.results = [.success(result)]
        let (queue, repo, _) = try makeQueue(provider: provider)
        let item = makeItem(rawText: "user's own wording")
        try await repo.insert(item, attachments: [])
        try await repo.setFields(itemId: item.id, [
            ExtractedField(id: UUID(), createdAt: now, updatedAt: now, deletedAt: nil,
                           deviceId: "dev", itemId: item.id, key: "userEdited",
                           value: "1", valueType: .text, confidence: 1, origin: .user),
        ])
        try await queue.enqueueExtract(itemId: item.id)

        await queue.drain()
        let saved = try await repo.item(id: item.id)
        XCTAssertEqual(saved?.rawText, "user's own wording")
        let fields = try await repo.fields(itemId: item.id)
        XCTAssertNil(fields.first { $0.key == "originalText" })
    }

    func testGeneralDocumentDiscardsNewAndLegacyAIFieldsEvenWhenMisclassified() async throws {
        for kind: ItemKind in [.document, .bill, .receipt] {
            let provider = StubExtractionProvider()
            let text = "Tài liệu dịch về poker\n- Bộ video có phụ đề và PDF, giá 120K.\n- Xem 54 ván đấu."
            let summary = "Tài liệu về poker.\n- Bộ video có giá 120K."
            var result = ExtractionResult(schemaVersion: 1, kind: kind, title: "Tài liệu poker",
                                          summary: summary, language: "vi", fields: [
                FieldDraft(key: "amount", value: "120K", valueType: .money, confidence: 1),
                FieldDraft(key: "currency", value: "VND", valueType: .text, confidence: 1),
                FieldDraft(key: "dueDate", value: "2030-12-10", valueType: .date, confidence: 1),
                FieldDraft(key: "hands", value: "54", valueType: .text, confidence: 1),
            ])
            result.recurring = .init(cycle: "month", vendor: "Video", amount: "120K", currency: "VND")
            provider.results = [.success(result)]
            let (queue, repo, db) = try makeQueue(provider: provider)
            let item = makeItem(rawText: text)
            try await repo.insert(item, attachments: [])
            let location = ExtractedField(id: UUID(), createdAt: now, updatedAt: now, deletedAt: nil,
                                          deviceId: item.deviceId, itemId: item.id, key: "\(PhotoLocation.fieldPrefix)0",
                                          value: "16.0678,108.2208", valueType: .text, confidence: 1, origin: .user)
            var legacy = location
            legacy.id = UUID()
            legacy.key = "currency"
            legacy.origin = .ai
            legacy.value = "VND"
            try await repo.setFields(itemId: item.id, [legacy])
            try repo.insertPhotoLocations(itemId: item.id, [location])
            try await queue.enqueueExtract(itemId: item.id)
            await queue.drain()

            let saved = try await repo.item(id: item.id)
            XCTAssertEqual(saved?.kind, .document)
            XCTAssertEqual(saved?.status, .ready)
            XCTAssertEqual(saved?.rawText, text)
            XCTAssertEqual(saved?.summary, summary)
            let fields = try await repo.fields(itemId: item.id)
            XCTAssertEqual(fields, [location])
            let reminders = try await db.queue.read { db in try Reminder.fetchCount(db) }
            XCTAssertEqual(reminders, 0)
        }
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

    func testEditedNoteKeepsUserSummaryAndDateButNotInferredFields() async throws {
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
        item.summary = "my own summary"
        try await repo.insert(item, attachments: [])
        try await repo.setFields(itemId: item.id, [
            ExtractedField(id: UUID(), createdAt: now, updatedAt: now, deletedAt: nil,
                           deviceId: "dev", itemId: item.id, key: "userEdited",
                           value: "1", valueType: .text, confidence: 1, origin: .user),
            ExtractedField(id: UUID(), createdAt: now, updatedAt: now, deletedAt: nil,
                           deviceId: "dev", itemId: item.id, key: "issuedAt",
                           value: "2030-01-03", valueType: .date, confidence: 1, origin: .user),
        ])
        try await queue.enqueueExtract(itemId: item.id)

        await queue.drain()
        let saved = try await repo.item(id: item.id)
        XCTAssertEqual(saved?.title, "My title")
        XCTAssertEqual(saved?.summary, "my own summary")
        let fields = try await repo.fields(itemId: item.id)
        XCTAssertNil(fields.first { $0.key == "dueDate" })
        XCTAssertEqual(fields.first { $0.key == "issuedAt" }?.value, "2030-01-03")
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

    // MARK: meeting summary states

    private func makeMeeting(rawText: String) -> Item {
        var item = makeItem(rawText: rawText)
        item.source = .meeting
        item.kind = .meeting
        return item
    }

    /// An empty transcript settles "No speech recorded" — no AI call,
    /// no lingering "Palmy is reading this…".
    func testEmptyMeetingTranscriptSettlesWithoutAiCall() async throws {
        let provider = StubExtractionProvider()
        let (queue, repo, _) = try makeQueue(provider: provider)
        let item = makeMeeting(rawText: "   \n  ")
        try await repo.insert(item, attachments: [])
        try await queue.enqueueExtract(itemId: item.id)

        await queue.drain()
        XCTAssertEqual(provider.calls, 0)
        let saved = try await repo.item(id: item.id)
        XCTAssertEqual(saved?.summary, MeetingItem.noSpeechSummary)
        XCTAssertEqual(saved?.status, .ready)
        let job = try await jobFor(itemId: item.id, repo: repo)
        XCTAssertEqual(job.state, .done)
    }

    func testNewMeetingUsesKnownAIQuotaUntilTheQueueIsUnblocked() async throws {
        let provider = StubExtractionProvider()
        let reset = now.addingTimeInterval(86_400)
        provider.results = [.failure(ProviderError.quotaExceeded(kind: "ai", resetsAt: reset))]
        let (queue, repo, db) = try makeQueue(provider: provider)
        let first = makeMeeting(rawText: "[0:01] Budget")
        try repo.insert(first, attachments: [])
        try await queue.enqueueExtract(itemId: first.id)
        await queue.drain()

        let second = makeMeeting(rawText: "[0:01] Launch")
        try repo.insert(second, attachments: [])
        try await queue.enqueueExtract(itemId: second.id)
        try await queue.enqueueExtract(itemId: second.id)
        let queued = try await db.queue.read { db in
            try AIJob.summaryJobs.filter(Column("itemId") == second.id).fetchAll(db)
        }
        XCTAssertEqual(queued.count, 1)
        let paused = try XCTUnwrap(queued.first)
        XCTAssertTrue(paused.isAIQuotaPaused)
        XCTAssertEqual(paused.nextAttemptAt, reset)
        await queue.drain()
        XCTAssertEqual(provider.calls, 1)

        try await queue.retryQuotaJobs()
        let resumed = try await jobFor(itemId: second.id, repo: repo)
        XCTAssertFalse(resumed.isAIQuotaPaused)
        XCTAssertEqual(resumed.nextAttemptAt, now)
    }

    func testRenamedMeetingKeepsTitleWhileAIStillWritesSummary() async throws {
        let provider = StubExtractionProvider()
        provider.results = [.success(ExtractionResult(
            schemaVersion: 1, kind: .meeting, title: "AI title",
            summary: "AI summary", language: "en", fields: []))]
        let (queue, repo, db) = try makeQueue(provider: provider)
        let original = makeMeeting(rawText: "[0:01] budget discussion")
        try repo.insert(original, attachments: [])
        try repo.renameMeeting(id: original.id, title: "  Project Cedar  ", now: now)
        try repo.setFields(itemId: original.id, [])
        try repo.update(original)
        try await queue.enqueueExtract(itemId: original.id)
        await queue.drain()

        let extracted = try XCTUnwrap(repo.item(id: original.id))
        XCTAssertEqual(extracted.title, "Project Cedar")
        XCTAssertEqual(extracted.summary, "AI summary")
        XCTAssertEqual(try SearchIndex(db: db).search(SearchQuery(keywords: "Cedar")).map(\.id), [original.id])
    }

    /// askSuggestions from the meeting extract land in the hidden field.
    func testMeetingAskSuggestionsStoredAsField() async throws {
        let provider = StubExtractionProvider()
        var result = stubResult()
        result.askSuggestions = ["What was decided?", "Who owns the deck?"]
        provider.results = [.success(result)]
        let (queue, repo, _) = try makeQueue(provider: provider)
        let item = makeMeeting(rawText: "[0:01] hello")
        try await repo.insert(item, attachments: [])
        try await queue.enqueueExtract(itemId: item.id)

        await queue.drain()
        let fields = try await repo.fields(itemId: item.id)
        let raw = fields.first { $0.key == "ask.suggestions" }?.value
        XCTAssertEqual(try JSONDecoder().decode([String].self, from: Data(raw!.utf8)),
                       ["What was decided?", "Who owns the deck?"])
    }

    /// Killed-app orphan: meeting with an empty summary and no live job
    /// gets re-enqueued on launch.
    func testRequeueOrphanedMeetingSummaries() async throws {
        let provider = StubExtractionProvider()
        provider.results = [.success(stubResult()), .success(stubResult())]
        let (queue, repo, _) = try makeQueue(provider: provider)

        // Orphan: no job row at all.
        let orphan = makeMeeting(rawText: "[0:01] discuss budget")
        try await repo.insert(orphan, attachments: [])
        // Done already: summary present → untouched.
        var done = makeMeeting(rawText: "[0:01] hi")
        done.summary = "A summary"
        done.status = .ready
        try await repo.insert(done, attachments: [])
        // Failed item stays failed (manual Retry only).
        var failed = makeMeeting(rawText: "[0:02] hi")
        failed.status = .failed
        try await repo.insert(failed, attachments: [])
        // Live job exists → skipped (would be enqueued otherwise).
        let busy = makeMeeting(rawText: "[0:03] hi")
        try await repo.insert(busy, attachments: [])
        try await queue.enqueueExtract(itemId: busy.id)
        // No transcript → settles in place, no job.
        let silent = makeMeeting(rawText: "  ")
        try await repo.insert(silent, attachments: [])
        // Non-meeting items are out of scope.
        let doc = makeItem(rawText: "doc text")
        try await repo.insert(doc, attachments: [])

        let count = try await queue.requeueOrphanedMeetingSummaries()
        XCTAssertEqual(count, 2, "orphan requeued + silent settled")

        let orphanJobCount = try await repo.db.queue.read { db in
            try AIJob
                .filter(Column("itemId") == orphan.id && Column("deletedAt") == nil)
                .fetchCount(db)
        }
        XCTAssertEqual(orphanJobCount, 1)
        let silentSaved = try await repo.item(id: silent.id)
        XCTAssertEqual(silentSaved?.summary, MeetingItem.noSpeechSummary)
        // Both live jobs drain to a summary.
        await queue.drain()
        let orphanSaved = try await repo.item(id: orphan.id)
        let busySaved = try await repo.item(id: busy.id)
        XCTAssertEqual(orphanSaved?.summary, "ai summary")
        XCTAssertEqual(busySaved?.summary, "ai summary")
        // The busy item's single job was drained, not duplicated.
        let busyJobs = try await repo.db.queue.read { db in
            try AIJob
                .filter(Column("itemId") == busy.id && Column("deletedAt") == nil)
                .fetchCount(db)
        }
        XCTAssertEqual(busyJobs, 1)
    }

    /// transcription.pending items are owned by the DeferredTranscriber —
    /// the orphan requeue must not touch them and a stray extract job
    /// retires without settling or summarizing.
    func testPendingTranscriptionSkipsRequeueAndSettle() async throws {
        let provider = StubExtractionProvider()
        provider.results = [.success(stubResult())]
        let (queue, repo, _) = try makeQueue(provider: provider)

        // Pending + empty transcript: no settle, no job.
        let pendingEmpty = makeMeeting(rawText: "  ")
        try await repo.insert(pendingEmpty, attachments: [])
        // Pending + partial transcript: no premature summarize.
        let pendingPartial = makeMeeting(rawText: "[0:01] partial words")
        try await repo.insert(pendingPartial, attachments: [])
        for item in [pendingEmpty, pendingPartial] {
            try await repo.setFields(itemId: item.id, [
                ExtractedField(id: UUID(), createdAt: now, updatedAt: now,
                               deletedAt: nil, deviceId: "dev",
                               itemId: item.id,
                               key: MeetingItem.transcriptionPendingKey,
                               value: "1", valueType: .text, confidence: 1,
                               origin: .user),
            ])
        }
        // Control: a normal orphan still requeues.
        let orphan = makeMeeting(rawText: "[0:01] real transcript")
        try await repo.insert(orphan, attachments: [])

        let count = try await queue.requeueOrphanedMeetingSummaries()
        XCTAssertEqual(count, 1, "only the unmarked orphan is touched")
        for item in [pendingEmpty, pendingPartial] {
            let saved = try await repo.item(id: item.id)
            XCTAssertEqual(saved?.summary, "")
            let jobs = try await repo.db.queue.read { db in
                try AIJob.filter(Column("itemId") == item.id).fetchCount(db)
            }
            XCTAssertEqual(jobs, 0)
        }

        // A stray job on a pending item retires without an AI call or settle.
        try await queue.enqueueExtract(itemId: pendingPartial.id)
        try await queue.enqueueExtract(itemId: pendingEmpty.id)
        await queue.drain()
        XCTAssertEqual(provider.calls, 1,
                       "only the unmarked orphan's job reaches the provider")
        let emptySaved = try await repo.item(id: pendingEmpty.id)
        XCTAssertEqual(emptySaved?.summary, "",
                       "pending audio owns the item — no 'No speech recorded'")
        let job = try await jobFor(itemId: pendingPartial.id, repo: repo)
        XCTAssertEqual(job.state, .done)
    }

    private func jobFor(itemId: UUID, repo: ItemRepository) async throws -> AIJob {
        try await repo.db.queue.read { db in
            try AIJob.filter(Column("itemId") == itemId).fetchOne(db)!
        }
    }
}
