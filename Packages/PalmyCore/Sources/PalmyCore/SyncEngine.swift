import Foundation
import GRDB

/// A record as it crosses the wire — `data` is the row's JSON payload.
public struct SyncedRecord: Codable, Sendable {
    public var tbl: String
    public var id: String
    /// ms since epoch — the LWW clock.
    public var updatedAt: Int64
    public var deletedAt: Int64?
    public var deviceId: String?
    public var data: [String: JSONValue]
    public var serverSeq: Int64?

    public init(tbl: String, id: String, updatedAt: Int64, deletedAt: Int64?,
                deviceId: String?, data: [String: JSONValue], serverSeq: Int64? = nil) {
        self.tbl = tbl; self.id = id; self.updatedAt = updatedAt
        self.deletedAt = deletedAt; self.deviceId = deviceId
        self.data = data; self.serverSeq = serverSeq
    }
}

public struct PushReply: Codable, Sendable {
    public var applied: [String]
    public var stale: [String]
}

public struct PullReply: Codable, Sendable {
    public var records: [SyncedRecord]
    public var nextCursor: Int64
    public var hasMore: Bool
    /// Set when tombstones were purged past our cursor — do a full re-pull
    /// and drop local rows the server no longer knows.
    public var resync: Bool?

    public init(records: [SyncedRecord], nextCursor: Int64, hasMore: Bool,
                resync: Bool? = nil) {
        self.records = records; self.nextCursor = nextCursor
        self.hasMore = hasMore; self.resync = resync
    }
}

/// Per-attachment cloud state from `POST /v1/files/status`.
public struct FileCloudStatus: Decodable, Sendable {
    /// "available" | "expiring" | "expired" | "missing" (no server row).
    public let state: String
    public let expiresAt: String?

    public init(state: String, expiresAt: String? = nil) {
        self.state = state; self.expiresAt = expiresAt
    }
}

public protocol SyncTransport: Sendable {
    func push(_ records: [SyncedRecord]) async throws -> PushReply
    func pull(cursor: Int64, limit: Int) async throws -> PullReply
    func putFile(attachmentId: String, thumb: Bool, data: Data,
                 mime: String, sha256: String) async throws
    func getFile(attachmentId: String, thumb: Bool) async throws -> Data
    /// Streams the file to `dest`, reporting bytes received. Partial files
    /// are the caller's to remove on failure.
    func getFile(attachmentId: String, thumb: Bool, to dest: URL,
                 progress: (@Sendable (Int64) -> Void)?) async throws
    /// `POST /v1/files/status` — nil when the transport can't answer.
    func fileStatuses(ids: [String]) async throws -> [String: FileCloudStatus]?
}

public extension SyncTransport {
    /// Whole-body fallback for transports without streaming support.
    func getFile(attachmentId: String, thumb: Bool, to dest: URL,
                 progress: (@Sendable (Int64) -> Void)?) async throws {
        let data = try await getFile(attachmentId: attachmentId, thumb: thumb)
        try data.write(to: dest)
        progress?(Int64(data.count))
    }

    func fileStatuses(ids: [String]) async throws -> [String: FileCloudStatus]? { nil }
}

public enum SyncError: Error, Equatable {
    case sessionInvalid
    case http(Int)
    /// Server answered 429 — `retryAfter` is its Retry-After seconds, nil
    /// when the header was absent.
    case rateLimited(retryAfter: TimeInterval?)
    /// The store being synced doesn't belong to the session's user — a
    /// store/account mismatch that must never push (privacy).
    case storeOwnerMismatch
}

/// Set while the engine commits its own writes (pull-apply, purge deletes).
/// GRDB calls transaction observers on the writer thread inside the commit,
/// so the flag is a plain lock — never touched through the actor. The app's
/// dirty observer reads it to tell engine writes from user writes.
public final class SyncWriteFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var _on = false
    public var isOn: Bool { lock.lock(); defer { lock.unlock() }; return _on }
    func set(_ new: Bool) { lock.lock(); _on = new; lock.unlock() }
}

