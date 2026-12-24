import Foundation
import GRDB
import PalmyCore

/// Finishes recordings that stopped with untranscribed pending-audio
/// segments (offline meetings, interrupted deferred spans). For each item
/// marked `transcription.pending` it transcribes the remaining files —
/// via /v1/stt/async — merges utterances into rawText by meeting-time offset, and
/// only then clears the marker, removes the dir and enqueues the extract.
/// Files are deleted as they succeed so a killed run resumes mid-list.
actor DeferredTranscriber {
    private let db: PalmyDatabase
    private let repo: ItemRepository
    private let queue: AIJobQueue
    private let extraction: ProxyExtractionProvider
    private let store: URL
    private let deviceId: String
    /// Settings › dictation locale id at call time.
    private let localeId: @Sendable () -> String
    private let canUseCloud: @Sendable () -> Bool
    private let polishLine: (@Sendable (String) async -> String?)?
    private var running = false
    private var runRequested = false

    init(db: PalmyDatabase, repo: ItemRepository, queue: AIJobQueue,
         extraction: ProxyExtractionProvider, store: URL, deviceId: String,
         localeId: @escaping @Sendable () -> String,
         canUseCloud: @escaping @Sendable () -> Bool = { true },
         polishLine: (@Sendable (String) async -> String?)? = nil) {
        self.db = db; self.repo = repo; self.queue = queue
        self.extraction = extraction; self.store = store; self.deviceId = deviceId
        self.localeId = localeId; self.canUseCloud = canUseCloud
        self.polishLine = polishLine
    }

    /// Marker keys the transcriber owns — `pending` blocks the summary,
    /// `gapfill` is tail-fill behind an already-generated summary.
    /// `transcription.incomplete` is deliberately NOT scanned: mid-meeting
    /// drops only get an opt-in re-transcribe prompt on the detail screen.
    private static let markerKeys = [MeetingItem.transcriptionPendingKey,
                                     MeetingItem.transcriptionGapfillKey]
    /// Everything a successful pass clears — scan markers plus the
    /// opt-in `incomplete` flag.
    private static let allMarkerKeys = markerKeys
        + [MeetingItem.transcriptionIncompleteKey]

    /// Items still carrying a pending/gapfill marker. Skips deleted rows.
    func pendingItems() async -> [Item] {
        (try? await db.queue.read { [deviceId] d in
            let ids = Set(try ExtractedField
                .filter((Column("key") == MeetingItem.transcriptionPendingKey
                         || Column("key") == MeetingItem.transcriptionGapfillKey)
                        && Column("deletedAt") == nil && Column("deviceId") == deviceId)
                .fetchAll(d)
                .map(\.itemId))
            return try ids.compactMap { id in
                let item = try Item.fetchOne(d, key: id)
                return item?.deletedAt == nil ? item : nil
            }
            // Newest first — the meeting the user just saved shouldn't
            // queue behind older backlog (each item can take minutes of
            // upload + async-STT polling).
            .sorted { $0.createdAt > $1.createdAt }
        }) ?? []
    }

    /// One run at a time; safe to call from every trigger.
    func run() async {
        guard !running else { runRequested = true; return }
        running = true
        defer { running = false }
        repeat {
            runRequested = false
            for item in await pendingItems() {
                if Task.isCancelled { return }
                // A save during the run re-queues — break early so the
                // newest-first ordering applies to the fresh snapshot.
                if runRequested { break }
                // Per-item watchdog: a wedged network/db await must not
                // starve the rest of the queue forever. The work task is
                // cancelled on timeout and the queue moves on — per-file
                // progress is incremental (files deleted as done), so a
                // retried item resumes where it stopped.
                let flag = CompletionFlag()
                let work = Task { [self] in
                    await process(item)
                    flag.finish()
                }
                for _ in 0..<600 where !flag.isDone {
                    if Task.isCancelled { work.cancel(); return }
                    try? await Task.sleep(for: .seconds(1))
                }
                if flag.isDone {
                    work.cancel() // no-op, already finished
                } else {
                    work.cancel()
                    await registerFailure(item.id, error: WatchdogTimeout())
                }
            }
        } while runRequested
    }

    /// Marks an item whose processing ran past the watchdog — recorded in
    /// the marker value so a stuck meeting is diagnosable from the DB.
    private struct WatchdogTimeout: Error, CustomStringConvertible {
        let description = "watchdogTimeout"
    }

    /// Lock-protected flag the watchdog polls — a `Task` can't be asked
    /// "are you finished", so the work closure flips this instead.
    private final class CompletionFlag: @unchecked Sendable {
        private var done = false
        private let lock = NSLock()
        func finish() { lock.lock(); done = true; lock.unlock() }
        var isDone: Bool { lock.lock(); defer { lock.unlock() }; return done }
    }

    /// Cheap observability: appends `@phase` to the marker value while a
    /// pass runs, so a wedged item is diagnosable from the synced record.
    private func markPhase(_ itemId: UUID, _ phase: String) async {
        guard var fields = try? repo.fields(itemId: itemId),
              var marker = fields.first(where: { Self.markerKeys.contains($0.key) })
        else { return }
        let head = marker.value.split(separator: ":").first ?? "1"
        let rest = marker.value.split(separator: ":").dropFirst().first.map(String.init) ?? "auto"
        let reason = rest.split(separator: "@").first.map(String.init) ?? rest
        fields.removeAll { Self.markerKeys.contains($0.key) }
        marker.value = "\(head):\(reason)@\(phase)"
        marker.updatedAt = Date()
        fields.append(marker)
        _ = try? repo.setFields(itemId: itemId, fields)
    }

    /// Failures are counted in the marker's field value: once they run out
    /// — or the failure is terminal (quota exhausted) — the marker is
    /// cleared and the summary still generates from whatever transcript
    /// exists. Pending takes + retained audio stay for a manual
    /// re-transcribe, so the "Transcribing…" pill never spins forever.
    private static let maxAttempts = 3

    private static func isRateLimited(_ error: Error) -> Bool {
        if case ProviderError.rateLimited = error { return true }
        return false
    }

    /// Short error tag kept in the marker value after the attempt count
    /// ("2:invalidResponse") — synced, so stuck meetings are diagnosable
    /// from the backend without device access.
    private static func errorTag(_ error: Error) -> String {
        String(describing: error).prefix(40)
            .prefix { $0.isLetter || $0.isNumber || $0 == "." }
            .description
    }

    private func registerFailure(_ itemId: UUID, error: Error) async {
        let terminal = Self.isRateLimited(error)
        guard var fields = try? repo.fields(itemId: itemId) else { return }
        let marker = fields.first { Self.markerKeys.contains($0.key) }
        let attempts = marker
            .flatMap { Int($0.value.split(separator: ":").first ?? "1") } ?? 1
        // Keep the defer reason alongside the new error tag.
        let reason = marker?.value.split(separator: ":").dropFirst().first.map(String.init)
        let markerKey = marker?.key ?? MeetingItem.transcriptionPendingKey
        fields.removeAll { Self.allMarkerKeys.contains($0.key) }
        if !terminal && attempts < Self.maxAttempts {
            let now = Date()
            fields.append(ExtractedField(
                id: UUID(), createdAt: now, updatedAt: now, deletedAt: nil,
                deviceId: deviceId, itemId: itemId,
                key: markerKey,
                value: "\(attempts + 1):\(reason.map { "\($0)+" } ?? "")\(Self.errorTag(error))",
                valueType: .text, confidence: 1, origin: .user))
            _ = try? repo.setFields(itemId: itemId, fields)
            // Transient failures self-heal — re-run shortly instead of
            // waiting for the next launch/save/foreground trigger.
            Task { [weak self] in
                try? await Task.sleep(for: .seconds(30))
                guard !Task.isCancelled else { return }
                await self?.run()
            }
            return
        }
        _ = try? repo.setFields(itemId: itemId, fields)
        // Keep the audio retained + retranscribable: .pending takes are
        // never pruned and hide the Re-transcribe action, so flip them.
        for var take in MeetingAudioTake.all(for: itemId, in: store)
            where take.state == .pending {
            take.state = .ready
            try? take.save(in: take.directory(for: itemId, in: store))
        }
        try? await queue.enqueueExtract(itemId: itemId)
        await queue.drain()
    }

    private func process(_ item: Item) async {
        let takes = MeetingAudioTake.all(for: item.id, in: store)
        for take in takes where take.state == .pending {
            await markPhase(item.id, "take")
            do {
                try await transcribe(itemId: item.id, takes: [take], automatic: true)
            } catch {
                guard !Task.isCancelled else { return }
                // Thrown CancellationError (store switched, item deleted)
                // still registers — bounded attempts beat a silent marker.
                await registerFailure(item.id, error: error)
                return
            }
        }
        // A crash can leave the marker in place before recovery finalizes the take.
        guard !takes.contains(where: { $0.state == .recording }) else { return }
        let dir = PendingAudioWriter.pendingDirectory(meetingId: item.id, in: store)
        let files = PendingAudioWriter.segments(in: dir)
        let language = localeId()
        let apple = MeetingBatchTranscriber(locale: language.isEmpty
                                            ? .current : Locale(identifier: language))
        if !files.isEmpty { await markPhase(item.id, "files") }
        for f in files {
            if Task.isCancelled || AccountStore.current != store { return }
            var segments: [MeetingSegment]?
            if !canUseCloud() {
                // Offline: on-device Apple speech only — no local Whisper.
                segments = await apple.transcribe(f)
            } else {
                do {
                    segments = try await transcribe(f, language: language)
                } catch {
                    if Task.isCancelled || AccountStore.current != store { return }
                    if Self.isRateLimited(error) {
                        await registerFailure(item.id, error: error)
                        return
                    }
                }
                if segments == nil {
                    segments = await apple.transcribe(f)
                }
            }
            if Task.isCancelled || AccountStore.current != store { return }
            guard let segments else {
                await registerFailure(item.id, error: ProviderError.invalidResponse)
                return
            }
            guard var current = try? repo.item(id: item.id) else { return }
            let existing = MeetingTranscript.segments(from: current.rawText)
            current.rawText = MeetingTranscript.render(MeetingTranscript.merged(
                rawText: current.rawText, with: segments.filter { !existing.contains($0) }))
            current.updatedAt = Date()
            guard (try? repo.update(current)) != nil else { return }
            try? FileManager.default.removeItem(at: f.url)
        }
        guard !Task.isCancelled, var fields = try? repo.fields(itemId: item.id) else { return }
        fields.removeAll { Self.allMarkerKeys.contains($0.key) }
        guard (try? repo.setFields(itemId: item.id, fields)) != nil else { return }
        try? FileManager.default.removeItem(at: dir)
        try? await queue.enqueueExtract(itemId: item.id)
        await queue.drain()
    }

    func retranscribe(itemId: UUID, now: Date) async throws {
        guard !running else { throw ProviderError.invalidResponse }
        running = true
        defer { running = false }
        do {
            let takes = MeetingAudioTake.all(for: itemId, in: store).filter { $0.isRetained(at: now) }
            try await transcribe(itemId: itemId, takes: takes, automatic: false)
            try? await queue.enqueueExtract(itemId: itemId)
        } catch {
            if runRequested { Task { await self.run() } }
            throw error
        }
        if runRequested { Task { await self.run() } }
        Task { await queue.drain() }
    }

    private func transcribe(itemId: UUID, takes: [MeetingAudioTake], automatic: Bool) async throws {
        guard !takes.isEmpty, let item = try repo.item(id: itemId) else {
            throw ProviderError.invalidResponse
        }
        var transcript = item.rawText
        for take in takes {
            let dir = take.directory(for: itemId, in: store)
            let files = PendingAudioWriter.segments(in: dir)
            guard !files.isEmpty else { throw ProviderError.invalidResponse }
            // Deferring cancelled the polish queue — give kept live lines
            // the same cleanup (fillers, punctuation) they'd have had.
            if automatic, let polish = polishLine {
                await markPhase(itemId, "polish")
                transcript = await polishLiveLines(take, rawText: transcript, polish: polish)
            }
            // Live already covered (almost) the whole take — re-transcribing
            // it would just spend quota to replace good text with worse.
            if automatic, liveCoverage(take, transcript: transcript) >= 0.85 { continue }
            var segments: [MeetingSegment] = []
            await markPhase(itemId, "stt")
            for file in files {
                try Task.checkCancellation()
                guard try repo.item(id: itemId) != nil else { throw CancellationError() }
                let checkpoint = file.url.appendingPathExtension("json")
                if automatic, let data = try? Data(contentsOf: checkpoint),
                   let cached = try? JSONDecoder().decode([MeetingSegment].self, from: data) {
                    segments += cached.filter { Self.hasSpokenContent($0.text) }
                    continue
                }
                // Deferred takes need the cloud engine — the on-device
                // Apple path is only for stranded orphan files.
                guard canUseCloud() else { throw ProviderError.invalidResponse }
                let result = try await transcribe(file, language: take.language)
                guard AccountStore.current == store else { throw CancellationError() }
                if automatic { try JSONEncoder().encode(result).write(to: checkpoint, options: .atomic) }
                segments += result.filter { Self.hasSpokenContent($0.text) }
            }
            if segments.isEmpty
                && MeetingTranscript.segments(from: transcript)
                    .contains(where: { $0.seconds >= take.start && $0.seconds < take.end }) {
                if automatic { continue }
                throw ProviderError.invalidResponse
            }
            transcript = automatic
                ? mergeKeepingLive(take, rawText: transcript, new: segments)
                : take.replacing(rawText: transcript, with: segments)
        }
        try Task.checkCancellation()
        await markPhase(itemId, "merge")
        guard try repo.replaceMeetingTranscript(itemId: itemId, original: item.rawText,
                                                transcript: transcript, now: Date()) else {
            throw ProviderError.invalidResponse
        }
        if automatic {
            for var take in takes {
                let dir = take.directory(for: itemId, in: store)
                take.state = .ready
                take.savedAt = Date()
                try take.save(in: dir)
                for file in PendingAudioWriter.segments(in: dir) {
                    try? FileManager.default.removeItem(at: file.url.appendingPathExtension("json"))
                }
            }
        }
    }

    /// Automatic (deferred) re-transcription fills coverage gaps only —
    /// segments the live stream already produced stay untouched, so a
    /// batch engine never clobbers better live text with worse guesses.
    /// Manual re-transcribe still replaces the take's whole range.
    private func mergeKeepingLive(_ take: MeetingAudioTake, rawText: String,
                                  new: [MeetingSegment]) -> String {
        let existing = MeetingTranscript.segments(from: rawText)
        let intervals = MeetingTranscript.coverageIntervals(
            existing.filter { $0.seconds >= take.start && $0.seconds < take.end })
        let fresh = new
            .filter { n in !intervals.contains { $0.contains(n.seconds) } }
            .map { n in
                MeetingSegment(seconds: min(max(take.start, n.seconds),
                                            max(take.start, take.end - 1)),
                               text: n.text, speaker: n.speaker)
            }
        guard !fresh.isEmpty else { return rawText }
        return MeetingTranscript.render(
            (existing + fresh).sorted { $0.seconds < $1.seconds })
    }

    /// A segment counts only when it holds at least one letter or digit —
    /// engines occasionally emit punctuation-only segments (".", "…") that
    /// would otherwise merge in as empty transcript bubbles.
    private static func hasSpokenContent(_ text: String) -> Bool {
        text.contains { $0.isLetter || $0.isNumber }
    }

    /// Polish the lines the live stream left inside the take's range —
    /// raw live text keeps fillers ("uh", "um") once the polish queue is
    /// cancelled, and those lines now survive as the final transcript.
    /// Post-meeting this runs through DeepSeek in ~3.5k-char batches (one
    /// call per chunk) instead of a Gemini round-trip per line.
    private func polishLiveLines(_ take: MeetingAudioTake, rawText: String,
                                 polish: @Sendable (String) async -> String?) async -> String {
        let segments = MeetingTranscript.segments(from: rawText)
        let inRange = segments.indices.filter {
            segments[$0].seconds >= take.start && segments[$0].seconds < take.end
        }
        guard !inRange.isEmpty else { return rawText }
        var chunks: [[Int]] = []
        var current: [Int] = []
        var chars = 0
        for idx in inRange {
            let len = segments[idx].text.utf16.count + 1
            if chars + len > 3_500, !current.isEmpty {
                chunks.append(current); current = []; chars = 0
            }
            current.append(idx); chars += len
        }
        if !current.isEmpty { chunks.append(current) }
        var replacements: [Int: String] = [:]
        for group in chunks {
            let source = group.map { segments[$0].text }.joined(separator: "\n")
            guard let cleaned = await polish(source) else { continue }
            let lines = cleaned.components(separatedBy: "\n")
            guard lines.count == group.count else { continue }
            for (i, idx) in group.enumerated() {
                let t = lines[i].trimmingCharacters(in: .whitespaces)
                if !t.isEmpty, t != segments[idx].text { replacements[idx] = t }
            }
        }
        guard !replacements.isEmpty else { return rawText }
        let out = segments.indices.map { i in
            replacements[i].map {
                MeetingSegment(seconds: segments[i].seconds, text: $0,
                               speaker: segments[i].speaker)
            } ?? segments[i]
        }
        return MeetingTranscript.render(out.sorted { $0.seconds < $1.seconds })
    }

    /// Fraction of the take's [start, end) range covered by segments the
    /// live stream already wrote (by estimated word-count durations).
    private func liveCoverage(_ take: MeetingAudioTake, transcript: String) -> Double {
        MeetingTranscript.coverage(of: transcript, in: take.start..<take.end)
    }

    private func transcribe(_ file: PendingAudioWriter.SegmentFile,
                            language: String) async throws -> [MeetingSegment] {
        try await cloudTranscribe(file, language: language)
    }

    /// Upload one segment file, poll status until done — utterances come
    /// back file-relative and get shifted by the file's meeting offset.
    private func cloudTranscribe(
        _ f: PendingAudioWriter.SegmentFile, language: String) async throws -> [MeetingSegment] {
        guard AccountStore.current == store else { throw CancellationError() }
        let data = try Data(contentsOf: f.url)
        let upload = try await extraction.sttAsyncUpload(
            data, language: language.isEmpty ? nil : language)
        // Deepgram answers synchronously — no polling.
        if case .done(let segs) = upload {
            return segs.map {
                MeetingSegment(seconds: $0.seconds + Int(f.offsetSeconds),
                               text: $0.text, speaker: $0.speaker)
            }
        }
        guard case .job(let jobId) = upload else {
            throw ProviderError.invalidResponse
        }
        for _ in 0..<45 {
            try Task.checkCancellation()
            guard AccountStore.current == store else { throw CancellationError() }
            switch try await extraction.sttAsyncStatus(jobId: jobId) {
            case .done(let segs):
                return segs.map {
                    MeetingSegment(seconds: $0.seconds + Int(f.offsetSeconds),
                                   text: $0.text, speaker: $0.speaker)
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
