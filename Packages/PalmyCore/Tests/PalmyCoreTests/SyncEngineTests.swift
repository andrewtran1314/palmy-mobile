import XCTest
import Foundation
import GRDB
@testable import PalmyCore

final class SyncEngineTests: XCTestCase {

    final class FakeTransport: SyncTransport, @unchecked Sendable {
        var pushed: [[SyncedRecord]] = []
        var pullPages: [PullReply] = []
        var pulls = 0
        var uploads: [(id: String, thumb: Bool, bytes: Int)] = []
        var failWith: SyncError?
        var failPull: SyncError?
        var failingUploads: Set<String> = []
        var failDownloads = false
        var downloadBytes = Data([0xDE, 0xAD])
        /// nil = endpoint unsupported; set per-key states to answer.
        var statuses: [String: FileCloudStatus]?
        var statusRequests = 0

        func push(_ records: [SyncedRecord]) async throws -> PushReply {
            if let failWith { throw failWith }
            pushed.append(records)
            return PushReply(applied: records.map(\.id), stale: [])
        }
        func pull(cursor: Int64, limit: Int) async throws -> PullReply {
            defer { pulls += 1 }
            if let failPull { throw failPull }
            return pullPages.isEmpty
                ? PullReply(records: [], nextCursor: cursor, hasMore: false)
                : pullPages.removeFirst()
        }
        func putFile(attachmentId: String, thumb: Bool, data: Data,
                     mime: String, sha256: String) async throws {
            if failingUploads.contains(attachmentId) { throw SyncError.http(413) }
            uploads.append((attachmentId, thumb, data.count))
        }
        func getFile(attachmentId: String, thumb: Bool) async throws -> Data {
            if failDownloads { throw SyncError.http(404) }
            return downloadBytes
        }
        func fileStatuses(ids: [String]) async throws -> [String: FileCloudStatus]? {
            statusRequests += 1
            return statuses
        }
    }

