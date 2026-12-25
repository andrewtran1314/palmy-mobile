import Foundation
import GRDB

public extension AIJob {
    static var summaryJobs: QueryInterfaceRequest<AIJob> {
        AIJob.filter(Column("type") == AIJobType.extract.rawValue && Column("deletedAt") == nil)
            .order(Column("updatedAt").desc, Column("createdAt").desc)
    }

    var isAIQuotaPaused: Bool {
        state == .queued && lastError == "quotaExceeded:ai"
    }
}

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
        let date = now()
        try await repo.db.queue.write { db in
            guard let item = try Item.fetchOne(db, key: itemId), item.deletedAt == nil else { return }
            let isMeetingSummary = item.source == .meeting && !backfill
            let pausedJob = isMeetingSummary ? try AIJob
                .filter(Column("state") == AIJobState.queued.rawValue
                        && Column("deletedAt") == nil
                        && Column("lastError") == "quotaExceeded:ai"
                        && Column("nextAttemptAt") > date)
                .order(Column("nextAttemptAt")).fetchOne(db) : nil
            if isMeetingSummary,
               try AIJob.summaryJobs.filter(Column("itemId") == itemId
                                            && Column("state") == AIJobState.queued.rawValue)
                   .fetchCount(db) > 0 {
                return
            }
            let job = AIJob(id: UUID(), createdAt: date, updatedAt: date, deletedAt: nil,
                            deviceId: item.deviceId, itemId: itemId,
                            type: backfill ? .extractBackfill : .extract,
                            state: .queued, attempts: 0,
                            lastError: pausedJob?.lastError,
                            nextAttemptAt: pausedJob?.nextAttemptAt ?? date)
            try job.insert(db)
        }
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

    /// A `.running` job this old is dead — the app was killed or its task
    /// cancelled mid-extraction. Live jobs stay well under this.
    public static let runningStaleAfter: TimeInterval = 600

    public func drain() async {
        // Requeue stale `.running` rows — drain() only picks `.queued`, so
        // without this a killed mid-run job stays "live" forever and the
        // item shows "Reading…" permanently.
        let staleBefore = now().addingTimeInterval(-Self.runningStaleAfter)
        try? await repo.db.queue.write { db in
            try db.execute(
                sql: """
                    UPDATE aiJob SET state = ?, nextAttemptAt = ?, updatedAt = ?
                    WHERE state = ? AND updatedAt < ? AND deletedAt IS NULL
                    """,
                arguments: [AIJobState.queued.rawValue, now(), now(),
                            AIJobState.running.rawValue, staleBefore])
        }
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
        let mayBePlainNote = item.source.isPlainNoteSource || item.source == .share
        let attachments = mayBePlainNote ? ((try? repo.attachments(itemId: item.id)) ?? []) : []
        let isPlainNote = item.isPlainNote(hasAttachments: !attachments.isEmpty)
        let extractionSource: ItemSource
        if isPlainNote {
            extractionSource = item.source == .share ? .text : item.source
        } else if item.source.isPlainNoteSource {
            extractionSource = attachments.contains { $0.mime == "application/pdf" } ? .share : .photo
        } else {
            extractionSource = item.source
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
        job.lastError = nil
        try? await update(job)
        let isBackfillReady = job.type == .extractBackfill && item.status == .ready
        if !isPlainNote && !isBackfillReady {
            item.status = .processing
            item.updatedAt = now
            try? await repo.update(item)
        }

        do {
            // locale is the UI language hint only — the Worker must never let
            // it influence the output language (meetings proved it can).
            let locale = Locale.current
            let knownTags = ((try? repo.allTags(limit: 40)) ?? []).map(\.name)
            let candidate = try await provider.extract(
                text: item.rawText, locale: locale,
                source: extractionSource, knownTags: knownTags,
                purpose: job.type == .extractBackfill ? "backfill" : nil,
                meetingDate: item.source == .meeting ? item.createdAt : nil)
            let result = DocumentFieldPolicy.checked(candidate, source: item.source, text: item.rawText)
            if item.source == .meeting || isPlainNote {
                let pending = item.source == .meeting
                    ? try await hasTranscriptionPending(itemId: item.id) : false
                guard let latest = try await repo.item(id: item.id),
                      latest.rawText == item.rawText, !pending else {
                    job.state = .done
                    try? await update(job)
                    if !pending, var latest = try? await repo.item(id: item.id),
                       latest.status == .processing,
                       !latest.summary.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        let latestId = latest.id
                        let currentJobId = job.id
                        let otherLive = (try? await repo.db.queue.read { db in
                            try AIJob
                                .filter(Column("itemId") == latestId
                                        && Column("id") != currentJobId
                                        && Column("deletedAt") == nil
                                        && [AIJobState.queued.rawValue, AIJobState.running.rawValue].contains(Column("state")))
                                .fetchCount(db)
                        }) ?? 0
                        if otherLive == 0 {
                            latest.status = .ready
                            latest.updatedAt = now
                            try? await repo.update(latest)
                        }
                    }
                    return
                }
                item = latest
            }
            let isNote = isPlainNote || (item.source != .meeting && result.kind == .note)
            let (fields, status) = isNote ? ([], ItemStatus.ready) : validator.validate(result, now: now)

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
            let prior = (try? repo.fields(itemId: item.id)) ?? []
            let kept = prior.filter { $0.origin == .user }
            let userKeys = Set(kept.map(\.key))
            var merged = extracted.filter { !userKeys.contains($0.key) } + kept
            let userEdited = prior.contains { $0.key == "userEdited" }
            // Scanned-document tidy: the model's cleanedText becomes the
            // readable body; the raw OCR moves to an `originalText` field —
            // the same "Palmy tidied this · Show original" pattern as voice
            // takes. .user origin keeps it across re-extractions. Skipped
            // when the user already edited the text. The OCR snapshot is
            // stored once (first tidy) and never overwritten, but rawText
            // refreshes on each re-extract so a better prompt still helps
            // old items via "Retry reading".
            if [ItemSource.camera, .photo, .share, .email].contains(item.source),
               !userEdited,
               let cleaned = result.cleanedText?.trimmingCharacters(in: .whitespacesAndNewlines),
               !cleaned.isEmpty,
               cleaned != item.rawText.trimmingCharacters(in: .whitespacesAndNewlines) {
                if !prior.contains(where: { $0.key == "originalText" }) {
                    merged.append(ExtractedField(
                        id: UUID(), createdAt: now, updatedAt: now, deletedAt: nil,
                        deviceId: item.deviceId, itemId: item.id, key: "originalText",
                        value: item.rawText, valueType: .text, confidence: 1, origin: .user))
                }
                item.rawText = cleaned
            }
            if let vectors = result.vectors, !vectors.isEmpty {
                try? await repo.setItemVectors(itemId: item.id, vectors: vectors,
                                               model: "bge-m3", deviceId: item.deviceId,
                                               now: now)
            }
            // Recurring-charge hint → suggestion chip "Track as subscription".
            if !isNote, DocumentFieldPolicy.isFinancial(result.kind), let rec = result.recurring,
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
            }
            try await repo.setFields(itemId: item.id, merged)
            try await repo.setAITags(itemId: item.id, names: tagNames,
                                     deviceId: item.deviceId, now: now)
            item.kind = isNote ? .note : result.kind
            if !userEdited {
                if isNote {
                    item.title = result.title.isEmpty
                        ? NoteFormatter.noteTitle(from: item.rawText) : result.title
                } else if item.source != .meeting {
                    item.title = result.title
                } else {
                    // Meetings keep the "Meeting · 20:44" clock default until
                    // the AI title lands — a name typed at setup or a manual
                    // rename (meeting.editedTitle, origin .user) always wins.
                    let named = prior.contains {
                        $0.key == MeetingItem.editedTitleKey && $0.origin == .user
                    }
                    let auto = item.title.isEmpty
                        || item.title.range(of: " · \\d{1,2}:\\d{2}$",
                                            options: .regularExpression) != nil
                        || prior.contains { $0.key == MeetingItem.editedTitleKey
                            && $0.origin == .ai }
                    if !named, auto, !result.title.isEmpty { item.title = result.title }
                }
                item.summary = isNote ? "" : result.summary
            }
            item.language = result.language
            item.status = status
            item.updatedAt = now
            try await repo.update(item)
            let suggestions = ReminderPlanner.suggestions(
                item: item, fields: extracted.filter { !userKeys.contains($0.key) }, now: now, timeZone: calendar.timeZone)
            let itemId = item.id
            try await repo.db.queue.write { db in
                let prior = try Reminder.filter(Column("itemId") == itemId).fetchAll(db)
                for var suggestion in suggestions {
                    let matching = prior.filter { $0.anchorFieldKey == suggestion.anchorFieldKey && $0.offsetSeconds == suggestion.offsetSeconds }
                    if var row = matching.first(where: { $0.state == .suggested && $0.deletedAt == nil }) {
                        row.fireAt = suggestion.fireAt
                        row.title = suggestion.title
                        row.updatedAt = now
                        try row.update(db)
                    } else if matching.isEmpty {
                        try suggestion.insert(db)
                    }
                }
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
                if !isPlainNote { try? await setItemStatus(&item, .captured) }
                await degradedMeetingSummary(item: &item, now: now)
            case .rateLimited(let retryAfter):
                job.state = .queued
                job.lastError = "rateLimited"
                job.nextAttemptAt = retryAfter.map { now.addingTimeInterval($0) }
                    ?? nextLocalMidnight(after: now)
                try? await update(job)
                if !isPlainNote { try? await setItemStatus(&item, .captured) }
                await degradedMeetingSummary(item: &item, now: now)
            case .quotaExceeded(let kind, let resetsAt):
                // Weekly plan cap: stay queued until the quota resets (or the
                // plan upgrades — the app re-drains the queue on that event).
                job.state = .queued
                job.lastError = "quotaExceeded:\(kind)"
                job.nextAttemptAt = resetsAt ?? nextLocalMidnight(after: now)
                try? await update(job)
                if !isPlainNote { try? await setItemStatus(&item, .captured) }
                await degradedMeetingSummary(item: &item, now: now)
            default:
                await rescheduleOrFail(&job, item: &item, error: String(describing: e), now: now, refreshStatus: !isPlainNote)
                await degradedMeetingSummary(item: &item, now: now)
            }
        } catch {
            await rescheduleOrFail(&job, item: &item, error: String(describing: error), now: now, refreshStatus: !isPlainNote)
            await degradedMeetingSummary(item: &item, now: now)
        }
    }

    /// iOS 26+ Apple Intelligence devices: when the cloud extract can't run
    /// (offline, rate limit, backend bug), still give the meeting a short
    /// on-device summary instead of "Couldn't summarize". The job stays
    /// queued so the full DeepSeek summary replaces it when the cloud is
    /// reachable again — the degraded marker field has origin .ai and is
    /// dropped automatically on the next successful extract.
    private func degradedMeetingSummary(item: inout Item, now: Date) async {
        #if canImport(FoundationModels)
        guard item.source == .meeting else { return }
        if #available(iOS 26.0, macOS 26.0, *) {
            guard OnDeviceLLM.isAvailable else { return }
            guard (try? await hasTranscriptionPending(itemId: item.id)) != true else { return }
            let prior = (try? repo.fields(itemId: item.id)) ?? []
            if prior.contains(where: { $0.key == "summary.degraded" }) {
                // Already summarized on-device — just keep it visible.
                if item.status != .ready {
                    item.status = .ready
                    item.updatedAt = now
                    try? await repo.update(item)
                }
                return
            }
            guard let text = try? await OnDeviceLLM.meetingSummary(transcript: item.rawText),
                  !text.isEmpty else { return }
            var fields = prior
            fields.append(ExtractedField(
                id: UUID(), createdAt: now, updatedAt: now, deletedAt: nil,
                deviceId: item.deviceId, itemId: item.id,
                key: "summary.degraded", value: "1",
                valueType: .text, confidence: 1, origin: .ai))
            try? await repo.setFields(itemId: item.id, fields)
            item.summary = text
            item.status = .ready
            item.updatedAt = now
            try? await repo.update(item)
        }
        #endif
    }

    private func rescheduleOrFail(_ job: inout AIJob, item: inout Item,
                                  error: String, now: Date, refreshStatus: Bool) async {
        job.attempts += 1
        job.lastError = error
        if job.attempts >= Self.maxAttempts {
            job.state = .failed
            try? await update(job)
            if refreshStatus { try? await setItemStatus(&item, .failed) }
        } else {
            job.state = .queued
            job.nextAttemptAt = now.addingTimeInterval(Self.backoffs[job.attempts - 1])
            try? await update(job)
            if refreshStatus { try? await setItemStatus(&item, .captured) }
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
        let stuckSummarized: [Item] = try await repo.db.queue.read { db in
            try Item
                .filter(Column("deletedAt") == nil
                        && Column("summary") != nil
                        && Column("summary") != ""
                        && [ItemStatus.processing.rawValue, ItemStatus.captured.rawValue].contains(Column("status")))
                .fetchAll(db)
                .filter { item in
                    (try? AIJob
                        .filter(Column("itemId") == item.id
                                && Column("deletedAt") == nil
                                && [AIJobState.queued.rawValue, AIJobState.running.rawValue].contains(Column("state")))
                        .fetchCount(db)) == 0
                        && (try? ExtractedField
                            .filter(Column("itemId") == item.id
                                    && Column("key") == MeetingItem.transcriptionPendingKey
                                    && Column("deletedAt") == nil)
                            .fetchCount(db)) == 0
                }
        }
        for var stuck in stuckSummarized {
            stuck.status = .ready
            stuck.updatedAt = now
            try await repo.update(stuck)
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

    private func update(_ job: AIJob) async throws {
        var job = job
        job.updatedAt = now()
        let toSave = job
        try await repo.db.queue.write { db in try toSave.update(db) }
    }
}
