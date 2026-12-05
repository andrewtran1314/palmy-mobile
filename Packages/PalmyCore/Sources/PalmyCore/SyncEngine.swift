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
}

public protocol SyncTransport: Sendable {
    func push(_ records: [SyncedRecord]) async throws -> PushReply
    func pull(cursor: Int64, limit: Int) async throws -> PullReply
    func putFile(attachmentId: String, thumb: Bool, data: Data,
                 mime: String, sha256: String) async throws
    func getFile(attachmentId: String, thumb: Bool) async throws -> Data
}

public enum SyncError: Error, Equatable {
    case sessionInvalid
    case http(Int)
}

/// Push/pull against Palmy Cloud. LWW on updatedAt; every applied write is
/// recorded in syncMeta so it never echoes back. Runs fully off-main.
public actor SyncEngine {
    public static let syncableTables = ["item", "extractedField", "attachment",
                                        "tag", "itemTag", "reminder", "itemVector", "subscription"]
    private static let batchSize = 500
    private static let pullPageSize = 500
    private static let maxBackoff: TimeInterval = 300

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

    private var syncing = false
    private var failures = 0

    public init(db: PalmyDatabase, repo: ItemRepository, transport: SyncTransport,
                filesDir: URL, deviceId: String, now: @escaping @Sendable () -> Date = Date.init,
                onRemindersChanged: @escaping @Sendable () async -> Void = {},
                onSessionInvalid: @escaping @Sendable () async -> Void = {}) {
        self.db = db; self.repo = repo; self.transport = transport
        self.filesDir = filesDir; self.deviceId = deviceId; self.now = now
        self.onRemindersChanged = onRemindersChanged
        self.onSessionInvalid = onSessionInvalid
    }

    /// Push dirty rows + files, then pull. No-ops while one sync is running.
    /// Returns false when it skipped (already syncing) — failures throw.
    @discardableResult
    public func sync() async throws -> Bool {
        if syncing { return false }
        syncing = true
        defer { syncing = false }
        do {
            try await push()
            try await pull()
            failures = 0
            return true
        } catch {
            failures += 1
            if (error as? SyncError) == .sessionInvalid {
                await onSessionInvalid()
            }
            throw error
        }
    }

    /// Exponential backoff delay after n consecutive failures.
    public var retryDelay: TimeInterval {
        min(Self.maxBackoff, pow(2, Double(failures)) * 5)
    }

    // MARK: - push

    /// Rows whose updatedAt is newer than what the cloud has (or never pushed).
    /// Soft-deleted rows are included — their deletedAt propagates.
    public func dirtyRecords() async throws -> [SyncedRecord] {
        try await db.queue.read { d in
            var meta: [String: Double] = [:]
            for row in try Row.fetchAll(
                d, sql: "SELECT tbl, id, syncedUpdatedAt FROM syncMeta") {
                let tbl: String = row["tbl"]; let id: String = row["id"]
                meta["\(tbl)|\(id)"] = row["syncedUpdatedAt"]
            }
            var out: [SyncedRecord] = []
            func add<T: Encodable>(_ tbl: String, _ rows: [T],
                                   _ id: (T) -> UUID, _ upd: (T) -> Date,
                                   _ del: (T) -> Date?) {
                for r in rows {
                    let ms = (upd(r).timeIntervalSince1970 * 1000).rounded()
                    let key = "\(tbl)|\(id(r).uuidString)"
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
            return out
        }
    }

    private func push() async throws {
        var dirty = try await dirtyRecords()
        var touchedAttachments: [String] = []
        while !dirty.isEmpty {
            let batch = Array(dirty.prefix(Self.batchSize))
            dirty = Array(dirty.dropFirst(Self.batchSize))
            let reply = try await transport.push(batch)
            let marked = Set(reply.applied + reply.stale)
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
        }
        try await uploadPendingFiles(preferring: touchedAttachments)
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
        for a in pending {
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
        }
    }

    /// Lazy full-file download — viewers call this when the file isn't local.
    public func downloadFile(for a: Attachment) async throws -> URL {
        let key = a.remoteKey ?? a.id.uuidString
        let url = a.fileURL(filesDir: filesDir)
        if FileManager.default.fileExists(atPath: url.path) { return url }
        let data = try await transport.getFile(attachmentId: key, thumb: false)
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url)
        return url
    }

    // MARK: - pull

    private func pull() async throws {
        var cursor = (try? await state("pullCursor")).flatMap(Int64.init) ?? 0
        var remindersChanged = false
        while true {
            let reply = try await transport.pull(cursor: cursor, limit: Self.pullPageSize)
            for r in reply.records {
                if try await apply(r) && r.tbl == "reminder" { remindersChanged = true }
                if let a = try? await attachmentForDownload(r) {
                    try? await prefetchThumb(a)
                }
            }
            cursor = reply.nextCursor
            try await setState("pullCursor", String(cursor))
            if !reply.hasMore { break }
        }
        if remindersChanged { await onRemindersChanged() }
    }

    /// Attachments whose binary lives only in the cloud → fetch thumb eagerly.
    private func attachmentForDownload(_ r: SyncedRecord) async throws -> Attachment? {
        guard r.tbl == "attachment",
              let a = try await db.queue.read({ d in
                  try Attachment.fetchOne(d, key: r.id)
              }),
              a.remoteKey != nil,
              !FileManager.default.fileExists(atPath: a.fileURL(filesDir: filesDir).path)
        else { return nil }
        return a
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

    /// LWW: apply only when the remote updatedAt is newer than local.
    /// Returns true when the row was written.
    private func apply(_ r: SyncedRecord) async throws -> Bool {
        guard let id = UUID(uuidString: r.id) else { return false }
        let localUpdatedMs = try await db.queue.read { d in
            try Double.fetchOne(d, sql: """
                SELECT (julianday(updatedAt) - 2440587.5) * 86400000
                FROM "\(r.tbl)" WHERE id = ?
                """, arguments: [id])
        }
        if let local = localUpdatedMs, Int64(local.rounded()) >= r.updatedAt {
            // still mark the meta row so the local copy doesn't push back
            try await markMeta(tbl: r.tbl, id: r.id, updatedAtMs: r.updatedAt)
            return false
        }
        try await decode(r, id: id)
        try await markMeta(tbl: r.tbl, id: r.id, updatedAtMs: r.updatedAt)
        if r.tbl == "item" { try await repo.reindex(itemId: id) }
        if r.tbl == "extractedField", let itemId = try? await db.queue.read({ d in
            try UUID.fetchOne(d, sql: "SELECT itemId FROM extractedField WHERE id = ?",
                              arguments: [id])
        }) {
            try await repo.reindex(itemId: itemId)
        }
        return true
    }

    private func markMeta(tbl: String, id: String, updatedAtMs: Int64) async throws {
        try await db.queue.write { d in
            try d.execute(sql: """
                INSERT INTO syncMeta (tbl, id, syncedUpdatedAt) VALUES (?, ?, ?)
                ON CONFLICT (tbl, id) DO UPDATE SET syncedUpdatedAt = excluded.syncedUpdatedAt
                """, arguments: [tbl, id, Double(updatedAtMs)])
        }
    }

    /// Turn the JSON payload into a model row and upsert it.
    private func decode(_ r: SyncedRecord, id: UUID) async throws {
        let obj = r.data.mapValues { $0.anyValue }
        let data = try JSONSerialization.data(withJSONObject: obj)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        try await db.queue.write { d in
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