    private func makeStack() async throws -> (SyncEngine, PalmyDatabase,
                                            ItemRepository, FakeTransport, URL) {
        let db = try PalmyDatabase(path: nil)
        let repo = ItemRepository(db: db)
        let t = FakeTransport()
        let filesDir = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString)
        let engine = SyncEngine(db: db, repo: repo, transport: t,
                                filesDir: filesDir, deviceId: "dev")
        return (engine, db, repo, t, filesDir)
    }

    private static func item(title: String = "t", updated: Date = Date(),
                      deleted: Date? = nil) -> Item {
        Item(id: UUID(), createdAt: updated, updatedAt: updated,
             deletedAt: deleted, deviceId: "dev", source: .text, kind: .note,
             title: title, summary: "", rawText: "x", language: nil,
             status: .ready, contentHash: nil, duplicateOf: nil)
    }

    private static func record(id: UUID, tbl: String = "item",
                        updatedMs: Int64, deletedMs: Int64? = nil) -> SyncedRecord {
        let i = Self.item(updated: Date(timeIntervalSince1970: Double(updatedMs) / 1000),
                     deleted: deletedMs.map { Date(timeIntervalSince1970: Double($0) / 1000) })
        var withId = i
        withId.id = id
        return SyncEngine.payload(tbl: tbl, model: withId, id: id,
                                  updatedMs: updatedMs,
                                  deletedAt: deletedMs.map {
                                      Date(timeIntervalSince1970: Double($0) / 1000) },
                                  deviceId: "other-dev")
    }

    func testDirtyThenPushedThenClean() async throws {
        let (engine, db, repo, t, _) = try await makeStack()
        let i = Self.item()
        try await db.queue.write { d in try i.insert(d) }

        var dirty = try await engine.dirtyRecords()
        XCTAssertEqual(dirty.count, 1)
        XCTAssertEqual(dirty[0].tbl, "item")

        _ = try await engine.sync()
        XCTAssertEqual(t.pushed.count, 1)
        XCTAssertEqual(t.pushed[0].count, 1)

        dirty = try await engine.dirtyRecords()
        XCTAssertEqual(dirty.count, 0, "meta rows stop the echo")
    }

    func testSoftDeletedRowPushes() async throws {
        let (engine, db, _, t, _) = try await makeStack()
        let i = Self.item(deleted: Date())
        try await db.queue.write { d in try i.insert(d) }
        _ = try await engine.sync()
        let rec = try XCTUnwrap(t.pushed.first?.first)
        XCTAssertNotNil(rec.deletedAt, "tombstones propagate")
    }

    func testPullAppliesLWWAndWritesMeta() async throws {
        let (engine, db, repo, t, _) = try await makeStack()
        let id = UUID()
        // Local copy is older → remote wins.
        var old = Self.item(title: "old", updated: Date(timeIntervalSince1970: 100))
        old.id = id
        let local = old
        try await db.queue.write { d in try local.insert(d) }

        t.pullPages = [PullReply(records: [
            Self.record(id: id, updatedMs: 200_000)], nextCursor: 7, hasMore: false)]
        _ = try await engine.sync()

        let fetched = try await db.queue.read { d in try Item.fetchOne(d, key: id) }
        XCTAssertEqual(Int64((fetched?.updatedAt.timeIntervalSince1970 ?? 0) * 1000),
                       200_000)
        // meta written → the pulled row never pushes back
        let dirty = try await engine.dirtyRecords()
        XCTAssertTrue(dirty.isEmpty)
        let cursor = try await db.queue.read { d in
            try String.fetchOne(d, sql: "SELECT value FROM syncState WHERE key='pullCursor'") }
        XCTAssertEqual(cursor, "7")
    }

    func testPullSkipsOlderRemote() async throws {
        let (engine, db, _, t, _) = try await makeStack()
        let id = UUID()
        var newer = Self.item(title: "new", updated: Date(timeIntervalSince1970: 300))
        newer.id = id
        let local = newer
        try await db.queue.write { d in try local.insert(d) }

        t.pullPages = [PullReply(records: [
            Self.record(id: id, updatedMs: 200_000)], nextCursor: 3, hasMore: false)]
        _ = try await engine.sync()

        let fetched = try await db.queue.read { d in try Item.fetchOne(d, key: id) }
        XCTAssertEqual(fetched?.title, "new", "older remote must not overwrite")
    }

    func testPullDoesNotResurrectNewerLocalTombstone() async throws {
        let (engine, db, _, t, _) = try await makeStack()
        let id = UUID()
        // Deleted at T=300, last edited T=100 — the tombstone is the newer
        // clock, so a remote live record at T=200 must not resurrect it.
        // syncMeta at 300 marks the tombstone already pushed (Undo window
        // past rows stay soft-deleted until the cloud acks).
        var dead = Self.item(updated: Date(timeIntervalSince1970: 100),
                             deleted: Date(timeIntervalSince1970: 300))
        dead.id = id
        let localDead = dead
        try await db.queue.write { d in
            try localDead.insert(d)
            try d.execute(sql: """
                INSERT INTO syncMeta (tbl, id, syncedUpdatedAt)
                VALUES ('item', ?, 300000)
                """, arguments: [id.uuidString])
        }

        t.pullPages = [PullReply(records: [
            Self.record(id: id, updatedMs: 200_000)],
            nextCursor: 3, hasMore: false)]
        _ = try await engine.sync()

        let fetched = try await db.queue.read { d in try Item.fetchOne(d, key: id) }
        XCTAssertNotNil(fetched?.deletedAt,
                        "remote record older than the tombstone must not resurrect")
    }

    func testPullResurrectsWhenRemoteIsNewerThanTombstone() async throws {
        let (engine, db, _, t, _) = try await makeStack()
        let id = UUID()
        // Local tombstone at T=200, remote edit at T=400 → edit wins, the
        // row legitimately comes back (delete-then-edit ordering).
        var dead = Self.item(updated: Date(timeIntervalSince1970: 100),
                             deleted: Date(timeIntervalSince1970: 200))
        dead.id = id
        let localDead = dead
        try await db.queue.write { d in
            try localDead.insert(d)
            try d.execute(sql: """
                INSERT INTO syncMeta (tbl, id, syncedUpdatedAt)
                VALUES ('item', ?, 200000)
                """, arguments: [id.uuidString])
        }

        t.pullPages = [PullReply(records: [
            Self.record(id: id, updatedMs: 400_000)],
            nextCursor: 3, hasMore: false)]
        _ = try await engine.sync()

        let fetched = try await db.queue.read { d in try Item.fetchOne(d, key: id) }
        XCTAssertNil(fetched?.deletedAt,
                     "remote edit newer than the tombstone should resurrect")
    }

    func testPullPaginates() async throws {
        let (engine, _, _, t, _) = try await makeStack()
        t.pullPages = [
            PullReply(records: [Self.record(id: UUID(), updatedMs: 100)],
                      nextCursor: 1, hasMore: true),
            PullReply(records: [Self.record(id: UUID(), updatedMs: 200)],
                      nextCursor: 2, hasMore: false),
        ]
        _ = try await engine.sync()
        XCTAssertEqual(t.pulls, 2)
    }

    func testAttachmentUploadsFileAndThumbAndStampsRemoteKey() async throws {
        let (engine, db, repo, t, filesDir) = try await makeStack()
        let i = Self.item()
        let dir = filesDir.appendingPathComponent(i.id.uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try Data([1, 2, 3, 4]).write(to: dir.appendingPathComponent("0.jpg"))
        try Data([9]).write(to: dir.appendingPathComponent("0-thumb.jpg"))
        let a = Attachment(id: UUID(), createdAt: Date(), updatedAt: Date(),
                           deletedAt: nil, deviceId: "dev", itemId: i.id,
                           localPath: "\(i.id.uuidString)/0.jpg", mime: "image/jpeg",
                           byteSize: 4, sha256: "x", pageIndex: 0,
                           thumbnailPath: "\(i.id.uuidString)/0-thumb.jpg",
                           remoteKey: nil)
        try await db.queue.write { d in try i.insert(d); try a.insert(d) }

        _ = try await engine.sync()
        await engine.drainFileWork()
        XCTAssertEqual(t.uploads.count, 2) // file + thumb
        let after = try await db.queue.read { d in try Attachment.fetchOne(d, key: a.id) }
        XCTAssertEqual(after?.remoteKey, a.id.uuidString)
    }

    /// Mutable wall clock for time-window tests.
    final class Clock: @unchecked Sendable {
        var now = Date(timeIntervalSince1970: 1_700_000_000)
    }

    /// Full no-retention flow: delete → held during the Undo window → pushed
    /// once it closes → acked → row and binaries gone, syncMeta stays.
    func testDeleteHeldThenPushedThenPurgedLocally() async throws {
        let clock = Clock()
        var now: Date { clock.now }
        let (engine, db, repo, t, filesDir) = try await makeStack()
        _ = engine
        let clocked = SyncEngine(db: db, repo: repo, transport: t,
                                 filesDir: filesDir, deviceId: "dev",
                                 now: { clock.now })
        let i = Self.item(updated: Date(timeIntervalSince1970: 1_699_000_000))
        let dir = filesDir.appendingPathComponent(i.id.uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let fileURL = dir.appendingPathComponent("0.jpg")
        try Data([1, 2, 3]).write(to: fileURL)
        let a = Attachment(id: UUID(), createdAt: now, updatedAt: now,
                           deletedAt: nil, deviceId: "dev", itemId: i.id,
                           localPath: "\(i.id.uuidString)/0.jpg", mime: "image/jpeg",
                           byteSize: 3, sha256: "x", pageIndex: 0,
                           thumbnailPath: nil, remoteKey: nil)
        try await db.queue.write { d in try i.insert(d); try a.insert(d) }
        _ = try await clocked.sync() // pushes both, marks meta
        await clocked.drainFileWork() // uploads finish before the delete dance

        clock.now += 1
        let since = try repo.softDeleteCascade(id: i.id, now: clock.now)
        try await clocked.enqueuePendingPurge(since: since)

        // Inside the window: nothing leaves the device.
        _ = try await clocked.sync()
        XCTAssertFalse(t.pushed.flatMap { $0 }.contains { $0.deletedAt != nil },
                       "tombstones wait for the Undo window")

        // Window closed: tombstones push, then rows and files are purged.
        clock.now += 10
        _ = try await clocked.sync()
        let pushedIds = Set(t.pushed.flatMap { $0 }
            .filter { $0.deletedAt != nil }.map(\.id))
        XCTAssertTrue(pushedIds.contains(i.id.uuidString))
        XCTAssertTrue(pushedIds.contains(a.id.uuidString))
        let row = try await db.queue.read { d in try Item.fetchOne(d, key: i.id) }
        XCTAssertNil(row, "acked delete hard-deletes the local row")
        let arow = try await db.queue.read { d in try Attachment.fetchOne(d, key: a.id) }
        XCTAssertNil(arow)
        XCTAssertFalse(FileManager.default.fileExists(atPath: fileURL.path),
                       "the binary is gone too")
        let meta = try await db.queue.read { d in
            try Int.fetchOne(d, sql:
                "SELECT COUNT(*) FROM syncMeta WHERE tbl='item' AND id=?",
                arguments: [i.id.uuidString]) ?? 0 }
        XCTAssertEqual(meta, 1, "only the syncMeta tombstone-ack remains")
    }

    /// Undo inside the window: restore un-deletes, the held entries are
    /// pruned, and no tombstone is ever pushed.
    func testUndoWithinWindowPushesNoTombstone() async throws {
        let clock = Clock()
        clock.now += 0.123456
        let now = clock.now
        let (_, db, repo, t, filesDir) = try await makeStack()
        let clocked = SyncEngine(db: db, repo: repo, transport: t,
                                 filesDir: filesDir, deviceId: "dev",
                                 now: { clock.now })
        let i = Self.item()
        let attachment = Attachment(id: UUID(), createdAt: now, updatedAt: now, deletedAt: nil,
                                    deviceId: "dev", itemId: i.id, localPath: "local.pdf",
                                    mime: "application/pdf", byteSize: 3, sha256: "x",
                                    pageIndex: 0, thumbnailPath: nil, remoteKey: nil)
        try repo.insert(i, attachments: [attachment])
        _ = try await clocked.sync()

        let since = try repo.softDeleteCascade(id: i.id, now: now)
        try await clocked.enqueuePendingPurge(since: since)
        clock.now += 1
        try repo.restore(id: i.id, deletedSince: since, now: clock.now)
        clock.now += 10
        _ = try await clocked.sync()
        XCTAssertFalse(t.pushed.flatMap { $0 }.contains { $0.deletedAt != nil })
        let row = try await db.queue.read { d in try Item.fetchOne(d, key: i.id) }
        XCTAssertNotNil(row?.updatedAt)
        XCTAssertNil(row?.deletedAt)
        XCTAssertEqual(try repo.attachments(itemId: i.id).map(\.id), [attachment.id])
    }

    /// A stale cursor gets {resync:true}: the engine re-pulls from 0 and
    /// drops synced rows the server purged, keeping never-synced ones.
    func testResyncDropsOrphans() async throws {
        let (engine, db, _, t, _) = try await makeStack()
        let synced = Self.item()
        try await db.queue.write { d in try synced.insert(d) }
        _ = try await engine.sync() // pushed + meta, pullCursor stored

        let localOnly = Self.item()
        try await db.queue.write { d in try localOnly.insert(d) } // never synced

        // Pretend our cursor is beyond 0 and the server forgot `synced`.
        try await db.queue.write { d in
            try d.execute(sql:
                "UPDATE syncState SET value='7' WHERE key='pullCursor'")
        }
        let other = Self.record(id: UUID(), updatedMs: 400_000)
        t.pullPages = [
            PullReply(records: [], nextCursor: 7, hasMore: false, resync: true),
            PullReply(records: [other], nextCursor: 9, hasMore: false),
        ]
        _ = try await engine.sync()

        let gone = try await db.queue.read { d in try Item.fetchOne(d, key: synced.id) }
        XCTAssertNil(gone, "server-purged row is dropped")
        let kept = try await db.queue.read { d in try Item.fetchOne(d, key: localOnly.id) }
        XCTAssertNotNil(kept, "never-synced local row survives resync")
        let applied = try await db.queue.read { d in
            try Item.fetchOne(d, key: UUID(uuidString: other.id)!) }
        XCTAssertNotNil(applied, "resync still applies live records")
    }

    func testSessionInvalidNotifies() async throws {
        final class Flag: @unchecked Sendable { var value = false }
        let flag = Flag()
        let (_, db, _, t, _) = try await makeStack()
        let engine = SyncEngine(db: db, repo: ItemRepository(db: db), transport: t,
                                filesDir: FileManager.default.temporaryDirectory,
                                deviceId: "dev",
                                onSessionInvalid: { flag.value = true })
        t.failWith = .sessionInvalid
        try await db.queue.write { d in try Self.item().insert(d) }
        _ = try? await engine.sync()
        XCTAssertTrue(flag.value)
    }

    /// A 429 gates every further trigger until Retry-After — no request at
    /// all is made before the deadline, and success clears the gate.
    func testRateLimitedGatesUntilRetryAfter() async throws {
        let clock = Clock()
        let (engine, db, repo, t, filesDir) = try await makeStack()
        let clocked = SyncEngine(db: db, repo: repo, transport: t,
                                 filesDir: filesDir, deviceId: "dev",
                                 now: { clock.now })
        _ = engine
        t.failPull = .rateLimited(retryAfter: 600)

        _ = try? await clocked.sync()
        XCTAssertEqual(t.pulls, 1)

        _ = try await clocked.sync()
        XCTAssertEqual(t.pulls, 1, "gated — no request before Retry-After")

        clock.now += 599
        _ = try await clocked.sync()
        XCTAssertEqual(t.pulls, 1, "still inside the window")

        clock.now += 2
        t.failPull = nil
        _ = try await clocked.sync()
        XCTAssertEqual(t.pulls, 2, "deadline passed — syncs again")
        _ = try await clocked.sync()
        XCTAssertEqual(t.pulls, 3, "success cleared the gate")
    }

    /// A 429 with no Retry-After header backs off a full hour.
    func testRateLimitedWithoutHeaderGatesOneHour() async throws {
        let clock = Clock()
        let (engine, db, repo, t, filesDir) = try await makeStack()
        let clocked = SyncEngine(db: db, repo: repo, transport: t,
                                 filesDir: filesDir, deviceId: "dev",
                                 now: { clock.now })
        _ = engine
        t.failPull = .rateLimited(retryAfter: nil)

        _ = try? await clocked.sync()
        clock.now += 3599
        _ = try await clocked.sync()
        XCTAssertEqual(t.pulls, 1, "no header → one-hour gate")
        clock.now += 2
        _ = try? await clocked.sync()
        XCTAssertEqual(t.pulls, 2, "deadline passed — retried (still 429)")
    }

    /// Mirror of the app's SyncDirtyObserver: pull-apply commits on syncable
    /// tables must not look like local writes — no follow-up sync is due.
    func testPullApplyDoesNotScheduleFollowUpSync() async throws {
        final class Probe: TransactionObserver, @unchecked Sendable {
            let engine: SyncEngine
            var touched = false
            var unsuppressedCommits = 0
            var suppressedCommits = 0
            init(engine: SyncEngine) { self.engine = engine }
            func observes(eventsOfKind eventKind: DatabaseEventKind) -> Bool {
                SyncEngine.syncableTables.contains(eventKind.tableName)
            }
            func databaseDidChange(with event: DatabaseEvent) { touched = true }
            func databaseDidCommit(_ db: GRDB.Database) {
                guard touched else { return }
                touched = false
                if engine.applyingWrites.isOn {
                    suppressedCommits += 1
                } else {
                    unsuppressedCommits += 1
                }
            }
            func databaseDidRollback(_ db: GRDB.Database) { touched = false }
        }

        let (engine, db, _, t, _) = try await makeStack()
        let probe = Probe(engine: engine)
        db.queue.add(transactionObserver: probe)

        t.pullPages = [PullReply(records: [
            Self.record(id: UUID(), updatedMs: 100),
            Self.record(id: UUID(), updatedMs: 200),
        ], nextCursor: 5, hasMore: false)]
        _ = try await engine.sync()

        XCTAssertEqual(probe.suppressedCommits, 1,
                       "the page applied in one flagged commit")
        XCTAssertEqual(probe.unsuppressedCommits, 0,
                       "no commit reads as local dirt → no follow-up sync")
    }

    // MARK: - natural-key merge (UNIQUE conflicts)

    private func tagRecord(_ tag: Tag, updatedMs: Int64) -> SyncedRecord {
        SyncEngine.payload(tbl: "tag", model: tag, id: tag.id,
                           updatedMs: updatedMs, deletedAt: nil, deviceId: "other")
    }

    private func itemTagRecord(_ it: ItemTag, updatedMs: Int64) -> SyncedRecord {
        SyncEngine.payload(tbl: "itemTag", model: it, id: it.id,
                           updatedMs: updatedMs, deletedAt: nil, deviceId: "other")
    }

    /// Same tag name created on two devices: the remote id loses the
    /// UNIQUE(name) merge but itemTags referencing it land on the local tag.
    func testDuplicateRemoteTagAliasesReferences() async throws {
        let (engine, db, _, t, _) = try await makeStack()
        let item = Self.item()
        let localTag = Tag(id: UUID(), createdAt: Date(), updatedAt: Date(),
                           deletedAt: nil, deviceId: "dev", name: "work")
        try await db.queue.write { d in
            try item.insert(d); try localTag.insert(d)
        }
        _ = try await engine.sync()

        let remoteTagId = UUID()
        let remoteTag = Tag(id: remoteTagId, createdAt: Date(),
                            updatedAt: Date().addingTimeInterval(1),
                            deletedAt: nil, deviceId: "other", name: "work")
        let link = ItemTag(id: UUID(), createdAt: Date(),
                           updatedAt: Date().addingTimeInterval(2),
                           deletedAt: nil, deviceId: "other",
                           itemId: item.id, tagId: remoteTagId)
        t.pullPages = [PullReply(records: [
            tagRecord(remoteTag, updatedMs: Int64(Date().timeIntervalSince1970 * 1000) + 1000),
            itemTagRecord(link, updatedMs: Int64(Date().timeIntervalSince1970 * 1000) + 2000),
        ], nextCursor: 42, hasMore: false)]
        _ = try await engine.sync()

        let (tags, links, alias) = try await db.queue.read { d -> ([Tag], [ItemTag], String?) in
            (try Tag.fetchAll(d), try ItemTag.fetchAll(d),
             try String.fetchOne(d, sql:
                "SELECT localId FROM syncAlias WHERE tbl='tag' AND remoteId = ?",
                arguments: [remoteTagId.uuidString]))
        }
        XCTAssertEqual(tags.count, 1, "duplicate remote tag does not insert a second row")
        XCTAssertEqual(links.map(\.tagId), [localTag.id],
                       "remote link converges onto the surviving local tag")
        XCTAssertEqual(links.map(\.itemId), [item.id])
        XCTAssertEqual(alias, localTag.id.uuidString)
    }

    /// A non-UNIQUE failure aborts the page and leaves the cursor alone.
    func testNonUniqueErrorAbortsPageAndKeepsCursor() async throws {
        let (engine, db, _, t, _) = try await makeStack()
        var bad = Self.record(id: UUID(), updatedMs: 100)
        bad.data["deviceId"] = .null // NOT NULL column → decode/insert fails
        let good = Self.record(id: UUID(), updatedMs: 200)
        t.pullPages = [PullReply(records: [bad, good],
                                 nextCursor: 42, hasMore: false)]
        _ = try? await engine.sync()

        let cursor = try await db.queue.read { d in
            try String.fetchOne(d, sql:
                "SELECT value FROM syncState WHERE key='pullCursor'")
        }
        XCTAssertNil(cursor, "failed page never advances the cursor")
        let goodRow = try await db.queue.read { d in
            try Item.fetchOne(d, key: UUID(uuidString: good.id)!) }
        XCTAssertNil(goodRow, "the whole page rolls back, nothing half-applies")
    }

    /// Children may precede their parent within one page — the transaction
    /// boundary is the ordering check, not record order.
    func testChildBeforeParentInPageApplies() async throws {
        let (engine, db, _, t, _) = try await makeStack()
        let item = Self.item()
        let itemId = item.id
        let attachment = Attachment(
            id: UUID(), createdAt: Date(), updatedAt: Date(), deletedAt: nil,
            deviceId: "other", itemId: itemId,
            localPath: "\(itemId.uuidString)/0.jpg", mime: "image/jpeg",
            byteSize: 3, sha256: "x", pageIndex: 0, thumbnailPath: nil,
            remoteKey: nil)
        let page = [
            SyncEngine.payload(tbl: "attachment", model: attachment,
                               id: attachment.id, updatedMs: 100,
                               deletedAt: nil, deviceId: "other"),
            Self.record(id: itemId, updatedMs: 200),
        ]
        t.pullPages = [PullReply(records: page, nextCursor: 42, hasMore: false)]
        _ = try await engine.sync()

        let applied = try await db.queue.read { d in
            try Attachment.fetchOne(d, key: attachment.id) }
        XCTAssertNotNil(applied, "child applied even though it preceded its parent")
    }

    // MARK: - file transfer

    /// Writes `data` under `<filesDir>/<itemId>/<name>` and returns the
    /// matching attachment row.
    private func writeAttachment(name: String, itemId: UUID, filesDir: URL,
                                 remoteKey: String? = nil,
                                 data: Data = Data("x".utf8)) throws -> Attachment {
        let dir = filesDir.appendingPathComponent(itemId.uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try data.write(to: dir.appendingPathComponent(name))
        return Attachment(id: UUID(), createdAt: Date(), updatedAt: Date(),
                          deletedAt: nil, deviceId: "dev", itemId: itemId,
                          localPath: "\(itemId.uuidString)/\(name)",
                          mime: "application/pdf", byteSize: data.count,
                          sha256: "", pageIndex: -1,
                          thumbnailPath: nil, remoteKey: remoteKey)
    }

    func testUploadFailureSkipsOnlyThatFile() async throws {
        let (engine, db, _, t, filesDir) = try await makeStack()
        let itemId = UUID()
        let bad = try writeAttachment(name: "bad.pdf", itemId: itemId, filesDir: filesDir)
        let good = try writeAttachment(name: "good.pdf", itemId: itemId, filesDir: filesDir)
        t.failingUploads = [bad.id.uuidString]
        try await db.queue.write { d in try bad.insert(d); try good.insert(d) }

        _ = try? await engine.sync()
        await engine.drainFileWork()
        XCTAssertEqual(t.uploads.map(\.id), [good.id.uuidString],
                       "one failing upload must not block the rest")

        let goodKey = try await db.queue.read { d in
            try String.fetchOne(d, sql: "SELECT remoteKey FROM attachment WHERE id = ?",
                                arguments: [good.id])
        }
        let badKey = try await db.queue.read { d in
            try String.fetchOne(d, sql: "SELECT remoteKey FROM attachment WHERE id = ?",
                                arguments: [bad.id])
        }
        XCTAssertEqual(goodKey, good.id.uuidString)
        XCTAssertNil(badKey, "failed upload leaves remoteKey nil for the next cycle")
    }

    // MARK: - expired-file reconcile

    func testReuploadExpiredFilesUploadsOnlyGoneCloudCopies() async throws {
        let (engine, db, _, t, filesDir) = try await makeStack()
        let itemId = UUID()
        let expired = try writeAttachment(name: "expired.pdf", itemId: itemId,
                                          filesDir: filesDir, remoteKey: "expired-key")
        let missing = try writeAttachment(name: "missing.pdf", itemId: itemId,
                                          filesDir: filesDir, remoteKey: "missing-key")
        let ok = try writeAttachment(name: "ok.pdf", itemId: itemId,
                                     filesDir: filesDir, remoteKey: "ok-key")
        let absent = try writeAttachment(name: "absent.pdf", itemId: itemId,
                                         filesDir: filesDir, remoteKey: "absent-key")
        try await db.queue.write { d in
            for a in [expired, missing, ok, absent] { try a.insert(d) }
        }
        t.statuses = [
            "expired-key": FileCloudStatus(state: "expired"),
            "missing-key": FileCloudStatus(state: "missing"),
            "ok-key": FileCloudStatus(state: "available"),
            // "absent-key" deliberately not answered — treated as unknown.
        ]

        let n = try await engine.reuploadExpiredFiles()
        XCTAssertEqual(n, 3)
        XCTAssertEqual(Set(t.uploads.map(\.id)),
                       ["expired-key", "missing-key", "absent-key"])
    }

    func testReuploadExpiredFilesSkipsAttachmentsWithoutLocalFile() async throws {
        let (engine, db, _, t, filesDir) = try await makeStack()
        let itemId = UUID()
        let gone = try writeAttachment(name: "gone.pdf", itemId: itemId,
                                       filesDir: filesDir, remoteKey: "gone-key")
        let has = try writeAttachment(name: "has.pdf", itemId: itemId,
                                      filesDir: filesDir, remoteKey: "has-key")
        try await db.queue.write { d in try gone.insert(d); try has.insert(d) }
        try FileManager.default.removeItem(at: gone.fileURL(filesDir: filesDir))
        t.statuses = ["gone-key": FileCloudStatus(state: "expired"),
                      "has-key": FileCloudStatus(state: "expired")]

        let n = try await engine.reuploadExpiredFiles()
        XCTAssertEqual(n, 1, "no local binary → stays expired, not uploaded")
        XCTAssertEqual(t.uploads.map(\.id), ["has-key"])
    }

    func testReuploadExpiredFilesNoopsWhenAllAvailableOrUnsupported() async throws {
        let (engine, db, _, t, filesDir) = try await makeStack()
        let itemId = UUID()
        let a = try writeAttachment(name: "a.pdf", itemId: itemId,
                                    filesDir: filesDir, remoteKey: "k")
        try await db.queue.write { d in try a.insert(d) }
        t.statuses = ["k": FileCloudStatus(state: "expiring",
                                           expiresAt: "2026-12-15T00:00:00Z")]
        var n = try await engine.reuploadExpiredFiles()
        XCTAssertEqual(n, 0)
        XCTAssertTrue(t.uploads.isEmpty)
        // Transport without the endpoint: nothing happens.
        t.statuses = nil
        n = try await engine.reuploadExpiredFiles()
        XCTAssertEqual(n, 0)
        XCTAssertTrue(t.uploads.isEmpty)
    }

    func testReuploadExpiredFilesUsesIdWhenNoRemoteKey() async throws {
        let (engine, db, _, t, filesDir) = try await makeStack()
        let itemId = UUID()
        let a = try writeAttachment(name: "a.pdf", itemId: itemId, filesDir: filesDir)
        try await db.queue.write { d in try a.insert(d) }
        t.statuses = [a.id.uuidString: FileCloudStatus(state: "expired")]
        let n = try await engine.reuploadExpiredFiles()
        XCTAssertEqual(n, 1)
        XCTAssertEqual(t.uploads.map(\.id), [a.id.uuidString])
    }

    func testDownloadFileCachesAtAttachmentPath() async throws {
        let (engine, db, _, t, filesDir) = try await makeStack()
        t.downloadBytes = Data(repeating: 1, count: 100)
        let a = try writeAttachment(name: "-1.pdf", itemId: UUID(), filesDir: filesDir,
                                    remoteKey: "key")
        try await db.queue.write { d in try a.insert(d) }
        // Cloud-only: local file absent.
        try FileManager.default.removeItem(at: a.fileURL(filesDir: filesDir))

        final class Box: @unchecked Sendable { var n: Int64 = 0 }
        let box = Box()
        let url = try await engine.downloadFile(for: a) { n in box.n = n }

        XCTAssertEqual(url, a.fileURL(filesDir: filesDir))
        XCTAssertEqual(try Data(contentsOf: url), t.downloadBytes)
        XCTAssertEqual(box.n, 100, "progress reports bytes received")
    }

    func testDownloadFailureLeavesNoPartialFile() async throws {
        let (engine, db, _, t, filesDir) = try await makeStack()
        t.failDownloads = true
        let a = try writeAttachment(name: "-1.pdf", itemId: UUID(), filesDir: filesDir,
                                    remoteKey: "key")
        try await db.queue.write { d in try a.insert(d) }
        try FileManager.default.removeItem(at: a.fileURL(filesDir: filesDir))

        do {
            _ = try await engine.downloadFile(for: a)
            XCTFail("expected the download to throw")
        } catch {}
        XCTAssertFalse(FileManager.default.fileExists(
            atPath: a.fileURL(filesDir: filesDir).path),
            "no partial file is left behind")
    }

    // MARK: store owner guard (per-account stores)

    /// A store owned by "a" must never push/pull under session "b" —
    /// the sync refuses before touching the transport.
    func testStoreOwnerMismatchRefusesSync() async throws {
        let (_, db, repo, t, filesDir) = try await makeStack()
        let engine = SyncEngine(db: db, repo: repo, transport: t,
                                filesDir: filesDir, deviceId: "dev",
                                ownerId: "a", sessionUserId: { "b" })
        try await db.queue.write { d in try Self.item().insert(d) }
        do {
            _ = try await engine.sync()
            XCTFail("expected storeOwnerMismatch")
        } catch {
            XCTAssertEqual(error as? SyncError, .storeOwnerMismatch)
        }
        XCTAssertTrue(t.pushed.isEmpty)
        XCTAssertEqual(t.pulls, 0)
    }

    /// A nil session user (e.g. cleared on sign-out while an old engine's
    /// retry is in flight) must also refuse — the guard skips nothing.
    func testNilSessionUserRefusesOwnedStore() async throws {
        let (_, db, repo, t, filesDir) = try await makeStack()
        let engine = SyncEngine(db: db, repo: repo, transport: t,
                                filesDir: filesDir, deviceId: "dev",
                                ownerId: "a", sessionUserId: { nil })
        try await db.queue.write { d in try Self.item().insert(d) }
        do {
            _ = try await engine.sync()
            XCTFail("expected storeOwnerMismatch")
        } catch {
            XCTAssertEqual(error as? SyncError, .storeOwnerMismatch)
        }
        XCTAssertTrue(t.pushed.isEmpty)
        XCTAssertEqual(t.pulls, 0)
    }

    func testMatchingOwnerAndSessionSyncs() async throws {
        let (_, db, repo, t, filesDir) = try await makeStack()
        let engine = SyncEngine(db: db, repo: repo, transport: t,
                                filesDir: filesDir, deviceId: "dev",
                                ownerId: "a", sessionUserId: { "a" })
        try await db.queue.write { d in try Self.item().insert(d) }
        _ = try await engine.sync()
        XCTAssertEqual(t.pushed.count, 1)
    }
}