/// Push/pull against Palmy Cloud. LWW on updatedAt; every applied write is
/// recorded in syncMeta so it never echoes back. Runs fully off-main.
public actor SyncEngine {
    public static let syncableTables = ["item", "extractedField", "attachment",
                                        "tag", "itemTag", "reminder", "itemVector", "subscription"]
    private static let batchSize = 500
    private static let pullPageSize = 500
    private static let maxBackoff: TimeInterval = 300
    /// Deleted rows are pushed only after the Undo window has closed.
    public static let undoHold: TimeInterval = 5

    private let db: PalmyDatabase
    private let repo: ItemRepository
    private let transport: SyncTransport
    private let filesDir: URL
    private let deviceId: String
    private let now: @Sendable () -> Date
    /// Called after pulled reminders land — the app reschedules notifications.
    private let onRemindersChanged: @Sendable () async -> Void
    /// Called on session_invalid — the app signs out locally.
    private let onSessionInvalid: @Sendable () async -> Void
    /// User id that owns this store, and the session's user — when both
    /// are known and differ, push refuses (per-account stores).
    private let ownerId: String?
    private let sessionUserId: @Sendable () -> String?

    private var syncing = false
    private var failures = 0
    /// A sync already running — `sync()` joins it instead of starting
    /// another or skipping, so pull-to-refresh really waits for fresh data.
    private var inflight: Task<Bool, Error>?
    /// Background file work (thumb prefetch + uploads) — never on the
    /// sync critical path, one drain at a time.
    private var fileTask: Task<Void, Never>?
    private var pendingThumbs: [Attachment] = []
    private var pendingUploadPrefer: [String] = []
    /// Keys pushed this sync cycle — during a resync they count as known
    /// to the server, so a fresh local row is never dropped as an orphan.
    private var pushedKeys = Set<String>()
    /// While set (a 429 came back), every sync trigger is a no-op until this
    /// deadline — the Retry-After the worker sent, or one hour when absent.
    private var rateLimitedUntil: Date?
    /// Read by the app's dirty observer; see SyncWriteFlag.
    public nonisolated let applyingWrites = SyncWriteFlag()

    public init(db: PalmyDatabase, repo: ItemRepository, transport: SyncTransport,
                filesDir: URL, deviceId: String, now: @escaping @Sendable () -> Date = Date.init,
                onRemindersChanged: @escaping @Sendable () async -> Void = {},
                onSessionInvalid: @escaping @Sendable () async -> Void = {},
                ownerId: String? = nil,
                sessionUserId: @escaping @Sendable () -> String? = { nil }) {
        self.db = db; self.repo = repo; self.transport = transport
        self.filesDir = filesDir; self.deviceId = deviceId; self.now = now
        self.onRemindersChanged = onRemindersChanged
        self.onSessionInvalid = onSessionInvalid
        self.ownerId = ownerId
        self.sessionUserId = sessionUserId
    }

    /// Push dirty rows + files, then pull. Joins an in-flight sync instead
    /// of starting a second one or returning instantly — the internal task
    /// is unstructured so a caller cancelling its await (another scheduleSync
    /// winning the debounce) never kills the sync itself.
    /// Returns false when it skipped — failures throw.
    @discardableResult
    public func sync() async throws -> Bool {
        if let until = rateLimitedUntil, now() < until {
            PerfLog.mark("sync skipped: rate-limited until \(until)")
            return false
        }
        if let inflight {
            PerfLog.mark("sync joined in-flight")
            return try await inflight.value
        }
        let task = Task<Bool, Error> { [self] in
            let tSync = Date()
            if let ownerId, sessionUserId() != ownerId {
                throw SyncError.storeOwnerMismatch
            }
            do {
                try await push()
                try await pull()
                failures = 0
                rateLimitedUntil = nil
                PerfLog.mark("sync total \(PerfLog.ms(tSync))")
                // File work is deferred off the critical path — the caller's
                // records are applied; uploads/thumbs drain in the background.
                kickFileWork()
                return true
            } catch {
                PerfLog.mark("sync failed: \(error)")
                failures += 1
                if case .rateLimited(let retryAfter) = error as? SyncError {
                    rateLimitedUntil = now()
                        .addingTimeInterval(retryAfter ?? 3600)
                }
                if (error as? SyncError) == .sessionInvalid {
                    await onSessionInvalid()
                }
                throw error
            }
        }
        inflight = task
        syncing = true
        defer { inflight = nil; syncing = false }
        return try await task.value
    }

    /// Thumb prefetches collected during pull + uploads for pushed
    /// attachments — bounded concurrency, deduped while a drain is live.
    private func kickFileWork() {
        if fileTask != nil { return }
        fileTask = Task.detached(priority: .utility) { [weak self] in
            guard let self else { return }
            while true {
                let thumbs = await self.takePendingThumbs()
                let prefer = await self.takePendingUploadPrefer()
                if thumbs.isEmpty && prefer.isEmpty { break }
                let t = Date()
                await self.prefetchThumbs(thumbs)
                do {
                    try await self.uploadPendingFiles(preferring: prefer)
                    PerfLog.mark("file work done in \(PerfLog.ms(t))")
                } catch {
                    PerfLog.mark("file work failed: \(error.localizedDescription)")
                }
            }
            await self.clearFileTask()
            // Work queued between the last drain and teardown → re-arm.
            await self.kickFileWork()
        }
    }

    private func takePendingThumbs() -> [Attachment] {
        defer { pendingThumbs = [] }
        return pendingThumbs
    }
    private func takePendingUploadPrefer() -> [String] {
        defer { pendingUploadPrefer = [] }
        return pendingUploadPrefer
    }
    private func clearFileTask() { fileTask = nil }

    /// Await the background file work (uploads, thumb prefetch) kicked off
    /// by the last sync. Tests and callers that need the uploads done use it;
    /// `sync()` itself returns as soon as records are pushed/pulled.
    public func drainFileWork() async { await fileTask?.value }

    /// Fetch missing thumbs, at most 4 at a time, best-effort.
    private func prefetchThumbs(_ thumbs: [Attachment]) async {
        guard !thumbs.isEmpty else { return }
        let t = Date()
        var it = thumbs.makeIterator()
        await withTaskGroup(of: Void.self) { g in
            for _ in 0..<4 {
                guard let a = it.next() else { break }
                g.addTask { [self] in await prefetchThumb(a) }
            }
            while let a = it.next() {
                await g.next()
                if Task.isCancelled { return }
                g.addTask { [self] in await prefetchThumb(a) }
            }
        }
        PerfLog.mark("prefetched \(thumbs.count) thumbs in \(PerfLog.ms(t))")
    }

    /// Exponential backoff delay after n consecutive failures.
    public var retryDelay: TimeInterval {
        min(Self.maxBackoff, pow(2, Double(failures)) * 5)
    }

    // MARK: - push

    /// Rows whose effective clock (max of updatedAt/deletedAt) is newer than
    /// what the cloud has (or never pushed). Soft-deleted rows are included —
    /// their deletedAt propagates — except ones still inside their Undo
    /// window, which are held back in syncState's pendingPurge map.
    public func dirtyRecords() async throws -> [SyncedRecord] {
        let nowMs = (now().timeIntervalSince1970 * 1000).rounded()
        let (out, deletedKeys, pending) = try await db.queue.read {
            d -> ([SyncedRecord], Set<String>, [String: Int64]) in
            var deletedKeys = Set<String>()
            var meta: [String: Double] = [:]
            for row in try Row.fetchAll(
                d, sql: "SELECT tbl, id, syncedUpdatedAt FROM syncMeta") {
                let tbl: String = row["tbl"]; let id: String = row["id"]
                meta["\(tbl)|\(id)"] = row["syncedUpdatedAt"]
            }
            let pending = (try? Self.pendingPurgeMap(d)) ?? [:]
            var out: [SyncedRecord] = []
            func add<T: Encodable>(_ tbl: String, _ rows: [T],
                                   _ id: (T) -> UUID, _ upd: (T) -> Date,
                                   _ del: (T) -> Date?) {
                for r in rows {
                    let upMs = (upd(r).timeIntervalSince1970 * 1000).rounded()
                    let delMs = del(r).map { ($0.timeIntervalSince1970 * 1000).rounded() }
                    // A delete is itself a state change — its clock is the
                    // tombstone time, so already-synced rows go dirty again.
                    let ms = max(upMs, delMs ?? 0)
                    let key = "\(tbl)|\(id(r).uuidString)"
                    if delMs != nil {
                        deletedKeys.insert(key)
                        if let until = pending[key], Double(until) > nowMs { continue }
                    }
                    if let m = meta[key], m >= ms { continue }
                    out.append(Self.payload(tbl: tbl, model: r, id: id(r),
                                            updatedMs: Int64(ms),
                                            deletedAt: del(r), deviceId: deviceId))
                }
            }
            add("item", try Item.fetchAll(d), \.id, \.updatedAt, \.deletedAt)
            add("extractedField", try ExtractedField.fetchAll(d),
                \.id, \.updatedAt, \.deletedAt)
            add("attachment", try Attachment.fetchAll(d),
                \.id, \.updatedAt, \.deletedAt)
            add("tag", try Tag.fetchAll(d), \.id, \.updatedAt, \.deletedAt)
            add("itemTag", try ItemTag.fetchAll(d), \.id, \.updatedAt, \.deletedAt)
            add("reminder", try Reminder.fetchAll(d), \.id, \.updatedAt, \.deletedAt)
            add("itemVector", try ItemVector.fetchAll(d), \.id, \.updatedAt, \.deletedAt)
            add("subscription", try Subscription.fetchAll(d), \.id, \.updatedAt, \.deletedAt)
            return (out, deletedKeys, pending)
        }
        // Prune entries whose row was restored (Undo) or already purged.
        let pruned = pending.filter { deletedKeys.contains($0.key) && Double($0.value) > nowMs }
        if pruned.count != pending.count {
            try? await setPendingPurge(pruned.isEmpty ? nil : pruned)
        }
        return out
    }

    // MARK: - pending purge (Undo window)

    /// Holds back every row tombstoned at/after `since` for the Undo window,
    /// so an Undo toast can fully cancel a delete before anything leaves the
    /// device. Persisted in syncState — survives an app kill.
    public func enqueuePendingPurge(since: Date,
                                    hold: TimeInterval = SyncEngine.undoHold) async throws {
        let map = try await db.queue.read { d in
            var map = try Self.pendingPurgeMap(d)
            for tbl in Self.syncableTables {
                for row in try Row.fetchAll(d, sql:
                    "SELECT id, deletedAt FROM \"\(tbl)\" WHERE deletedAt IS NOT NULL") {
                    let id: UUID = row["id"]; let del: Date = row["deletedAt"]
                    if del >= since {
                        map["\(tbl)|\(id.uuidString)"] =
                            Int64((del.timeIntervalSince1970 + hold) * 1000)
                    }
                }
            }
            return map
        }
        try await setPendingPurge(map)
    }

    private nonisolated static func pendingPurgeMap(
        _ d: GRDB.Database) throws -> [String: Int64] {
        guard let raw = try String.fetchOne(
            d, sql: "SELECT value FROM syncState WHERE key = 'pendingPurge'"),
            let data = raw.data(using: .utf8),
            let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Double]
        else { return [:] }
        return obj.mapValues { Int64($0.rounded()) }
    }

    private func setPendingPurge(_ map: [String: Int64]?) async throws {
        var value: String? = nil
        if let map,
           let data = try? JSONSerialization.data(
               withJSONObject: map.mapValues { Double($0) }) {
            value = String(data: data, encoding: .utf8)
        }
        try await db.queue.write { [value] d in
            if let value {
                try d.execute(sql: """
                    INSERT INTO syncState (key, value) VALUES ('pendingPurge', ?)
                    ON CONFLICT (key) DO UPDATE SET value = excluded.value
                    """, arguments: [value])
            } else {
                try d.execute(sql: "DELETE FROM syncState WHERE key = 'pendingPurge'")
            }
        }
    }

    private func push() async throws {
        pushedKeys = []
        var t = Date()
        var dirty = try await dirtyRecords()
        PerfLog.mark("push dirty scan \(PerfLog.ms(t)) — \(dirty.count) records")
        var touchedAttachments: [String] = []
        while !dirty.isEmpty {
            let batch = Array(dirty.prefix(Self.batchSize))
            dirty = Array(dirty.dropFirst(Self.batchSize))
            t = Date()
            let reply = try await transport.push(batch)
            PerfLog.mark("push batch \(batch.count) records \(PerfLog.ms(t))")
            let marked = Set(reply.applied + reply.stale)
            for r in batch where marked.contains(r.id) {
                pushedKeys.insert("\(r.tbl)|\(r.id)")
            }
            try await db.queue.write { d in
                for r in batch where marked.contains(r.id) {
                    try d.execute(sql: """
                        INSERT INTO syncMeta (tbl, id, syncedUpdatedAt) VALUES (?, ?, ?)
                        ON CONFLICT (tbl, id) DO UPDATE SET syncedUpdatedAt = excluded.syncedUpdatedAt
                        """, arguments: [r.tbl, r.id, Double(r.updatedAt)])
                }
            }
            touchedAttachments += reply.applied.filter { id in
                batch.contains { $0.tbl == "attachment" && $0.id == id }
            }
            // Once the cloud acknowledges a tombstone (applied or it already
            // had newer state), nothing of the record is kept locally —
            // only the syncMeta row, so pull can't resurrect it.
            for r in batch where marked.contains(r.id) && r.deletedAt != nil {
                try await purgeIfStillDeleted(tbl: r.tbl, id: r.id)
            }
        }
        // Uploads drain in the background after sync returns.
        pendingUploadPrefer += touchedAttachments
    }

    /// Hard-deletes a soft-deleted local row after the cloud acked it.
    /// Skipped when the row was un-deleted meanwhile (Undo raced the push).
    private func purgeIfStillDeleted(tbl: String, id: String) async throws {
        guard let uuid = UUID(uuidString: id) else { return }
        let deleted = try await db.queue.read { d in
            (try? Bool.fetchOne(d, sql:
                "SELECT deletedAt IS NOT NULL FROM \"\(tbl)\" WHERE id = ?",
                arguments: [uuid])) ?? false
        }
        if deleted { try await hardDelete(tbl: tbl, id: id) }
    }

    /// Deletes an attachment's local binary + thumb (row itself untouched).
    private func removeAttachmentFiles(id: UUID) async throws {
        let urls = try await db.queue.read { d -> [URL] in
            guard let a = try Attachment.fetchOne(d, key: id) else { return [] }
            var urls = [a.fileURL(filesDir: filesDir)]
            if let t = a.thumbURL(filesDir: filesDir) { urls.append(t) }
            return urls
        }
        for u in urls { try? FileManager.default.removeItem(at: u) }
    }

    /// Removes the row and any attachment binaries; the syncMeta entry stays.
    private func hardDelete(tbl: String, id: String) async throws {
        guard let uuid = UUID(uuidString: id) else { return }
        let urls: [URL]
        do {
            // Flag scoped to this write only — a user commit can't land
            // mid-transaction, but must not be muted during the awaits.
            applyingWrites.set(true)
            defer { applyingWrites.set(false) }
            urls = try await db.queue.write { d -> [URL] in
                var urls: [URL] = []
                if tbl == "attachment",
                   let a = try Attachment.fetchOne(d, key: uuid) {
                    urls.append(a.fileURL(filesDir: filesDir))
                    if let t = a.thumbURL(filesDir: filesDir) { urls.append(t) }
                }
                try d.execute(sql: "DELETE FROM \"\(tbl)\" WHERE id = ?",
                              arguments: [uuid])
                return urls
            }
        }
        for u in urls { try? FileManager.default.removeItem(at: u) }
        var pending = try await db.queue.read { d in try Self.pendingPurgeMap(d) }
        if pending.removeValue(forKey: "\(tbl)|\(id)") != nil {
            try await setPendingPurge(pending.isEmpty ? nil : pending)
        }
    }

    // MARK: - files

    /// Uploads binary + thumb for pushed attachments that have no remoteKey,
    /// then stamps remoteKey (which re-dirties the row — next push marks it).
    private func uploadPendingFiles(preferring ids: [String]) async throws {
        let pending = try await db.queue.read { d in
            try Attachment
                .filter(Column("deletedAt") == nil && Column("remoteKey") == nil)
                .fetchAll(d)
        }
        var firstError: Error?
        for a in pending {
            do {
                // Over the 25 MB cloud cap — keep the local file but never
                // upload; the Worker would refuse it anyway.
                guard a.byteSize <= Limits.maxFileBytes else { continue }
                let url = a.fileURL(filesDir: filesDir)
                guard let data = try? Data(contentsOf: url) else { continue }
                try await transport.putFile(attachmentId: a.id.uuidString, thumb: false,
                                            data: data, mime: a.mime, sha256: a.sha256)
                if let thumbURL = a.thumbURL(filesDir: filesDir),
                   let tdata = try? Data(contentsOf: thumbURL) {
                    try await transport.putFile(attachmentId: a.id.uuidString, thumb: true,
                                                data: tdata, mime: "image/jpeg",
                                                sha256: Self.sha256Hex(tdata))
                }
                var copy = a
                copy.remoteKey = a.id.uuidString
                copy.updatedAt = now()
                let snapshot = copy
                try await db.queue.write { d in try snapshot.update(d) }
            } catch {
                // One bad file must not block the rest — retry next cycle.
                if firstError == nil { firstError = error }
            }
        }
        if let firstError { throw firstError }
    }

    /// Re-uploads files the cloud no longer holds (Free-plan copies expire
    /// after 7 days; an upgrade to Pro should restore them). Asks the
    /// transport for per-key status in 100-id batches (the endpoint's cap)
    /// and re-puts only keys reported "expired"/"missing"/absent whose
    /// local binary still exists. Returns the number of files re-uploaded.
    public func reuploadExpiredFiles() async throws -> Int {
        let attachments = try await db.queue.read { d in
            try Attachment.filter(Column("deletedAt") == nil).fetchAll(d)
        }
        let keys = attachments.map { $0.remoteKey ?? $0.id.uuidString }
        guard !keys.isEmpty else { return 0 }
        var statuses: [String: FileCloudStatus] = [:]
        for batchStart in stride(from: 0, to: keys.count, by: 100) {
            let batch = Array(keys[batchStart..<min(batchStart + 100, keys.count)])
            guard let part = try await transport.fileStatuses(ids: batch) else { return 0 }
            statuses.merge(part) { _, new in new }
        }
        var uploaded = 0
        var firstError: Error?
        for a in attachments {
            let key = a.remoteKey ?? a.id.uuidString
            switch statuses[key]?.state {
            case "expired", "missing", nil: break
            default: continue
            }
            do {
                guard a.byteSize <= Limits.maxFileBytes else { continue }
                let url = a.fileURL(filesDir: filesDir)
                // Local file gone → nothing to restore; it stays expired.
                guard let data = try? Data(contentsOf: url) else { continue }
                try await transport.putFile(attachmentId: key, thumb: false,
                                            data: data, mime: a.mime, sha256: a.sha256)
                if let thumbURL = a.thumbURL(filesDir: filesDir),
                   let tdata = try? Data(contentsOf: thumbURL) {
                    try await transport.putFile(attachmentId: key, thumb: true,
                                                data: tdata, mime: "image/jpeg",
                                                sha256: Self.sha256Hex(tdata))
                }
                uploaded += 1
            } catch {
                if firstError == nil { firstError = error }
            }
        }
        if let firstError { throw firstError }
        return uploaded
    }

    /// Lazy full-file download — viewers call this when the file isn't local.
    /// `progress` reports bytes received; partial files are removed on failure.
    public func downloadFile(for a: Attachment,
                             progress: (@Sendable (Int64) -> Void)? = nil) async throws -> URL {
        let key = a.remoteKey ?? a.id.uuidString
        let url = a.fileURL(filesDir: filesDir)
        if FileManager.default.fileExists(atPath: url.path) { return url }
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        do {
            try await transport.getFile(attachmentId: key, thumb: false,
                                        to: url, progress: progress)
        } catch {
            try? FileManager.default.removeItem(at: url)
            throw error
        }
        return url
    }

    // MARK: - pull

    private func pull() async throws {
        var cursor = (try? await state("pullCursor")).flatMap(Int64.init) ?? 0
        var remindersChanged = false
        var resyncing = false
        var liveKeys = Set<String>()
        while true {
            var t = Date()
            let reply = try await transport.pull(cursor: cursor, limit: Self.pullPageSize)
            PerfLog.mark("pull page net \(PerfLog.ms(t)) — \(reply.records.count) records")
            if reply.resync == true && cursor != 0 {
                // Our cursor points at purged tombstones — start over and
                // remember what the server still knows.
                resyncing = true
                liveKeys = []
                cursor = 0
                continue
            }
            for r in reply.records {
                if resyncing { liveKeys.insert("\(r.tbl)|\(r.id)") }
            }
            t = Date()
            // One write transaction per page — per-record transactions were
            // the visible pull-to-refresh cost.
            let page = try applyPage(reply.records)
            PerfLog.mark("pull apply \(reply.records.count) records \(PerfLog.ms(t))")
            if page.remindersChanged { remindersChanged = true }
            pendingThumbs += page.thumbs
            for u in page.filesToRemove {
                try? FileManager.default.removeItem(at: u)
            }
            cursor = reply.nextCursor
            try await setState("pullCursor", String(cursor))
            if !reply.hasMore { break }
        }
        if resyncing { try await dropOrphans(liveKeys: liveKeys.union(pushedKeys)) }
        if remindersChanged { await onRemindersChanged() }
    }

    /// After a resync: rows the server already forgot are dropped locally —
    /// synced-clean rows only; dirty or never-synced rows must be kept.
    private func dropOrphans(liveKeys: Set<String>) async throws {
        let doomed = try await db.queue.read { d -> [(tbl: String, id: String)] in
            var meta: [String: Double] = [:]
            for row in try Row.fetchAll(
                d, sql: "SELECT tbl, id, syncedUpdatedAt FROM syncMeta") {
                let tbl: String = row["tbl"]; let id: String = row["id"]
                meta["\(tbl)|\(id)"] = row["syncedUpdatedAt"]
            }
            var out: [(String, String)] = []
            for tbl in Self.syncableTables {
                for row in try Row.fetchAll(d, sql:
                    "SELECT id, updatedAt, deletedAt FROM \"\(tbl)\"") {
                    let id: UUID = row["id"]
                    let key = "\(tbl)|\(id.uuidString)"
                    guard let synced = meta[key], !liveKeys.contains(key) else { continue }
                    let upd: Date = row["updatedAt"]
                    let del: Date? = row["deletedAt"]
                    let clock = max(
                        (upd.timeIntervalSince1970 * 1000).rounded(),
                        ((del?.timeIntervalSince1970 ?? 0) * 1000).rounded())
                    if clock <= synced { out.append((tbl, id.uuidString)) }
                }
            }
            return out
        }
        for o in doomed { try await hardDelete(tbl: o.tbl, id: o.id) }
    }

    /// Attachments whose binary lives only in the cloud → fetch thumb eagerly.
    private func attachmentForDownload(_ r: SyncedRecord, in d: GRDB.Database) throws -> Attachment? {
        guard r.tbl == "attachment",
              let a = try Attachment.fetchOne(d, key: r.id),
              a.remoteKey != nil,
              !FileManager.default.fileExists(atPath: a.fileURL(filesDir: filesDir).path)
        else { return nil }
        return a
    }

    /// Apply a whole pull page in ONE write transaction — record-count
    /// transactions were the dominant apply cost on big pages.
    private func applyPage(_ records: [SyncedRecord]) throws
        -> (remindersChanged: Bool, thumbs: [Attachment], filesToRemove: [URL]) {
        applyingWrites.set(true)
        defer { applyingWrites.set(false) }
        return try db.queue.write { d in
            // No FKs are declared today, but if any are added a child can
            // legitimately arrive before its parent within one page — the
            // commit-time check is enough.
            try? d.execute(sql: "PRAGMA defer_foreign_keys = ON")
            var remindersChanged = false
            var thumbs: [Attachment] = []
            var filesToRemove: [URL] = []
            for r in records {
                let applied: Bool
                do {
                    applied = try apply(r, in: d, filesToRemove: &filesToRemove)
                } catch {
                    PerfLog.mark("apply \(r.tbl)|\(r.id) failed: \(error)")
                    throw error
                }
                if applied, r.tbl == "reminder" {
                    remindersChanged = true
                }
                if let a = try attachmentForDownload(r, in: d) {
                    thumbs.append(a)
                }
            }
            return (remindersChanged, thumbs, filesToRemove)
        }
    }

    /// db-scoped `apply` — same LWW rules, writes inside the page's
    /// transaction. Files queued for deletion are removed by the caller
    /// after the write commits.
    private func apply(_ r: SyncedRecord, in d: GRDB.Database,
                       filesToRemove: inout [URL]) throws -> Bool {
        guard let id = UUID(uuidString: r.id) else { return false }
        // LWW clock = max(updatedAt, deletedAt) — a local tombstone is a
        // state change too, so a stale remote live record must not
        // resurrect it (deletes don't bump updatedAt).
        let localUpdatedMs = try Double.fetchOne(d, sql: """
            SELECT MAX((julianday(updatedAt) - 2440587.5) * 86400000,
                       COALESCE((julianday(deletedAt) - 2440587.5) * 86400000, 0))
            FROM "\(r.tbl)" WHERE id = ?
            """, arguments: [id])
        if let local = localUpdatedMs, Int64(local.rounded()) >= r.updatedAt {
            try markMeta(tbl: r.tbl, id: r.id, updatedAtMs: r.updatedAt, in: d)
            return false
        }
        if r.deletedAt != nil && r.data.isEmpty {
            let hadRow = localUpdatedMs != nil
            try d.execute(sql: "UPDATE \"\(r.tbl)\" SET deletedAt = ? WHERE id = ?",
                          arguments: [Date(timeIntervalSince1970: Double(r.deletedAt!) / 1000), id])
            if hadRow, r.tbl == "attachment",
               let a = try Attachment.fetchOne(d, key: id) {
                filesToRemove.append(a.fileURL(filesDir: filesDir))
                if let t = a.thumbURL(filesDir: filesDir) { filesToRemove.append(t) }
            }
            try markMeta(tbl: r.tbl, id: r.id, updatedAtMs: r.updatedAt, in: d)
            return hadRow
        }
        var record = r
        if r.tbl == "itemTag" {
            // Remote tag/item ids that lost a UNIQUE merge resolve to the
            // surviving local ids, so links still land on the local rows.
            try substituteAliases(&record, in: d)
            // Same (itemId, tagId) already linked under another row id —
            // the remote record carries nothing new.
            if case .string(let itemId)? = record.data["itemId"],
               case .string(let tagId)? = record.data["tagId"],
               let iid = UUID(uuidString: itemId), let tid = UUID(uuidString: tagId),
               (try Int.fetchOne(d, sql: """
                   SELECT 1 FROM itemTag WHERE itemId = ? AND tagId = ? AND id != ?
                   """, arguments: [iid, tid, record.id])) != nil {
                try markMeta(tbl: r.tbl, id: r.id, updatedAtMs: r.updatedAt, in: d)
                return false
            }
        }
        do {
            try decode(record, id: id, in: d)
        } catch let e as DatabaseError
            where e.extendedResultCode == .SQLITE_CONSTRAINT_UNIQUE {
            // Same natural key, different id — a duplicate created on
            // another device (tag.name, itemVector(itemId,kind,idx), …).
            // `save` can't upsert across a non-PK UNIQUE constraint, so the
            // local row wins and the meta mark stops the record echoing.
            // Without this merge the whole page aborts → the pull retries
            // every record forever and pull-to-refresh never finishes.
            PerfLog.mark("constraint merge \(r.tbl)|\(r.id): \(e.message ?? "")")
            if r.tbl == "tag",
               case .string(let name)? = r.data["name"],
               let localId = try UUID.fetchOne(d, sql:
                   "SELECT id FROM tag WHERE name = ? AND id != ?",
                   arguments: [name, r.id]) {
                try d.execute(sql: """
                    INSERT OR REPLACE INTO syncAlias (tbl, remoteId, localId)
                    VALUES ('tag', ?, ?)
                    """, arguments: [r.id, localId.uuidString])
            }
            try markMeta(tbl: r.tbl, id: r.id, updatedAtMs: r.updatedAt, in: d)
            return false
        }
        try markMeta(tbl: r.tbl, id: r.id, updatedAtMs: r.updatedAt, in: d)
        if r.tbl == "itemVector" { VectorIndex.writeGeneration.bump() }
        if r.tbl == "item" { try repo.reindex(itemId: id, in: d) }
        if r.tbl == "extractedField",
           let itemId = try UUID.fetchOne(d, sql:
               "SELECT itemId FROM extractedField WHERE id = ?", arguments: [id]) {
            try repo.reindex(itemId: itemId, in: d)
        }
        return true
    }

    /// Rewrites a record's foreign-key fields (itemId, tagId) through the
    /// syncAlias table so references to merged-away remote ids converge.
    private func substituteAliases(_ r: inout SyncedRecord,
                                   in d: GRDB.Database) throws {
        for (key, tbl) in [("itemId", "item"), ("tagId", "tag")] {
            if case .string(let remote)? = r.data[key],
               let local = try String.fetchOne(d, sql: """
                   SELECT localId FROM syncAlias WHERE tbl = ? AND remoteId = ?
                   """, arguments: [tbl, remote]) {
                r.data[key] = .string(local)
            }
        }
    }

    private func markMeta(tbl: String, id: String, updatedAtMs: Int64,
                          in d: GRDB.Database) throws {
        try d.execute(sql: """
            INSERT INTO syncMeta (tbl, id, syncedUpdatedAt) VALUES (?, ?, ?)
            ON CONFLICT (tbl, id) DO UPDATE SET syncedUpdatedAt = excluded.syncedUpdatedAt
            """, arguments: [tbl, id, Double(updatedAtMs)])
    }

    private func prefetchThumb(_ a: Attachment) async {
        guard let thumbURL = a.thumbURL(filesDir: filesDir),
              !FileManager.default.fileExists(atPath: thumbURL.path) else { return }
        guard let data = try? await transport.getFile(
            attachmentId: a.remoteKey ?? a.id.uuidString, thumb: true) else { return }
        try? FileManager.default.createDirectory(
            at: thumbURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: thumbURL)
    }

    /// Turn the JSON payload into a model row and upsert it.
    private func decode(_ r: SyncedRecord, id: UUID, in d: GRDB.Database) throws {
        let obj = r.data.mapValues { $0.anyValue }
        let data = try JSONSerialization.data(withJSONObject: obj)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        do {
            switch r.tbl {
            case "item": try decoder.decode(Item.self, from: data).save(d)
            case "extractedField": try decoder.decode(ExtractedField.self, from: data).save(d)
            case "attachment": try decoder.decode(Attachment.self, from: data).save(d)
            case "tag": try decoder.decode(Tag.self, from: data).save(d)
            case "itemTag": try decoder.decode(ItemTag.self, from: data).save(d)
            case "reminder": try decoder.decode(Reminder.self, from: data).save(d)
            case "itemVector": try decoder.decode(ItemVector.self, from: data).save(d)
            case "subscription": try decoder.decode(Subscription.self, from: data).save(d)
            default: break
            }
        }
    }

    // MARK: - payload

    /// Encode one model to a SyncedRecord: `data` is the model's JSON object
    /// (dates as seconds since epoch); updatedAt/deletedAt are ms.
    static func payload<T: Encodable>(tbl: String, model: T, id: UUID,
                                      updatedMs: Int64, deletedAt: Date?,
                                      deviceId: String) -> SyncedRecord {
        let enc = JSONEncoder()
        enc.dateEncodingStrategy = .secondsSince1970
        var dict = [String: JSONValue]()
        if let raw = try? enc.encode(model),
           let obj = try? JSONSerialization.jsonObject(with: raw) as? [String: Any] {
            dict = obj.mapValues { JSONValue($0) }
        }
        return SyncedRecord(
            tbl: tbl, id: id.uuidString, updatedAt: updatedMs,
            deletedAt: deletedAt
                .map { Int64(($0.timeIntervalSince1970 * 1000).rounded()) },
            deviceId: deviceId, data: dict)
    }

    static func sha256Hex(_ data: Data) -> String {
        CaptureService.sha256Hex(data)
    }

    // MARK: - syncState

    private func state(_ key: String) async throws -> String? {
        try await db.queue.read { d in
            try String.fetchOne(d, sql: "SELECT value FROM syncState WHERE key = ?",
                                arguments: [key])
        }
    }

    private func setState(_ key: String, _ value: String) async throws {
        try await db.queue.write { d in
            try d.execute(sql: """
                INSERT INTO syncState (key, value) VALUES (?, ?)
                ON CONFLICT (key) DO UPDATE SET value = excluded.value
                """, arguments: [key, value])
        }
    }
}

