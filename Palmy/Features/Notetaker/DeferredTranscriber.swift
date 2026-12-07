import Foundation
import GRDB
import PalmyCore

/// Finishes recordings that stopped with untranscribed pending-audio
/// segments (offline meetings, interrupted deferred spans). For each item
/// marked `transcription.pending` it transcribes the remaining files —
/// cloud via /v1/stt/async first, Apple's batch recognizer as the
/// fallback — merges utterances into rawText by meeting-time offset, and
/// only then clears the marker, removes the dir and enqueues the extract.
/// Files are deleted as they succeed so a killed run resumes mid-list.
actor DeferredTranscriber {
    private let db: PalmyDatabase
    private let repo: ItemRepository
    private let queue: AIJobQueue
    private let extraction: ProxyExtractionProvider
    private let deviceId: String
    /// Settings › dictation locale id at call time.
    private let localeId: @Sendable () -> String
    private var running = false

    init(db: PalmyDatabase, repo: ItemRepository, queue: AIJobQueue,
         extraction: ProxyExtractionProvider, deviceId: String,
         localeId: @escaping @Sendable () -> String) {
        self.db = db; self.repo = repo; self.queue = queue
        self.extraction = extraction; self.deviceId = deviceId
        self.localeId = localeId
    }

    /// Items still carrying the pending marker. Skips deleted rows.
    func pendingItems() async -> [Item] {
        (try? await db.queue.read { d in
            let ids = try ExtractedField
                .filter(Column("key") == MeetingItem.transcriptionPendingKey
                        && Column("deletedAt") == nil)
                .fetchAll(d)
                .map(\.itemId)
            return try ids.compactMap { id in
                let item = try Item.fetchOne(d, key: id)
                return item?.deletedAt == nil ? item : nil
            }
        }) ?? []
    }

    /// One run at a time; safe to call from every trigger.
    func run() async {
        guard !running else { return }
        running = true
        defer { running = false }
        for item in await pendingItems() {
            if Task.isCancelled { return }
            await process(item)
        }
    }

    private func process(_ item: Item) async {
        let files = PendingAudioWriter.strandedSegments(meetingId: item.id)
        var newSegs: [MeetingSegment] = []
        var failures = 0
        let id = localeId()
        let apple = MeetingBatchTranscriber(
            locale: id.isEmpty ? .current : Locale(identifier: id))
        for f in files {
            if Task.isCancelled { return }
            var segs: [MeetingSegment]?
            // 503 not configured / 402 quota / job error → straight to
            // Apple; a generic cloud failure retries once, then falls back.
            for attempt in 0..<2 {
                do {
                    segs = try await cloudTranscribe(f)
                    break
                } catch let e as ProviderError {
                    if case .quotaExceeded = e { break }
                    if case .server(let s) = e, s == 503 { break }
                    if attempt == 1 { break }
                } catch {
                    if attempt == 1 { break }
                }
            }
            if segs == nil { segs = await apple.transcribe(f) }
            if let segs {
                newSegs += segs
                try? FileManager.default.removeItem(at: f.url)
            } else {
                failures += 1
            }
        }
        if Task.isCancelled { return }
        if !newSegs.isEmpty {
            var it = item
            it.rawText = MeetingTranscript.render(
                MeetingTranscript.merged(rawText: it.rawText, with: newSegs))
            it.updatedAt = Date()
            try? await repo.update(it)
        }
        // Files left → keep the marker + dir for the next trigger.
        guard failures == 0 else { return }
        setPending(false, itemId: item.id)
        try? FileManager.default.removeItem(
            at: PendingAudioWriter.pendingDirectory(meetingId: item.id))
        try? await queue.enqueueExtract(itemId: item.id)
        await queue.drain()
    }

    /// Set/clear the marker preserving the item's other fields —
    /// `setFields` replaces them wholesale.
    private func setPending(_ pending: Bool, itemId: UUID) {
        var fields = (try? repo.fields(itemId: itemId)) ?? []
        fields.removeAll { $0.key == MeetingItem.transcriptionPendingKey }
        if pending {
            let now = Date()
            fields.append(ExtractedField(
                id: UUID(), createdAt: now, updatedAt: now, deletedAt: nil,
                deviceId: deviceId, itemId: itemId,
                key: MeetingItem.transcriptionPendingKey, value: "1",
                valueType: .text, confidence: 1, origin: .user))
        }
        try? repo.setFields(itemId: itemId, fields)
    }

    /// Upload one segment file, poll status until done — utterances come
    /// back file-relative and get shifted by the file's meeting offset.
    private func cloudTranscribe(
        _ f: PendingAudioWriter.SegmentFile) async throws -> [MeetingSegment] {
        let data = try Data(contentsOf: f.url)
        let lang = localeId()
        let upload = try await extraction.sttAsyncUpload(
            data, language: lang.isEmpty ? nil : lang)
        // Deepgram answers synchronously — no polling.
        if case .done(let segs) = upload {
            return segs.map {
                MeetingSegment(seconds: $0.seconds + Int(f.offsetSeconds),
                               text: $0.text)
            }
        }
        guard case .job(let jobId) = upload else {
            throw ProviderError.invalidResponse
        }
        for _ in 0..<45 {
            try Task.checkCancellation()
            switch try await extraction.sttAsyncStatus(jobId: jobId) {
            case .done(let segs):
                return segs.map {
                    MeetingSegment(seconds: $0.seconds + Int(f.offsetSeconds),
                                   text: $0.text)
                }
            case .error:
                throw ProviderError.invalidResponse
            case .running:
                try await Task.sleep(nanoseconds: 2_000_000_000)
            }
        }
        throw ProviderError.invalidResponse
    }
}
