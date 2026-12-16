import Foundation
import GRDB

public actor AIJobQueue {
    static let backoffs: [TimeInterval] = [30, 120, 600]
    static let maxAttempts = 3

    let repo: ItemRepository
    let provider: ExtractionProvider
    let validator: ExtractionValidator
    let now: @Sendable () -> Date
    let calendar: Calendar
    public nonisolated let dailyCap: Int

    public init(repo: ItemRepository, provider: ExtractionProvider,
                validator: ExtractionValidator, now: @escaping @Sendable () -> Date,
                dailyCap: Int = 50, calendar: Calendar = .current) {
        self.repo = repo
        self.provider = provider
        self.validator = validator
        self.now = now
        self.dailyCap = dailyCap
        self.calendar = calendar
    }

    public func enqueueExtract(itemId: UUID, backfill: Bool = false) async throws {
        let now = self.now()
        let job = AIJob(id: UUID(), createdAt: now, updatedAt: now, deletedAt: nil,
                        deviceId: try await deviceId(for: itemId) ?? "", itemId: itemId,
                        type: backfill ? .extractBackfill : .extract,
                        state: .queued, attempts: 0,
                        lastError: nil, nextAttemptAt: now)
        try await repo.db.queue.write { db in try job.insert(db) }
    }

    /// Plan upgraded: quota-paused jobs become runnable immediately.
    public func retryQuotaJobs() async throws {
        try await repo.db.queue.write { db in
            try db.execute(
                sql: """
                    UPDATE aiJob SET nextAttemptAt = ?, lastError = NULL,
                           updatedAt = ?
                    WHERE state = ? AND lastError LIKE 'quotaExceeded%'
                    """,
                arguments: [now(), now(), AIJobState.queued.rawValue])
        }
    }

    public func drain() async {
        let jobs: [AIJob]
        do {
            jobs = try await repo.db.queue.read { db in
                try AIJob
                    .filter(Column("state") == AIJobState.queued.rawValue
                            && Column("nextAttemptAt") <= now()
                            && Column("deletedAt") == nil)
                    .order(Column("nextAttemptAt"))
                    .fetchAll(db)
            }
        } catch {
            return
        }
        for job in jobs {
            await process(job)
        }
    }

    private func process(_ job: AIJob) async {
        var job = job
        let now = self.now()
        guard var item = try? await repo.item(id: job.itemId) else {
            job.state = .done
            try? await update(job)
            return
        }

        // Daily cap: defer to next day without consuming an attempt
        if let count = try? await todayRunCount(), count >= dailyCap {
            job.nextAttemptAt = calendar.date(byAdding: .day, value: 1,
                                              to: calendar.startOfDay(for: now)) ?? now
            try? await update(job)
            return
        }

        // Deferred transcription still owns this meeting — never settle or
        // summarize a partial transcript. A stray job just retires.
        if item.source == .meeting,
           (try? await hasTranscriptionPending(itemId: item.id)) == true {
            job.state = .done
            try? await update(job)
            return
        }

        // A meeting with no speech can never produce a summary — settle it
        // instead of spending an AI call (and never leave it "reading").
        if item.source == .meeting
            && item.rawText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            item.summary = MeetingItem.noSpeechSummary
            item.status = .ready
            item.updatedAt = now
            try? await repo.update(item)
            job.state = .done
            try? await update(job)
            return
        }

        job.state = .running
        try? await update(job)
        item.status = .processing
        item.updatedAt = now
        try? await repo.update(item)

        do {
            // locale is the UI language hint only — the Worker must never let
            // it influence the output language (meetings proved it can).
            let locale = Locale.current
            let knownTags = ((try? repo.allTags(limit: 40)) ?? []).map(\.name)
            let result = try await provider.extract(
                text: item.rawText, locale: locale,
                source: item.source, knownTags: knownTags,
                purpose: job.type == .extractBackfill ? "backfill" : nil,
                meetingDate: item.source == .meeting ? item.createdAt : nil)
            if item.source == .meeting {
                guard let latest = try await repo.item(id: item.id),
                      latest.rawText == item.rawText,
                      (try await hasTranscriptionPending(itemId: item.id)) == false else {
                    job.state = .done
                    try? await update(job)
                    return
                }
            }
            let (fields, status) = validator.validate(result, now: now)

            let run = ExtractionRun(id: UUID(), createdAt: now, updatedAt: now,
                                    deletedAt: nil, deviceId: item.deviceId,
                                    itemId: item.id, model: "proxy",
                                    schemaVersion: result.schemaVersion,
                                    tokensIn: 0, tokensOut: 0, costEstimate: 0)
            try await repo.db.queue.write { db in try run.insert(db) }
            let extracted = fields.map {
                ExtractedField(id: UUID(), createdAt: now, updatedAt: now,
                               deletedAt: nil, deviceId: item.deviceId, itemId: item.id,
                               key: $0.key, value: $0.value, valueType: $0.valueType,
                               confidence: $0.confidence, origin: .ai)
            }
            // setFields replaces all fields — keep user-origin ones
            // (durationSeconds, originalText, userEdited) written at capture/edit.
            var merged = extracted
            let prior = (try? repo.fields(itemId: item.id)) ?? []
            let kept = prior
                .filter { $0.origin == .user }
                .filter { k in !extracted.contains { $0.key == k.key } }
            merged.append(contentsOf: kept)
            // A user-edited item keeps its title/summary/text; AI may still
            // add fields and tags.
            let userEdited = prior.contains { $0.key == "userEdited" }
            // Tidied text only applies to typed/dictated notes.
            var cleaned: String?
            if !userEdited,
               let c = result.cleanedText?.trimmingCharacters(in: .whitespacesAndNewlines),
               !c.isEmpty, c != item.rawText,
               item.source == .text || item.source == .voice {
                cleaned = c
                if !merged.contains(where: { $0.key == "originalText" }) {
                    merged.append(ExtractedField(
                        id: UUID(), createdAt: now, updatedAt: now, deletedAt: nil,
                        deviceId: item.deviceId, itemId: item.id, key: "originalText",
                        value: item.rawText, valueType: .text,
                        confidence: 1, origin: .user))
                }
            }
            try await repo.setFields(itemId: item.id, merged)
            if let vectors = result.vectors, !vectors.isEmpty {
                try? await repo.setItemVectors(itemId: item.id, vectors: vectors,
                                               model: "bge-m3", deviceId: item.deviceId,
                                               now: now)
            }
            // Recurring-charge hint → suggestion chip "Track as subscription".
            if let rec = result.recurring,
               !merged.contains(where: { $0.key == "recurring" }) {
                merged.append(ExtractedField(
                    id: UUID(), createdAt: now, updatedAt: now, deletedAt: nil,
                    deviceId: item.deviceId, itemId: item.id, key: "recurring",
                    value: [rec.cycle, rec.vendor, rec.amount, rec.currency].joined(separator: "|"),
                    valueType: .text, confidence: 0.8, origin: .ai))
            }
            // Tags the user dismissed never come back.
            let dismissed = Set((prior.first { $0.key == "dismissedTags" }?.value ?? "")
                .split(separator: ",")
                .map { $0.trimmingCharacters(in: .whitespaces).lowercased() })
            let tagNames = result.tags.filter {
                !dismissed.contains($0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased())
            }
            // Meeting ask suggestions: generated once with the default
            // summary and stored as a hidden field — they feed the
            // per-meeting composer chips and are never regenerated.
            if item.source == .meeting,
               let suggestions = result.askSuggestions, !suggestions.isEmpty {
                merged.append(ExtractedField(
                    id: UUID(), createdAt: now, updatedAt: now, deletedAt: nil,
                    deviceId: item.deviceId, itemId: item.id,
                    key: "ask.suggestions",
                    value: (try? String(data: JSONEncoder().encode(suggestions),
                                        encoding: .utf8)) ?? "[]",
                    valueType: .text, confidence: 1, origin: .ai))
                try await repo.setFields(itemId: item.id, merged)
            }
            try await repo.setAITags(itemId: item.id, names: tagNames,
                                     deviceId: item.deviceId, now: now)
            item.kind = result.kind
            if !userEdited {
                item.title = result.title
                item.summary = cleaned ?? result.summary
            }
            item.language = result.language
            item.status = status
            item.updatedAt = now
            try await repo.update(item)
            let suggestions = ReminderPlanner.suggestions(
                item: item, fields: extracted, now: now, timeZone: calendar.timeZone)
            try await repo.db.queue.write { db in
                for var suggestion in suggestions { try suggestion.insert(db) }
            }
            job.state = .done
            try? await update(job)
        } catch let e as ProviderError {
            switch e {
            case .offline:
                job.state = .queued
                job.lastError = "offline"
                job.nextAttemptAt = now.addingTimeInterval(30)
                try? await update(job)
                try? await setItemStatus(&item, .captured)
            case .rateLimited(let retryAfter):
                job.state = .queued
                job.lastError = "rateLimited"
                job.nextAttemptAt = retryAfter.map { now.addingTimeInterval($0) }
                    ?? nextLocalMidnight(after: now)
                try? await update(job)
                try? await setItemStatus(&item, .captured)
            case .quotaExceeded(let kind, let resetsAt):
                // Weekly plan cap: stay queued until the quota resets (or the
                // plan upgrades — the app re-drains the queue on that event).
                job.state = .queued
                job.lastError = "quotaExceeded:\(kind)"
                job.nextAttemptAt = resetsAt ?? nextLocalMidnight(after: now)
                try? await update(job)
                try? await setItemStatus(&item, .captured)
            default:
                await rescheduleOrFail(&job, item: &item, error: String(describing: e), now: now)
            }
        } catch {
            await rescheduleOrFail(&job, item: &item, error: String(describing: error), now: now)
        }
    }

    private func rescheduleOrFail(_ job: inout AIJob, item: inout Item,
                                  error: String, now: Date) async {
        job.attempts += 1
        job.lastError = error
        if job.attempts >= Self.maxAttempts {
            job.state = .failed
            try? await update(job)
            try? await setItemStatus(&item, .failed)
        } else {
            job.state = .queued
            job.nextAttemptAt = now.addingTimeInterval(Self.backoffs[job.attempts - 1])
            try? await update(job)
            try? await setItemStatus(&item, .captured)
        }
    }

    /// Meetings stuck on "reading" because the app was killed between the
    /// item write and the job row (or the job was lost): any meeting whose
    /// summary is still empty, that is not failed, and has no live aiJob
    /// gets re-enqueued. Returns how many were requeued.
    @discardableResult
    public func requeueOrphanedMeetingSummaries() async throws -> Int {
        let now = self.now()
        let orphans: [Item] = try await repo.db.queue.read { db in
            try Item
                .filter(Column("deletedAt") == nil
                        && Column("source") == ItemSource.meeting.rawValue
                        && (Column("summary") == nil || Column("summary") == "")
                        && Column("status") != ItemStatus.failed.rawValue)
                .fetchAll(db)
                .filter { item in
                    (try? AIJob
                        .filter(Column("itemId") == item.id
                                && Column("deletedAt") == nil)
                        .fetchCount(db)) == 0
                        && (try? ExtractedField
                            .filter(Column("itemId") == item.id
                                    && Column("key") == MeetingItem.transcriptionPendingKey
                                    && Column("deletedAt") == nil)
                            .fetchCount(db)) == 0
                }
        }
        for item in orphans {
            // No transcript → settle without a job; else enqueue.
            if item.rawText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                var it = item
                it.summary = MeetingItem.noSpeechSummary
                it.status = .ready
                it.updatedAt = now
                try await repo.update(it)
            } else {
                try await enqueueExtract(itemId: item.id)
            }
        }
        return orphans.count
    }

    /// Hidden `transcription.pending` marker — deferred transcription
    /// still owns the item; nothing else may settle or summarize it.
    private func hasTranscriptionPending(itemId: UUID) async throws -> Bool {
        try await repo.db.queue.read { db in
            try ExtractedField
                .filter(Column("itemId") == itemId
                        && Column("key") == MeetingItem.transcriptionPendingKey
                        && Column("deletedAt") == nil)
                .fetchCount(db) > 0
        }
    }

    /// The last error of the item's newest live job — the UI maps
    /// "quotaExceeded:*" / "rateLimited" / failure onto its summary states.
    public func lastJobError(itemId: UUID) async throws -> (error: String, state: AIJobState)? {
        try await repo.db.queue.read { db in
            guard let job = try AIJob
                .filter(Column("itemId") == itemId && Column("deletedAt") == nil)
                .order(Column("updatedAt").desc)
                .fetchOne(db) else { return nil }
            return (job.lastError ?? "", job.state)
        }
    }

    /// Extractions run today (device-local day) — shown in the account drawer
    /// as "AI reads today: N of `dailyCap`".
    public func todayRunCount() async throws -> Int {
        let start = calendar.startOfDay(for: now())
        let end = calendar.date(byAdding: .day, value: 1, to: start)!
        return try await repo.db.queue.read { db in
            try Int.fetchOne(
                db,
                sql: "SELECT COUNT(*) FROM extractionRun WHERE createdAt >= ? AND createdAt < ?",
                arguments: [start, end]
            ) ?? 0
        }
    }

    private func nextLocalMidnight(after date: Date) -> Date {
        calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: date)) ?? date
    }

    private func setItemStatus(_ item: inout Item, _ status: ItemStatus) async throws {
        item.status = status
        item.updatedAt = now()
        try await repo.update(item)
    }

    private func deviceId(for itemId: UUID) async throws -> String? {
        try await repo.db.queue.read { db in
            try String.fetchOne(db, sql: "SELECT deviceId FROM item WHERE id = ?",
                                arguments: [itemId])
        }
    }

    private func update(_ job: AIJob) async throws {
        var job = job
        job.updatedAt = now()
        let toSave = job
        try await repo.db.queue.write { db in try toSave.update(db) }
    }
}