/// Schema-agnostic JSON for the `data` column.
public enum JSONValue: Codable, Sendable {
    case string(String), number(Double), bool(Bool), null,
         array([JSONValue]), object([String: JSONValue])

    public init(_ v: Any) {
        switch v {
        case is NSNull:
            self = .null
        case let n as NSNumber:
            // CFBoolean is an NSNumber — check before the numeric case.
            self = CFGetTypeID(n) == CFBooleanGetTypeID()
                ? .bool(n.boolValue) : .number(n.doubleValue)
        case let s as String: self = .string(s)
        case let a as [Any]: self = .array(a.map { JSONValue($0) })
        case let o as [String: Any]: self = .object(o.mapValues { JSONValue($0) })
        default: self = .null
        }
    }

    public var anyValue: Any {
        switch self {
        case .string(let s): return s
        case .number(let n): return n
        case .bool(let b): return b
        case .null: return NSNull()
        case .array(let a): return a.map { $0.anyValue }
        case .object(let o): return o.mapValues { $0.anyValue }
        }
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if c.decodeNil() { self = .null }
        else if let b = try? c.decode(Bool.self) { self = .bool(b) }
        else if let n = try? c.decode(Double.self) { self = .number(n) }
        else if let s = try? c.decode(String.self) { self = .string(s) }
        else if let a = try? c.decode([JSONValue].self) { self = .array(a) }
        else { self = .object(try c.decode([String: JSONValue].self)) }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self {
        case .string(let s): try c.encode(s)
        case .number(let n): try c.encode(n)
        case .bool(let b): try c.encode(b)
        case .null: try c.encodeNil()
        case .array(let a): try c.encode(a)
        case .object(let o): try c.encode(o)
        }
    }
}
